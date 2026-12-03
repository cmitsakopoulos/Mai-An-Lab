# Plan: the Companion on Linux and Windows

> **Status (2026-12-03):** investigation only. Nothing is built. This was
> postponed and will be picked up in a later session. The **Open decisions**
> section must be answered before Phase 1 or Phase 2 starts.
>
> The plan was written against `master` at `16a0353` (4.1.0). Line numbers
> below refer to that commit. Check them again before relying on them.

## Summary

The Companion (`mai_an_mac`) is ~16k lines of pure Dart. The phone link
(HTTP and UDP), SQLite, iroh P2P and ffmpeg are all portable. The parts tied
to macOS sit in about ten places. Most of them already do nothing off macOS
instead of crashing (`if (!Platform.isMacOS) return …`).

- **Linux:** a straightforward port. It also overlaps heavily with Stage 4 in
  [HOME_SERVER_PLAN.md](HOME_SERVER_PLAN.md): headless `maian` and Docker for
  a NAS or Raspberry Pi.
- **Windows:** feasible. The difficult parts are outside the code:
  - the USB cable link (Android Open Accessory, "AOA") under Windows' driver
    model;
  - the firewall and network profiles;
  - SmartScreen and code signing;
  - how the app runs in the background;
  - file-system rules (reserved names, locked files, long paths).

**Recommendations:**

- Linux first, as the always-on server and Docker target.
- Windows as a desktop companion that starts at logon, **without the USB
  link** at first.
- A Windows *service* is not recommended (see Evidence §E).

## What is tied to macOS today (code inventory)

There are 13 `Platform.is…` checks across `mai_an_mac/src` and
`mai_an_core/lib`.

| Concern | Where (at 16a0353) | macOS today | Linux | Windows |
|---|---|---|---|---|
| Data folder | [home.dart:29-40](../mai_an_mac/src/home.dart#L29-L40) | `~/Library/Application Support/MaiAn` (`$MAIAN_HOME` overrides) | `$XDG_DATA_HOME/maian` (default `~/.local/share/maian`) | `%LOCALAPPDATA%\MaiAn`. Today the code falls back to `USERPROFILE`. |
| File and folder pickers | [mac.dart:9-62](../mai_an_mac/src/mac.dart#L9-L62); 8 calls elsewhere in src | `osascript choose file/folder` | zenity or kdialog | PowerShell or the Win32 `IFileOpenDialog` |
| Start at login | [mac.dart:68+](../mai_an_mac/src/mac.dart#L68) | LaunchAgent `lab.maian.companion` | systemd `--user` unit | Scheduled task at logon, or the `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` registry key |
| Stay awake | [server.dart:654, 916-927](../mai_an_mac/src/server.dart#L916) | `caffeinate -i -w <pid>` | `systemd-inhibit` | `SetThreadExecutionState` (kernel32), called directly from Dart. No extra process needed. |
| Default route | [net.dart:28](../mai_an_mac/src/net.dart#L28) | `/sbin/route -n get default` | `ip -j route` (JSON) | `GetAdaptersAddresses` called from Dart, or `Get-NetRoute` |
| Interfaces, netmask, broadcast | [net.dart:54](../mai_an_mac/src/net.dart#L54) | parses `/sbin/ifconfig` | `ip -j addr` | same as the route. dart:io's fallback (assumes /24) already exists. |
| Cover resizing | [server.dart:1223-1240](../mai_an_mac/src/server.dart#L1223) | `/usr/bin/sips -Z 320` | **use ffmpeg on every OS**. It's already required, so `sips` can go. | same |
| Drive identity | [locations.dart:439](../mai_an_mac/src/locations.dart#L439) | `diskutil info -plist` → VolumeUUID | `findmnt` / `lsblk -o UUID` | volume GUID (`GetVolumeNameForVolumeMountPointW`) or the volume serial number |
| Reveal a file, open a page | [ui_server.dart:1350](../mai_an_mac/src/ui_server.dart#L1350) | `open` | `xdg-open` | `explorer.exe /select,<path>`, `start` |
| Notification | [server.dart:2391](../mai_an_mac/src/server.dart#L2391) | `osascript display notification` | `notify-send` | Windows notifications need an app ID (AppUserModelID). Skip at first. |
| Computer name | [cli/maian.dart:144](../mai_an_mac/cli/maian.dart#L144) | `scutil --get ComputerName` | hostname | `%COMPUTERNAME%` / `Platform.localHostname` |
| ffmpeg / fpcalc lookup | [ffmpeg.dart:29-33](../mai_an_mac/src/ffmpeg.dart#L29) | PATH, then Homebrew's folders | PATH (apt/dnf) | PATH. Install with `winget install Gyan.FFmpeg`, or bundle an LGPL build. |
| SQLite | [pubspec.yaml](../mai_an_mac/pubspec.yaml) `hooks.user_defines.sqlite3.source: system` | macOS's `/usr/lib/libsqlite3.dylib` (has FTS5) | system or bundled | **bundled**. See Evidence §B. |
| P2P library | [p2p_host.dart:56, 133](../mai_an_mac/src/p2p_host.dart#L56); `P2pLib.macName` | `libmaian_p2p.dylib` | `libmaian_p2p.so` | `maian_p2p.dll` |
| P2P build | [maian_p2p/build.sh](../maian_p2p/build.sh) | `--mac`, `--android` | add `--linux` (x64, arm64) | build on a Windows runner (or `cargo-xwin`) |
| USB cable link (AOA) | [usb_host.dart:27-34](../mai_an_mac/src/usb_host.dart#L27), [usb_link.dart:77](../mai_an_mac/src/usb_link.dart#L77) | libusb through dart:ffi (bundled or Homebrew) | libusb plus a udev rule | **hard**. See Evidence §A. |
| UDP beacon | [beacon.dart:51-73](../mai_an_mac/src/beacon.dart#L51) | `reusePort: true` | same | `reusePort` is unsupported; the code already falls back to `false` |
| APK builder | [builder.dart:181-400](../mai_an_mac/src/builder.dart#L181) | `$SHELL -lic env -0`, `pgrep -P` | works | hide it. It's a developer feature. |
| MCP key permissions | [mcp.dart:835](../mai_an_mac/src/mcp.dart#L835) | `chmod 600` | same | already skipped. `%LOCALAPPDATA%` is private to the user by default. |
| Signals | [cli/maian.dart:266-268](../mai_an_mac/cli/maian.dart#L266) | SIGINT, SIGTERM | same | SIGINT only (already handled). The page's Quit button works. |
| Packaging | [tool/make_app.sh](../mai_an_mac/tool/make_app.sh), [install.sh](../mai_an_mac/install.sh) | `.app` zip + `curl \| bash` | tarball + `install.sh`, then Docker | zip + `install.ps1` (`irm … \| iex`) |

Other code findings:

- **Path building:** about 110 places build paths with `'$dir/$name'`. The
  worst files are backup.dart (23), home.dart (17), updates.dart (10),
  server.dart (10) and builder.dart (7). No file uses `package:path`.
  - Windows accepts `/` in most API calls, so plain file access mostly
    works.
  - Code that **splits, compares or prefix-checks** paths breaks. That
    includes the checks that keep received files inside their folder (for
    example `_safeName` in [server.dart:2447](../mai_an_mac/src/server.dart#L2447)).
    This is **security-relevant**: audit those checks and move to
    `package:path` (`p.join`, `p.isWithin`, `p.canonicalize`).
- **File names:** `cleanFilename`
  ([mai_an_flutter/lib/downloads/file_names.dart:12-20](../mai_an_flutter/lib/downloads/file_names.dart#L12))
  already strips `\/*?:"<>|` and cuts names to 255 UTF-8 bytes. It does
  **not** handle:
  - Windows' reserved device names (`CON`, `PRN`, `AUX`, `NUL`, `COM1-9`,
    `LPT1-9`, with or without an extension);
  - names ending in a dot or space. An album "Vol." becomes a folder Windows
    silently renames to "Vol", so later lookups miss it.
- **Renames:** `renameSync` and `deleteSync` are used without retries. On
  Windows they fail while another process holds the file open: Defender
  scanning, a player, the indexer.
- **Process output:** parsing splits on `\n`. Windows tools print `\r\n`.
- **Wording:** "Mac" appears 138 times in the Companion's UI sources and 532
  times in `mai_an_flutter/lib`. Users see both. The text needs to say
  "computer", or name the OS the Companion reports.

## Plan

### Phase 0: groundwork on the Mac, no visible change

1. **`src/os/` layer:** one interface with `os_macos.dart`, `os_linux.dart`
   and `os_windows.dart`. It covers the data folder, start at login, stay
   awake, interfaces and route, drive ID, reveal and open, notifications and
   the computer name. All 13 `Platform.is…` checks move there.
2. **Web folder browser:** a folder and file browser inside the page, served
   by `maian`, replaces the osascript pickers. A native dialog can't help once
   the page is used from another device, which is the Stage 4 server case. So
   this does double duty: it ports the pickers and serves Stage 4.
3. **ffmpeg instead of `sips`** for covers, on every OS.
4. **`package:path`:** for every join. Audit every containment and prefix
   check, and add tests with `..`, absolute paths and mixed separators.
5. **File-name rules:** reserved names and trailing dots and spaces, in
   `cleanFilename`. That function is shared with the phone, so phone and
   computer stay identical.
6. **Retries:** around renames and deletes (short back-off on
   "used by another process").
7. **CI:** run the `mai_an_core` and `mai_an_mac` tests on GitHub Actions on
   `ubuntu-latest`, `windows-latest` and `macos-latest`. It's the cheapest
   way to find breakages without a Windows PC.
8. **Wording:** "Mac" → "computer", or the reported OS, on both sides.
   - The phone learns the Companion's OS from the existing hello / `can`
     exchange, as a new field with no protocol bump.
   - The install folder names and the app name "Mai An Companion" stay.

### Phase 1: Linux (desktop and headless)

- `os_linux.dart`:
  - XDG data folder, systemd `--user` unit, `systemd-inhibit`;
  - `ip -j addr` / `ip -j route`, `findmnt`/`lsblk`, `xdg-open`,
    `notify-send`.
- USB link: libusb from the distro, plus a udev rule shipped with the
  installer. It grants access (`TAG+="uaccess"`) to the Google accessory IDs
  `18d1:2d00` / `18d1:2d01` and to phones in MTP mode, so no root is needed.
- `maian_p2p/build.sh --linux`: x86_64 and aarch64 `.so`.
- Packaging: a tarball and an `install.sh` that is a Linux version of the
  Mac script.
- Headless mode with no browser to open: logs to stdout, settings from the
  page.
- Then a **Docker image** (linux/amd64, linux/arm64) leading into Stage 4.
- Building:
  - `dart compile exe` can cross-compile to Linux from the Mac. It's unclear
    whether `dart build cli` (needed for SQLite's build step) can, so plan
    on Linux CI runners (`ubuntu-24.04`, `ubuntu-24.04-arm`).

### Phase 2: Windows desktop, without the USB link

- `os_windows.dart`:
  - `%LOCALAPPDATA%\MaiAn`;
  - a scheduled task at logon (or the `Run` registry key);
  - `SetThreadExecutionState`, `GetAdaptersAddresses` and the volume GUID
    through `package:win32` / dart:ffi;
  - `explorer /select,`.
- **Firewall:**
  - `install.ps1` adds an inbound rule for `maian.exe` on **Private**
    networks (one admin prompt) covering TCP 8945 and UDP 54545.
  - The page detects when the active network is **Public** and explains how
    to switch it to Private.
  - The iroh link needs no inbound ports, so it is the fallback.
- **No console window:** `maian.exe` is a console program. Start it hidden
  (`powershell -WindowStyle Hidden`, `conhost --headless`, or a tiny GUI
  launcher). A tray icon can come later.
- SQLite: the bundled library on Windows. Confirm that the build-step
  settings can differ per OS (Evidence §B).
- `maian_p2p.dll` built on a Windows runner.
- Packaging: a zip and `install.ps1`.
  - Fetch with `irm … | iex`, check the SHA-256, offer
    `winget install Gyan.FFmpeg`, add the firewall rule and the autostart
    task.
  - Downloads made this way get no "downloaded from the internet" mark
    (Mark-of-the-Web), so SmartScreen doesn't block the program, much like
    the Mac's `curl | bash`. Verify this on a real machine.
- The USB tile shows "Not available on Windows yet" instead of
  "Install libusb".

### Phase 3: Windows extras, only if wanted

- USB/AOA through WinUSB. See Evidence §A for why this is costly.
- A tray icon (`Shell_NotifyIcon` through `package:win32`).
- Code signing (Evidence §D).

### How it's checked

As in [RELEASING.md](RELEASING.md):

- tests on all three OSes in CI;
- the live RPC check (`tool/live_rpc_check.py`) against the Pixel, with the
  Companion running on Linux and then on Windows;
- a hands-on pass over pairing, Wi-Fi discovery, transfers, playback, the
  remote link and backups on each OS.

## Open decisions (ask before starting)

1. **Test machine:** is there a Windows PC? If not, use Windows 11 ARM in
   UTM or Parallels on the Mac (Windows on Arm runs x64 programs through
   emulation), plus CI for real x64 builds.
2. **Server shape:** is "the always-on server is Linux / Docker, Windows is
   desktop only" acceptable? Windows users wanting a server can run the
   Docker image under WSL2.
3. **Code signing:** is there a budget, and where does the publisher live?
   Eligibility depends on country (Evidence §D).
4. **USB on Windows:** drop it, or accept a driver-install step (Evidence §A)?
5. **Release:** a separate release before 5.0, or folded into the 5.0 home
   server? Phase 0 and Phase 1 overlap heavily with Stage 4.
6. **Product name:** "Mai An Companion for the Mac" becomes simply
   "Mai An Companion"? The README and the phone's "Mac" wording change too.

## Evidence (web research, 2026-12-03)

### §A. USB / AOA on Windows

- On Windows, libusb can only open a device whose interface is bound to a
  generic driver (WinUSB, libusbK or libusb0). WinUSB is the recommended one.
  libusb's FAQ calls UsbDk support less mature, citing reported stability
  issues, and the Android tree builds Windows libusb with UsbDk turned off.
- A phone in MTP mode is owned by Windows' own MTP driver. With USB debugging
  off there is no second interface for WinUSB to take. So libusb can't send
  the AOA "start accessory" control requests until WinUSB is bound to the
  phone's own ID. That is a Zadig/libwdi install, needs admin, and breaks
  Explorer's MTP access for that phone.
- After the switch, the accessory-mode device (`18D1:2D00/2D01`) needs WinUSB
  bound too.
- Android devices *can* expose a Microsoft OS descriptor so that Windows
  loads `mtp.sys` on one interface and `winusb.sys` on another without a
  vendor driver. Whether a given phone in accessory mode does this is
  unverified.
- libwdi notes that Windows can silently roll a replaced driver back.
- scrcpy's OTG mode uses AOA too. Windows support came after Linux (a PR and
  unofficial builds), and its FAQ points to driver problems ("Could not find
  any USB device") fixed with Zadig. An "Access denied" issue was reported in
  the v1.22 era.
- Conclusion: the USB link on Windows needs a driver-install step and remains
  fragile. Defer it, since Wi-Fi and the iroh link cover the same cases.

### §B. SQLite through `package:sqlite3` 3.x

- By default the package **bundles** its own SQLite through Dart build hooks
  and prefers it to the OS copy. Prebuilt libraries for every platform are
  attached to the package's GitHub releases. Windows on x64, arm64 and x86 is
  supported.
- `source: system` with `name_windows: winsqlite3` would use Windows' own
  `winsqlite3.dll`. Whether that copy includes FTS5 (the catalogue needs it)
  is **unverified**, so use the bundled copy.
- **To check:** whether `hooks.user_defines` can set `source: system` for
  macOS only and leave the default elsewhere. If it can't, use the bundled
  copy on every OS, or set the option per build in `make_app.sh` and its
  equivalents.

### §C. Dart toolchain on Windows and Linux

- `dart compile exe --target-os=linux --target-arch=arm64|x64` cross-compiles
  from macOS. It downloads extra SDK files into `~/.dart`.
- A 2025 SDK commit says Linux ARM cross-compilation isn't supported *from*
  Windows. That conflicts with the docs table; it doesn't matter here.
- Nothing was found on `dart build cli` (which package:sqlite3's build step
  needs) cross-compiling. Assume CI runners for each OS.
- Long paths: Dart's `dart:io` handles absolute paths over 260 characters on
  Windows (SDK tests cover it). `Directory.current` and relative paths stay
  limited to 260 (`SetCurrentDirectoryW`). Windows' "enable long paths"
  setting (registry or Group Policy, Windows 10 1607+) may also be needed.
  **Use absolute paths everywhere.**

### §D. Code signing and SmartScreen

- Azure **Artifact Signing** (formerly Trusted Signing) costs about $9.99 a
  month. It's open to organisations in the US, Canada, the EU and the UK, but
  **individuals only in the US and Canada**. Q&A threads from 2026 confirm
  that individuals elsewhere (France, for example) can't apply. No date has
  been given for wider availability.
- Signing does **not** give instant SmartScreen trust. The warning stays
  until downloads build reputation.
- Microsoft's guidance: an OV certificate ($150–300 a year) for publishers
  outside those regions. Paying for EV ($400+ a year) only to avoid
  SmartScreen is "no longer justified".
- **SignPath Foundation:** free signing for open-source projects (check
  eligibility).
- Unsigned: "Windows protected your PC" → More info → Run anyway, unless the
  program arrives without Mark-of-the-Web (the PowerShell installer route).
- Separately, Defender sometimes flags new unsigned compiled binaries.
  Unverified for Dart programs; watch for it.

### §E. Running in the background

- **Scheduled task at logon:** runs in the user's session, so it can reach
  the user's Music folder, mapped drives and browser. A task that crashes
  stays down unless the trigger fires again, so `maian` needs its own
  watchdog, or the task's "restart on failure" setting.
- **Service wrappers** (NSSM, WinSW (MIT, XML config), Servy, AlwaysUp):
  these turn a console program into a monitored service. But services run
  without a logged-in user, under a service account (Session 0): no desktop,
  no browser launch, no user Music folder, no mapped drives. That's wrong
  for a desktop companion.
- `iroh-ssh` ships Windows service code (`src/service/windows.rs`) if a
  service is ever wanted for the P2P side alone.
- Conclusion: start at logon on Windows. Linux/systemd or Docker for
  always-on.

### §F. Firewall and network discovery

- On a network marked **Public**, Windows turns network discovery off and
  hides the computer from others. Inbound UDP broadcast (the beacon) and
  inbound TCP to 8945 are blocked unless a rule allows them on that profile.
- A program that starts listening triggers "allow this app through the
  firewall". If the user dismisses it, or the network is Public, the phone
  can't connect.
- The firewall can also block replies to multicast and broadcast.
- Fix: add an install-time rule on Private, explain the Public profile on the
  page, and fall back to the iroh link, which needs no inbound ports.

### §G. iroh on Windows

- iroh says it is compiled and tested on all common platforms, including
  Windows.
- `portmapper` (UPnP, PCP, NAT-PMP) and `netwatch` (watches interface and
  route changes) are iroh's own crates, now in `n0-computer/net-tools`. The
  portmapper feature is already turned on off Android in
  [maian_p2p/Cargo.toml](../maian_p2p/Cargo.toml).
- Not found: confirmation that a `cdylib` (`.dll`) build works on Windows.
  Low risk; verify on the first CI build.
- The `fast-apple-datapath` feature is Apple-only. Check that it has no
  effect on other targets.

## Sources

- libusb FAQ (Windows drivers): https://github.com/libusb/libusb/wiki/FAQ
- Android libusb tree (UsbDk turned off): https://android.googlesource.com/platform/external/libusb/+/ce171934d9c289b12b87c0539118f4c2bc0d745d
- Android, WinUSB and MS OS descriptors: https://fabiensanglard.net/android_windows_driver
- mtp-rs (WPD vs WinUSB on Windows): https://docs.rs/crate/mtp-rs/0.37.1
- scrcpy FAQ: https://github.com/Genymobile/scrcpy/blob/master/FAQ.md
- scrcpy OTG doc: https://github.com/Genymobile/scrcpy/blob/master/doc/otg.md
- scrcpy OTG on Windows PR: https://github.com/Genymobile/scrcpy/pull/3011
- Zadig / libwdi: https://github.com/pbatard/libwdi/wiki/Zadig
- sqlite3 build hook options: https://pub.dev/documentation/sqlite3/3.3.1/topics/hook-topic.html
- sqlite3 docs: https://pub.dev/documentation/sqlite3/3.9.2/
- Dart native-assets sqlite example: https://dart.googlesource.com/native/+/HEAD/pkgs/code_assets/example/sqlite_prebuilt/
- dart compile (cross-compilation): https://dart.dev/tools/dart-compile
- Dart long-path test: https://dart.googlesource.com/sdk/+/stable/tests/standalone/io/file_long_path_test.dart
- Windows MAX_PATH: https://learn.microsoft.com/en-us/windows/win32/fileio/maximum-file-path-limitation
- Microsoft code-signing options: https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/code-signing-options
- Trusted Signing outside US/Canada: https://learn.microsoft.com/en-us/answers/questions/2243504/trusted-signing-for-other-countries
- Trusted Signing individual identity issue: https://learn.microsoft.com/en-us/answers/questions/5810735/cant-create-a-new-trusted-signing-individual-ident
- Trusted Signing FAQ: https://learn.microsoft.com/azure/trusted-signing/faq
- Firewall and network profiles: https://support.microsoft.com/windows/windows-ec0844f7-aebd-0583-67fe-601ecf5d774f
- Firewall rule blocking UDP: https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/windows-fireware-rule-block-udp-communication
- Service wrappers compared (Servy's author, biased): https://dev.to/aelassas/servy-vs-nssm-vs-winsw-2k46
- Scheduled task vs service (AlwaysUp's maker, biased): https://coretechnologies.com/products/AlwaysUp/ScheduledTaskVsAlwaysUp.html
- WinSW: https://github.com/zycmartin/winsw
- iroh: https://github.com/n0-computer/iroh
- iroh-ssh Windows service: https://docs.rs/crate/iroh-ssh/0.2.12/source/src/service/windows.rs
- net-tools (portmapper, netwatch): https://github.com/lann/net-tools
