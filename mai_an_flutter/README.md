# Mai An mobile app

This is the Flutter app. Users want the [root README](../README.md); this
page is for building and changing the app. Design records and plans are
indexed in [docs/README.md](../docs/README.md).

## Build and run

### Android

You need:

- Flutter (Dart 3.11 or later);
- the Android SDK (`$ANDROID_HOME`) and JDK 17;
- a phone with USB debugging on, for the scripts.

```sh
flutter test
tool/install_phone.sh              # debug build: install over adb and launch
tool/install_phone.sh --release    # release build, for daily use
tool/install_phone.sh --profile    # release speed plus DevTools
flutter build apk --release --target-platform android-arm64
```

`install_phone.sh --help` lists the rest: `--db` seeds a library, `--grant`
skips the permission prompts, `--logs` and `--wifi IP:PORT`.

### Android signing

Every build type (debug, profile, release) is signed with the key named in
`android/key.properties` (`storeFile`, `storePassword`, `keyAlias`,
`keyPassword`; git ignores this file). Because they share a key, they install
over each other and keep their data. The Soulseek engine is signed with the
same key (`soulseek_engine/build.sh`), which is what lets the app trust it.
Without `key.properties`, builds fall back to the debug key. A fork can make
its own key, but can't install over a build signed with ours.

The application ID is `com.mitsakopoulos.maianlab.mai_an_lab`. The
`-PmaianLegacyPort=true` build (`.port`, "Mai An (port)") exists only for
`tool/migrate_port.sh`, which moved the pre-release app's data into this
one.

### iOS

The preview requires iOS 17 or later. Use Flutter 3.44.8 (the
server branch’s SDK), full Xcode with an iOS Simulator runtime, and CocoaPods.
In Xcode → Settings → Locations, select this Xcode under **Command Line Tools**.
Check that `xcrun --sdk iphoneos --show-sdk-path` prints a path inside Xcode.
The native Dart build hooks use that selection too.
If Homebrew’s `pod --version` reports a missing Ruby gem and your shell
exports a `GEM_PATH` from another Ruby version, unset it in the build shell.
Run these commands from `mai_an_flutter` with an iPhone simulator booted.

```sh
flutter pub get
flutter build ios --simulator --debug
flutter devices
flutter run -d <simulator-id>
```

For a physical device, create the ignored `ios/Flutter/Signing.xcconfig`
with `DEVELOPMENT_TEAM = YOUR_TEAM_ID`. Open `ios/Runner.xcworkspace` and
run Runner on the connected device. If the default bundle identifier is
unavailable, select an identifier owned by your team in Signing & Capabilities.

1. Open Mai An once. Copy a tagged MP3, M4A or FLAC into **Files → On My
   iPhone → Mai An → Music** (On My iPad on iPad). Tap the scan button in
   Library. The catalogue and settings live separately in Application Support.
   After restoring into a different app container, rescan the music folder
   because the catalogue records absolute file paths.
2. Play the track, lock the screen, and check pause and resume from Control
   Center. Open Settings → Audio and run acoustic analysis on the track.
3. For the Mac Companion, allow Local Network access. Use **Manual IP
   Connection** with the address on the Mac and pair with its PIN.
4. With a D2.10 Companion connected, stream a track held by the other device
   and open **Network**. Check the song, source, destination and transfer rate
   while data is moving. The device rows also show their reported cache usage.

On iPhone, the ten-band EQ, loudness boost and Punch apply to local tracks
and tracks streamed from Companion. Core Audio also decodes tracks for acoustic
analysis. To exercise the playback effects on a Mac with FFmpeg installed,
run `tool/apple_audio/test.sh`.

The remote Companion link uses the same Rust engine as Android and macOS.
Every iOS build includes it (Friends, Together and Party need it, as on
Android). Install current stable Rust and build the framework from
`mai_an_flutter` before `pod install`; without it `pod install` stops and says
so.

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
../maian_p2p/build.sh --ios
(cd ios && pod install)
flutter build ios --simulator --debug
```

`MAIAN_IOS_P2P=0` before `pod install` makes a local-IP-only development build
without Friends; don't ship one.

The remote pairing identity lives in the iOS Keychain. For wired IP pairing,
connect the iPhone to the Mac and turn on USB Personal Hotspot. Use Manual
IP Connection with the Mac’s address on that interface and its Companion PIN.
Finder file sharing also lets you copy tracks directly into the app.
The Android USB accessory protocol and the VPN-bound Soulseek engine are
Android-specific. Simulator checks cover startup, PCM decoding, the EQ and
Punch render path, and key generation in the bundled Rust framework. Check
lock-screen playback and wired pairing on a physical iPhone.

For the opt-in iPhone prototype that controls a Mac-hosted Soulseek session,
see the [private Companion fixture and simulator instructions](../mai_an_mac/tool/soulseek_lab/README.md).

## Where things are

| Folder | What |
|---|---|
| `lib/app_shell.dart`, `lib/main.dart` | Start-up, the three tabs (Jarvis, Search, Library) and the data folder. |
| `lib/library/` | Library browsing, playlists (smart playlists, seed walks, M3U), and the acoustic network view. |
| `lib/search/` | Search across the library and Soulseek, plus new releases. |
| `lib/sources/` | Source settings, metadata objects and the tagger (Qobuz and Deezer were removed in 5.3). |
| `lib/downloads/` | The download queue, quality picker, history and file names. |
| `lib/player/` | Playback (`audio_handler`, `player_controller`), queue, auto-play, the EQ (`dsp.dart`) and Punch (`punch.dart`). |
| `lib/analysis/` | On-phone audio analysis: FFT, mel and chroma features, tempo and key. |
| `lib/stations/` | Acoustic geometry (PCA), the artist graph, genre taxonomy and stations. |
| `lib/assistant/` | Jarvis: the LLM client (Gemini or a local Ollama / LM Studio server), its tools, the agent runner and voice. |
| `lib/metadata/` | Missing details that fill themselves in (the matcher is in `mai_an_core`), and the metadata workbench for doing it by hand, with audits. |
| `lib/soulseek/` | The Soulseek UI, session, chat and shares. It talks to the engine APK through `maian_native`. |
| `lib/sync/` | Mac Companion sync: discovery, the client, the USB cable, live link (now playing), app updates, state bundles and problem reports. |
| `lib/scan/` | The library scanner and tag reader (a translation of tinytag). |
| `lib/data/` | SQLite (`library.db`): schema, queries, the play ledger and state export. |
| `lib/settings/` | Settings, built from one kit (`settings_kit.dart`) and searchable. |
| `lib/core/` | Config (`config.toml`), text matching and folding, and the Python-parity helpers (below). |
| `lib/ui/` | Shared widgets and design tokens. |

### Native code

| Where | What |
|---|---|
| `packages/maian_native/ios/` | The Swift plugin that decodes local audio to mono PCM for the acoustic analyser. |
| `packages/maian_native/android/` | The Android plugin, written in Kotlin. It contains: the media notification and library task service, the 10-band EQ (`EqEffect.kt`, DynamicsProcessing on Android 9+, the stock equaliser below), Punch (`PunchProcessor.kt`), and the bridge to the Soulseek engine (`SoulseekBridge.kt`, `SoulseekEngineLink.kt`). Its package is still `com.flet.flet_audio_service`, from the Flet app; renaming it is planned after 3.0.0. |
| `packages/just_audio/` | just_audio 0.10.6, vendored with one change so the player's audio sink runs Punch ([MAI_AN_PATCH.md](packages/just_audio/MAI_AN_PATCH.md)). |
| `android/app/…/MainActivity.kt` | Platform channels. |
| `android/app/…/AppUpdates.kt` | Installs updates offered by the Mac (PackageInstaller sessions). |
| `android/app/…/UsbLink.kt` | The phone's half of the USB cable link (Android Open Accessory). |
| `../soulseek_engine/` | Soulseek as a separate, UI-less APK in C#/.NET. See [its README](../soulseek_engine/README.md) and [the contract](docs/SOULSEEK_ENGINE_CONTRACT.md). |

**Punch is experimental.** It is a band-split transient expander placed in
the player's audio sink: crossovers at 120 Hz, 500 Hz and 3 kHz, with a
separate amount for each band. It is off by default and lives in its own
`[punch]` table in `config.toml`. Its settings are under Settings → Audio,
marked experimental. Expect its sound and its controls to change.

## Why some code looks unusual

The app is a port of a Python (Flet) app, and it had to open that app's
`library.db`, `config.toml` and state bundles and produce **the same
results**. That covers search ranking, file names, acoustic coordinates and
stations. So a few things are translated to match Python's behaviour:

- `lib/core/py_*.dart`: Python's `re`, `json.dumps`, `difflib`, number
  formatting and string methods.
- `lib/core/*_table.dart`: Unicode tables (NFKD and NFC, casefold, digit
  values), generated from CPython by the scripts in `tool/gen_*.py`.
- `lib/stations/acoustic_geometry.dart`: numpy's float32 summation order and
  scikit-learn's SVD sign convention, so the coordinates match bit for bit.

Every outside source is credited in
[docs/THIRD_PARTY.md](docs/THIRD_PARTY.md). The port's record (module map,
decisions, golden tests) is in [docs/PORT_MAP.md](docs/PORT_MAP.md) and
[docs/PORT_HISTORY.md](docs/PORT_HISTORY.md).

## Tests

```sh
flutter test                                       # local suite
flutter test test/mac_companion_interop_test.dart  # the phone's client against a real `maian serve`
```

The update and resume checks use the APK at `MAIAN_TEST_APK` or the local
Flutter release APK. With neither present, set `ANDROID_HOME` to an SDK with
Platform 35 and Build Tools 35.0.0, and put JDK 17 on `PATH`. The tests build
a small signed APK in a temporary directory. The installer handoff is simulated.

To run all phone checks on macOS, use the commands below from `mai_an_flutter`.
The Flet comparisons need `uv`, `ffmpeg`, the repository's Git history, an
analysed pre-4.5 library database and a folder of recordings. A state ZIP
can be supplied with `--bundle` in place of `--library`. One of the two is
required: the preparer never looks for a library or a backup.

```sh
uv run tool/prepare_flet_reference.py --library /path/to/library.db --music /path/to/recordings
../maian_p2p/build.sh --mac
MAIAN_P2P_TEST=1 MAIAN_REAL_FIXTURES=1 \
  MAIAN_FLET_REFERENCE="$PWD/.dart_tool/flet_reference" flutter test
```

The preparer saves a database copy, up to 24 recordings, and the original
Python app's expected results under the ignored `.dart_tool/flet_reference/`
directory. A successful rerun replaces the previous generated set. Removing
this directory removes the prepared copies. Building the native link needs
current stable Rust. The relay interop tests use the internet when
`MAIAN_P2P_TEST=1`.

The Flet comparisons are manual. Without `MAIAN_REAL_FIXTURES=1` they are
skipped and touch nothing, even when a prepared set is there. With it, they
use only the folder `MAIAN_FLET_REFERENCE` names, and fail without one. It
must be the preparer's folder or be inside the system's temporary folder, and
no data path in it may lead out of it. One test can take another export
instead: a copy in the temporary folder, named by `ACOUSTIC_GOLDEN`,
`LIBRARY_GOLDEN`, `NETWORK_GOLDEN`, `STATION_GOLDEN` or, for
`real_library_test.dart`, `LIBRARY_DB`.

Use only a set you prepared yourself. It also names the Python that made it,
which may be anywhere and isn't checked, and `companion_protocol_test.dart` runs
that Python with the set's own server script and your access. The preparer and
that test give Flet's code a home and settings file of its own, so it doesn't
open yours, but that is not a sandbox.

The migration check on a real library is manual. `flutter test` doesn't run
it, and it never looks for a library. Give it a disposable copy, a state ZIP
or a closed `library.db`, inside the system's temporary folder:

```sh
MAIAN_REAL_MIGRATION=1 MAIAN_REAL_MIGRATION_INPUT="$TMPDIR/copy.zip" \
  flutter test test/manual/real_migration_check.dart
```

## Data on the phone

The app keeps its data in its private files folder:

- `library.db`: tracks, playlists, play counts and features;
- `config.toml`: settings, including credentials;
- the prefs, queue, chat and history JSON files.

Android backup is off (`allowBackup="false"`, `data_extraction_rules.xml`),
because `config.toml` holds tokens and passwords. To move to a new phone, use
**Settings → Advanced → Export State**. That writes a zip with the database,
config and the data files listed in `kBundleDataFiles`. Import it on the new
phone, or let the Mac Companion keep a copy.
