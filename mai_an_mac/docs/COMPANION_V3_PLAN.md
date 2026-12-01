# Mai An Companion: the Mac as an extension of the phone

Status (2026-12-01):
- **Done:** steps 1 to 5 (live link, auto analysis offload, now playing,
  queue, UI cleanup), built and checked on the Pixel 8, and committed on
  `flutter-port`.
- **Done:** 6a (the Mac store), committed. 96 Mac tests pass. It is
  installed, and the real Mac's files are migrated: 1,226 tracks, with the
  pairing token kept. The JSON files are now `*.imported`.
- **Done, not committed:** 6b (the phone change log) and 6c (deltas on
  the wire). 97 Mac tests pass; the phone's targeted tests pass, including
  a run against the real Mac program (an artist rename reaches it in under
  1 s; a Mac that was down catches up; a wipe resyncs).
- **Next:**
  1. Check 6b/6c on the real Pixel: install the new Companion and phone
     build, rename an artist on the phone, watch the Mac.
  2. Confirm the Pixel reconnects to the migrated Companion without
     re-pairing. On 2026-12-01 at 16:15 the phone wasn't on Wi-Fi or adb.
     The log shows the background-reconnect build was installed at 14:34.
  3. Then play history on the Mac, and listening stats.
- **Open:**
  - Which phone settings the Mac gets first (6e). Ask the user.
  - The full phone suite also fails `settings_search_test`,
    `download_dock_test` (UI text lookups) and `scan_real_test` (the real
    music folder now holds 456 files, the golden 454). None touch sync.

This is the handoff to a fresh agent. Read it, then `COMPANION_V2_PLAN.md`:
6c extends v2's snapshot and ops protocol.

## Working in this repo

- **Commit only when the user asks.** Another Claude session edits this
  repo too, so stage only files you know are ours (`git add <paths>`,
  never `-A`). Nothing is pushed.
- End commit messages with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **UI direction:** Claude has executive control of the Mac UI. The aim is
  easy, modern, website-like and clean:
  - primary actions stay visible;
  - occasional ones go into a ⋯ menu.

## Rules that don't change

- **The phone is the source of truth.** The Mac never opens a connection to
  the phone. Every link starts from the phone.
- **The Mac sends intents; the phone validates and applies them,** through
  the same code its own screens use. It acks each one. The Mac never writes
  phone state directly.
- **Parity:** the person at the Mac is the person who owns the phone.
  Anything the phone's screens can do, the Mac can do, destructive actions
  included, behind the same "Are you sure?" the phone shows. The only
  limits are:
  - Android dialogs that must be tapped on the phone;
  - rules the phone itself enforces (the Soulseek VPN gate);
  - secrets on an unencrypted link (fixed by 6f, not by forbidding).
- **Every phone→Mac endpoint needs the pairing token** (`authorization`
  header; see `_authorized` in `src/server.dart`).
- **The control page stays loopback-only** (`UiServer`):
  - a localhost Host header is required;
  - POSTs must carry `x-maian: 1` and pass a same-origin check;
  - it loads no network assets;
  - phone data goes into the page with `textContent` only.
- **Dependencies:** the Mac program is pure Dart, with `crypto`, `mime` and
  `sqlite3` (FFI to macOS's system libsqlite3, through
  `hooks: user_defines`). Add nothing else without asking.
- **Older phones and older Macs must keep working.** Gate every new feature
  on a capability flag in the ping reply (`library`, `live`, then `delta`).
  Fall back to the heartbeat.

## Decisions taken (and why)

- **Copy rows, never the database file.** Syncing the SQLite file was
  rejected:
  - copying a live WAL database risks corruption;
  - it would lock the schema across app versions;
  - the rows hold phone paths;
  - last-writer-wins drops edits.

  Instead the phone keeps a change log and sends only the changed rows, and
  the Mac keeps them in its own `companion.db` (step 6). The v2 snapshot
  stays as the fallback for full resyncs and for old peers.
- **The Mac is an extension of the phone, not a second copy.** Playlists,
  queue, metadata and phone settings all follow one pattern:
  - the phone publishes a read model;
  - the Mac shows it and sends intents;
  - the phone validates and acks each one;
  - the change log brings the result back.

  An edit is saved on the phone the moment it is acked.
- **The live link is one WebSocket that the phone opens to the Mac**
  (`dart:io` on both sides, no packages). It carries pushes both ways.
- **Remote control only while the link is up.**
  - The link lives while Mai An is in the foreground or playing. Otherwise
    the 60 s background poll remains.
  - Controls on the Mac are disabled when the link is down. They never
    queue up silently.

## What exists (steps 1 to 5)

**Live link**
- Mac: `src/live_link.dart` (`LiveLink`), `GET /api/v1/live` (401 before the
  upgrade on a bad token; a new socket replaces the old), `live: 1` in the
  ping, and `live: {up, since, devices}` in the page state.
- Frames are JSON `{"t": ...}`:
  - Mac → phone: `hello`, `poke {what: transfers|library|update}` and
    `cmd {id, op, ...}`;
  - phone → Mac: `hello`, `now`, `queue`, `ack {id, ok, error?}` and
    `ping`/`pong`.
- A poke means "fetch over the existing REST endpoints". It is sent by
  `queueTracks`, `LibraryLink.onQueued` and `AppUpdates.onPublish`.
- Phone: `lib/sync/live_link.dart` (backoff of 1, 2, 5 and 15 s), wired in
  `sync_manager.dart` (`_syncLive`, `_poke`, `_runPokes`; pokes are batched
  for 150 ms). A reconnect catches up on transfers and the library.
  - There is no idle sleep while playing, and `cmd`/`poke` count as use.
  - While playing in the background, the 15 s heartbeat and the Mac probe
    keep running.
- Measured on the phone: the link drops when the app is backgrounded while
  paused, stays up while playing, and is back 0.2 s after reopening.

**Analysis offload:** `lib/sync/dsp_offload.dart` (`DspOffload`, owned by the
manager as `sync.offload`), with the setting `companion_auto_offload` (off by
default). It runs automatically only while charging and with the link up.

**Now playing:**
- Phone: `lib/sync/now_share.dart` (`NowShare`).
  - `now` frames are sent on change (250 ms debounce) and every 5 s while
    playing.
  - The cover goes up once per key to `POST /api/v1/now/art`.
- Mac: `nowPlaying` in `server.dart` and `LiveLink.command`, which waits for
  an ack or 3 s and never queues.
- Page: `GET /api/now/art`, `POST /api/now/cmd`, and a sticky mini-player
  (Space plays and pauses, with an optimistic toggle).

**Queue:**
- Phone: `lib/sync/queue_share.dart` (`QueueShare`) sends
  `queue {rev, current, shuffle, total, rows}` in play order: the playing
  row plus the next 200.
- The ops are `queue_next`, `queue_last`, `move`, `remove`, `play_at` and
  `clear_upcoming`.
- Edits carry `rev` and the row's `path`. A stale `rev` passes if the row
  still matches. `move` is refused under shuffle.
- Mac: `nowQueue` and `nowCommand` validate the ops. The page gets the rows
  from `GET /api/now/queue`, and the "Up next" drawer offers drag, ⋯ menus
  and Clear.

**Page (6 pages):**
- A reusable ⋯ menu: `openMenu`/`more()` in `ui_script.dart`, `.menu-pop`
  in `ui_style.dart`.
- Reports are a card on Overview (`#reports` is an alias).
- Updates keep the build tools under "Advanced".
- Settings are grouped as General, Phone connection, Background services and
  Danger zone.
- `tool/demo.dart` fakes a live phone, a 27-row queue and problem reports.

**Tests:**
- Mac: `dart test`, 84 tests before 6a, with `live_test.dart` at 14.
- Phone: `companion_v3_live_test.dart` (runs against the real Mac program),
  `now_share_test`, `queue_share_test`, `dsp_offload_test` and
  `sync_manager_test`.

## Not solved: a Companion hang at launch

- Twice after `make_app.sh --install` (and on relaunching that copy), the
  installed app bound the phone port and UDP 54545 but never opened the
  control page. There was no `ui.port` and no banner, and the isolate was
  idle.
- Started from a shell, even with launchd's bare environment, it always
  started. A fresh copy of the same build in ~/Applications also started.
- The cause is unknown. Suspect something macOS does to a freshly re-signed
  ad-hoc app on its first launch.
- If it happens again: check `ui.port` and `lsof -p <pid>`, and add
  timestamps to `stderr` around each await in `_serve` (`cli/maian.dart`).

## Visual check

Screenshot both themes:
- Run `dart run tool/demo.dart 8960` (fake data).
- Then run
  `osascript -l JavaScript tool/shot.js http://127.0.0.1:8960/#home out.png 1400 1000 dark`
  (a WKWebView via JXA). Write the PNG to the scratchpad.
- swiftc is broken here by a Command Line Tools modulemap bug, so don't try
  a Swift tool.
- The offscreen WKWebView runs no transitions. To capture a drawer or a
  menu, inject `*{animation:none!important;transition:none!important}`
  before clicking.
- `backdrop-filter` renders wrong in the screenshots, so bars are opaque.
- Look at every page at 1400 and at 900 px wide.

## Step 6: row sync over SQLite, and the Mac as the big screen

Decided with the user (2026-12-01):
- `package:sqlite3` on the Mac is fine.
- Copy the library, playlists and play history. Nothing more for now.
- The Mac becomes the large-screen editor for the phone, covering metadata
  and phone settings, with every edit saved on the phone.

### What is wrong today

- `libraryRevJob` (`companion_library.dart`) fingerprints counts and sums.
  Renaming an artist or album doesn't change it, and nor does a title edit
  of the same length. The Mac's catalogue goes stale without anyone
  noticing.
- Any change resends every playlist and the whole catalogue: 193 KB at
  1,226 tracks, about 2 MB at 10k.
- Edits made on the phone reach the Mac only on the heartbeat.
- The Mac keeps about 12 JSON files, each with its own load and
  atomic-write code, and none can be queried.

### 6a. The Mac store (`companion.db`)

- `src/store.dart`: one database in `~/Library/Application Support/MaiAn/`,
  WAL mode, with `PRAGMA user_version` migrations.
- It holds:
  - the copied catalogue (tracks, albums, artists, flattened into the shape
    the wire format uses);
  - playlists and their rows;
  - play history;
  - the op outbox (today's `library_ops.json`);
  - sessions and the health history;
  - transfer history (`transfers`, `received`, `sent`);
  - update history;
  - the reports index;
  - Mac settings (today's `state.json`, including the pairing token).
- These stay files: APKs, cover art, the report attachments, `outbox/`
  and `cache/`.
- First launch imports every JSON file in one transaction, then renames
  each to `*.imported`. Keep `state_backups/` working by snapshotting the
  database with `VACUUM INTO`.
- The schema is the Mac's own and never mirrors the phone's. The wire
  format (JSON rows) is the contract.
- Search moves to FTS5 over the catalogue.
- **Done when:** every existing Mac test passes on the store, and the
  importer is tested against copies of the real files.

**As built (6a):**
- `src/store.dart` (`Store`), opened lazily as `home.store`. The schema is
  in `_v1`; add `_v2` and so on, and never edit one that has shipped.
- The tables:
  - `settings` and `meta` hold key → JSON;
  - `transfers`, `received`, `sent`, `sessions`, `update_history` and
    `library_ops` are short lists of JSON rows, rewritten on save;
  - `health_samples` has one column per chart value;
  - `features` and `reports` (the index only);
  - `tracks` plus `tracks_fts` (FTS5 with trigrams; triggers keep it in
    step), `playlists` and `playlist_tracks`.
- **Import:** each owner imports its own file through `Store.importLegacy`
  the first time it loads (`Settings.load`, `LibraryLink`, `PhoneHealth`,
  and so on). The import runs in one transaction that replaces what it
  writes, then renames the file to `*.imported`. A crash before the rename
  only repeats the same import. A corrupt file imports as nothing, as the
  old loaders treated it.
  - The plan said one transaction for every file. Per file is just as
    safe, and keeps each format's parser with its owner.
  - Report files stay. The `reports` table is the index, built once from
    them (`meta.reports_indexed`).
  - `updates/current.json` and `engine.json` stay next to their APKs.
- **Snapshots:** before a migration, an existing database is copied with
  `VACUUM INTO` to `db_snapshots/` (the newest 5 are kept). They don't go
  in `state_backups/`, because the page lists that folder as the phone's
  backups.
- `LibraryLink.ingest` writes only the tracks that changed (an upsert
  keeps the rowid) and deletes the ones that are gone. 6c's deltas will
  use the same path. Playlists are rewritten whole.
- **Search:** FTS5 narrows it down (words of 3+ letters), then the old
  rule is checked exactly (every word is a substring of title, artist,
  album or path). Words shorter than 3 letters fall back to a scan.
- **Build:** `package:sqlite3` 3.x has a build hook, which
  `dart compile exe` refuses. `make_app.sh` now runs
  `dart build cli -t bin/maian.dart` (`bin/maian.dart` re-exports
  `cli/maian.dart`'s `main`). With `source: system` in pubspec.yaml, the
  binary links `/usr/lib/libsqlite3.dylib` (3.43.2, with FTS5) and bundles
  nothing.
- **No downgrades** (the user, 2026-12-01): the newest version is the
  ground truth. Older Companions aren't supported against a migrated home,
  so don't spend effort on backward compatibility for the Mac's own
  storage. Compatibility with older phones (the ping flags) still holds.
- Tests: `test/store_test.dart` (12).

### 6b. The phone change log

- New table `companion_changes(seq INTEGER PRIMARY KEY, kind, key)`, with
  one row per changed key. A re-edit deletes the old row, so the log stays
  compact.
  - `kind` is `track` (path), `album`, `artist`, `playlist` (id; the whole
    playlist is resent with its order), or `play` (the
    `playback_history` id, append-only).
- Triggers write the rows, so no code path can forget to.
  - They fire on insert, delete and the shared columns of `tracks`,
    `albums`, `artists`, `playlists`, `playlist_tracks` and
    `playback_history`.
  - A big scan runs in one transaction, so the triggers cost little.
- Keep an `epoch` (a random id in a meta table). A new epoch forces one
  full resync. It is renewed by:
  - a fresh database;
  - a restore;
  - a geometry migration, which rebuilds tables, so the log never floods;
  - pruning past what the Mac has.
- Prune the rows the Mac has acked. Keep at most about 50k rows; past that,
  start a new epoch.
- **Check first:** how `library_schema.dart` recreates triggers on
  migration, and whether any table is rebuilt with `INSERT … SELECT`.

**As built (6b):**
- `lib/data/companion_log.dart`. `installCompanionLog` runs in
  `LibraryRepository.open` (writable) after `migrateLibrary`, not inside
  it, so the Python-parity goldens stay as they are
  (`test/db_golden_support.dart` leaves the log's objects out of the dump).
- Tables `companion_changes (seq AUTOINCREMENT, kind, key, UNIQUE(kind,
  key))` and `companion_meta` (`epoch`, `pruned`). Index
  `idx_cc_pt_path` on `playlist_tracks(track_path)`.
- Kinds are only `track` (path), `playlist` (id) and `play`
  (`playback_history` rowid). An album or artist edit logs every track it
  touches, because the Mac's rows carry the names. A track coming or going
  also logs the playlists that hold it.
- Triggers (`trg_cc_*`) are dropped and recreated on every open. They log
  with DELETE then INSERT, never INSERT OR REPLACE: inside a trigger the
  outer statement's conflict clause wins, and the scanner's
  `INSERT OR IGNORE` would leave a re-edited key at an old, acked seq.
  Update triggers have `WHEN OLD.x IS NOT NEW.x`, and analysis columns
  (bpm, energy, …) aren't watched.
- New epoch: a fresh file, `importState` (a restore), `_maintain` (clear
  or wipe, whose VACUUM renumbers history rowids), or more than 50k rows.
  Pruning records `pruned`; a Mac behind it resyncs (no epoch change, so a
  second Mac doesn't disturb the first).
- No table is rebuilt with `INSERT … SELECT` in a way that matters:
  `_migratePartitions` rebuilds `track_partitions` only, and
  `_migratePca` only nulls `pca_coords`.
- `DbWorker.open(watch: 'companion_')` reports writes to those tables
  (SQLite's update hook) as `changed` once per job;
  `LibraryRepository.companionChanges` exposes it.

### 6c. Deltas on the wire

- The Mac's ping reply adds `library: {epoch, seq, delta: 1}`. Old Macs lack
  `delta`, so the phone sends today's snapshot.
- The phone sends `delta {epoch, from, to, upserts: {...}, deletes: {...}}`:
  - over the live link, debounced 300 ms after a commit, when it is up;
  - otherwise as `POST /api/v1/library/delta` on the heartbeat.

  Cap a frame at about 500 rows and page the rest.
- The Mac applies a delta in one transaction and then answers
  `ack {seq}`. A gap (`from` past the Mac's `seq`) or another epoch gets a
  `resync`, and the phone sends a full snapshot, written as rows.
- The snapshot endpoints stay for old phones.

**As built (6c):**
- Deltas go over REST only (`POST /api/v1/library/delta`, gzip), not the
  live link. The reply is the ack, and on the LAN it is as fast. The phone
  sends one 300 ms after the last local change (`_libraryChanged` →
  `_poke('library')`) whenever it is connected to a Mac that takes them,
  and on each heartbeat.
- The Mac's ping: `library: {rev, ops, delta: 1, epoch, seq}`.
- The phone (`_sendChanges` in `sync_manager.dart`): a Mac at another epoch
  gets `snapshot(withLog: true)` (the usual snapshot plus `epoch`, `seq` and
  every play), then deltas of 500 keys, each acked and pruned before the
  next. A delta holds each key's current state:
  `upserts: {tracks, playlists, plays}` and `deletes: {tracks, playlists}`.
- The Mac (`LibraryLink.applyDelta`): another epoch, or `from` past its
  `seq`, answers `{resync: true}`. Otherwise it applies the delta in one
  transaction and answers `{seq}`. A page sent twice is harmless.
- The Mac store's `_v2` adds `plays` (id = the phone's rowid, unique on
  path, at and event). The page state's `library` now has `delta`, `seq`
  and `plays`. Playlists are listed by name (deltas carry no order).
- Tests: `test/companion_log_test.dart` (11), the `deltas (6c)` group in
  the Mac's `connected_test.dart`, and the `6c:` test in
  `companion_v3_live_test.dart` (the real Mac program).
- **Done when:**
  - a rename on the phone shows up on the Mac in under 1 s, including an
    artist rename, which today's fingerprint misses;
  - killing either side halfway through loses nothing;
  - a reinstalled phone resyncs on its own.

### 6d. Metadata from the Mac

- Copy the fields the editor needs: track number, year, genre, album
  artist and the artist tag, plus whatever the workbench
  (`lib/metadata/workbench_controller.dart`) edits.
- Intents: `edit_tracks {paths, fields, base: {path: seq}}` and
  `rename_artist` / `rename_album {id, name, base}`.
  - The phone refuses an edit when the row changed after `base`.
  - It applies edits through the workbench's own path, so tags, FTS and
    the alias rules stay in step.
- Mac page: a "Library" editor with a sortable table, multi-select, an
  inline edit pane, and the phone's metadata audit list as a "Needs
  fixing" filter.
- **Check first:** whether the workbench writes tags into the files or only
  into the database. That decides whether edits must also travel back to
  the Mac's copies of the files.

### 6e. Phone settings from the Mac

- Phone settings live in `flet_prefs.json` (`Prefs` in
  `lib/player/queue_store.dart`), not in SQLite. Leave them there.
  `Prefs.set` is the one choke point.
- The phone publishes a **settings manifest**: an allow-list of
  `{key, type, label, section, choices|min|max, value}`. The Mac renders it
  as a form, so the Mac needs no knowledge of each setting.
  - New settings appear on the Mac when the phone adds them to the
    manifest.
- Intent: `set_pref {key, value}`. The phone checks it against the
  manifest and applies it through the same setter its settings screen
  uses, so side effects run (services start and stop, the player reacts).
  A `prefs` frame brings back the new values.
- **Parity, not an allow-list of "safe" things** (the user, 2026-12-01):
  the person at the Mac is the person who owns the phone. Anything the
  phone's own screens can do, the Mac can do, with the same confirmations:
  - When the phone asks "Are you sure?", the Mac asks it too, with the
    same text. The manifest carries it (`confirm: "..."`).
  - Destructive actions (unpair, clear history, delete) are allowed and
    use the phone's confirmation.
  - Rules the phone itself won't let you break don't open up on the Mac
    either. The Soulseek VPN gate isn't a setting on the phone, so it
    isn't one on the Mac. Going online from the Mac is allowed, and the
    phone shows its usual loud notification.
- **Limits that come from Android:** permission dialogs, VPN consent and
  APK installs must be tapped on the phone. The Mac starts them and shows
  "Approve on your phone", then picks up the result.
- **Secrets are write-only:** the Mac can set a password, but the phone
  never sends it back, and `companion.db` never stores it.
  - The link is plain `http`/`ws` on all of the Mac's network interfaces.
    On a home network that's fine. On shared Wi-Fi (a hotel or café)
    anyone on the same network could read the traffic.
  - So before credentials travel, encrypt the link (6f). Until then,
    secret fields show "Set this on the phone".
- **Open with the user:** which sections go on the first manifest.

### 6f. Encrypt the link

- At pairing, the Mac makes a self-signed certificate. The phone pins its
  fingerprint, which travels with the PIN exchange.
- REST and the live link move to `https`/`wss`. Old phones keep `http`,
  gated on a ping flag.
- This protects everything on the link, not just secrets: playlists,
  play history and metadata.

### Order inside step 6

1. 6a, then 6b with 6c. Check them on the real phone.
2. Play history, then listening stats on the Mac.
3. 6d.
4. 6e, with 6f before any secret field.

## Out of scope

- Streaming phone audio to the Mac.
- The Mac acting as a player.
- Two-way sync with Music.app.
- M3U import/export. Proposed earlier, still good. Do it after this plan.
  (Listening stats moved into step 6.)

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
  - Mac: `dart analyze && dart test` in `mai_an_mac` (97 tests after 6c).
  - Phone: `flutter analyze` and the targeted tests (`companion_v2`,
    `mac_companion_interop`, `sync_manager`, `browse_controller`, `playlists`,
    `library_controller`, `companion_v3_live`, `now_share`, `queue_share`,
    `dsp_offload`, `companion_log`, `db_schema`, `scan`, `state_export`).
- **Formatting:** don't let `dart format` touch files you didn't change. It
  reformatted `test/updates_test.dart` once, and that was reverted.

Check each step on the real phone before starting the next. Update the
status line at the top of this file as you go.
