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

## Next (in order)

- Stage 3: U3 move "To review" (data-block=inbox, page_library_files.dart
  drawInbox) from Settings into Library as a tab; renderLibraryFiles is only
  called from renderSettings today.
- Stage 4: U1 Home hero vs mini player.
- Then survey more: Transfers tab, Updates tab, phone Companion & Sync
  screen (lib/settings/sync_hub.dart), remote/usb UX.

## Notes for the morning
