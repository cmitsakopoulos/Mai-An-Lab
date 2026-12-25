# Tasks

Working list for the player fixes after build 70. In order.

## Now: "Unknown" and nothing plays

After a restart (an update, a crash) the phone puts a remembered "playing on
the computer" ahead of the listener. It hides its own song and ignores play and
taps until the computer answers. With no computer in reach it never lets go.
It was already in build 69; updating only set it off.

- [x] Show the phone's own song until the computer is heard from
- [x] Let go after 3 s when the computer says nothing plays there
- [x] A tap on a song, or play, always plays something
- [x] The same for a song streamed from the computer
- [x] Tests for each
- [x] On the phone: build 71 plays with the computer silent after a restart.
      The fault itself was not reproduced on build 70.

## Found on the way (for build 72)

- [x] A reconnecting cable put Mai An over Android's install question.
      Fixed in 72; on the phone, Settings stays in front.
- [x] The app stopped taking taps after Back while a finger pulls the player
      down. Fixed in 72; three tries on the phone.
- [x] No cover after a restart while the computer plays. Fixed in 72, seen.

## Build 73

- [ ] Shuffle and Auto-Play could both be on: no reordering, Undo reshuffled
      the list. Fixed; Undo to be tried on the phone.
- [ ] Back from the computer after a restart, Auto-Play forgot its song. Fixed.
- [ ] Queue: no drag handles. Hold and drag moves a song, hold and let go
      shows its menu. To be tried on the phone.

## Then: stress test on the phone (USB, Pixel 8)

- [x] Fast skipping, pause and play from the lock screen (build 70)
- [x] Queue: fast skipping in the app, replacing it mid-song, shuffle, reorder, undo
- [x] Lyrics: open and close fast, during a song change, phone turned
- [x] Computer playing: Wi-Fi off and on mid-song, Companion gone and back
- [ ] Streaming to the phone: not tested, every song is already on the phone
- [x] Output: phone to computer and back, app restarted in between
- [x] Leaving: other app, app closed and reopened
- [ ] Leaving: screen off for a long time
- [x] Smoothness of the new motion (frame times), player open and close first

Not without asking: reinstalling the app, clearing its data, deleting songs or
playlists.

## Last

- [x] Remove the mini player's swipe left and right: holding the pause button
      and swiping already does that. The full player's cover keeps its swipe.

## Friends rework (build 75)
- [x] Core: per-friend delivery, every outcome announced, requests not undone by older tries
- [x] Phone and Companion chat pages follow their messages live
- [x] Suites, and two real Companions over the real link (`mai_an_mac/tool/two_companions_friends.dart`)
- [x] Build 75 (also has the cover fix)
- [x] Install the new Companion here, start it, publish 75
- [x] Commit and push
- [ ] Try on the phone: a chat with a real friend, the cover after a restart

## Friends, round 2 (24 Dec, after build 75 was tried)
- [x] Moving into and out of a chat: smooth, consistent with the app's motion
- [x] Opening a chat: messages stand in their final place at once, no phasing in or shifting
- [x] Listen along: evaluate the whole flow (start, join, follow, leave, errors) and rework it
- [x] Party mode: review
- [x] Suites, and listening along between two real Companions over the real link
- [x] Build 76 + Companion, commit and push
- [ ] On the phone: how the chat motion looks, listening along with a real friend, a party with shuffle on
- Noticed, not done: Play Next with shuffle on lands at a random place too
