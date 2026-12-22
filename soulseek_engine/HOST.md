# Soulseek engine on a computer (host build, API version 2)

> **Note (2026-12-14, `docs/archive/PLAN_5.2_SEARCH.md` D13):** only a Companion starts this engine, never a computer in the server role. A Linux machine running as the server never starts the Linux builds; they wait for a Linux Companion (docs/CROSS_PLATFORM_PLAN.md).

Plan 5.2, stage O9 (`docs/archive/PLAN_5.2_SEARCH.md`). The protocol half of the
engine (`src/Core`) is shared by the Android app and a host build for
`linux-x64`, `linux-arm64` and `osx-arm64`. The Companion starts the host
build for one delegated job (D10), drives it over a local socket with the
same API version 2 calls and callbacks as Mai-An's binder
(`mai_an_flutter/docs/SOULSEEK_ENGINE_CONTRACT.md`), and the downloads land
in a folder instead of MediaStore.

## 1. Layout

| Path | What |
|---|---|
| `src/Core/` | The protocol half: `Session*.cs`, `Calls.cs`, `Chat.cs`, `ShareIndex.cs`, `UploadSlots.cs`, `ServerConfig.cs`, `SafePath.cs`, `Json.cs`, `RouteCoverage.cs`, and `Platform.cs`: the seam (`IEnginePlatform`, `INetworkGate`, `IDownloadSink`, `IEngineEvents`, `EngineInfo.ApiVersion`). `ServerConstant.targets` writes the build-time server and version constants for both builds. |
| `src/Android/` | The Android half, unchanged in behaviour: `EngineService` (binder), `AndroidPlatform` + `AndroidCaller` (death watch), `CallbackProxy`, `VpnGate`/`VpnRoutes`, `MusicSink`, `PermissionActivity`, `Log`. Built by `SoulseekEngine.csproj` / `build.sh` as before. |
| `host/` | The host local API, file sink, VPN interface checks and socket binding. |
| `deps/` | The pinned Soulseek.NET source build for hosts, including the small listener patch. Android uses its existing NuGet package. |
| `build-host.sh` | Publishes the host builds and their manifest (§5). |
| `tools/FixtureServer/` | A loopback-only Soulseek server for tests (no real network, no real accounts). |
| `tools/HostInteropTest/` | Drives a host build over its socket against the fixture server and a fixture peer (§6). |

## 2. Starting it

```sh
maian-soulseek-engine --socket /path/private-dir/engine.sock \
    --downloads /path/to/Soulseek [--network vpn|loopback-test] [--accept-timeout 30]
maian-soulseek-engine --version
```

- `--socket`: an absolute path that doesn't exist yet, in a folder that exists
  and is private (mode 700; the engine refuses group/other access). Unix
  socket paths are short: at most 104 bytes on macOS, 108 on Linux (a longer
  one exits 2), so use a folder like `$TMPDIR/maian-<job>` or
  `$XDG_RUNTIME_DIR/maian`, not a deep app-support path. The socket
  is made mode 600 and removed as soon as the first caller connects: **one
  caller per process**.
- `--downloads`: absolute; created if missing. Files land at
  `<downloads>/<folder>/<file>` (§4).
- `--network vpn` (default) requires the Companion's O3 guard (§4).
  `--network loopback-test` is available only for loopback fixtures (§3).
- stdout: exactly one line once the socket listens:
  `{"ready":{"socket":"…","apiVersion":2,"engineVersion":N,"platform":"osx-arm64","pid":N,"network":"guarded"}}`.
  The log is on stderr. Never a password in either.
- `--version` prints `{"apiVersion":2,"engineVersion":N,"platform":"…","server":"host:port"|null}` and exits.
- Exit codes: `0` the caller's connection closed (or SIGTERM/SIGINT); `2`
  usage or socket problem; `3` nobody connected within `--accept-timeout`
  seconds.
- No linger: when the caller's connection closes, the session ends at once
  with no draining (binder death on Android) and the process exits. SIGTERM
  does the same.

The server is fixed at build time (`-p:SoulseekServer=host:port`), as on
Android; an engine built without one refuses `connect`.

## 3. The wire

One JSON object per line (`\n`), UTF-8, both ways. A request line is at most
68 KB (`Calls.MaxArgsBytes` + 4 KB); a longer one closes the connection.

**Requests** (caller → engine):

```json
{"seq": 12, "method": "download", "args": {"id": 7, "username": "peer", "filename": "@@music\\A\\01.flac", "size": 31457280}}
```

**Replies** (engine → caller), one per request, matched by `seq`, possibly out
of order:

```json
{"seq": 12, "result": {}}
{"seq": 13, "result": {"error": "Not connected to Soulseek."}}
```

`result` is always a JSON object; `{"error": "why"}` is a failure written for
the user, exactly as API v2's `call`. A malformed request gets
`{"seq": <seq or null>, "result": {"error": …}}`.

**Methods.** The binder's methods by name, with their arguments as an object,
then every API v2 `call` method (contract §6) by its own name:

| Method | Args | Result |
|---|---|---|
| `apiVersion` | – | `{"apiVersion": 2, "engineVersion": N, "platform": "<rid>", "network": "guarded", "guardLeaseSeconds": 15}` in VPN mode. Loopback reports `network: "loopback-test"` and omits `guardLeaseSeconds`. |
| `connect` | `{"username", "password", "listenPort", "networkId", "serverAddress"}` | `{}` once logged in or `{"error"}`. In VPN mode, use the guard's `interfaceName/IPv4` as `networkId` and its numeric IPv4 DNS answer as `serverAddress`. A build with an IPv4 literal can omit `serverAddress`. |
| `vpnGuard` | `{"ok": bool, "message"?: string}` | `{}` in VPN mode. Send `ok: true` before login and renew while the check holds. Send `ok: false` immediately on loss, optionally with a user-facing message. |
| `disconnect` | – | `{}`. Ends every search (`onSearchDone`) and download (`onTransfer` `cancelled`). |
| `setDraining` | `{"on": bool}` | `{}` |
| `search` / `cancelSearch` | `{"id", "query"}` / `{"id"}` | `{}` |
| `download` / `cancelDownload` | `{"id", "username", "filename", "size"}` / `{"id"}` | `{}`; progress comes as `onTransfer`. |
| `methods`, `setShares`, `setClientVersion`, `setUploadLimits`, `storageAccess`, `cancelUpload`, `setWishlist`, `sendMessage`, `ackMessage`, `roomList`, `joinRoom`, `leaveRoom`, `sayInRoom`, `privileges`, `userInfo`, `browse`, `cancelBrowse` | as contract §6 | as contract §6 |

Ordering, as Mai-An's link: `connect` runs on its own; API v2 call methods run
concurrently (await a reply before the next where order matters, as for
`setShares` parts); the binder's other methods run in arrival order, so a
`disconnect` is never stuck behind a login or a slow call.

**Callbacks** (engine → caller), the AIDL's names and arguments, with the JSON
strings carried as objects:

```json
{"cb": "onSearchResponse", "id": 3, "json": {"username": "peer", "files": […], …}}
{"cb": "onSearchDone", "id": 3, "error": null}
{"cb": "onTransfer", "id": 7, "json": {"state": "completed", "bytes": 31457280, "queuePosition": null, "message": null, "localPath": "/…/Album/01 - Title.flac"}}
{"cb": "onEnded", "reason": "network", "message": "The VPN dropped."}
{"cb": "onEvent", "type": "upload", "json": {…}}
```

Same rules as on Android: each `json` under 64 KB; when the engine ends the
session itself (`network`, `kicked`, `drained`, `shares`) only `onEnded` is
sent. Callbacks never block the engine: if the caller stops reading and 64 MB
are queued, ordinary callbacks are dropped (logged), as a full binder buffer
would. Replies and `onEnded` still queue.

### Fixtures: `--network loopback-test`

For tests only. `connect` must name `"networkId": "loopback-test"`, the
build's server must be a 127.x IPv4 literal, and every IP socket is bound to the loopback interface. A release build (official server)
can never pass it.

## 4. Host behaviour that differs from Android

| | Android | Host |
|---|---|---|
| Sink | MediaStore `Music/Soulseek/<folder>/<file>`, pending until done | `<downloads>/<folder>/<file>`; a hidden `.maian-<random>.part` until done, then renamed without overwriting (`name (1).ext`…, like MediaStore); deleted on failure or cancel, with the folder if the engine made it and it's empty. Names cut to 240 UTF-8 bytes. `localPath` is the absolute path. |
| Free space | the phone's external storage, 256 MB kept free | the downloads volume, 256 MB kept free ("Not enough free space on this computer…") |
| Audio names | Android's MIME table (`audio/*`) | a fixed music list: 3ga aac aif aifc aiff alac amr ape awb dff dsf flac m4a m4b mka mp2 mp3 mpc mpga oga ogg opus wav wma wv. The phone's search may show a file (a playlist, MIDI) the host refuses: "Only audio files can be downloaded." |
| VPN | `VpnGate`: the VPN Network, process + sockets bound to it | `HostGate` over O3's `IHostVpn` (below) |
| Foreground | a foreground service while online | nothing; the process lives for one job |
| Shares | read permission (`storageAccess`) | the share root must be listable; uploads resolve links with `realpath` and must stay inside the root |
| User description | "Mai-An for Android" | "Mai-An" |

### The O3 contract

1. Start a fresh `HostVpnGuard` for the job. Await `check()` and use the
   verdict's interface name and address. The guard verifies all public IPv4
   routes and DNS and keeps monitoring until the job ends. Subscribe to
   failure before sending any credentials.
2. Get the server name from the engine's `--version` response. If it is a
   hostname, call `HostVpnGuard.resolveIPv4(host)` and pass the answer as
   `connect.serverAddress`. The engine uses that literal and the port baked
   into the build. It performs no DNS lookups on the host.
3. Start the engine with `--network vpn`, check its versions, and send
   `vpnGuard {"ok": true}` before `connect`. Send `networkId` as
   `interfaceName/IPv4`, for example `utun4/10.2.0.2`. Renew with a current
   successful guard check well inside `guardLeaseSeconds` (every three
   seconds fits the current 15-second lease).
4. On guard failure, send `vpnGuard {"ok": false, "message": "..."}` or close
   the local socket. Keep the guard running until the socket closes. On
   normal completion, disconnect and close the socket. Treat an unexpected
   `onEnded` or control socket closure as a failed session.

The engine checks the selected tunnel's interface identity and IPv4 address
before login and rechecks the interface and lease while online. macOS also
observes address changes. Linux recognizes WireGuard and TUN
interfaces through iproute2. macOS recognizes `utun` interfaces. O3 checks the
host's public routing and DNS, and the engine enforces the selected interface
on its sockets with `SO_BINDTODEVICE` on Linux and `IP_BOUND_IF` or
`IPV6_BOUND_IF` on macOS. Soulseek.NET uses dual-mode IPv6 sockets for its
outgoing IPv4 connections. The engine binds those sockets to the VPN's IPv4
address, which limits dual-mode sockets to IPv4-mapped traffic. It reads the
interface binding back before each connect and before listening. It checks
the binding and local address on accept. Revocation ends the session and reports `onEnded` while the
controller is attached. A failure or expired lease requires a fresh process.
Closing the controller socket also exits the process.

## 5. Building and shipping

```sh
./build-host.sh --release                 # official network, all three platforms
./build-host.sh 127.0.0.1:22420 osx-arm64 # a test server, one platform
```

Needs the .NET SDK (10 or newer), curl, tar, patch, a SHA-256 utility,
and access to NuGet and GitHub. The host build fetches the pinned upstream
source, verifies its SHA-256, and applies the listener patch under `deps/obj`. Output in `dist/host/<engineVersion>/`:

- `<rid>/maian-soulseek-engine` (self-contained, single file, trimmed with
  `Trimming.xml`) and `<rid>/LICENSE` (Soulseek.NET's Additional Terms 2(d));
- `manifest.json`: `{"name", "engineVersion", "apiVersion", "server",
  "builtAt", "files": [{"rid", "path", "size", "sha256"}]}`;
- `manifest.json.sig` when `MAIAN_HOST_SIGNING_KEY` names an Ed25519 private
  key (PEM): `openssl pkeyutl -sign -rawin` over the manifest bytes, base64.
  The Companion verifies it with the matching public key, then each file's
  `sha256`, then the running binary's `apiVersion`/`engineVersion` against the
  manifest before starting a job (engine updates "signed, version-checked",
  like the APK).

The osx-arm64 binary must be code-signed to run on Apple silicon: the SDK
signs it ad hoc when built on a Mac. A Developer ID signature and
notarization, if wanted, come after.

## 6. Tests

```sh
DOTNET_ROLL_FORWARD=Major dotnet run --project tools/CallsTest   # and the other tools, as before
DOTNET_ROLL_FORWARD=Major dotnet run --project tools/HostSinkTest
./tools/host-interop.sh                     # build + interop against fixtures, this platform
./tools/host-interop.sh --published FILE    # the same against a published binary
./tools/host-interop-linux.sh               # published Linux builds in ubuntu:24.04, --network none
```

`tools/HostInteropTest` starts `tools/FixtureServer` (127.0.0.1 only) and an
in-process fixture peer sharing generated files, launches the host engine with
`--network loopback-test`, and over the socket checks: `apiVersion`, `methods`,
bad requests, `connect` refusals, login, search answers, downloads landing
byte-for-byte in the downloads folder, a name clash, cancel and failure
leaving nothing behind, `disconnect` finals, and the process exiting when the
caller goes. It never touches the real network and uses throwaway fixture
accounts only.

The guarded fixture also exercises the production socket binding, checks
that the engine requires a live VPN lease before login, and verifies
termination and partial-file cleanup when the guard fails, its lease
expires, or the controller closes the socket.

```sh
./tools/host-guard.sh                      # guarded loopback fixture
./tools/host-guard.sh --published FILE     # guarded fixture, standalone binary
./tools/host-guard-linux.sh                # isolated containers and live interface removal
./tools/socket-binding-linux.sh            # kernel interface enforcement, both socket families
```
