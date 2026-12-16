"""Loopback resolver for the simulator fixture: answers every A query with
127.0.0.1 (FixtureNetView asks it for server.fixture.test).
Usage: dns.py PORT"""
import socket, sys

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", int(sys.argv[1])))
while True:
    q, peer = s.recvfrom(512)
    r = bytearray(q)
    r[2], r[3], r[7] = 0x81, 0x80, 1
    r += bytes([0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 127, 0, 0, 1])
    s.sendto(bytes(r), peer)
