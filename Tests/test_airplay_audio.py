"""Use Apple's encoder and decoder to check the two AirPlay audio formats."""
import array
import json
import pathlib
import struct
import subprocess
import sys
import tempfile


def encode_and_read(folder, fourcc, size, codec):
    encoded = folder / f"{fourcc}.m4a"
    subprocess.run(["afconvert", "-f", "m4af", "-d", f"{fourcc}@44100#{size}",
                    folder / "tone.wav", encoded], check=True)
    packets = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_packets",
        "-show_entries", "packet=pos,size,duration", "-of", "json", encoded]))["packets"]
    assert int(packets[1]["duration"]) == size
    data = encoded.read_bytes()
    frames = []
    for number, packet in enumerate(packets):
        position, length = int(packet["pos"]), int(packet["size"])
        pts = number * size * 1_000_000_000 // 44100
        frames.append((pts, b"A", codec, data[position:position+length]))
    return frames


def reference_video(folder):
    subprocess.run([sys.executable, pathlib.Path(__file__).with_name("make_media.py"), folder], check=True)
    with (folder / "frames.bin").open("rb") as source:
        while header := source.read(16):
            kind, codec, length, pts = struct.unpack(">cB2xIQ", header)
            data = source.read(length)
            if kind == b"V":
                yield (pts, kind, codec, data)


def verify_tone(movie, wav):
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@44100", movie, wav], check=True)
    pcm = subprocess.check_output(["ffmpeg", "-nostdin", "-v", "error", "-i", wav, "-map", "0:a:0",
                                   "-f", "s16le", "-ac", "1", "-ar", "44100", "pipe:1"])
    samples = array.array("h", pcm)[4410:26460]
    assert len(samples) == 22050 and max(samples) > 1000
    rises = sum(a <= 0 < b for a, b in zip(samples, samples[1:]))
    assert abs(rises * 2 - 660) <= 4, f"Decoded tone measured {rises*2} Hz"


def main():
    harness = pathlib.Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as temp:
        folder = pathlib.Path(temp)
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=44100",
                        "-t", "1", "-ac", "2", "-c:a", "pcm_s16le", folder / "tone.wav"], check=True)
        video = list(reference_video(folder))
        for fourcc, samples, codec in [("aace", 480, 8), ("alac", 352, 2)]:
            frames = encode_and_read(folder, fourcc, samples, codec)
            if fourcc == "aace":
                frames.extend(video)
            wire, movie = folder / (fourcc + ".bin"), folder / (fourcc + ".mov")
            with wire.open("wb") as output:
                for pts, kind, fmt, data in sorted(frames):
                    output.write(struct.pack(">cB2xIQ", kind, fmt, len(data), pts) + data)
            subprocess.run([harness, wire, movie, "original" if fourcc == "aace" else "audio-only"], check=True)
            verify_tone(movie, folder / (fourcc + ".wav"))
            print(f"PASS {fourcc}, {samples} frames/packet: decoded recording contains the original 660 Hz tone", flush=True)


if __name__ == "__main__":
    main()
