"""SearchPressure copy of slow_peer.py (ports from SLOW_PORT and SLOW_SERVER): one generated audio file served at about 80 KB/s while the searches run."""

import argparse
import asyncio
import hashlib
import json
import struct
import time
import zlib
from pathlib import Path

from pynicotine import slskmessages as m

args = argparse.ArgumentParser(description=__doc__)
args.add_argument("recording", type=Path)
args.add_argument(
    "--drop-once", action="store_true", help="Disconnect the first transfer at 1 MiB"
)
args.add_argument(
    "--ignore-offset", action="store_true", help="Return bytes from zero on a resume"
)
options = args.parse_args()
dropped = False
USER = "MaiAn_Exact_Peer"
MEDIA = options.recording
PATHS = {
    "UTF8": r"Originals\演奏\Mai An Étude #1.flac",
    "Legacy": r"Originals\Café\Mai An Étude #2.flac",
    "Withdrawn": r"Originals\withdrawn\Mai An refusal.flac",
    "Locked": r"Friends\Mai An locked.flac",
}


def frame(code, body):
    return struct.pack("<II", 4 + len(body), code) + body


def field(data):
    return struct.pack("<I", len(data)) + data


def record(**fields):
    print(json.dumps(dict(time=time.time(), **fields), ensure_ascii=False), flush=True)


def response(token):
    info = lambda p: (p, MEDIA.stat().st_size, None, None)
    reply = m.FileSearchResponse(
        search_username=USER,
        token=token,
        slot_available=True,
        upload_speed=1000000,
        num_queued_uploads=0,
        public_shares=[info(PATHS[k]) for k in ("UTF8", "Legacy", "Withdrawn")],
        private_shares=[info(PATHS["Locked"])],
    )
    body = zlib.decompress(reply.pack())
    utf8 = field(PATHS["Legacy"].encode())
    latin1 = field(PATHS["Legacy"].encode("latin-1"))
    assert body.count(utf8) == 1
    return frame(9, zlib.compress(body.replace(utf8, latin1)))


addresses = {}
transfers = {}
channels = {}


async def peer(reader, writer):
    global dropped
    try:
        length = struct.unpack("<I", await reader.readexactly(4))[0]
        body = await reader.readexactly(length)
        parser = m.MessageParser(memoryview(body[1:]))
        if body[0] == 0:
            token = m.PierceFireWall.unpack(parser).token
            user, search = addresses.pop(token)
            writer.write(response(search))
            await writer.drain()
        else:
            init = m.PeerInit.unpack(parser)
            user = init.target_username
            if init.conn_type == "F":
                token = struct.unpack("<I", await reader.readexactly(4))[0]
                offset = struct.unpack("<Q", await reader.readexactly(8))[0]
                if transfers.pop((user, token), None) is None:
                    return
                record(event="start", offset=offset, client=user)
                sent = 0
                with MEDIA.open("rb") as media:
                    media.seek(0 if options.ignore_offset else offset)
                    while chunk := media.read(32768):
                        writer.write(chunk)
                        await writer.drain()
                        sent += len(chunk)
                        if options.drop_once and not dropped and sent >= 1024 * 1024:
                            dropped = True
                            record(event="disconnect", bytes=sent)
                            return
                        await asyncio.sleep(0.40)
                record(event="sent", size=sent, offset=offset, client=user)
                return
        channels[user] = writer
        while True:
            length, code = struct.unpack("<II", await reader.readexactly(8))
            body = await reader.readexactly(length - 4)
            if code != 40:
                continue
            req = m.TransferRequest.unpack(m.MessageParser(memoryview(body)))
            assert req.direction == 0
            raw = m.MessageParser(memoryview(body[8:])).unpack_bytes()
            key = next((k for k, v in PATHS.items() if v == req.file_path), None)
            expected = (
                PATHS[key].encode("latin-1" if key == "Legacy" else "utf-8")
                if key
                else b""
            )
            allowed = key in ("UTF8", "Legacy") and raw == expected
            record(
                event="request",
                client=user,
                peer=USER,
                path=req.file_path,
                case=key,
                advertisedHex=expected.hex(),
                requestHex=raw.hex(),
                byteExact=raw == expected,
                allowed=allowed,
            )
            if allowed:
                transfers[(user, req.token)] = key
                reply = m.TransferResponse(
                    token=req.token, allowed=True, file_size=MEDIA.stat().st_size
                )
            else:
                reply = m.TransferResponse(
                    token=req.token, allowed=False, reason="File not shared"
                )
            writer.write(frame(41, reply.pack()))
            await writer.drain()
    except (asyncio.IncompleteReadError, ConnectionError):
        pass
    finally:
        writer.close()


async def main():
    server = await asyncio.start_server(peer, "127.0.0.1", int(__import__("os").environ["SLOW_PORT"]))
    reader, writer = await asyncio.open_connection("127.0.0.1", int(__import__("os").environ["SLOW_SERVER"]))
    user = USER.encode()
    pw = b"fixture-only"
    writer.write(
        frame(
            1,
            field(user)
            + field(pw)
            + struct.pack("<I", 170)
            + field(hashlib.md5(user + pw).hexdigest().encode())
            + struct.pack("<I", 20261211),
        )
    )
    await writer.drain()
    next_token = 700
    async with server:
        while True:
            length, code = struct.unpack("<II", await reader.readexactly(8))
            body = await reader.readexactly(length - 4)
            if code == 1:
                assert body[0] == 1, body
                writer.write(frame(2, struct.pack("<I", int(__import__("os").environ["SLOW_PORT"]))))
                writer.write(frame(35, struct.pack("<II", 3, 3)))
                writer.write(frame(71, b"\x01"))
                await writer.drain()
                record(event="online", user=USER)
            if code == 93 and body[:1] == b"\x03":
                body = body[5:]
            elif code != 26:
                continue
            parser = m.MessageParser(memoryview(body))
            client = parser.unpack_string()
            search = parser.unpack_uint32()
            query = parser.unpack_string()
            if "interop" not in query.lower() or "crowded" in query.lower():
                continue
            record(event="query", requester=client, query=query)
            current = channels.get(client)
            if current is not None and not current.is_closing():
                current.write(response(search))
                await current.drain()
                continue
            next_token += 1
            addresses[next_token] = (client, search)
            writer.write(
                frame(
                    18,
                    struct.pack("<I", next_token)
                    + field(client.encode())
                    + field(b"P"),
                )
            )
            await writer.drain()
            record(event="search", requester=client, query=query)


asyncio.run(main())
