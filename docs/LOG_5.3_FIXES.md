# 5.3 fixes: change log

What changed for `docs/PLAN_5.3_FIXES.md`, one row per change, so the iOS
line (Raul) can mirror it. Newest round on top.

**How to read "iOS":** the phone UI (`mai_an_flutter/lib`) and the friends
runtime (`mai_an_core`) are shared Dart, so iOS gets those changes when it
merges `ios/5.3`. Only native code (Swift, Kotlin, Podfile) or the Mac
Companion (`mai_an_mac`) needs anything more. A row says when it does.

## Round 1: Messages (2026-12-19)

Branch `ios/5.3`, commit "Friends messages: delivery states, WhatsApp-like threads (5.3 fixes round 1)".

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| C1 | Each outgoing item has a state: `sending`, `waiting`, `needs_update`, `refused` (with the reason in words), `delivered`. The friend's `messages` flag is true, false or null (null = not known yet: you can still write). Before this, the Companion's composer stayed disabled until the first hello. `bad_message` now counts as final. | `mai_an_core/lib/src/friends/chats.dart` (`chatState`, `chatRefusalText`, `item`), `runtime.dart` (toJson), `service.dart` | all | none (shared Dart) |
| C2 | A full inbox no longer drops messages silently. The cap is 5,000 per friend. At the cap the oldest read items go first; if none are read, the sender gets `too_many`, shown as "Their inbox is full." New items are ordered after the newest one even if they arrive in the same millisecond. | `store.dart` (`FriendInboxFull`, `inboxCap`, `_after`), `runtime.dart` (`_keep`), `listen.dart` | all | none |
| C3 | Messages carry `sent_at`, so the receiver shows the time the writer sent it, not when it arrived. If the writer's clock runs ahead, the time is capped at arrival. Older builds ignore the field. | `chats.dart` (`FriendText.sentAt`) | all | none |
| C4 | `chat/send` with `wait: false` returns at once and delivers in the background. New action `chat/retry` tries one friend again right away. | `actions.dart`, `runtime.dart` (`sendText`) | all | none |
| C5 | Paging: `chat` takes `limit` (20–5000, default 300) and answers `more`, so the pages can offer "Earlier messages". | `chats.dart` (`page`), `actions.dart` | all | none |
| C6 | Phone thread redone in a WhatsApp-like style. Day chips (Today, Yesterday, weekday, date). Bubbles grouped by sender with a small tail. Time and ticks inside the bubble: 🕓 sending, ✓ waiting, ✓✓ delivered, ⚠ amber for a problem. An "N unread" divider. A jump-to-latest button with a count. New bubbles slide in. Your message shows the moment you press send. Tapping a waiting or ⚠ bubble, or long-pressing any bubble, opens a sheet with what happened, Copy, Try again now and Delete. | `mai_an_flutter/lib/together/chat_page.dart` | Android, iOS | none: shared Dart. Uses the existing haptics `select` and `long_press`, which the I1 Core Haptics player already has |
| C7 | Phone composer: one rounded field with the song button inside it. The send button grows in when there is text. If sending fails, your text goes back in the box. The older-build banner shows only for a build known to be older. | `chat_page.dart` | Android, iOS | none |
| C8 | Companion thread rebuilt. Song cards showed up as presets because the page checked for `songCard` while the wire value is `song_card`; that's fixed. The pane is built once per chat and updated in place, so the scroll and the cursor no longer jump when a new state arrives. Same bubbles, day chips, ticks, unread divider and slide-in as the phone. Jump-to-latest with a count. "Earlier messages". A grow-in send button and the song button inside the field. Clicking a waiting or ⚠ bubble, or right-clicking any bubble, opens a sheet with the reason, Copy, Try again now and Delete. Sending shows your bubble at once (`wait: false`), and the "goes when they're online" toast is gone. | `mai_an_mac/src/ui/page_together.dart`, `mai_an_mac/src/ui_style.dart` (`.tg-*`) | macOS | n/a (Mac only) |
| C9 | Chat lists show a tick or ⚠ before the last line when the last message was yours (`last_state`). | `chats.dart` (`list`), `mai_an_flutter/lib/together/together_screen.dart`, `page_together.dart` | all | none |
| C10 | Tests: states, writer's time, paging, sending without waiting, refusals, a full inbox. Phone: `chatDay`/`hourMinute`. | `mai_an_core/test/friends_runtime_test.dart`, `mai_an_flutter/test/together_test.dart` | — | — |

Checks run: `mai_an_core` analyze clean, `dart test` 603 pass;
`mai_an_flutter` analyze clean (2 old infos), `together_test` passes;
`mai_an_mac` analyze clean, `dart test` 386 pass. Not yet seen on a Pixel
or on the Companion with a real friend.

Wire compatibility: everything added is optional (`sent_at`, `state`,
`more`, `wait`). Older builds ignore it, and older pages keep working.
