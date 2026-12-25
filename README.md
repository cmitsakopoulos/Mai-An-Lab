# Mai An

A music player for Android that learns how your library *sounds*. It
analyses every track on the phone and builds playlists and stations from
acoustic similarity. It can download from Soulseek, and has
an AI assistant, Jarvis, that knows your music. A companion app for the Mac
pairs with it over Wi-Fi or a USB cable.

![Mai An Companion for the Mac, showing what's playing on the phone](docs/images/mac-overview.png)

> [!NOTE]
> I'm a bioinformatician by training, not a professional software engineer.
> This is a passion project; advice and contributions are welcome.

## What's new in 3.0

Mai An has been rewritten from scratch in Dart and Flutter, replacing the
Python app. It starts faster, scrolls smoothly, and runs on more phones.

- **Mai An Companion for the Mac**, with a page for your phone's library,
  playlists, transfers, health and now playing.
- **A USB cable link** to the Mac that works without USB debugging, for
  networks that keep devices apart.
- **Soulseek**, built in as a full client, behind a mandatory VPN.
- **A 10-band equaliser**, and **Punch** (experimental).
- **Smart playlists**, seed walks and M3U import and export.

## Features

**Library and playlists.** Browse by song, album, artist or genre, with play
counts that only count real listens. Playlists can be smart (rules) or seed
walks (start from a track and follow the sound). M3U import and export is
included.

**The acoustic network.** Every track is analysed on the phone, or by the Mac
for speed. The analysis measures tempo, key, energy and timbre. Your library
becomes a map of how it sounds. **Auto-play** and **stations** keep playing
similar music from your own collection once your queue runs out.

**Search and downloads.** Each search covers your library and, when you pick
it, Soulseek. You choose the quality for each download, and downloads arrive
tagged, with artwork.

**Soulseek.** This is optional, and it is careful by design:
- **VPN only.** Mai An won't connect without a VPN that carries all your
  traffic. If the VPN drops, Soulseek drops at the same moment.
- **Offline by default.** Nothing connects until you start a session, and
  it logs out once your downloads finish.
- **Always visible.** A notification and a banner stay up for every second
  it's online.

Soulseek runs in a small separate app, the Soulseek engine, which you
install alongside Mai An. As the network's rules require, you share a folder
back. Chat, rooms and the wishlist are all in Mai An.

**Jarvis.** An assistant for your library, by text or voice. It can play
music by name, mood or sound, save the queue as a playlist, look things up
online, and set artists' genres and countries. It uses your own
Google Gemini key, or a local model through Ollama or LM Studio.

**Missing details fill themselves in.** Off until you switch it on. Years,
genres, track numbers, covers and artist pictures come from MusicBrainz,
Deezer and iTunes, only where something is missing and the match is sure, with
Undo. What isn't sure is listed for you to decide. Or edit everything by hand,
in Settings → Metadata and from a song's menu.

**Audio.**
- **The 10-band equaliser** needs Android 9 or later; older phones get the
  stock equaliser.
- **Punch** is **experimental**: a band-split transient shaper that makes
  drums hit harder. It's off by default, and its sound and controls may
  change.

**Mai An Companion (Mac).** It analyses music for the phone with ffmpeg and
sends tracks both ways. It edits playlists, controls playback, keeps a backup
of the phone's state, and offers app updates. The phone finds it on Wi-Fi or
on a phone hotspot, or over a USB cable without developer options.
[More about the companion →](mai_an_mac/README.md)

## Install

### iPhone and iPad developer preview

The Flutter project includes an iOS target for local music playback, playlists,
acoustic analysis, EQ and Punch. The optional Rust framework adds remote
Companion pairing. Build the preview from source with Xcode for iOS 17 or
later. See the [iOS build and test instructions](mai_an_flutter/README.md#ios).

### Android phone

1. Download `Mai-An-<version>-android-arm64.apk` from the
   [latest release](https://github.com/cmitsakopoulos/Mai-An-Lab/releases/latest).
   Open it on the phone and allow your browser or file manager to install
   apps when asked.
2. Open Mai An. A short set-up asks for your music folder and access to
   it, offers to pair a Mac, and to turn on notifications. Every step can
   be skipped.
3. Soulseek is optional. The set-up offers to install it in one tap: Mai An
   downloads the Soulseek engine for you and checks it. Skipped it? Install
   it later from **Search** or **Settings → Account → Soulseek**.

That one APK is all you download. If GitHub can't be reached, the engine
comes from your paired Mac instead.

You need Android 7.0 or later on a 64-bit ARM phone. The Soulseek engine
needs Android 10 or later. Mai An isn't on Google Play, because Play doesn't
allow its all-files access.

**Updates** don't need the Mac. Once a day the app asks GitHub for the
newest release and offers it in **Settings → Updates**; nothing downloads
until you tap Update. The Soulseek engine updates along with it. Each
download is checked against the release's checksum and must be signed with
the same key as the installed app. Updates install over the top and keep
your data. The daily check can be turned off; Check now always works.

### Mac (Mai An Companion)

Paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/mai_an_mac/install.sh | bash
```

It downloads the latest release, checks its checksum, and installs **Mai An
Companion** to `~/Applications`. It offers to install ffmpeg, then opens the
app. The Companion then updates itself: **Settings → This Mac → Companion
updates** checks GitHub daily and offers **Update & restart**. Running the
same line again also updates it.

- You need an Apple-silicon Mac (M1 or later) on macOS 11 or later.
- The app isn't signed with an Apple Developer ID. If you download the zip
  from the Releases page instead, macOS blocks the first open: go to
  **System Settings → Privacy & Security → Open Anyway**.
- All of the source is here to read.

The Companion opens on a short set-up too: add your music folder, then pair
your phone with the PIN or QR code it shows. Later, pair from the phone's
**Hub → Devices & Sync**.

### Moving to a new phone

Android backup is off on purpose, because your settings hold passwords and
tokens. To move, use **Settings → Advanced → Export State** on the old
phone, then import the file on the new one. It carries your library,
playlists, play counts, settings and pairing. If you use the Mac companion,
it keeps a copy too.

## Documentation

The technical side is all written down: how each part is built, the design
decisions, and the plans they came from. Start at
**[docs/README.md](docs/README.md)**. What changed in each release is in
[CHANGELOG.md](CHANGELOG.md).

| Part | Folder |
|---|---|
| The Android app (Flutter) | [`mai_an_flutter/`](mai_an_flutter/) |
| Mai An Companion for the Mac (Dart) | [`mai_an_mac/`](mai_an_mac/) |
| The Soulseek engine (C#, .NET for Android) | [`soulseek_engine/`](soulseek_engine/) |

## Qobuz and Deezer: removed

Versions up to 5.2.2 could search and download from Qobuz and Deezer with your
own subscription. **That feature is deprecated and has been removed from
every app** (Android, Mac Companion, server), starting with the release after
5.2.2. It used private APIs those services don't offer to other apps, and
their terms don't allow that, even for subscribers. The code is gone, not
hidden. On first start after the update, Qobuz and Deezer logins are deleted
from the device and from the household's shared logins.

Releases before that are still on GitHub as history, but they are no longer
supported, and we ask you not to use their Qobuz or Deezer features. New
releases, covers, artist pictures and missing details can still come from
Deezer's free public API, which needs no account.

## History

Before 3.0, Mai-An Lab was a Python app built with
[Flet](https://flet.dev). Its code and releases (`v.1.0.0` to `v.2.0.0`) are
on the [`flet`](../../tree/flet) branch.

## License

GPL-3.0; see [LICENSE](LICENSE). The Soulseek engine is GPL-3.0 with
Soulseek.NET's Additional Terms ([soulseek_engine/LICENSE](soulseek_engine/LICENSE)).
Third-party notices are in [THIRD_PARTY.md](mai_an_flutter/docs/THIRD_PARTY.md).

Mai An isn't affiliated with Deezer, Soulseek or Soulseek.NET. Use it
within the terms of the services it talks to and the law where you live.
