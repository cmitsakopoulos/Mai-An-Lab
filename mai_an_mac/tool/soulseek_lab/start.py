#!/usr/bin/env python3
"""Start a private Soulfind, a sharing peer and the opt-in TLS Companion."""
import argparse
import base64
import ipaddress
import json
import os
import re
import sys
from pathlib import Path
import signal
import secrets
import socket
import stat
import subprocess as sp
import time

ROOT = Path(__file__).resolve().parents[3]
TOOL = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--soulfind", type=Path, required=True)
parser.add_argument("--share", type=Path, required=True)
parser.add_argument("--bind", default="127.0.0.1", type=ipaddress.IPv4Address)
parser.add_argument("--identity", type=Path, help="private TLS directory to reuse for repeat phone runs")
parser.add_argument("--work", type=Path, required=True, help="new directory for this run")
parser.add_argument("--exercise-loss", action="store_true",
                    help="run the automated containment and loss/replacement tests and exit")
args = parser.parse_args()
if not (args.bind.is_loopback or args.bind in ipaddress.ip_network("10.0.0.0/8") or
        args.bind in ipaddress.ip_network("172.16.0.0/12") or
        args.bind in ipaddress.ip_network("192.168.0.0/16")):
    parser.error("Select loopback or the Mac's private LAN address.")
args.work.mkdir(mode=0o700, parents=True, exist_ok=False)
work = args.work.resolve()
share = work / "staged"
share.mkdir()
# Snapshot only explicitly selected regular files. Never follow symlinks.
for file in sorted(args.share.iterdir()):
    if file.is_symlink() or not file.is_file() or file.suffix.lower() != ".wav":
        continue
    if not (0 < file.stat().st_size <= 4 * 1024 * 1024) or "\\" in file.name:
        continue
    if len(list(share.iterdir())) >= 16:
        break
    with os.fdopen(os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as source:
        if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
            continue
        data = source.read(4 * 1024 * 1024 + 1)
        if 0 < len(data) <= 4 * 1024 * 1024:
            (share / file.name).write_bytes(data)
if not list(share.iterdir()):
    parser.error("Select a folder containing a permitted WAV of at most 4 MiB")
for port in (47360, 47361, 47362, 47363, 47367, 47368):
    with socket.socket() as check:
        check.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        check.bind(("127.0.0.1", port))
        check.listen()
sp.run(["go", "build", "-o", work / "wg-fixture", "."], cwd=TOOL / "tunnel", check=True)
tools = ROOT / "soulseek_engine/tools"
for project in ("TestPeer", "CompanionLab"):
    sp.run(["dotnet", "build", tools / project, "-c", "Release"], check=True)
sp.run(["dart", "pub", "get"], cwd=ROOT / "mai_an_mac", check=True)
identity = args.identity.resolve() if args.identity else work
identity.mkdir(mode=0o700, parents=True, exist_ok=True)
if identity.stat().st_uid != os.getuid() or identity.stat().st_mode & 0o077:
    parser.error("Use an owner-only TLS directory (mode 0700)")
cert = identity / "cert.pem"
if not cert.exists() and not (identity / "key.pem").exists():
    sp.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30",
            "-subj", "/CN=Mai-An local test", "-addext", f"subjectAltName=IP:{args.bind}",
            "-keyout", "key.pem", "-out", "cert.pem"], cwd=identity, check=True, stderr=sp.DEVNULL)
sp.run(["openssl", "verify", "-CAfile", cert, "-verify_ip", str(args.bind), cert], check=True)
sp.run(["openssl", "x509", "-in", "cert.pem", "-outform", "DER", "-out", "cert.der"],
       cwd=identity, check=True)
(work / "phone.json").write_text(json.dumps({
    "COMPANION_LAB_HOST": str(args.bind),
    "COMPANION_LAB_CERT": base64.b64encode((identity/"cert.der").read_bytes()).decode()
}))
env = {**os.environ, "DOTNET_ROLL_FORWARD": "Major", "DOTNET_EnableDiagnostics": "0"}
sandbox = ["/usr/bin/sandbox-exec", "-f", TOOL / "loopback.sb"]
children = []
def launch(label, cmd):
    log = open(work / (label + ".log"), "wb")
    try:
        proc = sp.Popen(cmd, cwd=work, env=env, stdin=sp.DEVNULL, stdout=log,
                        stderr=sp.STDOUT, start_new_session=True)
    finally:
        log.close()
    children.append(proc)
    return proc
def wait_for(label, marker, proc):
    for _ in range(400):
        log = (work / (label + ".log")).read_text(errors="replace")
        if marker in log:
            return log
        if proc.poll() is not None:
            raise RuntimeError(f"{label} exited. See {work}/{label}.log")
        time.sleep(0.1)
    raise RuntimeError(f"Timed out starting {label}. See {work}/{label}.log")
def stop(*_):
    raise SystemExit(0)
signal.signal(signal.SIGTERM, stop)
try:
    def dll(project):
        return tools / project / "bin/Release/net10.0" / (project + ".dll")
    def start_tunnel(label="wireguard"):
        env["MAIAN_TUNNEL_KEY"] = secrets.token_hex(24)
        pending = work / "new-generation"
        pending.write_text(env["MAIAN_TUNNEL_KEY"])
        link = launch(label, sandbox + [work / "wg-fixture"])
        wait_for(label, "WireGuard fixture ready", link)
        pending.replace(work / "generation")
        return link
    def start_peer(label="peer"):
        verify = ["--verify-lab-share", work / "upload"] if args.exercise_loss and label == "peer" else []
        peer = launch(label, sandbox + ["dotnet", dll("TestPeer"), "share", "--server", "127.0.0.1:47361",
                      "--user", "maian_lab_peer", "--pass", "local-fixture-only", "--listen", "47362",
                      "--dir", share, *verify])
        wait_for(label, "logged in", peer)
        return peer
    def start_server():
        server = launch("soulfind", sandbox + [args.soulfind.resolve(), "-d", work/"server.db", "-p", "47361"])
        for _ in range(100):
            if server.poll() is not None:
                raise RuntimeError(f"Soulfind exited. See {work}/soulfind.log")
            try:
                with socket.create_connection(("127.0.0.1", 47361), 0.1):
                    break
            except OSError:
                time.sleep(0.1)
        return server
    tunnel = start_tunnel()
    server = start_server()
    peer = start_peer()
    gateway = launch("companion", ["dart", "run", TOOL/"host.dart", work/"home", identity,
                    dll("CompanionLab"), share, str(args.bind), work/"generation"])
    ready = wait_for("companion", "Pairing PIN:", gateway).strip()
    print(ready, flush=True)
    print(f"Phone build settings: {work}/phone.json", flush=True)
    if args.exercise_loss:
        # The same immutable policy is embedded in the engine before login.
        sp.run(["/usr/bin/sandbox-exec", "-f", TOOL / "engine.sb", sys.executable, TOOL / "check_network.py"], check=True)
        marker = work / "cut"
        tone = share / "Companion tone.wav"
        if not tone.is_file():
            raise ValueError("This test expects Companion tone.wav in the selected folder.")
        pin = re.search(r"Pairing PIN: (\d+)", ready).group(1)
        test = sp.Popen(["flutter", "test", "--no-pub", "--reporter", "expanded",
                         f"--dart-define-from-file={work}/phone.json", f"--dart-define=LAB_TEST_PIN={pin}",
                         f"--dart-define=LAB_EXPECT_WAV={tone}", f"--dart-define=LAB_CUT_MARKER={marker}",
                         "test/companion_soulseek_lab_test.dart"], cwd=ROOT / "mai_an_flutter",
                         start_new_session=True)
        children.append(test)
        deadline = time.monotonic() + 150
        while not marker.exists() and test.poll() is None and time.monotonic() < deadline:
            time.sleep(0.05)
        if not marker.exists():
            raise RuntimeError("The controller did not reach a live transfer.")
        # Replace the actual VPN endpoints while the server and TLS controller
        # stay up. The old engine loses its server socket and its proxy key.
        tunnel.terminate()
        tunnel.wait(timeout=5)
        peer.terminate()
        peer.wait(timeout=5)
        previous_key = env["MAIAN_TUNNEL_KEY"].encode()
        tunnel = start_tunnel("wireguard-next")
        peer = start_peer("peer-next")
        # A late socket from the previous engine generation cannot use the
        # replacement, even though its loopback IP and port are identical.
        with socket.create_connection(("127.0.0.1", 47367), 2) as probe:
            stream = probe.makefile("rb")
            probe.sendall(bytes([5, 1, 2]))
            if stream.read(2) != bytes([5, 2]):
                raise RuntimeError("Proxy did not require generation authentication")
            probe.sendall(bytes([1, 7]) + b"fixture" + bytes([len(previous_key)]) + previous_key)
            if stream.read(2) != bytes([1, 1]):
                raise RuntimeError("Replacement accepted a stale generation")
        print("Replacement refused the previous tunnel credential.", flush=True)
        marker.with_suffix(".replaced").touch()
        if test.wait(timeout=90) != 0:
            raise RuntimeError("The controller loss/replacement check failed.")
        forwarded = (work / "wireguard.log").read_text()
        for port in (47361, 47362, 47363):
            if f"Forwarded WireGuard TCP to loopback port {port}" not in forwarded:
                raise RuntimeError(f"No tunnel forward observed for {port}")
    else:
        print("On your Mac, open Soulseek Pairing Code to see the current iPhone preview code.", flush=True)
        with (work / "companion.log").open() as updates:
            updates.seek(len(ready.encode()) + 1)
            while all(p.poll() is None for p in children):
                for line in updates:
                    if line.startswith("Pairing PIN: "):
                        print(line.rstrip(), flush=True)
                time.sleep(0.2)
        raise RuntimeError(f"A fixture process exited. See logs in {work}")
finally:
    for proc in reversed(children):
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGTERM)
    for proc in reversed(children):
        try:
            proc.wait(timeout=3)
        except sp.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
