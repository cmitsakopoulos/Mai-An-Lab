# maian: Mai An Companion for the Mac

Pure Dart, no Flutter/Xcode/Python. Pairs the phone, runs DSP offload, moves
files both ways, and ships new builds of the phone app to the phone. Speaks
the same Companion protocol as the Flet app.

    tool/make_app.sh --install   # build "Mai An Companion.app" into ~/Applications

    dart compile exe cli/maian.dart -o build/maian
    ./build/maian                # pair, offload, receive; opens the control page
    ./build/maian send A.flac B.flac   # queue files for the phone
    ./build/maian publish app.apk      # offer a phone app build
    ./build/maian status
    ./build/maian quit

Needs `ffmpeg` (brew install ffmpeg) for offload and AAC conversion, and
`libusb` (brew install libusb) to build with the USB cable link.
Files live in `~/Library/Application Support/MaiAn` (`MAIAN_HOME` to move);
tracks from the phone go to `~/Music/MaiAn` (changeable on the page). The
app runs in the background; its log is `~/Library/Logs/MaiAn/companion.log`.

## Phone app updates

1. On the control page, **Phone app → Build & offer to phone**
   runs `flutter build apk --release` (64-bit ARM only by default; optionally
   raising pubspec's `+N` first) with your login shell's environment, shows
   the output, and offers the APK when it's done. Or build in a terminal:
   `flutter build apk --release` in `mai_an_flutter`. The app watches
   `build/app/outputs/flutter-apk/app-release.apk` there and offers each new
   build (never an older versionCode). Or drop any APK on the control page,
   or `maian publish`.
2. The phone sees the offer in its next heartbeat (15 s while Companion Sync
   is on), asks, downloads, checks the SHA-256 and hands it to Android's
   installer. Settings → Companion & Sync → App Updates shows it too.
3. The control page follows it: Offered → Downloaded → Installing → Installed.

### The Soulseek engine ships with it

The Soulseek engine (`com.maian.soulseek_engine`, a separate APK) has its
own slot next to the app's. Drop its APK on the page (with the app's, or on
its own), `maian publish` it, or let the page watch the engine project:
**Phone app updates → Engine build folder** finds the newest
`com.maian.soulseek_engine-Signed.apk` up to four levels down (where
`dotnet build -c Release` puts it). The bundled app watches
`../soulseek_engine` by default.

The phone sees it as the ping's `engine_update` and downloads it from
`/api/v1/app/engine.apk`. When both are new, the app's dialog says "Also
installs Soulseek engine …" and **Update now** installs the engine first,
then the app. An engine on its own gets its own prompt. The engine can't
update while Soulseek is online.

Mai-An only trusts an engine signed with its own key, so the Mac reads each
APK's v2/v3 signing certificate and refuses an engine signed with a
different key than the app (the .NET SDK signs with its own debug keystore
unless the `.csproj` sets `AndroidKeyStore=true` and `AndroidSigningKeyStore` to
`~/.android/debug.keystore`, alias `androiddebugkey`, password `android`).
The phone checks the same before it downloads anything.

Android only installs a build signed with the same key as the installed app
(here `~/.android/debug.keystore`), and only after the user confirms. A
same-version rebuild is offered too (the phone compares hashes), so bumping
`version:` is optional during development. The phone needs a build with this
feature installed once over USB before it can update itself.

## The page

A sidebar app at `http://localhost:8946`: **Overview** (the phone, what's
moving, what needs a look), **Phone health**, **Playlists**, **Transfers**,
**Updates**, **Reports**, **Settings**. Keys 1–7 switch pages.
`dart run tool/demo.dart` serves it with made-up data (no phone needed).
The source is `src/ui_page.dart` (HTML), `src/ui_style.dart` and
`src/ui_script.dart`.

## Connected to the phone (companion v2)

A phone running a Mai An that knows it (see `docs/COMPANION_V2_PLAN.md`)
shares more during its heartbeat. The Mac never reaches into the phone: it
only sees what the phone sends.

- **Health**: battery, storage, memory, library numbers and formats, sent
  on connect and every 5 minutes (`POST /api/v1/phone/health`). The Mac
  keeps a sample per 10 minutes for the charts (`health.jsonl`) and the
  connection sessions (`sessions.json`).
- **Playlists**: the phone sends its playlists and a slim track catalogue
  when they change (`POST /api/v1/library/snapshot`, gzip). Edits made on
  the page (rename, colour, add, remove, reorder by drag, new, delete) queue
  in `library_ops.json` and show at once, marked as waiting; the phone pulls
  them (`GET /api/v1/library/ops`), applies them with its own playlist code,
  acks each (`POST /api/v1/library/ops/ack`) and sends a fresh snapshot.
  Edits made while the phone is away apply when it next connects.
- **Progress**: tracks the phone downloads, tracks it sends and app updates
  it fetches show live byte counts; tracks it confirmed go to `sent.json`,
  and every build offered (and what became of it) to `updates/history.json`.

Older phones simply don't send any of this; everything else works as
before.

## USB cable (no USB debugging)

On networks that keep devices apart (public or managed Wi-Fi), plug the
phone into the Mac. The companion switches it into **Android Open
Accessory** mode, the protocol wired Android Auto runs on, so the phone
needs no developer options. The first time, Android asks to open Mai An for
"Companion": tick *Always* and the cable just works from then on.

- `src/usb_host.dart` does the AOA handshake and the bulk pipe on libusb
  (bundled into the .app by `make_app.sh`; `brew install libusb` to build).
- `src/aoa_mux.dart` carries the phone app's TCP connections over that pipe
  to this server on 127.0.0.1, so the phone is a loopback client: trusted
  without a PIN, exactly as `adb reverse` was. The phone's half is
  `mai_an_flutter/android/.../UsbLink.kt`.
- While connected, the phone's file-transfer (MTP) mode is unavailable;
  switching the USB tile off hands the phone back as it was. `--no-usb`
  keeps `serve` off the USB bus.
- `adb reverse tcp:8945 tcp:8945` still works too.

## Background services

**Settings → Background** switches each one off and remembers it: the
phone connection (port 8945), discovery (UDP beacon every 2 s), the USB
cable, analysis for
the phone (503 to the phone when off; the phone stops its run), low-power
analysis (one core), keeping the Mac awake during jobs, the build-folder
watcher (every 4 s), and stopping Gradle after builds (frees 1-2 GB). The
page's refresh timer only runs while a page is open.

## Notes

- `src/shared.dart` re-exports the phone app's pure-Dart DSP and file-name
  code, so Mac and phone compute identical features.
- Opening the app while an older version runs replaces it (by PID if it
  predates the Quit command); `make_app.sh --install` does the same.
- Tests: `dart test` here; `flutter test test/mac_companion_interop_test.dart`
  in `mai_an_flutter` runs the phone's real client (and app updater) against
  `maian serve`.
- On a phone hotspot the Mac beacons by unicast to its default gateway (the
  phone), since Android may drop broadcasts.
- `tool/make_icon.dart` draws the app icon; `make_app.sh` packs it.
