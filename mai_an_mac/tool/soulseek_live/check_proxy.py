"""Test the production proxy on the selected VPN without a Soulseek account."""

import asyncio
import socket
import sys

from gateway import Gateway
from vpn import SERVER, SERVER_PORT, Tunnel


async def connect_proxy(port, secret):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)

    def write(message):
        writer.write(message)

    write(bytes([5, 1, 2]))
    if await reader.readexactly(2) != bytes([5, 2]):
        raise AssertionError("SOCKS password negotiation failed")
    password = secret.encode()
    write(bytes([1, 4]) + b"live" + bytes([len(password)]) + password)
    return reader, writer, await reader.readexactly(2)


async def main(interface):
    tunnel = Tunnel(interface)
    address = await asyncio.to_thread(tunnel.resolve, SERVER)
    gateway = Gateway(tunnel, 47933)
    gateway.online = True
    # Test outbound independently. This deliberately creates no forwarded listener.
    async with await asyncio.start_server(
        gateway.handler(gateway.proxy), "127.0.0.1", 0
    ) as proxy:
        port = proxy.sockets[0].getsockname()[1]
        _, writer, auth = await connect_proxy(port, "obsolete")
        assert auth == bytes([1, 1])
        writer.close()
        for target, permitted in [("127.0.0.1", False), (address, True)]:
            reader, writer, auth = await connect_proxy(port, gateway.generation)
            assert auth == bytes([1, 0])
            writer.write(
                bytes([5, 1, 0, 1])
                + socket.inet_aton(target)
                + SERVER_PORT.to_bytes(2, "big")
            )
            result = await reader.read(10)
            assert (result[:2] == bytes([5, 0])) == permitted
            writer.close()
            await writer.wait_closed()
        await gateway.stop()
    print(
        "Rejected a stale proxy key and a loopback peer; connected to the official service over the VPN with no login."
    )


if __name__ == "__main__":
    asyncio.run(asyncio.wait_for(main(sys.argv[1]), 30))
