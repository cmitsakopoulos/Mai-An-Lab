# Mai-An Soulseek Engine

A UI-less Android app (`com.maian.soulseek_engine`) that runs Soulseek for Mai-An. Mai-An binds to its service over AIDL and shows every screen itself. The engine stays offline until Mai-An asks, connects only through a VPN, and goes offline when Mai-An does.

- Contract with Mai-An: [`mai_an_flutter/docs/SOULSEEK_ENGINE_CONTRACT.md`](../mai_an_flutter/docs/SOULSEEK_ENGINE_CONTRACT.md)
- Plan and reasons: [`mai_an_flutter/docs/SOULSEEK_INVESTIGATION.md`](../mai_an_flutter/docs/SOULSEEK_INVESTIGATION.md)

Built on [Soulseek.NET](https://github.com/jpdillingham/Soulseek.NET), used unmodified. Soulseek.NET is GPL-3.0 with Additional Terms under its Section 7, so the engine is under the same licence: the full text, Additional Terms included, is in [`LICENSE`](LICENSE) and ships inside the APK as `assets/LICENSE`. This engine is not maintained by, endorsed by, or affiliated with the Soulseek.NET project or its author(s).

## What's where

| File | What it does |
|---|---|
| `src/EngineService.cs` | The bound service and the AIDL stub. It checks every caller's signature, and runs in the foreground only while a session is up. |
| `src/Session.cs` | One session: login, search, downloads, draining. Ends on disconnect, VPN change, server kick, finished drain, or Mai-An dying. |
| `src/VpnGate.cs` | The VPN lock. The default network must be the VPN Mai-An checked, and it must route all public IPv4 (`src/VpnRoutes.cs`). The process and every socket are bound to it, and the session ends the moment it changes, routes included. |
| `src/MusicSink.cs` | Saves downloads to `Music/Soulseek/<folder>/<file>` through MediaStore. |
| `src/CallbackProxy.cs` | One-way callbacks to Mai-An. .NET's generated proxy ignores `oneway`. |
| `src/ServerConfig.cs` | The server, fixed at build time. An engine built without one can't connect anywhere. |
| `src/SafePath.cs`, `src/Json.cs` | The peer filename rules and the contract's JSON. |
| `tools/TestPeer/` | A Mac-side test peer: it shares a folder, or searches and downloads. |

## Build

You need the .NET 10 SDK with the Android workload (`~/.dotnet`), the Android SDK at `$ANDROID_HOME`, and JDK 17.

```sh
./build.sh --release    # the Soulseek network (server.slsknet.org:2271): what releases ship
./build.sh              # test server = this Mac's Wi-Fi address, port 2242
./build.sh host:port    # another test server
```

The APK lands in `bin/Release/net10.0-android/android-arm64/com.maian.soulseek_engine-Signed.apk`.
- It's signed with Mai-An's release key, read from `../mai_an_flutter/android/key.properties` (passwords passed through the environment). The same key as Mai-An is what lets Android accept the shared permission and Mai-An trust the engine. Without that file `build.sh` stops. To build your own pair, make a keystore and a `key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`) and build Mai-An with it too.
- Its version code is the number of minutes since 2026-01-01, so each build is newer than the last.
- The Mac companion finds it and offers it to the phone alongside the app update (`mai_an_mac/README.md`).

It's built for arm64 only, without AOT: the AOT pack isn't published for Apple-silicon hosts, and the engine runs only during a session.

## Test against Soulfind

Mai-An is a full client since milestone M4 (chat, rooms, search, downloads, uploads), so release builds use the real network, and only with a non-empty share. Development still happens against [Soulfind](https://github.com/soulfind-dev/soulfind), a server meant for local testing.

1. **Server** (on the Mac, built in `~/Developer/soulfind`; new accounts register on first login):
   ```sh
   cd ~/Developer/soulfind-data && ~/Developer/soulfind/bin/soulfind -d soulfind.db -p 2242
   ```
   Upstream's current code fails at startup with macOS's own SQLite (`SQLite error 7` in `Database.config`). The local copy skips that optional setting.
2. **A peer that shares something**: three short test tones are in `~/Developer/soulseek_test_share`.
   Log it in with the Mac's Wi-Fi address, not 127.0.0.1: Soulfind hands peers the address it saw, and the phone can't reach the Mac's 127.0.0.1.
   ```sh
   dotnet run --project tools/TestPeer -c Release -- share --server "$(ipconfig getifaddr en0):2242" \
       --user peer1 --pass test --listen 50001 --dir ~/Developer/soulseek_test_share
   ```
3. **Check from the Mac** (optional):
   ```sh
   dotnet run --project tools/TestPeer -c Release -- search --server 127.0.0.1:2242 \
       --user probe --pass test --listen 50002 --query "sine tone" --download /tmp/slsk
   ```
4. **On the phone**:
   - Install this engine and Mai-An through the companion.
   - In Settings → Account → Soulseek, set any username and password, plus a listen port.
   - Turn on the VPN, then search "sine tone" with the Soulseek pill.

   The phone must reach the Mac while the VPN carries everything else. With ProtonVPN, allow LAN connections: LAN addresses then go straight to the Mac, and they never reach the internet. The engine refuses split-route VPNs, because a socket bound to a VPN still leaves through Wi-Fi for any address the VPN doesn't route (`src/VpnRoutes.cs`). That includes Tailscale without an exit node. To use Tailscale, pick an exit node and build with the Mac's Tailscale address.

   Check the route rules on the Mac with `dotnet run --project tools/RouteCoverageTest`.
   Check the call dispatch (API version 2) with `dotnet run --project tools/CallsTest`, the share index with `dotnet run --project tools/ShareIndexTest`, and the upload queue with `dotnet run --project tools/UploadSlotsTest`.

Logs: `adb logcat -s SoulseekEngine`.
