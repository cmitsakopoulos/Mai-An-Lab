# Installing Mai An on iPhone & iPad (Zero Xcode)

Mai An for iOS is distributed as an **unsigned `.ipa`** and an **AltStore / SideStore source feed**. You do not need Xcode, a Mac, or a paid Apple Developer account to install or update it.

- **Minimum iOS:** iOS 17.0 or later (arm64 iPhone and iPad).
- **Apple ID:** Any standard free Apple ID works.
- **Official source URL:**
  ```text
  https://raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/docs/altstore-source.json
  ```
- **Direct `.ipa` downloads:** [GitHub Releases](https://github.com/cmitsakopoulos/Mai-An-Lab/releases) (`Mai-An-<version>-<build>-ios-arm64-unsigned.ipa`).

---

## Option 1: SideStore (Recommended — Refreshes on iPhone Without a Computer)

[SideStore](https://sidestore.io/) is a fork of AltStore that re-signs apps directly on your iPhone over Wi-Fi. You only need a computer **once** during initial setup; after that, refreshes and Mai An updates happen right on your phone.

### 1. One-time SideStore setup

1. Follow the official [SideStore Getting Started guide](https://docs.sidestore.io/docs/installation/prerequisites) to install SideStore onto your iPhone and generate your device pairing file.
2. On your iPhone, turn on **Developer Mode**:
   **Settings → Privacy & Security → Developer Mode → On** (your iPhone will restart).
3. Trust your Apple ID certificate:
   **Settings → General → VPN & Device Management → `<your Apple ID>` → Trust**.
4. Install and activate **StosVPN** (or the loopback VPN recommended by SideStore) whenever you install or refresh apps.

### 2. Add the Mai An source and install

1. Open **SideStore** (with your loopback VPN active on Wi-Fi).
2. Go to the **Sources** tab and tap **`+`** in the top-right corner.
3. Paste the Mai An source URL and tap **Add Source**:
   ```text
   https://raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/docs/altstore-source.json
   ```
4. Open the **Mai An** source, tap **Mai An**, and tap **FREE** (or **Install**).
5. SideStore downloads the `.ipa`, verifies its SHA-256 checksum automatically, signs it with your Apple ID, and installs it onto your Home Screen.

### 3. Keep Mai An refreshed automatically

- Free Apple ID signatures last **7 days**.
- Enable **Background Refresh** in SideStore (or add a daily Apple **Shortcuts** automation that enables StosVPN and runs SideStore's *Refresh All Apps* action while charging on Wi-Fi).
- When a new Mai An release is published, SideStore shows an **Update** button in the **My Apps** tab.

---

## Option 2: AltStore Classic (Mac or Windows)

If you already use [AltStore Classic](https://altstore.io/) with **AltServer** running on your Mac or Windows PC:

1. Make sure **AltServer** is running on your computer and your iPhone is on the same Wi-Fi network (or connected via USB).
2. Open **AltStore** on your iPhone.
3. Go to **Browse → Sources → `+`** and paste:
   ```text
   https://raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/docs/altstore-source.json
   ```
4. Tap **Add Source**, open **Mai An**, and tap **FREE** to install.
5. Whenever your Mac or PC is awake on the same Wi-Fi, AltStore refreshes Mai An in the background and surfaces new releases under **My Apps → Updates**.

---

## Option 3: Sideloadly (Quick Drag-and-Drop Fallback)

If you prefer not to keep a store app installed on your iPhone, [Sideloadly](https://sideloadly.io/) (macOS and Windows) installs the `.ipa` directly over USB or Wi-Fi:

1. Download `Mai-An-<version>-<build>-ios-arm64-unsigned.ipa` from [GitHub Releases](https://github.com/cmitsakopoulos/Mai-An-Lab/releases).
   *(Optional: download the matching `.sha256` file and verify with `shasum -a 256 -c Mai-An-*.ipa.sha256` on macOS or `certutil -hashfile` on Windows.)*
2. Connect your iPhone to your computer and open **Sideloadly**.
3. Drag the `.ipa` onto the Sideloadly IPA icon, enter your Apple ID, and click **Start**.
4. On your iPhone, enable **Developer Mode** (first time only) and trust your Apple ID in **Settings → General → VPN & Device Management**.
5. To update later (or renew after 7 days), drag the newer `.ipa` into Sideloadly using the **same Apple ID**. Sideloadly installs over the existing app without erasing your data.

---

## Important Notes for Free Apple ID Users

### 7-day expiry and 3-app limit

- **7-day renewal:** Apps signed with a free Apple ID expire after 7 days. Refreshing in SideStore/AltStore before day 7 keeps Mai An working uninterrupted. If it ever expires, **do not delete the app** — just refresh or re-sideload it with the same Apple ID and it will open normally with all data intact.
- **3-app active limit:** Apple limits free accounts to **3 active sideloaded apps** at a time (SideStore or AltStore counts as 1, leaving 2 slots for other apps).
- **App IDs:** Free accounts can register up to 10 App IDs per 7-day rolling window. Mai An has **no app extensions**, so it uses only **1 App ID**.

### Updating in place preserves your library, settings, and Friends

Installing a newer Mai An build signed with the **same Apple ID** and **same sideloader** updates the app in place and preserves:

- Your SQLite library (`library.db`), playlists, play counts, and acoustic analysis features
- Local music files in **Files → On My iPhone → Mai An → Music**
- Your settings (`config.toml`), Mac/Linux Companion pairing, and **Friends** identity

> **Tip:** Never uninstall Mai An before updating. If you switch sideloaders, switch Apple IDs, or move to a new iPhone, first back up via **Settings → Advanced → Export State**, then import that archive on the new install.

### Why Keychain, Local Network, and Background Audio work cleanly under re-signing

Mai An for iOS intentionally declares **zero paid-only entitlements** (no `Runner.entitlements`, no APNs Push Notifications, no App Groups, no iCloud, no Associated Domains, and no Network Extension):

- **Keychain:** Both the Companion/Friends identity store (`RemoteIdentityStore`) and provider credential vault (`MobileVault`) use standard `kSecClassGenericPassword` items without a custom `kSecAttrAccessGroup`. iOS automatically scopes them to the re-signed app's default keychain group, so Companion pairing, Friends keys, and Qobuz/Deezer credentials work out of the box and survive in-place updates.
- **Local Network & Bonjour:** `NSLocalNetworkUsageDescription` and Bonjour services (`_maian._tcp`, `_maianprobe._tcp`) are declared in `Info.plist`, not paid entitlements — Companion Wi-Fi discovery and streaming work identically to an Xcode build.
- **Background Audio & Processing:** `UIBackgroundModes` (`audio`, `processing`) and `BGTaskSchedulerPermittedIdentifiers` are `Info.plist` capabilities, so lock-screen playback, Control Center, 10-band EQ, Punch, and background transfers work under free Apple ID re-signing.
- **Friends Invite Links & Files App:** The `maian://` custom URL scheme (`CFBundleURLTypes`) and **On My iPhone → Mai An** folder (`UIFileSharingEnabled`) also require no paid entitlements.

### First-launch permissions

On first use, iOS may prompt for:

| Permission | Why Mai An asks |
|---|---|
| **Local Network** | Discover and sync with Mai An Companion on Wi-Fi, or reach local Soulseek peers |
| **Camera** | Scan a Friend invitation QR code or the pairing code shown on your Mac Companion |
| **Microphone & Speech Recognition** | Speak voice requests to Jarvis (optional) |

---

## Maintainer Release Guide (Raúl & Chris)

This section covers building the unsigned `.ipa`, publishing it to GitHub Releases alongside the Android `.apk` and Companion bundles, and updating the AltStore/SideStore source feed.

### Prerequisites (macOS)

- **Xcode** with iPhoneOS SDK selected (`xcrun --sdk iphoneos --show-sdk-path`)
- **Flutter 3.44.8** (on `PATH`, under `~/flutter/3.44.8`, or via `FLUTTER_ROOT`)
- **CocoaPods** (`pod`; the build script automatically unsets mismatched `GEM_PATH`/`GEM_HOME` variables if Homebrew CocoaPods conflicts with chruby/rbenv)
- **Rust** (rustup toolchain with targets `aarch64-apple-ios`, `aarch64-apple-ios-sim`, `x86_64-apple-ios`) for `MaianP2P.xcframework`
- **.NET 11 SDK** (`dotnet`) for `MaianDirect.xcframework`

### Step 1: Build the unsigned `.ipa` and `.sha256`

Build from a neutral location, not from your own checkout. A Release build
records where it was built: the debug stabs in `Runner` and the plugin
frameworks name the Flutter SDK, pub cache, Xcode DerivedData and checkout
folders, and `App.framework` holds a `file://` URL of the checkout's plugin
registrant. Run from a folder under your home, those paths carry your user
name. The script checks for this before it writes anything (step 4f below)
and stops if it finds a home path, so a normal run from a home checkout now
fails on purpose. Stripping the binaries is not a fix: it leaves the
`App.framework` URL.

The neutral layout (the one the public build 47 came from, and the one the
local 5.3 candidate `2c855020` was built and checked with) is a throwaway
folder in `/private/tmp` that holds the source, the SDKs and every cache:

```sh
S="$(mktemp -d /private/tmp/maian-ios-build.XXXXXX)"
H="$S/home"
mkdir -p "$H/.cargo/bin" "$H/.nuget" "$S"/{tmp,cp,src,rustup}
# Source: exactly the commit being released, no local or untracked files.
git -C <repo> archive <commit> | tar -x -C "$S/src"
# Flutter SDK: an APFS clone (instant, no extra disk), so its paths are neutral.
cp -c -R <flutter-sdk>/3.44.8 "$S/flutter"
# Caches for --offline, also APFS clones: Dart packages, crates, NuGet packages.
cp -c -R <pub-cache> "$S/pub"
cp -c -R <cargo-home>/registry "$H/.cargo/registry"
cp -c -R <nuget-packages> "$H/.nuget/packages"
# Rust: rustup's proxies under the sandbox HOME (maian_p2p/build.sh looks in
# $HOME/.cargo/bin), pointing at your rustup binary.
for t in rustup cargo rustc; do ln -s <cargo-home>/bin/rustup "$H/.cargo/bin/$t"; done

nb() {
  env -i \
    PATH="$S/flutter/bin:$H/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    HOME="$H" CFFIXED_USER_HOME="$H" TMPDIR="$S/tmp/" \
    PUB_CACHE="$S/pub" CP_HOME_DIR="$S/cp" \
    RUSTUP_HOME="$S/rustup" CARGO_HOME="$H/.cargo" RUSTUP_TOOLCHAIN=1.100.1 \
    CARGO_NET_OFFLINE=true \
    NUGET_PACKAGES="$H/.nuget/packages" DOTNET_CLI_HOME="$H" "$@"
}
# One-time download into the sandbox: the pinned toolchain and the iOS targets.
# --no-self-update keeps rustup from replacing your own rustup binary.
nb env -u RUSTUP_TOOLCHAIN rustup toolchain install 1.100.1 --profile minimal \
  --no-self-update --target aarch64-apple-ios --target aarch64-apple-ios-sim \
  --target x86_64-apple-ios
nb cargo --version          # expect: cargo 1.100.1
nb rustup target list --installed
(cd "$S/src" && nb bash scripts/build_ios_unsigned_ipa.sh \
  --offline --build-number <BUILD> --output-dir /tmp/maian-ios-release)
```

- `CFFIXED_USER_HOME` matters: Xcode ignores `$HOME` when it picks the
  DerivedData folder, so without it DerivedData stays under your real home.
- `env -i` drops chruby/rbenv `GEM_*`/`RUBY_*` variables and anything else
  from your shell; add back only what the build needs.
- `git archive` does not include the built `MaianP2P.xcframework` and
  `MaianDirect.xcframework`, so the script builds them inside `$S`, which
  is why `cargo` (rustup's, not Homebrew's rust) must be on `PATH`. Without
  it the P2P build stops with "cargo not found", and the script's own
  Cargo ≥ 1.85 check is skipped. The fresh `RUSTUP_HOME` starts empty, so
  the toolchain install above is needed once per sandbox (it needs the
  network). `RUSTUP_TOOLCHAIN` pins the version the candidate was built
  with. `CARGO_NET_OFFLINE` makes cargo use the cloned registry only; drop
  it if crates are missing. A prebuilt framework
  passed with `--p2p-xcframework`/`--direct-xcframework` is checked like
  everything else, so one built in a home folder fails the check.
- Run `shasum -a 256 -c <ipa>.sha256` in the output folder (see step 5),
  then delete `$S`.

If you know other text that identifies you (a user name that also appears
outside `/Users/`, say), put it in `MAIAN_PRIVACY_TERMS`, one term per line,
and the check looks for it too.

What the script does automatically:
1. Builds `MaianP2P.xcframework` (`MAIAN_IOS_P2P=1`) and `MaianDirect.xcframework` (`MAIAN_IOS_DIRECT=1`) if missing (pass `--rebuild-frameworks` to force a fresh rebuild).
2. Runs `flutter pub get`, `pod install`, and `flutter build ios --release --no-codesign` for device `arm64`.
3. Checks, read-only and without following symlinks, that the built `Runner.app` holds no FIFO, socket or device file (copying one would block or fail) and can be fully traversed; otherwise it stops before copying anything. It then copies `Runner.app` into a clean temporary `Payload/Runner.app` and strips all `_CodeSignature` directories and `embedded.mobileprovision` files (top-level and inside nested frameworks/plugins) so SideStore, AltStore, and Sideloadly can re-sign cleanly without team conflicts.
4. Verifies the staged bundle before zipping:
   - Zero `_CodeSignature` or `embedded.mobileprovision` remnants
   - Device `arm64` Mach-O architecture (rejecting simulator slices)
   - `Info.plist` `CFBundleShortVersionString`, `CFBundleVersion`, `CFBundleIdentifier`, and `maian` URL scheme
   - `MaianP2P.framework` (device `arm64` + all `maian_friends_*` C FFI exports)
   - `MaianDirect.framework` (device `arm64`, when `MAIAN_IOS_DIRECT=1`)
   - No personal build paths (`scripts/ios_ipa_privacy_check.py`, read-only): every file, file name and symlink in the staged app, nested frameworks and `App.framework` included, is searched for `/Users/`, your account's home folder and any `MAIAN_PRIVACY_TERMS`, as plain text, as percent-encoded (`%2F`) or JSON-escaped (`\/`) paths such as `file://` URLs, as UTF-16, and inside compressed files such as `flutter_assets/NOTICES.Z`. A finding, or any file it cannot inspect, stops the build before the output folder is touched. It names only the file and the kind of match, never the text found. It looks only for these path forms; it does not decode other encodings or unpack archives inside the app, so building from the neutral layout above remains the main safeguard.
5. Writes `Mai-An-<version>-<build>-ios-arm64-unsigned.ipa` and `Mai-An-<version>-<build>-ios-arm64-unsigned.ipa.sha256` (both are made in the temporary folder and copied into the output folder only when complete, so a run that fails before this step leaves an earlier `.ipa` and `.sha256` as they were). The two files are renamed into place one after the other, not as a pair: if the run is interrupted between the two renames, a new `.ipa` can sit next to the previous `.sha256`. Before distributing, check both together with `shasum -a 256 -c <ipa>.sha256` in the output folder, and rebuild if it does not say OK, prints the exact byte size and SHA-256, and restores any temporarily stashed local `ios/Flutter/Signing.xcconfig` as well as tracked `Podfile.lock` / macOS Flutter xcconfig files so personal signing settings never leak and `git status` stays clean.

### Step 2: Upload to GitHub Releases

Upload both files to the release tag `v<version>` on `cmitsakopoulos/Mai-An-Lab` alongside the Android `.apk` and Companion archives (see [RELEASING.md](RELEASING.md)):

- `Mai-An-<version>-<build>-ios-arm64-unsigned.ipa`
- `Mai-An-<version>-<build>-ios-arm64-unsigned.ipa.sha256`

Also include the `.ipa`'s SHA-256 line in `SHA256SUMS.txt`. Never commit `.ipa` binaries to git.

### Step 3: Update `docs/altstore-source.json`

Run the zero-dependency updater script against the exact `.ipa` you uploaded:

```sh
./scripts/update_altstore_source.py \
  --version <VERSION> \
  --build <BUILD> \
  --ipa /tmp/maian-ios-release/Mai-An-<VERSION>-<BUILD>-ios-arm64-unsigned.ipa \
  --download-url https://github.com/cmitsakopoulos/Mai-An-Lab/releases/download/v<VERSION>/Mai-An-<VERSION>-<BUILD>-ios-arm64-unsigned.ipa \
  --notes "Concise release notes matching CHANGELOG.md."
```

The updater:
- Computes the exact byte `size` and lowercase `sha256` from the `.ipa` (and cross-checks against the sibling `.sha256` file if present).
- Verifies `--version`, `--build`, and `bundleIdentifier` against `Payload/Runner.app/Info.plist` inside the `.ipa`.
- Stamps the ISO-8601 UTC release `date` and prepends the release to `apps[0].versions` (updating in place instead of duplicating if the same version/build already exists).
- Validates the resulting JSON against the AltStore v2 / SideStore schema before writing atomically.

You can also validate the feed at any time without modifying it:

```sh
./scripts/update_altstore_source.py --validate-only --require-versions
```

### Step 4: Commit and push the updated feed

```sh
git diff docs/altstore-source.json
git add docs/altstore-source.json
git commit -m "docs: publish Mai An <VERSION> (build <BUILD>) to AltStore/SideStore source"
git push origin master
```

SideStore and AltStore pull `docs/altstore-source.json` directly from `raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/docs/altstore-source.json`, so users will see the update as soon as `master` is updated.

### Note on `docs/site.json`

`docs/site.json` is consumed by the portfolio site (`cmitsakopoulos.github.io`) at build time and is intentionally left untouched here so portfolio builds are unaffected. Linking `docs/IOS_SIDELOADING.md` in `docs/site.json`'s `"docs"` array is optional once public iOS sideloading releases are live on `master`.
