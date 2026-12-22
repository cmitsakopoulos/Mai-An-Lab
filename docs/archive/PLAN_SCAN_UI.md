# Library scan: progress that moves, a page that stays still (5.3.0)

Status: built 2026-12-20 in one pass (uncommitted, awaiting Pixel check);
log in `docs/LOG_5.3_FIXES.md`.

Changes from the plan while building:

- Songs don't appear in the list while a big scan runs: a large scan runs
  in the database's bulk mode (indexes off) and a partial list mid-way
  would show wrong counts. The list updates once, at the end.
- The done line replaces the "Scan complete. Indexed N items." snackbar
  (that count was the files read *this* scan, which looked like the size of
  the library: the "365 songs" report).
- The status bar line comes from the same report, but only iOS has a scan
  card (`FiniteJob`); Android shows the scan in the Library only, as before.

## What's wrong (from the code)

- **Looks stuck.** The scan has long silent stretches with a frozen bar and
  the same line of text:
  - "Calculating library size..." covers listing the folder, comparing it
    with the database, deleting rows of files that left, the "ignored files"
    pass and loading artist aliases (`library_scanner.dart` run()).
  - Every 500 files the batch is written to the database with no message
    (`insertTracksBatch`), after the bar has already moved past them.
  - After the last file the bar sits at 100 % through the index rebuild
    (`endBulkImport`), the checkpoint, orphan pruning, the 4.0 tag read and
    the tag rewrite pass, then the whole library reloads and the stations
    graph is rebuilt, all without a word.
- **The whole page refreshes.** Each progress tick (every 50 files) calls
  `LibraryController.notifyListeners()`, and the Library screen rebuilds
  everything off that one listenable: header, search bar, view bar, the
  song list (`library_screen.dart` `_screen()`). On a 1,200-song library
  that's ~25 full rebuilds during reading alone, plus the ones per message.
- **Slow.** Tag reading starts a new isolate per 50 files; database writes
  wait for reading (and reading waits for writes) instead of overlapping;
  the reload at the end re-reads and re-sorts everything even when a few
  files changed.

## Stages

### S1. Scan progress is its own listenable
`ScanState` (a `ValueNotifier`: stage, done, total, current file, started)
replaces `scanning/scanProgress/scanStatus` on the controller. Only the
banner listens to it; the page rebuilds once when a scan starts and once
when it ends. The song list never rebuilds during a scan.

### S2. Stages in words, with counts
The banner shows one line per stage, and the bar knows which stage it is in:

1. "Looking through your music folder…" (with a running count of files
   found as the walk goes: "Found 830 files")
2. "Comparing with your library…" then "1,240 files · 36 new, 2 changed,
   1 gone" (or "Nothing new" and the scan ends early, as now)
3. "Reading tags · 120 of 36 · Song name.flac" (the bar moves per file
   batch, as now, with time left once it's known)
4. "Saving to your library…" (per batch of writes)
5. "Tidying up…" (index rebuild, orphans, checkpoint)
6. "Updating tags in 4 files…" / "Reading tags for the 4.0 library…"
   (only when there are any)
7. Done: "Added 36 songs · 2 updated · 1 removed", shown in the banner for
   2 s before it folds away, instead of "Indexed 36 items."

The status bar card mirrors the same words.

### S3. A banner that animates
- The bar animates between values (no jumps), and the stage line
  cross-fades when it changes.
- Indeterminate stages (walk, tidying) get a slow shimmer instead of the
  default sweep, so a long one still looks alive; a small counter keeps
  ticking where there's something to count.
- The banner slides in and folds out (size + fade) instead of popping.
- Reduce Motion: no shimmer, no slide; text still updates.

### S4. Faster
- One long-lived tag-reading isolate for the scan instead of one per 50
  files.
- Reading and writing overlap: batch n+1 is read while batch n is written.
- New songs appear while the scan runs: after each written batch, the list
  adds them (no full reload; the controller merges the batch's rows).
- The end-of-scan reload only runs when the scan changed something, and
  the stations graph rebuild happens in the background after the list is
  back.
- Measure before and after on the Pixel (debug log line with time per
  stage) so we know where the time goes on a real phone.

### S5. Tests
Stage order and counts from a scan of a temp folder (new, changed, gone,
nothing new), the banner not rebuilding the list (a build counter), the
done line, Reduce Motion.

## Questions

- None blocking. The "365 songs" report needs where it showed (Library
  caption, a view, Home, the graph): the Mac sees 1,238 songs on the Pixel.
