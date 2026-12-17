"""Exercise the live controller on ephemeral loopback sockets with a disposable engine."""

import asyncio
import contextlib
import json
import os
import socket
import ssl
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from websockets.asyncio.client import connect
from websockets.asyncio.server import serve

import serve as controller


async def check(directory):
    (directory / "phone.json").write_text(json.dumps({"COMPANION_LAB_HOST": "127.0.0.1"}))
    listening = asyncio.get_running_loop().create_future()
    tunnel = SimpleNamespace(address="127.0.0.1", interface="lo0", index=socket.if_nametoindex("lo0"))
    tunnel.current_address = lambda: tunnel.address
    gateway = SimpleNamespace(port=0, tasks=set(), generation="fixture", online=False, prove=lambda: asyncio.sleep(0))
    paired = True

    @contextlib.asynccontextmanager
    async def local_server(handler, host, port, **kwargs):
        # TLS pinning is exercised by companion_live_test.dart. Use plaintext
        # exclusively on ephemeral loopback here so no certificate is needed.
        kwargs.pop("ssl")
        async with serve(handler, "127.0.0.1", 0, **kwargs) as server:
            listening.set_result(server.sockets[0].getsockname()[1])
            yield

    spawn = asyncio.create_subprocess_exec
    children = []

    async def local_engine(*_, **kwargs):
        program = (
            "import sys\nsys.stdin.readline()\n"
            "print('{\"kind\":\"ready\",\"network\":\"public\",\"apiVersion\":2}', flush=True)\n"
            "sys.stdin.read()"
        )
        process = await spawn(sys.executable, "-c", program, **kwargs)
        children.append(process)
        return process

    read_fd, write_fd = os.pipe()
    with (
        os.fdopen(read_fd) as keyboard, os.fdopen(write_fd, "w"),
        patch.object(sys, "stdin", keyboard),
        patch.object(controller, "LAB", directory),
        patch.object(controller, "account", return_value=("fixture", "fixture")),
        patch.object(controller, "phone_authorized", side_effect=lambda _: paired),
        patch.object(ssl.SSLContext, "load_cert_chain"),
        patch.object(controller, "serve", local_server),
        patch.object(asyncio, "create_subprocess_exec", local_engine),
    ):
        service = asyncio.create_task(controller.host(tunnel, "127.0.0.1", gateway))
        try:
            port = await asyncio.wait_for(listening, 45)
            for stop in ("vpn", "pairing"):
                async with connect(
                    f"ws://127.0.0.1:{port}/live/session", proxy=None,
                    additional_headers={"Authorization": "Bearer fixture"},
                ) as phone:
                    assert json.loads(await asyncio.wait_for(phone.recv(), 45))["kind"] == "ready"
                    phone.transport.pause_reading()
                    if stop == "vpn":
                        # The previous helper closed after 3 + 6 seconds.
                        await asyncio.sleep(11)
                        assert gateway.online and children[-1].returncode is None
                        tunnel.current_address = lambda: "127.0.0.2"
                    else:
                        paired = False
                    # The controller must revoke the gateway and kill its engine
                    # even while the iPhone cannot read the close frame.
                    async with asyncio.timeout(3):
                        while gateway.online or children[-1].returncode is None:
                            await asyncio.sleep(.02)
                    phone.transport.resume_reading()
                    await asyncio.wait_for(phone.wait_closed(), 3)
                    assert phone.close_code == 1008, phone.close_code
                    assert ("VPN" if stop == "vpn" else "pairing") in phone.close_reason
                tunnel.current_address = lambda: tunnel.address
        finally:
            service.cancel()
            await asyncio.gather(service, return_exceptions=True)
    print("An 11-second LAN stall kept the same engine. VPN loss and revoked pairing stopped it within 3 seconds.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        asyncio.run(check(Path(directory)))
