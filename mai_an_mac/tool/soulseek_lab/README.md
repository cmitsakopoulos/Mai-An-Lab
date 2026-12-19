# iPhone Soulseek via a Mac Companion

This opt-in prototype lets an iPhone control one Soulseek session on a Mac. Pair with the Mac, start the session, search for a test track and tap the result to download it. The iPhone displays transfer progress, imports the completed WAV into Mai An's Music library and plays the indexed track. The Mac owns the synthetic credentials, share and every Soulseek socket. Leaving the session, losing the Mac, or losing the tunnel takes the controller offline. Starting another session requires a tap.

## Run the private network

Use a Mac with Xcode and an installed iOS simulator, CocoaPods, Flutter and Dart on PATH, Python 3, OpenSSL with `-addext`, Go 1.23.1 or later, .NET SDK 10 or later, LDC with Dub, and FFmpeg. Builds fetch their normal dependencies. The runtime network is local. Development used Flutter 3.44.8, Xcode 27.2, LDC 1.43.0, Go 1.27.5 and .NET 11 with major runtime roll-forward.

From the checkout root in one shell, build a pinned private Soulfind server and generate a permitted twelve-second test tone. The fixture patch preserves loopback peer addresses and uses macOS SQLite's default threading setting.

```sh
repo=$(pwd)
lab=$(mktemp -d)
git clone https://github.com/soulfind-dev/soulfind "$lab/soulfind"
git -C "$lab/soulfind" checkout 248384f14ed9897d3ef1cc34ff609dec79e6bcd0
git -C "$lab/soulfind" apply "$repo/mai_an_mac/tool/soulseek_lab/soulfind-loopback.patch"
(cd "$lab/soulfind" && dub build :server --compiler=ldc2)
mkdir "$lab/music"
ffmpeg -v error -f lavfi -i 'sine=frequency=440:duration=12' -ar 44100 \
  -c:a pcm_s16le "$lab/music/Companion tone.wav"
(cd "$repo/mai_an_flutter" && flutter pub get)
python3 "$repo/mai_an_mac/tool/soulseek_lab/start.py" \
  --soulfind "$lab/soulfind/bin/soulfind" --share "$lab/music" --work "$lab/run"
```

The launcher prints a four-digit pairing PIN and the path to `phone.json`. Every launch needs a new work directory. The private key, pairing database, tunnel credential and logs stay there. The phone build needs only `phone.json`, which contains the Mac address and public certificate. From another shell, set `phone_config` to that printed file and choose a simulator listed by `flutter devices`.

```sh
cd mai_an_flutter
env -u GEM_PATH flutter run -d "$simulator_id" --dart-define-from-file="$phone_config"
```

1. Open **Settings → Companion & Sync → Soulseek via Companion**. On the private trial Mac, open **Soulseek Pairing Code** in Spotlight. Enter its four-digit code and tap **Pair iPhone**. Other development Macs can install the helper with `osacompile -o "$HOME/Applications/Soulseek Pairing Code.app" mai_an_mac/tool/soulseek_lab/pairing-code.applescript` when using the retained trial launcher.
2. Tap **Start Mac session**, search for **Companion tone**, and tap the result. Progress comes from the host engine. The file appears in the configured Mai An library, normally the app's Music folder under Files.
3. Tap **Play imported track**. **Go offline** closes the session and leaves completed Music imports in place. The iPhone keeps its device key in its Keychain for this Mac address and pinned certificate. Opening the page again still requires an explicit session start. If the Mac resets its device database, refresh the code in Soulseek Pairing Code and pair again. The owner can stop all fixture processes with Ctrl+C in the launcher terminal. Delete the run directory when its pairing keys and logs are no longer needed.

### Use a private iPhone on the same Wi-Fi

Stop the loopback fixture first. Set `mac_ip` to the Mac's private Wi-Fi IPv4 address (`ipconfig getifaddr en0` on this Mac). Only the TLS controller listens on that LAN address, on TCP 47360.

```sh
mac_ip=$(ipconfig getifaddr en0)
run=$(mktemp -d "$lab/phone.XXXXXX")
python3 "$repo/mai_an_mac/tool/soulseek_lab/start.py" \
  --soulfind "$lab/soulfind/bin/soulfind" --share "$lab/music" --work "$run/fixture" \
  --bind "$mac_ip" --identity "$lab/identity-$mac_ip"
```

In the Flutter project, use `flutter run -d "$iphone_id" --dart-define-from-file="$run/fixture/phone.json"` with the project's development signing configured. On the iPhone, allow Local Network access, then enter the PIN printed on the Mac. The optional identity directory retains the certificate and key for 30 days so the same installed build can connect after a restart on the same LAN address. Each run gets a fresh PIN, device-key database and tunnel credentials. A different Mac address or a new identity requires rebuilding with the new public configuration. Keep the identity directory private. Physical-device operation requires an unlocked developer-enabled phone and has not been verified.

## Run the checks

With the interactive fixture stopped, use the same test tone and a new work directory. The launcher checks controller authentication, positive transfer progress, both transfer directions, byte equality, refusal of an unshared WAV, controller disconnect, VPN replacement during a transfer and explicit reconnection. It also checks direct sockets against the engine's kernel policy, rejects the old proxy credential at the replacement and requires observed WireGuard forwards for the server and both peer listeners.

```sh
python3 "$repo/mai_an_mac/tool/soulseek_lab/start.py" --exercise-loss \
  --soulfind "$lab/soulfind/bin/soulfind" --share "$lab/music" --work "$lab/loss"
```

For the iOS UI check, run the interactive fixture again with a fresh work directory, then run this in the Flutter project with its new public configuration and PIN. The test pushes the same Companion page used by Settings into the real application, asserts a downloaded file is in the index, and waits for the native playback position to advance before going offline and starting another session.

```sh
env -u GEM_PATH flutter test --no-pub -d "$simulator_id" \
  --dart-define-from-file="$phone_config" --dart-define=LAB_TEST_PIN="$pin" \
  integration_test/companion_soulseek_test.dart
```

## Boundaries of this prototype

- The standalone gateway reuses the Mac Companion's PIN, rate limiting and per-device key store in a disposable home. The phone pins the exact TLS certificate before transmitting the PIN or device key. The gateway accepts one paired phone at a time, monitors the WebSocket and revocation, and terminates the child engine at session end. The interactive page appears only in iOS builds compiled with the fixture host and certificate.
- The host and peer share snapshots of up to 16 regular, top-level WAVs of at most 4 MiB each from the selected directory. Only a completed file with the expected length and WAV signature enters Music. The host can serve only its indexed names to the fixture peer. The fixture handles one download at a time.
- Two userspace WireGuard IP stacks at 10.77.0.1 and 10.77.0.2 use loopback UDP 47370–47371. The forwarded TCP ports are 47361 (Soulfind), 47362 (peer) and 47363 (engine). Loopback TCP 47367–47368 are generation-authenticated SOCKS proxies restricted to the listed numeric routes. The engine installs its process-lifetime macOS sandbox before login. Its only allowed outbound socket is its loopback proxy. Replacement creates fresh WireGuard keys and proxy credentials. The fixture installs no system route, firewall rule or VPN profile.
- This proves the private tunnel and forwarded ports in the test fixture. It supplies no selector for public Soulseek or a commercial VPN. Supporting either would require separate host containment, DNS/IPv4/IPv6 enforcement, authenticated forwarded-port validation through the provider and physical-device tests. A lost Mac session always stays offline until the user restarts it.
- The engine uses Soulseek.NET 10.0.2 with prototype client identifier 20261210. Keep the upstream license and additional terms with the code and binaries. The Flutter page exposes the bundled license. See [the full license](../../../soulseek_engine/LICENSE), [Soulfind](https://github.com/soulfind-dev/soulfind), and [wireguard-go](https://git.zx2c4.com/wireguard-go/).
