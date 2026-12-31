# Mai An Companion for the Mac

The Mac half of Mai An. It pairs with the phone and analyses audio for it with
ffmpeg. It moves tracks both ways, edits the phone's playlists, and controls
playback. It also hands the phone new builds of the app. Pure Dart, with no
Flutter, Xcode or Python needed. It runs in the background, and its page opens
in your browser at `http://localhost:8946`.

![The home page, with a phone connected (demo library)](../docs/images/companion-home.png)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/mai_an_mac/install.sh | bash
```

You need an Apple-silicon Mac (M1 or later) on macOS 11 or later. The
[script](install.sh) is short; read it first if you like. It:

1. downloads the latest release and checks its SHA-256;
2. puts **Mai An Companion** in `~/Applications`;
3. offers to install ffmpeg with Homebrew;
4. opens the app.

Run it again to update. `bash install.sh --uninstall` removes the app and
keeps your data. `--help` lists the options.

The app isn't signed with an Apple Developer ID. Installed this way, macOS
opens it without asking. If you download the zip from the
[Releases](https://github.com/cmitsakopoulos/Mai-An-Lab/releases) page in a
browser instead, unzip it and move the app to Applications. Then on first
open, go to **System Settings → Privacy & Security → Open Anyway**. All of
the source is in this repository.

On first run macOS asks twice: once to accept incoming connections (the
phone talks to port 8945), and once for local network access (discovery).
Allow both.

**ffmpeg** (`brew install ffmpeg`) is needed to analyse audio for the phone
and to convert tracks to AAC. Everything else works without it, and the page
tells you when it's missing.

## The page

| Page | What's on it |
|---|---|
| **Overview** | The phone and how it's connected, what's moving, what needs a look, problem reports from the phone. |
| **Library** | The phone's tracks, searchable, with recently and most played. Play, queue or add any track to a playlist. |
| **Playlists** | Rename, recolour, sort and reorder, add and remove tracks, add ten more like the last song, and make new playlists, including ones that fill themselves. Edits made while the phone is away are applied when it next connects. |
| **Transfers** | Tracks going to and from the phone, with live progress. Drop files on the page to send them. |
| **Phone health** | Battery, storage, memory and library charts, plus connection history. |
| **Updates** | Offer a new phone app (and Soulseek engine) build. Advanced settings can build it from a Flutter project. |
| **Settings** | Pairing, where received tracks go, and each background service. |

Keys 1–7 switch pages. While the phone is connected, a **Now playing** bar
and panel show what's playing and what's up next. They can play, skip,
shuffle, repeat and queue.

![The Library page](../docs/images/mac-library.png)

## How the phone connects

On the phone, go to **Hub → Devices & Sync**. Pairing takes a 4-digit PIN, once
per new device: your other devices then let it in by themselves. After that the
phone finds the Mac by itself, in this order:

- **Wi-Fi.** The Mac broadcasts a beacon every 2 s on UDP 54545. On a phone
  hotspot it sends the beacon straight to the phone, because Android may drop
  broadcasts. It also advertises itself over Bonjour as `_maian._tcp`
  (`dns-sd` on a Mac, Avahi on Linux when installed), which is how an iPhone
  finds it: iOS doesn't deliver broadcasts to apps.
- **USB cable.** For networks that keep devices apart, such as public or
  managed Wi-Fi. The companion puts the phone into **Android Open Accessory**
  mode, the protocol wired Android Auto uses, so **USB debugging isn't
  needed**. The first time, Android asks to open Mai An: tick *Always*. While
  the cable link is up, the phone's file-transfer (MTP) mode is unavailable.
  Turning the USB tile off gives the phone back.
- **`adb reverse tcp:8945 tcp:8945`** still works, for developers.

## Where things are kept

| Path | What |
|---|---|
| `~/Library/Application Support/MaiAn/` | `companion.db` (pairing, the phone's library and playlists, health, transfer and update history, the analysis cache), problem reports, state backups the phone uploaded, the outbox and the build on offer. Set `MAIAN_HOME` to move it. |
| `~/Music/MaiAn/` | Tracks sent from the phone (changeable in Settings). |
| `~/Library/Logs/MaiAn/companion.log` | The log. |

## Background services

**Settings → Background** turns each service off, and the setting is
remembered:

- the phone connection;
- discovery;
- the USB cable;
- analysis for the phone (the phone stops its run when it's off);
- keeping the computer awake during jobs (a server: all the time on mains
  power);
- the build-folder watcher;
- stopping Gradle after builds, which frees 1–2 GB.

The page's refresh timer only runs while the page is open.

## A computer as the server

**Settings → This computer is**, or `maian server on|off`, makes a Mac or a Linux
computer the household's server. Nothing plays there; it does everything else
the other devices ask for: it keeps and streams the music, converts, analyses
and downloads. While it is the server, Mai An starts with the computer, comes
back after a crash, and keeps the computer awake on mains power. A song
someone is playing goes before analysis, conversions and file checks.

Soulseek works there as on any computer: the VPN has to be on, and Mai An
checks it before every login. A Linux computer without a desktop is always
the server.

A new server needs no terminal after it is installed. On the phone, **Hub →
Devices & Sync → Find it nearby** lists it. Type its PIN, then choose what it
keeps and which disk its music goes on. The installer prints the PIN, and
`maian pin` shows it again.

Its music can be on an external drive. Mai An then keeps an Opus 192 copy of
each song on the computer's own disk (about 90 MB an hour), so songs start at once
and play while the drive sleeps or is unplugged. Songs that arrive meanwhile wait
there for the drive. **Settings → Devices & Sync → Quick copies** shows how far it
is, and turns it off. The drive has to be opened when the computer starts, not when
someone logs in: give it a line in `/etc/fstab`, with `nofail`.

Five wrong PINs in a row pause pairing, for a minute at first and longer each
time. `maian pin --new`, or New PIN on the page, opens it again at once.

## Phone app updates

The **Updates** page offers a build to the phone. You can drop an APK on the
page, run `maian publish app.apk`, or let it watch a Flutter project's
`build/app/outputs/flutter-apk/`. It never offers an older versionCode. The
Soulseek engine has its own slot beside the app.

On its next check, the phone asks you to update. It then downloads the
build, checks the SHA-256 and hands it to Android's installer. When both
the app and the engine are new, the engine installs first. The engine can't
update while Soulseek is online.

Android only installs a build signed with the same key as the installed app.
The Mac reads each APK's signing certificate and refuses an engine signed
with a different key from the app; the phone checks the same before it
downloads anything.

## Command line

The app is a wrapper around `maian`:

```sh
maian [serve]              # what the app runs: pair, analyse, move files; opens the page
maian send A.flac B.flac   # queue files for the phone (--quality original|aac_256k|aac_vbr_max)
maian publish app.apk      # offer a phone app or Soulseek engine build
maian status
maian server on|off        # make this computer the always-on server, or a Companion
maian pin                  # the PIN a new device types
maian pin --new            # another PIN; ends a pause after wrong ones
maian quit                 # stop it, also one that hangs (maian stop is the same)
maian mcp                  # MCP over stdio for Claude or another client (Settings → Other apps)
maian --help               # every option (ports, --no-usb, --pin, --home, …)
```

## Other apps (MCP)

Settings → Other apps lets an MCP client on this Mac (Claude Desktop,
Claude Code, …) use the library: search songs, read one with its files,
plays and history, edit or suggest metadata, find duplicates and gaps, and
read listening stats. It's off until you turn it on, and the card shows the
line to paste into each client. A change to one song this Mac holds applies
at once and can be undone from the song's page; changes to several songs,
or to songs the phone holds, wait for you in To review. Clients connect
through `maian mcp` (stdio) or `POST http://127.0.0.1:8946/mcp` with the key
in `mcp.key`; nothing is reachable from other machines.

## Backups

Settings → Library & Files → Backup copies this Mac's library (songs,
files, edits and their history, plays, suggestions), its settings and
pairing, and the phone's newest state backup into one folder per backup,
on any folder or drive you choose: by hand, or daily or weekly while Mai An
runs. Music files aren't copied. A backup holds the pairing key, so keep the
folder private. Restore… checks the backup and puts it back the next time
Mai An starts; the databases it replaces are kept in `state_backups/`.

## Looking songs up

**Fill in missing details** (Library → Metadata) looks up what songs, albums
and artists lack on MusicBrainz, Deezer and iTunes. It is off until you switch
it on, fills only gaps, and only where sources agree; everything it found is
listed with Undo. Song, artist and album names and lengths are sent.

By hand, a song's page links out to MusicBrainz, Discogs and a lyrics search,
and can fetch its lyrics from LRCLIB. That sends its title, artist, album and
length, and only when you ask.

## Building it

```sh
dart test
tool/make_app.sh --install     # build "Mai An Companion.app" for this Mac into ~/Applications
tool/make_app.sh --release     # build/Mai-An-Companion-<version>-macOS-arm64.zip + .sha256
dart run tool/demo.dart        # the page with made-up data, no phone needed
```

To build you need the Dart SDK (3.11 or later) and `brew install libusb`.
`make_app.sh` bundles libusb (LGPL-2.1, whose licence ships in the app).
The Mac and Linux builds compile `tool/vpn/maian_vpn.c` with the builder’s C
compiler and ship `maian-vpn` beside `maian`. The guard uses this executable
for VPN-bound DNS, download sockets and network change notifications. Linux
also uses `ip` from iproute2 to read the host’s route tables.

- `--release` leaves out this machine's folders. It compiles from a neutral
  path, because Dart keeps source paths for stack traces, and it refuses to
  package anything that still contains your home folder.
- `tool/shot.js` takes screenshots of the page. `tool/make_icon.dart` draws
  the icon.

### Code

| File | What it does |
|---|---|
| `cli/maian.dart` | The commands and options. |
| `src/server.dart` | The phone-facing HTTP server (port 8945) and the Companion protocol. |
| `src/ui_server.dart`, `src/ui_page.dart`, `src/ui_style.dart`, `src/ui_script.dart` | The page (port 8946). |
| `src/beacon.dart`, `src/bonjour.dart`, `src/net.dart` | Discovery. |
| `src/usb_host.dart`, `src/usb_link.dart`, `src/aoa_mux.dart` | The USB cable link. It does the AOA handshake and bulk pipe on libusb, and carries the phone's TCP connections to this server on 127.0.0.1. The phone's half is `mai_an_flutter/android/…/UsbLink.kt`. |
| `src/live_link.dart` | Now playing and remote control. |
| `src/library_link.dart`, `src/transfers.dart` | The phone's library and playlists, and file transfers. |
| `src/features.dart`, `src/ffmpeg.dart`, `src/shared.dart` | Analysis. `shared.dart` re-exports the phone app's pure-Dart DSP, so the Mac and the phone compute identical features. |
| `src/updates.dart`, `src/apk.dart`, `src/builder.dart` | Offering builds, reading APK certificates, building the phone app. |
| `src/store.dart`, `src/home.dart` | `companion.db` and the data folder. |

The phone side of the protocol is tested against a real `maian serve` by
`flutter test test/mac_companion_interop_test.dart` in `mai_an_flutter`.

To include the remote-link and release-APK checks in a Mac test run, build
the native library with `../maian_p2p/build.sh --mac` and supply the
`iroh-relay` 1.5.0 executable built with its `server` feature. From `mai_an_mac`, run

```sh
MAIAN_P2P_TEST=1 MAIAN_RELAY_BIN=/path/to/iroh-relay MAIAN_TEST_APK=/path/to/release.apk dart test
```
