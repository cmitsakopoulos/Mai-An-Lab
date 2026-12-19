# iOS on 5.3: bring friends/5.3 to the iPhone

Started 2026-12-19. This is a working log. Every change iOS needs goes in
section 5 with an ID, and its status is updated there.

## 1. Goal and rule

The iPhone runs the same app as Android: the same screens, animations,
Settings layout and polish as `friends/5.3`. Code that stops that from
running on iOS is changed until it runs.

The merge follows one rule:

- **Look and behaviour:** `friends/5.3` wins. That covers screens,
  layout, motion, Settings structure and wording. Where Raul's iPhone
  branch has its own version of a screen, it is dropped. Any iOS need
  behind it is met inside the 5.3 design.
- **Platform plumbing:** Raul's iPhone branch wins. That covers Swift,
  Keychain, Files folders, background tasks, transcoding, notifications,
  the embedded Soulseek engine and the VPN route guard. `friends/5.3` has
  none of this for iOS, and rewriting it would waste working, tested code.
- **Where they meet in one file:** start from the 5.3 code. Add back only
  the iOS hooks the plumbing needs, behind `Platform.isIOS`, and never
  as a separate iPhone layout.

## 2. Branches as of 2026-12-19

| Branch | Base | Ahead of base | Notes |
|---|---|---|---|
| `friends/5.3` | 7bf29aa (v5.2.1 release) | 95 commits | All 5.2.2 and 5.3 work. The Dart code under `lib/` changes 79 files. |
| `origin/iphone/5.2.1-build-32` | 7bf29aa | 56 commits | Raul's iPhone line, last commit 2026-12-14. The Dart code under `lib/` changes 88 files; the Swift and .NET come on top (`soulseek_ios/`, `maian_native/ios`, `Runner`). |
| `origin/iphone/5.2-build-30`, `origin/rauldd-sys/iphone-integration` | older | n/a | Already contained in build-32. Ignore them. |

Since 7bf29aa, only small iOS fixes have reached `friends/5.3`, all by Raul:
Keychain items (33bf77f) and the `maian_p2p` friend endpoints.

**Work branch:** `ios/5.3`, cut from `friends/5.3` (4f690a0), with build-32
merged into it on 2026-12-19. Decided the same day: `ios/5.3` becomes the
one 5.3 feature branch for iOS and Android together. `friends/5.3` and
Raul's branch stay as they are until it replaces them.

## 3. What iOS is missing from 5.3 today

None of this is on the iPhone yet. Once merged, nearly all of it will
appear with no extra work: only a handful of lines in the new UI check
for Android, and they are listed in section 5.

- **Hub tab and household graph:** H1–H11, edge looks, riders, stale
  graph, two lenses, ring layout. Files: `network/household_graph.dart`,
  `hub_network.dart`, `graph_memory.dart`.
- **Together:** chats, song cards, friend sheets and the tab badge. Files:
  `together/*`.
- **Friends F0–F7 and P1–P2:** the Friends page, invites, safety code,
  shared playlists, cards, presets, taste, waiting states. Files:
  `settings/friend*_ui.dart`, `sync/friends_phone.dart`, `friend_link*.dart`.
- **Party:** `settings/party_page.dart`, `sync/party_phone.dart`.
- **Settings regrouped by task:** Listening, People & Devices, Library,
  Accounts, App. Also `groups.dart`, `settings_page.dart`,
  `settings_search.dart`, `sync_hub.dart`, and the Search and Jarvis gears
  that now open Settings plainly.
- **Downloads page, source capsule and calmer Search:** `downloads_page`,
  `ui/source_capsule.dart`, `household_downloads`, the `search_screen` and
  `search_toolbar` redesign, `search_cards`.
- **Playlists overhaul:** `playlist_sheets`, `browse_view`, card rows with
  big covers, "Add more", the step-by-step smart builder.
- **Shared UI pieces:** `anchored_menu`, `expandable_tile`, `media_row`,
  `frost`, `glass_search_bar`, `progress_banner`, long sheets no longer cut
  off at half the screen.
- **Haptics:** a pattern per action, a strength setting, and a picker per
  action (`core/haptics.dart`).

## 4. Trial merge results

On 2026-12-19, `git merge-tree friends/5.3 origin/iphone/5.2.1-build-32`
was run, then `flutter analyze` on the result in a temporary copy.

**19 files conflict, in 47 blocks of about 1,630 lines:**

| File | Blocks / lines | What collides |
|---|---|---|
| `lib/app_shell.dart` | 8 / 150 | 5.3 tab bar (Hub tab, Together badge, source capsule) against the iPhone dock (3 tabs with Jarvis, `dockMaterial`, pull up to reveal the mini player, `MiniPlayerPresence`) |
| `lib/downloads/download_dock.dart` | 3 / 291 | 5.3 `DownloadJobRow` against the iPhone `DownloadPill` plus the remote, Soulseek and artwork rows |
| `lib/soulseek/soulseek_ui.dart` | 5 / 320 | 5.3 changes against iPhone Soulseek sheets (`showSoulseekSheet`, `showSoulseekUserSheet`, `ResumeDirectDownloads`, `IPhoneSoulseekChoices`) |
| `lib/soulseek/soulseek_chat_ui.dart` | 2 / 139 | Chat UI on both sides |
| `lib/ui/activity_pill.dart` | 3 / 119 | 5.3: the pill is analysis only, downloads went to the capsule. iPhone: the pill also shows a downloads card |
| `lib/search/search_screen.dart` | 1 / 79 | 5.3 grouped result list against the iPhone Soulseek section with its route label |
| `lib/sync/settings_rpc.dart` | 2 / 77 | Haptic pattern fields and Stay reachable: the iPhone hides it with `!isIPhone` |
| `lib/library/playlist_page.dart` | 2 / 54 | 5.3 grey section against the iPhone `_MissingSection` and `playsOn` |
| `lib/settings/settings_page.dart` | 4 / 40 | 5.3 `hasFriends`/`hasParty` and the Hub pages against the iPhone `hasIPhoneSoulseek` and Soulseek Lab entry |
| `lib/downloads/download_queue.dart` | 1 / 26 | iPhone pause handling (`_catalogueTask`, `JobInterrupted`) |
| `lib/sync/remote_link.dart` | 1 / 16 | `MobileSecretVault`: 5.3 uses slots (Household, Friend), the iPhone uses a channel argument plus `.providers()` |
| `lib/settings/groups.dart` | 1 / 9 | Haptics info text |
| `lib/search/search_toolbar.dart` | 1 / 5 | Imports |
| `packages/maian_native/lib/maian_native.dart` | 1 / 6 | `showAlert` with `replyTo` (Together replies) against the iPhone version |
| `packages/maian_native/ios/Classes/RemoteIdentityStore.swift` | 3 / 21 | Both sides changed the Keychain accounts |
| `test/soulseek_test.dart` | 1 / 5 | n/a |
| `mai_an_mac/src/ui/mac_player.dart`, `page_transfers.dart`, `ui_server.dart` | 3 / 273 | Companion side: iPhone queue handover and transfers against the 5.3 Companion redesign |

**Analyzer: 1,484 errors.** Nearly all of them are in the conflicted files
or follow from them. Two files merge cleanly but are still broken:

- `lib/library/playlist_actions.dart:450–459`: both sides added `share`.
  The result has a duplicate definition and a wrong call.
- `lib/core/progress_notify.dart:94`: `replyTo` no longer exists once
  `maian_native.dart` takes the iPhone version.

The rest are missing symbols that the conflicted files will supply once
resolved: `downloads_page`, `source_capsule`, `auth_settings`,
`onboarding_wizard`, `iphone_*`, `companion_lab_page` and the
integration tests.

## 5. Change log

Fixes made after this merge on Android and the Companion (round by round, from
2026-12-19) are logged in `docs/LOG_5.3_FIXES.md`, with what iOS needs for each.

Statuses: **open**, **decide** (needs your call; see section 6), **doing**, **merged** (resolved in the merge commit, analyzer and tests pass, not yet run on an iPhone), **built** (written here, Swift syntax-checked only; Raul compiles and tests on an iPhone), **done**, **dropped**.

### M: merge (`ios/5.3`)

| ID | Change | Status |
|---|---|---|
| M1 | Cut `ios/5.3` from `friends/5.3` and merge `origin/iphone/5.2.1-build-32` into it. 19 conflicted files resolved | merged |
| M2 | `app_shell.dart`: the 5.3 shell as is (tab bar, Hub tab, badge, capsule). Raul's dock is gone: `iphoneDock`, `DockMaterial` glass, pull up to reveal, compact player slot, `test/iphone_dock_test.dart`. Kept: the iOS `home` notification route. The VoiceOver rule needs nothing, since the 5.3 mini player shows whenever something has played. `dock_material.dart` and `mini_player_presence.dart` stay in the tree, unused by the shell (D2) | merged |
| M3 | `download_dock.dart`: the 5.3 rows; Raul's `DownloadPill`/`DownloadSheet` dropped; kept his artwork guard (no direct fetch of provider-routed art on iOS). `activity_pill.dart`: the 5.3 analysis-only pill | merged |
| M4 | `soulseek_ui.dart`: the 5.3 layout, plus iPhone hooks: chat only when `communityAvailable` (always true on Android), the "update the engine/helper" notes, paused iPhone transfers get no action button but can be stopped, the engine's own message shown. `soulseek_chat_ui.dart`: the 5.3 tiles, with Raul's ended-session guard on every pushed page and his Browse a user row. `search_screen.dart`: the separate iPhone Soulseek section dropped (D3). **Still open:** show `IPhoneSoulseekTransfers` on the Downloads page and the iPhone route in the source capsule | doing |
| M5 | `settings_page.dart`, `groups.dart`: the 5.3 grouping; the iPhone Soulseek lab opens from Hub's Devices & Sync when configured; haptics text says iPhone on iOS. **Still open:** move the Soulseek account under Accounts, Files folders under Library | doing |
| M6 | `settings_rpc.dart`: the 5.3 haptic fields, hidden from iPhones until I1; Stay reachable behind `!isIPhone`, text points to Hub → Devices & Sync | merged |
| M7 | `playlist_page.dart`: the 5.3 page and footer; kept Raul's cold-Undo locals and `playsOn` for the grey sheet | merged |
| M8 | `download_queue.dart`: Raul's pause handling (`JobInterrupted`) plus the 5.3 saved count | merged |
| M9 | `remote_link.dart`: one `MobileSecretVault` with slots Secret, Household, Friend and `.providers()` on its own channel | merged |
| M10 | `maian_native.dart`: `showAlert(replyTo:)` and `takePendingReplies` go through `_invokeMobile`, so iOS gets them too. The Swift side of Reply is I4 | merged |
| M11 | `RemoteIdentityStore.swift`: one Keychain store with the pairing, household and friend accounts; existing items keep their account names | merged |
| M12 | `playlist_actions.dart`: the 5.3 `share` (friends) keeps its name; Raul's file share field became `shareFile` | merged |
| M13 | Companion: `mac_player.dart` keeps friends, party and Raul's kept-ahead fetch (`/api/play/keep`); `ui_server.dart` uses Raul's non-blocking snapshot push with the 5.3 duplicate-snapshot skip; `page_transfers.dart` the 5.3 page (the old phone downloads card moved to Search in 5.3). **Still open:** the iPhone route label ("via Mac Companion") on the Companion's Downloads view | doing |
| M14 | Tests: `soulseek_test.dart` uses the 5.3 `DownloadsPage`; `iphone_dock_test.dart` removed with the dock; Raul's folder test found the banner overlap fixed in I17; his finite-job test expects no history.json (5.3 B4), and the history.json write his refactor brought back into `app_download_host.dart` is removed again. `flutter analyze` clean; Flutter 1,578, core 601 and Companion 385 tests pass | merged |

### I: iOS gaps in 5.3 code

These remain even after a clean merge.

| ID | Change | Status |
|---|---|---|
| I1 | **Haptic patterns:** `core/haptics.dart:193` plays patterns natively on Android only, so iOS falls back to 4 plain taps. Add the `mai_an/haptics` `play` method in Swift with Core Haptics (`CHHapticEngine`), mapping the same primitives and strength, so the picker per action means something on iPhone. Update the Haptics info text (`groups.dart`, `settings_rpc.dart`): "Android only" is wrong once this lands (`HapticsPlayer.swift`, `CoreHaptics` in `maian_native.podspec`, `settings_rpc.dart`, Dart `haptics_test.dart` & Swift `CoreHapticsTests` verified on Xcode Simulator; real iPhone check pending) | merged |
| I2 | **Page transitions:** `ui/tokens.dart:215` gives iOS `CupertinoPageTransitionsBuilder`, a sideways slide, where Android has predictive back. Page motion looks different on iPhone (D1) | open (D1: keep the slide and swipe-back) |
| I3 | **Scroll feel:** Flutter bounces at the ends of lists on iOS and stops on Android. Graph, sheet and list motion tuned on the Pixel will feel different. Either accept it or set one `ScrollBehavior` in the theme (D1) | open (D1: one ScrollBehavior, no bounce) |
| I4 | **Friend notifications (Together T5):** Android has Reply, Play and Listen along actions, mute, and per-kind switches. iOS needs notification categories with a text-input action for Reply (`UNTextInputNotificationAction`), wired to `takePendingReplies` Built: Reply is a `UNTextInputNotificationAction` on message and song cards (`replyTo`), sent in the background as `friend_reply`, kept in UserDefaults for `takePendingReplies` when Dart isn't listening. Play and Listen along already used the card's action button. Compiled & tested on Xcode Simulator (`FriendNotificationsAndShareTests`, `recentResponses` capped at 32); real iPhone check pending | merged |
| I5 | **Friend invite links (`maian://friend`):** Android handles them in `FriendLinks.kt` (`mai_an/friend_links`). iOS has no handler. Add the URL scheme to `Info.plist` and a `mai_an/friend_links` handler in `SceneDelegate`, so links open the invitation preview Built: `CFBundleURLTypes` `maian`; `FriendLinks` in `SceneDelegate.swift` (cold start via `urlContexts`, warm via `openURLContexts`), attached in `AppDelegate`; same `take`/`pending` protocol and 32,768 cap; other URLs go to Flutter. `maian://pair` is QR-only, untouched. Compiled & tested on Xcode Simulator (`FriendLinksTests`, `FlutterDeepLinkingEnabled=false` in `Info.plist`); real iPhone check pending | merged |
| I6 | **Friends runtime on iOS:** `FriendLib` loads from `MaianP2P.framework`, which is optional in the iOS build (`MAIAN_IOS_P2P`). Without it the iPhone silently has no Friends, Together or Party. Make the framework part of every iOS build, built with the friend symbols (`maian_p2p/build.sh --ios`) Built: the Podfile adds MaianP2P to every build and stops `pod install` with a clear message if the framework is missing; `MAIAN_IOS_P2P=0` opts out for dev builds. Verified on Xcode: `Podfile.lock` updated, `build-framework.sh` + `RunnerTests` + Release arm64 IPA verify all 8 `maian_friends_*` exports; real iPhone check pending | merged |
| I7 | **Friends policy on iPhone:** iOS has no background service, so default iPhones to `invitationsOnly`, which the plan already describes. The Friends page and Hub should say why, the same way waiting states do | open |
| I8 | **Stay reachable:** Android only (`Reachable.kt`, Quick Settings tile). On iPhone, hide it everywhere it shows in 5.3: Hub → Devices & Sync, Settings search, the Companion's view of phone settings. Say "reachable while open or playing" instead | open |
| I9 | **Wake (push):** Android only (`Wake.kt`). Free sideloaded builds can't use push. Hide the wake option on iPhone. The Companion already waits for the phone to come back | open |
| I10 | **Sharing text** (invites, playlists): `friends_page.dart:573` calls `shareText` on `mai_an/app`, which iOS doesn't answer. The error is swallowed, so nothing happens. Add `shareText` to the iOS plugin. Raul's branch has `shareFile`, so reuse its share sheet Built: `shareText` on `mai_an/app` opens the share sheet (`FileShare.share(text:)`), true once it is up, like Android's chooser. Compiled & tested on Xcode Simulator (`FriendNotificationsAndShareTests`); real iPhone check pending | merged |
| I11 | **Device discovery:** Android uses a multicast lock and `defaultRouteIpv4` (`discovery.dart`). Raul's branch has `bonjourStart`/`bonjourStop`. Confirm 5.3 discovery and the Hub graph use Bonjour on iPhone and list the service types in `Info.plist` (`NSBonjourServices`) | open |
| I12 | **App updates:** `sync/app_update.dart` installs APKs on Android only. On iPhone, Settings → App → Updates should point to the GitHub release, or to an AltStore/SideStore source (see R2), and never show "Install" | open |
| I13 | **USB cable link:** Android only. On iPhone the wired route is USB Personal Hotspot plus manual IP. The Hub's cable edge look should show Personal Hotspot as wired, not as Wi-Fi | open |
| I14 | **Back button behaviour:** `app_shell.dart:772` and `library_screen.dart:216` call `moveTaskToBack` and ignore the result. Harmless on iOS. Leave it and note why | done (no change) |
| I15 | **Frosted surfaces:** `ui/frost.dart` (5 blurs) plus the H8 frosted sheet. Blur costs more on older iPhones. Check frame times on the oldest iPhone in use, and add a cheaper fallback if it drops frames | open |
| I16 | **Safe areas:** the 5.3 tab bar, source capsule and sheets were laid out on the Pixel. Check them against the iPhone notch, the Dynamic Island and the home indicator | open |
| I17 | **Banner over results (all platforms):** while a Soulseek search streams in, the 5.3 progress banner covered the first result rows, so they couldn't be tapped. Found by Raul's folder test during the merge. Fixed: `search_screen.dart` measures the banners (`SizeReporter`) and starts the results below them, easing the gap open and closed; the test taps the row for real again | done |

### R: release and distribution (GitHub only, sideloaded)

| ID | Change | Status |
|---|---|---|
| R1 | Unsigned IPA as a GitHub release asset, alongside the APK and the Companion. Add a step to `docs/RELEASING.md` (`scripts/build_ios_unsigned_ipa.sh`, `docs/IOS_SIDELOADING.md`, `docs/RELEASING.md`; Release arm64 `.ipa` built & audited on Xcode 27.2) | done |
| R2 | Optional: an AltStore/SideStore source JSON for each release, so sideloaded iPhones get updates in-app (`docs/altstore-source.json`, `scripts/update_altstore_source.py`; schema validated) | done |
| R3 | Check which entitlements survive free-account signing (no push, no multicast). Confirm nothing in 5.3 depends on them on iPhone (zero `CODE_SIGN_ENTITLEMENTS` / paid entitlements enforced in `build_ios_unsigned_ipa.sh` and documented in `docs/IOS_SIDELOADING.md` & `docs/RELEASING.md`) | done |

## 6. Decisions (all accepted 2026-12-19, as recommended)

- **D1. Motion on iPhone.** Should iOS keep its own page slide, swipe-back
  gesture and bouncing lists, or use exactly the Android motion?
  Recommended: keep the slide and swipe-back, because without swipe-back
  the iPhone feels broken. Match everything else, including scrolling,
  with one `ScrollBehavior`.
- **D2. Raul's iPhone dock.** Should it go? It hides the mini player while
  paused and reveals it with a pull up. Recommended: drop it for the 5.3
  tab bar. Keep only the accessibility rule that VoiceOver users always
  see the player.
- **D3. Where iPhone Soulseek lives.** Recommended: inside the 5.3 design.
  The route goes in the source capsule, transfers on the Downloads page,
  and the account under Accounts. No separate iPhone section in Search.
- **D4. Who does the merge.** Raul knows the plumbing side. Either he does
  M1–M14 on `ios/5.3`, or Claude does it and Raul reviews the plumbing
  parts. **Accepted:** Claude merges, Raul reviews the plumbing parts.
- **D5. One branch.** `ios/5.3` becomes the single 5.3 feature branch for
  iOS and Android.

## 7. Verification

- This Mac has only the Command Line Tools, not the full Xcode
  (`xcrun --sdk iphonesimulator` fails), so iOS builds can't run here. Do
  one of these: install Xcode (the iOS steps in `mai_an_flutter/README.md`
  pin Flutter 3.44.8, iOS 17 or later, CocoaPods), or have Raul build each
  stage.
- Each M or I item counts as done when `flutter analyze` is clean, the
  tests pass, and it has been checked on an iPhone. The Pixel still gets
  its usual check, so Android doesn't regress.
- Keep the iPhone test scripts from Raul's branch: `tool/apple_audio/test.sh`,
  `soulseek_ios/tests/*`, the simulator queue trials.
- **Stage 1 review & Xcode verification (2026-12-19):**
  - Plumbing review of `60c69194` found zero regressions across Swift, Keychain,
    notifications, Files folders, DownloadQueue, Soulseek hooks, and Companion;
    ported post-build-32 iOS container FLAC path recovery (`a0015fb7`,
    `cb94bd2d`, `e6a19067`) and removed the personal test name in
    `RunnerTests.swift` (`81339cca`).
  - Verified `f4c17218` (I4/I5/I6/I10) + I1 Core Haptics + R1–R3 on Xcode 27.2
    (iPhoneOS 27.2 SDK) + Flutter 3.44.8 + CocoaPods 1.17.0:
    - Chris's `f4c17218` Swift compiled with 0 errors and 0 warnings; added
      `FlutterDeepLinkingEnabled=false` in `Info.plist`, bounded
      `recentResponses` in `MaianNotifications` reply handling, `build-framework.sh`
      export verification, updated `Podfile.lock`, and `RunnerTests` coverage.
    - iOS Simulator XCTests passed (10/10 targeted: `CoreHapticsTests`,
      `FriendLinksTests`, `FriendNotificationsAndShareTests`, `MaianP2P`
      identity + 8 `maian_friends_*` exports, `DeviceHealth`).
    - `flutter analyze` clean (0 errors, 0 warnings); 198/198 affected
      Friends/haptics/iOS/Soulseek/Together tests passed (1,580 passed across
      full suite, 33 skipped; only pre-existing macOS golden/local-zip diffs).
    - Release arm64 unsigned `.ipa` built cleanly (`18,819,223` bytes) with
      device `arm64` IOS Mach-O slices (`Runner`, `App`, `Flutter`, `sqlite3`,
      `MaianDirect`, `MaianP2P` with all 8 `maian_friends_*` exports,
      `maian_native`), `maian` URL scheme, `FlutterDeepLinkingEnabled=false`,
      zero `_CodeSignature`, and zero `CODE_SIGN_ENTITLEMENTS`.
