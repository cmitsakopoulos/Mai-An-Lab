"""Public Soulseek for the paired, private iPhone preview. No auto-login."""

import argparse
import asyncio
import contextlib
import getpass
import hmac
import hashlib
import json
import logging
import math
import os
import re
import shutil
import socket
import sqlite3
import ssl
import struct
import subprocess
import sys
import tempfile
import wave
from datetime import UTC, datetime
from pathlib import Path

from share import stage_audio
from gateway import Gateway
from vpn import Tunnel
from websockets.asyncio.server import serve

HERE = Path(__file__).resolve().parent
DLL = (
    HERE.parents[2]
    / "soulseek_engine/tools/CompanionLive/bin/Release/net10.0/CompanionLive.dll"
)
LAB = Path.home() / "Library/Application Support/MaiAn-Companion-Lab"


class SessionRefused(Exception):
    """A Mac-side check ended the session and requires manual intervention."""


def phone_authorized(bearer):
    if not re.fullmatch(r"Bearer [a-zA-Z0-9_-]{43}", bearer):
        return False
    digest = hashlib.sha256(bearer[7:].encode("ascii")).hexdigest()
    # The fixture owns issuance and revocation. Read only its phone-key hashes.
    db = (LAB / "current/run/home/companion.db").resolve()
    with contextlib.closing(
        sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)
    ) as connection:
        row = connection.execute(
            "SELECT value FROM settings WHERE key='device_keys'"
        ).fetchone()
    return row is not None and json.loads(row[0]).get(digest, {}).get("kind") == "phone"


def tone(path):
    with wave.open(str(path), "wb") as out:
        out.setparams((1, 2, 22050, 0, "NONE", "not compressed"))
        samples = (
            int(5600 * math.sin(n * 2 * math.pi * 440 / 22050))
            for n in range(22050 * 3)
        )
        out.writeframes(b"".join(struct.pack("<h", s) for s in samples))


def account():
    if not sys.stdin.isatty():
        raise ValueError("Launch from Terminal for private account entry.")
    user = input("Public Soulseek username on this Mac: ").strip()
    password = getpass.getpass("Public Soulseek password (hidden): ")
    if (
        not user
        or len(user) > 64
        or user.lower().startswith(("maian_lab_", "maian_direct_"))
        or not password
        or len(password) > 256
        or password in ("local-fixture-only", "fixture-only")
    ):
        raise ValueError("Enter your public account, separately from the fixture.")
    return user, password


async def run(options):
    tunnel = Tunnel(options.interface)
    server_ip = await asyncio.to_thread(tunnel.public_check)
    if options.port is None and not options.outbound_only:
        if options.check:
            print("Outbound check passed. No session started.")
            return
        raise ValueError("Select --outbound-only or --port with an assigned VPN port.")
    if options.port == 0:
        raise ValueError("Select --outbound-only to start without a forwarded port.")
    gateway = Gateway(tunnel, options.port or 0)
    try:
        await gateway.start()
        await gateway.prove()
        if gateway.port:
            print(
                "The public checker reached this Mac on the provider port.", flush=True
            )
        else:
            print(
                "Outbound-only VPN session. Only peers accepting a connection can exchange files.",
                flush=True,
            )
        if options.check:
            return
        if not DLL.is_file():
            raise ValueError(
                "Build CompanionLive in Release before starting the trial."
            )
        status_file = (
            Path.home() / "Library/Application Support/MaiAn-Companion-Live/status.json"
        )
        await host(tunnel, server_ip, gateway, status_file, options.share_folder)
    finally:
        await gateway.stop()


async def host(tunnel, server_ip, gateway, status_file=None, share_folder=None):
    share_identity = share_folder.stat(follow_symlinks=False) if share_folder is not None else None

    def stage(name):
        # Only fixed stage names. No account, device key, address, search or media details.
        if status_file is None:
            return
        with tempfile.NamedTemporaryFile(
            mode="w", dir=status_file.parent, delete=False
        ) as scratch:
            json.dump({"stage": name, "time": datetime.now(UTC).isoformat()}, scratch)
        os.replace(scratch.name, status_file)

    config = json.loads((LAB / "phone.json").read_text())
    lan = config["COMPANION_LAB_HOST"]
    identity = LAB / f"identity-{lan}"
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(identity / "cert.pem", identity / "key.pem")
    stage("waiting for local account entry")
    username, password = account()
    active = None
    local_stdin = asyncio.StreamReader()
    await asyncio.get_running_loop().connect_read_pipe(
        lambda: asyncio.StreamReaderProtocol(local_stdin), sys.stdin
    )

    def check_request(ws, req):
        if req.path != "/live/session" or req.headers.get("Origin"):
            return ws.respond(404, "Unknown session.")
        if not phone_authorized(req.headers.get("Authorization", "")):
            return ws.respond(403, "Pair with the same Mac first.")
        if active is not None:
            return ws.respond(409, "Another session is active.")
        return None

    async def connection(ws):
        nonlocal active
        if active is not None:
            await ws.close(1013)
            return
        process = None
        work = set()
        refusal = None
        bearer = ws.request.headers["Authorization"]

        def require_pairing():
            try:
                if phone_authorized(bearer):
                    return
            except (sqlite3.Error, OSError, ValueError):
                pass
            raise SessionRefused("Check this iPhone's pairing on the Mac.")

        def require_vpn():
            try:
                if (tunnel.current_address() == tunnel.address
                        and socket.if_nametoindex(tunnel.interface) == tunnel.index):
                    return
            except (OSError, ValueError, subprocess.SubprocessError):
                pass
            raise SessionRefused("The Mac VPN disconnected or changed.")

        with tempfile.TemporaryDirectory(prefix="maian-public-share-") as directory:
            active = ws
            try:
                require_pairing()
                try:
                    await gateway.prove()
                except (OSError, ValueError, subprocess.SubprocessError) as error:
                    raise SessionRefused("Check the VPN on the Mac.") from error
                if ws.close_code is not None:
                    return
                require_pairing()
                require_vpn()
                gateway.online = True
                generated = Path(directory) / "Mai An original preview tone.wav"
                if share_folder is None:
                    tone(generated)
                    share = {"generatedShare": str(generated)}
                else:
                    staged = Path(directory) / "share"
                    try:
                        count = await asyncio.to_thread(stage_audio, share_folder, staged, share_identity)
                    except (OSError, ValueError) as error:
                        print(f"Could not prepare the selected Mac share: {error}", flush=True)
                        raise SessionRefused("Check the selected share folder on the Mac.") from error
                    print(f"Sharing {count} audio files from the folder selected on this Mac.", flush=True)
                    share = {"stagedShare": str(staged)}
                if ws.close_code is not None:
                    return
                require_pairing()
                require_vpn()
                process = await asyncio.create_subprocess_exec(
                    shutil.which("dotnet") or "dotnet",
                    str(DLL),
                    stdin=asyncio.subprocess.PIPE,
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.DEVNULL,
                    limit=6 * 1024 * 1024,
                    env={
                        **os.environ,
                        "DOTNET_ROLL_FORWARD": "Major",
                        "DOTNET_EnableDiagnostics": "0",
                    },
                )

                def write(command):
                    process.stdin.write(
                        json.dumps(command, ensure_ascii=True).encode() + b"\n"
                    )

                stage("paired iPhone requested login")
                write(
                    {
                        "port": gateway.port,
                        "serverAddress": server_ip,
                        "username": username,
                        "password": password,
                        **share,
                        "generation": gateway.generation,
                    }
                )

                async def to_engine():
                    async for line in ws:
                        q = json.loads(line)
                        require_pairing()
                        if not isinstance(q, dict):
                            return
                        if q.get("method") == "call":
                            if (q.get("name") not in {"roomList", "joinRoom", "leaveRoom", "sayInRoom",
                                    "sendMessage", "ackMessage", "setWishlist", "privileges", "userInfo", "browse", "cancelBrowse"}
                                    or type(q.get("id")) is not int or not 0 < q["id"] <= 2147483647
                                    or not isinstance(q.get("args"), dict) or len(line.encode()) > 65536):
                                return
                        elif q.get("method") not in ("search", "download", "cancel"):
                            return
                        write(q)
                        await process.stdin.drain()

                show_events = False

                async def to_phone():
                    async for line in process.stdout:
                        event = json.loads(line)
                        kind = event.get("kind")
                        if kind == "ready":
                            stage("public Soulseek login succeeded")
                            print(
                                "Connected to public Soulseek through the Mac VPN.",
                                flush=True,
                            )
                        elif kind == "searchResponse" and json.loads(event["json"]).get(
                            "files"
                        ):
                            stage("public search returned files")
                        elif kind == "ended" and event.get("reason") == "login":
                            stage("public Soulseek login was rejected")
                            print(
                                "Soulseek rejected the account. Close this launcher and enter your account again.",
                                flush=True,
                            )
                        require_pairing()
                        if kind == "event" and show_events:
                            print(json.dumps(event, ensure_ascii=True), flush=True)
                        if kind == "reply" and event.get("id") == 0:
                            print(json.dumps(event, ensure_ascii=True), flush=True)
                        else:
                            if kind == "ready" and event.get("community") == 1:
                                # A local inbox belongs to this pairing and account.
                                event["accountScope"] = hmac.new(bearer.encode(), username.encode(), hashlib.sha256).hexdigest()
                            await ws.send(json.dumps(event))
                            if kind == "fileEnd":
                                stage("completed file sent to paired iPhone")

                async def local_control():
                    nonlocal show_events
                    print(
                        'Mac chat and rooms are available here. Type "help" for commands.',
                        flush=True,
                    )
                    while line := await local_stdin.readline():
                        data = line.decode().strip()
                        if data == "watch":
                            show_events = not show_events
                            print("Local event display " + ("on." if show_events else "off."), flush=True)
                            continue
                        if data == "help":
                            print(
                                'Type watch to toggle local events, or enter JSON with name and args. Methods: roomList, joinRoom, leaveRoom, sayInRoom, sendMessage, ackMessage, setWishlist, privileges, userInfo, browse, cancelBrowse. Example: {"name":"privileges","args":{}}',
                                flush=True,
                            )
                            continue
                        try:
                            cmd = json.loads(data)
                            write(
                                {
                                    "method": "call",
                                    "id": 0,
                                    "name": cmd["name"],
                                    "args": cmd.get("args", {}),
                                }
                            )
                            await process.stdin.drain()
                        except (ValueError, TypeError, KeyError):
                            print("Enter help for Mac session commands.", flush=True)

                async def guard():
                    while True:
                        require_pairing()
                        require_vpn()
                        await asyncio.sleep(1)

                work = {
                    asyncio.create_task(fn())
                    for fn in (to_engine, to_phone, guard, local_control)
                }
                completed, _ = await asyncio.wait(work, return_when=asyncio.FIRST_COMPLETED)
                for task in completed:
                    task.result()
            except SessionRefused as error:
                refusal = str(error)
            finally:
                # Stop public traffic before waiting on the phone or removing
                # the staged share. A stalled LAN must never delay a VPN stop.
                gateway.online = False
                gateway.generation = os.urandom(32).hex()
                for task in list(gateway.tasks):
                    task.cancel()
                for task in work:
                    task.cancel()
                if process and process.returncode is None:
                    with contextlib.suppress(ProcessLookupError):
                        process.kill()
                await asyncio.gather(*work, return_exceptions=True)
                if process:
                    # Reap the child even if stdout filled up while the LAN stalled.
                    await process.communicate()
                active = None
                if refusal is not None:
                    await ws.close(1008, refusal)

    stage("waiting for paired iPhone")
    print(
        "On iPhone choose Via Mac Companion → Public Soulseek → Start public Mac session.",
        flush=True,
    )
    async with serve(
        connection,
        lan,
        47380,
        ssl=context,
        process_request=check_request,
        max_size=65536,
        compression=None,
        # A delayed LAN pong must not end a healthy public session. Pairing
        # and the VPN interface are still checked independently every second.
        ping_interval=20,
        ping_timeout=30,
    ):
        await asyncio.Future()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--interface", required=True)
    parser.add_argument("--share-folder", type=Path, help="Share audio from this explicitly selected Mac folder for this run.")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--port", type=int, help="TCP port explicitly assigned by the VPN provider"
    )
    mode.add_argument(
        "--outbound-only",
        action="store_true",
        help="VPN-bound connections with no peer listener",
    )
    parser.add_argument(
        "--check", action="store_true", help="Only check network and forwarding"
    )
    args = parser.parse_args()
    logging.getLogger("websockets.server").setLevel(logging.CRITICAL)
    try:
        asyncio.run(run(args))
    except (OSError, ValueError, sqlite3.Error) as error:
        sys.exit(str(error))
    except KeyboardInterrupt:
        pass
