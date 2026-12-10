# Handoff: 5.0, the home server (updated 2026-12-10)

For an agent picking up Mai An with no earlier context. Read this whole file
first, then the files in **Read next**, in that order.

## Where things stand

- **Released: `v4.5.0`** (2026-12-07). `master` is at `43485a5`, tagged and
  published on GitHub with its five assets. 4.5 made one library on every
  device: the same catalogue (songs, tags, playlists, plays, analysis) on the
  phone and the Mac, newest change wins per field, audio files per device
  (a missing one shows grey and can be downloaded).
- **Current branch: `server/5.0`**, cut from `master`, pushed to
  `origin/server/5.0`. All 5.0 work happens here, one step per commit,
  logged in `docs/PLAN_5.0.md`.
- **Built: stages A, B, B2, C, C2 and D** (last: D.5 Free up space,
  `af36a45`). Linux/Docker never run on a real machine; many steps are
  not yet checked on the Pixel (each row says).
- **Next: stage D2**, broken down in `docs/PLAN_5.0.md` ("Stage D2
  breakdown", decided with the user 2026-12-10): roles (Companion or
  server; nothing plays on a server), devices that connect on their own,
  one rule that picks a copy, byte-range serving, streaming with a cache
  on the phone and the page, the quality and plays-on buttons in Now
  playing, Keep from the cache, playing on a Companion from the phone.
  Start at D2.1. Its "What exists" section lists the code to build on.
- Test counts after D.5: core 275, Mac 254, phone 1298 (+6 skipped). The
  phone's analyzer shows 2 old `onReorder` deprecation infos; that is
  expected.
- `docs/HOME_SERVER_PLAN.md` was removed (the user's call); PLAN_5.0.md
  replaces it. The old plan is in git history before the D.4 docs commit.

## What 5.0 is

A Linux machine (or a Mac) at home runs `maian` headless and always on. It
is one more peer in a **household** of devices that share one catalogue. It
keeps most of the music, streams songs to devices that don't hold them, and
does work for the phone (search, download, analysis behind its own VPN) as
**jobs** that sync. The phone and the Mac keep working without it.
Windows is out for now. Details, decisions and stages A–G are in
`docs/PLAN_5.0.md`.

**Stage A (done) was**: groundwork on the Mac with no visible change (an
OS layer, an in-page folder browser instead of native pickers, ffmpeg for
covers instead of `sips`, `package:path` plus an audit of every path
containment check, retries on rename/delete, "Mac" → "computer" in the UI,
CI on Linux and macOS). Its inventory is in `docs/CROSS_PLATFORM_PLAN.md`
("What is tied to macOS today", and "Phase 0"); **skip every Windows part**.
That inventory was written at `16a0353` (4.1.0): its line numbers are stale,
so find the places again (`grep -rn "Platform\.is" mai_an_mac mai_an_core`).

## Read next

1. `docs/PLAN_5.0.md`: the plan you are building. Decisions, shape, stages,
   open questions.
2. `docs/RELEASING.md`: branches, versions, the link protocol, how a release
   is made.
3. `docs/CROSS_PLATFORM_PLAN.md`: the code inventory and Phases 0–1 (Linux).
4. `docs/PLAN_4.5.md`: the sync model (sections "The change log", "Applying a
   change", "The guard: convergence tests") that 5.0 builds on, and the step
   log format to copy (a table: step, what, status, commit, notes).
5. `docs/PLAN_4.6.md`: folded into 5.0 as stages E and F; its steps L1–L2,
   S1–S4, H1–H3 are referenced from PLAN_5.0.
6. `CHANGELOG.md`: what users were told, and the voice to write in.

## The repository

| Folder | What | Tests |
|---|---|---|
| `mai_an_flutter/` | The Android app (Flutter). Package `mai_an_lab`. | `flutter test`, `flutter analyze` |
| `mai_an_mac/` | The Companion: the Dart program `maian` (`cli/maian.dart`, `src/`). Its UI is HTML/JS kept in Dart strings under `src/ui/`, served by `maian` and shown in a Mac window, so it is already a web page. | `dart test`, `dart analyze` |
| `mai_an_core/` | Shared Dart: catalogue, schema, the sync engine (`lib/src/sync.dart`, `sync_link.dart`, `sync_schema.dart`), adoption, tags. | `dart test` (includes the multi-device convergence test) |
| `maian_p2p/` | Rust, iroh 1.5: the remote link (`src/tunnel.rs`). `build.sh --mac` / `--android`; `--linux` is to be added in stage B. | |
| `soulseek_engine/` | .NET: the Soulseek engine, a separate Android APK. `./build.sh --release`. | |
| `tools/` | State backups and offload caches (data, not code). | |

Useful tools: `mai_an_mac/tool/demo.dart` + `tool/shot.js` render the Mac
pages with demo data for screenshots; `tool/live_rpc_check.py` checks the
live link against the user's Pixel; `tool/make_app.sh` builds the Mac app
(`--install` for the user's dev copy, `--release` for GitHub).

## Rules (binding, from the user)

- **Tooling:** `export PATH="$HOME/flutter/3.44.8/bin:$PATH"` for `dart`
  and `flutter`. Don't chain `flutter analyze` with `&&` (it exits non-zero
  on infos). `dart format mai_an_mac/test` rewrites the unrelated
  `covers_test.dart`: revert it with `git checkout`.
- **Stage explicit paths only.** Never `git add -A` or `git add .`.
- **Never print, read out or quote `mai_an_flutter/android/key.properties`**
  (the signing password). Build scripts read it; you don't.
- **No tag, push, publish or release unless the user says so.** Ask before
  anything that leaves this machine.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Run `dart format` only on files you touched.
- **Keep the step log** in `docs/PLAN_5.0.md`: one row per step with its
  commit, what was checked, and what was decided.
- Replies to the user are short and lead with the result.
- **You own the UI**: design it yourself, then show it. UI text uses plain
  words (no jargon like "peer", "RPC", "relay node" on screen).
- **Parity:** the Mac may do anything the phone's UI can, with the same
  confirmations and no extra restrictions. The same holds for the server's
  page.
- **Soulseek stays on the phone** (fail-closed VPN, never lingering online,
  always visible while online) unless the user reopens it (PLAN_5.0 Q2).
- Don't bring back an opt-out for the shared catalogue: only *where files
  live* is a choice.

## Versioning

- **The next release is `5.0.0`.** It is a major release: households change
  pairing, and the link protocol will be bumped with a raised minimum.
- **No release until 5.0 is fully tested on real machines**, the user's
  decision. Don't bump versions or move changelog entries until the user
  asks for the release. Current versions: app `4.5.0+14`
  (`mai_an_flutter/pubspec.yaml`, `lib/core/app_version.dart`), Mac `4.5.0`
  (`mai_an_mac/pubspec.yaml`, `appVersion` in `src/server.dart`). The build
  number after `+` must go up with every APK release (next: `+15`).
- **Link protocol is 3** on both sides (`kLinkProtocol`/`kMinMacLink` in
  `mai_an_flutter/lib/sync/link_protocol.dart`; `linkProtocol`/`minPhoneLink`
  in `mai_an_mac/src/server.dart`). Bump both in the same commit when a wire
  change would confuse the other side's previous release.
- **User-visible changes** get an entry under `## [Unreleased]` in
  `CHANGELOG.md` as they land.
- **A fix for 4.5** goes on its own branch from `master` (`fix/4.5.1`) and
  ships as a patch only when the user says; merge it into `server/5.0` too.
- If `server/5.0` lives for weeks, merge `master` into it rather than letting
  them drift.

## Devices and checks

- The user's phone is a **Pixel 8** on the release key (certificate SHA-256
  `aacd6f0d…cb426f16`). To send a build: `flutter build apk --release` in
  `mai_an_flutter`; the user's installed dev Companion watches that folder
  and offers it to the phone.
- A step is done when its tests pass, the analyzers are clean, and (for
  anything visible or on the link) the user has checked it on the Pixel or the
  Mac. Say plainly what was and wasn't checked on a device.
- Test counts at `v4.5.0`: core 253, Mac 205, phone 1289 (+6 skipped).

## Open questions to bring to the user when their stage comes

From `docs/PLAN_5.0.md`:

- **Q1 test machines** (before stage B): what Linux hardware; a Linux VM or
  Docker on the Mac until then.
- **Q2 Soulseek on the server** (stage G).
- **Q3 smaller copies through a relay** against "downloads keep the original
  file" (before streaming over the internet; D2 targets LAN and USB).
- **The Duplicates exemption** (D.4): the page's Duplicates tool deletes
  phone copies with `duplicates: true`, which skips the last-copy check
  (the song keeps another file). Not yet confirmed with the user.
- **Q4 one Qobuz/Deezer login used from two places at once** (before stage E).
- **Q5 PLAN_4.6 folds into 5.0** with no 4.6 release (assumed; confirm).

## Still deferred from 4.5

- A4 and A9: the phone still reads through compatibility views (a refactor
  with no visible effect).
- Grey songs show placeholder artwork (needs a link request for covers).
- Smart playlist fills still run on the phone.
