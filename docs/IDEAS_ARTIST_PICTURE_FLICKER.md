# Artists' pictures flicker when a row opens or closes

Seen by the user on build 85, 2026-12-26. Phone only: the Companion opens an
artist as its own list and folds nothing. Cause found and measured. **Ideas 1
to 3 are built** (build 86): opening or closing an artist rebuilds no other row,
and no picture goes blank. `mai_an_flutter/test/folding_rows_test.dart` keeps it
so. **Ideas 4 and 5 are built** too, after build 86. Nothing here is left to do
but to look at it on a phone.

## What happened

It redrew every time, and more than that. Tapping one artist threw away
every row **below** it and built it again. This happened **twice per tap**:
once when the fold started, once when it ended. Each rebuilt row showed the grey
person icon until its picture has been looked up again. That is the flicker.

Measured with 40 artists on a 400 × 860 screen, opening and closing the third:

| | Rows thrown away and rebuilt | Pictures blank |
|---|---|---|
| Open | 15 | 9 of 9 below, for 2 frames; then 6 more, for 2 frames |
| Close | 15 | up to 7, for 2 frames; then 9, for 2 frames |

The test's disk is fast. On a phone the blanks can last longer.

## Why

1. **Rows are matched by position, not by who they are.** `_FoldingRows` in
   `mai_an_flutter/lib/library/browse_view.dart` uses `ListView.builder`. The
   rows do have keys, but the list is never told how to find a key at its new
   position. When rows are added above, position 7 holds a different artist,
   so the row there is discarded and made again. The end of the fold moves the
   positions a second time.
2. **A new row has forgotten its picture.** `LibraryPicture` in
   `library_pictures.dart` always starts with no file and asks again. That
   checks the disk and also writes a new date on the file, for a picture that
   was on screen a moment ago. The decoded picture is usually still in memory;
   only the name of its file is missing.

## Ideas

### 1. Let rows keep their identity (the real cure): built

Give both `ListView.builder`s in `_FoldingRows` a `findChildIndexCallback`,
from a key → position map made once per list, not a search per row. While a
fold runs, positions below it are shifted by the folding block, so that case
needs its own sum.

Tried: rows rebuilt went from 15 to **0**, blank frames to **0**.
Genres and Albums use the same list, so they gain too.

### 2. Remember where a picture's file is: built

Keep a small hash → file map in `LibraryPictures`, so a row starts with its
picture on the first frame. `SongCover` already works this way. If the file
turns out to be gone (Android may clear the cache), forget it and look again.

Tried alone: blank frames went to **0**, though the 15 rows were still rebuilt.
Worth having as well as idea 1, because it also covers what idea 1 can't:
scrolling back up, artists inside a genre when its fold ends, and the Edit
sheet, playlist covers and Metadata, which use the same widget.

### 3. Write the file's date once, not at every look: built

`_file` sets the date each time so that the oldest pictures are cleared first.
Once per app start is enough for that, and saves a disk write per row.

### 4. Stop counting through the whole library for every row: built

Each artist row asks for `greyOfArtist` and `greyOnlyAlbums`
(`library_controller.dart`) whenever it is drawn, and each of those walked the
full song list. Album rows did the same with the songs not on the phone.

The songs are now sorted out by artist and album in one walk
(`mai_an_flutter/lib/library/library_songs.dart`), when first asked for after
the library changed. `test/library_songs_test.dart` checks every answer against
a full walk.

Time per artist row, in a test on the laptop:

| Songs | Before | After | The one walk |
|---|---|---|---|
| 1,238 | 8 µs | 0.1 µs | up to 6 ms |
| 20,000 | 244 µs | under 0.1 µs | about 30 ms |

So a library of about a thousand songs gains little that can be seen; a large
one does. Not measured on a phone.

### 5. Redraw only the row that changed: built

Opening one artist, ticking a song, or playing and pausing redrew every row on
screen, and a tick redrew the whole Library page, header included.

- A song row (`mai_an_flutter/lib/library/live_track_row.dart`) watches the
  player and the selection itself, and redraws when its own song starts, stops
  or is ticked. The Tracks list and the songs under an album share it.
- The other rows (`_BrowseRow` in `browse_view.dart`) keep what they drew until
  they are opened or closed, or the library changes.
- The page redraws when selecting begins or ends, not at each tick.

`mai_an_flutter/test/library_redraw_test.dart` names the rows that may redraw
for each of these.

## Next

Look at the lists on the phone: Artists, Albums, an artist inside a genre,
selecting several songs, and the playing song's highlight.
