# Mai-An Direct on iPhone

The embedded Soulseek.NET engine opens the public server connection to `server.slsknet.org:2271` and connects to peers from the foreground app. It advertises port zero for cellular networks and Wi-Fi behind NAT. A reachable peer can exchange files with the iPhone. Direct requires a verified tunnel and protected DNS. Unless you opt in, the phone saves partials and disconnects when you leave.

## Build the private preview

Use the Flutter and Xcode environment described in `mai_an_flutter/README.md` and the .NET 11 SDK. The simulator slice targets Apple Silicon.

```sh
./soulseek_ios/build.sh
cd mai_an_flutter
flutter pub get
(cd ios && MAIAN_IOS_DIRECT=1 pod install)
MAIAN_IOS_DIRECT=1 flutter run -d DEVICE_ID
```

For the optional paired Mac route, also pass the Companion address and certificate using `--dart-define-from-file="$HOME/Library/Application Support/MaiAn-Companion-Lab/phone.json"`. Public direct sessions use the fixed server in the native device build. Only the simulator engine accepts a private fixture endpoint, via a test entry point.

## Try both modes on the iPhone

1. Open **Mai An**. In first-run setup, continue past **Music Sources** to **Soulseek**. Choose **On this iPhone**, **Via Mac Companion**, or **Skip**. The app remembers the choice on this iPhone. Setup and relaunch leave Soulseek offline. **Settings → Authentication → Soulseek connection** has the same choices, including **Turn off Soulseek**.
2. **On this iPhone** uses the phone’s cellular or Wi-Fi connection. A verified VPN route is required. Use **Check VPN route** to check routing and DNS before signing in. Peers can see the VPN exit address. In **Soulseek account**, enter your existing credentials or choose an unused username and a unique password. Tap **Save account**. The public account lives in the device-only iOS Keychain, independently of backups, old fixture credentials and Mac pairing. Tap **Open Soulseek session → Start session**. Dismiss the sheet to search in regular **Search**, or tap **Search public Soulseek** in the session sheet for the dedicated screen. Choose a file you have permission to download and confirm **Download**. Tap **Play imported track** once the library has indexed it. If iOS pauses the transfer, return to the session and tap **Resume**. Completed tracks remain in the library.
3. **Via Mac Companion** requires the paired Mac and its VPN. In setup use **Pair with Mac**, or in **Settings → Authentication** choose the mode, then **Open Soulseek session → Open Mac Companion**. On the Mac, open **Soulseek Pairing Code** in Spotlight and enter the current four digits on the iPhone, tap **Pair iPhone → Start Mac session**, search **Companion tone** and tap the result. Progress should advance, then **Play imported track** plays the indexed WAV. Back returns to Search with the same connection. To use the public Mac service, choose **Public Soulseek → Start public Mac session**, return to regular **Search**, and submit one query. The Soulseek section names the active route and sits alongside your library and selected source. Select an individual file and confirm **Download**. Tap **Play imported track** for indexed audio. Other formats are available through **Share or save file** or **Files → On My iPhone → Mai An → Downloads**. Both routes accept full-size files when sufficient storage is available. **Go offline** and switching routes end the session. The Mac session disconnects on lock or app switch by default. In **Public Soulseek**, enable **Keep Mac session when locked** to keep the session and give active downloads time to finish. If the LAN connection drops, Mai An makes one attempt to reconnect in the foreground. Tap **Retry** to restart an interrupted file from the beginning.

The **Download from Soulseek?** dialog starts with **Don’t ask again** unchecked. Check it and tap **Download** to skip future confirmations on this iPhone. **Cancel** or dismissing the dialog discards the choice. To restore the prompt, turn on **Settings → Authentication → Soulseek connection → Ask before downloading**. This applies to regular Search and the dedicated search screen on either route. Each download still starts with a tap.

Changing modes ends the previous session. Choosing either mode leaves the new one idle. A lost Mac connection leaves the Mac choice selected. For a direct upload, put a recording you can share in **Files → Mai An → Soulseek Share** before starting the session. The private Mac fixture remains available through its separate Companion option.

## Background downloads on this iPhone

Direct downloads the tracks you confirm, one at a time. By default, switching apps or locking the phone saves the partial file, pauses the album and disconnects. To keep a running album downloading, turn on **Continue downloads when I leave** before starting the session. Changing the setting during a session takes effect the next time you connect.

On iOS 26 and later, Mai An requests one continued-processing task for the album. Adding tracks to the active album reuses that request. iOS decides whether to grant extra time and when it ends. When the route changes or execution time runs out, the album pauses. The route check verifies the tunnel interface and binds DNS and sockets to it. The VPN provider’s identity and encryption are outside what this check can verify.

Use **Resume album** (or **Resume download** for a single file) to recheck the connection and continue unfinished tracks. Saved partials belong to the same account. The engine compares the last 64 KiB against the peer’s response before appending. Completed, refused and cancelled tracks are skipped. A cancellation removes the incomplete request and its partial. Choosing **Keep Mac session when locked** is separate. The Mac route can use limited UIKit time and retries interrupted files from the beginning.

### Repeat the slow-transfer test

Use a separate Apple Silicon simulator with a loopback Soulfind on port 34652. Set `PYTHONPATH` to a Nicotine+ source checkout and run `python3 soulseek_ios/tests/slow_peer.py /path/to/test.flac` with an original recording of at least 8 MB. This independent peer reads the requested offset and serves about 80 KiB per second. Add `--drop-once` to interrupt the first transfer after 1 MiB or `--ignore-offset` to test a peer that ignores resumption. Run `dotnet run --project soulseek_ios/tests/JournalTests` for checkpoint and publication checks.

Build the simulator target `tool/iphone_direct_background_smoke.dart` with the recording’s SHA-256 in `DIRECT_FIXTURE_SHA256`. Launch it standalone with the debugger detached. Tap **Switch**, wait for the first bytes, open Settings, and observe the receiving container’s partial-file size for at least 90 seconds. Return, tap **Resume** if paused, then **Verify playback**. Repeat with **Lock** and the simulator’s lock button. Verify the lock using `simctl spawn <UDID> notifyutil -g com.apple.springboard.lockstate` (1 means locked). The test verifies the final file hash, library index and playback position. For the physical phone trial, select **On this iPhone** and enable **Continue downloads when I leave** before connecting. On 5G with the VPN active and playback stopped, start a sufficiently slow album from regular Search. Once bytes are increasing, switch apps for 90 seconds. Repeat with the screen locked. With the default disconnect setting, verify that the partial stays at its saved offset and **Resume album** finishes the remaining tracks. A growing system byte count or a file published before returning demonstrates background work. Reading a checkpoint after reopening demonstrates recovery.

## Repeat the Direct search recovery test

From the repository root on macOS, set `PROTOCOL` to the `src` folder of the pinned Soulseek.NET checkout with the five patches applied in the order in `build.sh`. Use a scratch output directory. The host exercises the engine against loopback peers and records their synthetic replies for replay through Flutter. Never point it at a real account or a real server.

```sh
out=$(mktemp -d)
dotnet build soulseek_ios/tests/SearchPressure/SearchPressure.csproj -p:DirectProtocolSource="$PROTOCOL"
(ulimit -n 12288 && python3 soulseek_ios/tests/SearchPressure/recovery.py "$out")
(cd mai_an_flutter && flutter test --dart-define=RECOVERY_TRACES="$out" test/iphone_auto_connect_search_test.dart)
```

The host lowers its own descriptor limit to 4,096. It checks replacement during a late wave, Stop before polling, locked replies, response splitting, the file and pending-message bounds, silence and an invalid request. Without `RECOVERY_TRACES` the Flutter tests still run the synthetic wire and screen cases.

Run `python3 soulseek_ios/tests/SearchPressure/recovery.py "$out" correlation` against the same host build to check the separate reconnect fix. A slow response to the previous login must be unmatched and the current answer must still be delivered.

## Direct search journal

Each finished Direct search appends one `slsk.search` summary. No probe or retry is sent. The request's `phase` advances from `pending` through `queued` and `writing`. A successful local write gives `written`. An exception during that write gives `writeFailed`. Cancellation during a write can leave `writing`. Neither a returned socket write nor a normal timeout confirms server distribution. Read the terminal `outcome` and `reason` separately.

The nested `window` contains bounded session activity during that interval. Its counts can include unrelated searches, wishlist activity and peer traffic. Overlapping Direct windows both have `overlap` set and can count the same activity. Do not sum overlapping windows or attribute their offers or frames to a particular query.

- `serverFrames` counts server frames. `peerOffers` counts parsed P offers. `invalidOffers` includes any malformed connection offer. `preAdmissionFailed` counts peer TCP client construction failures before the socket gate.
- `offerReuse` counts cached connection lookups that succeeded. `connected` and `connectFailed` count new indirect TCP attempts. `pierceWritten` and `pierceFailed` describe the local handshake write only.
- `replyFrames` counts inbound result frames. `repeatFrames` counts subsequent frames on the same connection. `decodeFailed`, `unmatched` and `filtered` separate invalid frames, inactive tokens and protocol or response filter rejection. `delivered` counts protocol callback delivery in the window. Read the existing top-level `responses`, `files` and `chunks` for the actual search.
- No offers after a write leaves distribution, matching and reachability unresolved. Do not infer an account restriction from silence.

## Repeat the foreground smoke test

Run Soulfind on port 32642. Start the repository's `soulseek_engine/tools/TestPeer` as a separate user on port 32646. On macOS, if the locally compiled Soulfind exits on SQLite single-thread configuration, run it with `DYLD_LIBRARY_PATH="$(brew --prefix sqlite)/lib"` for this process. Prepare a tagged, playable fixture, then share only its directory.

```sh
mkdir -p fixture/share
ffmpeg -f lavfi -i 'sine=frequency=220:duration=8' \
  -metadata title='Direct fixture tone' -metadata artist='Mai-An Fixture' \
  'fixture/share/Direct fixture tagged.flac'
dotnet run --project soulseek_engine/tools/TestPeer -- share \
  --server PRIVATE_IPV4:32642 --listen 32646 --user direct_tagged \
  --pass fixture-only --dir fixture/share
```

On a disposable simulator, run the Flutter target with `-t tool/iphone_direct_smoke.dart`. The harness uses synthetic credentials, its own library database and fresh folders under Documents/DirectSmoke. Use a separate test install. It writes results to Documents/direct-smoke.txt and displays its current step. When it reports that it is waiting for an upload, run this from the test host.

```sh
dotnet run --project soulseek_engine/tools/TestPeer -- search \
  --server PRIVATE_IPV4:32642 --listen 32648 --user direct_request \
  --pass fixture-only --query 'Selected direct_iphone' --download fixture/returned
```

Compare the returned file's SHA-256 with the fixture. After “Upload complete”, open Settings on the simulator, then return to Mai-An. The harness checks that the session stayed offline, explicitly starts another login and records PASS. The app performs the download, library import, playback and upload. The fixture host provides only Soulfind and the independent peer.

## Local validation

On December 10, 2026, the iPhone 17e simulator completed a foreground session against Soulfind. The Flutter harness received progress and downloaded a 103,276-byte FLAC. The library indexed it and playback advanced to 412 ms of its eight-second duration. The independent peer downloaded the selected copy from the simulator. The original, download and returned upload each had SHA-256 `d93a3938e2d2d5df14e9fc96c44945471315728174e0d0922117b375615b4ad4`.

Opening Settings ended the session. Returning to the app left it offline until another explicit start successfully logged in. Both arm64 framework variants built. The physical iPhone 16 Pro Max was unavailable to CoreDevice, so hardware transfer and lock behavior remain unverified.

The combined private preview also passed the real LAN simulator test in one app. The direct route logged in, searched and verified the downloaded FLAC checksum. Changing to the Mac choice disconnected direct mode. The test paired the Mac, searched, observed positive transfer progress, verified the imported library track, advanced native playback, explicitly restarted, and left the active Mac controller for an offline direct choice.

The focused Flutter suite passed 106 tests, including fresh onboarding for both choices and Skip, persisted selection after recreating the session, controller loss, and refusal of direct routing on Pixel. All 14 Android route-coverage vectors passed. The Android Gradle project, manifest, native plugin, engine source, trimming and packaging files matched the server/5.0 baseline.

## Engine source and notices

Mai-An Direct uses the Soulseek.NET 10.0.2 source pinned in `build.sh`. The patch in `protocol/typed-waiter.patch` replaces its dynamic completion calls with typed delegates for Native AOT. The shared `passive.patch` advertises port zero when the listener is disabled. The patch in `protocol/filename-encoding.patch` preserves the encoding of each advertised remote path when requesting the file. The iPhone-only `protocol/peer-activity.patch` reports search token validity and other peer activity for socket reclamation. The iPhone-only `protocol/search-stages.patch` exposes fixed protocol signals and the local write boundary. The upstream copyright and license headers are preserved. The full GPLv3 license with section 7 terms and the notices ship alongside the framework. The app displays the modified-version notice in the direct session sheet. See [NOTICE](NOTICE), [LICENSE](LICENSE) and [pinned upstream source](https://github.com/jpdillingham/Soulseek.NET/tree/94fba7d4056796af067e6d7b2a8628099723cd26).
