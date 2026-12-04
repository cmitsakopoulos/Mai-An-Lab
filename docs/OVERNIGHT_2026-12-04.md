# Overnight pass 2026-12-04: phone ↔ Mac link + Companion cleanup

Brief (from the user): investigate the macOS ↔ Android connection features,
find bugs and oversights, optimise, fix UI that makes things hard to use,
within an elegant framework. On the Companion: remove redundancies, improve
the UI, reduce bloat. Commit in stages; after each commit, a 45 min timer,
then continue. The user reviews in the morning.

This file is the working log (survives context compaction). Newest at the
bottom of each section.

## Git plan

- 4.3 was already committed by the user (0316add on `updates/github`).
- Overnight work on branch `overnight/link-polish`, cut from 0316add.
- The working tree has an uncommitted deletion of docs/HOME_SERVER_PLAN.md
  that is NOT mine: never `git add -A`; stage paths explicitly.
- Each stage = one commit, tests green (Mac `dart test`, phone
  `flutter test`), changelog under [Unreleased] when user-visible.
- No version bumps, no pushes.

## Status

- [x] Baseline tests: phone 1260 green, Mac 192 green
- [x] Branch overnight/link-polish off 0316add
- [ ] Survey: connection features (phone sync/, Mac server/live_link/p2p/usb)
- [ ] Survey: Companion UI (src/ui/*, ui_page, ui_style)

## Findings (candidate fixes)

Phone (sync_manager.dart):
- F1 Transfer dialog left open after the link drops: Download then queues
  0 and says "Queued 0 tracks". Fix: say the Mac is gone, re-offer later.
- F2 unpair() leaves an open transfer prompt and in-flight state.

Mac (server.dart):
- F3 `clients` keyed by ip|name: one phone over Wi-Fi, USB and remote = 3
  entries; only [0] is shown, so harmless but grows. Low priority.

Companion UI (demo at `dart run tool/demo.dart 8977`, shots via tool/shot.js):
- U1 Home: hero Now playing card + the mini player = two identical
  transports on one screen. Idea: hide the mini bar while the hero is in view.
- U2 Devices: the device cards' footer links (Health/Updates,
  Services/Received tracks) duplicate the tab row right below them.
- U3 Settings → Library & Files holds "To review" (a work queue of dedup
  decisions), not a setting. Belongs with Library/Metadata.
- U4 Settings toolbar shows "Pixel 8 · rev 1" (jargon).

## Done (commits)

- a446d0d Stage 1: F1/F2 (transfer dialog closes with the link, re-offered),
  phone LiveLink backoff resets only on hello, Mac fails calls of a
  replaced socket (F5). Tests: sync_manager_test +1, live_test +1.

- f4c119c Stage 2: U2 device-card stats are the links (div role=button;
  `.link` class name is taken by a step connector, used `.goes`), U5
  CORE_SVCS shared by sidebar + Mac card, U4 "Read from <phone>". Mac 193.
  User asked to skip the timer for stage 2 ("Move to Stage 2 immediately").

- ac12dd8 Stage 3: U3 To review is Library's 4th tab (#library/review),
  count on tab, phone inbox polled only while shown, inbox DOM rebuilt only
  on change. Mac 193.

- 1835e0d Stage 4: U1 Home hero drops its prev/play/next (mini player is
  the one transport; hero keeps a Queue button). Removed GLYPH/glyph, the
  `.np-ctl .ib` CSS. Mac 193.

More findings (survey after stage 4):
- U6 Companion self-update ("Companion X is out" on Home →
  #settings/selfupdate) is missing from Devices → Updates, which only
  covers the phone app + engine. The Mac card's Companion stat goes to
  settings/mac, not to the update.
- U7 Transfers tab shows a "Next check" badge even while the phone is Live
  (pokes make the poll moot).

## Next (in order)

- Stage 5: U6 Devices → Updates shows the Companion self-update (row/card
  linking to #settings/selfupdate or acting inline); Mac card's Companion
  stat goes there when an update exists. U7 hide "Next check" while Live.
- Then survey phone Companion & Sync screen (lib/settings/sync_hub.dart,
  985 lines), remote/usb UX. F3, O1 if worthwhile.

## Notes for the morning
