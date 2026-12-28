# Player redesign: plan

Started 2026-12-23. Covers the mini player, the full player, the lyrics, the
queue and the Roadmap. This file is the plan and the record of progress:
update the status table as steps land.

All work stays on the current branch, `ios/5.3`.

## Standing instructions (from the user, 2026-12-23)

These come before anything else in this file.

1. **Work step by step and commit in stages.** This is an overnight job; the
   user tests on a phone in the morning.
2. **At each stage, critically evaluate** the result and ask what could be
   better, before moving on. Write the answer in the progress log.
3. **Don't sacrifice features.** Make them easier to use. Anything moved must
   still be reachable, and the log says where it went.
4. **Animation and design are crucial, but never at the cost of the battery.**
   Keep draw calls, repaints and blurs low; nothing animates while idle, paused
   or hidden. Check it at every stage that draws.
5. **After a large step, set a 1-hour timer** to wake up and continue.

Working rules that follow from these: commit only files belonging to the step
(`docs/site.json`, `app_version.dart` and `pubspec.yaml` hold the user's own
uncommitted changes), don't push, and mark what still needs a real phone as
**needs phone**, not as done.

## Status

| Step | What | Status |
|---|---|---|
| P1 | Fix the player and queue bugs | Done, needs phone |
| C1 | Precise playback time | Done, needs phone |
| F1 | Covers for songs that aren't playing yet | Done, needs phone |
| L1 | Lyrics: on time, with a real current line | Done, needs phone |
| P2 | Full player layout | Done, needs phone |
| P3 | Player motion | Done, needs phone |
| P4 | Queue | Done, needs phone |
| R1 | Road: stops, geometry and still drawing | Done |
| R2 | Road: movement, playing and seeking | Done, needs phone |
| R3 | Road: alternative routes | Built, needs phone and real library |
| R4 | Road: Companion | Built, needs phone |
| P5 | Mini player polish | Done, needs phone |
| Z1 | Finish: extra polish, texts, release notes | Done, needs phone |
| D1 | After the first test: the dial, covers that travel | Done, needs phone |
| D2 | Queue: a line through the list, start times | Done, needs phone |
| D3 | Lyrics about 0.5 s off at times: two causes fixed | Done, needs phone |
| D4 | Mini player: full cover, progress on the outline. Live bitrate | Done, needs phone |
| D5 | Mini player: hold play/pause to go through the queue; no Next button | Done, needs phone |
| D6 | Full player: everything centred on the middle of the screen | Done, needs phone |
| R5 | Road: it turns with a turn; the old queue is a road (phone and Companion) | Done, needs phone |

Order: P1, C1, L1, then P2 and P3 together, F1, P4, R1 to R4, P5, Z1. C1 comes
early because the lyrics, the seek bar and the road all depend on it. F1 and P4
come before R1 because the road needs covers and sits inside the queue sheet.

Each step has its own commits and leaves the app fit to release. Work doesn't
wait for phone tests overnight: they are collected in the progress log for the
morning.

## To check on the phones

In order of risk. Details are under "Needs phone" in each entry below.

- [ ] **Taking a route:** the song plays to its end, the route follows without a
  gap, and **My queue** brings everything back. Also in a song's last seconds,
  and with headphone and lock-screen buttons right after.
- [ ] **The road turning:** smooth on both phones, **My queue** and the route
  left are found without being told, and a turn taken on one device shows on
  the other.
- [ ] **How good the routes are** on the real library: listen to about 10. How
  often is there one, and how soon after a song starts?
- [ ] **Hidden gestures.** Are they found without being told: double tap for 10
  seconds, swipe to remove, swipe on the mini player? Is Previous missed there?
- [ ] **The dial.** Every button in reach of one thumb, and Plays on not hit by
  mistake when seeking.
- [ ] **Feel.** The covers between List and Roadmap, pulling the player down, catching the arrow with a thumb, the
  change of song, the vibration.
- [ ] **Lyrics.** On time by ear, on the speaker and on Bluetooth. Keep the screen
  on, on both phones. If a song is off: play it from the start, then seek, then
  pause and resume. Off by the same amount each time means its lyrics file is
  wrong. A change means the player is.
- [ ] **Long queue.** Scroll with the whole library shuffled.
- [ ] **Battery.** An hour with the road open and an hour with lyrics open, and
  frame times in profile mode.
- [ ] **With the Companion.** Routes with the phone playing and with the computer
  playing, and an older version on either side.
- [ ] **iPhone.** The first build: `AppDelegate.swift` changed and has not been
  compiled.

## Progress log

Newest last. Each entry: what changed, what moved where, the critical look, and
what needs a phone.

### P1, 2026-12-23: player and queue bugs

- **Changed.** The title takes 2 lines at most and the artist line 1 (5 each at
  large text sizes, where the page scrolls anyway). Dragging down from the top
  of a scrolled page closes the player. The cover stays square while it grows
  (`art_hero.dart`). The queue lists every song.
- **Clear** now removes only what is next, and the music keeps playing. Songs
  Auto-Play added stay, because Auto-Play has its own switch. Shuffled, Clear
  also drops the songs already heard: "next" is scattered over the whole
  library there. **Undo** appears in the sheet for 8 seconds, or until used
  when a screen reader is on.
- **Moved.** To empty the queue completely, clear it and then remove the playing
  song. Asking the assistant to clear the queue still stops the music.
- **Critical look.** Clear without Auto-Play leaves a lone card floating over a
  see-through sheet; P4's flat rows and pinned song fix that. The Dynamism
  badge still moves the page until P2 moves it into ⋯.
- **Battery.** Nothing new runs while idle. The covers drawn during the opening
  are the two sizes already in memory.
- **Needs phone.** Pulling down to close at a large text size, on both phones.
  Clear and Undo with the app in the background.
- **Tests.** `browse_controller_test` fails a different few tests on each run of
  the same code, before this work too. Nine other failures also predate it.

### C1, 2026-12-23: precise playback time

- **Changed.** `SongClock` (`lib/player/song_clock.dart`) wakes at an exact
  moment of the song and re-plans on play, pause, seek, buffering and song
  change. The computer's position is estimated between its reports and drifts
  towards them instead of jumping; after 4 seconds without news it stops
  guessing. Play, pause and seek on the computer show at once.
- **Also better.** The time shown now turns with the song's own seconds. It
  could be almost a second late before.
- **Critical look.** The seek bar keeps the one-second tick: on a phone it moves
  about a pixel a second, so more updates would cost battery for nothing.
- **Battery.** One timer, no per-frame work, none while paused, hidden or
  covered.
- **Needs phone.** The head start (0.18 s, was 0.25 s) on the speaker and on
  Bluetooth, and playing on a computer.

### L1, 2026-12-23: lyrics

- **Changed.** The current line stands at full size with a soft accent glow.
  The others shrink and fade with distance, and the list glides in the same
  movement (350 ms, less when lines come quickly). Rests, including one before
  the first line, show three dots that fill until the next line. Files with
  word times light word by word; the parser used to drop those times.
- **Also better.** Lyrics follow the computer while it plays there. While the
  listener scrolls by hand every line becomes readable. The last line can now
  reach the same spot as every other.
- **Critical look.** The first glow was too strong: it outshone the words not
  sung yet and looked like a smudge on the light theme. It is weaker now, only
  on sung words, and off in the light theme.
- **Battery.** A new line redraws the lines within three of it, not the whole
  song. Nothing moves between lines. The clock stops under the queue sheet.
- **Left.** More room for the lyrics comes with P2's layout.
- **Needs phone.** Timing by ear, and a song with word times.

### P2, 2026-12-23: full player

- **Changed.** Cover, title, seek bar, times with the quality between them,
  then one row of Previous, Play/pause and Next, then Lyrics, Plays on and
  Queue. Play/pause is a filled circle in the accent. The cover or lyrics take
  all the room the controls leave. On a phone on its side and on a wide iPad
  they sit side by side.
- **What moved.**

  | Was | Now |
  |---|---|
  | Shuffle, Auto-Play, repeat | Top of the queue; the Queue button shows a mark while one is on |
  | Add to playlist, Send to a friend | ⋯ next to the title |
  | Dynamism badge | A small ⚡ beside the quality, and a line with the amount in ⋯ |
  | ±10 seconds | Two taps on a side of the cover; screen readers get both as actions |
  | Tap the cover to pause | Gone: Play/pause is right below |
  | Down arrow | The handle: drag it or tap it |
  | Full song and artist names | ⋯, when the player cuts them |

- **Also better.** With the lyrics open, the cover waits small beside the title;
  tapping it goes back.
- **Battery.** The blurred background was computed live on every frame. It is
  now worked out once per song, into a 96-pixel picture.
- **Critical look.** "Queue" broke in the middle at the largest text size; those
  three labels now stop growing at about twice their size.
- **Needs phone.** Whether the double tap is found without being told, and
  whether shuffle is missed on the main page.

### P3, 2026-12-23: motion

- **Changed.** The page follows the finger down and settles by speed; the cover
  flies with it, back into the mini player. Swiping the cover moves it, and the
  next one comes in from the other side. Play/pause changes shape. The cover
  steps back a little while paused.
- **Different from the plan.** Opening can't follow the finger all the way:
  Flutter drops a touch as soon as another page is pushed. The mini player
  gives with the finger instead, and the player opens from there.
- **Reduce Motion.** Flutter shortens these animations by itself when it is on,
  so nothing extra was needed.
- **Battery.** At rest nothing here animates or keeps a layer.
- **Needs phone.** How the drag feels, on both.

### F1, 2026-12-23: covers for songs that aren't playing yet

- **Changed.** `SongCover` (`lib/library/song_cover.dart`) shows any song's
  cover. It asks only while it is on screen, two songs at a time with the
  latest first, so a fast scroll through 10,000 songs doesn't queue up 10,000
  lookups. Playlist covers and the Companion use the same list of found covers.
- **Next song.** Its cover is decoded and its background blurred in advance, so
  a change of song shows no gap.
- **Critical look.** Each cover is decoded at the size shown (about 70 KB on a
  phone), and Flutter's own image cache sets the limit.
- **Battery.** An album is looked up once. Nothing runs for rows off screen.
- **Needs phone.** How quickly covers appear in a long queue, on both.

### P4, 2026-12-23: queue

- **Changed.** Flat rows with covers. The playing song stays at the top with a
  thin progress line. Sections: **Next up**, with how many songs and how long,
  and **Auto-Play**, with where it started from. Previous, play/pause and Next
  sit at the bottom for List and Roadmap. In landscape the list gets its own
  half.
- **What moved.**

  | Was | Now |
  |---|---|
  | Red minus on each row | Swipe left, or hold the song. Several removals in a row come back with one Undo |
  | "Playing Next" title | Gone: the switch says where you are, the count is beside Next up |
  | Notices about shuffle and repeat | The three buttons at the top say it by name |
  | Hold Auto-Play for its details | Still there, and also the button beside the Auto-Play heading |
  | X | The handle: tap it or drag it |
  | Tap the playing song to start it again | Tap goes back to the player. Previous starts it again |

- **Also better.** Holding a song offers Play now, Play next and Remove. The
  player's messages show in the sheet; before, they appeared behind it. With
  Auto-Play on, a line says how many of your songs are on hold.
- **A bug found on the way.** Dragging one of your songs below an Auto-Play song
  made Auto-Play restart at the next track and put that song on hold. Your songs
  now stay above Auto-Play's, and an Auto-Play song dragged up becomes yours.
- **Battery.** The sheet no longer blurs the page behind it on every scrolled
  frame: the cover, blurred once, stands in. The one thing that moves by itself
  is the progress line, once a second.
- **Critical look.** The first version stacked a title, the switch and the modes,
  which left three songs on a small phone. Now it is four and a half.
- **Different from the look of other sheets.** This one ignores the glass
  setting, because the live blur was what cost the most.
- **Needs phone.** Whether swiping is found without being told, and scrolling
  with the whole library shuffled.

### R1, 2026-12-23: road geometry and still drawing

- **Changed.** `song_road.dart` in the core package places everything. A test
  tries 7 sizes, 6 text sizes and up to 12 stops and 2 turnings, and checks that
  no name touches a road, a sign, a cover or another name.
- **Narrow places and large text.** The road runs along the left edge with the
  songs as a list beside it.
- **Different from the plan.** No debug switch. The new road is only in the tests
  until R3 puts it in the queue, so there was nothing to hide.
- **Critical look.** With turnings on both sides, the next song has no room for
  its name beside its cover. The card above the road names it.

### R2, 2026-12-23: driving, seeking, looking ahead

- **Changed.** `queue_road.dart`. The arrow drives with the song, slides when you
  seek and parks as a dot when you pause. At the end of a song it drives to the
  next stop and the road glides on. Any change of the queue moves the stops from
  where they are to where they belong, so interrupting it never jumps.
- **Dragging the arrow** shows the time, leaves a dot where it was, and seeks on
  release. It stops 1.5 seconds before the end.
- **Battery.** Two layers. While driving, only the arrow's is drawn again, when it
  has moved by a pixel and at most 8 times a second. No animation runs in
  between, checked in a test.
- **Critical look.** At large text a selected route ran through the other route's
  sign. The other one now steps aside meanwhile.
- **Not measured yet.** The frame times in the budget need the phones, in profile
  mode.
- **Needs phone.** Catching the arrow with a thumb, and the feel of the glide.

### R3, 2026-12-23: alternative routes

- **Changed.** The Roadmap in the queue is now the road. Up to two grey roads
  leave it at the end of the playing song: one to another genre, one "Calmer"
  or with "More energy". Tap one to look at it, then **Cancel** or **Take this
  route**. The playing song always plays to its end.
- **My queue** on the card above the road goes back: the same songs in the same
  places, with Auto-Play and shuffle as they were. It also stands in the list,
  and still works after the app was closed. Songs heard meanwhile are not
  repeated, and songs added meanwhile stay.
- **Turning Auto-Play off** on a route that turned it on, or shuffle on again
  on a route that turned it off, goes back as well.
- **When there is no fork.** While one song repeats, while a computer plays, in
  the last 2.5 seconds, and when nothing is different enough. A weak choice is
  not shown.
- **Removed.** The old map, its Distance slider and its pulse (about 2,700
  lines). The assistant and the Companion still use its song links, so those
  stay, with their tests.
- **Critical look.** The road crashed when opened with an empty queue; it now
  says to play something. Taking a route made the page jump: "Clear" vanished
  and a message pushed the road up. The message now only comes when Auto-Play
  or shuffle changed too.
- **Battery.** Routes are looked for once per song, 0.7 s after it starts, and
  only while the road is open. On invented libraries of up to 10,000 songs that
  took 3 ms on this computer, at most 12.
- **Needs phone.** Taking a route in the last seconds of a song, and headphone
  and lock-screen buttons right after taking one.
- **Needs the real library.** How often a song has routes, how long finding them
  takes on a phone, and whether they are any good: please listen to about 10.
  On the invented libraries the mood route is nearly always there, and the
  genre route depends on artists who belong to two genres.

### R4, 2026-12-23: the road in the Companion

- **Changed.** The drawer's Roadmap is the same road, in the Companion's accent
  (`src/ui/road.dart`). Drag the arrow to seek, scroll to look ahead, click a
  song for Play now, Start Radio, details or Remove, and click a grey road to
  look at it. In a narrow window it runs along the left edge.
- **One geometry.** The page asks the computer where things go (`/api/road`), and
  that uses the phone's own `SongRoad`.
- **Routes.** The phone finds them (`player.routes`) and takes them
  (`player.take_route`, `player.route_back`) with the same rules as in the app.
  When the computer itself plays, the route goes into its queue with 15 more
  similar songs, because nothing refills a queue there. **My queue** goes back.
- **Different from the plan.** New commands instead of new fields. The replies to
  `stations.roadmap` and `songRoadmap` are unchanged, so an older Companion with
  this phone works as before. An older phone, or none connected, shows the road
  without grey roads.
- **Left out.** Choosing a route **on the phone** while a computer plays. That
  needs a change to the handover between the two, which can't be tried without
  both devices. The phone shows the computer's road without grey roads; choose
  one on the computer.
- **Critical look.** Seen in Firefox with the demo phone, dark and light. Fixed:
  a seam at the fork, the road showing through a dimmed cover, and "My queue"
  with a refresh sign.
- **Battery.** Nothing animates at rest. While driving, the page changes once or
  twice a second, and not at all when hidden.
- **Needs phone.** A real phone and Companion: taking a route with the phone
  playing and with the computer playing, and an old version on either side.

### P5, 2026-12-23: mini player

**Built.** The cover and names follow the finger on a swipe and the next song
comes in behind them. Progress is a 2-pixel line inset at the bottom, clear of
the corners, and is the only part repainted as the song plays. Play/pause morphs
like the one in the full player. Colours come from the accent; an accent too dark
for the bar is lightened until it can be read.

**Where it went.** The Previous button: swipe right, or the "Previous song"
action for screen readers. The bar is one screen-reader stop that says title and
artist and opens the player.

**Removed.** `art_tint.dart`, which worked out a colour from each cover. One
image decode less for every song.

**Decided by the user.** `mini_player_presence.dart` is deleted. Nothing used it
since the iPhone merge (`60c69194`) dropped the dock it served.

**Checked.** Full suite 1,984 passed, 12 failed, all known from before. Looked at
in light, dark, with a dark accent and with large text.

**Needs phone.** How the swipe feels, and whether Previous is missed.

### Z1, 2026-12-23: finish

**Polish.**

- The lyrics follow the finger on the seek bar, and go back to the song when it
  lets go. A list scrolled by hand stops being held as soon as the bar is used.
- Cover, background, names and the road's glide all take 420 ms. The old cover
  and background stay whole underneath, so nothing dips to black between two
  songs. A swiped cover doesn't fade as well. The old names go before the new
  ones come, so they are never read through each other.
- The seek bar is twice as thick under a finger and shows the time above it.
- Vibration: a tick on looking at a road, a click on taking it, each with its own
  setting. Choices made for the old map carry over.
- "Tap a grey road to change direction" stands on the card above the road for
  8 seconds, the first time there is another way to go, and never again.
- **Keep the screen on** is in the lyrics' ⋯ menu, not in Settings: that is where
  the need comes up. Off by default. It ends on pause, and when the lyrics, the
  player or the app are left.

**Texts.** `CHANGELOG.md`, and the Roadmap's line in `docs/site.json` (only that
line; the user's own changes there are not part of the commit). The site has no
picture of the Roadmap.

**Removed.** One unused library query. Nothing else from the old design is left.

**Battery.** Nothing here runs at rest. The lyrics change at most once per line
while the bar is dragged.

**Critical look.** A test found that choosing Keep the screen on would have
thrown an error. Fixed before it was committed.

**Checked.** Full suite 1,988 passed, 12 failed, all known from before. The
Android code compiles. **The iPhone part of Keep the screen on (4 lines in
`AppDelegate.swift`) has not been compiled:** that needs a Mac.

**Needs phone.** Vibration, Keep the screen on for both phones, and whether 420 ms
feels right.

### D1, 2026-12-23: the dial, covers that travel

Asked for after the user's first look at the new player.

- **The dial.** Play is lower, at the hub of a circle that is not drawn. Previous,
  Lyrics, Plays on, Queue and Next stand on it, 45° apart. Nothing marks the
  circle: a drawn one would look like a toy steering wheel.
- **Quality** went from between the times to right under the cover. With the
  lyrics open it is under them. With large text and lyrics it is under the times.
- **⋮** stands upright and lies over the end of the title's line, so the title is
  about 24 px longer.
- **List to Roadmap.** Each cover that is on screen on both sides travels from its
  row to its stop, the next song first, and back again (520 ms). Songs seen on one
  side only grow where they belong. Names and road come once the covers are nearly
  there. Switching halfway turns them round where they are.
- **The queue opens on the side last used**, as the risk table promised.

**Battery.** The covers are laid out once, at their end, and only painted on the
way: no layout and no rebuild per frame, no extra layers. Nothing runs at rest.
List and road now decode a cover once instead of twice.

**Critical look.** The first version showed grey notes flying, because the road
decoded its covers again, and songs with no visible stop crossed the header. Both
are gone. A mark on Queue (shuffle, repeat) used to push the icon off its place.

**Kept.** Two plain rows with large text and on a phone on its side, where a circle
has no room. Screen readers go Previous, Play, Next, Lyrics, Plays on, Queue.

**Checked.** Full suite 1,993 passed, 10 failed, all known from before.

**Needs phone.** Reach of the dial, and whether 520 ms feels right.

### D2, 2026-12-23: a line through the list, start times

- **The line.** 2 px in the accent, through the middle of the covers, so the list
  reads as the same road as the Roadmap. Fainter from Auto-Play on, whose sparkle is
  a sign on it. It ends at the last song, and at Auto-Play while that is still
  looking. Grey when one song repeats: it leads nowhere then. A song in the hand is
  off the line.
- **Start times**, at the right end of the artist's line, such as 21:40. None after
  a song of unknown length, when one song repeats, or 23 hours ahead and more, where
  a time alone would mean the wrong day. Screen readers say "starts at".

**Battery.** One or two rectangles per row, still while the list is. The times hang on
one value, the end of the playing song. It doesn't change during play, so nothing
runs. While paused it moves on once a minute, and only with the list on screen.

**Needs phone.** Whether the line is too much or too little on a real screen.

### D3, 2026-12-23: lyrics half a second off, sometimes

The clock in the app, the reading of the lyrics file and its offset were right. What
was wrong is the time the clock is given.

- **Seeking in MP3s of variable bitrate.** Their seek table has 100 places, each to
  1/256 of the file, and the player reports the time asked for, not the one it
  landed on. Measured on three such files, 200 seeks each: a median of 223, 241 and
  466 ms off, at worst 2.7 s, mostly with the lyrics early. It lasts until the next
  seek or song. Tapping a line of the lyrics is a seek too. Now Android indexes the
  frames of these files, and iOS is asked for precise timing in local MP3s.
- **The position on Android was taken once**, as the sound began after play or a
  seek, and counted on from there by the clock. The player's own estimate gets better
  in the seconds after (Media3 1.4.1, `AudioTrackPositionTracker`), and that never
  reached the app. Now a difference over 40 ms does. How large it was isn't known: it
  depends on the phone and the headphones.
- **The lyrics file can be wrong too.** LRCLIB's are typed in by people, and a match
  may be another release, up to 3 s longer or shorter. Such a song is off by the same
  amount every time. The Companion's lyrics editor can shift it.

**Not covered.** Songs streamed as MP3: an index needs the whole file up to that
point. Headphones that report their delay wrongly.

**Battery.** The position check runs in a loop that was there already. The MP3 check
reads 4 KB as a song is opened. A long seek forward reads the file up to there once.

**Checked.** The Android code compiles, and the MP3 check is right on ten files
(stereo, mono, MPEG-2, with a picture, constant bitrate, not an MP3). The result on a
phone has not been heard or measured. The iOS change is one existing option.

### D4, 2026-12-23: the mini player's outline, live bitrate

- **Mini player.** The cover fills the left end, edge to edge. The progress is the
  outline itself: two lines leave the middle of the left side, run along the top and
  the bottom, and meet on the right as the song ends. They step once a second, and
  glide only on a seek or another song. The height is the same as before.
- **Where it went.** The accent ring round the cover, which said Auto-Play is on, would
  be mistaken for progress. A small sparkle before the artist says it now.
- **Quality** stands half as far from the cover (9 px, was 18) and from the title
  (17, was 33). It still takes taps 14 px above itself, over the cover's end. Room to
  spare on tall phones goes above the cover. On tablets the cover may be 640 wide
  (was 520), and the controls as wide as it.
- **Live bitrate.** "FLAC 16/44.1 · 874 kbps", only for songs where it varies by more
  than 3 %. Each digit rolls by itself, up for more and down for less. The player
  counts the bytes of the last two seconds heard, so it works for every compressed
  format and for streams. Not on iPhones, nor while a computer plays.

**Battery.** The bitrate is asked for every other second, only with the player open,
nothing over it, and the song playing. A changed digit takes 320 ms, in a layer of its
own. The outline is two strokes a second, like the line before it.

**Critical look.** The first version let the cover's own size set the pill's height, and
left tablets with a large empty top. The wider tap area didn't work until a test found
that the accessibility node cut it off.

**Checked.** The bitrate against a count by hand on a real variable MP3: within 0.01 %
at 93 moments.

**Needs phone.** Whether the outline can be read on bright covers, and the bitrate with
FLAC, MP3 and a streamed song.

### D5, 2026-12-23: hold play/pause to go through the queue

The user's idea, for the mini player only.

- **The lever.** Hold play/pause and slide: right for the next songs, left for the ones
  before. 22 px moves one song. Staying there goes on, first after 480 ms, then
  quicker, up to 8 songs a second. Each song is a tick under the finger.
- **Nothing plays until the finger lets go.** The cover and the title show the song it
  stands on, with "3 ahead · Artist". So going twelve songs on loads one song, not
  twelve. Going back to the playing song, or up and away, changes nothing.
- **Where it went.** Next is gone from the mini player. A flick on play/pause does the
  same without waiting, and so does the swipe over the song. Screen readers have Next
  song and Previous song as actions.
- **Finding it.** Previous and Next come out from behind the button at every touch, so
  a plain pause shows them too. A hold says "Slide to go through the queue".
- It follows the shuffled order, goes round when the queue repeats, and works while a
  computer plays.

**Battery.** One timer, only while the button is pushed. Nothing is drawn at rest.

**Critical look.** The button stands near the edge of the screen, so there is no room
to slide far to the right. That is why staying there goes on, and the distance doesn't
count. Right means forward here, as with the buttons it replaces, while the swipe over
the song pulls the next one in from the right. A test found an error when the mini
player went away under the finger.

**Needs phone.** The speed, the ticks, and whether a slow tap still feels like a tap.

### D6, 2026-12-23: centred on the screen

From the top of the cover to the bottom of the play button, the middle is the middle of
the screen. Before, it all stood on the bottom and the room to spare was above the
cover. The lyrics leave the buttons where they are. Side by side, each half is centred.
On phones too small for the cover at full width it fills the page, as before.

### R5, 2026-12-28: the road turns

- **Changed.** Taking a route used to make everything vanish in one frame. Now
  the view turns with the road, in half a second: the route straightens, the
  queue that was ahead bends to the side with its cover, and new names come in
  last. It can be turned round halfway, and starts from where it was drawn.
  With Reduce Motion it is there at once.
- **The old queue is a road, "My queue".** So is the route that was left last,
  under its own name. Both show the cover of the song waiting there, and one tap
  takes them: nothing is lost by it. New routes keep their turn sign and are
  still looked at first. A route left is forgotten once the song it was left
  at is out of the queue, or something else is played.
- **The card** names the route being followed. "My queue" is a button there only
  when no road can show it: a song that repeats, or its last seconds.
- **Fixed.** A turn taken in the Companion left the old fork standing on the
  phone. A long artist name made the card two lines tall, which moved the road.
- **How.** `AutoPlay.turns` counts turns wherever they are taken, `SongRoutes`
  works out the new fork from the old one, and `RoadSwing` keeps how everything
  was drawn at that moment. The queue is changed first, as always.
- **The Companion** (same day). Its road shows the same roads and makes the
  same turn. The rules for which roads there are moved to core (`SongFork`), so
  the phone and the Companion can't differ. Whoever plays keeps the one record
  of where the listener has been (`player.fork`; `macFork` for a queue playing
  on the computer), and counts turns in the queue it sends: the songs and the
  turn arrive together, so the road turns wherever the turn was taken. New ways
  are looked for once per song (`AutoPlay.offers`), so both offer the same.
  With an older phone it works as before, without the turn.
- **Moving to the computer** takes the way back and the route left last along
  (`fork` in `play_paths`), except the way back to a shuffled library, which
  only the phone can shuffle again.
- **Whoever plays has the queue.** While the computer plays, its page tells its
  whole queue with a number (`rev`), and the phone keeps its own the same,
  reusing its own rows. A change on the phone goes there as `requeue`, naming
  the `rev` it was made on; made on an older queue, it is refused and the
  computer's stands. So moving back brings every turn made there. Buttons carry
  a number too (`nr`), and the page says which it did last (`did`).
- **How it is tested.** `test/agree_live_test.dart` runs the phone's real player
  against the real Companion program and its page's scripts, with silent sound.
  It presses random buttons on both, also three at a time, and compares song,
  time, queue and way back after each. For longer walks set `AGREE_SEEDS`,
  `AGREE_STEPS` and `AGREE_FIRST`.
- **Not yet.** Starting a radio on a route still removes the way back. The way
  back to a shuffled library stays the phone's. Repeat isn't handed over.
- **Needs phone.** How smooth the turn is, and a real Companion taking one.

## Decisions

| # | Decision | Status |
|---|---|---|
| D1 | The Roadmap stays and is rebuilt. | Agreed |
| D2 | Work stays on `ios/5.3`. | Agreed |
| D3 | **The Roadmap becomes a road.** The playing song is an arrow driving along it, queued songs are stops, and branches are other ways to go. Proposed by the user; replaces an earlier idea, a radial map. | Agreed |
| D4 | The Roadmap uses the user's accent, with alternatives in grey. | Agreed |
| D5 | Alternatives show turn signs, not genre icons. | Agreed |
| D6 | Tapping an alternative selects it; a button confirms it. | Agreed |
| D7 | Taking a route never pauses, restarts or cuts off the playing song. | Agreed |
| D8 | Dragging the arrow seeks, and never skips or changes route. | Agreed |
| D9 | The arrow moves while the road stays still. The view moves only when the song changes. | Agreed |
| D10 | Alternatives use the station engine's data with a new way of choosing. Its runners-up are too similar (see Alternatives). | Agreed |
| D11 | The accent is used for controls across the whole player, mini player and lyrics too. Artwork colours only the background. | Agreed |
| D12 | ±10 s moves from two buttons to a double-tap on the artwork. The seek bar stays as the visible alternative. | Agreed |
| D13 | Taking a route turns Auto-Play on and shuffle off, and says so. **Back to my queue** restores both. | Agreed |
| D14 | The old Roadmap stays in the app until R3 is done. | Agreed |
| D15 | The old queue and the last route stay on the map as roads, taken with one tap. The view turns with a turn. | Agreed |

---

# Part 1: the Roadmap as a road

![Concept: driving, choosing another route, dragging the arrow](images/road-concept.png)

*Concept drawn with Flutter, using invented songs and placeholder covers. Left:
driving. Middle: another route selected, waiting for the button. Right: dragging
the arrow, with a different accent and the light theme.*

## Why a road

- **It matches what the queue is.** A queue is a sequence. On a map of sound,
  the route zigzags, because Auto-Play mostly follows artists' genre tags
  rather than sound (`artist_graph.dart`).
- **Song changes are calm.** The next stop becomes the current one. A map
  re-centred on a new song has to move every dot.
- **It works without analysis.** Unanalysed libraries still get a road; they
  only miss the alternatives. Today's map shows them nothing.
- **It is light.** A handful of stops, and almost nothing to redraw.

**What we give up:** seeing the whole library laid out by sound. If that is
missed later, it belongs in the Library as its own page. The best layout tested
for that was radial: the playing song in the middle, distance from it exact, and
only the angle optimised. On invented libraries with 27 dots it got 89% of the
closest 8 songs right, against 55% for today's two axes spread out. It was
slightly worse at distances between all pairs (0.56 against 0.62).

## Look

Closer to a navigation app than an illustration.

- **One colour: the user's accent.** It marks the arrow, the driven road, the
  line ahead, the next stop and the main button. Everything else is grey from
  `SurfaceTones`. It follows a change of accent or theme at once.
- **Never colour alone.** Some accents are close to grey (silver, sand), so the
  active route also has its centre line, and alternatives are darker and
  without one.
- **Flat.** No glow, gradients behind the road, tapering or tilt.
- **Straight road ahead.** Bends that stood for "how different it sounds" are
  dropped: nobody would guess it, and it made the road look decorative.
- **Real album covers** on the stops ahead, in the app's usual rounded square.
- **No genre icons.** Alternatives show a turn sign, left or right, taken from
  the shape of the road. Words say what is different, using tags the library
  already has, so there is no list of genres to maintain.

| On screen | Meaning |
|---|---|
| Arrow | The playing song, at its real position |
| Solid accent road | The part already played |
| Accent line ahead | The route that will be played |
| Large cover, outlined | The next song |
| Smaller, fading covers | The songs after it; drag up for more |
| Grey road with a turn sign | An alternative route |
| Card at the top | What is next, and when |

**The fork is the end of the song.** The stretch from the bottom to the fork is
the whole of the current song. The short piece from the fork to the next stop
is driven only as the song changes. (The first concept had the fork part-way
along, so the arrow would have passed the turning too early.)

Every stretch has the same length, whatever the song's duration, so the fork is
always on screen.

## Using it

| Question | Answer |
|---|---|
| What does tapping a grey route do? | It **selects** it. The accent line swings onto it, the old way turns grey, its next songs appear, and the card describes it. Nothing has changed yet. |
| Does it need confirming? | **Yes: "Take this route"**, with Cancel beside it. Tapping elsewhere or the main road also cancels. |
| Why not switch on the first tap? | Taps go astray while dragging the view, and people want to look before choosing. Looking is free; changing the queue saves it, syncs it and edits the player's playlist. |
| Does it pause or restart the song? | **No.** The playing song carries on and the turn happens at its end. |
| What if I want it now? | Take the route, then press Next. No extra button needed. |
| What if the song ends while I'm still looking? | The selection closes and the main route continues. It never chooses for the user. |
| Can I go back? | Yes. The old queue is a road, **My queue**: one tap. The route left is then a road too. |
| Can I drag the arrow? | **Yes, to seek.** It grows, shows the time, and leaves a dot where it was. The song jumps only on release. |
| Can I drag it past the fork, or onto a side road? | No. It stops just short of the end. One gesture should do one thing: dragging seeks, tapping chooses. |
| How do I look further ahead? | Drag the road. **Recentre** appears and returns to the arrow. |
| How do I open a stop? | Tap it for title, artist, reason, **Play now** and **Remove**. |

## Starting, stopping and everything between

| State | What it looks like |
|---|---|
| Opening the page | The accent line draws once from the arrow to the next stop, 300 ms. Not repeated. |
| Start | The parked dot opens into the arrow and the line ahead brightens, 220 ms |
| Playing | The arrow creeps forward, the solid road grows |
| Pause | The arrow closes into a parked dot, the line ahead dims, and movement stops |
| Buffering | The arrow stays put and the card says "Loading". No spinner on the road |
| Seeking | The arrow slides to its new place, 220 ms |
| Song ends | The arrow drives from the fork to the next stop, then the view glides up, 450 ms in all |
| Next | The same, 320 ms |
| Previous | The view glides back down |
| Route selected | The line swings onto the branch, 260 ms |
| Route taken | The view turns: the route straightens, the old queue bends to the side, 500 ms |
| Playback error | Parked, with the reason on the card |

With Reduce Motion, all of these change without moving. Every animation can be
interrupted: pressing Next twice must land on the right song at once.

## Special cases

| Case | Road |
|---|---|
| No good alternatives | A plain road. Never pad with weak ones |
| Repeat one | The next stop is the same song; no alternatives |
| Repeat all | After the last stop it leads to the first again |
| Shuffle | Follows the real shuffled order |
| Queue ends, Auto-Play off | The road ends; alternatives become ways to carry on |
| Not analysed | Road without alternatives |
| Playing on a computer | Shows the computer's song, position and stops. No alternatives until R4 |
| Nothing playing | Message, no road |

## Alternatives

**Correction (2026-12-23).** This plan first said the station engine's runners-up
could be shown as alternatives. Tested, they can't: in 80 trials on invented
libraries, **every** runner-up had the same main genre as the next song. That is
what the engine is for, so "Jazz" would never have appeared.

At the next fork, offer at most two, one of each kind:

| Kind | How it is found | How often, in the test |
|---|---|---|
| **Another genre** | The closest artist whose main genre is none of the current artist's top three, and who is still related (affinity of at least 0.1) | 38% to 95% of songs; none when no artist spans two genres |
| **Another mood** | A closely related song with clearly lower or higher energy | Always, but the invented energy values were random, so expect less |

- The whole search took under 11 ms at 10,000 songs on a desktop, so speed isn't
  the worry. Quality is, and only the real library can show that.
- **Follow the new direction, don't just visit it.** The route is a station
  opened from the alternative song, as Auto-Play does. In a 150-song library,
  only 5 of 22 such routes reached 5 songs: hide a route with fewer than 5.
- **Only songs that can play now:** on this phone, or streamable at the moment.
- **Labels:** the genre's name, "Calmer" or "More energy". Never "cluster" or
  "reseed".
- **Use a separate station**, opened from the playing song. The live one has
  already moved on: it picks about 4 songs ahead.
- **No genre tags in the library:** offer mood only.
- Worked out once per song, off the UI thread. The road never waits for it.

### What taking a route changes

Auto-Play, shuffle and "Play next" each already set queues aside in their own
way, so the rules have to be exact:

- **Songs added with "Play next"** normally stay in front. A route would then
  start after them, not at the fork. Taking a route sets them aside too, and
  **Back** returns them.
- **Auto-Play turns on**, because a route has no end. If it was off, Back turns
  it off again.
- **Shuffle turns off.** Shuffle replaces the queue with the whole library, so
  Back must return to that, not to a copy of thousands of rows.
- **Back to my queue** restores the songs that were still to come, in order,
  after the playing song. Songs heard meanwhile aren't replayed.
- The set-aside queue survives closing the app. It is dropped when the user
  plays something else, and taking a second route keeps the **first** queue.

## Engineering view

The drawing is the easy part. These decide whether it feels solid:

1. **The player leads, the road follows.** The road is worked out from the
   player's state. An animation never triggers playback and never waits to
   finish before the state is true. Otherwise quick taps, headphone buttons and
   the lock screen leave it out of step.
2. **Taking a route is one change.** Selecting only lives in memory. Confirming
   makes one `replaceRows` edit, which already exists and never touches the
   playing song. Before it, check that the queue is still the one the user was
   looking at; if not, work the route out again.
3. **There is a deadline.** The next song is prepared before the current one
   ends. A change in the last moments may cause a gap or play the old song.
   Alternatives close before that; R3 measures how long is needed on each phone.
4. **`startRadio` can't be reused:** it starts playing straight away. `AutoPlay`
   needs a new operation that sets the old queue aside and moves the station's
   starting point without touching the current song.
5. **Gestures compete.** The road sits in a sheet that closes when dragged down,
   scrolls when dragged, and has an arrow that drags. The arrow claims touches
   that start on it, the road takes the rest, and the sheet closes only from its
   handle and header.
6. **Undo can't be a normal message.** The app's messages appear behind an open
   sheet: in a test, Undo was drawn but couldn't be tapped. The queue sheet needs
   its own.
7. **The same song can be queued twice.** Follow queue rows, never file paths.
8. **Playing on a computer is different.** The phone hands over a whole queue
   today (`ComputerRemote.select`). Changing only what comes next may need a new
   Companion command, so it waits for R4.

**Effort and risk:** R1 is small. R2 is the most work, because of interruptions.
R3 carries the most risk, because it changes the queue while music plays.

## C1: precise playback time

`PlayerController.position` changes **once a second** (`_syncTicker`). That is
fine for "1:42", but the arrow would jump, and timed lyrics can light up to
0.75 s late, even with the 0.25 s head start they have now.

This is smaller than first planned: on the phone, `livePosition` is already
exact whenever it is read. What is missing is reading it at the right moment.

- [x] A helper that wakes up at a given song time, and re-plans on play, pause,
  seek, song change and buffering. Used by lyrics, the arrow and the seek bar.
- [x] Playing on a computer: its position arrives once a second, so estimate in
  between. Lyrics read the phone's own time today; make them follow the
  computer.
- [ ] Set the lyrics' head start again. 0.25 s was making up for the slow
  updates and may now be too early. Check on the speaker and on Bluetooth, which
  adds its own delay.
- [x] Stops completely in the background.

## R1: stops, geometry and still drawing

- [x] `mai_an_core/lib/src/song_road.dart`: pure Dart, next to
  `graph_layout.dart`. Takes stops and alternatives; returns lines, sign
  directions, stop positions and label boxes. Same input, same road.
- [x] Colours from the accent and `SurfaceTones` only, with at least 3:1
  contrast for the arrow, route and signs, and 4.5:1 for text. Check yellow,
  silver, sand, a very dark accent and a very light one, in both themes.
- [x] Labels never touch a road or each other. Nothing under 12 px.
- [x] Small phones, landscape and large text. At the largest text sizes, the
  road runs narrow on one side with the songs as a list.
- [x] The old Roadmap stays until R3 (D14). No debug switch was needed.
- [x] iPad and landscape: the road keeps a comfortable width beside the list.

## R2: movement, playing and seeking

- [x] The states above, driven by one state object with tests for each change,
  including interrupted ones.
- [x] Play/pause, Previous and Next below the road. The sheet hides the player's
  own buttons, so they are needed here; List gets the same row (P4).
- [x] Dragging the arrow: 48 dp touch area, seek on release only, light haptic
  when it reaches either end. Screen readers use the seek bar on the player.
- [x] Dragging the road, and Recentre.

**Fast by design**

- **Draw only when something would visibly change.** The arrow moves about 1 px
  a second over a 4-minute song, so it needs only a few small updates a second,
  not 60 or 120. While driving, use a timer from C1, not a continuous animation.
- **Two layers:** road and stops (redrawn when the queue or selection changes),
  and the arrow with the driven road. Moving the view moves the layers.
- **The road's background is solid.** The sheet's live blur would otherwise be
  recalculated on every update.
- Lines and text are worked out once per queue change.

**Budget, in profile mode on the Pixel and the iPhone**

| | Target |
|---|---|
| Road visible after opening | under 100 ms |
| Alternatives ready | under 500 ms |
| Tapping a route to seeing it selected | under 100 ms |
| Gliding and dragging, 95% of frames | under 8 ms |
| Updates per second while driving | 8 or fewer |
| Updates while paused or hidden | 0 |

## R3: alternative routes

- [x] Alternatives from the station engine, with the rules above.
- [x] Select, Cancel, **Take this route**, Back to my queue.
- [x] Back restores the queue, Auto-Play and shuffle as they were.
- [x] Screen readers get a list in road order: next, then alternatives, then
  later songs, each with its actions.
- [ ] Tests: cancelling changes nothing; Back restores the exact queue; the song
  ends while a route is selected; the queue changes while a route is selected;
  confirming close to the deadline; turning twice; shuffle; repeat; songs added
  with "Play next"; closing and reopening the app; headphone and lock-screen
  buttons during a change.
- [x] Then remove the old map: `queue_roadmap.dart`, the Distance slider and the
  pulse.

**Check on the real library before R3 is finished** (a copy, printing totals
only, never titles or paths):

- [ ] How often a song has one or two alternatives. One is fine; if most songs
  have none, loosen the rules.
- [ ] Whether they are any good: the user listens to 10 of them.
- [ ] How long they take to work out.

## R4: Companion

- [x] Draw the same road in `mai_an_mac/src/ui/player.dart`, from the same core
  geometry and the Companion's own accent.
- [ ] Alternatives while playing on a computer, with a new command if needed.
- [ ] `stations.roadmap` and `songRoadmap` gain the new fields. Existing ones
  (`x`, `y`, `neighbors`, `clusters`) stay, so older versions keep working.
- [ ] Check new phone with old Companion, and old phone with new Companion.

---

# Part 2: lyrics, player and queue

## L1: lyrics

Today the current line only gets brighter. It keeps the size and weight of
every other line, and it can light up late (C1).

- [x] **On time.** Each line lights from C1's clock, not the one-second tick.
- [x] **Clear focus.** The current line is larger, in full white with a soft
  glow in the accent colour. Others shrink and fade the further they are.
- [x] **One connected movement.** The old line settles back as the new one
  rises, while the list glides so the current line stays in the same place.
  About 350 ms, shorter when lines come quickly, so it never falls behind.
- [x] **Instrumental gaps.** Three dots fill up until the next line, replacing
  the static ♪. This is exact, because both times are known.
- [x] **Word by word, only when the file has word times.** Some LRC files do,
  and `parseLrc` throws them away today. Keep them, and light each word as it is
  sung. Without them, light the whole line: guessing word timing looks wrong
  straight away.
- [x] **More room.** Lyrics use the header space too, not only the artwork's
  square.
- [x] **Cheap.** Size changes by scaling, so text isn't laid out again on every
  frame and never re-wraps mid-animation. Only lines near the current one
  animate. The glow is on one line only.
- [x] Untimed lyrics stay calm: readable, no false highlighting.
- [x] Keep tap to play from a line, holding while the user scrolls, **Follow**,
  and Reduce Motion.

## P1: bugs

Each was reproduced in a test on 2026-12-23, except the badge, which shows in
the screenshots.

- [x] **Long titles push play/pause off-screen.** A 103-character title on
  360×640 puts the button at y=756. Limit the title to 2 lines and the artist
  line to 1, with the full text in ⋯.
- [x] **Swipe down stops closing the player** once the page can scroll. Closing
  must also work from the top of a scrolled page.
- [x] **Artwork distorts while opening** (291×183 halfway). Use a
  straight-line `RectTween` for the Hero and animate the corner radius.
- [x] **Clear stops the music and can't be undone.** Clear only what is next,
  and offer Undo.
- [x] **The queue shows 15 songs at most**, while saying "59 remaining".
- [x] **The Dynamism badge moves the layout** when it appears.

## P2: full player

```
            ───              handle: drag or tap to close
        [ artwork ]          swipe to skip, double-tap sides for ±10 s
          FLAC 24/96         tap for quality
 Title                  ⋮    2 lines at most
 Artist · Album
 ━━━━━●──────────────
 1:42                5:21
          Plays on
    Lyrics        Queue
  ⏮       ( ▶ )       ⏭
```

(As changed in D1. Large text and a phone on its side keep two rows.)

- [x] Transport directly under the seek bar. Play/pause is the strongest thing
  on the page.
- [x] Shuffle, Auto-Play and repeat move to the queue. Show a small mark on
  **Queue** when any is on, so the state isn't hidden.
- [x] ⋯ holds add to playlist, send to a friend and Dynamism.
- [x] Remove "NOW PLAYING", the down arrow, tap-to-pause on the artwork and the
  Auto-Play border. The handle keeps a full-size, labelled "Close" target.
- [x] Use the accent for controls (D11), with enough contrast in light and dark.
  Today the mini player uses the artwork colour and the full player the accent.
- [x] Quality fits the time row at any length: "AAC 320 · your choice" shortens
  before it pushes the times apart.
- [x] **Landscape and iPad:** artwork or lyrics on the left, controls on the
  right. Today it is the portrait page, scrolled.
- [x] Keep: large text and "Playing on <computer>".

## P3: motion

- [x] Opening, closing and skipping follow the finger and settle by speed.
- [x] Play/pause morphs. Artwork shrinks slightly when paused.
- [x] Timings come from `Tokens.motion*`. Reduce Motion is respected everywhere;
  today only the lyrics do.

## F1: covers for songs that aren't playing yet

The new queue rows and road stops show covers, but the player finds a cover only
for the **playing** song (`_ensureArt`).

- [x] Ask for a cover when a row or stop comes into view, through the existing
  `MaianNative.resolveArtwork`, a few at a time.
- [x] Decode at the size shown and keep a limited number in memory.
- [x] Clear placeholder for streamed songs and songs without a cover.
- [x] Fetch the next song's cover and colour early, so song changes don't flash.

## P4: queue

- [x] Flat rows with covers instead of bordered cards. No green artist names.
- [x] Playing song pinned. Sections: **Next up** and **Auto-Play**, which keeps
  its "from <song>" note.
- [x] Swipe to remove, with Undo inside the sheet. Screen readers get a Remove
  action.
- [x] Undo also takes back the "not this" that removing an Auto-Play song sends
  to the station. Otherwise the song returns but stays disliked.
- [x] Shuffle, Auto-Play and repeat in one row at the top, replacing the
  paragraph-long notices.
- [x] **Keep what the old screens offered:** Save as playlist, and the Auto-Play
  sheet with its Analyse button and "some songs aren't analysed" mark.
- [x] Smooth with a very long queue: shuffle queues the whole library. Test with
  10,000 songs.
- [x] Play/pause, Previous and Next at the bottom, for List and Roadmap.
- [x] Close by the handle or header. The X goes.
- [x] Keep the **List / Roadmap** switch. The name fits now.

## P5: mini player

- [x] Progress moves to an inset line at the bottom, clear of the corners.
- [x] Drop Previous; keep play/pause and Next. Swiping still goes back.
- [x] Swipes move the title and artwork with the finger.
- [x] Use the accent instead of the artwork colour (D11).
- [x] ~~Keep the iPhone dock rules in `mini_player_presence.dart`.~~ Deleted: the
  dock is gone.

---

## Z1: finish

**Extra polish, in order of value**

- [x] **Lyrics while seeking:** dragging the seek bar with lyrics open shows the
  line at that moment.
- [x] **One change of song:** cover, background, title and arrow change
  together, instead of each at its own pace.
- [x] **Seek bar** thickens slightly while held and shows the time.
- [x] **Vibration:** a tick when a route is selected, a click when it is taken.
  Three vibration settings belong to a screen the app no longer shows
  (`network_tap`, `network_walk`, `network_reseed`); rename and reuse them.
- [x] **Swipe up on the player** opens the queue.
- [x] **One hint, once:** "Tap a grey road to change direction".
- [x] **Keep the screen on** while timed lyrics are open and playing. A setting,
  off by default.

**Left out on purpose:** a waveform seek bar (every song would need decoding
first), beat-driven effects, 3D, and automatic route changes.

**Before release**

- [x] Remove code and settings nothing uses any more.
- [x] `CHANGELOG.md` entry.
- [x] `docs/site.json` describes the Roadmap as a path "on that map", which will
  be wrong. Update the text and screenshots.

---

# Checking each step

- `flutter analyze` and `flutter test`; `dart test` in `mai_an_core` when it
  changes.
- Tests that describe the old design must be **rewritten to the new
  behaviour**, not deleted: `now_playing_layout_test.dart`,
  `now_playing_controls_test.dart`, `stations_rpc_test.dart`, and
  `song_graph_test.dart` in core.
- Time-based behaviour is tested with a controlled clock, not real waiting.
- Screenshots at 360×640, 390×844, 412×915, landscape and iPad, light and dark,
  at normal and 3.1× text, with Reduce Motion and Increase Contrast.
- On real phones: a phone call or another app interrupting, Bluetooth, the lock
  screen, and going to the background during an animation.
- The user checks it on a phone before the step is marked done.

**Needed before R3:** a copy of the real library, and time on both phones.

# Risks

| Risk | What we do |
|---|---|
| The road looks good but people use the list | It opens on whichever was used last. Judge after phone testing |
| Alternatives are dull or too alike on the real library | The check in R3 decides how many to show |
| Changing the queue near the end of a song causes a gap or a wrong song | Alternatives close early; tested on both phones |
| The movement drains the battery | The update limit in R2 is a requirement, measured on both phones |
| Hidden gestures | Every gesture has a visible or screen-reader alternative |
| Moving shuffle and repeat adds a tap | State mark on Queue; revisit after phone testing |
| Back to my queue restores the wrong thing | Exact rules above, and a test for each combination of Auto-Play, shuffle and "Play next" |
| It is a lot to land at once in 5.3 | Every step can ship alone, and the old Roadmap stays until the new one is complete |
| Older phones and Companions | Reply fields are only added, never changed |
