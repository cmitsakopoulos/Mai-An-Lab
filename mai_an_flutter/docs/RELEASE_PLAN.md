# First public release: plan

Status: started 2026-12-02. This file is the plan and the record of progress
for the first public release of the Dart rewrite: the app, the Soulseek
engine and the Mac companion, plus the documentation. Tick items off as they
land.

The Flet app is out of scope: no upgrade path from it and no mention beyond
a one-line history note. The pre-release app on the owner's phone, "Mai An
(port)", is moved into the release app whole (A5).

## Decisions

| # | Decision | Status |
|---|---|---|
| D1 | The root README is for users: short and plain. Developer detail lives in the docs, and the root README links to them. | Agreed |
| D2 | USB cable link, Mac v4 and the 10-band EQ are checked on the Pixel and documented as features. Punch is documented as **experimental**. | Agreed |
| D3 | Soulseek on the front page: one short section stating that it is VPN-only, offline by default, and always shown on screen while online. | Default (not objected to) |
| D4 | Version **3.0.0** (build 5), tag `v3.0.0`. Semantic versioning (MAJOR.MINOR.PATCH), tags without a dot after the `v`. It continues after the Flet tags `v.1.0.0`–`v.2.0.0`. | Agreed, done |
| D5 | A dedicated release key, made before anyone installs the new ID (A1). | Agreed, done |
| D6 | macOS: no Developer ID. Users accept the Gatekeeper step; the open source is the trust story. An install script makes it painless (M7). | Agreed |
| D7 | App name in the launcher: **Mai An** (matches "Mai An Companion"). | Done |

## Release blockers

### Android (app)

- [x] **Port suffix removed.** `applicationIdSuffix ".port"` and the label
  "Mai An (port)" are gone. The app is
  `com.mitsakopoulos.maianlab.mai_an_lab`, named "Mai An". `install_phone.sh`,
  `push_db.sh`, `tool/demo.dart` and the engine's `<queries>` follow it.
- [x] **Launcher icon.** It is the Mac companion's waveform on near-black:
  - an adaptive icon (`mipmap-anydpi-v26`, vector foreground and background);
  - a themed monochrome layer for Android 13+;
  - PNGs drawn by `mai_an_mac/tool/make_icon.dart` for Android 7–7.1.
- [x] **Launch window.** It is black in light mode too (the app is always
  dark), so there's no white flash. Android 12+ shows the waveform on black
  (`values-v31`).
- [x] **A1 Signing.** The release key is
  `~/Documents/MaiAn-Signing/maian-release.jks` (PKCS12, RSA 4096, alias
  `maian`, valid 100 years, SHA-256 `AA:CD:6F:0D:…:6F:16`). Its password is
  in `android/key.properties`, which git ignores.
  - Every build type (debug, profile, release) is signed with it, so they
    install over each other. Without the file, builds fall back to the debug
    key.
  - The engine is signed with the same key through `build.sh`, with the
    passwords passed through the environment.
  - **Owner:** copy the password into a password manager and back up the
    `.jks` file. Without both, no update can ever install over Mai An.
- [x] **A2 Backups.** `allowBackup="false"`, `fullBackupContent="false"`,
  and `data_extraction_rules.xml` excluding everything from cloud backup and
  phone-to-phone transfer. State bundles are how a phone moves (A6).
- [x] **A3 Version.** 3.0.0+5 in `pubspec.yaml` and `lib/core/app_version.dart`,
  with the test updated.
- [x] **A4 Stale comments.** The manifest header is fixed (other "Phase N" notes stay as history).
  Was: the manifest header still says "Phase 1" and "as
  Flet", and `install_phone.sh` points at PORT_MAP checks. These are
  cosmetic.
- [x] **A5 Moving the owner's phone.** This was done on 2026-12-02 with
  `tool/migrate_port.sh`, on the Pixel 8.
  - 1,226 tracks; the databases passed their integrity checks; no stored
    paths needed rewriting.
  - The old app and engine were removed; Mai An 3.0.0 (release key) and
    the new engine are installed; permissions were granted again.
  - It reconnected to the Mac by itself (the pairing came across), and the
    USB cable link is live.
  - The copy is kept in `tools/state_backups/port_files_20261202_143616.tar`.
  - Two fixes came out of the run:
    - the rewrite now skips full-text-index tables and allows the app's own
      triggers (macOS sqlite3 has `trusted_schema` off);
    - `UsbLink.kt` compared `UsbAccessory` objects, which reads their
      serials and throws without permission, so a fresh install never
      asked for the cable. It now compares by manufacturer, model, version
      and URI.
- [x] **A6 State bundles carry everything.** They now include the data
  folder's state as `data/…` (`kBundleDataFiles`): prefs (appearance, EQ,
  Punch, Soulseek, pairing), chats, download history, network view, queue
  and pending listens. Only listed names are read back, which is tested
  against a `data/../` member. A live import tells you to reopen the app
  for the settings to apply.
  - The snapshot and boot-import names lost "port"
    (`mai_an_lab_state_latest.zip`, `mai_an_lab_state_import.zip`).
  - Pruning only touches timestamped exports.
- [ ] **Later (not blocking).** The native package in `maian_native` is
  still `com.flet.flet_audio_service`. Renaming it touches component names
  and notification intents, so it waits until after the release.

Already fine:
- Notifications: small icons for every channel.
- Android 14 foreground-service types: `mediaPlayback` and `dataSync`, with
  their permissions.
- Exported components.
- Runtime requests for the mic and notifications.
- Package-visibility `<queries>`.
- Plain HTTP to the Mac (`dart:io` isn't subject to the cleartext policy).
- R8: release builds are in daily use.

Facts for the README:
- Android 7.0+ (minSdk 24). The 10-band EQ needs Android 9+ and falls back
  to the stock equaliser below that.
- arm64 only.
- Sideload only: `MANAGE_EXTERNAL_STORAGE` isn't allowed on Google Play.

### Soulseek engine

- [x] **E1 Release build.** `./build.sh --release` builds for
  `server.slsknet.org:2271`. With no argument it still builds a test engine
  for Soulfind.
- [x] **E2 Rebuild.** Built with `--release`, signed with the release key
  (verified with apksigner). It is installed by A5.

### macOS (Mai An Companion)

- [x] **M1 Developer paths.** `make_app.sh --release` leaves out the watch
  folders and the Flutter project, and compiles from a copy in
  `/tmp/maian-release/` (Dart keeps source paths for stack traces). It
  also refuses to package an app that still contains `$HOME`. The page
  already copes without a project: "No Flutter project chosen", with the
  build tools under Advanced.
- [x] **M2 Gatekeeper (D6).** Accepted: document it (and M7 avoids it). The app is ad-hoc signed only. A copy
  downloaded from GitHub is quarantined, and since macOS 15 the user has to
  go to System Settings → Privacy & Security → Open Anyway. There are two
  options:
  - a Developer ID certificate and notarisation (Apple Developer Program,
    $99 a year);
  - documenting the steps (or `xattr -dr com.apple.quarantine`).
- [x] **M3 Architecture: Apple silicon only, said in both READMEs.** `dart build cli` builds for the host only, so the
  app (and the bundled libusb) is Apple silicon only. Either say so in the
  README or also build on Intel.
- [x] **M4 Licences.** `libusb-COPYING.txt` (LGPL-2.1) and the app's
  `LICENSE.txt` (GPL-3.0) ship in `Contents/Resources`. A release build
  stops if libusb is missing. THIRD_PARTY.md has a Mac companion section
  (libusb, ffmpeg).
- [x] **M5 Version.** 3.0.0, aligned with the app.
  - Fixed: the server reported `0.3.2` while pubspec said `0.3.3`, so
    every open of the app restarted the companion instead of showing its
    page.
  - `test/version_test.dart` keeps the two equal.
- [x] **M6 Packaging.** The release build writes
  `build/Mai-An-Companion-3.0.0-macOS-arm64.zip` (3.7 MB, made with ditto)
  and its `.sha256`.
- [x] **M7 One-line install.** `mai_an_mac/install.sh`, plus `--uninstall`.
  - Steps: checks the Mac (arm64, macOS 11+), takes the latest release from
    the GitHub API, verifies the SHA-256, stops a running companion,
    installs to `~/Applications`, offers `brew install ffmpeg` (asking
    through `/dev/tty`, so it works piped), and opens the app.
  - Tested: parsing, checksum, unzip and signature against the local
    build. The full run needs a published release.

Facts for the README:
- ffmpeg is needed for analysis and AAC conversion (`brew install ffmpeg`;
  the page says when it's missing).
- The firewall asks once about incoming connections on port 8945.
- The local-network prompt (`NSLocalNetworkUsageDescription` is set).
- macOS 11+.

### Repository and release

- [x] Commit the USB cable link work and everything above; merge
  `flutter-port` into `master`.
- [x] Tagged `v3.0.0` and released on GitHub on 2026-12-02, with the app
  APK, engine APK, Mac zip, its `.sha256` and `SHA256SUMS.txt`. The
  one-line installer was checked against the live release (download,
  checksum, signature). The release was made with:
  - the app APK, the engine APK and the Mac zip;
  - SHA-256 checksums;
  - short release notes.

## Documentation

Done 2026-12-02: the fact pass, the root README (150 lines, with the
one-line Mac install), `mai_an_mac/README.md` rewritten,
`soulseek_engine/README.md` fixed, `mai_an_flutter/README.md` (developer
notes), `docs/README.md` (index) and two Mac screenshots in `docs/images/`
from the demo page. Phone screenshots are still to add (the phone was
locked; real-library shots are the owner's call). `config_template.toml`
is kept as GPL-3.0 (THIRD_PARTY.md, PORT_MAP.md §6).

The plan as written:

Order: fact pass → Mac and engine READMEs → developer docs → root README →
screenshots → docs index.

1. **Fact pass.** Check every claim against the code: features, connection
   paths, file locations, versions, minimum OS versions. The output is a
   checklist that the READMEs are written from.
2. **`mai_an_mac/README.md`.** Rewrite it for the current companion:
   - The page: Overview, Library, Now playing, Phone health, Playlists,
     Transfers, Updates, Reports, Settings.
   - How it connects: Wi-Fi beacon, hotspot, USB cable, `adb reverse`.
   - What's kept where (`companion.db`, logs, receive folder).
   - Updates, background services, the CLI.
   - Remove the stale claims: the Flet protocol, the JSON files
     `companion.db` replaced, and the missing `docs/COMPANION_V2_PLAN.md`.
3. **`soulseek_engine/README.md`.** Small fixes: the official server is
   allowed (M4 done), and the release build (E1).
4. **Developer docs.**
   - `mai_an_flutter/README.md` replaces the Flutter template. It covers
     architecture by folder, native code (`packages/maian_native`,
     `UsbLink.kt`), tests and goldens, why the Python-parity helpers and
     table generators exist, and the build and install scripts.
   - `docs/README.md` indexes reference docs (engine contract, third party,
     architecture, DSP and stations, Companion protocol) and archived plans
     (PORT_MAP, PORT_HISTORY, settings, Soulseek plans), so the logged
     engineering work is easy to find.
   - Punch is documented here as experimental.
5. **Root `README.md`** for users, about 150 lines at most:
   - a pitch, a screenshot strip, and what's new;
   - short sections: Library and playlists, Search (Qobuz, Deezer,
     Soulseek), Acoustic network and stations, Jarvis, Audio (EQ, Punch
     experimental), Companion;
   - install for phone and Mac, requirements, a Documentation block, the
     licence, and a one-line history note.
   - Qobuz and Deezer: "use your own subscription".
6. **Screenshots.**
   - Mac page: `dart run tool/demo.dart` plus `tool/shot.js`.
   - Phone: `adb exec-out screencap -p` while plugged in, or taken by hand.
   - Kept in `docs/images/`.
