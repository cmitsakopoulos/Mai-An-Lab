# Live progress and connection notifications (5.3.0)

Status: built 2026-12-20 (uncommitted, awaiting Pixel + Mac check); log in
`docs/LOG_5.3_FIXES.md`. Decided: Live Update chip (long jobs only),
Disconnect on the connection card, everything in one pass, then a second
sweep for holes. Android + macOS tested by the user; iOS logged for Raul.

Changes from the plan while building:

- No notification group key: grouping blocks promotion to the status bar
  chip, and Android bundles a busy app's cards on its own.
- GitHub as an end uses the cloud icon (`ic_end_cloud`).
- The wake channel is now called "Connection".
- Companion Dock progress skipped: the Companion is `LSUIElement` (no Dock
  icon). Its header chip says what moves instead.
- The network graph's flow, path and reconnect animations already existed
  (5.1); L7 adds the dock pill transfer card only.
- H7 and H8 checked; nothing to change.

## Why

Connectivity works, but what the user sees is thin:

- **App and engine updates stop in the background.** Every other long job
  runs under `LibraryTaskService` (foreground, `dataSync`) through a
  `ProgressNotifier`. The update download in `AppUpdater` doesn't, so
  Android freezes the app once it leaves the screen.
- **Four jobs share one card.** Sending, DSP offload, state backup and the
  sync use the job key `sync`: one card overwrites the other, and Cancel
  goes to whichever registered last.
- **The wake card never changes.** `Wake.kt` posts "Your computer is
  reaching this phone" with the link facts dumped as BigText. It doesn't
  name the computer or say what's happening, and it has no actions.
- **Progress cards are plain.** Android 16 cards use `ProgressStyle` with
  one segment. No end icons, no tracker, no phases, no status bar chip.
- **Wording is uneven.** Examples: "DSP Offload to computer", "State Backup
  Upload", "Initiating offload...". Channel descriptions still mention
  streaming services and DSP jargon.

## Code map

| What | Where |
|---|---|
| Dart progress API (throttle, cancel registry, summaries) | `mai_an_flutter/lib/core/progress_notify.dart` |
| Bridge to Kotlin | `packages/maian_native/lib/maian_native.dart` (`showProgressNotification`, `showAlert`) |
| Cards, channels, Android 16 `ProgressStyle` | `packages/maian_native/android/.../ProgressNotifications.kt` |
| Foreground service, one card per job, ids | `packages/maian_native/android/.../LibraryTaskService.kt` |
| Wake card ("reaching this phone") | `android/app/src/main/kotlin/.../Wake.kt`, text from `lib/network/wake_session.dart` (`wakeText`) |
| Stay reachable card | `android/app/src/main/kotlin/.../LinkWatch.kt` |
| Update download | `lib/sync/app_update.dart` (`update()`, `_downloaded`), `lib/sync/update_check.dart` |
| Jobs that post progress | `sync_manager.dart` (send), `dsp_offload.dart`, `backup_upload.dart`, `download_queue.dart` (incl. songs from the Mac), `household_downloads.dart`, `library_analysis.dart`, `convert_copies.dart`, `metadata_*`, `main.dart` (Soulseek per file) |
| Network graph | `lib/network/household_graph.dart`; Companion page `mai_an_mac/src/ui/` |

## Stages

### L0: one job model

- Give each task its own job key: `send`, `offload`, `backup`, `receive`,
  `update`, `update-engine`. Keep `download`, `dsp`, `metadata` and the
  others. Kotlin gets fixed ids for the new keys.
- Extend `ProgressNotifier` / the bridge with optional fields. Kotlin keeps
  working when they're absent.
  - `kind`: receive, send, analyse, download, update, backup, convert.
  - `from` / `to`: phone, computer, server, github, soulseek. Picks the end
    icons.
  - `peer`: the device name.
  - `phases` + `phase`: the names of the segments and the current one.
  - `live`: ask for the status bar chip.
  - `eta`: seconds left, when known.
- Every title in sentence case and named after the device: "Receiving from
  Studio Mac", "Sending to Studio Mac", "Analysing on Studio Mac", "Backing
  up to Studio Mac", "Downloading Mai An 5.3.1".

### L1: updates download in the background

- `AppUpdater.update()` runs its download under a `ProgressNotifier`
  (`update` / `update-engine`, kind update, from github or computer, live).
  The download carries on with the screen off or the app in the background.
- Cancel on the card stops the download (`_cancel`).
- Verifying shows as its own phase.
- Done: "Mai An 5.3.1 is ready" with an **Install** button. Android won't
  start an installer from the background, so the button opens the app and
  continues `update()` (the `_downloaded` file is reused). With the app open,
  it installs straight away as now.
- Failure: a card with **Try again**.
- The mobile-data notice (link cost) still shows before a download starts.

### L2: richer progress cards (Android 16 `ProgressStyle`)

- **End icons:** `setProgressStartIcon` / `setProgressEndIcon` from
  `from` / `to`. Receiving is computer → phone; sending and offload are
  phone → computer; an update is GitHub (or computer) → phone.
- **Tracker:** `setProgressTrackerIcon` per kind. A note for songs, a
  waveform for analysis, a package for updates, a shield for backups.
- **Phases:** one segment per phase, the current one in the accent colour,
  done ones dimmed, with points at each boundary.
  - Offload: upload → analyse → results.
  - Update: download → verify.
  - Sync: catalogue → files.
- **Time left** as sub-text ("2 min left") when `eta` is known.
- **Older Android (8–15):** the same small icon per kind, a normal bar, and
  the phase in the sub-text.
- **New vector drawables** in `maian_native/res/drawable`, all 24 dp, one
  stroke style:
  - `ic_end_phone`, `ic_end_computer`, `ic_end_server`, `ic_end_github`,
    `ic_end_soulseek`;
  - `ic_track_note`, `ic_track_wave`, `ic_track_package`, `ic_track_shield`.

### L3: Live Update chip (Android 16)

- Add `POST_PROMOTED_NOTIFICATIONS` to the manifest. Cards with
  `live: true` call `setRequestPromotedOngoing(true)` and
  `setShortCriticalText` with "64%", "12 left" or "2 min".
- Follow Android's rules: ongoing, has a title, `ProgressStyle`, not
  colorized. If Android or the user turns promotion off, the card is just a
  normal card.
- Only long jobs ask for the chip:
  - an update download;
  - receiving or sending 10+ songs, or expected to take 30 s or more;
  - offload;
  - a household download batch.

  Analysis and metadata never ask.
- Settings → Notifications gets "Show progress in the status bar", on by
  default.

### L4: the connection card

`Wake.kt` and `LinkWatch.kt` become one card that changes state:

1. **Reaching:** "Reaching Studio Mac…", indeterminate, computer → phone.
2. **Connected:** "Connected to Studio Mac" with sub-text "Wi-Fi · 14 ms"
   (or Remote · direct, or cable). Expanded, it shows the link facts, one a
   line, as now.
3. **Busy:** a long job for the same computer folds into this card instead of
   a second card. The card shows that job's title, bar, icons and chip. Its
   Cancel goes to the job.
4. **Ending:** "Studio Mac was connected for 4 min · 12 songs" for 12 s,
   then it clears.

- **Disconnect** button on states 1–3. It ends the wake session and stops
  the link to that computer for this session (no unpairing), cancels or
  pauses its transfers, and confirms with "Disconnected from Studio Mac".
  The next ping or app open reconnects as usual.
- The title uses the computer's name (`sync.reachInfo`), never "Your
  computer".
- The Stay reachable card follows the same design (connected / waiting /
  off). Its own text stays as it is.

### L5: finished cards, wording, channels

- **Summaries with substance:** "48 songs from Studio Mac · 1.2 GB · 2 min"
  with **Open** (Library or Downloads). Failures get **Retry** where the job
  can be retried.
- **Group key** for concurrent jobs, so several running at once stack
  under one summary.
- **Channel names and descriptions** rewritten in plain words. No streaming
  services, no "Mac" where it may be a server, no DSP jargon:
  - Downloads: "Songs coming to this phone: Soulseek, your other devices".
  - Sync: "Sending, receiving and backups with your other devices".
  - Analysis: "Working out how songs sound, for mixes and suggestions".
  - Updates: a new channel, "Downloading app updates".
- Fix the old texts: "Initiating offload...", "Creating snapshot bundle…",
  "DSP Offload to computer", "State Backup Upload".

### L6: when the link drops

- A transfer cut off mid-way: its card turns into "Paused · Studio Mac out
  of reach", and back to progress with "Resumed" when the link returns. One
  card the whole time.
- Drops shorter than 10 s with nothing running: no card.
- A transfer that gives up: one Problems card with **Retry**.

### L7: animation in the app

- **Network graph:** dots run along a link in the direction data moves,
  faster with more throughput and still when idle. A path change (Wi-Fi →
  remote → cable) changes the line style smoothly. Reconnecting shows a
  gentle pulse on the far device.
- **Activity pill** in the phone's top bar and the Companion page header:
  "Receiving 12 · Studio Mac" with a small moving bar. Tap opens the
  Network page. It hides when nothing runs.
- With Reduce Motion: no dots or pulse, just the state colour and the text.

### L8: the Mac

- The Companion's macOS notifications for finished jobs already exist
  (M0–M6). Align their wording with L5.
- Dock icon progress for long jobs if the app shell can set it. If it
  can't, skip this and log why.

### L9: tests, log, changelog

- Dart: job keys don't collide; the update download posts progress and a
  ready card with Install; throttle unchanged; wake states; Disconnect ends
  the session.
- Kotlin: build only; check on the Pixel.
- Log in LOG_5.3_FIXES (Live notifications section). iOS has no ongoing
  cards; Live Activities would be the iOS counterpart, Raul's call.
  CHANGELOG [Unreleased].

## Holes found while planning (fixed in the same pass)

| ID | Hole | Fix |
|---|---|---|
| H1 | Soulseek makes one card per file (`soulseek-file-<id>` in `main.dart`): queueing an album floods the shade | Fold into the Downloads card ("Converting 3 of 12"); one card per batch |
| H2 | Channel texts outdated ("streaming services", "Mac", DSP jargon) | L5 |
| H3 | Four jobs on the `sync` key | L0 |
| H4 | The battery exemption is checked only for Stay reachable; with battery set to Restricted, long jobs get stopped | Before the first long job, if `isBackgroundRestricted`, show one card: "Android may stop this when the screen is off" with **Fix** opening the app's battery page. Once, not per job |
| H5 | Android 15+ caps `dataSync` services at 6 h a day: a very large first sync can hit it | Check the `fgs_timeout` path says "Paused: Android's daily limit for background work. Carries on when you open Mai An", and resumes on open |
| H6 | Lock screen: friends' messages and song titles show in full | Friends cards `VISIBILITY_PRIVATE` with a public version ("Message from a friend"); progress cards stay public |
| H7 | Tap targets: check every card opens its page (Downloads, Network, Updates, Hub) | Fix where wrong |
| H8 | With notifications off, long jobs run but nothing shows outside the app | The page that started the job shows its progress, and the existing "notifications are off" banner covers it. Check, fix if missing |

## Not doing

- Sounds or vibration for progress; heads-up pop-ups for routine syncs.
- Custom notification layouts (`RemoteViews`): they lose the Live Update
  chip and look out of place on Pixels.
- Animated notification icons: Android doesn't animate them.

## After the pass

A second sweep for holes that annoy users: walk every notification and every
link state on the Pixel and the Mac, then list what's left.
