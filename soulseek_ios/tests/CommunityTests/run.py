"""Run CommunityTests against a fresh, network-confined Soulfind on macOS."""

import argparse
from pathlib import Path
import socket
import subprocess
import tempfile
import time

here = Path(__file__).resolve().parent
parser = argparse.ArgumentParser()
parser.add_argument("soulfind", type=Path)
parser.add_argument("--port", default=48264, type=int)
args = parser.parse_args()
policy = '(version 1)(allow default)(deny network*)(allow network-bind (local ip "*:*"))(allow network-inbound (local tcp "localhost:*"))(allow network-outbound (remote tcp "localhost:*"))'
sandbox = ["sandbox-exec", "-p", policy]
with tempfile.TemporaryDirectory() as folder:
    server = subprocess.Popen(sandbox + [str(args.soulfind.resolve()), "-p", str(args.port), "-d", folder + "/server.db"],
                              cwd=folder, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for attempt in range(50):
            if server.poll() is not None:
                raise RuntimeError("Local Soulfind could not start")
            try:
                with socket.create_connection(("127.0.0.1", args.port), 0.2):
                    break
            except OSError:
                time.sleep(.1)
        subprocess.run(sandbox + ["dotnet", str(here / "bin/Debug/net11.0/CommunityTests.dll"), str(args.port)],
                       cwd=folder, check=True, timeout=90)
    finally:
        server.terminate()
        server.wait(5)
