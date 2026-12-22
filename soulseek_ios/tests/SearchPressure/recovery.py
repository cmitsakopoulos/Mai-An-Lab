"""Run after building SearchPressure with the pinned iPhone patches.
Usage: python3 recovery.py OUTPUT [correlation] (macOS, open file limit >= 4096).
The only listeners are loopback. No external accounts or network changes.
"""

import asyncio
import struct
import sys
import zlib
from pathlib import Path

local = "127.0.0.1"


def n(i):
    return struct.pack("<I", i)


def s(t):
    a = t.encode()
    return n(len(a)) + a


def frame(code, b):
    return n(len(b) + 4) + n(code) + b


def reply(user, token, kind):
    count = 700 if kind == "chunks" else 5000 if kind in ("cap", "backlog") else 1
    folder = "x" * 640 if count == 700 else "é" * 930 if kind == "backlog" else "album"
    files = b"".join(
        b"\x01"
        + s(f"{folder}\\{user} song {i:04d}.flac")
        + struct.pack("<Q", 4000)
        + s("flac")
        + n(0)
        for i in range(count)
    )
    main = n(0) if kind == "locked" else n(count) + files
    rest = n(count) + files if kind == "locked" else n(0)
    return frame(
        9,
        zlib.compress(
            s(user) + n(token) + main + b"\x01" + n(1000000) + n(0) + n(0) + rest
        ),
    )


pending = {}
serial = 10000
correlation = sys.argv[2:] == ["correlation"]
previous = None


async def peer(reader, writer):
    try:
        (size,) = struct.unpack("<I", await reader.readexactly(4))
        data = await reader.readexactly(size)
        (key,) = struct.unpack("<I", data[1:5])
        user, token, kind = pending.pop(key)
        if kind != "silent":
            writer.write(reply(user, token, kind))
            await writer.drain()
        await reader.read()
    except (ConnectionError, asyncio.IncompleteReadError):
        pass
    finally:
        writer.close()


async def server(reader, writer):
    global previous
    retried = False

    async def wave(offset, count, delay, kind, querytoken):
        global serial
        await asyncio.sleep(delay)
        if not correlation:
            print("wave", offset, count, kind, "delay", delay, flush=True)
        for i in range(offset, offset + count):
            serial += 1
            user = f"ManyPeer{i:03d}"
            pending[serial] = user, querytoken, kind
            writer.write(
                frame(
                    18,
                    s(user)
                    + s("P")
                    + b"\x01\0\0\x7f"
                    + n(peerport)
                    + n(serial)
                    + b"\0",
                )
            )
            if i % 40 == 39:
                await asyncio.sleep(0.015)
        await writer.drain()

    try:
        while True:
            size, code = struct.unpack("<II", await reader.readexactly(8))
            body = await reader.readexactly(size - 4)
            if code == 1:
                writer.write(
                    frame(1, b"\x01" + s("local") + b"\x01\0\0\x7f" + s("") + b"\0")
                )
                await writer.drain()
            if code != 26:
                continue
            token, length = struct.unpack("<II", body[:8])
            q = body[8 : 8 + length].decode()
            if correlation:
                if q == "first login":
                    previous = token
                elif q == "new login" and previous is not None:
                    await wave(2, 1, 0, "answer", previous)
                    await asyncio.sleep(0.2)
                else:
                    return
                await wave(1, 1, 0, "answer", token)
                continue

            def schedule(base, count, delay=0.05, kind="answer", token=token):
                asyncio.create_task(wave(base, count, delay, kind, token))

            if q == "interop alpha":
                schedule(0, 28)
                schedule(5000, 8347, 0.55, "silent")
            if q == "interop beta":
                schedule(400, 37)
            if q == "interop gamma":
                schedule(500, 16)
            if q == "interop delta":
                schedule(600, 86)
            if q == "interop epsilon":
                schedule(700, 5, 1.1)
            if q == "old wave":
                schedule(800, 2)
                schedule(15000, 3615, 1.0, "stale")
            if q == "fresh blocked":
                schedule(2100, 12, 0.05 if retried else 4.5)
                retried = True
            if q == "unpolled":
                schedule(19000, 28, 0.005)
            if q == "locked":
                schedule(3000, 3, 0.1, "locked")
            if q == "chunks":
                schedule(4000, 28, 0.05, "chunks")
            if q == "file cap":
                schedule(22000, 6, 0.05, "cap")
            if q == "backlog":
                schedule(23000, 2, 0.05, "backlog")
    except (ConnectionError, asyncio.IncompleteReadError):
        pass
    finally:
        writer.close()


async def main():
    global peerport
    Path(sys.argv[1]).mkdir(parents=True, exist_ok=True)
    peers = await asyncio.start_server(peer, local, 0, backlog=1024)
    peerport = peers.sockets[0].getsockname()[1]
    srv = await asyncio.start_server(server, local, 0)
    port = srv.sockets[0].getsockname()[1]
    async with peers, srv:
        proc = await asyncio.create_subprocess_exec(
            "dotnet",
            str(Path(__file__).parent / "bin/Debug/net11.0/SearchPressure.dll"),
            sys.argv[1],
            str(port),
            "43671",
            "4096",
            "correlation" if correlation else "recovery",
            stdout=asyncio.subprocess.PIPE,
        )
        try:
            out, _ = await asyncio.wait_for(proc.communicate(), 145)
            if not correlation:
                (Path(sys.argv[1]) / "recovery.log").write_bytes(out)
            print(out.decode(), flush=True)
            return proc.returncode
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()


sys.exit(asyncio.run(main()))
