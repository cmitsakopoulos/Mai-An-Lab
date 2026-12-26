"""The iPhone's live bitrate and its clock after a seek, against known timings.

A synthetic song says its own time by its pitch; ffprobe counts its packets.
Each case plays on macOS's AVFoundation, from a file or from a loopback server
that answers like just_audio's proxy and notes every byte sent. Nothing else
is contacted. Run by test_bitrate.sh.
"""

import http.server
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

probe, player, folder = sys.argv[1], sys.argv[2], Path(sys.argv[3])
SEEK = 45
SPEED = 4  # a slow link, in times the song's own average bitrate
sent = {}

subprocess.run(
    ["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i",
     # A burst, a long quiet part, then noise that comes and goes: the bitrate
     # moves a lot, and half the time is not half the file.
     "aevalsrc='0.3*sin(2*PI*(1000*t+7.5*t*t))|0.5*(random(0)*2-1)*(between(t,2,5)+gte(t,30)*lt(mod(t,13),9))':s=44100:d=80",
     "-c:a", "pcm_s16le", folder / "song.wav"], check=True)
encoders = {
    "mp3": ["-c:a", "libmp3lame", "-q:a", "2", "-joint_stereo", "0"],
    "flac": ["-c:a", "flac"],
    "aac": ["-c:a", "aac", "-q:a", "1", "-f", "adts"],
    "m4a": ["-c:a", "aac", "-q:a", "1"],
}
jobs = [subprocess.Popen(["ffmpeg", "-loglevel", "error", "-i", folder / "song.wav", *args, folder / f"song.{ext}"])
        for ext, args in encoders.items()]
assert not any(job.wait() for job in jobs)


def packets(ext):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "packet=pts_time,duration_time,size", "-of", "csv=p=0",
         folder / f"song.{ext}"], capture_output=True, text=True, check=True).stdout.split()
    rows = [[float(v) for v in line.split(",")[:3]] for line in out]
    base = rows[0][0]
    return [(at - base, length, size) for at, length, size in rows]


def true_rate(rows, clock):
    heard = [(length, size) for at, length, size in rows if clock - 2 < at + length and at + length <= clock]
    return sum(s for _, s in heard) * 8 / sum(d for d, _ in heard)


class Source(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        path, _, case = self.path.partition("?")
        data = (folder / f"song.{path.rsplit('.')[-1]}").read_bytes()
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        first = int(match[1]) if match else 0
        last = min(int(match[2]), len(data) - 1) if match and match[2] else len(data) - 1
        self.send_response(206 if match else 200)
        if match:
            self.send_header("Content-Range", f"bytes {first}-{last}/{len(data)}")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", {"mp3": "audio/mpeg", "flac": "audio/flac", "m4a": "audio/mp4"}[path.rsplit(".")[-1]])
        self.send_header("Content-Length", str(last - first + 1))
        self.end_headers()
        speed = SPEED * len(data) / 80 if case.startswith("slow") else 100_000_000
        at, begun = first, time.time()
        try:
            while at <= last:
                piece = data[at:min(last + 1, at + 16384)]
                self.wfile.write(piece)
                at += len(piece)
                time.sleep(max(0, (at - first) / speed - (time.time() - begun)))
        except OSError:
            self.close_connection = True
        sent.setdefault(case, []).append((first, at))

    def log_message(self, *args):
        pass


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass  # the player hangs up when it seeks


server = Server(("127.0.0.1", 0), Source)
threading.Thread(target=server.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{server.server_port}/id/song"

# name: where, precise timing, whether clock and answer must be right
cases = {
    "file mp3, precise": (folder / "song.mp3", 1, True),
    "file flac, precise": (folder / "song.flac", 1, True),
    "file aac, precise": (folder / "song.aac", 1, True),
    "file m4a": (folder / "song.m4a", 0, True),
    "file mp3, as before": (folder / "song.mp3", 0, False),
    "file flac, as before": (folder / "song.flac", 0, False),
    "stream mp3, whole here": (f"{base}.mp3?here", 1, True),
    "stream flac, whole here": (f"{base}.flac?hereflac", 1, True),
    "stream m4a, slow link": (f"{base}.m4a?slowm4a", 0, True),
    "stream mp3, slow link": (f"{base}.mp3?slow", 0, False),
    "stream mp3, slow link, precise": (f"{base}.mp3?slowprecise", 1, True),
}
running = {name: subprocess.Popen([probe, str(where), str(precise), str(SEEK)], stdout=subprocess.PIPE, text=True)
           for name, (where, precise, _) in cases.items()}
asking = subprocess.Popen([player, folder / "song.mp3", folder / "song.flac"], stdout=subprocess.PIPE, text=True)
rows = {ext: packets(ext) for ext in encoders}
failed = False
for name, (where, _, exact) in cases.items():
    out, _ = running[name].communicate(timeout=70)
    result = {line.split()[0]: [float(v) for v in line.split()[1:]] for line in out.splitlines()}
    if running[name].returncode or "again" not in result:
        failed = True
        print(f"FAILED {name}: exit {running[name].returncode}\n{out}")
        continue
    packs = rows[re.search(r"song\.(\w+)", str(where))[1]]
    start, after = result["start"], result["after"]
    off = after[1] - after[0]
    early = result["early"]
    # Half a second is the least it speaks for; a busy Mac may ask later.
    ok = (early[2] == 0 or early[0] >= SEEK + 0.5) and result["again"][2] == 0
    if exact:
        ok &= all(abs(said / true_rate(packs, clock) - 1) < 0.04 for clock, _, said in (start, after))
        ok &= abs(off) < 0.06
    else:
        # How far off differs from run to run. It must say it doesn't know.
        ok &= start[2] == 0 and after[2] == 0
    failed |= not ok
    print(f"{'ok    ' if ok else 'FAILED'} {name:31} sound off the clock by {off:+7.2f} s; "
          f"start {start[2] / 1000:6.1f} of {true_rate(packs, start[0]) / 1000:6.1f} kbps, "
          f"after {after[2] / 1000:6.1f} of {true_rate(packs, after[0]) / 1000:6.1f}; seek took {result['wait'][0]:.2f} s")
    if not ok:
        print(out)
out, _ = asking.communicate(timeout=70)
failed |= asking.returncode != 0
print(f"The plugin's player: {'FAILED' if asking.returncode else 'ok'}\n{out}")
server.shutdown()
for case, ranges in sorted(sent.items()):
    print(f"sent {case}: {sum(b - a for a, b in ranges)} bytes in {len(ranges)} requests")
sys.exit(failed)
