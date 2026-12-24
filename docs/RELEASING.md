# Branches, versions and releases

How Mai An is developed and released since 3.0.0. What changed in each
release is in [CHANGELOG.md](../CHANGELOG.md).

## Branches

- **`master` holds released code only.** Every commit on it could ship.
  The Mac's one-line installer is downloaded from `master`
  (`mai_an_mac/install.sh`), so a broken `master` breaks installs for
  everyone.
- **All work happens on a short-lived branch cut from `master`**, named
  for what it does: `mac/library-search`, `phone/queue-undo`,
  `fix/usb-reconnect`, `chore/…`, `docs/…`. Keep each branch to one piece
  of work.
- **Features that only make sense together ship from one feature
  branch,** such as `remote/phase-a` (see
  [REMOTE_PARITY_PLAN.md](archive/REMOTE_PARITY_PLAN.md)). Its steps are committed
  there one by one, each with tests, and the branch merges once the whole
  set has been checked. If it lives for weeks, merge `master` into it
  rather than letting the two drift apart.
- **A branch merges back when** the tests pass, it has been checked on the
  Pixel (and on the Mac, if it touches the Companion), and its changelog
  entry is written under `[Unreleased]`.
- **Merging does not release.** Several branches can land in `master`
  before a release is cut from it.
- Old lines of work are kept as tags, not branches: `flet-final` is the
  last commit of the Python app.

## Versions

One version covers the whole product: the app, the Mac Companion and the
Soulseek engine release together, and the release assets carry it.

| Change | Bump | Example |
|---|---|---|
| Fixes only | patch | 3.0.0 → 3.0.1 |
| New features, and older phones or Macs still work | minor | 3.0.1 → 3.1.0 |
| Something an older install can't handle: pairing, the database, a raised minimum link protocol | major | 3.1.0 → 4.0.0 |

Where the version is written (tests keep each pair equal):

| Part | Files | Test |
|---|---|---|
| App | `mai_an_flutter/pubspec.yaml` (`3.0.0+5`), `lib/core/app_version.dart` | `app_version_test.dart` |
| Mac Companion | `mai_an_mac/pubspec.yaml`, `appVersion` in `src/server.dart` | `version_test.dart` |

- **The build number after `+` must go up with every APK release,**
  including patches. It is Android's `versionCode`, and Android won't
  install an update with a lower one.
- **The Soulseek engine has its own numbers:** a display version in
  `SoulseekEngine.csproj` and an AIDL API version (2) in
  [SOULSEEK_ENGINE_CONTRACT.md](../mai_an_flutter/docs/SOULSEEK_ENGINE_CONTRACT.md).
  Its version code is generated from the build time, so it always goes up.
  The app refuses an engine whose API version doesn't match.
- **Tags look like `v3.1.0`,** with no dot after the `v`. The Flet tags
  (`v.1.0.0` to `v.2.0.0`) keep their old form.

## The phone ↔ Mac link protocol

The app version says what was released. The **link protocol** says what
the phone and the Mac can say to each other. It's one whole number, kept in
two places that mirror each other:

| Side | File | Constants |
|---|---|---|
| Phone | `mai_an_flutter/lib/sync/link_protocol.dart` | `kLinkProtocol`, `kMinMacLink` |
| Mac | `mai_an_mac/src/server.dart` | `linkProtocol`, `minPhoneLink` |

- **Bump the protocol** (both sides, in the same branch) when an endpoint,
  a ping field or a live-link frame changes in a way the other side's
  previous release would misread. Adding an optional field that older
  builds ignore doesn't need a bump.
- **Sync-log entities** such as `download_default` and `download_record`
  (5.2.2 household download history, relayed by the server and ignored by
  older peers) are additive and do not require a protocol bump.
- **Raise a minimum** only when this side can no longer work with the
  other side's older release at all. That makes the release a major
  version.
- **On a mismatch** the phone and the Mac stay paired and keep pinging.
  The Mac can still offer the phone its update, but nothing else is
  exchanged: the Mac answers other requests with `426`, and the phone
  doesn't send them. Both say what to update. Finding the Mac, pairing,
  updates and problem reports always work.
- Builds that predate the check (3.0.0) count as protocol 1.

## Making a release

1. **Pick the version** from the table above and move the changelog's
   `[Unreleased]` entries under it, with the date.
2. **Bump the versions:** the app's version and build number, and the
   Mac's version. If the link protocol changed, check that both sides of
   it went in.
3. **Run the tests:** `flutter test` in `mai_an_flutter`, and `dart test`
   in `mai_an_mac`. Everything must pass. A test that fails for reasons
   other than the code gets fixed or made opt-in, never ignored.
4. **Build:**
   - app: `flutter build apk --release --target-platform android-arm64` (signed with the release key, see
     the [app README](../mai_an_flutter/README.md));
   - engine: `./build.sh --release` in `soulseek_engine`;
   - Mac: `./make_app.sh --release` in `mai_an_mac`. Since 5.2 this also
     builds the Mac's Soulseek engine (`tool/host_engine.sh`) and signs
     its manifest with the **host engine key**,
     `~/Documents/MaiAn-Signing/maian-host-engine.pem` (or
     `MAIAN_HOST_SIGNING_KEY`). A release build stops if the key is
     missing. Make it once with
     `openssl genpkey -algorithm ed25519 -out maian-host-engine.pem`
     and back it up beside the APK `.jks`: a Companion only runs an
     engine signed by the key it was built with, so losing it means a
     new key in the next release. Don't re-sign the engine binary after
     the build; the manifest pins its bytes. A dev build signs with a
     throwaway key it makes in `~/.config/mai-an/host-engine-dev.pem`;
     without dotnet it builds with no engine, and Soulseek says so;
   - Linux (since 5.0): built by CI, not here. Each push runs the
     `linux-bundle` workflow, which runs `tool/make_linux.sh` on an x64
     and an arm64 runner, starts the bundle headless as a smoke test
     (Soulseek's signed engine included: each build makes its own key,
     builds it into `maian`, and throws the private half away), and
     keeps the archives as artifacts for 14 days. Take them from the run
     on the commit being released (Actions → linux-bundle → the run →
     Artifacts, or `gh run download <run> -n Mai-An-Companion-linux-x64
     -n Mai-An-Companion-linux-arm64`); a run on another commit isn't
     this release;
   - iOS (since 5.3, sideloaded): built on a Mac with Xcode via
     `./scripts/build_ios_unsigned_ipa.sh`. This builds the Release arm64
     app without code signing (with `MaianP2P.xcframework` and
     `MaianDirect.xcframework`), verifies the Mach-O slices, the 8
     `maian_friends_*` exports, the `maian` URL scheme, zero `_CodeSignature`
     remnants, and zero paid-only entitlements (no `CODE_SIGN_ENTITLEMENTS`,
     push, multicast, or iCloud — so free Apple IDs in SideStore, AltStore,
     or Sideloadly can re-sign it cleanly). Before writing anything it
     also refuses an app that holds a personal build path (a home folder in
     debug stabs or in `App.framework`'s `file://` URL, also URL-encoded,
     UTF-16 or gzip/zlib-compressed; it does not decode other forms), or
     that it cannot fully inspect, so build from the neutral `/private/tmp`
     layout, not from a home checkout. After an interrupted run, check the
     `.ipa` and `.sha256` together with `shasum -a 256 -c`. See
     [IOS_SIDELOADING.md](IOS_SIDELOADING.md).
5. **Check it on the Pixel and the Mac:** install over the previous
   release, and check that pairing, sync, the USB cable and the update
   offer still work.
6. **Merge to `master`, tag, push:** `git tag -a vX.Y.Z -m "Mai An X.Y.Z"`,
   then push `master` and the tag.
7. **Publish the GitHub release** with these assets (the installer looks
   for the Mac and Linux names):
   - `Mai-An-X.Y.Z-android-arm64.apk`
   - `Mai-An-Soulseek-Engine-X.Y.Z-android-arm64.apk`
   - `Mai-An-X.Y.Z-<build>-ios-arm64-unsigned.ipa` and its `.sha256`
   - `Mai-An-Companion-X.Y.Z-macOS-arm64.zip` and its `.sha256`
   - `Mai-An-Companion-X.Y.Z-linux-x64.tar.gz` and
     `Mai-An-Companion-X.Y.Z-linux-arm64.tar.gz`, each with its `.sha256`
     (install.sh on Linux and the Linux self-update look for these)
   - `SHA256SUMS.txt` covering all of them

   After uploading the `.ipa` to the GitHub release, update the
   AltStore/SideStore source feed (`docs/altstore-source.json`) with
   `./scripts/update_altstore_source.py --version X.Y.Z --build <build> --ipa <path-to-ipa> --download-url <release-asset-url> --notes-file <notes.txt>`
   and verify it with `./scripts/update_altstore_source.py --validate-only --require-versions`.

   Use the changelog entry as the release notes: the phone and the Mac
   show them under "What's new".

   **The asset names are an API.** Since 4.3 the phone, the engine
   install and the Mac's self-update find their files by these exact
   names on the latest release (`releases/latest`, so not a draft or a
   pre-release). Rename one and those updates stop finding it. Every file
   needs a checksum: GitHub's own asset digest, or a line in
   `SHA256SUMS.txt`; if the two disagree, nothing is offered.

   The phone installs only an APK signed with the key of the app already
   installed (the release key, SHA-256
   `aacd6f0d…cb426f16`). A Pixel running a debug build doesn't get
   GitHub updates; it's told to reinstall from a release once.
8. **Check the installer** against the published release:
   `curl -fsSL …/install.sh | bash`.
9. **Check the updates find it:** on a phone on the previous release,
   Settings → Updates → Check now offers the new version; on the Mac,
   Settings → This Mac → Companion updates → Check now does too.
