"""Play an MP4 and an HLS stream through the release receiver's AirPlay video endpoint."""
import argparse
import contextlib
import functools
import hashlib
import http.client
import http.server
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import threading
import uuid
import urllib.request

from test_airplay_hls import MediaOrigin, Session, discover, stop, window_frames


class VideoOrigin(MediaOrigin):
    # AVPlayer probes MP4 byte ranges before opening a remote movie.
    def do_GET(self):
        if not self.headers.get('User-Agent','').startswith('Mozilla/5.0') or self.headers.get('Accept') != '*/*':
            self.send_error(403); return
        if self.path.split("?")[0] != "/clip.mp4" or "Range" not in self.headers:
            return super().do_GET()
        path = pathlib.Path(self.directory) / "clip.mp4"
        length = path.stat().st_size
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers["Range"])
        if not match or int(match[1]) >= length:
            return self.send_error(416)
        start = int(match[1])
        end = min(int(match[2]) if match[2] else length - 1, length - 1)
        self.send_response(206)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Range", f"bytes {start}-{end}/{length}")
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        with path.open("rb") as media:
            media.seek(start)
            self.wfile.write(media.read(end - start + 1))


def verify_pin(bundle, temp):
    from test_airplay import frame
    directory = pathlib.Path(temp)
    engine = subprocess.Popen([bundle / "Contents/Resources/Engines/airplay-receiver",
                               "AirScreen PIN QA", "02:40:55:50:20:32", directory / "qa.pem"],
                              env={**os.environ, "AIRSCREEN_PIN": "0037"}, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        kind, port = frame(engine.stdout)
        assert kind == "R"
        with contextlib.closing(http.client.HTTPConnection("127.0.0.1", int(port), timeout=4)) as conn:
            session = {"X-Apple-Session-ID": str(uuid.uuid4())}
            conn.request("GET", "/playback-info", headers=session)
            response = conn.getresponse()
            assert response.status == 401
            nonce = re.search(r'nonce="([^"]+)"', response.getheader("WWW-Authenticate"))[1]
            response.read()
            def digest(s):
                return hashlib.md5(s.encode()).hexdigest()
            for pin, status in [("1111", 401), ("0037", 200)]:
                value = digest(digest("phone:AirPlay:" + pin) + ":" + nonce + ":" + digest("GET:/playback-info"))
                authorization = (f'Digest username="phone", realm="AirPlay", nonce="{nonce}", '
                                 f'uri="/playback-info", response="{value}"')
                conn.request("GET", "/playback-info", headers={**session, "Authorization": authorization})
                response = conn.getresponse()
                assert response.status == status, response.status
                if status == 401:
                    nonce = re.search(r'nonce="([^"]+)"', response.getheader("WWW-Authenticate"))[1]
                response.read()
        print("PASS video control connection refused an incorrect PIN and accepted the configured PIN")
    finally:
        engine.stdin.close()
        engine.wait(timeout=4)


def main(bundle, relay_binary=None, apple_hls=False):
    with tempfile.TemporaryDirectory() as temp, contextlib.ExitStack() as stack:
        media = pathlib.Path(temp) / "media"
        media.mkdir()
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=256x144:r=12",
                        "-f", "lavfi", "-i", "sine=f=660", "-t", "24", "-c:v", "libx264", "-threads", "1",
                        "-g", "24", "-c:a", "aac", "-movflags", "+faststart", "clip.mp4"], cwd=media, check=True)
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", "clip.mp4", "-c", "copy", "-f", "hls",
                        "-hls_time", "2", "-hls_list_size", "0", "vod.m3u8"], cwd=media, check=True)
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(VideoOrigin, directory=media))
        stack.callback(server.server_close)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        stack.callback(server.shutdown)
        origin = f"http://127.0.0.1:{server.server_port}"
        name = "AirScreen Video QA " + uuid.uuid4().hex[:6]
        trace = stack.enter_context(tempfile.TemporaryFile(mode="w+"))
        process = subprocess.Popen([bundle / "Contents/MacOS/AirSreen", "-name", name, "-deviceID", str(uuid.uuid4()),
                                    "-pin", "", "-hasOpened", "YES"],
                                   env={**os.environ, "AIRSCREEN_DATA_DIRECTORY": temp, "AIRSCREEN_TRACE": "1"}, stderr=trace)
        stack.callback(stop, process)
        cases = [
            ("MP4", f"Content-Location: {origin}/clip.mp4?version=1\r\nStart-Position: 0.25\r\n".encode(), 6),
            ("HLS", {"Content-Location": origin + "/vod.m3u8?version=2", "Start-Position-Seconds": 3}, 3),
        ]
        if relay_binary:
            (media / "entry.m3u8").write_text("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=600000\nvod.m3u8?sig=abc%2B123\n")
            helper = subprocess.Popen([relay_binary, origin + "/entry.m3u8"], stdout=subprocess.PIPE, text=True)
            stack.callback(stop, helper)
            relayed = helper.stdout.readline().strip()
            with urllib.request.urlopen(relayed, timeout=5) as result:
                child = result.read().decode().strip().splitlines()[-1]
            assert child.startswith("http://127.0.0.1:") and child != origin + "/vod.m3u8"
            with urllib.request.urlopen(child, timeout=5) as result:
                assert "http://127.0.0.1:" in result.read().decode()
            cases.append(("nested HLS relay", {"Content-Location": relayed}, 0))
        for route, body, initial in cases:
            _, port = discover(name, "_airplay._tcp")
            with contextlib.closing(Session(port)) as session:
                assert not (session.request("GET", "/server-info")["features"] & 4)
                session.request("POST", "/play", body)
                state = session.until(lambda s: s.get("duration", 0) >= 23 and initial <= s.get("position", 0) < initial + 4)
                assert state["rate"] == 1
                window_frames(process.pid, 1)
                session.request("POST", "/scrub?position=10")
                session.until(lambda s: 10.5 < s.get("position", 0) < 14)
                session.request("POST", "/rate?value=0")
                session.until(lambda s: s.get("rate") == 0)
                session.request("POST", "/scrub?position=15")
                session.until(lambda s: abs(s.get("position", 0) - 15) < 0.3)
                assert "duration:" in session.request("GET", "/scrub")
                session.request("POST", "/rate?value=1")
                session.until(lambda s: s.get("position", 0) > 15.3)
                session.request("POST", "/rate?value=1.5")
                session.until(lambda s: s.get("rate") == 1.5)
                session.request("POST", "/rate?value=0")
                session.until(lambda s: s.get("rate") == 0)
                session.request("POST", "/rate?value=1")
                session.until(lambda s: s.get("rate") == 1.5)
                session.request("POST", "/stop")
            window_frames(process.pid, 0)
            print(f"PASS direct {route} with native duration, initial position, pause, seek, resume, stop", flush=True)
        _, port = discover(name, "_airplay._tcp")
        with contextlib.closing(Session(port)) as session:
            session.request("POST", "/play", {"Content-Location": "file:///sample.mp4"}, expected=400)
        window_frames(process.pid, 0)
        if apple_hls:
            # Exercise HTTPS resolution of a public child playlist without
            # relying on a specific macOS version to reject a particular CDN.
            if not relay_binary:
                raise ValueError("--apple-hls needs the relay harness")
            (media / "mixed.m3u8").write_text("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2200000\n"
                "http://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/v5/prog_index.m3u8\n")
            helper = subprocess.Popen([relay_binary, origin + "/mixed.m3u8"], stdout=subprocess.PIPE, text=True)
            stack.callback(stop, helper)
            relayed = helper.stdout.readline().strip()
            with urllib.request.urlopen(relayed, timeout=5) as result:
                child = result.read().decode().strip().splitlines()[-1]
            with urllib.request.urlopen(child, timeout=25) as result:
                variant = result.read().decode()
                assert "http://127.0.0.1:" in variant
            _, port = discover(name, "_airplay._tcp")
            with contextlib.closing(Session(port)) as session:
                session.request("POST", "/play", {"Content-Location": relayed})
                session.until(lambda s: s.get("duration", 0) > 30 and s.get("position", 0) > 1.5, timeout=90)
                session.request("POST", "/stop")
            window_frames(process.pid, 0)
            print("PASS Apple's public nested playlist played through the shared media proxy")
        trace.seek(0)
        logs = trace.read()
        assert logs.count("AirPlay first video frame ready") >= len(cases) + int(apple_hls)
        print("PASS AVPlayerLayer reported a displayable video frame in every playback case")
        print("PASS file URL refused")
        verify_pin(bundle, temp)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("bundle", type=pathlib.Path)
    parser.add_argument("relay_harness", type=pathlib.Path, nargs="?")
    parser.add_argument("--apple-hls", action="store_true", help="Exercise the media proxy with Apple's public Bip Bop test stream")
    args = parser.parse_args()
    main(args.bundle.resolve(), args.relay_harness.resolve() if args.relay_harness else None, args.apple_hls)
