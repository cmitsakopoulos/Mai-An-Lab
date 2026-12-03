# Plan: the computer as your music home

> **Standing instructions for the overnight build (from the user, 2026-12-03),
> kept here so context compaction can't lose them:**
>
> "This is an overnight job … Start of course from the beginning, v3.3 …
> Work in steps, schedule 1h timers and pause to resume once they're done.
> When you finish something, commit, summarise in the plan to reduce context
> wastage, then continue. Always check the plan to ensure all features have
> been implemented correctly and nothing has been forgotten — if you believe
> some feature is necessary for user experience and we have forgotten to plan
> it, add it and remember to note why you did that. … always check the plan,
> work sequentially and carefully to implement, test and critically evaluate
> your design choices. We discuss and change things in the morning. Proceed
> until before v5."
>
> How this is being done: an hourly resume timer; one branch per release
> (`companion/3.3`, then `library/4.0` cut from it, then `tools/4.1`);
> every step commits with tests and gets a line in **Progress** below.
> Nothing is merged to `master` or pushed: that waits for the morning review
> and the Pixel check. Additions to the plan are marked **[added overnight]**
> with the reason.

## Progress

| Step | State | Commit | Notes |
|---|---|---|---|
| — | started 2026-12-03 00:47 on `companion/3.3` | — | — |
| 1a | done | cb99c5c | Sidebar regrouped; **Devices** page = phone card + Mac card (disk via `df`, macOS version in state `mac`) + Worth a look + Phone health + Updates + Problem reports + log. Router `#page/section` → `#sec-<section>`; aliases keep `#phone`/`#updates`/`#reports`. `.toolbar`/`.sec`/`secHead()`/`stateBox()`; `mai_an_mac/DESIGN.md`. **[added overnight]** render errors are caught per part and toasted: before, one exception showed "Companion stopped" (found while building this). Listening's nav slot comes with 1d. |
| 1b | done | d9769b9 | **Phone**: `lib/sync/settings_meta.dart` gives every manifest field `group`, `keywords`, `default`, `advanced`; manifest also sends `groups`. Additive, no protocol bump (RELEASING.md). Test: every field has a group, no stray meta keys, defaults = a fresh install's values. **Mac**: Settings is one page, rail of groups + scroll-spy, sticky group heads, search over label/help/key/section/keywords with `<mark>` highlights and rail counts, filters Both/Phone/Mac and Changed, advanced rows folded per card ("Show N advanced"), Phone system folded, `#settings/<group>` and `#settings/<key>` (unfolds and flashes the row; waits for the manifest). Old phones without `group` are placed by section. `tool/demo_rpc.dart`: the demo now answers RPC (fake manifest, set, raw config). Choices: device badge sits on each **card** (cards are per device, so per-row badges only repeated it); cards are named by what they hold (Qobuz, Soulseek, Library tabs…) not the phone's section names, which read wrong under a different group. **[added overnight]** a *Look & feel* group (glass, accent, category colours fit none of the planned groups, and folding them into Phone system would hide common settings); **Reset** to default on rows in the Changed view (a list of differences invites putting one back). Plan's "phone settings search finds pages but not rows" was stale: row search shipped in 536b3d4. Follow-up for parity: database/cache tools (wipe, recompute, PCA) have no RPC yet, so Advanced holds only config.toml. |
| 1e | done | ef9f798 | Done before 1c because Home is mostly covers. **Phone**: `art.covers {paths}` (`lib/sync/art_rpc.dart`) resolves each path's cover the way the player does (`coverFileFor`, cached per album), uploads each distinct cover once to the Mac's existing art store (`POST /api/v1/now/art`, key = sha1 of the cover file), answers `{covers:{path:key\|null}}`; ≤60 paths, ≤1 MB per cover, upload failure → `unavailable`. New method, advertised in `can`: no protocol bump. **Mac**: `src/covers.dart` `CoverIndex` keeps path→key in `cache/covers.json` (≤40k entries), remembers "no cover" for a day, re-asks when a key was pruned, never records offline answers, serialises lookups; `POST /api/covers {paths≤200}`. Art store cap 200 → 2000 files (~60 MB), pruned every 25 uploads to 90%; library uploads no longer push a state event (only the playing cover does). UI `/js/covers.js`: `coverArt` (placeholder + lazy load via IntersectionObserver, batched) and `mosaic`. Used on Playlists (rail + header; colour moves to a corner swatch) and Library rows. Plan said "RPC blob handles": reused the art upload instead, since blobs are in-memory and short-lived while covers must outlive a session. Demo: three albums have covers, Drukqs shows the placeholder. `live_rpc_check.py` probes `art.covers`. |
| 1c | done | d74e834 | Home rebuilt (`page_home.js`). Device status is one line under the greeting (`Pixel 8 · USB cable · 72% · 56 GB free`) with a red "N things to look at" link to Devices; the tiles, warnings and phone hero are gone from Home. **Now playing** hero: 168 px art, title, artist/album links, prev/play/next, Queue, and the next four tracks (double-click plays). **Right now** (transfers, playlist edits) shows only when something moves. Shelves, each hidden when empty: **New from your artists** (`search.landing`, refetched every 10 min while on Home; "Check now" → `search.refresh_releases`; click searches Qobuz for it to download), **Your playlists** (mosaics; open → `#playlists/<id>`, play loads the playlist), **Recently added** (albums from the 400 newest tracks; play sorts paths numerically, as album folders are numbered), **Recently played** (last 16 distinct tracks; "History" → `#library/recent`), **Your week** (time, listens, skips, top artist, 7-day bars → Listening). Mac: `LibraryLink.stats({days})` + `GET /api/library/stats?days=` (time per play = its seconds, or the track length for a completed play without; per day/hour/weekday; top artists/albums/tracks/genres; library formats, lossless share, bitrate bands, adds per month), tested. Pairing hero stays first on Home until a phone has paired; when paired but away, a short "isn't connected" card links to Devices. Deep links `#playlists/<id>`, `#library/recent|top` added. Demo answers `search.landing`/`search.refresh_releases`. Not done: **"seen"** on releases: the phone has no seen/dismissed state for releases, so adding one is a phone DB change; left for the morning (a Mac-only hide would drift from the phone). |
| 1d | done | 463d11b | **Listening** page (`page_listening.js`, sidebar Shape group, `g y`; no number key so Devices/Transfers keep 9/0). Range 7/30/90/all. Tiles: time, played through, played-through share (split bar), different tracks/artists; time and listens vs the period before (`stats` gains `prev`, `tracksPlayed`, `artistsPlayed`, `first`; tested). Time per day (7/30), week (90), month (all). Top artists/albums/tracks/genres with covers and share bars; click filters the Library, double-click plays, "Play these" on tracks. Hour-of-day and weekday charts with a one-line summary ("Mostly in the evening, most on Tuesdays"). Library: formats, bitrate bands, lossless share, adds per month. Works offline (Mac mirror). Demo plays now span four months. **Not done, deliberately:** "what you chose vs what Auto-Play/radio chose": the phone never records a play's source (the ledger line and `playback_history` have none; `seed_path` is only set by Jarvis), so it needs a phone schema change; moved to 4.0, whose relational `plays` table gets a `source` column (see 2b). No `stats.summary` RPC: the Mac's mirror already holds every field the phone records about plays. |
| 1b+ | done | caa6e1b | Settings → Advanced gains "Database, caches and backup" linking to Devices (`#devices/care`). The 1b note was stale: those tools already had RPC (`maintenance.run`, `phone.maintenance_state`, Pack 4) and live on Devices; duplicating the buttons in Settings would give two places to wipe a database, so it links instead. |
| 3.3 | ready | 50c53b5 | CHANGELOG `[Unreleased]` written (planned as 3.3.0; moved under the version on release day); versions 3.3.0 / build 8 on both sides. Anatomy audit: all 12 pages have a title row; no `.section-title` left. Phone 1213 tests, Mac 143 pass. **Stage 1 left for you:** check Home and Listening on the Pixel with real data ("Done when"); release per RELEASING.md. |
| 2.1 | done | 90f1529 | `mai_an_core/` (pure Dart, `sqlite3`): `py_num`, `py_text` (+ Unicode tables), `tinytag` (reader), `tagger` (writer), `metadata_objects` moved with `git mv`; the phone keeps one-line re-export shims at the old paths, so no phone import changed. Both apps depend on it by path. Core test reads and rewrites FLAC, M4A and ID3v2.4 fixtures. |
| 2.2 | done | dc9fe44 | `Catalogue` (`mai_an_core/lib/catalogue.dart`), tables beside the 3.x ones: `locations` (first one is master), `songs` (`uid`, `meta_rev`, `match_key`), `files` (tech facts, `written_rev`, unique per location+path), `song_revisions`, `proposals`, `match_review`, `plays` (song-keyed, `source`, `device`; repeats ignored), `catalogue_meta`. Matching: fingerprint, then ISRC, then folded artist+title (case, accents, punctuation, "feat." ignored) on the same album within 2 s. **Unsure** (other album or 2–6 s apart, or several candidates) → a new song + a `match_review` row; never a silent merge. A copy whose tags differ, or a known file whose tags were changed by another program, makes **proposals**; an emptied tag never proposes a clear; a stale file's tags are ignored (it's waiting to be rewritten). `editSong` = one revision per call, unknown fields refused, supersedes open proposals for those fields. `revert(rev)` = a new `undo` revision, skipping fields changed since. Reject a proposal → its file is rewritten. `mergeSongs` moves files and plays, fills gaps, is its own revision. Each call is one savepoint (a failure leaves nothing half-done). 35 tests. Choices: `song_artists` and `artwork` tables from the plan row are left for 2.7/2.10, where their shape is clear (artist/album stay text on the song for now, like the phone's tables); a matched copy starts stale even when its tags agree, as only a rewrite guarantees artwork and fields its tags lack. |
| 2.3 | done | 7d403b7 | `importPhoneLibrary` (`mai_an_core/lib/import_3x.dart`): every `tracks` row → song + file at the phone location (codec, bitrate, length, added date), `playback_history` → `plays` (seconds kept; a Jarvis seed → source `jarvis`, otherwise unknown: 3.x never recorded it). **Additive and repeatable**: old tables untouched (they still drive the phone until each moves over); a rerun adds only new tracks and history rows (watermark on the history rowid) and drops files whose track is gone (song and plays stay); first run backs up with `VACUUM INTO`. Plays of tracks no longer in the library stay only in `playback_history`. **[added overnight] origin `3x`**: the old tables keep one artist per track (album artist, else artist; "Unknown Artist/Album" placeholders) and no composer/ISRC/disc, so imported songs hold guesses. Writing those into files would overwrite real tags (a compilation's track artists → "Various Artists"), so imported files are never rewritten until a scan has read them, and that first read replaces the guesses silently (no revision), except fields edited meanwhile. Nothing is proposed during import. Playlists link through `files(location, path)`, no new table yet. Tested on a fixture with the 3.x DDL; 2.4 tests it on a database made by the phone's real migration. |
| 2.4 | done | 59957dd, 065ac1b | **Phone adopts the catalogue** (`lib/data/catalogue_sync.dart`). On open: catalogue tables, then `importPhoneLibrary` (first time: backup to `library.db.before-4.0`; measured ~1 s for 12k tracks + 40k plays on the Mac, so a few seconds once on the Pixel; reruns 5 ms). The scanner hands every file it reads to `addFile` with **all** its tags (`songTagsOf`: track artist and album artist apart, composer, disc, ISRC, lyrics) and facts (`fileFactsOf`); deletes drop the file, never the song or its plays. After each scan, files imported from 3.x are read once (progress "Reading tags for the 4.0 library: n/N") so their songs get real tags. A Mac metadata edit (`metadata_rpc`) is a song revision by `mac`, and the file it wrote is current (not when the format can't be tagged). Clear index keeps songs and plays (a rescan reattaches files); Wipe clears the catalogue. Every catalogue write is guarded: logged, never fails the scan/edit/listen it rides on. **Play source**: queue rows carry `_source` (`jarvis` from the assistant, `playlist` from playlist play); auto-play rows are `autoplay`; the rest `you`; queuing a row by hand makes it `you`. It travels MediaItem extras → ledger line `src` → `plays.source`. No separate `station` source: "Start radio" is auto-play from a seed, so it's `autoplay`. Golden dumps skip the catalogue tables (they're the port's, like the companion log). Old tables and the Mac link unchanged until 2.5. Tests: `catalogue_sync_test.dart` (scan with a real FLAC, 3.x upgrade with real `migrateLibrary`, the read pass, Mac edit, clear/wipe, ledger → plays with source, queue sources). Phone 1219, Mac 143, core 44. |
| 2.5 | done | 3523576, d148160 | **Deviation, for the morning:** the plan said link protocol 3 with min 3; I kept protocol 2 and added optional fields, which RELEASING.md says needs no bump (a 3.x Mac ignores them, a 4.0 Mac with a 3.x phone just has no songs). 4.0 is still major for the database change. Raise the minimum later only if something needs it. **Phone:** the change log gains kind `song` (uid); track rows carry `u` (their song), plays carry `u` and `src` (who chose it), snapshots carry `songs` and `loc` (the phone's location uid). Songs travel without lyrics (size) and artwork (no shared art store yet). The catalogue's tables are made before the log is installed so its triggers exist; the first 3.x import starts a new epoch, so the Mac resyncs once instead of paging through 24k rows. A file moving to another song (a merge) logs its track. **Mac:** `catalogue.db` (its own file, as `companion.db` already has a path-keyed `plays`), a core `Catalogue`; the phone is its first location, so the master. Snapshots and deltas are mirrored into it in one transaction: `mirrorSong` (fields exactly as sent, no revisions: the phone keeps history), `mirrorFile` (origin `mirror`, never stale on the Mac), `forgetSong`, `pruneMirror` (full snapshots), plays by song with source. **[added overnight]** `songs.owner` (the location uid holding a song's truth; null = this database) so pruning only touches the phone's songs; a song a Mac file also holds becomes the Mac's instead of going (migrates in place). A delta with a `loc` the mirror lacks asks for one snapshot (an upgraded phone or Mac). A mirror failure is logged and never fails the link or loops resyncs. The Mac's pages still read `companion.db` until 2.10. **Known gap:** a merge on the phone (2.6+ review) moves plays, but deltas carry plays by history rowid, so the Mac loses the merged-away song's plays until the next snapshot. The phone should start a new epoch after a merge (2.6). Tests: core 48 (mirror), phone 1221 (log tests now count songs; new: snapshot/delta carry songs, `u`, `src`; the first import renews the epoch), Mac 148 (new `catalogue_mirror_test.dart`: snapshot, delta, missing loc → resync, broken mirror, restart). |
| 2.6 | done | 87a9b00 | **Mac locations** (`mai_an_core/lib/src/location_scan.dart`, `mai_an_mac/src/locations.dart`). A folder (or a drive, under `/Volumes`, with its volume UUID) is a location; adding one checks it exists and overlaps no other, then scans it. Paths are stored **relative to the root**, so a drive that mounts elsewhere keeps its files. The scan runs in a background isolate with its own connection to `catalogue.db`: unchanged size+mtime is skipped, tags and fingerprints are read **outside** any transaction and written 100 files per transaction, so the phone's link never waits long. Hidden files skipped; an untitled file is named after itself (like the phone); a file with no tags and no length is unreadable (retried next scan), never a nameless song. Gone files leave (songs and plays stay). A missing root = offline, nothing changed. Cancel stops after the current file and removes nothing. **Fingerprints:** Chromaprint `fpcalc -raw` (30 s), stored as `cp1:`+words, compared by bit agreement over small shifts (re-encodes are never byte-equal). ≥0.85 one song → same; several → review; ≤0.65 → certainly another recording (excluded from ISRC/tag matching, so a live take with studio tags stays apart); in between turns a sure tag/ISRC match into a review. **`fpcalc` isn't installed on this Mac** (`brew install chromaprint` enables it; I didn't install software). Without it, matching is tags + length as in 2.2. Reviews: `decide(same)` merges the Mac file's song into the candidate (a phone-owned song keeps its fields: the phone holds its truth; edits to it go through the phone in 2.7). Removing a location drops its files from the catalogue, never the disk, and songs left with no file, no play and no owner. Endpoints: `GET /api/locations`, `GET /api/catalogue/reviews`, `POST /api/locations/{add,scan,cancel,remove}`, `POST /api/catalogue/review`; **the page comes in 2.8** (Settings → Library & Files). The phone-merge epoch gap from 2.5 moves to 2.8, where the phone first gets a review list. Tests: core 57 (`location_scan_test.dart`: real FLAC/M4A, rescan, offline, cancel, untitled WAV, junk, fingerprint thresholds), Mac 152 (`locations_test.dart`: isolate scan, overlap, Mac copy joins a phone song, review → merge, remove). |
| 2.7 | done | aa20d1f | **Tag projection** (`mai_an_core/lib/src/projection.dart`, tagger projection mode via `owns`). Stale files are rewritten from their song by the device holding them: the phone after every scan (also when nothing changed on disk), the Mac after every location scan (same isolate) and a few seconds after the phone's songs change over the link. **Safety, found while building it:** the 3.x tagger replaced MP3/M4A tags wholesale, dropping cover art, ReplayGain and MusicBrainz ids. Projection mode keeps everything the song doesn't own (art unless a new cover is given, other frames/atoms/comments), drops tags of owned fields the song lacks, writes no "track 0", keeps an MP3's ID3 version (2.3/2.4), and refuses (file untouched) what it can't carry over intact (ID3v2.2, unsynchronised v2.4, unparsable frames). Every rewrite is parsed back (length within 0.5 s, title) before an atomic rename from a hidden temp file. Checked on 30 real files from `~/Desktop/Music` (copies in the scratchpad): decoded audio md5 identical, art intact, only owned tags changed. `markWritten` records the new size+mtime so the next scan doesn't read the rewrite as an outside edit. **[added overnight]** `locations.write_tags`: a Mac folder or drive takes tags **only when the listener says so** (`add(writeTags:)`, `POST /api/locations/write_tags`; the 2.8 page asks when adding); the phone does (its files were already written by edits). Why: adding a folder of someone's music must not rewrite thousands of files unasked. **[added overnight]** Two rule changes to 2.2: a matched copy whose tags agree with the song is current (2.2 made it stale, which would have rewritten every duplicate on the phone's first 4.0 scan); a file with open proposals isn't rewritten until they're settled (rewriting would erase what the listener is deciding about). Shared as `Catalogue.staleWhere`. **[added overnight]** Songs another device owns: `editSong` refuses (edits go through that device; accepting a Mac proposal on a phone song must call the phone's metadata RPC: 2.8), `mergeSongs` keeps their revision (else the Mac's bump outran the phone's next edit and missed it), and their files on the Mac never lose lyrics (the link doesn't carry them). **[added overnight]** The Mac's metadata editor (`metadata_rpc`) writes in projection mode for the fields it sets, so editing an MP3/M4A from the Mac no longer strips its cover art. Formats the tagger can't write (OGG, Opus, WAV, AIFF, WMA) stay stale and are counted `unsupported`. Artwork projection waits for an art store (2.10). Tests: core 71 (`projection_test.dart`: four covered fixtures generated with ffmpeg, ffprobe check when installed, field removal, owned lyrics, refusal, stale/edit/reject/disabled/missing/WAV, owned songs), Mac 153 (opt-in, reject → rewrite, phone rename follows), phone 1222 (stale file rewritten after a scan). |
| 2.8 | partly done | 73ea44b, 217ce62 | **Built: Settings → Library & Files on the Mac** (`src/ui/page_library_files.dart`, `/js/library_files.js`). *Folders and drives*: the phone (Master badge) and each Mac folder/drive with songs, files, scan progress and last result, a **Write tags** switch (turning it on confirms what will change; adding a folder asks once: "Keep in step" / "Leave them alone"), Scan/Stop, remove (confirmed; never touches the disk), and a Chromaprint hint when `fpcalc` is missing. *To review*: unsure matches (Same song / Different) and tags that disagree (Use it / Keep the library's), from the Mac's catalogue **and the phone's** (new phone RPC `catalogue.inbox`, `catalogue.review`, `catalogue.settle`, `lib/sync/catalogue_rpc.dart`; "On the phone" badge). A proposal on a song the phone holds goes through the phone's tag editor (`meta.track_tags` + `meta.apply`), so the file and the phone's library rows change together and the link brings it back; fields the editor can't set (composer, ISRC, lyrics) settle in the phone's catalogue, and a quiet scan rewrites the files behind. **The 2.5 gap is closed**: a merge on the phone starts a new companion epoch. Listing shared in core (`inbox.dart`). State carries `catalogue.rev` so the page refetches. Demo seeds a folder with a review and a proposal, and the fake phone answers `catalogue.inbox`. Tests: core 71, Mac 154 (`locations_test`: proposals listed, Mac song accepted, phone song refused unless applied there, reject is never an edit), phone 1223 (`catalogue_sync_test`: phone list, reject → rewritten on scan, merge → new epoch). **Not built, for the morning: choosing another master, copy rules, and the downloads inbox.** Why: making a Mac folder or drive the master turns the link around (today the phone holds every song's truth and the Mac mirrors it; a Mac master needs the Mac to send songs and the phone to mirror them, a protocol change on a phone in daily use). And the inbox and copy rules only mean something once the master can be elsewhere: with the phone as master, downloads already land on it. **A problem found while designing copy rules**, worth deciding first: when the Mac sends a copy of its own song to the phone, the phone scans it as a new song, the link mirrors that back, and the Mac ends up with two songs for one recording (mirrored songs aren't matched to the Mac's own). Proposal: copies carry the song's uid in a private tag (`MAIAN_SONG` in Vorbis/MP4 freeform/ID3 `TXXX`), written by projection and by the sender, and matching tries that uid first, so any device that sees the file attaches it to the same song. That makes copy rules, a master switch and the inbox safe to build. |
| 2.9 | done | 9e1cc28, 765c53b, 761dbf5 | **Play on this Mac** (`mai_an_mac/src/playback.dart`, `src/ui/mac_player.dart` → `/js/macplayer.js`). The mini-player has an **output picker** ("On This Mac ▾" / the phone; a phone without `play_paths` is shown greyed with why); switching hands over the queue and position (phone → Mac: the phone's queue, its position, the phone pauses; Mac → phone: `play_paths`, then seek, paused if it was). With This Mac chosen, play/enqueue/queue edits/shuffle/repeat from every page act on the Mac's own queue; the queue drawer and Now playing draw it the same way (`macNow`/`macQueue` answer in the phone's frame shapes) and say where it plays from ("From Music · FLAC", "Streamed from Pixel"). **Which file plays** (`POST /api/play/resolve`): this Mac's best copy (lossless, then bitrate, then sample rate) served with byte ranges; a format the browser can't decode is converted to FLAC once with ffmpeg (cache of 60 under `cache/play`); **a song only the phone holds is sent by it** (new phone RPC `play.send`, `lib/sync/play_rpc.dart`, upload to `POST /api/v1/play/upload` under a one-time token; only library tracks; concurrent asks share one transfer; the next song is fetched ahead). On a costly link the phone's "Heavy jobs away from home" setting applies and the Mac shows the data-cost notice before streaming. Greyed with the reason otherwise ("Only on Pixel, which isn't connected"). **Sound**: Punch ported line for line to an AudioWorklet (`/js/punch-worklet.js`), the 10-band EQ as biquads, Dynamism's 1–4 dB boost, a limiter; settings from the phone's `dsp.state` and every change on the Sound page, kept for when the phone is away; Dynamism's features are analysed on the Mac once (`GET /api/play/sound`, same pipeline as the phone). Plays here go to `catalogue.db` as device `mac` (a listen at 30 s or half the song, as on the phone). **[added overnight]** a silent clip inside the click so Safari lets a song start after the Mac answers; one toast saying what was skipped and why. **Known gaps, for the morning:** the EQ is ten octave biquads, the phone smooths its curve over 31 third-octave bands (close, not identical; overlapping bands add up a little); no conversion to a smaller format on a metered link (the phone has no encoder; the cost is asked instead); Mac plays don't reach the phone or the Listening page yet (it reads `companion.db` until 2.10); the drive case ("only on the drive, which is unplugged") arrives with 2.10's Where column. Tests: Mac 160 (`playback_test`: best copy, conversion, phone streaming incl. cost ask/fail/refuse, byte ranges; `punch_worklet_test`: run under node: bypass bit-exact, a hit lifted, negative amounts tame, never clips, junk settings safe; Dynamism equals `computeDsp`), phone 1228 (`play_rpc_test`). |
| 2.10 | done | ca6f5e1, 410a136, 0882819 | **Where each song is** (`mai_an_mac/src/library_where.dart`). The Library gains a **Where** column: a chip per copy, the phone first, then this Mac's folders and drives by quality (icon + place name, or icon + codec when there are two; lossless marked; greyed and dashed when that place isn't here now; a dot when its tags are waiting to be written; tooltip lists them all). **Songs only this Mac holds** appear as rows (`song:<id>`, played on the Mac: picking one while the phone is the output switches to the Mac with a toast; phone-only actions are disabled for them and the selection bar acts on phone songs only). A **Where filter** (Everything / Only on this Mac / Only on the phone / Lossless / Tags waiting) and a **sort by best quality** (the Where header). **A song's page** (`src/song_page.dart`, `/js/song.js`; *Song details…* in a row's menu): every field, every copy with its technical facts (codec, bit depth, sample rate, channels, bitrate, size, length, full path) and notes (offline, tags waiting, tags not written here), listening (listens, skips, time, first/last, which device, why: you/autoplay/playlist/Jarvis/station, the last plays), and for songs this Mac holds, editing (Save → its files follow where tags are written) and **history with undo** (confirmed; fields changed since are kept and named). A song the phone holds says so and offers *Edit on the phone…* (its tag editor over the link; its history lives on the phone). **[added overnight]** Plays heard on the Mac count on Listening, Home and the Library's history and most played (2.9's gap), merged from `catalogue.db`. **Not built, for the morning:** artwork on the song page (drop an image, or pick from MusicBrainz/Qobuz) needs an art store, which the plan never placed (projection waits for it too); bulk *Make available on the phone* and *Copy to drive* wait for the `MAIAN_SONG` decision in 2.8 (else each copy becomes a second song); *Remove the phone's copy* is the existing *Delete from phone*; the artist/album/genre pickers don't list Mac-only songs yet (`groups` reads the phone's tracks); Mac plays don't reach the phone (its ledger would need a new link message). Tests: Mac 163 (`library_where_test`: copies, filters, quality sort, search, stale only where tags are written, offline greying; the song page: phone song not editable, Mac song edits/plays/history/undo; Mac plays on Listening and history). Screenshots checked in the demo (Library with Where, the song sheet). |
| 3.1 | done | bfc9ad8 | On `tools/4.1` (cut from `library/4.0`). **MCP server in `maian`** (`src/mcp.dart`): Streamable HTTP at `POST /mcp` on the control port (JSON answers, batches, `Mcp-Session-Id`), and **`maian mcp`** (`src/mcp_bridge.dart`), a stdio bridge for clients that start a program (re-reads port and key per message, so the Companion can restart under it; errors say what to do). **Off until Settings → Library & Files → Other apps turns it on** (confirmed); on writes a 64-hex key to `mcp.key` (mode 600), off deletes it. A request needs `Authorization: Bearer <key>`; a foreign `Origin` is refused; loopback and Host checks as before. The card shows the line for Claude Code (`claude mcp add …`), the Claude Desktop JSON, the HTTP URL and where the key is, and who used it lately (requests, changes). **Tools:** `search_songs` (folded words over title/artist/album/album artist/genre, Where filters, paging), `get_song` (fields, copies with facts, listening, history), `edit_song`, `suggest_changes`, `undo_edit`, `find_duplicates` (same folded artist+title on separate songs, plus unsure matches), `find_gaps` (missing fields, not on phone, only on phone, tags waiting, lossy under 192 kbps), `listening` (stats incl. Mac plays). **Writes, as the plan asks:** one song this Mac holds is edited at once, through the song page's checks, as a revision by `mcp:<client name>` (undo from the tool or the song page); **several songs, or a song the phone holds, become suggestions** (`Catalogue.suggest`, proposals with `source mcp:<client>` and no file) shown in To review as "Suggested by Claude Code (Other apps)", accepted through the phone's tag editor for its songs, as 2.8 built. **[added overnight]** the on/off switch and key (why: a server that edits the library shouldn't be open to every local program by default); the usage list (why: so the listener sees what touched the library). **Not built:** artwork fixes (no art store yet); merging duplicates from a tool (the listener merges in To review); in a dev run the snippet is `dart run …`, whose "Running build hooks" line goes to stdout and would confuse a stdio client: the built binary has no such line. Tests: Mac 170 (`mcp_test`: search, edit/history/undo, phone song and bulk → suggestions, gaps, duplicates, listening, protocol, HTTP gate: off/401/foreign origin/202/batch, the bridge end to end), core 71. Tried end to end against the demo with `dart run bin/maian.dart mcp`. |
| 3.2 | done | 5de355d | **One-step backup** (`src/backup.dart`, Settings → Library & Files → Backup): a folder `MaiAn-backup-<time>/` with `catalogue.db` and `companion.db` (copied with `VACUUM INTO` on read-only connections in another isolate, so the page keeps answering), the phone's newest state bundle as `phone_state.zip`, and `manifest.json` (counts, what made it). Written as `.part` and renamed when complete, so a half backup never looks like one; two in one second get their own names. Choose the folder (a drive is fine; when it's away the page says so and the schedule waits quietly), Off/Daily/Weekly while Mai An runs, newest 10 kept, Back up now, the list with Restore…. **Restore** checks the backup (`PRAGMA quick_check`, has songs), stages it in `restore_pending/`, and `maian` puts it back at the next start before anything opens the databases (`applyPendingRestore`); the databases it replaces go to `state_backups/before_restore_<time>/`. Confirmed with a danger prompt; a staged restore shows on the card with Cancel. **[added overnight]** the phone's bundle in the backup (why: "the library" for the listener includes the phone's; it's already on this Mac, so one folder restores both sides' history); restore at next start rather than live (why: swapping sqlite files under open connections and the library index risks corruption; a restart is the safe point); the replaced databases kept (why: a wrong restore can be undone by hand). **Notes:** `companion.db` holds the pairing token, so a backup folder should be treated as private (said in the README); no art store yet, so no art; restore needs a restart of Mai An, which the notice says. Tests: Mac 174 (`backup_test`: contents, missing folder, pruning, the schedule, restore validate/stage/apply, cancel). Card checked in the demo, light and dark. |
| 3.3 | done | 6046ad3 | **Look things up** (`src/lookup.dart`, the song page's *Look it up*): links out to MusicBrainz (the recording when its id is known, else a search), Discogs and a Genius lyrics search, plus the artist on MusicBrainz and Discogs. **Find on MusicBrainz** (fetched by `maian`, so it works without the phone): by recording id when known, else `recording:"…" AND artist:"…"` (with `release:` first when the song has an album, then without), 25 results; a fit is score ≥ 70, the same folded title and artist, a length within 10 s (unknown or 0 s is no test); surest first, then studio before live (unless the song's title or album says live), closest length, earliest out; then one lookup with `inc=artist-credits+isrcs+genres+releases+release-groups+media`. Facts beside the song's values: recording id, ISRC, first-release year, top genre (title-cased), and from the song's album (or the earliest official album when it has none, not singles or compilations) the album, track and disc. Gaps are ticked; a different value already there is shown unticked; a respelling of the same name isn't offered. **Find lyrics** from LRCLIB (`/api/get` with title, artist, album, length, then `/api/search` checked by name and length). **Use the ticked ones:** on a song this Mac holds, an edit by `musicbrainz`/`lrclib` (undo from History); on a song the phone holds, suggestions in To review ("Found on MusicBrainz"), only for fields the phone's tag editor can set; lyrics, ISRC and the recording id are shown with "the phone's tag editor can't set this" (why: a suggestion it can't accept would only sit in To review). To review shows long lyrics by their first line. One MusicBrainz request a second, one retry after a busy answer; errors say which service and what to do. **[added overnight]** LRCLIB for lyrics (why: free, no key, and the plan's "lyrics" needs a source the Mac can fetch from; Genius has no lyrics API); applying directly on this Mac's songs (why: same rule as MCP, one song this Mac holds is an edit with undo; the plan's "as proposals" holds for the phone's). **Not built:** Discogs facts (its API needs a personal token; links only); artwork from MusicBrainz/Cover Art Archive (no art store yet); an artist page (there's none on the Mac yet; the song page carries the artist links). User-Agent is `MaiAnCompanion/<version>` with no contact: MusicBrainz asks for one (the phone's sends the listener's email); **decide in the morning** whether the Mac's should too. Tests: Mac 179 (`lookup_test` against a fake MusicBrainz + LRCLIB: choosing past a live take, a cover and a wrong length; facts and ticks; known id skips the search; nothing fits; busy; lyrics exact then search; use on Mac vs phone songs, phone-unsettable fields refused). Live check: real LRCLIB found lyrics; real MusicBrainz matched once, then its global rate limiter answered 503 for a while (`x-ratelimit-zone: global`), which the page reports as busy. Page checked in the demo (links, and the facts list with a stubbed answer). |

**4.1 against Stage 3 [added overnight, for the morning]:** Stage 3 has no *Done when*, so against its bullets: MCP lets any client search, read a song with its files and history, edit or suggest metadata, undo, and find duplicates and gaps; writes are `song_revisions` by `mcp:<client>`; several songs (bulk) wait in To review, as the phone would confirm (3.1). Backup is one step, scheduled, to a chosen folder or drive, restorable from the page (3.2); on the Mac the catalogue is `catalogue.db` (the plan's `library.db` is the phone's name). Song pages link out to MusicBrainz, Discogs and lyrics and pull facts back (3.3). **Not met:** *artwork* fixes over MCP, artwork in backups and artwork from MusicBrainz all wait for an art store for songs (the `artwork` field exists; the Mac's art store holds covers the phone uploads, keyed by file, not songs' own art). I'd release 4.1 with that noted, or add a song art store first (a 4.x step: content-addressed images in `art/`, `songs.artwork` = hash, drop an image on the song page, Cover Art Archive pick, MCP `set_artwork`, in backups).


**4.0 against its Done when [added overnight, for the morning]:** history, playlists and edits stay in step with the phone as master (2.5–2.7); an edit reaches the tags of every file where tags are written (2.7, opt-in per folder); an AAC-only (phone-only) song plays on the Mac, streamed (2.9b). **Not met yet:** a library *mastered on the Mac* and a *master switch* (2.8, the link would turn around); a FLAC-only (Mac-only) song playing *on the phone* (the phone would stream from the Mac: a phone player change plus a transfer route over every link, and the copy must not become a second song: the same `MAIAN_SONG` decision); "a drive survives being unplugged" holds for the catalogue (its files stay, shown greyed, plays and edits wait) but wasn't tried with a real drive. So 4.0 as built is "one library with the phone as master, played on either device"; I'd release it as that, or hold it for the master switch.

### Stage 2 breakdown **[added overnight]**

Branch `library/4.0`, cut from `companion/3.3` at ab31dd5. The stage is
weeks of work, so it is cut into steps that each leave both apps working.

**Decision: grow the song layer beside the path-keyed tables, don't rewrite
them in one go.** The phone's schema is a port of the Flet app: 112
references to `track_path` across 12 files (plays, counts, features, the
graph, partitions, playlists). Rewriting all of that at once, untested on
the Pixel, risks the play history of a phone in daily use. Instead:
`songs`/`files`/`locations`/`song_revisions` are added to the same
`library.db`; every `tracks` row gets a `song_id` and a `files` row; the
link and every new feature speak **song ids** (a stable `uid`, so the Mac
and phone agree); old path-keyed tables are moved over one at a time
(history first, as it gains `source`). The plan's end state is unchanged;
only the route is. Easy to reverse in the morning if you'd rather do it in
one cut.

| # | Step | Done when |
|---|---|---|
| 2.1 | `mai_an_core` package (pure Dart): move `py_num`, `py_text`, `tinytag` (tag reader), `tagger` (tag writer), `metadata_objects`; the phone re-exports them so its imports don't change | phone + Mac tests pass; the Mac can read and write tags |
| 2.2 | Catalogue schema in core: `songs` (`uid`, `meta_rev`), `song_artists`, `artwork`, `locations`, `files` (`written_rev`, tech facts), `song_revisions`, `proposals`, `plays` (song-keyed, `source`); `Catalogue` API: add file → match or new song, edit song (revision, raises `meta_rev`), revert, stale files, proposals | unit tests |
| 2.3 | Migration of a 3.x `library.db`: each track → song + file at the phone location; plays/playlists linked by song; idempotent, backup first | tests on a fixture built with the 3.x schema |
| 2.4 | Phone adopts it: migration at start-up, scans keep songs/files in step, tag edits go through `editSong`, the ledger records `source` | phone tests; the app opens an old DB |
| 2.5 | Link: snapshot v2 keyed by song `uid`, link protocol 3 (min 3, so 4.0 is major); the Mac's library becomes a core `Catalogue` | link tests both sides |
| 2.6 | Mac locations: a folder or drive scanned with the core tag reader; matching by tags + duration (Chromaprint `fpcalc` when installed); review list for unsure matches | tests with temp folders |
| 2.7 | Tag projection: stale files rewritten from the song by the device that holds them; outside edits become proposals | tests |
| 2.8 | Master + copy rules + inbox (Settings → Library & Files) | tests + UI |
| 2.9 | Play anywhere: output picker; the Mac player (Web Audio, EQ biquads, Dynamism/Punch worklet); file choice per output, streaming from the master | demo |
| 2.10 | UI: Where column, filters, song page with files, history and undo | demo screenshots |

### Stage 3 breakdown **[added overnight]**

| # | Step | Done when |
|---|---|---|
| 3.1 | MCP server in `maian` (HTTP + `maian mcp` stdio), off by default; search, read, edit/suggest/undo, duplicates, gaps, listening | tests + a client session against the demo |
| 3.2 | One-step backup: `catalogue.db` + `companion.db` (+ art store when there is one) to a chosen folder or drive, on a schedule; restore from the page | tests: backup, restore, schedule |
| 3.3 | Look things up: song and artist links out (MusicBrainz, Discogs, lyrics) and facts pulled back in as suggestions | tests with a fake MusicBrainz |

Status: agreed direction, 2026-12-03, after 3.2.0. Nothing is built yet.
The decisions are listed first; the work follows in four stages, each one a
release that stands on its own: 3.3 redesign, 4.0 one library and play
anywhere, 4.1 MCP and backups, 5.0 home server.

The goal: sitting at the computer gives you everything the phone gives you —
browse, play, discover, curate, tune the sound — and in time the computer
becomes a self-hosted home for the library ("Spotify at home"), for one
person and their devices, open source.

## Decisions

1. **Any location can be the master library.** The phone's storage, a folder
   on the Mac, or an external drive. The user picks it. Other locations hold
   *copies*, and a copy may be a different file: FLAC on the Mac, M4A on the
   phone. Not every device has to hold every track. The library shows where
   each track lives and in what format, and can be sorted and filtered by it.
2. **No accounts.** It is self-hosted: one person, their computer, their
   phones. Pairing stays the only gate.
3. **You choose where playback happens:** the phone or the computer. Which
   file plays is decided by where the sound comes out (see stage 3).
4. **3.2.0 first** (released 2026-12-03), then this plan.
5. **The song is the unit, files are its children** (relational). Metadata
   belongs to the song, so a song's FLAC and AAC can never disagree: the
   database enforces it and every file's tags follow it.
6. **Phone copies are AAC at the highest quality**, carrying every tag and
   the artwork.
7. **The new library and playing anywhere ship together as 4.0.**

## Where we start (3.2.0)

- The phone owns everything: files, `library.db`, analysis, playback, DSP.
  Every table is keyed by **file path** (`tracks.path`, `play_counts`,
  `playback_history`, `playlist_tracks`, `track_neighbors`, features).
- The Mac keeps a mirror in `companion.db` (`tracks`, `playlists`, `plays`)
  fed by the phone's change log, and controls the phone over RPC (link
  protocol 2). It already runs DSP analysis for the phone, converts with
  ffmpeg, stores backups and receives files ("Pull to Mac").
- The Companion UI is a web page served by `maian` (Dart) on
  `localhost:8946` only. Twelve pages in three sidebar groups.
- The phone's library code is nearly plain Dart: of `lib/data` and
  `lib/stations`, only five files import Flutter, for `debugPrint` and one
  `compute`. It can be shared with the Mac rather than rewritten.
- The DSP chain (10-band EQ, Dynamism, Punch) runs inside the phone's player
  (patched `just_audio`). Nothing plays audio on the Mac except search
  previews in the browser.

## Stage 1 — Companion redesign (3.3.0, no data-model change)

Fixes what feels wrong today, on the current model, so it ships soon.

### 1a. Foundations

- One page anatomy for every page: title row (title, one-line purpose,
  primary action), a sticky toolbar when the page has filters, then sections
  with real headers (title, short description, right-side actions). Empty,
  loading and offline states from one component.
- A short design note (`mai_an_mac/DESIGN.md`): spacing scale, type sizes,
  card and section rules, when to use a sheet, a modal or a toast. New pages
  follow it; reviews check it.
- Sidebar regrouped around what you do, with **Devices** as a place:

  | Group | Pages |
  |---|---|
  | Listen | Home, Library, Search, Playlists, Stations, Jarvis |
  | Shape | Sound (Audio & DSP), Metadata, Listening (stats, new) |
  | Devices | Devices (phone health + updates + this Mac), Transfers |
  | — | Settings (pinned at the bottom) |

  "Devices" shows one card per device: the phone today, then this Mac and
  each drive in stage 2. Updates become part of the phone's card.

### 1b. Settings

Today: a Mac tab and a Phone tab, the phone's eight manifest sections
rendered in code order, search filters rows by label only.

- **One Settings page, one left rail**, grouped by intent across both
  devices: Playback & Sound · Library & Files · Downloads & Sources ·
  Discovery & Metadata · Jarvis · Sync & Remote · This Mac · Phone system
  (Android-only, collapsed) · Advanced (config.toml, database, caches).
- Each row carries a **device badge** (Phone, Mac) instead of separate tabs.
- **Sticky section headers** with scroll-spy in the rail, so you always know
  where you are.
- **Row-level search** over title, help text, section and keywords, with
  matches highlighted and grouped under their section header. Filters:
  "changed from default", "this device only".
- **Deep links** (`#settings/<key>`), so other pages can say "change this
  here" and land on the row, highlighted.
- Phone side: the manifest gains `group`, `keywords`, `default` and
  `advanced` per field. The same keyword index serves the phone's own
  settings search, which today finds pages but not rows (the open "row-level
  search" step in `mai_an_flutter/docs/SETTINGS_REDESIGN.md`).

### 1c. Home (replaces Overview)

- **Now playing** hero with large artwork, queue preview and where it plays.
- **New from your artists**: the phone's release sync
  (`search.landing` → `newReleases`, `search.refresh_releases`), as a cover
  grid with "download" and "seen".
- **Your playlists** as artwork mosaics, as on the phone.
- **Recently added** and **Recently played** shelves.
- A **Listening** teaser (this week's time, top artist) linking to the
  stats page.
- Device status shrinks to one line ("Pixel 8 · USB · 81% · 12 GB free");
  problem reports and warnings move to Devices, with a badge.

### 1d. Listening (stats, new page)

From `playback_history` (events, `listened_s`, `seed_path`) — the Mac
already mirrors plays in `companion.db` — and `health_samples`:

- Time listened per day/week; top artists, albums, tracks and genres for
  7 d / 30 d / 90 d / all.
- Completed vs skipped, and what you chose vs what Auto-Play/radio chose.
- Library growth and quality mix (formats, bitrates, lossless share).
- New RPC `stats.summary {range}` for anything the mirror lacks.

### 1e. Artwork everywhere

Home, Playlists, Library and the player need covers. The Mac caches album
art by album key, fetched once through RPC blob handles, with a size cap and
eviction. Playlists get generated four-cover mosaics (or a chosen cover).

**Done when:** each page follows the anatomy; Settings search finds any
row on either device; Home and Listening show real data on the Pixel; the
live RPC check (`mai_an_mac/tool/live_rpc_check.py`) covers the new methods.

## Stage 2 — One library, play anywhere (4.0.0)

A major version: a relational library replaces the path-keyed one, and the
link protocol's minimum rises. Playing anywhere ships with it, because it is
what the new model is for.

### 2a. Shared core

Extract `mai_an_core`, a plain Dart package used by the phone and `maian`:
schema and migrations, the repository, tag reading and writing, matching,
stations and the graph build. `debugPrint`/`compute` become small injected
hooks. After this, the Mac holds a real library, not a mirror.

### 2b. The song is the unit; files are its children

| Table | Holds | Never holds |
|---|---|---|
| `songs` | Stable id; title, artists (via `song_artists`), album, track and disc number, genre, year, composer, lyrics, artwork id, ratings; `meta_rev` | Anything about a particular file |
| `albums`, `artists` | Album and artist facts, aliases, MusicBrainz ids | — |
| `artwork` | Images stored once, addressed by content hash | — |
| `files` | One row per file: song id, location, path, codec, bitrate, sample rate, bit depth, size, audio fingerprint, `written_rev` | Title, artist, album, artwork… |
| `locations` | The phone's storage, a Mac folder, a drive (volume UUID), online or not | — |
| `song_revisions` | Every metadata change: who (phone, Mac, Jarvis, MCP), when, before → after | — |

Play history, play counts, playlists, features and the station graph point
at `songs.id`, never at a path. A migration turns each of today's paths into
a song with one file.

**[added overnight]** Play history also records each play's **source**
(`you`, `autoplay`, `station`, `jarvis`, `playlist`): the audio handler knows
the queue entry's `_autoplay` flag but the ledger drops it, so Listening's
"what you chose vs what Auto-Play chose" (planned in 1d) has no data today.
Old plays read as unknown. Why here: it is a phone schema change, and 4.0
changes that table anyway.

### 2c. One truth for metadata

- **Metadata lives only on the song.** A file has no metadata of its own:
  its tags are a *projection* of the song, written by the device that holds
  the file. The FLAC and the AAC of a song can't disagree, because neither
  is the source.
- **Continuity is enforced by revision.** Every edit raises `songs.meta_rev`.
  A file whose `written_rev` is behind is stale, and its device rewrites its
  tags and artwork on the next pass (an unplugged drive catches up when it
  returns). The library shows how many files are still stale.
- **Only technical facts differ per file:** codec, bitrate, sample rate, bit
  depth, size, encoder delay, ReplayGain measured on that file.
- **An outside edit never forks the song.** If a scan finds a file whose
  tags were changed by another program, that becomes a *proposed* change to
  the song, shown in Metadata for review. Accepting applies it to the song
  (and so to every file); rejecting rewrites the file from the song.
- **Matching files to songs:** the audio fingerprint (Chromaprint/AcoustID)
  recognises a FLAC and its AAC as the same recording even though the bytes
  differ; MusicBrainz recording ids and normalised tags plus duration back
  it up. Uncertain matches wait in a review list, never merged silently.
- **Undo** falls out of `song_revisions`: any change, from any device or
  tool, can be reverted.

### 2d. The master and the copies

- Settings → Library & Files → **Master library**: the phone, a folder on
  this Mac, or a drive. Default stays the phone, so 3.x users see no change.
  The master holds the full-quality files and the catalogue of record; on a
  drive, the catalogue lives on the drive (`.maian/library.db`) and travels
  with it. Changing the master is a guided move with verification and undo.
- Per other location, a **copy rule**: what (everything / chosen playlists,
  albums, artists / nothing), the format, and a space budget (least-played
  copies go first).
- **Phone copies are AAC at the highest quality:** Apple's encoder at its
  maximum VBR setting (`aac_at`, already the Mac's "AAC VBR max"), with
  every tag and the artwork written from the song.
- **Inbox:** files that arrive on a device that isn't the master (the
  phone's downloads, Soulseek) are offered to the master: copy up, keep
  only there, or discard.

### 2e. Play anywhere

- **Output picker**, as in Spotify Connect: "Playing on Pixel 8 / This Mac",
  with the queue and position handed over between them.
- **The output decides which file plays:** a file that device can read
  (best quality first); else streamed from the master over the link,
  converted when the connection is metered, with the existing data-cost
  notice; else greyed out with the reason ("only on the drive, which is
  unplugged").
- **The Mac player** runs in the browser page with Web Audio: the 10-band EQ
  as biquad filters, Dynamism and Punch ported to an AudioWorklet from the
  phone's processors, so a song sounds the same on both. A native player in
  `maian` only if the browser proves limiting.

### 2f. In the UI

- Library: a **Where** column (`Mac · FLAC`, `Pixel · AAC`, greyed when
  offline), filters (missing from the phone, lossless only, stale tags),
  sort by best quality; bulk "Make available on the phone", "Copy to
  drive", "Remove the phone's copy".
- A song page: every field, artwork (drop an image, or pick from
  MusicBrainz/Qobuz), its files with their technical facts, its history
  with undo, and its listening stats.

**Done when:** a library mastered on the Mac with an AAC subset on the Pixel
keeps history, playlists and edits in step both ways; an edit made on
either device reaches the tags of every file; a FLAC-only song plays on the
phone (streamed) and an AAC-only song plays on the Mac; a drive survives
being unplugged; a master switch round-trips without loss.

## Stage 3 — Your library from any tool (4.1.0)

- **MCP server in `maian`** (localhost only): Claude Desktop, Claude Code or
  any MCP client on the laptop can search the library, read a song with its
  files and history, propose or apply metadata and artwork fixes, and find
  duplicates and gaps. Writes go through the same validation, recorded in
  `song_revisions` with the tool as the author, so every fix can be undone.
  Bulk changes ask for confirmation in the Companion, as the phone would.
- **Backup in one step:** the catalogue (`library.db`) plus the artwork
  store is the whole library's brain; copies can be rebuilt from the master.
  Scheduled snapshots to a chosen folder or drive, restorable from the
  browser.
- **Look things up from the browser:** a song or artist page links out to
  MusicBrainz, Discogs and lyrics, and pulls facts back in as proposals.

## Stage 4 — Home server (5.0.0)

- **The Companion beyond localhost:** the web UI served to the home network
  and over the remote link, gated by pairing (a paired browser, like a paired
  phone). Still one owner, no accounts.
- **Headless `maian`** on Linux: a Docker image for a NAS or a Raspberry Pi,
  with the master library on its disks.
- **OpenSubsonic API** (one user) so existing clients — iOS, desktop, car —
  can play from it.

## Still to decide

- Where the station graph is built when the master is on the Mac: on the
  Mac (fast, always on) and shipped to the phone, or on each device.
- How long `song_revisions` keeps history (forever is small: text diffs).
- Whether plays from Subsonic clients (stage 4) count in Listening.

## How each stage is checked

As in [RELEASING.md](RELEASING.md): tests on both sides, the live RPC check
against the Pixel, then a hands-on pass of the new screens on the Pixel and
the Mac before the merge. Stage 2 adds a fixture library spread across
a Mac folder, a disk image standing in for a drive, and the phone.
