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
