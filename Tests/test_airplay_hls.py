"""Exercise the packaged receiver with two local, unprotected HLS senders."""
import argparse
import contextlib
import functools
import http.client
import http.server
import os
import pathlib
import plistlib
import re
import socket
import subprocess
import tempfile
import threading
import time
import uuid
import json
def stop(process):
    if process.poll() is None:
        process.terminate()
        try: process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()



def discover(name, service):
    query = subprocess.Popen(["dns-sd", "-L", name, service, "local."], stdout=subprocess.PIPE)
    try:
        query.wait(timeout=3)
    except subprocess.TimeoutExpired:
        query.terminate()
    raw = query.communicate(timeout=3)[0].decode()
    found = re.search(r"can be reached at (\S+):(\d+)", raw)
    if not found:
        raise RuntimeError("The QA receiver name did not resolve")
    return found[1].rstrip("."), int(found[2])


class Session:
    def __init__(self, port, host="127.0.0.1"):
        self.identifier = str(uuid.uuid4())
        self.port = port
        self.control = socket.create_connection((host, port), timeout=5)
        self.responses = self.control.makefile("rb")

    def close(self):
        self.responses.close()
        self.control.close()

    def request(self, method, path, values=None, expected=200):
        headers = {"X-Apple-Session-ID": self.identifier}
        body = b""
        if isinstance(values, bytes):
            headers["Content-Type"] = "text/parameters"
            body = values
        elif values is not None:
            headers["Content-Type"] = "application/x-apple-binary-plist"
            body = plistlib.dumps(values, fmt=plistlib.FMT_BINARY)
        headers["Content-Length"] = str(len(body))
        header_lines = "".join(f"{key}: {value}\r\n" for key, value in headers.items())
        self.control.sendall((f"{method} {path} HTTP/1.1\r\n" + header_lines + "\r\n").encode() + body)
        status = self.responses.readline()
        assert status.startswith(f"HTTP/1.1 {expected} ".encode()), (method, path, status)
        response_headers = http.client.parse_headers(self.responses)
        data = self.responses.read(int(response_headers.get("Content-Length", 0)))
        if response_headers.get("Content-Type") == "text/parameters":
            return data.decode()
        return plistlib.loads(data) if data else None

    def play(self, origin, manifest, variant, stack):
        assert self.request("GET", "/server-info")["features"] & 16
        reverse = stack.enter_context(socket.create_connection(("127.0.0.1", self.port), timeout=5))
        reverse.sendall(("POST /reverse HTTP/1.1\r\nConnection: Upgrade\r\nUpgrade: PTTH/1.0\r\n"
                         "X-Apple-Purpose: event\r\nX-Apple-Session-ID: " + self.identifier +
                         "\r\nContent-Length: 0\r\n\r\n").encode())
        stream = stack.enter_context(reverse.makefile("rb"))
        assert b"101 " in stream.readline()
        http.client.parse_headers(stream)
        self.request("POST", "/play", {"Content-Location": origin + "/master.m3u8",
                     "uuid": str(uuid.uuid4()), "clientProcName": "YouTube", "Start-Position-Seconds": 0.0})
        for name, data in [("master.m3u8", manifest), ("variant.m3u8", variant)]:
            assert stream.readline().startswith(b"POST /event HTTP/1.1")
            size = int(http.client.parse_headers(stream)["Content-Length"])
            event = plistlib.loads(stream.read(size))["request"]
            assert event["FCUP_Response_URL"] == origin + "/" + name
            reverse.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
            self.request("POST", "/action", {"type": "unhandledURLResponse", "params": {
                "FCUP_Response_URL": event["FCUP_Response_URL"], "FCUP_Response_StatusCode": 200,
                "FCUP_Response_RequestID": event["FCUP_Response_RequestID"], "FCUP_Response_Data": data}})

    def until(self, predicate, timeout=12):
        deadline = time.monotonic() + timeout
        state = {}
        while time.monotonic() < deadline:
            state = self.request("GET", "/playback-info") or {}
            if predicate(state):
                return state
            time.sleep(0.2)
        raise RuntimeError(f"AirPlay playback state did not converge: {state}")


class MediaOrigin(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def disjoint(frames):
    for i, (x, y, width, height) in enumerate(frames):
        for bx, by, bw, bh in frames[i+1:]:
            if min(x + width, bx + bw) - max(x, bx) > 1 and min(y + height, by + bh) - max(y, by) > 1:
                return False
    return True


def window_frames(pid, count, restored_to=None):
    deadline = time.monotonic() + 5
    stable_since, previous = time.monotonic(), []
    while time.monotonic() < deadline:
        windows = json.loads(subprocess.check_output([pathlib.Path(__file__).resolve().parents[1] / ".build/native/window-info"]))
        frames = [(b["X"], b["Y"], b["Width"], b["Height"]) for window in windows
                  if window.get("kCGWindowOwnerPID") == pid and window.get("kCGWindowLayer") == 0
                  for b in [window["kCGWindowBounds"]]]
        frames.sort()
        if frames != previous:
            previous, stable_since = frames, time.monotonic()
        restored = restored_to is None or (len(frames) == 1 and
                    all(abs(a - b) < 2 for a, b in zip(restored_to, frames[0])))
        if len(frames) == count and disjoint(frames) and restored and time.monotonic() - stable_since >= 0.2:
            return frames
        time.sleep(0.1)
    raise RuntimeError(f"Expected {count} settled, nonoverlapping windows; got {frames}, expected restore {restored_to}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=pathlib.Path)
    args = parser.parse_args()
    bundle = args.app.resolve() / "Contents"
    with tempfile.TemporaryDirectory() as temp, contextlib.ExitStack() as stack:
        root = pathlib.Path(temp)
        media = root / "media"
        media.mkdir()
        origin_server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(MediaOrigin, directory=media))
        stack.callback(origin_server.server_close)
        threading.Thread(target=origin_server.serve_forever, daemon=True).start()
        stack.callback(origin_server.shutdown)
        origin = f"http://127.0.0.1:{origin_server.server_port}"
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=256x144:rate=12",
                        "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-t", "36", "-c:v", "libx264",
                        "-threads", "1", "-g", "24", "-c:a", "aac", "-f", "hls", "-hls_time", "2", "-hls_list_size", "0",
                        "-hls_base_url", origin + "/", "variant.m3u8"], cwd=media, check=True)
        variant = (media / "variant.m3u8").read_bytes()
        manifest = ("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=400000,RESOLUTION=256x144\n" +
                    origin + "/variant.m3u8\n").encode()
        name = "AirScreen HLS QA " + uuid.uuid4().hex[:6]
        identity = uuid.uuid4()
        env = {**os.environ, "AIRSCREEN_DATA_DIRECTORY": temp}
        process = subprocess.Popen([bundle/"MacOS/AirSreen", "-name", name, "-deviceID", str(identity),
                                    "-hasOpened", "YES"], env=env)
        stack.callback(stop, process)
        sessions = []
        original = None
        for index in range(2):
            _, port = discover(name, "_airplay._tcp")
            session = Session(port)
            stack.callback(session.close)
            assert all(previous.port != session.port for previous in sessions)
            session.play(origin, manifest, variant, stack)
            state = session.until(lambda s: s.get("duration", 0) >= 35 and s.get("position", 0) > 0.3)
            print(f"PASS session {index+1} playing generated HLS, duration {state['duration']:.1f}s", flush=True)
            sessions.append(session)
            frames = window_frames(process.pid, index + 1)
            if index == 0:
                original = frames[0]
            else:
                print("PASS both sessions automatically tiled without overlap")
        first, second = sessions
        first.request("POST", "/rate?value=0")
        paused = first.until(lambda s: s.get("rate") == 0)
        second_start = second.until(lambda s: s.get("rate") == 1)["position"]
        second.until(lambda s: s.get("position", 0) > second_start + 0.6)
        still = first.request("GET", "/playback-info")
        assert abs(still["position"] - paused["position"]) < 0.2
        first.request("POST", "/scrub?position=18")
        first.until(lambda s: abs(s.get("position", 0) - 18) < 1)
        first.request("POST", "/rate?value=1")
        first.until(lambda s: s.get("rate") == 1 and s.get("position", 0) > 18.4)
        first.request("POST", "/stop")
        assert first.responses.read(1) == b"", "first session did not shut down"
        continued_at = second.request("GET", "/playback-info")["position"]
        second.until(lambda s: s.get("rate") == 1 and s.get("position", 0) > continued_at + 0.4)
        window_frames(process.pid, 1, restored_to=original)
        print("PASS surviving session restored its single-window layout")
        second.request("POST", "/stop")
        assert second.responses.read(1) == b"", "second session did not shut down"
        print("PASS independent pause, seek, resume and stop across two AirPlay HLS sessions")


if __name__ == "__main__":
    main()
