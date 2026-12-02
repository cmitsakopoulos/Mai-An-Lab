# Handoff: picking up Mai An (2026-12-02)

For an agent continuing this work. Read this first, then
[RELEASING.md](RELEASING.md) (the versioning and branch rules) and the
Progress section of [REMOTE_PARITY_PLAN.md](REMOTE_PARITY_PLAN.md) (the
current project).

## Where things stand

- **Released:** v3.0.0 (2026-12-02). `master` = 3.0.0 plus release
  hygiene. Only `master`, `remote/phase-a` and `fix/update-retry` (already
  merged into `remote/phase-a`) exist.
- **Current branch: `remote/phase-a`.** Phase A of the plan: the phone
  reaches the Mac from anywhere over iroh (Rust `maian_p2p`, through
  `dart:ffi`). Steps A0–A7 are built and committed. Each step awaits the
  user's check on their Pixel 8.
- **Last commit: `6e69bc7`.** It fixes the app crashing ~2 s after every
  launch, and two USB cable fixes.
  - The crash: `maian_p2p` panicked under `panic = "abort"`, because
    iroh's Android code wanted a JNI context.
  - Cable: the cable now takes over a Wi-Fi or remote session.
  - Cable: the Mac retries the accessory switch while the phone is
    locked.
  - Verified on the Pixel: no crash and the session connects. The
    cable-while-locked case still needs the user to unlock the phone and
    confirm.
- **Next:**
  1. The user's Pixel check of A2–A7 and `6e69bc7`. Fix whatever they
     report.
  2. **A8 acceptance** (the user's hands and places):
     - Away from home, on public Wi-Fi with ProtonVPN, then on cellular.
     - Each time: install a build offered by the Mac, land a playlist
       edit made on the Mac, and send a track both ways.
     - Then a week of daily use.
  3. Release phase A (below). Phase B (parity) starts only after A8.

## Versioning: the rules you must follow

The full rulebook is [RELEASING.md](RELEASING.md). The parts people get
wrong:

- **`master` is released code only.** Never commit features straight to
  it. Work on a short-lived branch off `master` (`mac/…`, `phone/…`,
  `fix/…`, `chore/…`, `docs/…`). A set of features that only make sense
  together uses one feature branch, as phase A does. A branch merges once
  three things are true:
  - the tests pass;
  - the user has checked it on the Pixel (and on the Mac, if it touches
    the Companion);
  - its CHANGELOG entry is written.
- **Merging doesn't release.** Don't bump versions while building. Bump
  them only when cutting a release.
- **One SemVer for the app and the Mac.** App: `mai_an_flutter/pubspec.yaml`
  (`3.0.0+5`) plus `lib/core/app_version.dart`. Mac: `mai_an_mac/pubspec.yaml`
  plus `appVersion` in `src/server.dart`. Tests keep each pair equal.
  - The build number after `+` goes up with **every** APK. It is
    Android's versionCode.
  - The Soulseek engine has its own display version and AIDL API
    version (2).
- **Bump size:** fixes are a patch, features a minor, anything an older
  install can't handle a major.
  - **Phase A is a minor: 3.1.0.** The user once said "3.1.1". Confirm
    the number with them when releasing.
  - Phase A plus the update-retry fix ship together as one release (the
    user's decision).
- **Link protocol** (`kLinkProtocol`/`kMinMacLink` in
  `mai_an_flutter/lib/sync/link_protocol.dart`, mirrored by
  `linkProtocol`/`minPhoneLink` in `mai_an_mac/src/server.dart`) is
  currently **1** on both sides.
  - Bump it, on both sides in the same branch, when a wire change would
    confuse the other side's previous release.
  - Adding an optional field that older builds ignore doesn't need a
    bump.
  - Raising a minimum makes the release a major.
- **CHANGELOG.md:** every user-visible change gets an entry under
  `[Unreleased]` in the branch that makes it. Write for users, not
  developers. Phase A entries say "(in progress, on `remote/phase-a`)";
  drop that wording at release.
- **Tags** look like `v3.1.0` (no dot after the `v`). The Flet-era tags
  `v.1.0.0`–`v.2.0.0` and `flet-final` stay as they are.

### Releasing phase A, when the user says go

Follow RELEASING.md's "Making a release" step by step. In short:

1. Move the `[Unreleased]` entries under `## [3.1.0] - <date>`.
2. Bump the app to `3.1.0+6` (or higher) and the Mac to `3.1.0`.
3. Run `flutter test` and `dart test`. Everything must be green.
4. Build:
   - app: `flutter build apk --release --target-platform android-arm64`;
   - engine: `./build.sh --release` in `soulseek_engine`;
   - Mac: `./make_app.sh --release` in `mai_an_mac/tool`.
5. The user checks an install over 3.0.0 on the Pixel and the Mac.
6. Merge to `master` and tag.
7. Publish the GitHub release with the exact asset names in RELEASING.md.
   `install.sh` depends on `-macOS-arm64.zip` and its `.sha256`.
8. Test the curl installer.

Also before release:
- Delete the merged `fix/update-retry` branch, locally and on GitHub.
- Consider trimming the `.so` size (see "Known open items").

## How to work with this user

- **They test on a Pixel 8.** You build and install; they check. Report
  what they need to try, in a short list. Don't claim something works on
  the phone unless you saw it there: logcat, the Mac's log or its page.
- **Commit each step on the branch,** with tests, and a message that says
  what and why. End commit messages with the attribution line the
  session gives you.
- **You can't push.** Claude Code's auto-mode classifier blocks
  `git push`, so give the user the commands to run. There is no `gh` CLI
  either. The 3.0.0 release went through the GitHub API with the git
  keychain credential.
- **Output style is Concise.** Lead with the result. No recaps.
- **The Mac may do anything the phone UI can,** behind the same
  confirmations. Don't add Mac-only restrictions (see the "mac-parity"
  memory). Reasons that do justify a limit:
  - Android dialogs that must be tapped on the phone;
  - the Soulseek VPN gate;
  - secrets crossing an unencrypted link.
- **Remote design rules the user set:**
  - Phone-controlled reachability is a feature, not a limitation (Stay
    reachable is a Quick Settings tile).
  - Heavy jobs away from home are never forbidden. They show a notice
    with a data estimate (setting "Heavy jobs away from home").
  - P2P streams never get loopback trust.
- **Never print the release key password**
  (`mai_an_flutter/android/key.properties`, gitignored). The key is at
  `~/Documents/MaiAn-Signing/maian-release.jks`.

## Building, running, debugging

**Rust library (`maian_p2p`).**
- `maian_p2p/build.sh --android` builds the arm64 `.so` into the app's
  `jniLibs`. That file is **gitignored**, so a fresh clone must run this
  before `flutter build`. `--mac` builds the dylib that `make_app.sh`
  bundles.
- Put rustup's cargo first: `PATH=/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH`.
- Keep `panic = "unwind"`. iroh's Android code relies on `catch_unwind`,
  and every FFI entry point is wrapped in `guard()`.

**Phone app.**
- Build: `cd mai_an_flutter && flutter build apk --release --target-platform android-arm64`.
- The Mac watches `build/app/outputs/flutter-apk` and offers each new
  build to the phone as an update. To install directly instead:
  `adb install -r build/app/outputs/flutter-apk/app-release.apk`.
  Package: `com.mitsakopoulos.maianlab.mai_an_lab`.

**Mac Companion.**
- Install: `mai_an_mac/tool/make_app.sh --install` builds, installs to
  `~/Applications` and restarts it.
- Log: `~/Library/Logs/MaiAn/companion.log`.
- Page: http://localhost:8946. `/api/state` is the full snapshot as JSON.
- After a reinstall it can take ~15–20 s before the page answers.

**Tests.**
- `flutter test` in `mai_an_flutter`. `agent_progress_test` "streamed
  text…" flakes under full-suite load; rerun it alone. Any other red test
  is real.
- `dart test` in `mai_an_mac`. The remote suite is opt-in:
  `MAIAN_P2P_TEST=1 dart test test/remote_test.dart`. It uses a local
  relay, `~/.cargo/bin/iroh-relay --dev`.
- `flutter analyze` and `dart analyze` must be clean.

**Phone logs.**
- Use `adb logcat` with these tags:
  - `maian-p2p` (Rust panics and warnings; Rust's stderr never reaches
    logcat);
  - `MaiAnUsb` (the cable);
  - `flutter`;
  - `libc` (`Fatal signal`).
- Crashes: `adb logcat -b crash -d`. Tombstones weren't kept on this
  phone.

**The USB cable (AOA).**
- adb drops while the Mac switches the phone to accessory mode. In
  accessory mode (USB product `0x2d01`) adb works again.
- Android ignores the switch while the phone is locked. The Mac now
  retries every 15 s and its page says to unlock the phone.

**Waiting.** Foreground `sleep` is blocked: use the Monitor tool with an
`until` loop.

## Known open items

- **A1:** measure keepalive cost on the Pixel. The APK grew ~8 MB for the
  `.so`; try `opt-level = "z"` and fewer iroh features before release.
- **A5:** uploads (Send to Mac, offload audio) don't resume. A5 has no
  CHANGELOG entry yet: add one.
- **A6:** no auth on a self-hosted relay. A phone that's away when the
  Mac changes relay can't follow until it reconnects at home or over the
  cable, or scans a QR code.
- **A7:** the phone can't see what the Mac holds for it while they're
  apart.
- **`6e69bc7`:** the two cable fixes need a CHANGELOG "Fixed" entry. The
  crash itself never shipped, so it needs none. Also add a line to the
  plan's Progress.
- **The Mac switches to the relay over a live cable?** It shouldn't now.
  Watch the Mac's log: "Phone connected: Pixel 8 (remote)" while the
  cable is live would mean a regression.
- **Unexplained:** once, a freshly installed Companion logged "Stopping"
  ~5 s after starting, and a relaunch stayed up. A reinstalled `.app` has
  also hung before its page came up, probably on macOS's Local Network
  prompt. Workaround: start `Resources/maian` from the terminal with the
  launcher's flags.

## Other plans on file

Done or parked; details are in the memory files and the docs:
- settings redesign and info buttons (done);
- edge cleanup (done);
- playlists overhaul (in daily use);
- Dynamism v2 EQ and Punch (Punch is experimental);
- the Soulseek engine (VPN-only, fail-closed);
- Search UI redesign (after Soulseek);
- phone screenshots for the README (the user's call).
