# Mai An

A music player for the files you own. It analyses how each track sounds, plays
on from there, and keeps one library in step across your phone, your computers
and an optional home server.

**[Project page](https://cmitsakopoulos.github.io/projects/mai-an/)** ·
[Screenshots](https://cmitsakopoulos.github.io/projects/mai-an/docs/screenshots/) ·
[Download](https://github.com/cmitsakopoulos/Mai-An-Lab/releases/latest) ·
[Changelog](CHANGELOG.md)

![Mai An Companion: the home page, with a phone connected (demo library)](docs/images/companion-home.png)

## Features

- **One library on every device.** Songs, playlists, edits and play counts sync
  between your devices. A song stored on another device can be streamed or
  downloaded, at home or away.
- **It knows how your music sounds.** Tempo, key, energy and timbre are measured
  on your own devices. Auto-Play and stations use them to keep similar music
  playing from your collection.
- **Playlists.** Made by hand, by rules, or by following the sound from one
  song. M3U import and export.
- **Sound.** A 10-band equaliser, and Punch, an experimental effect that makes
  drums hit harder.
- **Tidy details.** Timed lyrics, an editor for songs, albums and artists, and
  an optional lookup that fills in missing details. It can be undone.
- **Friends.** Message other households, share playlists, and see what friends
  are playing. Your audio files stay on your own devices.
- **Jarvis.** An optional assistant for your library, using your own Google
  Gemini key or a local model through Ollama or LM Studio.
- **Soulseek.** An optional client for searching, downloading and sharing. It
  connects only through a VPN, is offline by default, and always shows when it
  is online.

## Install

| Device | Needs | Status |
|---|---|---|
| Android | Android 7.0 or later, 64-bit ARM (Soulseek: Android 10) | Stable |
| Mac | Apple silicon, macOS 11 or later | Stable |
| Linux | x86-64 or arm64, with systemd | Stable |
| iPhone and iPad | iOS 17 or later | Preview |

The phone app works on its own. The Companion, for Mac and Linux, is optional.

### Android

Download `Mai-An-<version>-android-arm64.apk` from the
[latest release](https://github.com/cmitsakopoulos/Mai-An-Lab/releases/latest)
and open it on the phone. A short set-up does the rest, and can install the
Soulseek engine if you want it. Mai An isn't on Google Play, which doesn't allow
the file access it needs.

### Mac and Linux

```sh
curl -fsSL https://raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/mai_an_mac/install.sh | bash
```

The [script](mai_an_mac/install.sh) checks the download, installs the Companion
and offers to add ffmpeg, which analysis and conversion need. To pair a phone,
enter the PIN the Companion shows. To make the computer an always-on server, see
the [Companion guide](mai_an_mac/README.md#a-computer-as-the-server); there is
also a [Docker set-up](mai_an_mac/docker/README.md).

The Mac app isn't signed with an Apple Developer ID. The command above avoids
the warning; if you download the zip instead, allow it under **System Settings →
Privacy & Security → Open Anyway**.

### iPhone and iPad (preview)

Install the preview with SideStore, AltStore or Sideloadly by following the
[sideloading guide](docs/IOS_SIDELOADING.md). Read the notes of the build you
install: in build 88, avoid running Soulseek on the iPhone itself, because its
connection may stay open after you stop it or the VPN drops.

### Updates and moving phones

The Android app and the Companion check GitHub once a day and install nothing
until you say so. To move to a new phone, use **Settings → Advanced → Export
State**, then import the file on the new one.

## Documentation

The [project page](https://cmitsakopoulos.github.io/projects/mai-an/) has a tour
and searchable docs. For developers, [docs/README.md](docs/README.md) lists the
technical notes, and each part has its own guide:

| Part | Folder |
|---|---|
| Phone app (Flutter) | [`mai_an_flutter/`](mai_an_flutter/) |
| Companion and server (Dart) | [`mai_an_mac/`](mai_an_mac/) |
| Shared library core (Dart) | [`mai_an_core/`](mai_an_core/) |
| Device-to-device link (Rust) | [`maian_p2p/`](maian_p2p/) |
| Soulseek engine (C#) | [`soulseek_engine/`](soulseek_engine/) |

Mai An is a passion project by
[Chris Mitsakopoulos](https://cmitsakopoulos.github.io/), a bioinformatician by
training, with iPhone work by Raul Duran de Alba. Advice, issues and pull
requests are welcome.

## Licence

GPL-3.0; see [LICENSE](LICENSE). The Soulseek engine is a modified version of
Soulseek.NET, under GPL-3.0 with its
[Additional Terms](soulseek_engine/LICENSE). Other sources are listed in
[THIRD_PARTY.md](mai_an_flutter/docs/THIRD_PARTY.md).

Mai An isn't affiliated with Soulseek, Soulseek.NET or Deezer. Follow the law
where you live and the terms of the services you use. Qobuz and Deezer downloads
were removed after 5.2.2, and older releases are no longer supported. The
original Python app is kept under the
[`flet-final`](https://github.com/cmitsakopoulos/Mai-An-Lab/tree/flet-final) tag.
