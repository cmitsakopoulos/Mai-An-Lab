# Hub redesign (phone)

2026-12-23. The Hub page on Android and iOS. The Companion's Hub is not part
of this: it keeps its own drawing of the network.

## What was wrong

- The network sat in a card of fixed height (250, 290 or 330). A tall phone
  or a tablet left the rest of the page empty; at 360 × 640 the tiles were
  behind the dock.
- Names, sizes and distances didn't follow the screen or the text size.
- The page was a stack of cards of equal weight: nothing said what mattered.

## Decisions (with the user)

| Question | Decision |
|---|---|
| Layout | The network is the page. No card: it takes all the room between the title and the dock. One slim row of shortcuts under it, at the side when the screen is wide. |
| Friends | Their own view, so many friends never crowd the devices. |
| Centre | This phone. Links between other devices still go through the computer. |
| Motion | Calm moves with a meaning. |

## Layout

- **Stage** (`lib/network/hub_stage.dart`): one thing in the middle, others
  around it. Devices and friends use the same one. Sizes follow the shorter
  side of the room, words follow the text size (up to 1.35).
- **Room:** the stage takes what the rest leaves, and at least 190 to 300
  high by text size. Only below that does the page scroll.
- **Wide** (over 640 and wider than high): stage left, a 320 column right. On
  a phone on its side the stage starts beside the title.
- **Placement:** the computer is on top; nobody stands straight under the
  middle, whose words are there; links bend around the middle; whoever stands
  lower than the computer has its words underneath, away from the links.
- **Friends:** ranked by requests, listening together, playing, unread, last
  seen. Only as many as fit are shown (4 to 14); the rest are behind "+N",
  which opens the Friends page.

## Where things went

| Before | Now |
|---|---|
| Connections / Music switch in the card | Devices / Music / Friends at the top, remembered |
| Refresh button | Pull the page down |
| ⓘ explanation | Removed: tap a device or a link and its sheet says it |
| Link words on the lines | Under the device's name |
| Streams listed under the graph | The activity card |
| Friends tile, Linked tile | One shortcut: Devices & Sync, or All friends on the Friends view |
| Decline (text) on a request | ✕ on the card; the friend's sheet has both in words |

## Motion

The rule: something moves because something happened, or because data is
flowing now. Then it stops. The stage's clock runs only while there is
something to play.

| Situation | What moves | How long |
|---|---|---|
| The Hub opens | Devices come out of the middle, one after another | 0.4 to 0.6 s |
| Devices ↔ Friends | One group folds into the middle while the other opens out of it; the middle stays | 0.8 s |
| Devices ↔ Music | Circles and links grow or shrink to what they hold | 0.6 s |
| Screen turned | Everyone glides to the new place | 0.6 s |
| The page makes room (the activity card opens) | Everyone goes along with it, frame by frame | as long as it takes |
| A device joins | Comes out of its computer; one ripple; the others make room | 0.6 s |
| A device goes | Folds back; the others close up. Moves go around the middle, never across it | 0.6 s |
| Connected, woke | The link draws in, a ripple | once |
| Cable plugged in | The cord draws in, the plugs snap | once |
| Cable pulled | The halves part and hang, a spark | once |
| Link lost, or slower | It draws apart, or blinks amber | once |
| Link got better | Light runs along it | once |
| Library synced | A green ripple | once |
| Streaming, sending, syncing | Beads run the way the data goes, at its speed | while it flows |
| Looking for the computer | Rings from the phone | 12 s, then still |
| New count (unread, behind) | The badge pops | 0.3 s |
| A friend starts or changes song | A ripple; they step closer; the bars dance | 5 s, then still |
| A friend stops | Steps back | 0.6 s |
| Listening together | A line joins you, with beads | while it lasts |
| Something for the activity card | The card opens, or closes when empty | 0.3 s |
| Press | The circle gives under the finger | 0.1 s |

**Never moves:** a connected but idle network, a friend who has been playing
for a while, a device that is asleep or away, anything remembered from before
the link went, and a page that isn't on screen.

**Reduced motion:** everything is at its new place at once; no beads, ripples
or rings. Colour and words still say what happens.

**Smooth** (after the first try on a phone, where it was choppy):

- Everyone is laid out once, at the size they end up with. A move only puts
  the finished pictures elsewhere (`Flow`), and never rebuilds the page.
- No blurred shadows on anything that moves.
- A change of the page's height never restarts a move; a move that is
  interrupted carries on instead of starting from a standstill.
- Dotted links are drawn as points, and a link that stands still is worked
  out once however long its beads run.

Preparing a frame of Devices to Friends (7 devices, 40 friends, debug build
on the desktop): 8 to 10 ms before, 2 ms or less after. A phone's own numbers
need a profile build.

**Nobody active:** the Friends view says "No friends active currently :("
under You, and "No friends here yet :(" before the first friend. There it
takes no room from the stage.

## Checks

- `test/hub_stage_test.dart`: nobody overlaps or leaves the stage, at six
  sizes; links clear the middle; the clock stops.
- `test/hub_page_test.dart`: the views, what is remembered, and six screens
  from 320 × 568 to a tablet on its side.
- **Needs phone:** the feel of the moves, the battery, the real dock, and a
  phone on its side, where the title's fade dims the top names a little.
