# Plan: first run and one-download install (5.3.0)

Status: approved 2026-12-20 (decisions D1–D5); built 2026-12-20 (O0–O9, C1–C3, see LOG_5.3_FIXES "Onboarding"), awaiting a fresh-install run on the Pixel and the Mac. Ships in 5.3.0, before Mai-An is promoted
publicly on GitHub.

## Goal

A new user downloads **one file: the Mai-An APK.** Everything else is
offered from inside the app at the right moment, explained in plain words,
and recoverable when it goes wrong:

- the Soulseek engine (installed by the app, now or later);
- the permissions (asked when they're needed, with the reason first);
- a Mac or another device (paired from the app);
- updates for the app and the engine.

The Soulseek engine **stays a separate app.** We looked at bundling it
again on 2026-12-20 and decided against it. A separate process keeps the
VPN lock and the deliberate disconnects simple and safe. The cost is one
more install, which this plan makes the app do for the user.

## What exists today (Android)

| Piece | Where | State |
|---|---|---|
| First-run check (`.onboarded`) | `lib/onboarding/onboarding.dart` (`needsOnboarding`, `finishOnboarding`) | works |
| Wizard | `lib/onboarding/onboarding_wizard.dart` | an old 3-slide dialog from the Flet app. "Dual-Platform Studio Music Hub", buttons in capitals, 10 px text, Jarvis as a start page. On iPhone it has a Soulseek slide; Android has none. No pairing, no notifications. |
| Permissions | `lib/main.dart` `_requestPermissions()` | asked **all at once on every cold start**, before the wizard shows: notifications, audio, storage, then the all-files Settings page. A new user gets a wall of system screens with no explanation. |
| Engine install | `lib/sync/update_check.dart` `installEngine()`, `lib/sync/app_update.dart`, `AppUpdates.kt` | fetches the engine APK from the matching GitHub release, checks the SHA-256 and the signer, installs through PackageInstaller. Entry points: Settings → Updates, and the Soulseek block "engine missing". |
| Install permission | `AppUpdates.kt` `canInstall`, `openInstallSettings`; `app_update.dart` `resumed()` | works, but the user meets Android's "Install unknown apps" screen without being told why. |
| Updates | `update_check.dart` | app + engine together ("Update now"); the engine only when installed (Soulseek is opt-in). The Companion can offer both over the link. |
| Soulseek set-up | Settings → Soulseek | account, share folder (the network's rules require one), VPN. Not part of any first-run flow. |

## The new first run

A full-screen flow (a route, not a dialog). Each step has one main
action, a quiet **Skip / Later**, and Back. Nothing in it is required
except finishing. Everything skipped stays reachable later (see
"Later is findable").

1. **Welcome.** What Mai-An is, in one sentence, and three short lines
   (your library, Soulseek through a VPN, your devices together). One
   button: Get started.
2. **Your music.** Choose the music folder (the folder browser we have).
   The storage permission is asked **here**, after a line on why ("to
   read and index your music"). All-files access only if the chosen
   folder needs it.
3. **Your devices.** "Have a Mac with Mai An Companion?" Pair now (the
   existing QR/code pairing) or Skip. One line on what pairing gives you.
4. **Soulseek** (Android; the iPhone keeps its own choices slide, restyled).
   - What it is, in two lines.
   - The rules, in plain words: it only goes online through a VPN; it
     goes offline on purpose when the VPN changes or nothing is
     downloading; you share a folder back, as the network requires.
   - Why it's a separate small app: so the VPN lock covers only Soulseek.
   - **Install now** or **Later**.
   - Install now: a short note on Android's "Install unknown apps"
     permission → open that setting → come back and continue on its own →
     download with progress → Android's install prompt → done.
   - Then, optionally in the same step: Soulseek account (sign in or
     create) and the share folder. Skippable; Search asks again when
     you first pick Soulseek.
   - Any failure ends in "Couldn't install the engine. You can try again
     from Search or Settings." and Continue. It never blocks the flow.
5. **Notifications.** Why (downloads, Soulseek online/offline, friends),
   then the system prompt.
6. **Make it yours.** Accent colour and start page (Library, Search,
   Hub). Finish.

Style: today's app look (SurfaceTones, sentence case, our type sizes),
the same motion as the tab fade, Reduce Motion respected, works in
landscape and with large text.

## Robust install and update

- **Resumable download.** An interrupted engine or app download continues
  with an HTTP Range request instead of starting over; the hash is
  checked at the end.
- **Clear states.** Downloading (with %), Waiting for Android, Installed,
  Failed (why, in words) → Try again. No silent stuck state when Android
  cancels the prompt, Play Protect intervenes, or the user leaves the app.
  Leaving and coming back picks up where it was.
- **Two sources.** GitHub first; if it can't be reached and a Mac is
  paired, the Companion's copy over the link (it already serves it).
- **Version match.** The engine from the app's own release, else the
  latest; never an engine older than the installed one.
- **Updates.** Unchanged rule: "Update now" brings the engine along only
  when it's installed.

## Later is findable

If the user said Later or the install failed:

- choosing the Soulseek source in Search shows one calm card, "Install
  Soulseek", that runs the same flow (install → account → share folder);
- Settings → Soulseek starts with the same card;
- Settings → Updates keeps its "Install Soulseek engine" row.

No nagging: no repeat prompts, banners or notifications about it.

## Stages

| Stage | What | Main files |
|---|---|---|
| O0 | Permissions out of `_requestPermissions()`: on first run the flow asks; on later starts only what's missing **and** needed, never the all-files page on every cold start | `lib/main.dart` |
| O1 | The new flow's frame: full-screen route, steps, Back/Skip, progress, saved choices; `.onboarded` logic kept | `lib/onboarding/*` |
| O2 | Steps 1–3 and 5–6 (welcome, music, devices, notifications, make it yours) | `lib/onboarding/*` |
| O3 | One "Install Soulseek" controller shared by onboarding, Search and Settings: permission note → settings → resume → download → install → state | `lib/sync/update_check.dart`, `app_update.dart`, new `lib/soulseek/engine_setup.dart` |
| O4 | Resumable download, Companion fallback, clear failure states | `app_update.dart`, `AppUpdates.kt` |
| O5 | Step 4 (Soulseek) using O3, with the optional account and share folder | `lib/onboarding/*`, `lib/soulseek/*` |
| O6 | "Later is findable": Search source card, Settings → Soulseek card | `lib/search/*`, `lib/settings/*` |
| O7 | iPhone: restyle its Soulseek slide in the new frame (logged for Raul) | `lib/onboarding/*` |
| O8 | README Install section: one download; the engine comes from the app | `README.md` |
| O9 | Tests: flow order, skip paths, install states (fake installer), resume; a fresh-install run on the Pixel (wipe app data) | `test/*` |

Each stage is logged in `LOG_5.3_FIXES.md` (new section "Onboarding")
and in CHANGELOG [Unreleased].

## Before going public (checklist, beyond onboarding)

Not part of the stages above, but worth a pass before promoting:

- A fresh install with **no Mac, no network, no VPN** reaches the
  Library without errors or scary messages.
- Companion first run (`page_home.dart` "no music folders") reads as well
  as the phone's.
- README: screenshots current, Qobuz/Deezer removal notice, the Soulseek
  rules and licence notes, the iOS sideload line.
- Release assets: the names in RELEASING.md, checksums, the engine APK
  present (the app's install depends on it).
- The 6 failing `companion_transport_test` cases fixed (iPhone, Raul).

## Decisions (2026-12-20)

- **D1. Soulseek set-up is optional.** Step 4 only offers the engine
  install (Install now / Later). The account and the share folder are
  asked the first time the user picks Soulseek in Search, never in the
  first run. Someone who only wants the household and friends never
  meets Soulseek set-up.
- **D2. All-files access stays.** Without it, reading and saving music
  breaks. It's asked in step 2 (Your music), after one line on why. On
  later starts, only if it's missing: the app explains first, then opens
  the setting. No more unexplained Settings page on every cold start.
- **D3. 5.3.0 is the first real release.** Everyone sees the new first
  run once, existing users included; their current folder, accent and
  start page are pre-filled. The flow is short, with breathing space and
  plain, professional text. A feature is mentioned only if it needs
  setting up. Everything else is covered by two links on the welcome and
  last screens: the GitHub repository
  (https://github.com/cmitsakopoulos/Mai-An-Lab) and the project page
  (https://cmitsakopoulos.github.io/projects/mai-an/).
- **D4. The Mac Companion gets its own first run in this round** (stages
  C1–C3 below).
- **D5. Start page:** Library, Search or Hub, offered as optional. Every
  step can be skipped at any point, and so can the whole flow ("Skip
  set-up" on every step, which keeps the defaults).

### Changes to the flow above

- Step 1 (Welcome): one sentence on what Mai-An is, the two links, Get
  started and Skip set-up. No feature list.
- Step 4 (Soulseek): install only. The account and share-folder part
  moves to Search (O6).
- Step 6 (Make it yours): accent and start page, both optional. Finish
  shows the two links again ("Learn what else Mai-An can do").

## Mac Companion first run (D4)

Today the Companion's Home shows cards one by one: "Add your music"
(dismissed per browser), "Pair your phone" (PIN and QR), and
"Notifications are off". The new first run replaces them on a fresh
install with one calm, full-page flow in the control page. Done is
remembered by the Companion, not the browser.

1. **Welcome:** one sentence, the two links, Get started / Skip set-up.
2. **Your music:** add a folder or drive (the existing picker), or Skip.
3. **Your phone:** the PIN and QR to pair, which advances on its own
   once a phone pairs; or Skip.
4. **Notifications:** why, then Open System Settings; skipped if already on.
5. **Done:** the two links, then the Companion's Home.

| Stage | What | Main files |
|---|---|---|
| C1 | First-run state on the server (`/api/firstrun`, saved in its data dir; existing installs see it once on 5.3.0, D3) | `mai_an_mac/src/server.dart` |
| C2 | The flow in the control page; the Home cards stay for later (after Skip) | `mai_an_mac/src/ui/page_home.dart`, new `src/ui/page_welcome.dart`, `ui_style.dart` |
| C3 | Tests: state saved, skip, the pairing step advancing on its own | `mai_an_mac/test/*` |

## Open questions (answered, see Decisions)

1. **Soulseek account in onboarding:** include sign-in and share folder in
   step 4, or only install the engine and leave the account for the first
   Soulseek search? (Proposal: optional in step 4, asked again in Search.)
2. **All-files access:** keep asking for it, or only when the chosen
   folder can't be read with the audio permission alone? (Proposal: only
   when needed.)
3. **Existing users** on 5.3.0: show nothing, or a one-time "What's new"
   with the Soulseek install card if the engine is missing? (Proposal:
   nothing; the Search card covers it.)
4. **Mac Companion onboarding** in this round too, or after 5.3.0?
5. **Start page options:** Library, Search, Hub. Anything else?
