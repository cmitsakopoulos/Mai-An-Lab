# 5.3 fixes: UI and behaviour on Android and the Companion

Started 2026-12-19, on `ios/5.3` (the one 5.3 branch). Folded into 5.3.0,
no version of its own.

## 1. Scope

- Bug fixes, rearranged UI, better buttons and new UI where what exists
  needs it. **No new landmark features.**
- Android and the macOS Companion. iOS is built by Raul on its own; it gets
  the shared Dart for free and reads `docs/LOG_5.3_FIXES.md` for anything
  else.
- Each round below is planned here first. Every change that lands is then
  written into `docs/LOG_5.3_FIXES.md`: ID, commit, files, platforms, and
  what iOS has to do (usually nothing: shared Dart).
- The audio-free and no-download-bridge rules (PLAN_FRIENDS, PLAN_5.3
  Together §2) still hold for everything here.

## 2. Round 1: Messages (C1–C10)

**Status (2026-12-19):** C1–C10 built, tested and committed; awaiting a
Pixel + Companion check with a real friend. Logged in `docs/LOG_5.3_FIXES.md`.

Friends chats look rough and don't say what happened to a message. Goal:
a thread that reads like WhatsApp (people already know it) and is honest
about delivery.

### What is broken today (found 2026-12-19)

| # | Where | Problem |
|---|---|---|
| B1 | Companion | Song cards are drawn as presets: the page checks `type === 'songCard'`, the wire value is `song_card`. |
| B2 | Companion | A new friend can't be messaged: `messages` is false until a `hello` fills their caps, and the composer turns off on false. The phone shows "older Mai An" for the same friend. |
| B3 | core | A full inbox (1,000 items from one friend) drops new messages but answers `ok`: the sender sees "delivered", the receiver never gets it. |
| B4 | core | A message to a friend whose build lacks messages waits for ever, shown only as "waiting to go". |
| B5 | core | Sending waits for the network: the send button spins through dial timeouts before the bubble appears. |
| B6 | both | No way to tell "sending now" from "tried and couldn't reach them", no reason shown for a refusal, no Retry. |
| B7 | core | A received message shows when it *arrived*, not when it was written (a message held for hours looks new). |
| B8 | Companion | Every state change rebuilds the open chat: the scroll jumps to the bottom while reading, and the composer can lose focus. |
| B9 | both | Only the last 300 items show, with no way to see earlier ones. |
| B10 | core | `bad_message` isn't a final refusal, so it would be retried for ever. |

### Stages

| ID | What | Where |
|---|---|---|
| C1 | Delivery states per outgoing item: `sending` (not tried yet), `waiting` (tried, not reached), `needs_update` (their build can't take it), `refused` + reason in words, `delivered`. `messages` becomes true/false/unknown (unknown = may write, the first delivery asks). `bad_message` final. (B2 core, B4, B6, B10) | mai_an_core |
| C2 | Inbox never drops silently: cap 5,000 per friend; when full, the oldest *read* chat items go first; if none are read, answer `too_many` so the sender sees it. (B3) | mai_an_core |
| C3 | Messages carry `sent_at`; the receiver shows the writer's time (clamped to arrival, for clock skew). Older builds drop the field. (B7) | mai_an_core |
| C4 | `chat/send` with `wait: false` queues and returns at once with the thread; delivery runs behind. New `chat/retry` tries one friend now. (B5, B6) | mai_an_core |
| C5 | Paging: `chat` takes `limit`, answers `more`. Pages offer "Earlier messages". (B9) | mai_an_core |
| C6 | Phone thread, WhatsApp-like: day chips (Today, Yesterday, Mon 15 Dec), bubbles grouped by sender with a tail on the last one, time and ticks inside the bubble (🕓 sending, ✓ waiting, ✓✓ delivered, ⚠ problem), "N unread" divider, jump-to-latest button with count, new bubbles slide in, the sent bubble shows at once. Tap a ⚠ or waiting bubble: a sheet with the reason, Retry now, Delete. Long-press keeps Copy/Delete. | phone |
| C7 | Phone composer: one rounded field with the song button inside, send button that grows in when there is text. Older-build banner only for a known older build. | phone |
| C8 | Companion thread: B1 fix, pane built once per chat (thread updated in place, scroll kept unless at the bottom, composer keeps focus), same bubbles, day chips, ticks, unread divider, click a problem bubble for reason + Retry/Delete, Earlier messages. | mai_an_mac |
| C9 | Chat rows (phone Hub Messages, Companion side list): tick or ⚠ before the last line when it was yours. | phone, mai_an_mac |
| C10 | Tests for C1–C5 in `friends_runtime_test.dart`. | mai_an_core |

### Not in this round

- **Read receipts to friends** (blue ticks). Decided against on 2026-12-17
  (PLAN_5.3 Together §4: read state stays inside the household). ✓✓ here
  means "reached one of their devices". Open question Q1 below.
- Replies/quotes, reactions, typing indicators, attachments: new features.

### Open questions

- **Q1.** Send read receipts to friends, WhatsApp style (with a switch to
  turn them off)? Needs a protocol message and a cap. Recommendation: not
  in 5.3; revisit after the two-household test.

## 3. Later rounds

Planned here as the user names them.

### Round 2: Companion Hub home (H5–H8), asked 2026-12-19

The Hub home scrolled as one long page: tiles, graph and inspector, then
"Playing now" and "With friends" below, partly under the mini player.

- **H5.** The Hub home doesn't scroll as a page. It reaches from the top bar
  to the mini player (or the window's bottom), like Messages (H3). The graph
  stays on the left, and the device inspector on the right scrolls inside its
  card. "Worth a look" moves into the right column, above the inspector. On a
  narrow or short window the page scrolls as before.
- **H6.** The Friends tile shows friend activity as short lines that roll
  through every few seconds with a slide: who is playing what, listening
  along, friend requests, new songs, playlists and presets from friends.
  With nothing going on it keeps its usual line.
- **H7.** "Playing now" (listen along) and "With friends" (songs, shared
  playlists, taste, presets) leave the Hub home and go to Party, as a
  "With friends" card under the guest party.
- **H8.** Phone Hub: unchanged in this round.

### Round 3: Companion Tools (T1), asked 2026-12-19

- **T1.** Tools › Metadata doesn't scroll as a page. It reaches from the top
  bar to the mini player (or the window's bottom). Only the parts inside it
  scroll: the track/lyrics/artist list (its column heads stay put) and the
  inspector on the right. The Lyrics batch and Artists run cards stay above
  and scroll inside themselves if long. On a narrow or short window the page
  scrolls as before.
- **T2.** Less clutter in Metadata. The view switcher (Albums & Tracks,
  Lyrics, Artists) moves up into the Tools tab row, where the description
  line was. Native selects and button rows become themed pill dropdowns:
  one "Albums · by artist" pill for show + sort, a "Show: …" pill in each
  list with counts per choice (replacing the count chips and the filter
  buttons), "Sort: …" in Lyrics, "From MusicBrainz/Qobuz" in Artists.
  Refresh becomes an icon button. One summary chip stays per view.
- **T3.** Developer builds of the Companion stop asking for the Mac
  password after every rebuild (so agents can rebuild and test unattended).
  A stable local signing certificate; logins and the household key kept in
  private encrypted files in dev builds, copied from the Keychain once.
  Releases unchanged. Also: the Companion no longer exits when a client
  hangs up while it is starting.
- **T4.** Tools consolidated. Four tabs (To review folds into Metadata as a
  "To review · n" button, with ‹ back), no description line. Transfers: one
  bar (drop zone, quality, Analyse, receive-folder pill), In progress only
  while something moves, history behind a "Sent/Received" pill. Updates:
  "Up to date" one-liners, history in its own column (5, Show all).
  Diagnostics: reports and connections left (brief reconnects folded),
  log right. Every tab fits the window; only the lists scroll.

### Round 4: Phone page titles (P1–P10), asked 2026-12-19

- **P1–P9.** Large titles that collapse on scroll, one top bar everywhere
  (built with another agent; see the log).
- **P10.** Unscrolled, the large title and the icons on the right share
  one row, centred on each other, so no height is lost to a title row of
  its own. Scrolling shrinks the row and the title in place.

### Round 5: Phone Hub (R1–R5), asked 2026-12-19

- **R1.** A compact, full-width friend activity card on top: one line at a
  time, rolling every few seconds, swipe to move on, tap for Friends.
  Hidden when empty. It also carries requests (Accept/Decline) and
  listening along (Leave, Stop, Hand over).
- **R2.** A floppy-disk mark instead of "You have this": green and filled
  with a check when the song is yours, red outline with a slash when not.
- **R3.** The network graph stays below the card; under it, four tiles two
  by two: Messages, Friends, Linked, Party, with badges and dots, a
  staggered entrance and a press effect.
- **R4.** Shared playlists, Songs you both have and Presets move from the
  Hub to the Friends page.
- **R6.** The tiles show only an icon and a title; the detail line is read
  to screen readers only.

### Round 6: Hub destinations, fewer rows (S1–S6), built 2026-12-19

Clean up the pages the Hub opens (Friends, Linked/Devices, Party): fold
rows that are really one choice into dropdowns.

- **S1.** Friends › Add a friend: Invite someone, Scan their invite and
  Paste a link become one "Add a friend" row with a dropdown. The Hub's +
  button opens the same dropdown.
- **S2.** Friends › Notifications: five toggles become one "Notify me
  about" row ("Everything" / "3 of 5") with a ticked list.
- **S3.** Invite dialog: the 1 day / 7 days / Until turned off chips become
  a dropdown.
- **S4.** Party: the plain Material "Ends after" dropdown becomes the
  themed one.
- **S5.** Linked › Connection: Scan QR code, Open the computer's page,
  Manual IP and Unpair fold into one "More" dropdown; Companion Sync and
  Soulseek stay as rows.
- **S6.** Picker rows (Keep files here as, Keep at most, Heavy jobs away
  from home, Turn off after, battery, Ends after) open a dropdown anchored
  to the row instead of a bottom sheet.

### Round 7: Settings mop-up (M1–M8), built 2026-12-19 except M7 (waits on the Qobuz/Deezer decision)

A pass over the main Settings list: remove what is duplicated or never
used, fold row groups into dropdowns (the S2 pattern).

- **M1.** Database › Compute Pipeline (Commence/Continue, Recompute All,
  Recompute PCA, Cancel) repeats Audio › Acoustic Index (Analyse N, Rebuild
  All, Cancel, Auto-analyse). Keep it in Audio only; Recompute PCA moves
  there into a "More" dropdown. The "interrupted" message points to Audio.
- **M2.** Database › Library Index and Wipe DB say nearly the same thing.
  The three wipes become one red "Reset…" row with a dropdown (Library
  index / Acoustic features / Everything); each still asks first. With M1,
  that is the whole page, so it moves into Advanced as a "Reset" section
  and the Database entry leaves the list (12 entries → 11).
- **M3.** Advanced › Cache: the two clear rows become one "Clear cache"
  dropdown (Artwork / Previews / Both). Raw Configuration (a 15-line
  editor always open) goes behind an "Edit config.toml" row that opens it
  full-screen.
- **M4.** Appearance › Library Views (5 toggles) and Search Landing (5
  toggles) each become one row ("4 of 5") with a ticked dropdown.
- **M5.** Appearance › Assistant ("Show Jarvis in the Hub", alone in its
  section) moves to the Assistant page, next to turning Jarvis on.
- **M6.** Audio › "Active Track Boost" (a read-out row) becomes the
  subtitle of the Dynamism row: "+2.1 dB on this track".
- **M7.** Accounts › Qobuz Developer API Keys (rarely touched) goes behind
  a "Developer keys" row inside the Qobuz section.
- **M8.** About › Core Features (a feature list, which the README has)
  goes. Project, Soulseek engine licence and Credits stay.

Open question: the per-section Save buttons (Save Qobuz, Save Deezer, Save
Soulseek, Save API Key, Save Server, Save Directive) could save when you
leave the field instead. That changes when logins are checked, so not in
this round unless wanted.

### Round 8: Qobuz and Deezer removed (X1–X10), built 2026-12-19

Both services are taken out of every app for ToS compliance; see the log.

### Round 9: Search polish (U1–U2), built 2026-12-19

- **U1.** The Search source menu gets an "Upcoming" row marked "In
  development", on the phone and the Companion. It does nothing yet.
- **U2.** Phone tab switches: the old tab fades out first, then the new one
  fades and lifts in, so the large titles stop overlapping.

### Round 10: Settings mop-up 2 (W1–W10), approved 2026-12-20

- **W1.** Soulseek page owns everything about Soulseek: "Use Soulseek",
  the login, and a new Downloads section with "Download on" (moved from
  Storage) and "Default quality" (moved from Storage).
- **W2.** Storage keeps only the two folders.
- **W3.** A reusable "More options" disclosure for rarely touched rows:
  Soulseek client version, Advanced's config.toml editor. Search opens it.
- **W4.** Backup lives in one place: Advanced › Backup › "Backup &
  restore" (Save, Restore, Send to the computer). The Sync hub's Library
  State Backup card goes.
- **W5.** Advanced: Cache and Raw Configuration become one Maintenance
  section.
- **W6.** Appearance: Navigation and Views merge into one "Pages" section;
  "Glass & color".
- **W7.** Hub list: "Accounts" group becomes "Services" (Soulseek, Jarvis).
- **W8.** Sentence case and plain names everywhere (Jarvis, Web research,
  10-band equalizer, Haptic feedback, Unpair device, …).
- **W9.** Companion sync rows: "Ask before receiving from the computer"
  with a subtitle saying what Off does.
- **W10.** Companion Settings: Downloads and Discovery merge into one
  "Online" group (phone links to either land there); the logins badge
  says Set / Not set instead of "n of 3 set".

Deferred, not approved: settings pages as real routes, segmented buttons,
live status on hub rows, an Appearance preview card, Haptics in Audio.

## Round 11: Network graph fixes (2026-12-20)

- **G1.** Ghost "Phone" in the network: the Companion ignores requests
  that don't name a device.
- **G2.** Link labels in the graph stay between the two devices.
