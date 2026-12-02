# Plan: the computer as your music home

Status: agreed direction, 2026-12-03, after 3.2.0. Nothing is built yet.
The decisions are listed first; the work follows in four stages, each one a
release that stands on its own.

The goal: sitting at the computer gives you everything the phone gives you —
browse, play, discover, curate, tune the sound — and in time the computer
becomes a self-hosted home for the library ("Spotify at home"), for one
person and their devices, open source.

## Decisions

1. **Any location can be the master library.** The phone's storage, a folder
   on the Mac, or an external drive. The user picks it. Other locations hold
   *copies*, and a copy may be a different file: FLAC on the Mac, M4A on the
   phone. Not every device has to hold every track. The library shows where
   each track lives and in what format, and can be sorted and filtered by it.
2. **No accounts.** It is self-hosted: one person, their computer, their
   phones. Pairing stays the only gate.
3. **You choose where playback happens:** the phone or the computer. Which
   file plays is decided by where the sound comes out (see stage 3).
4. **3.2.0 first** (released 2026-12-03), then this plan.

## Where we start (3.2.0)

- The phone owns everything: files, `library.db`, analysis, playback, DSP.
  Every table is keyed by **file path** (`tracks.path`, `play_counts`,
  `playback_history`, `playlist_tracks`, `track_neighbors`, features).
- The Mac keeps a mirror in `companion.db` (`tracks`, `playlists`, `plays`)
  fed by the phone's change log, and controls the phone over RPC (link
  protocol 2). It already runs DSP analysis for the phone, converts with
  ffmpeg, stores backups and receives files ("Pull to Mac").
- The Companion UI is a web page served by `maian` (Dart) on
  `localhost:8946` only. Twelve pages in three sidebar groups.
- The phone's library code is nearly plain Dart: of `lib/data` and
  `lib/stations`, only five files import Flutter, for `debugPrint` and one
  `compute`. It can be shared with the Mac rather than rewritten.
- The DSP chain (10-band EQ, Dynamism, Punch) runs inside the phone's player
  (patched `just_audio`). Nothing plays audio on the Mac except search
  previews in the browser.

## Stage 1 — Companion redesign (3.3.0, no data-model change)

Fixes what feels wrong today, on the current model, so it ships soon.

### 1a. Foundations

- One page anatomy for every page: title row (title, one-line purpose,
  primary action), a sticky toolbar when the page has filters, then sections
  with real headers (title, short description, right-side actions). Empty,
  loading and offline states from one component.
- A short design note (`mai_an_mac/DESIGN.md`): spacing scale, type sizes,
  card and section rules, when to use a sheet, a modal or a toast. New pages
  follow it; reviews check it.
- Sidebar regrouped around what you do, with **Devices** as a place:

  | Group | Pages |
  |---|---|
  | Listen | Home, Library, Search, Playlists, Stations, Jarvis |
  | Shape | Sound (Audio & DSP), Metadata, Listening (stats, new) |
  | Devices | Devices (phone health + updates + this Mac), Transfers |
  | — | Settings (pinned at the bottom) |

  "Devices" shows one card per device: the phone today, then this Mac and
  each drive in stage 2. Updates become part of the phone's card.

### 1b. Settings

Today: a Mac tab and a Phone tab, the phone's eight manifest sections
rendered in code order, search filters rows by label only.

- **One Settings page, one left rail**, grouped by intent across both
  devices: Playback & Sound · Library & Files · Downloads & Sources ·
  Discovery & Metadata · Jarvis · Sync & Remote · This Mac · Phone system
  (Android-only, collapsed) · Advanced (config.toml, database, caches).
- Each row carries a **device badge** (Phone, Mac) instead of separate tabs.
- **Sticky section headers** with scroll-spy in the rail, so you always know
  where you are.
- **Row-level search** over title, help text, section and keywords, with
  matches highlighted and grouped under their section header. Filters:
  "changed from default", "this device only".
- **Deep links** (`#settings/<key>`), so other pages can say "change this
  here" and land on the row, highlighted.
- Phone side: the manifest gains `group`, `keywords`, `default` and
  `advanced` per field. The same keyword index serves the phone's own
  settings search, which today finds pages but not rows (the open "row-level
  search" step in `mai_an_flutter/docs/SETTINGS_REDESIGN.md`).

### 1c. Home (replaces Overview)

- **Now playing** hero with large artwork, queue preview and where it plays.
- **New from your artists**: the phone's release sync
  (`search.landing` → `newReleases`, `search.refresh_releases`), as a cover
  grid with "download" and "seen".
- **Your playlists** as artwork mosaics, as on the phone.
- **Recently added** and **Recently played** shelves.
- A **Listening** teaser (this week's time, top artist) linking to the
  stats page.
- Device status shrinks to one line ("Pixel 8 · USB · 81% · 12 GB free");
  problem reports and warnings move to Devices, with a badge.

### 1d. Listening (stats, new page)

From `playback_history` (events, `listened_s`, `seed_path`) — the Mac
already mirrors plays in `companion.db` — and `health_samples`:

- Time listened per day/week; top artists, albums, tracks and genres for
  7 d / 30 d / 90 d / all.
- Completed vs skipped, and what you chose vs what Auto-Play/radio chose.
- Library growth and quality mix (formats, bitrates, lossless share).
- New RPC `stats.summary {range}` for anything the mirror lacks.

### 1e. Artwork everywhere

Home, Playlists, Library and the player need covers. The Mac caches album
art by album key, fetched once through RPC blob handles, with a size cap and
eviction. Playlists get generated four-cover mosaics (or a chosen cover).

**Done when:** each page follows the anatomy; Settings search finds any
row on either device; Home and Listening show real data on the Pixel; the
live RPC check (`mai_an_mac/tool/live_rpc_check.py`) covers the new methods.

## Stage 2 — One library, many locations (4.0.0)

A major version: the database schema changes and the link protocol's
minimum rises.

### 2a. Shared core

Extract `mai_an_core`, a plain Dart package used by the phone and `maian`:
schema and migrations, the repository, tag reading, the scanner's matching
rules, stations and the graph build. `debugPrint`/`compute` become small
injected hooks. After this, the Mac can hold a real library, not a mirror.

### 2b. Tracks, copies and locations

- **Location:** somewhere files live — the phone's storage, a Mac folder, an
  external drive (recognised by volume UUID; shown offline when unplugged).
- **Track:** the recording, with a stable id. Metadata, play history, play
  counts, playlists, features and the station graph hang off the track id,
  not a path. A migration turns today's paths into tracks.
- **Copy:** one file of a track in one location: path, format, bitrate,
  size, modified time. A track has one or more copies.
- **Matching** two files as the same track: MusicBrainz recording id when
  both have one; otherwise normalised artist + album + title + track number
  with duration within 2 s. Uncertain matches go to a review list in
  Metadata, never merged silently.

### 2c. The master

- Settings → Library & Files → **Master library**: the phone, a folder on
  this Mac, or a drive. Default stays the phone, so 3.x users see no change.
- The master holds the full-quality files and the catalogue of record.
  On a drive, the catalogue lives on the drive itself (`.maian/library.db`),
  so the library travels with it to another computer.
- Changing the master is a guided move: copy the catalogue, verify counts
  and history, then switch. Undo is possible until the old one is cleared.

### 2d. Copies elsewhere

Per non-master location, a **copy rule**:

- **What:** everything / chosen playlists, albums and artists / nothing.
- **Format:** original, or converted (AAC 256 or Opus 160, done on the Mac
  with ffmpeg, which already converts for the phone today).
- **Space budget:** a cap; the least-played copies go first.
- **Inbox:** files that arrive on a non-master device (the phone's
  downloads, Soulseek) are offered to the master: copy up, keep only here,
  or discard.

Edits made anywhere apply to the track and reach every copy; tags are
written into copies on the next sync.

### 2e. Where is it, in the UI

- A **Where** column in Library: one badge per location, with the format
  (`Mac · FLAC`, `Pixel · M4A`), greyed when that location is offline.
- Filters: only on the master, missing from the phone, lossless only,
  converted copies; sort by best quality available.
- Bulk actions: "Make available on the phone (M4A)", "Copy to drive",
  "Remove the phone's copy" (the master copy stays).

**Done when:** a library with its master on the Mac and an M4A subset on the
Pixel keeps play history, playlists and edits in step both ways, survives a
drive being unplugged, and a master switch round-trips without loss.

## Stage 3 — Play anywhere (4.x)

- **Output picker**, as in Spotify Connect: "Playing on Pixel 8 / This Mac".
  Hand the queue and position over between them.
- **Which file plays** is decided by the output:
  1. a copy in a location that device can read directly (best quality first);
  2. otherwise streamed from the master over the link (LAN, USB or remote),
     converted when the connection is metered, with the existing data-cost
     notice;
  3. otherwise the track is greyed out with the reason ("only on the drive,
     which is unplugged").
  This answers the split-library question: the output says where the sound
  comes out, and the catalogue says which copy feeds it.
- **The Mac player** runs in the browser page with Web Audio: the 10-band EQ
  as biquad filters, Dynamism and Punch ported to an AudioWorklet from the
  phone's processors, so a track sounds the same on both. Any browser on the
  home network can play the same way, which is the base of stage 4. A native
  player inside `maian` (playing on with the page closed) only if the
  browser proves limiting.
- **The phone streams from the master** when a track has no copy on it,
  with the resumable transfers from 3.1.

**Done when:** a track that exists only as FLAC on the Mac plays on the
phone (streamed), an M4A-only track plays on the Mac, and Sound settings
sound the same on both outputs.

## Stage 4 — Home server (5.0.0)

- **The Companion beyond localhost:** the web UI served to the home network
  and over the remote link, gated by pairing (a paired browser, like a paired
  phone). Still one owner, no accounts.
- **Headless `maian`** on Linux: a Docker image for a NAS or a Raspberry Pi,
  with the master library on its disks.
- **OpenSubsonic API** (one user) so existing clients — iOS, desktop, car —
  can play from it.

## Still to decide

- Converted format for phone copies: AAC 256 (plays everywhere) or Opus 160
  (smaller, as good).
- Whether converted copies carry the full tags and artwork, or the app
  supplies them from the catalogue.
- Where the station graph is built when the master is on the Mac: on the
  Mac (fast, always on) and shipped to the phone, or on each device.
- Whether stage 1d's stats should also count plays from Subsonic clients
  (stage 4).

## How each stage is checked

As in [RELEASING.md](RELEASING.md): tests on both sides, the live RPC check
against the Pixel, then a hands-on pass of the new screens on the Pixel and
the Mac before the merge. Stages 2 and 3 add a fixture library spread across
a Mac folder, a disk image standing in for a drive, and the phone.
