"""Bound IPv4 sockets for the private Mac Companion live trial (Darwin)."""

import http.client
import ipaddress
import json
import re
import socket
import ssl
import subprocess
import sys
from urllib.parse import urlencode

SERVER = "server.slsknet.org"
SERVER_PORT = 2271
IP_BOUND_IF = 25  # <netinet/in.h> on Darwin


class Tunnel:
    def __init__(self, interface):
        if sys.platform != "darwin" or not re.fullmatch(r"utun[0-9]+", interface):
            raise ValueError("Select an active Mac utun interface.")
        self.interface = interface
        self.index = socket.if_nametoindex(interface)
        self.address = self.current_address()

    def current_address(self):
        result = subprocess.run(
            ["/sbin/ifconfig", self.interface],
            check=True,
            capture_output=True,
            text=True,
        )
        address = re.search(r"^\s+inet (\S+) -->", result.stdout, re.MULTILINE)
        if not address or "UP" not in result.stdout.splitlines()[0]:
            raise OSError("The selected VPN has no active point-to-point IPv4 address.")
        return str(ipaddress.IPv4Address(address[1]))

    def socket(self, port=0):
        if socket.if_nametoindex(self.interface) != self.index:
            raise OSError("The selected VPN interface changed.")
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            sock.setsockopt(socket.IPPROTO_IP, IP_BOUND_IF, self.index)
            sock.bind((self.address, port))
            sock.settimeout(8)
            return sock
        except BaseException:
            sock.close()
            raise

    def connect(self, addr, port):
        if not ipaddress.IPv4Address(addr).is_global:
            raise ValueError("Only public IPv4 destinations are allowed.")
        sock = self.socket()
        try:
            sock.connect((addr, port))
            return sock
        except BaseException:
            sock.close()
            raise

    def https(self, address, host, path):
        with (
            self.connect(address, 443) as raw,
            ssl.create_default_context().wrap_socket(raw, server_hostname=host) as tls,
        ):
            tls.sendall(
                f"GET {path} HTTP/1.1\r\nHost: {host}\r\nAccept: application/dns-json\r\nConnection: close\r\n\r\n".encode(
                    "ascii"
                )
            )
            response = http.client.HTTPResponse(tls)
            response.begin()
            if response.status != 200:
                raise OSError(f"{host} returned HTTP {response.status}.")
            return response.read(65536)

    def resolve(self, host):
        query = urlencode({"name": host, "type": "A"})
        records = json.loads(
            self.https("1.1.1.1", "cloudflare-dns.com", "/dns-query?" + query)
        )
        for answer in records.get("Answer", []):
            if (
                answer.get("type") == 1
                and ipaddress.IPv4Address(answer["data"]).is_global
            ):
                return answer["data"]
        raise OSError(f"No public IPv4 answer for {host} over the VPN.")

    def public_check(self):
        server_address = self.resolve(SERVER)
        with self.connect(server_address, SERVER_PORT):
            print(
                f"{self.interface}: reached {SERVER}:{SERVER_PORT} over bound TCP; no login sent.",
                flush=True,
            )
        return server_address


if __name__ == "__main__":
    tunnel = Tunnel(sys.argv[1])
    tunnel.public_check()
    provider = "web-api.nordvpn.com"
    info = json.loads(tunnel.https(tunnel.resolve(provider), provider, "/v1/ips/info"))
    print("NordVPN reports protected:", info.get("protected", "unknown"))
