# Plan: OS notifications only, a Stay reachable notification with link details, the media seek bar

Investigated 2026-12-12 on `network/5.1` (after v5.1.0). The phone (Android)
and the Mac Companion. iOS code stays as it is.

Four pieces, independent of each other; order: **S (seek bar)** first (a
bug, small), then **R (Stay reachable)**, then **N (phone notifications)**,
then **M (Companion notifications)**.

**Decided 2026-12-12:** the seek bar shows the wrong length (Q1); the
activity pill keeps its live progress and loses only its finished message
(Q2); when notifications are blocked, the app tells the user so (Q3, see N6);
the Companion moves to macOS notifications too (Q4, part M); form errors
become field errors (Q5).

---

## N. In-app messages → OS notifications

### What exists today

**In-app surfaces**

| Surface | Where | Notes |
|---|---|---|
| Top frosted toast | `lib/ui/toast.dart` (`showAppToast`, `showAppToastOn`) | The one real in-app notification. Optional action button (Undo, Retry). |
| Material `SnackBar` fallback | `main.dart` `_snack`, `settings_page.dart` `showSnackOn`, `free_up.dart`, `sync_hub.dart:1453`, `soulseek_ui.dart`, `soulseek_chat_ui.dart` | Used when there's no overlay; a few call it directly. |
| Activity pill outcome morph | `lib/ui/activity_pill.dart` | Progress pill above the mini player; on finish it "morphs into a completion/error summary". |

**About 180 call sites, through about 10 wrappers:** `main._snack` (the
download queue, the Companion manager: `host.snack` in `sync_manager.dart`,
`send.dart`, `dsp_offload.dart`, `download_queue.dart`), `showSnackOn`
(settings, `groups.dart`, `assistant_settings.dart`, `sync_hub.dart`),
`AppShell._snack`, `LibraryScreen._snack`, `WorkbenchController._snack` (24),
`SearchScreen._snack`, `player.say` (autoplay, now playing, lyrics),
`DspAnalysis.say`, `grey_actions` `say`, `PlaylistActions` `say`, and the
Soulseek chat `_snack`. Because nearly everything goes through a wrapper, the
switch is mostly a handful of edits, then a pass over the wording.

**OS side (already there)**
- `lib/core/progress_notify.dart`: `ProgressNotifier` (job progress with
  Cancel, summary on finish), `postAlert`/`cancelAlert` (one-off cards with a
  tap target and one button), `NotificationRouter` (taps → screens).
- Channels (`maian_native` `ProgressNotifications.kt`): Downloads, Device
  Sync, Audio Analysis, Metadata Sync, Library Tasks, Task Results, Alerts.
  Also Stay reachable, Wake-ups, App updates, and the Soulseek status/alerts
  channels.
- `ProgressNotifier.appInForeground` **suppresses** the OS summary while the
  app is open, because the pill and toast show it. That has to be turned
  around.

### Sorting the messages

Each message falls into one of five kinds. Each kind gets one way to show it:

| Bucket | Examples | Goes to |
|---|---|---|
| **A. Job outcomes** | "$name Sync done · …", "Backup failed", downloads done, analysis done, offload progress, "Unpaired from Companion", "Connected to X" | OS. Most already have a `ProgressNotifier`, so the toast is a **duplicate**: delete it and let the summary show while the app is open. |
| **B. Errors** | "Couldn't save: …", "Export failed", "Qobuz error", "✗ Connection failed", playback errors | OS on a **Problems** channel (rename/extend Task Results), with a button that opens the right screen. |
| **C. Results of a tap** | "Plays next", "Added 12 tracks to queue", "Saved 3 songs", "Lyrics saved", "Copied to clipboard", "Playlist deleted" + **Undo** | OS on a new **Confirmations** channel: high importance (so it shows as a pop-up while the app is open) but silent. Every one uses the **same notification id**, so each replaces the last and they never pile up. Auto-dismiss after about 4 s (`setTimeoutAfter`). Undo is a button on the notification (see N2). |
| **D. Form errors** | "Please enter an IP address", "Invalid port", "Enter your API key first", "No tracks selected" | **Not a notification of any kind**: an error under the field, or a disabled button. A notification is the wrong place for these. |
| **E. Status text** | "Searching for Mai An Companion…", "Connecting to X…", "Exporting state…", "Querying Qobuz…", "Cancellation requested…" | Dropped, or moved into the job's progress notification (`stage()`) or the Stay reachable notification. Never posted as a separate card. |

Rules that apply to every notification:
- Every notification has a **title** (where it's from: "Library", "Sync",
  "Downloads", "Metadata", "Playlists"…) and a **body**. Today's messages are
  single lines, so each wrapper sets its own title.
- **Key-based replacement**: the same `key` replaces the earlier card
  (for example `sync`, `export`, `confirm`), so you never get a stack of cards.
- Android limits how many notifications an app may post (updates are dropped
  above roughly 5 per second; at most about 50 per app at once). Sharing one id
  for confirmations and keys for the rest keeps us well under both.

### Steps

- **N0 – One way in.** `lib/core/notify.dart`:
  `notify(Notice(kind, key, title, body, {action, undo}))` over
  `NotificationBridge`. The bridge gains a `channel` and a
  `timeoutMs`; native `showAlert` gains both, and the two new channels
  (Confirmations, Problems). The recording bridge used in tests covers it.
- **N1 – Wrappers.** Point the ~10 wrappers at `notify` with their area's
  title and the right kind (red/`WbTone.error`/`DspNoticeKind.error` →
  Problems; success → Confirmations or the job summary). After this step no
  toast is shown anywhere, and the call sites are unchanged.
- **N2 – Undo and other actions.** A one-off callback registry: `notify`
  stores the `undo` closure under an id, the button's target is
  `undo:<id>`, and `NotificationRouter` runs it (the closure expires with the
  timeout). Covers playlist Undo (`playlist_page.dart:920`) and Retry.
- **N3 – Form errors (D)** become field errors in `sync_hub` (IP and port),
  `assistant_settings`, and the selection checks in `library_screen`.
- **N4 – Message pass.** Go through each call site: delete the duplicates in
  A, cut E, and reword as title + body.
- **N5 – Remove the in-app layer.** Delete `toast.dart`, the `SnackBar`
  paths, the `ScaffoldMessenger` key in `main.dart`, and the pill's outcome
  morph (its live progress stays; see Q2). Remove `appInForeground`
  suppression from `ProgressNotifier.finish`.
- **N6 – When notifications are blocked (Q3: tell the user).** Checked at
  start and on resume: `POST_NOTIFICATIONS` denied, or
  `areNotificationsEnabled()` false, or the Confirmations or Problems
  channel set to none. When blocked, the app shows a
  **"Notifications are off"** card at the top of Home: one line on what
  you'll miss (download results, errors, Undo), with **Turn on**. Turn on
  asks for the permission while Android still allows that, and otherwise
  opens the app's notification settings (or that channel's settings). You
  can close the card; it comes back after an update, or the next time
  something would have been posted. Settings → Notifications keeps a
  permanent row saying which channels are off. Messages are not shown in the
  app instead.

### Risks
- Pop-ups for every tap could feel noisy. The user can turn the
  Confirmations channel down to silent in Android settings, and the shared
  id means there is never more than one.
- Android ≥ 14 may stop showing pop-ups for an app that posts them too often.
  The pass in N4 should leave only C messages a user would actually miss.

---

## R. Stay reachable: show the active connection

### Today
`ReachableService` (`Reachable.kt`) shows *"Your Mac can reach this phone"*
and one line: `sync.reachableStatus` + when it turns off, e.g. "Connected to
Studio Mac · direct · 4 ms · Turns off at 18:40". Dart pushes the string through
`mai_an/reachable` `setStatus`, but only when `sync` or `remote` notify, so a
change in round-trip time or path doesn't always reach it.

### Target

Collapsed:
> **Connected to Studio Mac** · 12:34 *(a timer counting from when it connected)*
> Remote · direct · 14 ms · until 18:40

Expanded (one line per fact):
- **Link:** Same Wi-Fi / USB cable / Remote, direct (hole-punched) / Remote,
  relayed via `relay.example` (our A6 relay or n0's)
- **Latency:** 14 ms (from the tunnel status)
- **This phone on:** Wi-Fi / Mobile data / VPN over Wi-Fi (from LinkWatch,
  `_net.net`); "metered" noted when the path is relayed over mobile data
  (the A5 cost notice)
- **Since:** 12:34 · **Last sync:** 2 min ago
- **Now:** Sending 3 songs ↑ / Receiving library changes / Idle
- **Turns off:** 18:40 (or "when you turn it off")

When it isn't connected, the title becomes *"Looking for Studio Mac…"* or
*"Can't reach Studio Mac"* with the reason (`searchDetail`), and the
notification gets a **Retry now** button (→ `probeOnce`).

### Steps
- **R1 – Structured status.** Replace the `setStatus(String)` call with
  `setInfo(Map)`: `{state, peer, link, path, rttMs, relay, net, metered,
  since, lastSync, activity}`, built in `sync_manager.dart` next to
  `reachableStatus`. Kotlin stores it as JSON in its prefs, so the tile can
  read it with no Dart running.
- **R2 – Notification layout.** `ReachableService.build()`: the title from
  `state` + `peer`; `setUsesChronometer(true)` + `setWhen(since)` so
  Android itself keeps the timer counting (no updates needed); `InboxStyle`
  lines for the expanded view; the Retry button when not connected.
- **R3 – Update rate.** Push on path events (`SyncPaths.tunnelEvent`,
  `networkChanged`), connect/disconnect, and transfers starting or ending;
  push the round-trip time every 30 s while connected. Send only when
  something changed, at most once every 5 s.
  `setOnlyAlertOnce` is already set.
- **R4 – Tile.** Subtitle "Direct · 14 ms" / "Looking…" instead of only
  "Until 18:40" (optional).
- **R5 – Wake-ups.** `Wake.kt` shows a similar notification while the phone is
  woken (the N3 gateway). Give it the same details (it shares R1's data).

---

## S. Media notification seek bar

**Symptom (Q1): the length is wrong.** That confirms defect 1 below: the
app's own slider uses the player's real length
(`PlayerController.duration`, `lib/player/player_controller.dart:176`, from
`controller.duration`), while the notification uses the length stored in the
library row. The two differ when the library row is wrong: a misread scan
(a variable-bitrate MP3 without the header that gives its length), or, since
4.5's one library, a length that came from another device's copy of the song
(a different encoding). Fix 1 is the fix; 2–4 are cheap and go in the same
change.

The defects, most likely cause first:

1. **The duration often doesn't reach the notification.**
   `AudioPlayerHandler.mediaItemFor` (`lib/player/audio_handler.dart:364`)
   takes the duration only from the queue entry's stored `duration`, which is
   missing from older queue entries, from streamed copies of songs on other
   devices, and from items with no database row. When it's null, Android draws
   no bar, or a bar that doesn't move. When it's wrong (the duration of a
   variable-bitrate MP3, misread at scan), the bar ends in the wrong place and a
   drag lands in the wrong spot. `_player.durationStream` (line 183) only calls
   `_changed()`; nothing ever puts the player's real duration into
   `mediaItem`. **Fix:** on `durationStream`, if the current item's duration is
   null or differs by more than 1 s, `mediaItem.add(current.copyWith(duration:
   d))` (the art is applied after, by `_withArt`, so it stays). Also update
   the queue's copy of the item, so a later `mediaItem.add` from
   `sequenceStateStream` doesn't put the old length back.
   **And at the source:** for a local file, when the real length differs
   from the library row by more than 2 s, correct the row's `duration`
   (it syncs to the other devices like any edit). The Library lists and the
   Mac then show the right length too.
2. **The position is paired with the wrong time.** `_transformEvent` passes
   `updatePosition: event.updatePosition` but no `updateTime`, so
   `PlaybackState` stamps it `now()`. Android projects the position forward
   from that time, so the bar is behind by however old the event was, and
   jumps at the next event. **Fix:** `updateTime: event.updateTime`.
3. **A stale clock base in the bundled audio_service.** `AudioServicePlugin.bootTime` is a
   `static final` read once at class load (`AudioServicePlugin.java:153`).
   Since `MaiAnApp`, Stay reachable and the wake-ups, the process can live
   for days, so any wall-clock adjustment (NTP) since then offsets every
   position. **Fix:** work out `updateTimeSinceBoot` on each call:
   `SystemClock.elapsedRealtime() - (System.currentTimeMillis() - updateTimeSinceEpoch)`.
4. **A notification seek goes around the controller.**
   `AudioPlayerHandler.seek` moves `_player` directly. The skips had the same
   problem and were fixed by routing them through `RemoteControls`. A seek from
   the notification, lock screen or car is never seen by `PlayerController`, so
   the app's own seek bar, the Mac's Now playing and the lyrics timing only
   catch up at the next event. **Fix:** add `seek` to `RemoteControls` and
   route it the same way.

**Check before and after**, with the Pixel attached: play a song whose
length is wrong and run `adb shell dumpsys media_session`. Its metadata
duration should change from the library's length to the real one. After the
fix, check a local file, a song streamed from the Mac, a seek from the
notification while paused and while playing, the lock screen, and a phone
that has run for a day with Stay reachable on.

---

## M. The Companion (Mac): in-page toasts → macOS notifications

### Today
- The Companion's page opens in the user's **browser**
  (`http://localhost:<port>/`); the `.app` from `tool/make_app.sh` is a
  launcher (`LSUIElement`, bundle id `lab.maian.companion`, ad-hoc signed).
- In-page messages: one `toast(text, {tone})` in `src/ui/core.dart:18`,
  about **230 call sites** (Search 26, player 22, Phone 19, Metadata 19,
  Library 16, Mac player 12, Settings 10, Household 9, Transfers 8, …).
  `post()` also toasts every server `error` by itself (`core.dart:31`).
- The server already has `os.notify(title, body)`: on macOS through
  `osascript display notification` (`src/os/os_macos.dart:170`), on Linux
  `notify-send`, and nothing on a machine with no desktop. Only the
  phone-app build uses it (`ui_server.dart:1885`). AppleScript
  notifications show as **Script Editor**, clicking one opens Script Editor,
  and they can't have buttons.

### Plan
- **M0 – A real notifier.** A small Swift helper, `MaiAnNotify`, built by
  `make_app.sh` with `swiftc` into `Contents/MacOS/` of the `.app`, using
  `UNUserNotificationCenter`. The notifications carry the Companion's name
  and icon, the same key replaces the last (`threadIdentifier` + request
  id), clicking opens the page at a route (`#transfers`, `#library/...`),
  and they can have buttons (Undo, Retry, Open). The server starts the
  helper once and sends it one JSON line per notice; button presses come back
  the same way. macOS asks for permission on first use. If the helper is
  missing or refused (running `maian` from a terminal, an old build), it
  falls back to today's `osascript`.
- **M1 – One way in.** `os.notify(Notice)` with the phone's five kinds
  (A–E) and the same fields (`kind, key, title, body, action, undo`).
  Linux: `notify-send` with the urgency set by kind and `--action` where the
  installed version supports it.
- **M2 – The page.** `toast()` becomes
  `notify({kind, key, title, body, action})` → `POST /api/notify` → the
  server → `os.notify`. Undo and Retry callbacks stay in the page under an
  id; a button press comes back to the page over the existing live channel
  and runs the callback, if the page is still open (otherwise the button
  opens the page). The automatic error message in `post()` becomes a Problems
  notification.
- **M3 – From the server.** Events that happen whether or not the page is open
  (a transfer finishes, the phone connects or goes away, a sync finishes, an
  update is ready, a backup fails) are notified by the server itself, not by
  the page when it notices. That needs a pass over `transfers.dart`,
  `live_link.dart`, `updates.dart` and `backup.dart`, and **dedup**: the page
  stops notifying what the server already did.
- **M4 – Message pass** as on the phone (N4): delete duplicates, cut status
  narration, form errors as field errors (DESIGN.md's `stateBox` and field
  rules), title + body.
- **M5 – Remove** `#toast`, its styles in `ui_style.dart`, and `toast()`.
  Add a rule in DESIGN.md: messages go through `notify()`, never in the page.
- **M6 – When notifications are blocked** (Q3): the helper reports the
  permission (`getNotificationSettings`). When off, the page shows the same
  "Notifications are off" card on Home, with **Open System Settings**
  (`x-apple.systempreferences:com.apple.Notifications-Settings.extension`).

### Server mode (decided 2026-12-12)
When the Companion runs as a **server** (the role set in Settings, 5.0 D2;
also any machine with no desktop), it **sends no notifications at all**:
`os.notify` does nothing, and `/api/notify` accepts and drops. The page
keeps no toast either; what matters is already shown in the page's own
state (the `stateBox`es, Transfers, Network).

---

## Open questions

All answered 2026-12-12 (see the top and M's server mode).

<details><summary>Original questions</summary>

- **Q1 (S).** What exactly is broken: no bar, a bar that doesn't move, the
  wrong length, or a drag that snaps back or lands in the wrong spot? With
  local files, streams, or both?
- **Q2 (N).** Does the activity pill count as an in-app notification? The
  proposal keeps its live progress (it's a control: tap to open the Download
  Dock / analysis) and removes only its outcome message.
- **Q3 (N).** When notifications are blocked: (a) say nothing and show a
  "Notifications are off" row in Settings that opens Android's settings
  (recommended, fits "OS only"), or (b) fall back to the old toast only then?
- **Q4 (N).** Should the Mac Companion's in-page toasts move to macOS
  notifications too, or stay as they are?
- **Q5 (N).** Bucket D (form errors as field errors, not notifications):
  agreed?

</details>
