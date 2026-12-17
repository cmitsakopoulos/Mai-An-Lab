"""Run in the fixture sandbox, while its local server is listening."""
import errno
import socket

for family, address, port, expected in [
    (socket.AF_INET, "127.0.0.1", 47367, 0),
    (socket.AF_INET, "127.0.0.1", 47361, errno.EPERM),
    (socket.AF_INET, "127.0.0.1", 47362, errno.EPERM),
    (socket.AF_INET, "127.0.0.1", 47360, errno.EPERM),
    (socket.AF_INET, "192.0.2.1", 47361, errno.EPERM),
    (socket.AF_INET6, "2001:db8::1", 47361, errno.EPERM),
]:
    with socket.socket(family) as sock:
        sock.settimeout(1)
        actual = sock.connect_ex((address, port))
        if actual != expected:
            raise RuntimeError(f"Unexpected connect result for {address}:{port}: {actual}")
print("Kernel accepted the local fixture and denied the control port and off-loopback IPv4/IPv6.")
