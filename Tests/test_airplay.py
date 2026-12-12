"""Check the packaged AirPlay service over Bonjour and a real TCP socket."""
import os
import pathlib
import plistlib
import socket
import struct
import subprocess
import sys
import tempfile
import time
import uuid


def frame(stream):
    header = stream.read(16)
    if len(header) != 16:
        raise RuntimeError("receiver closed output before sending a complete frame")
    kind, codec, size, timestamp = struct.unpack(">BB2xIQ", header)
    return chr(kind), stream.read(size)


def resolve(name, kind, port):
    # -L remains subscribed to changes after reporting the initial result.
    lookup = subprocess.Popen(["/usr/bin/dns-sd", "-L", name, kind, "local."],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        stdout, _ = lookup.communicate(timeout=3)
    except subprocess.TimeoutExpired:
        lookup.terminate()
        stdout, _ = lookup.communicate(timeout=4)
    assert (":" + str(port) + " ").encode() in stdout, stdout.decode(errors="replace")


def request(port, method, path):
    with socket.create_connection(("127.0.0.1", port), timeout=4) as conn:
        conn.sendall(f"{method} {path} RTSP/1.0\r\nCSeq: 1\r\n\r\n".encode())
        r = conn.makefile("rb")
        status = r.readline()
        assert b"200 OK" in status, status
        headers = {}
        while True:
            line = r.readline()
            if line in (b"\r\n", b""): break
            key, value = line.decode().split(":", 1)
            headers[key.lower()] = value.strip()
        return headers, r.read(int(headers.get("content-length", 0)))


def start(exe, name, key):
    return subprocess.Popen([exe, name, "02:40:55:10:20:30", key],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE)


def main():
    exe = os.path.abspath(sys.argv[1])
    with tempfile.TemporaryDirectory() as folder:
        key = str(pathlib.Path(folder) / "test.pem")
        first_key = None
        for label in ("AirScreen QA ", "测试会议室 "):
            name = label + uuid.uuid4().hex[:7]
            p = start(exe, name, key)
            try:
                kind, raw_port = frame(p.stdout)
                assert kind == "R", kind
                port = int(raw_port)
                resolve(name, "_airplay._tcp", port)
                resolve("024055102030@" + name, "_raop._tcp", port)
                headers, _ = request(port, "OPTIONS", "*")
                assert "SETUP" in headers["public"]
                _, body = request(port, "GET", "/info")
                info = plistlib.loads(body)
                assert info["name"] == name, info.get("name")
                assert info["deviceID"].lower() == "02:40:55:10:20:30"
                assert len(info["pk"]) == 32
                if first_key is not None: assert info["pk"] == first_key
                first_key = info["pk"]
                p.stdin.write(b"withdraw\n")
                p.stdin.flush()
                while frame(p.stdout)[0] != "W": pass
                assert request(port, "OPTIONS", "*")[0]["public"] == headers["public"]
                print("PASS Bonjour AirPlay/RAOP, RTSP OPTIONS, binary /info and listener continuity:", name)
            finally:
                p.stdin.close()
                p.wait(timeout=5)
    print("PASS renamed identity, persistent pairing key and parent-pipe shutdown")


if __name__ == "__main__":
    main()
