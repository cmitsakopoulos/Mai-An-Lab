"""One authenticated proxy and one VPN-only forwarded listener per session."""

import asyncio
import hmac
import ipaddress
import re
import secrets
import socket


def forwarded_port(value):
    if type(value) is not int or not 1024 <= value <= 65535 or value in (47360, 47380, 47387):
        raise ValueError("Choose a VPN TCP port from 1024 to 65535, excluding 47360, 47380 and 47387.")
    return value


def parse_port(raw):
    if not re.fullmatch("[0-9]{1,5}", raw):
        raise ValueError("Enter the TCP port assigned by your VPN provider.")
    return forwarded_port(int(raw))


async def relay(reader, writer, other_reader, other_writer):
    async def copy(source, dest):
        try:
            while data := await source.read(65536):
                dest.write(data)
                await dest.drain()
            if dest.can_write_eof():
                dest.write_eof()
        except (OSError, ConnectionError):
            dest.close()

    try:
        await asyncio.gather(copy(reader, other_writer), copy(other_reader, writer))
    finally:
        other_writer.close()
        writer.close()


class Gateway:
    def __init__(self, tunnel, port):
        if type(port) is not int or port != 0:
            forwarded_port(port)
        self.tunnel, self.port = tunnel, port
        self.generation = secrets.token_urlsafe(32)
        self.inbound = asyncio.Event()
        self.online = False
        self.tasks = set()
        self.servers = []

    def handler(self, fn):
        async def guarded(reader, writer):
            task = asyncio.current_task()
            if len(self.tasks) >= 256:
                writer.close()
                return
            self.tasks.add(task)
            try:
                await fn(reader, writer)
            except (OSError, EOFError, ValueError, TimeoutError):
                pass
            finally:
                writer.close()
                self.tasks.discard(task)

        return guarded

    async def start(self):
        if self.port:
            await self.start_forward()
        proxy = await asyncio.start_server(self.handler(self.proxy), "127.0.0.1", 47387)
        self.servers.append(proxy)

    async def start_forward(self):
        sock = self.tunnel.socket(self.port)
        try:
            sock.listen()
            sock.setblocking(False)
            listener = await asyncio.start_server(self.handler(self.forward), sock=sock)
            self.servers.append(listener)
        except BaseException:
            sock.close()
            raise

    async def prove(self):
        # Two independent observations: the external check reports this port
        # open, and a connection arrived on this VPN-bound socket during it.
        if self.tunnel.current_address() != self.tunnel.address:
            raise OSError("The VPN address changed.")
        if not self.port:
            return
        host = "www.slsknet.org"
        addr = await asyncio.to_thread(self.tunnel.resolve, host)
        self.inbound.clear()
        page = await asyncio.to_thread(
            self.tunnel.https, addr, host, f"/porttest.php?port={self.port}"
        )
        plain = re.sub(rb"<[^>]+>", b" ", page)
        if not re.search(rf"\b{self.port}/tcp\s+OPEN\b".encode(), plain, re.IGNORECASE):
            raise OSError(
                "Soulseek did not confirm this VPN port as open. Check the provider's TCP forwarding rule."
            )
        try:
            await asyncio.wait_for(self.inbound.wait(), 3)
        except TimeoutError:
            raise OSError(
                "The public check did not reach this Mac through the VPN."
            ) from None

    async def forward(self, reader, writer):
        remote = writer.get_extra_info("peername")[0]
        remote_ip = ipaddress.IPv4Address(remote)
        if not remote_ip.is_global or remote_ip.is_multicast:
            return
        self.inbound.set()
        if self.online:
            other = await asyncio.open_connection("127.0.0.1", self.port)
            await relay(reader, writer, *other)

    async def proxy(self, reader, writer):
        async with asyncio.timeout(12):
            if not self.online or await reader.readexactly(1) != b"\x05":
                return
            methods = await reader.readexactly((await reader.readexactly(1))[0])
            if 2 not in methods:
                return
            writer.write(b"\x05\x02")
            if await reader.readexactly(1) != b"\x01":
                return
            user = await reader.readexactly((await reader.readexactly(1))[0])
            password = await reader.readexactly((await reader.readexactly(1))[0])
            if user != b"live" or not hmac.compare_digest(
                password, self.generation.encode()
            ):
                writer.write(b"\x01\x01")
                await writer.drain()
                return
            writer.write(b"\x01\x00")
            version, command, reserved, kind = await reader.readexactly(4)
            if (version, command, reserved) != (5, 1, 0):
                return
            if kind == 1:
                address = socket.inet_ntoa(await reader.readexactly(4))
            elif kind == 3:
                address = (
                    await reader.readexactly((await reader.readexactly(1))[0])
                ).decode("ascii")
            else:
                return
            target_ip = ipaddress.IPv4Address(address)
            if not target_ip.is_global or target_ip.is_multicast:
                return
            port = int.from_bytes(await reader.readexactly(2), "big")
            sock = self.tunnel.socket()
            try:
                sock.setblocking(False)
                await asyncio.get_running_loop().sock_connect(sock, (address, port))
                other = await asyncio.open_connection(sock=sock)
            except BaseException:
                sock.close()
                raise
            writer.write(b"\x05\x00\x00\x01" + bytes(6))
        await relay(reader, writer, *other)

    async def stop(self):
        self.online = False
        self.generation = secrets.token_urlsafe(32)
        for server in self.servers:
            server.close()
        for task in list(self.tasks):
            task.cancel()
        await asyncio.gather(*list(self.tasks), return_exceptions=True)
        for server in self.servers:
            await server.wait_closed()
