"""Generate independent Annex B and AAC packet fixtures with the system FFmpeg."""
import pathlib
import re
import struct
import subprocess
import sys

folder = pathlib.Path(sys.argv[1])
def encode(args):
    return subprocess.check_output(["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", *args, "pipe:1"])
video = encode(["-f", "lavfi", "-i", "testsrc2=s=320x180:r=24", "-frames:v", "24",
                "-c:v", "libx264", "-threads", "1", "-bf", "0", "-g", "12",
                "-x264-params", "aud=1", "-f", "h264"])
audio = encode(["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100", "-t", "1",
                "-ac", "2", "-c:a", "aac", "-f", "adts"])
frames = []
starts = [m.start() for m in re.finditer(rb'\x00\x00\x00\x01\x09', video)] + [len(video)]
for i, (a, b) in enumerate(zip(starts, starts[1:])):
    frames.append((i * 10**9 // 24, b'V', 0, video[a:b]))
pos = count = 0
while pos < len(audio):
    h = audio[pos:pos+7]
    size = ((h[3] & 3) << 11) | (h[4] << 3) | (h[5] >> 5)
    assert h[0] == 255 and size > 7
    frames.append((count * 1024 * 10**9 // 44100, b'A', 4, audio[pos+7:pos+size]))
    pos += size
    count += 1
with (folder / "frames.bin").open("wb") as f:
    for timestamp, kind, codec, payload in sorted(frames):
        f.write(struct.pack(">cB2xIQ", kind, codec, len(payload), timestamp) + payload)
