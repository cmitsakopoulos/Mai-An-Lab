# 5.3: three sync modes, one way to move songs

Written 2026-12-21. Branch: `ios/5.3`. Status: all stages built.
H0–H3 committed 2026-12-22, H4 (`LOG_5.3_FIXES.md`, "One way in: Keep")
and H5 (same log, "Clean up after Keep") built 2026-12-22. Device test
pending.

## Why

We keep getting stuck because there are too many ways to do the same
thing:

- **Too many ways to store:** Local, Hybrid and Streamed, plus a Custom
  state, a keep-mode picker, Keep files here as, and household layouts.
  They overlap, and a tap on one could change another.
- **About eight ways to move a song:**
  1. the keep queue (`requestSongs` → the Mac's transfers → the phone
     downloads);
  2. keeping from the stream cache;
  3. Download on a grey song;
  4. Send to the Mac;
  5. the Mac's background copies from phones;
  6. `play.send` (the phone uploads a whole file so the Mac can play it);
  7. the Mac streaming from the phone;
  8. the phone streaming from the Mac.

  Each one has its own timeouts, cost questions and ways to fail. Remote
  breaks because each of them has to work over the relay separately.
- **Two sets of controls** in Now playing while you play on a computer.

The goal: **one choice per device, one way to move, one set of
controls.**

## The model after this

Each device (phone, Companion, server) has one setting, **Sync this
device**, with three choices:

| Choice | What this device holds | Today's equivalent |
| --- | --- | --- |
| **Mirror** | Every song in the library, as the original file. | Local, Keep files here as Original |
| **Mirror at lower res** | Every song, converted smaller. One quality choice under it: CD (FLAC 16/44.1), High, AAC 256 (default) or AAC 192. | Local, Keep files here as a smaller format |
| **Independent** | The songs added here and the songs marked *Keep on this device*, as originals. Every other song is grey and streams. | Hybrid (and Streamed, which is Hybrid with no marks) |

- **The user decides, on every device.** Nothing is forced by role.
- **Turning on server mode asks.** The Mac's role switch, and the first
  run of a headless server, show the three choices before the server
  starts. Mirror is listed first, because a server usually holds
  everything, but the user picks.
- **New installs** start as Independent on phones and ask on computers
  (the Companion's first run already has a set-up flow).
- **Whether a song streams, and over mobile data, is decided by *Stream
  songs* alone**, in both directions: the phone streams over mobile data,
  and serves a computer over it, only when Stream songs says Always. A
  relay alone never asks. (Decided 2026-12-21; the serving half is built,
  see H0.)
- **Background copies wait for Wi-Fi or the cable.** Filling a Mirror, or
  bringing marked songs, never runs on mobile data, whatever Stream songs
  says. A Mirror on mobile data could mean tens of gigabytes. A marked
  song still plays at once by streaming, under the Stream songs rule, and
  is kept from the stream cache once it is whole (that is not a second
  download). (Q3, refined 2026-12-21 once Mirror was in the plan.)
- **Every file moves the same way:** the device that wants a song pulls it
  by ranges from the best device that has it. Streaming already does this:
  resume, route choice, smaller copies over slow links, and logging
  through `StreamWatch`.
- **Lower res conversion** follows the 5.2 C7 rules that exist today: the
  sender converts when it has ffmpeg (Companion, server); otherwise the
  original comes and the receiver converts if it can.

## Stays as it is

- Catalogue sync (one library everywhere).
- Streaming in both directions: phone ← Mac over `/api/v1/file`, and Mac ←
  phone over `file.range`.
- The stream cache, AAC 256 lite copies and the stream logs.
- The settings Stream songs, Stream from first, On slow connections, and
  Free up space.

## Stages

Each stage is small, gets tested on its own, and ends with a build for the
Pixel.

### H0: stop Stream songs from resetting (done)

- A preset is now only what is kept. Tapping Hybrid no longer puts an
  Always back to Wi-Fi only, and the Custom state is gone.
- There is now one settings object per file (`Prefs`). Before this, the
  sync side and the player saved `flet_prefs.json` at the same time, and
  the later save dropped the other one's key. The lost value only showed
  after Android restarted the app.
- The phone serving a computer (`file.range`) follows its own Stream
  songs: on mobile data, unless Always, the first part answers
  `{refused, message}` and the Mac stops at once with those words (no
  retries). A relay alone no longer asks. Found in the café test:
  "Cherish the Day" on the Mac stopped at a cost question on the phone.
  `play.send` keeps the old question until H4 removes it.
- Tests: `queue_store_test.dart`, `sync_hub_test.dart`,
  `file_range_test.dart`, Mac `playback_test.dart`.

### H1: one set of controls in Now playing (done)

- Built 2026-12-21: `ComputerCard` is gone; `PlayingOnLine` under the
  title opens Plays on (`openPlaysOn`). The Mac player had no duplicate.
  Tests: `computer_remote_test.dart`, `now_playing_layout_test.dart`.

- Remove `ComputerCard`. The main controls already drive the computer, and
  Plays on already offers "This phone".
- Under the title, show one line: "Playing on Studio Mac", or "Reconnecting
  to Studio Mac". Tapping it opens Plays on.
- Mac: check its player for the same duplicate while it controls the phone.
- Done when: playing on the Mac shows one set of controls, and everything
  the card did can still be done.

### H2: Sync this device (built)

- Built 2026-12-21:
  - Phone: `SyncChoice` + `KeepHere.choice` / effective `format`,
    `CompanionSyncManager.setSyncChoice`, "Sync this phone" in
    `sync_hub.dart`; `library_preset.dart` deleted. Kept songs come as
    originals except under Mirror at lower res (`currentDeviceFormat`).
  - Mac setting the phone's choice: `companion.sync`,
    `companion.sync_lower` and `companion.stream_songs` in the phone's
    settings manifest (`settings_rpc.dart`). The phone asks nothing when
    the choice changes, so neither does the Mac.
  - Companion: `LibraryLayout.choice` / `setChoice` / `store` /
    `chosenIn`, `/api/layout {choice, format}`, "Sync this computer" in
    Settings (Household page), first-run step `sync`.
  - Server: the role switch asks first (`serverPrompt`). A server whose
    choice was never made shows only that question on its control page;
    `maian serve --sync C [--sync-quality Q]` answers it, and a server
    started from a terminal asks there (Enter = Mirror). Docker README
    says how.
  - Household layouts: there were none left in the UI; the `KeepMode`
    comment in `layout.dart` now describes the choices.
  - Tests: `keep_here_test`, `sync_hub_test`, `settings_rpc_test`,
    `song_request_live_test`, `ios_format_conversion_test`; Mac
    `device_format_sync_test`, `first_run_test`, `peers_test`,
    `server_test`.

- **Phone** (Settings → Sync & Remote): one section, "Sync this phone",
  with the three choices; the quality picker shows only under Mirror at
  lower res. Below it: Stream songs, Free up space (it never removes kept
  or mirrored songs), and how many songs are held here.
- **Companion** (Settings): the same section for itself. Mac parity: the
  Mac may also set a paired phone's choice, with the same confirmations.
- **Server:** the role switch and the headless first run ask (see the
  model). The server's page shows its choice and can change it.
- **Removed:** Local, Hybrid and Streamed; Custom; the keep-mode picker;
  Keep files here as (folded into Mirror at lower res); the household
  layouts (`layout.dart` household modes, the Mac's Household page modes).
- **Storage under it** stays as today: `KeepMode.all` plus the device's
  keep format for both Mirrors, `KeepMode.picked` for Independent
  (`KeepMode.own` folds into it). The format is synced through the device
  record, as now.
- **Moving existing installs over** (nothing is deleted):
  - all + Original → Mirror;
  - all + a smaller format → Mirror at lower res, same format;
  - picked or own → Independent. Files already kept stay where they are,
    in the format they have.
  - Household layouts → each device gets the choice its layout gave it.
- Changing Mirror → Independent never deletes: songs already here stay
  until Free up space removes those not marked.
- Done when: no screen mentions Local, Hybrid, Streamed, Custom or layouts,
  turning on server mode asks, and no song is deleted by the change.

### H3: one fill loop on the stream path (built 2026-12-22)

What was built:

- **Core** (`mai_an_core/lib/src/fill.dart`, new): `fillWanted` (missing
  songs first, then *better*: a song held here only as kept copies, in
  the device's kept area, clearly below the goal = min(keep format, best
  copy elsewhere)), `planFill` (best connected holder; that holder's
  converted copy when the keep format would make it smaller and it can
  convert), `keptAbove`, `convertedCopy`, `mayDropReplaced`. New error
  `StreamNotNow` (holder out of reach: quiet, next round);
  `StreamRefused` now extends it. `cachedCopy` picks the best whole copy.
- **Mac:** `MacPlayback.fillSong` pulls by ranges (marked `bg`), waits
  while the player waits on a piece, keeps a converted variant directly.
  `PeerFetch` streams through it; refusals wait a minute quietly; NotNow
  re-queues quietly. `LibraryLayout.fill` asks `fillWanted` and drops a
  replaced kept file after the better one lands (`Locations.dropReplaced`).
  `askPhone` / `library.send_to_mac` push gone. Kept area = the receive
  folder when it is a folder of its own, else no quality replacements.
  A computer without ffmpeg answers 409 to `as=`; the Mac remembers it
  (`_noConvert`) and takes the original, converting it here.
- **Phone:** `SongStreamer.fill` (cache first, else stream whole in the
  background behind any song playing from a stream, then keep; converted
  variants kept with the format's facts). `fillKeep` rewritten on it: one
  song at a time, 50 a round, only when `heavy(automatic)` says go (Wi-Fi,
  the cable, or the setting says always), NotNow songs retried next call,
  failures once per session; a replaced kept copy is deleted under
  `mayDropReplaced`. `file.range` refuses `bg` requests on mobile data
  whatever Stream songs says (`refuseFill`). iOS keeps no quality
  replacements (folder grants), and its background copies from paired
  phones (PR #3) stay.
- **Quality:** upgrades are automatic (a 128 kbps kept copy is replaced
  once a better copy is reachable); downgrades never are. `keptAbove`
  counts kept copies above the format, for Convert copies to offer.
  A lossless kept copy is only deleted when the new one is clearly above
  it, so a song never loses its lossless copy here.
- **Metadata on transfer: not embedded.** Originals move byte-identical:
  the hash is the file's identity (last-copy rule, multi-source ranges,
  resume, cache checks), and the catalogue syncs and is the truth.
  Devices that want tags in their files already have the per-location
  `write_tags` option with stale rewriting (`written_rev`/`meta_rev`).
  Converted copies carry the source's tags and cover (`-map_metadata 0`)
  but not catalogue edits newer than the file; writing catalogue tags at
  conversion time is a cheap follow-up (those bytes are new anyway).
- Tests: core `fill_test.dart`; Mac `fill_fetch_test.dart`,
  `playback_test.dart` (fill), `peers_test.dart`; phone
  `stream_fill_test.dart`, `file_range_test.dart` (bg),
  `song_request_live_test.dart` (fill against the real Mac, Original and
  High).

Plan as written:

- One loop per device: wanted = (Mirror: every song; Independent: the
  marked songs) minus what is here. Each song is pulled by ranges from the
  best holder into the stream cache, then moved into the library, converted
  if the device is Mirror at lower res. Moving it uses the existing
  keep-from-cache code.
- It runs only on Wi-Fi or the cable. Its pulls are marked as background,
  so the phone refuses them on mobile data even when Stream songs says
  Always (the on-demand rule stays for songs played).
- This replaces:
  - the phone's `fillKeep` through `requestSongs` and the transfer queue;
  - the Mac's `LibraryLayout.fill`, `askPhone` (`library.send_to_mac`)
    push, and its background copies from phones.
- Done when: marking a song, or choosing a Mirror, on the phone and on the
  Mac fills at home and away on Wi-Fi, waits on mobile data, and
  `companion.log` shows each song as a stream.

### H4: fold the other movers in

- **Download** on a grey song becomes *Keep on this phone*: one button,
  which marks the song and pulls it (now, if on Wi-Fi or the cable, else
  when one comes; it plays by streaming meanwhile).
- **Send to the Mac** becomes *Keep on (computer)*: it marks the song
  there, and that computer pulls it. A computer set to Mirror needs no
  button.
- **`play.send` goes.** The Mac streams a phone song by ranges, as it
  already can.
- Before removing `requestSongs` and the pending-transfers download, check
  what still uses them: Soulseek downloads delivered from the host, and
  offload.
- Done when: every file that moves between devices shows in the stream
  log.
- Built: Keep on this phone (`keepSongs`), Keep on (computer)
  (`POST /api/v1/library/keep`, ping `keeps`), fill progress card,
  `play.send` deleted, Mac Download/Get it here folded into Keep. Left on
  the transfer queue on purpose: the Mac's Send to phone / Choose files
  (any file, not only catalogue songs) and Soulseek deliveries.

### H5: clean up

- Delete the dead code, tests and settings keys, including the Mac's
  `needsConfirm` handling for `file.range` once no phone sends it.
- Update `HANDOFF_REMOTE_STREAMING.md`, `PLAN_5.3_REMOTE.md` and the 5.3.0
  release notes.
- Android and Mac only. Leave the iOS code in place: it follows the same
  Dart changes.
- Built: the phone's `sendTracks` worker and RPC `library.send_to_mac`,
  the Mac's `/api/v1/songs/request` and `get_here`, and the Mac's
  `needsConfirm` chain for `file.range` are gone. No settings keys were
  left over. The 5.3.0 release notes are the `CHANGELOG.md` [Unreleased]
  section (Added: Keep; Removed: the old ways).

## Decided (2026-12-21)

- **Q1:** no presets. Each device picks Mirror, Mirror at lower res or
  Independent.
- **Q2:** the user decides on the server too, and turning on server mode
  shows the three choices.
- **Q3:** songs played follow Stream songs alone. Background copies
  (Mirror fills, marked songs) wait for Wi-Fi or the cable.
- **Q4:** remote device test now, on the current build.

## Not in this plan

These are left out on purpose, to stop the plan from growing:

- new relay or network work;
- keep rules per playlist or album;
- a new transfer screen;
- per-device choices for formats other than the four device formats.
