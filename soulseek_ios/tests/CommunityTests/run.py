"""Run CommunityTests against a fresh, network-confined Soulfind on macOS."""

import argparse
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parents[2] / "soulseek_engine/tools/TestPeer"))
from fixture_account import seed_one_day
parser = argparse.ArgumentParser()
parser.add_argument("soulfind", type=Path)
parser.add_argument("--port", default=48264, type=int)
parser.add_argument("--wishlist", action="store_true", help="Wait for Soulfind's two-minute interval on a privileged local account")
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
        if args.wishlist:
            seed_one_day(Path(folder) / "server.db", "iphonefixture", "local-test")
        subprocess.run(sandbox + ["dotnet", str(here / "bin/Debug/net11.0/CommunityTests.dll"), str(args.port)] + (["--wishlist"] if args.wishlist else []),
                       cwd=folder, check=True, timeout=220)
    finally:
        server.terminate()
        server.wait(5)
