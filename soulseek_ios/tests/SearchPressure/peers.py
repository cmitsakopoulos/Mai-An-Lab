"""N independent synthetic peers in one process (Nicotine+ message codec),
for SearchPressure. Each logs in to the loopback Soulfind and answers
searches containing "interop" with one file. Like a real client it answers
over the connection the app already opened to it while that is still open,
and asks for a new one (ConnectToPeer, then the app pierces in) otherwise.
Which peers share what (GROUPS in SearchPressure): "alpha" is shared by
the first half of the peers (the high-volume first search); "beta",
"gamma", "delta" and "epsilon" each by its own eighth, so every distinct
search needs new connections; any other "interop" query by everyone.
With CROWD=S,A (environment), S more peers fill the app's connections on
the first "crowded" query only (they connect, then stay silent), and A
more answer every "crowded" query 2 s later: the first try is turned away,
the retry is answered.
Usage: peers.py COUNT FIRST_PORT SERVER_PORT"""
import asyncio, hashlib, json, struct, sys, zlib
from pynicotine import slskmessages as m

COUNT, FIRST, SERVER = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
open_conns = 0
answered = 0

def frame(code, body): return struct.pack("<II", 4 + len(body), code) + body
def field(b): return struct.pack("<I", len(b)) + b
def log(**k): print(json.dumps(k), flush=True)

def string(text): return field(text.encode())

def browse(user):
    name = f"interop Étude {user}.flac"
    body = (struct.pack("<I", 1) + string(f"Peers\\{user}") + struct.pack("<I", 1)
        + b"\x01" + string(name) + struct.pack("<Q", 4096) + string("flac") + struct.pack("<I", 0)
        + struct.pack("<I", 0) + struct.pack("<I", 0))
    return zlib.compress(body)

def response(user, token):
    reply = m.FileSearchResponse(search_username=user, token=token, slot_available=True,
        upload_speed=1000000, num_queued_uploads=0,
        public_shares=[(f"Peers\\{user}\\interop Étude {user}.flac", 4096, None, None)])
    return frame(9, reply.pack())

GROUPS = {"alpha": (0, 4), "beta": (4, 5), "gamma": (5, 6), "delta": (6, 7), "epsilon": (7, 8)}

import os
SILENT, LATE = (int(x) for x in os.environ.get("CROWD", "0,0").split(","))
silenced = set()

def crowd(index):
    """'silent', 'late' or None for the crowd peers after the COUNT."""
    if index < COUNT: return None
    return "silent" if index < COUNT + SILENT else "late"

def shares(index, query):
    if crowd(index) is not None or "crowded" in query.lower():
        return False
    q = query.lower()
    if "interop" not in q: return False
    for word, (lo, hi) in GROUPS.items():
        if word in q: return COUNT * lo // 8 <= index < COUNT * hi // 8
    return True

async def peer(user, port, index):
    global open_conns, answered
    pending = {}
    live = []
    async def incoming(reader, writer):
        global open_conns, answered
        open_conns += 1
        live.append(writer)
        try:
            n = struct.unpack("<I", await reader.readexactly(4))[0]
            body = await reader.readexactly(n)
            if body[0] == 0:
                token = m.PierceFireWall.unpack(m.MessageParser(memoryview(body[1:]))).token
                if token in pending and pending[token] is None:
                    pending.pop(token)
                elif token in pending:
                    writer.write(response(user, pending.pop(token)))
                    await writer.drain()
                    answered += 1
            # Stay connected, as a real peer does, until the app closes; a
            # browse (4) gets this peer's one shared folder (5).
            while True:
                head = await reader.readexactly(8)
                n, code = struct.unpack("<II", head)
                await reader.readexactly(n - 4)
                if code == 4:
                    writer.write(frame(5, browse(user)))
                    await writer.drain()
        except (asyncio.IncompleteReadError, ConnectionError):
            pass
        finally:
            open_conns -= 1
            if writer in live: live.remove(writer)
            writer.close()
    server = await asyncio.start_server(incoming, "0.0.0.0", port)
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
            role = crowd(index)
            if "crowded" in query.lower() and role == "silent":
                if index in silenced: continue
                silenced.add(index)
                token += 1
                pending[token] = None  # pierce in, then say nothing
                writer.write(frame(18, struct.pack("<I", token) + field(client.encode()) + field(b"P")))
                await writer.drain()
                continue
            if "crowded" in query.lower() and role == "late":
                await asyncio.sleep(2)
            elif not shares(index, query): continue
            if live and not live[-1].is_closing():
                try:
                    live[-1].write(response(user, search))
                    await live[-1].drain()
                    answered += 1
                    continue
                except ConnectionError:
                    pass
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
    for i in range(COUNT + SILENT + LATE):
        tasks.append(asyncio.create_task(peer(f"ManyPeer{i:03d}", FIRST + i, i)))
        if i % 50 == 49: await asyncio.sleep(0.5)
    log(event="started", count=COUNT)
    await asyncio.gather(*tasks)

asyncio.run(main())
