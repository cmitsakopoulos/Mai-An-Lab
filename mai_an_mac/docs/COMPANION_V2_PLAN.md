# Mai An Companion v2: a connected Mac page

Status 2026-12-01: steps 1–3 built and tested (Mac `dart test`,
phone `test/companion_v2_test.dart` against the real Mac program). Not yet
seen with a real phone (step 4). Not committed.

The user gave Claude full say over the UI direction (2026-12-01). The aim is a
modern, website-like control page that makes the Mac and the phone feel like one
product.

## Rules that don't change

- The phone is the source of truth. The Mac never connects to the phone; the phone
  pushes what it wants to share and pulls what the Mac has queued, during its
  heartbeat (15 s in the foreground). Nothing works while the phone's Companion
  Sync is off.
- The control page stays loopback-only. It loads no network assets, and phone data
  is rendered with `textContent` only.
- Each new phone→Mac endpoint needs the pairing token.

## 1. Page layout

A sidebar app with a hash router. The sections are:

- **Overview**: the phone (with battery and storage at a glance), what's moving
  right now, what to do next (update ready, reports), and recent activity.
- **Phone**: health and condition. It has battery, storage and library numbers, how
  much of the library is analysed, formats, history charts (library size, free
  storage, battery), connection sessions, and the app and engine versions.
- **Playlists**: the phone's playlists, which can be edited from the Mac.
- **Transfers**: Send to phone (with per-track progress) and From phone, with a
  history of both.
- **Updates**: the app and engine pipelines. Each shows the version on the phone
  next to the offered version, live download progress (bytes served), release
  notes, and the history of offers. The build card lives here too.
- **Reports**.
- **Settings**: background services and general settings.

The source lives as Dart raw strings in `src/ui/` (page, CSS, JS split by
section). It is served at `/`, `/app.css` and `/app.js`, so there is no build
step.

## 2. Health and condition

`POST /api/v1/phone/health` (JSON) is sent on connect and then at most every
5 minutes in the foreground heartbeat. It carries:

- `device`: model, manufacturer, Android release and sdk
- `battery`: level %, charging, temperature °C
- `storage`: free and total bytes on the music volume
- `library`: tracks, albums, artists, playlists, seconds, bytes, `formats`
  `{flac: n, …}`, `analysed` (has DSP features), `plays_7d`, and `rev`
- `app`: version, and `soulseek` (engine installed)

The Mac keeps the latest snapshot and a capped history in
`health.jsonl`, at most one sample per 10 min (3,000 samples ≈ 3 weeks of
use). It also records connection sessions (start, end, device) in
`sessions.json`.

## 3. Playlists from the Mac

- The ping reply carries `library: {rev, ops}`: the playlist revision the Mac last
  saw and how many edits are waiting.
- When the phone's own `rev` differs from that, it sends
  `POST /api/v1/library/snapshot` with its playlists (with track rows) and a slim
  catalogue of the library (path, title, artist, album, seconds, format) so the
  Mac can add tracks. The body is gzip, about 2 MB for 10k tracks.
- When `ops > 0`, the phone runs `GET /api/v1/library/ops`, applies each op
  through its playlist repository, and answers `POST /api/v1/library/ops/ack`
  with `{results: [{id, ok, error?}]}`. Then it resends the snapshot.
- The ops are intents, checked against the phone's current state when they are
  applied:
  - `create {name, color?, paths?}`
  - `rename {playlist, name}`
  - `color {playlist, color}`
  - `delete {playlist, name}`: the name must still match.
  - `add {playlist, paths}`
  - `remove {playlist, path}`
  - `order {playlist, paths}`: the full new order. Paths no longer in the
    playlist are ignored; missing ones keep their place at the end.
- The Mac shows queued edits applied optimistically, marked "Waiting for the
  phone", until they are acked. A failed op shows its error and is dropped.

## 4. Transfers

- **Send to phone**: each queued item is tracked through preparing, waiting,
  downloading (bytes served, from `/tracks/stream`), delivered (acked) or
  failed. Delivered items go to a capped history (`sent.json`).
- **From phone**: an upload in progress shows a byte count (it is read while the
  multipart is saved). Received items keep their history as before.

## 5. Updates

- The APK download is served with a byte counter, so the page shows a live
  percentage.
- `update_history.json` records each offer (version, when, source, notes) and
  its outcome (installed, declined, failed), capped at 30.

## Order of work

1. Mac backend (health, sessions, library link, progress counters, history),
   with tests.
2. Phone: native `deviceHealth`, `lib/sync/companion_library.dart` (collector,
   snapshot, op applier) and the heartbeat hooks, with tests.
3. The new page.
4. Build both and check them together on the phone.
