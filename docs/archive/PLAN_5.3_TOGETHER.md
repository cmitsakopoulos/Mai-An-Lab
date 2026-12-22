# 5.3 Together: friends, household and Jarvis in one tab (plan)

Status: decided 2026-12-17, building on `friends/5.3`. Ships as **5.3.0**
once a two-household test passes (section 8). Builds on
[PLAN_FRIENDS.md](PLAN_FRIENDS.md): its rule and protocol stay as they are.

## 1. Why

Friends (F0–F7) is the main feature of 5.3, but on Android it lives under
Settings → People & Devices. The Jarvis tab has a whole slot in the tab bar
and is rarely used. 5.3 swaps them: a **Together** tab for friends, the
household's devices, parties and Jarvis. Settings keeps only the set-up.

## 2. The rule, and what we never build

Unchanged from the Friends plan: **friends share taste, timing and control;
never audio, files, credentials, cover art or lyrics text.** Even when both
people own a song, one never streams their copy to the other; each side
plays its own.

Added for messaging (decided 2026-12-17, "stay on the safe side"):

- Mai An builds no path from a friend's message to a download. Linking to
  infringing material can itself be infringement (CJEU *GS Media* 2016,
  *Ziggo/The Pirate Bay* 2017; in the US, inducement under *Grokster*
  2005), and the app maker is exposed if the product makes it easy.
- **Chat is plain text and song cards.** A song card carries the song's
  identity, never a file or a source.
- **No tappable or previewed `magnet:`, `.torrent` or `slsk://` links.**
  They show as plain text. Ordinary `https` links may be tappable; no link
  previews fetched for any link (privacy and the same reason).
- **A card never offers "download what my friend has".** An unmatched card
  opens the receiver's own Search, prefilled, as today. Soulseek stays
  behind the VPN like any other search; nothing in Together starts it.
- **Soulseek buddies and private messages stay out.** Together lists only
  Mai An friends (paired households). Two kinds of "friend" in one list
  would blur the rule.
- Friends need no VPN: the friend link never touches Soulseek.

General understanding, not legal advice.

## 3. The Together tab (Android)

Replaces the Jarvis tab in the tab bar: **Together · Search · Library**.
The tab is always present (Jarvis was optional; Together is not).

From the top:

1. **Playing now**: a row of friends who are playing, each with the song and
   **Listen along** when this household has the song (each side plays its
   own copy, F4). Hidden when nobody is playing.
2. **Chats**: one row per friend, newest activity first: avatar/initial,
   name, last line ("sent you *Song*", a message, "shared *Playlist*"),
   unread count. Jarvis is a **pinned chat** at the top when it is set up
   (section 5). Friend requests waiting for an answer sit above the list.
3. **Household**: the device graph from 5.1 (`household_graph.dart`),
   compact, with the devices' states, Stay reachable and the sync pump.
   Tapping opens the full Network page.
4. **Party**: a card to start a party or see the one running (moved from
   Settings → Party; same page).
5. **Add a friend**: invite link / QR, as in Settings today.

### A friend's chat

A thread of everything between the two households, oldest at top:

- **Messages**: plain text (new, section 4).
- **Song cards** with their match state, made more visible:
  **You have this** (Play, Listen from 1:42), **Probably yours** (Play,
  "not this one"), or **Not in your library** (Find it → own Search).
- **Shared playlists**: "shared *Playlist* with you" (open), edits
  summarised ("added 3 songs").
- **Listen along** invites and "is playing *Song*" when live.
- **Presets** sent (EQ/Punch), with Try / Save.
- Header: name, online dot, **Songs you both have** (from the taste
  overlap the receiver already computes, F6, when the taste grant is on),
  and ⋯: permissions (grants), mute, remove friend.
- Composer: text field, **Send a song** (picker: playing now, search,
  library), and send.

### Settings after the move

Settings → People & Devices keeps set-up only: friend key and rotation,
grants defaults, relay, Party port settings, Jarvis model/voice. Each links
to Together where the live view is. Nothing exists in two places.

## 4. Messaging

- New `FriendType.message` behind a new `FriendCap.message`, so older
  builds neither send nor receive it (they already ignore unknown caps).
- Body: `{text}` only, trimmed, max **2,000 characters**, strict
  `fromJson` like `SongCard` (unknown fields dropped). No attachments.
- Stored in the existing `friend_message` table (inbox/outbox), synced
  inside the household like cards, delivered by the same hold-and-retry
  path (direct, then any household device that is online).
- Read state per message, synced in the household, so reading on the Mac
  clears the phone's badge. Read receipts are **not** sent to friends.
- Links rendered per section 2.
- Removing a friend deletes the thread on every household device (as with
  cards today).

## 5. Jarvis as a chat

- The existing assistant becomes a chat in the Chats list, pinned, with its
  own icon; opening it shows `AssistantScreen` as the thread. Shown only
  when Jarvis is set up; otherwise a quiet "Set up Jarvis" row at the end of
  the list (dismissable).
- Jarvis never reads friend threads by itself. A user can hand it a card
  ("ask Jarvis about this song") which passes that song's identity only.
- Jarvis is never shown to friends and never speaks on the friend link.
- `AppTab.jarvis` and startup page "jarvis" map to Together (old settings
  keep working).

## 6. Notifications

Android OS notifications (the 5.1.1 system), per friend, grouped:

| Event | Notification | Tap goes to |
|---|---|---|
| Message | name: text (first line) | that chat |
| Song card | name sent you *Song* · You have this / Find it | that chat, card |
| Listen along invite | name is playing *Song*, Listen along | starts listening |
| Shared playlist | name shared *Playlist* | the playlist |
| Friend request | name wants to be friends, Accept | Together |

- Android **direct reply** on message notifications; **Play** action on a
  matched card.
- Per-friend mute in the chat ⋯; a Settings switch per event kind.
- Unread badge on the Together tab icon.
- Only one household device notifies: the phone if it is on, otherwise the
  Companion (macOS notification). A server never notifies (as today).
- `NotificationRouter` targets: `together`, `together:chat:<friendId>`.

## 7. Stages

| Stage | What | Where |
|---|---|---|
| T0 | `FriendType.message`/`FriendCap.message`, body, store, read state, tests | mai_an_core |
| T1 | Together tab shell: replaces Jarvis tab, startup mapping, sections 1–5 using existing friend data | phone |
| T2 | Chat thread: timeline of messages, cards, shares, presets; composer; link rules | phone |
| T3 | Match states on cards made visible; Songs you both have; Listen along on Playing now | phone |
| T4 | Jarvis as pinned chat; Settings regroup (set-up only, links to Together) | phone |
| T5 | Notifications: per event, direct reply, Play action, mute, badge, router targets | phone |
| T6 | Mac parity: Together page in the Companion sidebar (friends, chats, household, party, Jarvis), macOS notifications | mai_an_mac |
| T7 | Two-household test (section 8), fixes | both |
| T8 | 5.3.0: version bump, CHANGELOG, merge to master, tag, GitHub release (docs/RELEASING.md) | release |

Each stage: `flutter analyze` + `flutter test`, `dart test` in core and Mac,
a build number bump per APK on the Pixel, a commit.

## 8. Testing before 5.3.0

Friends has not yet run between two real households. Before tagging:

- Two households: the Pixel + Companion as one, a second device with its
  own household (a friend's phone, or a second Mac/emulator with a fresh
  household).
- Add friend, message both ways (online, and one side offline then back),
  song card matched / unmatched, shared playlist edit, listen along, party
  guest page, preset, remove friend (thread gone on all devices).
- Check that a `magnet:` / `slsk://` text arrives as plain text and nothing
  is fetched for any link.

## 9. Decided

- Tab name **Together**, replacing Jarvis (2026-12-17).
- Typed messages between friends: yes, plain text only (2026-12-17).
- Better notifications: yes (2026-12-17).
- Visible match states, Listen along on playing friends, Songs you both
  have: yes (2026-12-17).
- Safe side only: no download links, no Soulseek in Together (2026-12-17).
- Version **5.3.0** for the release (user, 2026-12-17).
