"""Fixture relay between the engine and Soulfind. Soulfind advertises peers
that logged in over loopback at the host's own address, which the fixture's
loopback "tunnel" cannot reach; this rewrites the peer address in
ConnectToPeer (18) and GetPeerAddress (3) to 127.0.0.1. Nothing else changes.
Usage: relay.py LISTEN_PORT SOULFIND_PORT"""
import asyncio, struct, sys

LISTEN, SERVER = int(sys.argv[1]), int(sys.argv[2])
LOOP = bytes([1, 0, 0, 127])  # 127.0.0.1 as the protocol's little-endian uint32

def rewrite(code, body):
    if code == 18:
        n = struct.unpack_from("<I", body, 0)[0]; at = 4 + n
        t = struct.unpack_from("<I", body, at)[0]; at += 4 + t
        return body[:at] + LOOP + body[at + 4:]
    if code == 3:
        n = struct.unpack_from("<I", body, 0)[0]; at = 4 + n
        return body[:at] + LOOP + body[at + 4:]
    return body

async def pipe(reader, writer, edit):
    try:
        while True:
            head = await reader.readexactly(8)
            n, code = struct.unpack("<II", head)
            body = await reader.readexactly(n - 4)
            if edit: body = rewrite(code, body)
            writer.write(struct.pack("<II", 4 + len(body), code) + body)
            await writer.drain()
    except (asyncio.IncompleteReadError, ConnectionError):
        pass
    finally:
        writer.close()

async def client(reader, writer):
    sr, sw = await asyncio.open_connection("127.0.0.1", SERVER)
    await asyncio.gather(pipe(reader, sw, False), pipe(sr, writer, True))

async def main():
    server = await asyncio.start_server(client, "127.0.0.1", LISTEN)
    async with server:
        await server.serve_forever()

asyncio.run(main())
