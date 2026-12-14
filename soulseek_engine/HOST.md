# Soulseek engine on a computer (host build, API version 2)

Plan 5.2, stage O9 (`docs/PLAN_5.2_SEARCH.md`). The protocol half of the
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
| `host/` | The host half: `LocalApi` (the socket), `HostPlatform`, `FileSink`, `HostGate` (+ the O3 contract `IHostVpn`), `Log` (stderr), `Program`. |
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
- `--network vpn` (default): the host's VPN check, O3 (§3). Until O3 is built
  in, every `connect` is refused with "This computer's Soulseek engine can't
  check its VPN yet, so it won't go online." (fail closed, rule 1).
  `--network loopback-test`: fixtures only, see §3.
- stdout: exactly one line once the socket listens:
  `{"ready":{"socket":"…","apiVersion":2,"engineVersion":N,"platform":"osx-arm64","pid":N,"network":"none"}}`.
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
| `apiVersion` | – | `{"apiVersion": 2, "engineVersion": N, "platform": "<rid>"}` |
| `connect` | `{"username", "password", "listenPort", "networkId"}` | `{}` once logged in, else `{"error"}`. Blocks like the binder's. `networkId` is the VPN O3 checked (or `loopback-test`). |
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
are queued, further callbacks are dropped (logged), as a full binder buffer
would; replies are never dropped.

### Fixtures: `--network loopback-test`

For tests only. `connect` must name `"networkId": "loopback-test"`, the
build's server must be a 127.x IPv4 literal, and every socket is bound to
127.0.0.1, so nothing leaves the computer. A release build (official server)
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

### The O3 contract (`host/src/HostGate.cs`)

O3 implements `IHostVpn` and plugs it in at `--network vpn` (`Program.cs`,
where `NoHostVpn` stands today). The engine's `HostGate` calls:

1. `Check(networkId, needDns, out why)` before logging in: the interface is an
   up VPN with an IPv4 address, it carries every public IPv4 route
   (`RouteCoverage` is pure and portable), and when the server is a name
   (`needDns`) the DNS servers are reached through it. Returns a
   `HostVpnLink(NetworkId, InterfaceName, Address, OverCellular)` or null and a
   reason written for the user.
2. `Watch(link, needDns, lost)` right after, then `Check` once more; a
   different link fails the connect ("The VPN changed while connecting").
   `lost(why)` at most once, from any thread, on the first failed re-check
   after any network change; the session ends at once with
   `onEnded("network", why)`.
3. `Bind(socket, link)` on every outgoing socket before it connects: macOS
   `IP_BOUND_IF`, Linux `SO_BINDTODEVICE`. A throw aborts that connection.
   Accepted sockets are checked by the gate itself (they must have arrived at
   `link.Address`, the only address the engine listens on).
4. `Dispose` of the watch when the session ends.

The Companion runs O3's check too before starting a job (as Mai-An checks
before the phone's engine does) and passes the `networkId` it checked;
the engine checks again itself and holds the line.

### Who checks what (rule 1 on a host)

O3's guard (`mai_an_core/lib/src/host_vpn*.dart`, Dart) covers the
Companion's own connections (Qobuz/Deezer, its DNS). It can't reach the
engine's: Soulseek.NET opens those inside the engine process.

| Connection | Covered by O9 (this build) | Still owed, and by which step |
|---|---|---|
| Server, peer, transfer, distributed (outgoing) | Every Soulseek.NET `Connection` calls `configureSocket` (checked in its source), which goes through `HostGate.BindSocket(strict)` → `IHostVpn.Bind`; a throw aborts the connection | A real `Bind`: Linux `SO_BINDTODEVICE` (`SOL_SOCKET` 1, option 25, any family); macOS `IP_BOUND_IF` (`IPPROTO_IP` 0, option 25) for AF_INET and `IPV6_BOUND_IF` (`IPPROTO_IPV6` 41, option 125) for the dual-mode AF_INET6 sockets `new TcpClient()` makes; read back with `getsockopt`. **O10** (Linux), **O13** (macOS) |
| Inbound (peers connecting to us) | The listener binds to `link.Address` only; an accepted socket that arrived elsewhere is refused | An address alone doesn't prove the interface (O3): the listening socket must get the interface option, read back, **before `listen`**. Soulseek.NET 10.0.2 makes its `TcpListener` internally in `ConnectAsync` with no hook, so this needs one of: no listener on hosts (`enableListener: false`, peers reach us through server-relayed connections we open, all bound), an upstream option, or a replaced listener. **O10/O13** decide and prove it |
| VPN up, all public IPv4 through it | `Check` before login, `Watch` + `Check` again, `lost` → `onEnded("network")`, no reconnect; `NoHostVpn` refuses every connect until a real check exists | A real `Check`/`Watch` for the engine process (agreed, model B: the Companion's `HostVpnGuard` verifies and passes `VpnVerdict.interfaceName`/`localAddress` as `networkId`; the engine re-verifies the interface still has it and watches it; the Companion holds the guard for the whole job and kills the engine on a failed verdict **or** if the control socket drops). **O10/O13** |
| DNS for the server's name | Not covered on a host: `Session` resolves with the system resolver (on Android the process is bound to the VPN) | Agreed: the Companion resolves with O3's `HostVpnGuard.resolveIPv4(host)` (being added by O3: the packaged bound resolver, cancelled on verdict loss) and passes the numeric address (a new `connect` argument); a host build refuses a bare name otherwise. **O10/O13** |
| Proof | Loopback fixtures only (`--network loopback-test`) | Every engine socket checked under the real process, dual-stack and inbound included: O3's Linux namespace socket-table check rerun against the engine; a fixture job on the Mac and in a Linux VM with the VPN off, split, and dropped mid-job. **O10/O13** |

Agreed with the O3 worker (model B) and reported to the lead. Until O10/O13
have that evidence, `--network vpn` stays closed (`NoHostVpn`).

## 5. Building and shipping

```sh
./build-host.sh --release                 # official network, all three platforms
./build-host.sh 127.0.0.1:22420 osx-arm64 # a test server, one platform
```

Needs the .NET SDK (10 or newer) and network access to nuget.org for the
runtime packs. Output in `dist/host/<engineVersion>/`:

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

### Verified (2026-12-14, O9)

| Platform | How | Result |
|---|---|---|
| osx-arm64 | Mac, framework-dependent build on .NET 11 (roll-forward) | interop 56 ok |
| osx-arm64 | published single file (16 MB, trimmed, ad hoc signed) | interop 56 ok |
| linux-arm64 | published single file in ubuntu:24.04, Docker on the Mac, no network | interop 56 ok |
| linux-x64 | the same under Docker's x86-64 emulation (not native hardware) | interop 56 ok |
| release build | `--release` osx-arm64: `--version` names server.slsknet.org:2271; `--network loopback-test` refuses connect; manifest signed with a throwaway Ed25519 key verifies, a changed manifest doesn't | ok |
| Android | APK build not run (no Android workload or SDK on this Mac); `src/Core` + `src/Android` compiled against Mono.Android 36.1.135 reference assemblies with AIDL stand-ins | 0 errors |

Not verified here: the APK on a device, native linux-x64 hardware, a real
VPN (no `IHostVpn` yet; §4), Developer ID signing and notarization.

