"""Serve just_audio's /id route with part of the track permanently unavailable."""

import http.server
import re
import subprocess
import sys
import threading
from pathlib import Path


data = Path(sys.argv[1]).read_bytes()
stop = threading.Event()
seek_ranges = []


class Source(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/id/slow":
            stop.wait()
            return
        if self.path != "/id/music":
            self.send_error(404)
            return
        length = len(data)
        header = self.headers.get("Range")
        first, last = 0, length - 1
        if header:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", header)
            if not match:
                self.send_error(416)
                return
            first = int(match[1])
            if match[2]:
                last = min(int(match[2]), last)
            if first > last:
                self.send_error(416)
                return
        self.send_response(206 if header else 200)
        if header:
            self.send_header("Content-Range", f"bytes {first}-{last}/{length}")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", "audio/flac")
        self.send_header("Content-Length", str(last - first + 1))
        self.end_headers()
        # Withhold the middle third even when AVPlayer requests through EOF.
        # A seek into the final third can proceed on a new range connection.
        end = last + 1
        if first < length * 2 // 3:
            end = min(end, length // 3)
        elif first < length * 9 // 10:
            seek_ranges.append(first)
        try:
            if first < end:
                self.wfile.write(data[first:end])
            if end <= last:
                stop.wait()
        except (ConnectionResetError, BrokenPipeError):
            pass

    def log_message(self, *args):
        pass


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Source) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        subprocess.run([*sys.argv[2:], f"http://127.0.0.1:{server.server_port}"], check=True, timeout=80)
        assert seek_ranges, "player did not request the seek destination"
    finally:
        stop.set()
        server.shutdown()
