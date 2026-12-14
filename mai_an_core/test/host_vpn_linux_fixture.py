"""Run in a disposable Linux VM: unshare -mn python3 host_vpn_linux_fixture.py DART ENTRY.

DART ENTRY can be dartvm plus a compiled kernel snapshot, or dart plus the
Dart fixture source. The VM needs iproute2, Python 3, a writable TUN device,
and mount/unshare capability. Use --release-bin /path/to/compiled/fixture to
run a staged job with ordinary user privileges and no usable system Python.
Neither namespace has an external interface.
"""
import ctypes
import fcntl
import http.server
import json
import os
from pathlib import Path
import select
import signal
import socket
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading
import time


def run(*args):
    subprocess.run(args, check=True)


def tunnel(name, local, flags=0x1001):
    fd = os.open("/dev/net/tun", os.O_RDWR)
    fcntl.ioctl(fd, 0x400454ca, struct.pack("16sH", name.encode(), flags))
    run("ip", "addr", "add", local + "/24", "dev", name)
    run("ip", "link", "set", name, "up")
    return fd


def serve(control):
    if ctypes.CDLL(None).unshare(0x40000000) != 0:  # CLONE_NEWNET
        raise OSError("Peer network namespace required")
    fd = tunnel("peer0", "10.42.0.2")
    dns = socket.socket()
    dns.bind(("10.42.0.2", 53))
    dns.listen()

    def answer():
        while True:
            conn, _ = dns.accept()
            with conn, conn.makefile("rb") as stream:
                size, = struct.unpack("!H", stream.read(2))
                query = stream.read(size)
                if query[12:] != b"\x08download\x07invalid\0\0\x01\0\x01":
                    raise ValueError("Unexpected DNS question")
                control.sendall(b"D")
                instruction = control.recv(1)
                if instruction == b"C":
                    conn.settimeout(3)
                    if stream.read(1):
                        raise RuntimeError("Expected DNS socket closure")
                    control.sendall(b"E")
                    continue
                if instruction != b"R":
                    raise RuntimeError("DNS binding inspection failed")
                reply = query[:2] + struct.pack("!5H", 0x8180, 1, 1, 0, 0) + query[12:]
                reply += struct.pack("!HHHIH4s", 0xc00c, 1, 1, 30, 4, socket.inet_aton("10.42.0.2"))
                conn.sendall(struct.pack("!H", len(reply)) + reply)

    class Download(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Length", "1000")
            self.end_headers()
            self.wfile.write(b"music")
            self.wfile.flush()
            time.sleep(30)

    class FixtureServer(http.server.ThreadingHTTPServer):
        # HTTPServer.server_bind performs a reverse DNS lookup before serving.
        server_bind = socketserver.TCPServer.server_bind

    server = FixtureServer(("10.42.0.2", 8080), Download)
    threading.Thread(target=answer, daemon=True).start()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    socket.send_fds(control, [b"T"], [fd])
    signal.pause()


def inspect_binding(parent, port):
    # Duplicate the relay's live descriptor for independent kernel readback.
    # pidfd_getfd = 438 on Linux arm64 and x86_64. No traffic is generated.
    lib = ctypes.CDLL(None, use_errno=True)
    tasks = Path(f"/proc/{parent}/task")
    children = {pid for task in tasks.iterdir() for pid in (task / "children").read_text().split()}
    for pid in children:
        proc = Path("/proc") / pid
        try:
            pidfd = os.pidfd_open(int(proc.name))
        except (OSError, ValueError):
            continue
        try:
            for fd in (proc / "fd").iterdir():
                try:
                    if not os.readlink(fd).startswith("socket:["):
                        continue
                    dup = lib.syscall(438, pidfd, int(fd.name), 0)
                    if dup < 0:
                        continue
                    with socket.socket(fileno=dup) as sock:
                        if sock.family != socket.AF_INET or sock.getpeername() != ("10.42.0.2", port):
                            continue
                        device = sock.getsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, 16)
                        if device != b"tun0" + bytes(1):
                            raise RuntimeError("Unbound transfer descriptor")
                        print(f"PID {proc.name} fd {fd.name} peer port {port}: SO_BINDTODEVICE=tun0", flush=True)
                        return
                except OSError:
                    continue
        finally:
            os.close(pidfd)
    raise RuntimeError(f"Could not verify live descriptor for port {port}")


def main():
    # Some kernels create inactive fallback tunnel devices in every network
    # namespace. A fresh namespace can have these entries and no active link.
    links = json.loads(subprocess.check_output(["ip", "-j", "link", "show"]))
    if (os.readlink("/proc/self/ns/net") == os.readlink("/proc/1/ns/net")
            or os.readlink("/proc/self/ns/mnt") == os.readlink("/proc/1/ns/mnt")
            or any("UP" in link["flags"] and link["ifname"] != "lo" for link in links)):
        raise RuntimeError("Start this fixture with unshare -mn in a disposable VM")
    run("mount", "--make-rprivate", "/")
    with tempfile.NamedTemporaryFile() as resolvers:
        os.fchmod(resolvers.fileno(), 0o644)  # Match a system resolv.conf.
        resolvers.write(b"nameserver 10.42.0.2\n")
        resolvers.flush()
        run("mount", "--bind", resolvers.name, "/etc/resolv.conf")
        dart = sys.argv[1:]
        if dart[0] == "--release-bin":
            # Only the outside fixture requires Python. The guarded AOT runner
            # and its native helper execute as nobody inside this mount namespace.
            run("mount", "--bind", "/dev/null", os.path.realpath(sys.executable))
            dart = ["setpriv", "--reuid=65534", "--regid=65534", "--clear-groups", dart[1]]
        run(*dart, "No active IPv4 VPN")
        left, right = socket.socketpair()
        child = os.fork()
        if not child:
            left.close()
            serve(right)
            os._exit(0)
        right.close()
        try:
            local_fd = tunnel("tun0", "10.42.0.1")
            left.settimeout(5)
            _, fds, _, _ = socket.recv_fds(left, 1, 1)
            peer_fd, = fds

            stopping = threading.Event()

            def forward():
                while not stopping.is_set():
                    for fd in select.select([local_fd, peer_fd], [], [], 0.1)[0]:
                        dest = peer_fd if fd == local_fd else local_fd
                        packet = os.read(fd, 65536)
                        os.write(dest, packet)

            wire = threading.Thread(target=forward, daemon=True)
            wire.start()
            outside = tunnel("outside0", "192.168.23.1", 0x1002)  # IFF_TAP, non-VPN fallback
            run("ip", "route", "add", "default", "dev", "outside0", "metric", "900")
            run("ip", "route", "add", "default", "dev", "tun0")
            run("ip", "link", "set", "lo", "up")
            run("ip", "route", "add", "8.8.8.0/24", "dev", "lo")
            run(*dart, "does not cover public address")
            run("ip", "route", "del", "8.8.8.0/24")
            run("ip", "route", "add", "10.42.0.2/32", "dev", "outside0")
            run(*dart, "DNS server 10.42.0.2 is outside")
            run("ip", "route", "del", "10.42.0.2/32")
            print("Changing DNS during a pending lookup", flush=True)
            with subprocess.Popen([*dart, "resolve-drop"]) as lookup:
                if left.recv(1) != b"D":
                    raise RuntimeError("Expected a pending DNS lookup")
                inspect_binding(lookup.pid, 53)
                resolvers.seek(0)
                resolvers.truncate()
                resolvers.write(b"nameserver 192.168.23.2\n")
                resolvers.flush()
                left.sendall(b"C")
                if left.recv(1) != b"E" or lookup.wait(timeout=5) != 0:
                    raise RuntimeError("DNS peer did not observe revocation")

            for change in ("dns", "link"):
                print(f"Testing {change} change", flush=True)
                resolvers.seek(0)
                resolvers.truncate()
                resolvers.write(b"nameserver 10.42.0.2\n")
                resolvers.flush()
                with subprocess.Popen([*dart, "full"], stdout=subprocess.PIPE, text=True) as job:
                    if left.recv(1) != b"D":
                        raise RuntimeError("Expected a VPN DNS query")
                    inspect_binding(job.pid, 53)
                    left.sendall(b"R")
                    for line in job.stdout:
                        print(line.rstrip(), flush=True)
                        if line.strip() == "DROP":
                            inspect_binding(job.pid, 8080)
                            if change == "dns":
                                resolvers.seek(0)
                                resolvers.truncate()
                                resolvers.write(b"nameserver 192.168.23.2\n")
                                resolvers.flush()
                            else:
                                stopping.set()
                                wire.join()
                                run("ip", "link", "set", "tun0", "down")
                    if job.wait() != 0:
                        raise RuntimeError("Full-tunnel or drop test failed")
            os.set_blocking(outside, False)
            while select.select([outside], [], [], 0)[0]:
                frame = os.read(outside, 65536)
                if frame[12:14] in (b"\x08\x00", b"\x08\x06"):
                    raise RuntimeError("Saw IPv4 or ARP on the fallback interface")
            print("No IPv4 or ARP frames on the fallback interface")
        finally:
            os.kill(child, signal.SIGKILL)
            os.waitpid(child, 0)


if __name__ == "__main__":
    main()
