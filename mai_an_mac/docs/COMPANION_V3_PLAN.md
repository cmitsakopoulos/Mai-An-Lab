# Mai An Companion v3: live link, now playing, queue control

Status: steps 1 to 5 are built and tested. Steps 1 to 4 were checked on
the real phone (Pixel 8, 2026-12-01). Step 5 (UI cleanup) was checked in the
demo and on the installed Companion. Committed 2026-12-01 ("Mac Companion v2 + v3", with
v2; the search UI separately). Step 6 only if needed.
Open: the phone build with the background-reconnect fix (below) is offered
by the Companion but not yet installed on the phone.

Real-phone results (2026-12-01, Mai An in the foreground, over Wi-Fi):
- Playlist create, rename and delete from the Mac: applied in 0.3 s.
- Play, pause and seek from the mini-player: acked in under 0.02 s, the
  phone's frame back in 0.3–0.5 s. Now playing arrives with its cover.
- The link drops when the app is backgrounded while paused, stays up in the
  background while playing, and comes back 0.2 s after reopening the app.
- Queue: the 1,226-track queue arrives (201 rows sent). Play next, move and
  remove each acked in under 0.05 s, the drawer redrawn in 0.23–0.34 s. A
  stale edit is refused (409).
- Not tried on the device: a track dropped on the Mac (it would add a file
  to the phone). The real-Mac test covers it (< 1.5 s), and it uses the same
  poke path as the playlist edits. The automatic analysis had nothing to do:
  the phone's 1,226 tracks are all analysed.

Written 2026-12-01 as a handoff to a fresh agent. Read this, then
`COMPANION_V2_PLAN.md`. Together they are the design record for the Mac side.

## Where things stand (read first)

- **Committed on `flutter-port`** (2026-12-01): "Search: Library-style result rows…" is the search UI,
  "Mac Companion v2 + v3…" is Companion v2 and v3. Nothing pushed.
- **Commit only when the user asks.** Another Claude session edits this repo
  too, so stage only files you know are ours (`git add <paths>`, never `-A`).
  End commit messages with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **Confirmed on the real phone (Pixel 8, Android 17):**
  - The Mac offered the new APK on its own.
  - Health reports arrive: `~/Library/Application Support/MaiAn*/health_latest.json`.
  - The memory tile was fixed to "in use of".
  - Not yet tried on the device: playlist edits from the Mac. The phone has no
    playlists yet.
- **The user's decision:** the user gave Claude executive control of the Mac
  UI. The aim is easy, modern, website-like, and clean, with secondary actions
  tucked into menus. The user asked for a critical evaluation, and the outcome
  is this plan.

## Rules that don't change

- **The phone is the source of truth.** The Mac never opens a connection to the
  phone. Every link starts from the phone.
- **The Mac sends intents; the phone validates and applies them.** This is the
  model playlist ops already use. Remote control and queue edits follow it too.
- **Every phone→Mac endpoint needs the pairing token** (`authorization` header;
  see `_authorized` in `src/server.dart`).
- **The control page stays loopback-only** (`UiServer`): a localhost Host header
  is required, and POSTs must carry `x-maian: 1` and a same-origin check. It
  loads no network assets. Phone data goes into the page with `textContent`
  only.
- **The Mac program stays pure Dart** (dependencies: only `crypto` and `mime`).
- **Older phones and older Macs must keep working.** Gate every new feature on a
  capability flag in the ping reply (v2 used `library`). Fall back to the
  heartbeat.

## Why: latency

- The phone pings every 15 s in the foreground (`_heartbeatInterval`) and every
  60 s in the background (`_bgTransferPoll`).
- So a transfer or playlist edit queued on the Mac waits up to a minute.
- Remote control is impossible at that rate.

## Decisions taken (and why)

- **Do not sync the SQLite file between devices.** It was considered and
  rejected:
  - copying a live database with WAL risks corruption;
  - the schema would be locked across app versions;
  - the rows hold phone paths;
  - last-writer-wins drops edits.

  The v2 snapshot plus validated op queue is the right model. It only lacked
  speed.
- **A SQLite mirror on the Mac is deferred** (step 6). It would replace
  `library.json` only when the catalogue gets large. At 1,226 tracks JSON is
  fine. If it is done, use `package:sqlite3`, which loads macOS's system
  libsqlite3 over FFI, and keep it optional.
- **The live link is one WebSocket that the phone opens to the Mac.** Long-poll
  was considered. A WebSocket is chosen because now-playing needs to push
  phone→Mac and commands need to push Mac→phone. Both sides have it in
  `dart:io` (`WebSocketTransformer.upgrade` on the server, `WebSocket.connect`
  on the phone). No packages are needed.
- **Remote control is limited to when the link is up.** Android kills
  background sockets. The link lives while Mai An is in the foreground or
  playing (the audio service is a foreground service, so the process stays).
  Otherwise the 60 s poll remains. Controls on the Mac are hidden or disabled
  when there is no live link. They never queue up silently.

## Step 1: the live link (foundation)

### Mac (`src/server.dart`, plus a new `src/live_link.dart` if it grows)

- **Endpoint:** `GET /api/v1/live` upgrades to a WebSocket. Authorize **before**
  the upgrade: return 401 on a bad token. Allow one socket per paired device;
  a new one replaces the old.
- **Ping reply:** add `live: 1` so the phone knows the Mac speaks it.
- **Frame format:** JSON text frames, `{"t": <type>, ...}`.
  - **Mac → phone:**
    - `hello {v:1}`
    - `poke {what: "transfers"|"library"|"update"}`: "something is waiting;
      fetch it over the existing REST endpoints". This keeps all transfer and op
      logic on the paths that are already tested. The socket only removes the
      wait.
    - `cmd {id, op, ...}`: the remote control frames of steps 3 and 4.
  - **Phone → Mac:**
    - `hello {v:1, device}`
    - `now {...}`: step 3.
    - `queue {...}`: step 4.
    - `ack {id, ok, error?}`: the reply to a `cmd`.
    - `ping`, answered with `pong`.
- **Liveness:** send WebSocket pings every 20 s (`socket.pingInterval`). A
  socket that is up counts as `_seen` for the device, which keeps the
  sessions/health "connected" state right.
- **When to send a poke:**
  - `queueTracks`: transfers.
  - `library.enqueue`: library.
  - `AppUpdates.publish`: update.

  When the socket is down, nothing changes: the heartbeat picks it up.
- **Page state:** expose `live: {up, since}` in the UI state (SSE) so the page
  can show "Live" and enable controls.

### Phone (`lib/sync/sync_manager.dart`, plus a new `lib/sync/live_link.dart`)

- **Connect** after `_setConnected` when the ping shows `live`. Pass the token
  header (`WebSocket.connect(url, headers: {...})`).
- **Reconnect** with backoff (1, 2, 5, 15 s, then capped). Stop on
  `_setDisconnected`, unpair, or sleep (`isAsleep`).
- **On `poke`:**
  - `transfers`: `checkPendingTransfers(promptUser: !host.inBackground)`.
    Reuse the existing paths. Do not duplicate the transfer logic.
  - `library`: `_shareWithMac(c, info)`, with a fresh ping to get the current
    `library` info.
  - `update`: the existing `_offer` path.
- **Background:** keep the socket while playing or in the foreground. Close it
  when the app is backgrounded and not playing. The 60 s poll stays as is.
  Check how `host.inBackground` and the audio service state are exposed. Do not
  add a new Android service.
- **Lower the heartbeat while the socket is up?** Keep it at 15 s for liveness.
  It is cheap. Decide only after measuring.

### Tests

- **Mac** (`test/`):
  - Upgrade with and without a token.
  - A poke goes out on `queueTracks` and on `enqueue`.
  - A replaced socket.
  - `live.up` in the state.
- **Phone:**
  - Extend `test/companion_v2_test.dart`. It already runs the real Mac program
    with `dart run cli/maian.dart serve`.
  - Queue a track on the Mac and assert the phone starts fetching within
    about 1 s, not 15 s.
  - Kill the Mac and assert it reconnects with backoff, falls back to the
    heartbeat, and keeps no zombie timers.

### As built (2026-12-01)

- Mac: `src/live_link.dart` (`LiveLink`), `GET /api/v1/live` in
  `server.dart`, `live: 1` in the ping, `live: {up, since, devices}` in the
  state. Pokes: `queueTracks`, `LibraryLink.onQueued`, `AppUpdates.onPublish`.
  The 5 s tick marks a phone with an open socket as seen. A pairing reset or
  turning the phone connection off closes every socket. The sidebar's phone
  card says "Live ·" while the link is up.
- Phone: `lib/sync/live_link.dart` (`LiveLink`, backoff 1/2/5/15 s), wired
  into `sync_manager.dart` (`_syncLive`, `_poke`, `_runPokes`). Pokes in a
  burst run once after 150 ms. A reconnect catches up on transfers and
  library. `main.dart` sets `sync.isPlaying` and calls `playbackChanged`
  when playback starts or stops. A `cmd` is acked "Not supported" until
  step 3. The heartbeat is unchanged at 15 s.
- Tests: `mai_an_mac/test/live_test.dart` (7) and
  `mai_an_flutter/test/companion_v3_live_test.dart` (5, one against the real
  Mac program: track and rename each arrive in well under 1.5 s).

### Done when

On the real phone, with Mai An open, a track dropped on the Mac starts
downloading within about 1 s, and a playlist edit on the Mac appears on the
phone within about 1 s.

## Step 2: instant transfers and analysis polish

### As built (2026-12-01)

- `lib/sync/dsp_offload.dart` (`DspOffload`): the offload moved out of the
  settings card. The card drives it and keeps its texts and snackbars. The
  manager owns it (`sync.offload`, set in `main.dart`).
- Setting "Analyse on the Mac automatically" (pref `companion_auto_offload`,
  off by default) in the offload card. `maybeAuto` runs when the live link
  comes up and on heartbeats (also in the background while playing). It
  needs charging (native `deviceHealth`) and a live link. It checks at most
  every 2 min. Tracks the Mac failed are not retried automatically. "Analysis
  off" on the Mac, or an error, waits an hour. A dropped link resumes on the
  next one: the Mac's cache answers for what it already did.
- Tests: `test/dsp_offload_test.dart` (8). `sync_hub_test` is unchanged and
  passes.
- The Mac side needed nothing: `renderOffload` already shows progress.

- **Transfers:** step 1 covers them. Check that the page's "Right now" and the
  queue show "Downloading" immediately.
- **Analysis offload** (phone → Mac DSP; `OffloadStats`, `svc_offload`): today
  it is started by hand on the phone. Add a phone setting "Analyse on the Mac
  automatically when charging". When it is on and the link is up, the phone
  starts the offload for unanalysed tracks. Show progress on the Mac
  (`renderOffload` already exists).
  - Make sure it resumes after a drop. Check what the phone's offload does
    today before changing it.

## Step 3: now playing on the Mac

### As built (2026-12-01)

- Phone: `lib/sync/now_share.dart` (`NowShare`, `RemotePlayer`,
  `PlayerRemote`). `PlayerController.livePosition` is new (the real
  position, also in the background). `CompanionClient.postNowArt`. The
  manager attaches the share while the link is up and answers `cmd` with
  its acks. The cover is uploaded once per key (`sha1` of the cover path).
- Mac: `nowPlaying` in `server.dart` (from `now` frames, cleared when the
  link drops), `POST /api/v1/now/art` (JPEG/PNG, shrunk with `sips -Z 320`,
  200 kept), `LiveLink.command` (ack or a 3 s timeout, never queued), page
  `GET /api/now/art` and `POST /api/now/cmd`. The mini-player is a sticky
  bar at the bottom of the main column: cover, title, scrubber, previous,
  play/pause and next, plus Space to play or pause. Its play/pause flips at
  once and waits up to 2.5 s for the phone's frame.
- `tool/demo.dart` fakes a live phone that answers the mini-player.
- Tests: Mac `live_test.dart` (now 11). Phone `now_share_test.dart` (8),
  plus the real-Mac test in `companion_v3_live_test.dart`.
- Note: `backdrop-filter` renders wrong in the WKWebView screenshots, so the
  bar is opaque.

### Phone

- Listen to `PlayerController` (a `ChangeNotifier`;
  `lib/player/player_controller.dart`): `nowPlaying` (a `QueueEntry`),
  `playing`, `position` (a `ValueNotifier`), and `repeat`/`shuffle`.
- **When to send `now`:**
  - on track, play/pause or seek changes, debounced at 250 ms;
  - plus a position tick every 5 s while playing. The Mac interpolates the
    position between ticks.
- **Payload:** `{path, title, artist, album, dur, pos, playing, shuffle,
  repeat, at}`.
- **Artwork:**
  - Send a small JPEG (≤ 300 px), once per track, as a separate `art` frame
    (base64), or better as a REST `POST /api/v1/now/art`.
  - The Mac caches it by path hash.
  - The controller holds the resolved cover file next to `position`; look for
    "Resolved cover" in `player_controller.dart`.

### Commands from the Mac

- **Frames:** `cmd {op: play|pause|toggle|next|previous|seek {ms}}`.
- **The phone applies them** through `PlayerController`: `play()`, `pause()`,
  `toggle()`, `next()`, `previous()`, `seek()`.
- **The phone acks** every command.

### Mac page

- **Mini-player bar:** a slim bar fixed to the bottom of the main area. It shows
  only while the link is up and something is loaded:
  - cover, title and artist;
  - a scrubber with the interpolated position;
  - previous, play/pause and next.
- **No new sidebar page.**
- **Page API:** `POST /api/now/cmd`, with the same `x-maian` and origin checks.
- **Optimistic toggle:** flip the play/pause state immediately, then let the
  next `now` frame correct it.

## Step 4: queue control

### Phone

- **Frame:** `queue {rev, current, rows: [{path, title, artist, dur}]}`. Send it
  when `PlayQueue` changes; `_apply` in `player_controller.dart` is the single
  choke point.
  - Cap it at the next 200 rows, plus the current one, with a total count.
- **Commands from the Mac**, each carrying the `rev` it saw:
  - `queue_next {paths}`
  - `queue_last {paths}`
  - `move {from, to}`
  - `remove {index}`
  - `play_at {index}`
  - `clear_upcoming`
- **Stale edits:** reject a `move`/`remove` whose `rev` is stale, with an error.
  The Mac redraws from the next `queue` frame. Paths must exist in the library
  (`existingPathsJob` in `companion_library.dart`).
- **Track lookup:** use `QueueEntry.fromTrack`; resolve paths to `Track` through
  the library repository. Check how `queueNext(Track)` builds rows.
- **Shuffle:** while shuffle is on, the play order is not the row order (look at
  `upcoming(shuffleOrder)` in `play_queue.dart`). Show `upcoming` order and
  only allow `move` when shuffle is off. Explain that in the UI.

### Mac page

- **Queue drawer:** a drawer from the mini-player that slides over the right
  side and lists the upcoming rows. It supports drag to reorder, a ⋯ menu per
  row (Play now, Remove), and "Clear upcoming".
- **Add from the Mac:** "Play next" and "Add to queue" go in the ⋯ menus of
  Playlists' track rows and of the library search results (the add-box in
  Playlists).

### As built (2026-12-01)

- Phone: `lib/sync/queue_share.dart` (`QueueShare`, `RemoteQueue`,
  `PlayerQueue`), wired like `NowShare` (`sync.queueShare`, set in
  `main.dart` with `library.tracksBrief` for the path lookup). The frame is
  `queue {rev, current, shuffle, total, rows: [{i, path, title, artist, dur,
  q?, ap?}]}` in play order: the playing row plus the next 200, debounced
  150 ms. `rev` moves whenever the rows (by identity), the playing row, or
  the shuffle order change. `cmd` frames whose `op` is a queue op go to
  `QueueShare.handle` (async); the rest still go to `NowShare`.
- Stale edits: `move`, `remove` and `play_at` carry `rev` and the row's
  `path`. A stale `rev` is still accepted if the row at that index is the
  track named, so quick edits in a row work. Otherwise it is refused and the
  Mac redraws. `move` is refused under shuffle and above the playing row.
  `remove` is refused for the playing row.
- Mac: `nowQueue` in `server.dart`, cleared when the link drops. The state
  carries only a summary (`queue: {device, rev, current, shuffle, total,
  count}`); the page fetches the rows from `GET /api/now/queue` when `rev`
  moves and the drawer is open. `nowCommand` validates the queue ops
  (indices, `rev`, at most 500 paths, paths in the shared catalogue).
- Page: a queue button in the mini-player opens the "Up next" drawer:
  - sections "Now playing", "Queued by you", "Next" and "Auto-play";
  - drag to reorder (off under shuffle, with a notice);
  - a ⋯ menu per row (Play now, Remove); double-click plays;
  - "Clear", which asks first above 10 tracks;
  - optimistic edits.

  Playlists: each track row's ⋯ has Play next, Add to queue and Remove.
  The playlist header's ⋯ has Play next, Add to queue (the whole playlist)
  and Delete. The add-box results have a ⋯ with Play next and Add to queue.
  When the queue can't be used, the items are disabled with the reason.
- Step 5's menu component is built: `openMenu`/`more()` in `ui_script.dart`,
  `.menu-pop` in `ui_style.dart`. It handles arrow keys, Home/End, Esc and
  Tab, closes on an outside click, scroll or resize, and flips above the
  anchor when there is no room below.
- `tool/demo.dart` fakes a 27-row queue and applies the queue commands.
- Tests: phone `test/queue_share_test.dart` (11), plus a queue round trip
  in the real-Mac test in `companion_v3_live_test.dart`. Mac
  `live_test.dart` (now 14). Mac total: 84.
- Screenshot note: the offscreen WKWebView in `tool/shot.js` runs no CSS
  transitions or animations. To capture the drawer or a menu, inject
  `*{animation:none!important;transition:none!important}` before clicking.

## Step 5: UI cleanup (do it alongside steps 3 and 4)

The principle: primary actions stay visible (send, play/pause, add); occasional
ones go into a ⋯ menu.

- **Menu component:** build one reusable dropdown/⋯ menu in `ui_script.dart`
  and `ui_style.dart`. It must support keyboard and Esc, close on outside
  click, and be positioned so it never clips. Use it on:
  - playlist rows (Rename, Colour, Delete);
  - track rows (Play next, Add to queue, Remove);
  - transfer history rows;
  - update history.
- **Updates:** fold the build tools (the build card and the APK drop) under an
  "Advanced" disclosure.
- **Reports:** merge the Reports page into Overview → "Worth a look", so the
  sidebar goes from 7 pages to 6.
  - Keep the `#reports` hash as an alias that scrolls there. The router already
    has aliases.
  - Update the number keys.
- **Settings:** group into General, Phone connection, Background services, and
  Danger zone (unpair, reset).
- **Header:** a "Live" dot in the sidebar's phone card when the socket is up.

### As built (2026-12-01)

- The sidebar has 6 pages. Reports moved to an Overview card, "Problem
  reports", shown only when there are some:
  - the Overview badge counts the unread ones;
  - they are marked seen once the card has been on screen
    (IntersectionObserver);
  - `#reports` and "Read" in "Worth a look" scroll to the card;
  - the number keys are 1 to 6.
- Updates: the History card is full width. The build card, the build
  folders, "Offer builds automatically" and the APK drop are under an
  "Advanced" disclosure:
  - its open state is remembered;
  - it opens on its own while a build runs or after one fails.

  The offer cards' Show, Replace and Withdraw buttons are in a ⋯ menu.
- Settings: General and Phone connection (PIN, address, phone, New PIN, a
  Live/Connected badge) side by side. Then Background services, then a
  Danger zone with "Unpair every phone".
- ⋯ menus on:
  - waiting transfers (Don't send);
  - received and backup history (Show in Finder, Copy path);
  - update history (Copy what's new, Copy SHA-256, and Withdraw on the
    build on offer);
  - each open problem report (Show in Finder, Delete).
- `tool/demo.dart` adds two problem reports.

### Found on the real phone: sync slept while the Mac was the remote

- The phone's Companion Sync went to sleep after 15 min with no phone-side
  activity (`idleTimeout`). Commands from the Mac didn't count, so with
  music playing and the Mac as the remote, the link dropped. While asleep,
  or while in the background, the phone never looked for the Mac again
  until the app was opened.
- Fixed in `sync_manager.dart`:
  - no idle sleep while playing;
  - `cmd` and `poke` frames count as use;
  - playback starting wakes a sleeping sync;
  - while playing in the background, the 15 s heartbeat runs (transfers
    via the background check, no prompts) and the probe loop looks for the
    Mac. Not playing, the background stays as quiet as before (UDP
    discovery stays off with the screen off).
- Tests: two new ones in `sync_manager_test.dart`.

### Not solved: a Companion hang at launch

- Twice after `make_app.sh --install` (and on relaunching that copy), the
  installed app bound the phone port and UDP 54545 but never opened the
  control page. No `ui.port`, no banner. The isolate was idle.
- Started from a shell (even with launchd's bare environment), it always
  started. A fresh copy of the same build into ~/Applications also
  started.
- Cause unknown. Suspects: something macOS does to a freshly re-signed
  ad-hoc app the first time it is launched. If it happens again: check
  `ui.port`, `lsof -p <pid>`, and add timestamps to `stderr` around each
  await in `_serve` (cli/maian.dart).

### Visual check

Screenshot both themes:
- `dart run tool/demo.dart 8960` (fake data; extend it to fake a `now` and a
  `queue`).
- `osascript -l JavaScript tool/shot.js http://127.0.0.1:8960/#home out.png 1400 1000 dark`
  (a WKWebView via JXA). Write the PNG to the scratchpad. swiftc is broken here
  by a Command Line Tools modulemap bug, so don't try a Swift tool.
- Look at every page at 1400 and at 900 px wide.

## Step 6 (only if needed): SQLite mirror on the Mac

Do this only if the catalogue makes `library.json` slow (more than about 20k
tracks, or search slower than about 50 ms). Move `LibraryLink`'s catalogue and
playlists into SQLite via `package:sqlite3`. Keep the wire protocol unchanged.

## Out of scope

- Streaming phone audio to the Mac.
- The Mac acting as a player.
- Two-way sync with Music.app.
- Listening stats and M3U import/export. These were proposed earlier and are
  still good. Do them after this plan.

## Working on the phone (user's standing rules)

- **Before each phone step:**
  - Run `adb devices` first. The phone disconnects often.
  - Run `adb shell svc power stayon usb` during tests, and
    `adb shell svc power stayon false` after.
- **Screens:**
  - Never screenshot the notification shade.
  - Use `uiautomator` dumps only when Mai An has focus.
- **Builds and installs:**
  - Build the APK with `flutter build apk --release --target-platform android-arm64`
    in `mai_an_flutter`.
  - The installed Mac Companion watches the APK output folder and offers new
    builds itself. Install directly with `adb install -r` only if the user
    wants that.
- **Mac app:** `mai_an_mac/tool/make_app.sh --install` rebuilds and restarts
  the installed Companion. Pairing survives.
- **Checks:**
  - Mac: `dart analyze && dart test` in `mai_an_mac` (84 tests after step 4).
  - Phone: `flutter analyze` and the targeted tests (`companion_v2`,
    `mac_companion_interop`, `sync_manager`, `browse_controller`, `playlists`,
    `library_controller`, `companion_v3_live`, `now_share`, `queue_share`,
    `dsp_offload`).
- **Formatting:** don't let `dart format` touch files you didn't change. It
  reformatted `test/updates_test.dart` once, and that was reverted.

## Order

1. Live link.
2. Instant transfers and the auto analysis offload.
3. Now playing.
4. Queue.
5. UI cleanup, during 3 and 4.
6. SQLite mirror, only if needed.

Check each step on the real phone before starting the next. Update the status
line at the top of this file as you go.
