"""N independent synthetic peers in one process (Nicotine+ message codec).
Each logs in to the loopback Soulfind, answers searches containing
"interop" with one file through its own peer connection (ConnectToPeer,
then the app pierces in), and keeps that connection open like a real peer.
Usage: many_peers.py COUNT FIRST_PORT SERVER_PORT"""
import asyncio, hashlib, json, struct, sys, zlib
from pynicotine import slskmessages as m

COUNT, FIRST, SERVER = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
open_conns = 0
answered = 0

def frame(code, body): return struct.pack("<II", 4 + len(body), code) + body
def field(b): return struct.pack("<I", len(b)) + b
def log(**k): print(json.dumps(k), flush=True)

def response(user, token):
    reply = m.FileSearchResponse(search_username=user, token=token, slot_available=True,
        upload_speed=1000000, num_queued_uploads=0,
        public_shares=[(f"Peers\\{user}\\interop Étude {user}.flac", 4096, None, None)])
    return frame(9, reply.pack())

async def peer(user, port):
    global open_conns, answered
    pending = {}
    async def incoming(reader, writer):
        global open_conns, answered
        open_conns += 1
        try:
            n = struct.unpack("<I", await reader.readexactly(4))[0]
            body = await reader.readexactly(n)
            if body[0] == 0:
                token = m.PierceFireWall.unpack(m.MessageParser(memoryview(body[1:]))).token
                if token in pending:
                    writer.write(response(user, pending.pop(token)))
                    await writer.drain()
                    answered += 1
            # Stay connected, as a real peer does, until the app closes.
            while await reader.read(65536):
                pass
        except (asyncio.IncompleteReadError, ConnectionError):
            pass
        finally:
            open_conns -= 1
            writer.close()
    server = await asyncio.start_server(incoming, "127.0.0.1", port)
    reader, writer = await asyncio.open_connection("127.0.0.1", SERVER)
    u, p = user.encode(), b"fixture-only"
    writer.write(frame(1, field(u) + field(p) + struct.pack("<I", 170) + field(hashlib.md5(u + p).hexdigest().encode()) + struct.pack("<I", 20261211)))
    await writer.drain()
    token = 10000 + port
    async with server:
        while True:
            n, code = struct.unpack("<II", await reader.readexactly(8))
            body = await reader.readexactly(n - 4)
            if code == 1:
                writer.write(frame(2, struct.pack("<I", port)))
                writer.write(frame(35, struct.pack("<II", 0, 1)))
                writer.write(frame(71, b"\x01"))
                await writer.drain()
                continue
            if code == 93 and body[:1] == b"\x03": body = body[5:]
            elif code != 26: continue
            parser = m.MessageParser(memoryview(body))
            client = parser.unpack_string(); search = parser.unpack_uint32(); query = parser.unpack_string()
            if "interop" not in query.lower(): continue
            token += 1
            pending[token] = search
            writer.write(frame(18, struct.pack("<I", token) + field(client.encode()) + field(b"P")))
            await writer.drain()

async def report():
    while True:
        await asyncio.sleep(2)
        log(event="status", open=open_conns, answered=answered)

async def main():
    tasks = [asyncio.create_task(report())]
    for i in range(COUNT):
        tasks.append(asyncio.create_task(peer(f"ManyPeer{i:03d}", FIRST + i)))
        if i % 50 == 49: await asyncio.sleep(0.5)
    log(event="started", count=COUNT)
    await asyncio.gather(*tasks)

asyncio.run(main())
