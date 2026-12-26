"""Makes the songs, serves them on 127.0.0.1 to the scenarios that stream, and
runs queue_test's scenarios one after another. Song k is a tone in Punch's band k + 1: quiet,
then loud from the middle, then 20 ms louder still, to know its very end by."""

import http.server
import math
import os
import re
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path

binary, capture, folder = sys.argv[1], sys.argv[2], Path(sys.argv[3])
SECONDS, TONES = 1.2, [250, 1200, 6000]


def song(name, k, rate, seconds=SECONDS):
    n, mark = int(rate * seconds), int(rate * 0.020)
    frames = bytearray()
    for i in range(n):
        level = 0.9 if i >= n - mark else 0.4 if i >= n // 2 else 0.05
        x = level * math.sin(2 * math.pi * TONES[k] * i / rate)
        frames += struct.pack("<ff", x, x)
    head = struct.pack("<IHHIIHH", 16, 3, 2, rate, rate * 8, 8, 32)
    (folder / name).write_bytes(b"RIFF" + struct.pack("<I", 36 + len(frames)) + b"WAVEfmt " + head
                                + b"data" + struct.pack("<I", len(frames)) + frames)


for k in range(3):
    song(f"{k}.wav", k, 48000)
song("0long.wav", 0, 48000, 3)
song("other.wav", 1, 44100)
song("long.wav", 1, 48000, 8)
# Compressed, as streams are: AVPlayer plays silence where a WAV has not come.
subprocess.run(["ffmpeg", "-loglevel", "error", "-i", folder / "long.wav", folder / "long.mp3"], check=True)
song("aac.wav", 1, 44100)
subprocess.run(["ffmpeg", "-loglevel", "error", "-i", folder / "aac.wav", "-c:a", "aac", "-b:a", "192k", folder / "ffmpeg.m4a"], check=True)
subprocess.run(["afconvert", folder / "aac.wav", folder / "apple.m4a", "-f", "m4af", "-d", "aac", "-b", "192000"], check=True)
stop, go = threading.Event(), threading.Event()


class Songs(http.server.BaseHTTPRequestHandler):
    """just_audio's /id route. /id/stall.mp3 comes at 1.5 times its speed, and
    not past 3 s of 8 until somebody asks for /id/go."""

    def do_GET(self):
        name = Path(self.path).name
        if name == "go":
            go.set()
        data = (folder / ("0.wav" if name == "go" else name.replace("stall", "long"))).read_bytes()
        first, last = 0, len(data) - 1
        asked = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
        if asked:
            first, last = int(asked[1]), min(int(asked[2] or last), last)
        self.send_response(206 if asked else 200)
        if asked:
            self.send_header("Content-Range", f"bytes {first}-{last}/{len(data)}")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", "audio/mpeg" if name.endswith("mp3") else "audio/wav")
        self.send_header("Content-Length", str(last - first + 1))
        self.end_headers()
        try:
            # AVPlayer looks at the end of a file before it plays.
            held, step = len(data) * 3 // 8, len(data) // 80
            if name.startswith("stall") and first < held < last:
                while first < held and not stop.is_set():
                    self.wfile.write(data[first:first + step])
                    first += step
                    time.sleep(0.1 / 1.5)
                while not (go.wait(0.1) or stop.is_set()):
                    pass
            self.wfile.write(data[first:last + 1])
        except (ConnectionResetError, BrokenPipeError):
            pass

    def log_message(self, *args):
        pass


# By name only: aac-end. It fails: the end of ffmpeg's AAC is cut (docs/LOG_5.3_FIXES.md, IC4).
names = sys.argv[4:] or ["plain", "effects", "loud", "mixed", "mixed-streams", "streams", "to-stream",
                         "from-stream", "stall", "skip", "seek", "pause",
                         "repeat-one", "repeat-all", "edit", "late-edit", "teardown", "two-players", "aac"]
failed = []


def run(name, base="none"):
    env = {**os.environ, "DYLD_INSERT_LIBRARIES": capture}
    if subprocess.run([binary, name, str(folder), base], env=env, timeout=60).returncode:
        failed.append(name)


for name in names:
    if "stream" not in name and name != "stall":
        run(name)
        continue
    stop.clear()
    go.clear()
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Songs) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        run(name, f"http://127.0.0.1:{server.server_port}/id/")
        stop.set()
        server.shutdown()
print("Failed: " + ", ".join(failed) if failed else "All passed")
sys.exit(bool(failed))
