# 4.3: updates from GitHub releases

Branch `updates/github`. Until 4.2 the phone learned about new builds only
from the Mac Companion, and the Soulseek engine could only be installed from
the Mac. Someone who downloads the APK on its own had no way to hear of
updates, and no way to get the engine.

## Decisions (2026-12-03)

- **When to check:** once a day, plus a "Check now" button. A setting turns
  the daily check off (`general.check_updates`, on by default; the Mac can
  change it too, as with every phone setting).
- **Downloads start on tap.** The check reads only the release's metadata
  (a few kB from api.github.com).
- **Reminder card:** when the user tapped "Not now" on an update, a card at
  the top of Settings reminds them. It can be dismissed for that version.
- **The Mac Companion updates itself from GitHub** too: a daily check, a
  button, and "Update & restart". A developer build that watches a checkout
  doesn't.

## Release assets are an API

The phone and the Mac find their files by name on the GitHub release
`v<version>` of `cmitsakopoulos/Mai-An-Lab`:

| Asset                                          | Used by             |
| ---------------------------------------------- | ------------------- |
| `Mai-An-<v>-android-arm64.apk`                 | phone (app)         |
| `Mai-An-Soulseek-Engine-<v>-android-arm64.apk` | phone (engine)      |
| `Mai-An-Companion-<v>-macOS-arm64.zip`         | Mac, `install.sh`   |
| `Mai-An-Companion-<v>-macOS-arm64.zip.sha256`  | Mac, `install.sh`   |
| `SHA256SUMS.txt`                               | phone, Mac          |

A hash comes from GitHub's own asset `digest` where it is present, otherwise
from `SHA256SUMS.txt`. When both are present and disagree, nothing is offered.
Renaming an asset breaks updates for everyone already installed.

## Phone

- `mai_an_core/lib/releases.dart` (shared with the Mac) does the following:
  - parses versions (SemVer) and release JSON;
  - finds assets by name and reads `SHA256SUMS.txt`;
  - downloads to a file, with progress, cancel and resume, from GitHub's
    hosts only.
- `AppUpdater` keeps two offers:
  - **The Mac's** (from pings), as before.
  - **GitHub's**, which is used only when its version is strictly newer than
    both the installed app and the Mac's offer.

  Offers carry `source: mac|github`. Only Mac offers are reported back to the
  Mac.
- **Identity check before installing.** A native `archiveInfo(path)` reads
  the downloaded APK's package, versionCode and signing certificates. It
  must:
  - be the expected package;
  - be signed by one of this app's own keys;
  - for GitHub builds, have a newer versionCode than the installed one.

  This check matters most for a first engine install, where Android has no
  installed key to compare against.
- **Engine:**
  - **Missing:** "Install Soulseek engine" fetches the engine from the
    release that matches this app's version (`v<kAppVersion>`), falling back
    to the latest release.
  - **Installed:** the release engine comes along with a GitHub app update
    when its hash differs from the installed engine's, and the installed
    engine predates the release.
  - Soulseek's "engine isn't installed" message gets an Install action.
- **UI:**
  - A new **Settings → System → Updates** page. It shows:
    - the version this phone runs and the engine's;
    - Check now, and when the last check ran;
    - the update panels;
    - the daily-check switch.
  - The existing dialog says where the build comes from ("from GitHub" or
    "from your Mac").
  - Before a GitHub download starts, the panel says how much it downloads
    on mobile data.

## Mac

- `src/self_update.dart` checks GitHub once a day (and from a button) for a
  newer Companion. To install it:
  1. Download the zip into `updates/companion/` and verify its `.sha256`.
  2. Unpack it with `ditto` and check the bundle's version.
  3. A detached script waits for this process to exit, swaps the `.app`,
     and opens it again with `--no-open`. The page reloads itself when the
     new version answers.
- The same release's phone APKs are left to the phone: it checks GitHub
  itself.
- The page:
  - Settings → Companion updates: the version, Check now, the daily switch,
    "Update & restart", and what's new.
  - A banner on the page when an update is waiting.
  - A developer build (started with `--default-watch-apk`, or not running
    from an `.app`) shows why it doesn't self-update.

## Docs

- README install section: the phone updates itself, and the engine installs
  from the app.
- `docs/RELEASING.md`: asset names are an API, and a check that a release
  carries every asset.
- CHANGELOG `[Unreleased]`.

## Not in 4.3

- The Mac downloading release APKs to offer them to a phone that can't reach
  GitHub.
- Release channels (betas). Pre-release GitHub releases are ignored, because
  `releases/latest` skips them.

## Status (2026-12-03)

Built on `updates/github`, uncommitted: phone checker + Updates page + reminder card + engine install, Mac self-update (Settings card, Home badge, reload after restart). Tests green. Not yet tried against a real release with these assets, on the Pixel, or swapping a real `.app`.
