# 5.0: the home server

Draft, 2026-12-07. Nothing built. Released only when every stage is tested
on real machines (5.0.x fixes after that). Steps are logged here as in
PLAN_4.5.md.

## What the user decided

- **Peers, one truth** (2026-12-07, PLAN_4.6 Q3). Every device runs the same
  core and holds the whole catalogue; the newest change wins (4.5's clock and
  log). No device is a hub the others need.
- **The server is a separate machine running Linux** (or macOS: the same
  program already runs there). **Windows is out for now.** The Android app
  pairs with it.
- **Credentials are shared**: one Qobuz/Deezer login for the household,
  entered once, the same on every device.
- **No release until 5.0 is fully tested.** 4.5 is released on its own first.
- **The library's layout is a choice in Settings**: the same files
  everywhere, or different files in different places.
- **A song not on this device can be streamed** from one that has it.
- **Devices becomes Network**: a picture of the household, with transfer
  history and the rest as options.

## What 4.5 already gives

The sync engine is built for more than two devices: changes carry their
origin and are passed on, each device keeps a version vector per origin, the
clock never runs backwards, deletions are final. The convergence tests
already run several simulated devices. What limits it to two is **pairing
(D5)** and **the link** (one phone ↔ one Mac).

## The shape

- **One program, `maian`, on every computer.** On the Mac it has its window;
  on the server it runs headless and its page is opened from a browser or
  from the Mac app.
- **A household:** the devices that share one catalogue. A new device joins
  by pairing with any member; any member can remove one. Each pair of devices
  that can reach each other syncs; the server is simply the one that is
  always reachable.
- **Files have homes.** Each song's files live on one or more devices, by the
  rules chosen in Settings. **A device never removes the last copy of a
  song**: it lets go of a file only after another device has confirmed it
  holds it intact (same hash).
- **Streaming.** A grey song plays from a device that has it: it plays as it
  arrives, the original file (lossless stays lossless), and is kept in a
  cache of a size you choose, so a second play is local. "Keep on this
  device" turns a cached copy into a real one.
- **Work is sent as jobs, not remote calls.** A job (download this, analyse
  these) is a synced entry. The phone posts it and may go away; the server
  does it and the result arrives as a grey song at the next sync. Live search
  results are the exception: they need a live link to the server, and they
  are small.
- **Credentials sync, but not as catalogue data.** They go only to paired
  devices, are stored encrypted (the Android Keystore on the phone, the
  login keychain on a Mac, a key file readable only by `maian` on Linux),
  and are never in backups, state bundles or exports.

## Settings: how your library works

One page, a few plain choices, each with an ⓘ:

- **Where your music lives** (a preset, then per-device fine-tuning):
  - *Everywhere*: every device keeps every song.
  - *On the server, and what I pick here*: the server keeps everything; this
    device keeps what you mark, plus recent plays if you want.
  - *Each device its own*: every device keeps what it downloaded or was given.
- **Stream songs not on this device**: off, on Wi-Fi only, always. Quality
  is always the original file; on mobile data the page says roughly what an
  hour costs.
- **Cache for streamed songs**: a size, and Clear.
- **Free up space**: removes songs that are safe elsewhere, oldest played
  first, down to a size you choose.

## Network (replaces Devices)

- **A picture of the household**: each device as a node, with whether it is
  online, how it is reached (same Wi-Fi, cable, direct over the internet,
  through a relay) and the delay, how much music it holds and how much space
  is left.
- Tapping a device opens its options: rename, remove from household,
  what it keeps, its transfer history, its jobs.
- **Activity**: transfers and jobs, running and recent, in one list.
- The same page on the phone and on the computers.

## Stages

| Stage | What | Notes |
|---|---|---|
| A | **Groundwork on the Mac, no visible change**: an OS layer (data folder, start at login, stay awake, network, drive identity, open/reveal), a folder browser inside the page (no native pickers), ffmpeg for covers instead of `sips`, `package:path` with an audit of every containment check, retries on rename/delete, "Mac" → "computer" in the UI, tests on Linux and macOS in CI | CROSS_PLATFORM_PLAN Phase 0, without the Windows parts. The path audit is security work: received files must stay inside their folder. |
| B | **Headless `maian` on Linux**: systemd unit, `libmaian_p2p.so` (x64, arm64), tarball + `install.sh`, then a Docker image | Phase 1. |
| B2 | **The page from another device**: signed in by pairing, over the LAN and the remote link | The page today is served to localhost only. Without this a headless server has no settings screen. |
| C | **Households**: lift D5; pair three or more devices; each syncs with whichever members it reaches | Engine unchanged; pairing, the device list, removal and the link's choice of peer change. The link protocol bumps. |
| C2 | **Network page** on the phone and the computers | Replaces Devices. Needs PLAN_4.6 L1 (the path and its delay). |
| D | **Where files live**: the Settings page above, per-song homes, moving music, the last-copy rule, Free up space | Builds on 4.5's grey songs and downloads. |
| D2 | **Streaming** a grey song, with its cache | Over the LAN first; over the internet it wants a direct path (stage F). |
| E | **The server searches and downloads**: Qobuz/Deezer clients into `mai_an_core`, shared credentials, a fail-closed VPN gate on the server, jobs from the phone | PLAN_4.6 H1–H3. On Linux the gate is a network namespace that only has the VPN. |
| F | **The remote link and the Search page** | PLAN_4.6 L1–L2 and S1–S4. L1 first: measure before changing. |
| G | **Soulseek on the server**, only if Q2 is reopened | One login per account, so the phone would search through the server. |

Order: A, B, B2, C, C2, D, D2, E, F. G last or never. F's L1 can come early,
since C2 shows its numbers.

## Stage A breakdown

Groundwork on the Mac with no visible change, so `maian` can run on Linux
in stage B. The inventory is CROSS_PLATFORM_PLAN's "What is tied to macOS
today" and Phase 0, without the Windows parts (reserved file names, trailing
dots, `\r\n`, the firewall). Its line numbers were stale; the places were
found again at `9f930f5`.

| # | Step | Status | Commit | What was done |
|---|---|---|---|---|
| A1 | **An OS layer** (`src/os/`): data folder, start at login, stay awake, default route and interfaces, drive identity, open/reveal, notification, computer name, disk space. Every `Platform.is…` check of the Companion moves there. | done | 3cb4688 | `HostOs` (`src/os/os.dart`) with `MacOs` and `LinuxOs`, chosen once (`HostOs.current`; anything else gets `OtherOs`, dart:io only). `mac.dart` is gone: its pickers, LaunchAgent, `df` and version moved to `os_macos.dart`, as did `caffeinate` (server), `route`/`ifconfig` (net), `diskutil` (locations), `osascript` banners, `open`/`open -R` (ui_server) and `scutil` (cli). Tools are now called by absolute path on macOS (`/usr/bin/caffeinate`, `/usr/sbin/scutil`). Linux: data in `$XDG_DATA_HOME/maian` (`~/.local/share/maian`), but an existing `~/.maian` is kept; a systemd user unit `maian.service` (`Restart=on-failure`), `systemd-inhibit … tail --pid` for stay awake (none when systemd is missing, as in a container), `ip -j route`/`ip -j -4 addr`, `findmnt -o UUID`, `xdg-open` and `notify-send` only with a display, `hostnamectl --pretty`, the distro from os-release. Tailscale, NordLynx and Proton interfaces now count as tunnels. The Devices card's own line reads `os_name` (falls back to "macOS"). The only `Platform.is` left outside `src/os/` is the `sips` cover resize (A2). Checked: `dart analyze` clean; 217 Mac tests (+12 in `os_test.dart`: ifconfig, route, ip -j, os-release, XDG, unit quoting, df); a probe of `MacOs` on this Mac read the route, interface /24 and broadcast, disk, volume UUID and started `caffeinate`. Not checked: anything on a real Linux machine (none here, no Docker); the login item on the Mac app. |
| A2 | **ffmpeg for covers** instead of `sips` | done | faba385 | The now-playing cover upload (`/api/v1/now/art`) resized with `/usr/bin/sips -Z 320` on macOS only; it now uses `Ffmpeg.coverJpeg` on every OS: fit inside 320×320, aspect kept, never enlarged (`sips -Z` would enlarge), one `-q:v 3` JPEG; PNG transparency goes on black. As before, a PNG ffmpeg can't read is refused (415) and a JPEG it can't read is kept as it came. Without ffmpeg the image is kept as it came, which is what non-Mac builds did. No `Platform.is` is left outside `src/os/`. Checked: `dart analyze` clean; `cover_jpeg_test.dart` (4) against this Mac's ffmpeg: 1000×500 PNG → 320×160 mjpeg, 100×80 stays 100×80, junk → false with nothing left; `live_test` cover upload passes. Not checked: a real cover from the Pixel on the Mac's page. |
| A3 | **`package:path`** for joins, and an audit of every containment check (received files stay inside their folder), with tests for `..`, absolute paths and mixed separators | done | 6f271b9 | **Found and fixed:** (1) a file row received through sync could carry any path, `../../…` included, and the Mac joined it to its own location's root unchecked (`pathAt`), then read it (Ask the Mac for a song, playback, Dynamism), served it to the phone, or **wrote tags into it** (`projectStale`); (2) a song uid from the phone named an outbox folder that is deleted recursively, so `../..` could have removed folders outside the outbox; (3) `/api/reveal` and the outbox clean-up checked a prefix with `startsWith`, which `…/state_backups/../../x` passes; (4) adding a folder compared roots with `startsWith`, so `/a/b/..` or a trailing `/.` slipped past the overlap check. **Now:** `mai_an_core/lib/src/safe_path.dart` (`package:path`, POSIX): `safePathAt(root, rel)` is null for `..`, absolute, empty or NUL; `pathAt` throws instead; `isInside(folder, path)` resolves dots and never takes a sibling with the same prefix; `isPlainName`. Sync never stores a file row whose path has a `..` part or a NUL (the song still arrives); absolute paths stay allowed there (the phone's are absolute, the test harness uses them) and are refused where they meet the disk. Every Mac `pathAt` caller uses `safePathAt` (an unsafe row is a missing file); the outbox uid must be a plain name; the receive path is re-checked inside the receive folder; reveal, outbox clean-up and `placeOf` use `isInside`; a new folder's root is `p.normalize(p.absolute())`. `_safeName`/`_cleanName` also refuse NUL. Drive detection moved to the OS layer (`isDrivePath`: `/Volumes/`; on Linux `/media/`, `/run/media/`, `/mnt/`). **Decided:** the ~110 `'$dir/$name'` joins of fixed or already-checked names stay as they are: on macOS and Linux `/` is the separator, and rewriting them is churn without a Linux gain (it was a Windows concern). `package:path` is used for every check. Checked: core 261 (+8 `safe_path_test`: joins, refusals, `isInside`, received rows with `..`/NUL dropped), Mac 221 (server test: a song whose file row is `../outside.flac` and a uid `../..` are *missing*, not sent; reveal through `state_backups/../..` is 404; locations: dotted roots overlap, a same-prefix sibling doesn't, `placeOf` resolves dots), phone 1289 (+6 skipped) and `flutter analyze` clean (the core change reaches the phone). Not checked on a device. |
| A4 | **Retries** on rename and delete | done | 3bff2d3 | `mai_an_core/lib/src/fs_retry.dart`: `retryFsSync`/`retryFs` try again after 50, 150 and 400 ms when the error is "busy, try again" (EINTR, EAGAIN, EBUSY, ETXTBSY, ETIMEDOUT, by their macOS and Linux numbers); any other error is thrown at once, as before. The case on macOS and Linux is a file on an external drive or a network share (a NAS) held for a moment; Windows' sharing violations are not covered (Windows is out). Used where a file lands in or changes in the user's music or a chosen folder: writing tags (`projection`'s rename, the tagger's), a file received from the phone, a deleted file (`Locations._deleteFile`), `atomicWrite`, backups (finishing one, restoring one), the offered APK, the now-playing cover. Cache and scratch files are left alone. Checked: core 265 (+4 `fs_retry_test`: busy twice then fine, another error at once, gives up after four, a real rename and delete), Mac 221, `flutter analyze` clean. Not checked: a real busy file on a drive or share. |
| A5 | **A folder browser in the page** instead of the native pickers | done | c0a14cd | The Finder dialogs (`osascript choose folder/file`) are gone; every place that asked for one now opens `choosePath` (`src/ui/components.dart`), a sheet with places (Home, Music, Downloads, Desktop, cloud folders, This computer, and drives under `/Volumes`, or `/media`, `/run/media`, `/mnt` on Linux), breadcrumbs, a path box (Enter goes there), and the list: folders, then files with sizes when files are wanted. One file finishes on click; several get a "Send 3" button. Each use remembers its last folder in the browser. Used by: adding a music folder or drive, the backup folder, where received tracks go, Send to the phone, the APK to offer, the watched build folders and the Flutter project. Server: `src/folder_browser.dart` lists names and sizes only, never contents, skips hidden entries, stops at 2000, walks up from a folder that is gone (an unplugged drive), and says plainly when the OS refuses ("Mai An isn't allowed to open this folder."). `POST /api/fs/list` takes the same `x-maian` guard as every other request. The endpoints now take the chosen path and check it is absolute and there (`existingFolder`/`existingFile`); `choose-send` keeps only existing audio files (the drag-and-drop list: flac, mp3, m4a, aac, wav, aif(f), ogg, opus, wv, ape). Dragging files onto the page still uploads them as before. **Decided:** the browser lists any folder the user's account can read, as Finder did; it is reachable only from this computer's page until stage B2 puts it behind a login. Checked: `dart analyze` clean; Mac 223 (+2: listing hides dotfiles and filters by type, a missing folder opens its parent, no header gives 403; adding a folder without a path is 400, a missing receive folder is 400, sending a text file, a missing file or a relative path queues nothing); the JS syntax check; screenshots of the sheet on the demo page, picking two FLACs from a folder. Not checked: a protected folder (Full Disk Access) on this Mac; Linux. |
| A6 | **"Mac" → "computer"** in the UI, on the Companion and the phone; the phone learns the computer's OS | done | f4486ce | Every user-facing "Mac" now says "computer": on the Companion page "this computer" (HTML, page scripts, server messages, the MCP tool descriptions), on the phone "your computer" / "the computer" (~150 strings: Settings → Companion & Sync, errors, snackbars, notifications, the RPC settings and offload texts). "Mac Companion" became "Mai An Companion"; the Mac laptop icons became a plain computer icon. Done by a script over string literals only, then read line by line and corrected by hand where a sentence was split across literals. The sidebar reads "Companion for macOS" (or Linux) from the state's `os_name`. **The phone learns the OS** from the ping it already makes: `device` was a fixed "macOS"; it is now the OS layer's name ("macOS", "Linux"). No new field and no protocol bump; a Companion that predates this sends "macOS", which is right. The phone keeps it as `discoveredServer['os']` (`SyncManager.computerOs`) and shows it: "Connected · Studio, Linux (192.168.1.7)". **Decided:** one plain word, "computer", everywhere, rather than "Mac" on a Mac and "computer" elsewhere: it reads the same for every user and keeps the strings constant. Code names (`macName`, `send_to_mac`, `mac_player`, the `mac` state key) and comments stay; the USB accessory description is now "Mai An Companion". Left for stage C (Linux packaging): the ffmpeg hint still says `brew install ffmpeg`. Checked: `dart analyze` and `flutter analyze` clean; Mac 223, phone 1289 (+6 skipped; the tests that matched the old words now match the new; the fake Companion's ping sends `device` as a real one does); the Devices page in the demo. Not checked on the Pixel. |
| A7 | **CI**: `mai_an_core` and `mai_an_mac` tests on Linux and macOS | done | d830df0 | `.github/workflows/tests.yml`, the repository's first workflow: on every push, pull request, or by hand, four jobs (core and Companion × `ubuntu-latest` and `macos-latest`), each `dart pub get`, `dart analyze --fatal-infos`, `dart test`. ffmpeg is installed on both (apt, brew) so the cover, offload and conversion tests run instead of skipping; Linux also gets `libsqlite3-dev`, since the Companion opens the system's SQLite (`source: system`). Node, for the page's syntax check, is already on both runners. The remote-link test stays skipped (it needs the Rust library and `MAIAN_P2P_TEST=1`). Read-only token, one run per branch at a time, 20-minute cap. **Decided:** the phone app is not built in CI (it needs the Android toolchain and is tested here before each release); Windows is out. Checked: the YAML parses; `dart analyze --fatal-infos` clean for both packages; core 265 and Mac 223 pass on this Mac; the tests' Mac-looking paths are plain strings, not files. **Not checked: it has never run** — nothing is pushed. The first push of `server/5.0` runs it, and the Linux jobs are the first time this code meets Linux (SQLite through the system library is the likeliest surprise). |

## Stage B breakdown

Steps are numbered B.1… so they don't clash with stage B2 (the page from
another device). Nothing here can be built or run on this Mac: `dart build
cli` has no target-OS option and there is no Docker or Linux linker for Rust,
so the Linux bundle is built by CI on Linux runners and every step says what
was and wasn't run.

| Step | What | Status | Commit | Checked / decided |
|---|---|---|---|---|
| B.1 | **Headless serve**: `--headless` (and on its own on Linux with no display): no browser, no desktop notifications, no login-item switch on the page; the start-up text says how to open the page (an SSH tunnel until B2); logs fit journald | done | efbdbfd | `maian serve --headless`, and headless on its own when `HostOs.hasDesktop` is false (Linux without `DISPLAY`/`WAYLAND_DISPLAY`). Headless: no browser, no desktop notifications (a test's or `--no-notify`'s notifier still decides), and the start-up text gives the SSH tunnel to reach the page. The state carries `headless`, `file_manager` and `install` (the install command per tool for this system: `brew install …` on a Mac, `sudo apt install …` with Debian's package names on Linux), and the page uses them: "Show in Finder" becomes "Show in folder" off a Mac and leaves the ⋯ menus on a server (devices, transfers, updates ×2), "Open folder" and the Notifications row hide, every ffmpeg/chromaprint hint and server message uses the system's install command, and the theme line no longer names macOS. Log lines drop their own time under systemd (`INVOCATION_ID`), since the journal stamps them. **Decided:** the login switch stays on a server, relabelled "Start with the computer": on Linux it already writes a systemd user unit, which is what a server wants (B.4 adds linger so it starts without a login). Checked: analyze clean; Mac 225 pass (+2: headless notify/state, install hints); a `--headless` run here prints the tunnel text, opens no browser, and its state reads `headless: true`. Not checked on Linux. |
| B.2 | **Native libraries by OS**: `libmaian_p2p.so` and the distro's `libusb-1.0.so.0`, looked for next to the binary and in the bundle's `lib/`; `maian_p2p/build.sh --linux`; a udev rule for the phone's USB IDs | done | d00ca68 | `HostOs.sharedLib` names a library per system (`.dylib`, `.so`) and `HostOs.libusbPaths` lists where libusb may be: on Linux the bundle's `lib/`, next to the binary, Debian/Ubuntu's triplet folders (x86_64, aarch64, armhf), Fedora's `lib64`, `/usr/lib`, `/usr/local/lib`, then the bare `libusb-1.0.so.0` for the loader; on a Mac the same list as before. The remote link looks for `libmaian_p2p` next to the binary, in `lib/`, and in the repo's build. `maian_p2p/build.sh --linux` builds the `.so` and refuses to run off Linux. `mai_an_mac/tool/linux/70-maian-phone.rules` opens the phone makers' USB vendors to the desktop user (`uaccess`) and to the `plugdev` group (a server's service user); a test keeps it in step with the vendor list in `usb_host.dart`. **Decided:** no cross-compiling: the `.so` files are built on CI's Linux runners (x86_64 and arm64) in B.6; the udev rule covers the known vendors only, so an unknown maker's phone that shows an ADB interface still needs USB debugging's own rule on Linux. Checked: analyze clean; Mac 227 pass (+2); on this Mac libusb is still found at Homebrew's path and the p2p candidates are unchanged apart from the new `lib/` entry; `build.sh --linux` here says it needs Linux. **Not checked:** loading either library on Linux, and the udev rule on a real system. |
| B.3 | **The Linux bundle**: `tool/make_linux.sh` → `Mai-An-Companion-<v>-linux-<arch>.tar.gz` (+ `.sha256`): the binary, the p2p library, the unit, the udev rule, licences | done | 267f030 | `mai_an_mac/tool/make_linux.sh`, run on Linux, builds `Mai-An-Companion-<v>-linux-<x64\|arm64>.tar.gz` and its `.sha256`: one folder `mai-an-companion/` with `bin/maian`, `lib/` (SQLite and `libmaian_p2p.so`), `share/70-maian-phone.rules`, `VERSION` and the licences. It compiles from a neutral copy as `make_app.sh --release` does, refuses a bundle that names `$HOME`, and checks that `bin/maian --version` reports the version it is named for. The bundled libraries move to `bin/../lib`, where `dart build cli` points the binary (B.2's paths follow). New commands: `maian version` (`--version`) and `maian service on\|off\|status`, the page's start-with-the-computer switch from a shell, for install.sh. The core names the assets (`companionLinuxName`, `linuxArch`, `Release.companionLinux`). **Decided:** on Linux the Companion ships the sqlite3 package's own SQLite instead of the system's: with `source: system` the binary asks the loader for `libsqlite3.so`, which Debian and Ubuntu provide only in `libsqlite3-dev`. `pubspec.yaml` now picks the source per OS (`macos: system`, `default: sqlite3`), which needed sqlite3 3.9 (upgraded from 3.5.2, with hooks 2.2.0 and record_use 1.1.1); CI's Linux jobs no longer install `libsqlite3-dev`. The systemd unit is not in the archive: `maian service on` writes it, pointing at the installed binary, as the page's switch already does. Checked: analyze clean for both packages; Mac 227 and core releases tests pass; a Mac `dart build cli` is still one binary on macOS's SQLite; `maian version` and `maian service` run here; `bash -n` on the script, which says it needs Linux. **Not checked:** the script has never run (Linux only); B.6 runs it on CI. |
| B.4 | **`install.sh` on Linux**: download, check the SHA-256, install for this user, a systemd user unit, lingering so it runs without a login, the udev rule (asks for sudo), ffmpeg check | done | 48cb633 | The same `mai_an_mac/install.sh` (one link to give people) branches on `uname`. On Linux it downloads the `linux-<x64\|arm64>` archive and its `.sha256`, refuses a mismatch, stops a running copy (the service, then the page's quit), puts the folder in `~/.local/share/mai-an-companion` and links `~/.local/bin/maian`; checks ffmpeg and libusb and offers `apt`/`dnf` for what is missing; offers the udev rule and the `plugdev` group; then `maian service on`, restarts the service, and turns on lingering (without sudo where systemd allows it, else asks). It ends with the page's address, the SSH tunnel, and where the log is (`journalctl --user -u maian`). Without a systemd user session (a container) it says how to start `maian serve --headless`. `--uninstall` turns the service off and removes the folder and link, keeping the data and saying how to remove the udev rule. **Decided:** sudo only for packages, the udev rule and lingering, each asked first; with no terminal (piped to a script) every question is no. Checked: `bash -n`; the asset pattern picks the archive and not its `.sha256` from sample release JSON. **Not checked:** the script has never run on Linux, and was not run here (on a Mac it would really install). |
| B.5 | **Self-update on Linux**: the page's Update swaps the installed bundle and systemd starts the new one | done | 3a0dcdf | `SelfUpdate` knows the Linux bundle: `bundleOf` finds `…/mai-an-companion/bin/maian`; the asset is `companionLinux(arch)` for this processor (`Abi.current()`; none for others, and the page says so); it unpacks with `tar`, checks the folder's `VERSION`, and hands off to `linuxSwapScript`. The script waits for the old process to end, sets the folder aside as `.old` (put back if the swap fails), moves the new one in, and starts it again: `systemctl --user start maian.service` when it ran as the service (systemd's `INVOCATION_ID`), else `maian serve --headless` in the background. The `.old` folder is removed when the new Companion starts. **Decided:** under systemd the script runs in its own transient unit (`systemd-run --user`), because stopping the service ends every process in it, the script included; the unit keeps `Restart=on-failure`, so the page's Quit still stops it. Checked: analyze clean; Mac 234 pass (+7: bundle path, per-processor offer, the unit handed over, no unit when started by hand, the script parses, the real script swapping a folder and starting a stand-in `maian`, the `.old` clean-up). Existing tests pin `linux: false`, so CI's Linux runners test the Mac path too. **Not checked:** `systemd-run` and the restart on a real Linux system. |
| B.6 | **CI builds the Linux bundles** (x64, arm64) on every push, as artifacts; RELEASING.md says how they join a release | done | c711676 | `.github/workflows/linux-bundle.yml`: on every push (and by hand), `tool/make_linux.sh` on `ubuntu-22.04` (x64) and `ubuntu-22.04-arm` (arm64), with Dart stable, Rust stable and a cargo cache; then a smoke test (start `bin/maian serve --headless`, read `/api/state`, expect `"headless":true`, quit); the archive and its `.sha256` kept as artifacts for 14 days. Read-only token; it publishes nothing. RELEASING.md: Linux is built by CI, how to download the artifacts of the released commit, and the two Linux assets join the release's list. **Decided:** build on Ubuntu 22.04 (glibc 2.35), so the bundle runs on Debian 12, Ubuntu 22.04 and newer; arm64 on GitHub's own arm runner, no cross-compiling. Checked: the YAML parses. **Not checked: it has never run** (nothing is pushed); the first push of `server/5.0` is the first real build of the Rust library, the SQLite hook and the bundle on Linux. |
| B.7 | **Docker image**: a Dockerfile from the bundle, ffmpeg and SQLite in, `/data` and `/music` volumes, host networking for discovery; a compose example | done | (this commit) | `mai_an_mac/docker/`: a `Dockerfile` (Debian 12 slim, ffmpeg, libusb, curl for the health check; the unpacked bundle in `/opt/mai-an-companion`; its own user, uid 1000; `MAIAN_HOME=/data`; `/data` and `/music` volumes; `maian serve --headless --receive-dir /music`), a `compose.yaml` (host networking, the two volumes, the USB bus as a commented-out option) and a short README. `MAIAN_CONTAINER` in the image makes the page leave out what a container can't do: its own update (Updates says to rebuild the image) and the start-with-the-computer row. The `linux-bundle` workflow builds the image from each bundle, starts it with host networking and expects `"container":true` from its page; nothing is pushed to a registry. **Decided:** SQLite comes with the bundle (B.3), so the image needs no SQLite package; host networking because discovery is UDP broadcast, which bridged networks and Docker Desktop on a Mac don't pass; no published image for now, as it would be one more thing to release. Checked: analyze clean; Mac 235 pass (+1: a container checks but never installs); the workflow YAML parses. **Not checked:** no Docker here; the image is first built on CI. |

## Open questions

- **Q1. Test machines.** The Linux server (what hardware?), plus a Linux VM or
  container on the Mac until it arrives.
- **Q2. Soulseek on the server** (stage G): still phone-only unless reopened.
- **Q3. Smaller copies through a relay** against "downloads keep the original
  file" (PLAN_4.6 Q6). Streaming makes this sharper: lossless through a
  throttled relay may stutter.
- **Q4. One account from two places.** Qobuz or Deezer may sign out one
  device, or flag the account, when the server and the phone use the same
  login at once (not checked).
- **Q5. PLAN_4.6** becomes stages E and F here, with no 4.6 release.
