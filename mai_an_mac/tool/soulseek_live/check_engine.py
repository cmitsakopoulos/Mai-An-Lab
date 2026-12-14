"""Exercise CompanionLive with a private Soulfind and a socket-limited local proxy."""

import asyncio
import base64
import contextlib
import hashlib
import json
import os
import secrets
import socket
import sqlite3
import ssl
import subprocess
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import serve as controller
from gateway import relay
from serve import DLL, HERE, LAB, tone
from websockets.asyncio.client import connect
from websockets.exceptions import InvalidStatus

sys.path.insert(0, str(HERE.parents[2] / "soulseek_engine/tools/TestPeer"))
from fixture_account import seed_one_day

PORT, PEER, ENGINE = 47931, 47932, 47933
ROUTES = {2271: PORT, PEER: PEER}
INNER = (
    HERE.parents[2] / "soulseek_engine/tools/TestPeer/bin/Release/net10.0/TestPeer.dll"
)
POLICY = '(version 1)(allow default)(deny network*)(allow network-bind (local ip "*:*"))(allow network-inbound (local tcp "localhost:*"))(allow network-outbound (remote tcp "localhost:*"))'


async def local_proxy(reader, writer):
    try:
        count = (await reader.readexactly(2))[1]
        methods = await reader.readexactly(count)
        assert 2 in methods
        writer.write(b"\x05\x02")
        assert await reader.readexactly(1) == b"\x01"
        user = await reader.readexactly((await reader.readexactly(1))[0])
        key = await reader.readexactly((await reader.readexactly(1))[0])
        assert user == b"live" and key == b"isolated-test-only"
        writer.write(b"\x01\x00")
        version, command, _, kind = await reader.readexactly(4)
        assert (version, command) == (5, 1)
        if kind == 1:
            address = socket.inet_ntoa(await reader.readexactly(4))
        else:
            assert kind == 3
            address = (
                await reader.readexactly((await reader.readexactly(1))[0])
            ).decode()
        port = int.from_bytes(await reader.readexactly(2), "big")
        assert address == "127.0.0.1" and port in ROUTES
        other = await asyncio.open_connection("127.0.0.1", ROUTES[port])
        writer.write(b"\x05\x00\x00\x01" + bytes(6))
        await relay(reader, writer, *other)
    finally:
        writer.close()


async def stream_file(event, send, id, expected):
    hashed = hashlib.sha256()
    received = 0
    while received < expected.stat().st_size:
        frame = await event("fileChunk")
        chunk = base64.b64decode(frame["data"], validate=True)
        assert (
            frame["id"] == id
            and frame["offset"] == received
            and 0 < len(chunk) <= 128 * 1024
        )
        hashed.update(chunk)
        received += len(chunk)
        await send({"method": "download", "id": id, "received": received})
    final = await event("fileEnd")
    with expected.open("rb") as source:
        assert (
            final["size"] == received
            and hashed.digest() == hashlib.file_digest(source, "sha256").digest()
        )


def generate_files(share):
    for ext, duration in (("wav", 40), ("flac", 185), ("mp3", 4), ("m4a", 4)):
        source = f"sine=frequency=523:duration={duration}"
        if ext == "flac":
            source = (
                f"{source}[tone];anoisesrc=color=pink:seed=421:amplitude=0.08:"
                f"sample_rate=44100:duration={duration}[noise];[tone][noise]amix,"
                "aformat=sample_fmts=s16"
            )
        subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-loglevel",
                "error",
                "-f",
                "lavfi",
                "-i",
                source,
                "-ac",
                "2",
                "-ar",
                "44100",
                "-metadata",
                "title=File trial " + ext,
                str(share / ("File trial " + ext + "." + ext)),
            ],
            check=True,
        )
    if os.environ.get("MAIAN_SEARCH_UI_SIMULATOR"):
        album = share / "Conversion fixture"
        album.mkdir()
        for track in (1, 2):
            subprocess.run([
                "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                "-i", f"sine=frequency={440 * track}:duration=12",
                "-ac", "2", "-ar", "44100",
                "-metadata", f"title=Trial {track}", "-metadata", "artist=Fixture artist",
                "-metadata", "album=Conversion fixture", "-metadata", f"track={track}",
                str(album / f"Trial {track}.flac"),
            ], check=True)
    (share / "File trial notes.txt").write_bytes(
        b"Original non-audio file\n" + bytes(range(256))
    )
    assert (share / "File trial wav.wav").stat().st_size > 4 * 1024 * 1024
    assert (share / "File trial flac.flac").stat().st_size > 4 * 1024 * 1024


def file_hash(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


async def run_search_ui(simulator, root, certificate, token, wav):
    devices = json.loads(
        await asyncio.to_thread(
            subprocess.check_output,
            ["xcrun", "simctl", "list", "devices", "booted", "-j"],
            text=True,
        )
    )["devices"]
    if not any(d["udid"] == simulator for group in devices.values() for d in group):
        raise ValueError("Select a booted simulator UDID.")
    # The token and certificate are disposable, confined to this loopback fixture.
    config = root / "search-ui.json"
    config.write_text(
        json.dumps(
            {
                "COMPANION_LAB_HOST": "127.0.0.1",
                "COMPANION_LAB_CERT": base64.b64encode(
                    ssl.PEM_cert_to_DER_cert(certificate.read_text())
                ).decode(),
                "REGULAR_SEARCH_TEST_KEY": token,
                "MAIAN_SOULFIND_HOST": "127.0.0.1",
                "MAIAN_SOULFIND_PORT": str(PORT),
                "TEST_ALBUM": json.dumps({
                    f.name: f.stat().st_size
                    for f in (wav.parent / "Conversion fixture").glob("*.flac")
                }),
                "TEST_FILES": json.dumps(
                    {
                        f.name: file_hash(f)
                        for f in wav.parent.glob("File trial*")
                    }
                ),
            }
        )
    )
    process = await asyncio.create_subprocess_exec(
        "flutter",
        "test",
        "--no-pub",
        "-d",
        simulator,
        f"--dart-define-from-file={config}",
        "integration_test/regular_soulseek_search_test.dart",
        cwd=HERE.parents[2] / "mai_an_flutter",
        env={**os.environ, "MAIAN_IOS_DIRECT": "1"},
    )
    try:
        if await process.wait():
            raise RuntimeError("Regular Search integration test failed.")
    finally:
        if process.returncode is None:
            process.kill()
            await process.wait()


async def controller_check(directory, wav):
    root = directory / "controller"
    identity = root / "identity-127.0.0.1"
    identity.mkdir(parents=True)
    await asyncio.to_thread(
        subprocess.run,
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-days",
            "1",
            "-subj",
            "/CN=isolated",
            "-addext",
            "subjectAltName=IP:127.0.0.1",
            "-keyout",
            identity / "key.pem",
            "-out",
            identity / "cert.pem",
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    tls = ssl.create_default_context(cafile=str(identity / "cert.pem"))
    token = secrets.token_urlsafe(32)
    digest = hashlib.sha256(token.encode()).hexdigest()
    home = root / "current/run/home"
    home.mkdir(parents=True)
    db = sqlite3.connect(home / "companion.db")
    db.execute("create table settings(key text, value text)")
    db.execute(
        "insert into settings values('device_keys', ?)",
        (json.dumps({digest: {"kind": "phone"}}),),
    )
    db.commit()
    (root / "phone.json").write_text(json.dumps({"COMPANION_LAB_HOST": "127.0.0.1"}))
    tunnel = SimpleNamespace(
        current_address=lambda: "127.0.0.1",
        address="127.0.0.1",
        interface="lo0",
        index=socket.if_nametoindex("lo0"),
    )

    async def local_proof():
        pass  # The test supplies an isolated local proxy. No public forwarding claim.

    gateway = SimpleNamespace(
        port=0,
        online=False,
        prove=local_proof,
        generation="isolated-test-only",
        tasks=set(),
    )
    read_fd, write_fd = os.pipe()
    url = "wss://127.0.0.1:47380/live/session"

    async def open_session(key):
        return await connect(
            url,
            ssl=tls,
            proxy=None,
            additional_headers={"Authorization": "Bearer " + key},
        )

    with (
        os.fdopen(read_fd) as keyboard,
        os.fdopen(write_fd, "w"),
        patch.object(controller, "LAB", root),
        patch.object(
            controller,
            "account",
            return_value=("isolatedcontroller", "local-simulation"),
        ),
        patch.object(sys, "stdin", keyboard),
    ):
        selected = directory / "selected-on-mac"
        selected.mkdir()
        (selected / "Chosen.wav").write_bytes(wav.read_bytes())
        (selected / "outside.wav").symlink_to(wav)
        (selected / "outside-folder").symlink_to(wav.parent, target_is_directory=True)
        (selected / "notes.txt").write_text("local")
        service = asyncio.create_task(controller.host(tunnel, "127.0.0.1", gateway, share_folder=selected))
        try:
            for attempt in range(50):
                try:
                    await open_session("wrong")
                except InvalidStatus as err:
                    assert err.response.status_code == 403
                    break
                except OSError:
                    await asyncio.sleep(0.05)
                else:
                    raise AssertionError("Unauthorized phone accepted")
            if simulator := os.environ.get("MAIAN_SEARCH_UI_SIMULATOR"):
                await run_search_ui(simulator, root, identity / "cert.pem", token, wav)
                return
            if "--flutter-community" in sys.argv:
                cert = ssl.PEM_cert_to_DER_cert((identity / "cert.pem").read_text())
                child = await asyncio.create_subprocess_exec("flutter", "test", "--no-pub", "--reporter", "expanded",
                    "test/paired_community_fixture_test.dart", cwd=HERE.parents[2] / "mai_an_flutter",
                    env={**os.environ, "MAIAN_LOCAL_PEER_CERT": base64.b64encode(cert).decode(), "MAIAN_LOCAL_PEER_KEY": token, "MAIAN_LOCAL_WISHLIST": str("--wishlist" in sys.argv)})
                assert await child.wait() == 0
                return
            ws = await open_session(token)
            try:

                async def event(kind):
                    while True:
                        item = json.loads(await ws.recv())
                        if item["kind"] == "ended": raise AssertionError(item)
                        if item["kind"] == kind:
                            return item

                ready = await event("ready")
                assert ready["network"] == "public" and ready["community"] == 1
                assert len(ready["accountScope"]) == 64
                (directory / "upload").touch()
                for _ in range(200):
                    if (directory / "upload.verified").is_file():
                        break
                    await asyncio.sleep(.1)
                else:
                    raise AssertionError("Peer did not verify selected Mac share and upload")
                print("Controlled peer verified the selected Mac folder, exact uploaded bytes and refusal of an unshared file.", flush=True)
                async def community(name, args):
                    await ws.send(json.dumps({"method": "call", "id": 71, "name": name, "args": args}))
                    reply = await event("reply")
                    assert reply["id"] == 71
                    data = json.loads(reply["json"])
                    assert "error" not in data, (name, data)
                    return data

                await community("roomList", {})
                await community("joinRoom", {"room": "controlled-local-room"})
                await community("sayInRoom", {"room": "controlled-local-room", "message": "local room check"})
                await community("leaveRoom", {"room": "controlled-local-room"})
                await community("sendMessage", {"username": "localtestpeer", "message": "local private check"})
                await community("setWishlist", {"terms": ["Original test melody"]})
                await community("privileges", {})
                await community("browse", {"id": 8, "username": "localtestpeer"})
                while True:
                    item = await event("event")
                    if item.get("type") == "browse":
                        assert any(f["filename"].endswith("Original test melody.wav") for f in json.loads(item["json"])["files"])
                        break
                    if item.get("type") == "browseDone":
                        raise AssertionError(item)
                print("Paired socket room, PM, wishlist, privileges and peer browse passed.", flush=True)
                try:
                    _, incoming = await asyncio.open_connection("127.0.0.1", ENGINE)
                except ConnectionRefusedError:
                    pass
                else:
                    incoming.close()
                    raise AssertionError(
                        "The outbound-only engine opened a peer listener"
                    )
                await ws.send(
                    json.dumps(
                        {"method": "search", "id": 10, "query": "Original test melody"}
                    )
                )
                result = json.loads((await event("searchResponse"))["json"])
                file = result["files"][0]
                await ws.send(
                    json.dumps(
                        {
                            "method": "download",
                            "id": 11,
                            "username": result["username"],
                            "filename": file["filename"],
                            "size": file["size"],
                            "fileStream": 1,
                        }
                    )
                )

                async def send_ws(command):
                    await ws.send(json.dumps(command))

                await stream_file(event, send_ws, 11, wav)
                db.execute("delete from settings")
                db.commit()
                await asyncio.wait_for(ws.wait_closed(), 5)
                assert not gateway.online
                print(
                    "Outbound-only TLS controller: refused an unknown key; logged in, searched and downloaded a byte-exact WAV from a reachable peer with the listener closed; ended on revocation.",
                    flush=True,
                )
            finally:
                await ws.close()
        finally:
            service.cancel()
            await asyncio.gather(service, return_exceptions=True)
            db.close()


async def test(directory):
    env = {
        **os.environ,
        "DOTNET_ROLL_FORWARD": "Major",
        "DOTNET_EnableDiagnostics": "0",
    }
    children = []

    async def spawn(*argv, output=False, engine=False):
        args = list(argv) if engine else ["sandbox-exec", "-p", POLICY, *argv]
        child = await asyncio.create_subprocess_exec(
            *args,
            env=env,
            cwd=directory,
            stdin=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
            limit=2 * 1024 * 1024,
            stdout=asyncio.subprocess.PIPE if output else asyncio.subprocess.DEVNULL,
        )
        children.append(child)
        return child

    proxy = await asyncio.start_server(local_proxy, "127.0.0.1", 47387)
    try:
        await spawn(
            LAB / "bin/soulfind", "-p", str(PORT), "-d", directory / "server.db"
        )
        for i in range(50):
            try:
                _, writer = await asyncio.open_connection("127.0.0.1", PORT)
                writer.close()
                break
            except OSError:
                await asyncio.sleep(0.1)
        if "--wishlist" in sys.argv:
            seed_one_day(directory / "server.db", "isolatedcontroller", "local-simulation")
        share = directory / "peer-share"
        share.mkdir()
        wav = share / "Original test melody.wav"
        tone(wav)
        await asyncio.to_thread(generate_files, share)
        peer = await spawn(
            "dotnet",
            INNER,
            "share",
            "--server",
            f"127.0.0.1:{PORT}",
            "--user",
            "localtestpeer",
            "--pass",
            "local-simulation",
            "--listen",
            str(PEER),
            "--dir",
            share,
            "--all-files", "--verify-community-share", str(directory / "upload"),
            output=True,
        )
        while line := await peer.stdout.readline():
            if b"logged in" in line:
                break
        else:
            raise RuntimeError("Private peer could not log in.")
        if "--community" in sys.argv or "--flutter-community" in sys.argv:
            await controller_check(directory, wav)
            return
        process = await spawn("dotnet", DLL, output=True, engine=True)

        def send(obj):
            process.stdin.write(json.dumps(obj).encode() + b"\n")

        async def event(kind):
            while line := await process.stdout.readline():
                item = json.loads(line)
                if item["kind"] == kind:
                    return item
                if item["kind"] == "ended":
                    raise RuntimeError("Engine ended.")
            raise RuntimeError("Engine closed before " + kind)

        send(
            {
                "port": ENGINE,
                "serverAddress": "127.0.0.1",
                "username": "isolatedclient",
                "password": "local-simulation",
                "generatedShare": str(wav),
                "generation": "isolated-test-only",
            }
        )
        assert (await event("ready"))["apiVersion"] == 2
        print("Isolated Soulfind login passed.", flush=True)
        for call, args in [
            ("privileges", {}),
            ("setWishlist", {"terms": ["original"]}),
            ("roomList", {}),
        ]:
            send({"method": "call", "id": 1, "name": call, "args": args})
            result = json.loads((await event("reply"))["json"])
            assert "error" not in result, call
        print("Privileges, wishlist and room list passed.", flush=True)
        send({"method": "search", "id": 2, "query": "Original test melody"})
        results = json.loads((await event("searchResponse"))["json"])
        entry = results["files"][0]
        assert results["username"] == "localtestpeer"
        send(
            {
                "method": "download",
                "id": 3,
                "username": results["username"],
                "filename": entry["filename"],
                "size": entry["size"],
                "fileStream": 1,
            }
        )

        async def send_pipe(command):
            send(command)
            await process.stdin.drain()

        await stream_file(event, send_pipe, 3, wav)
        for i, original in enumerate(sorted(share.glob("File trial*")), 20):
            send({"method": "search", "id": i, "query": original.stem})
            while True:
                hit = await event("searchResponse")
                if hit["id"] == i:
                    break
            entry = next(
                f
                for f in json.loads(hit["json"])["files"]
                if f["filename"].endswith(original.name)
            )
            send(
                {
                    "method": "download",
                    "id": i + 100,
                    "username": "localtestpeer",
                    "filename": entry["filename"],
                    "size": entry["size"],
                    "fileStream": 1,
                }
            )
            await stream_file(event, send_pipe, i + 100, original)
            print(
                f"SHA-256 matched {original.name} ({entry['size']} bytes).", flush=True
            )
            # Complete the asynchronous search before starting another job.
            while (await event("searchDone"))["id"] != i:
                pass
        print(
            "Real peer search and byte-exact generated WAV download passed on the private server.",
            flush=True,
        )
        process.kill()
        await process.wait()
        await controller_check(directory, wav)
    finally:
        for child in reversed(children):
            if child.returncode is None:
                with contextlib.suppress(ProcessLookupError):
                    child.kill()
            await child.wait()
        proxy.close()
        await proxy.wait_closed()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as scope:
        asyncio.run(
            asyncio.wait_for(
                test(Path(scope)),
                900 if os.environ.get("MAIAN_SEARCH_UI_SIMULATOR") else 240,
            )
        )
