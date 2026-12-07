# 4.5: One library

Today the phone is the master. The Mac keeps a copy of the phone's library,
sends its edits to phone songs through the phone (so they fail while the
phone is away), and its own songs never reach the phone.

In 4.5 every device holds the **same catalogue**: the same songs,
metadata, artwork, playlists, play history and analysis. **Files stay where
they are.** A song this device doesn't have shows grey, and downloading it
from a device that has it makes it playable here.

## Decisions (2026-12-05)

- **One catalogue, always.** There is no setting and no opt-out. A phone and
  a Mac that are linked share one library.
- **Files are per device.** Different songs can live in different places, to
  save space. "Not here" is shown, never hidden.
- **Download, don't copy rules.** You fetch what you want on a device, by
  song, album, artist or playlist.
- **Analysis travels with the catalogue.** DSP features (bpm, energy,
  timbre, key…) sync as catalogue data, so a downloaded song plays with
  Auto-Play and Dynamism at once, with no analysis on the receiving device.
  Each file is analysed once, wherever it first lands.
- **Edit anywhere, newest wins**, field by field. If you fix the year on the
  Mac and the genre on the phone while they're apart, both are kept. If you
  change the title on both, the later one stays. The overwritten value stays
  in the song's history, so Undo still works.
- **Version 4.5.0**, with fixes as 4.5.x patches, collected on one fix branch
  per patch. This is the user's call. RELEASING.md would call a raised link
  minimum major; keep 4.5 anyway, and don't bump or publish until the user
  says so.

Also decided (proposed by Claude, accepted the same day):

- Downloads keep the **original file**, with no conversion.
- There are two different actions:
  - **Remove from this device** frees space and the song turns grey.
  - **Delete from library** removes the song everywhere and is confirmed.
- **Tags changed by another program** are still proposals in To review, and
  **unsure matches** still wait there too. Conflicts between your own
  devices never do: the newest edit wins.
- **The To review list is itself synced**, so it is the same on every device.

## One truth, and what stays per device

| Synced (the catalogue) | Per device (never synced) |
|---|---|
| Songs and every field | Search index |
| Artists, albums, aliases, artist facts (country, genres) | Play counts and other totals (computed) |
| Artwork: small thumbnails with the catalogue, full art inside downloaded files | Station graph, moods/partitions, PCA (rebuilt from synced features) |
| Which device and location holds which file, with its technical facts | Release checks, AI research, lookup caches |
| Playlists, including smart rules and order | Settings, transfer and update history |
| Play history from every device, with source | |
| DSP features | |
| Proposals and match reviews (To review) | |
| Merges and deletions | |

Each location's file rows are written only by the device that holds that
location. They can't conflict, and every device knows where every copy is.

## The model

### Identity

Every synced row has a global id:

- songs, playlists, playlist entries and locations: a random `uid`;
- files: location `uid` + relative path;
- plays: device + song + time + event;
- artwork: its content hash.

**Artists and albums get ids derived from their folded names**: the artist
name for an artist, album artist + title for an album. Two devices that
each add "Radiohead" while apart then create the same row, not two to
merge. A rename that lands on a name that already exists merges into it,
as the text fields behave today.

### The change log

The phone's `companion_changes` (one-way, with an epoch) becomes a shared
`sync_log` in `mai_an_core`, the same on every device:

- **One row per change:** origin device, its sequence number, entity, field,
  value and clock.
- **Received changes are kept with their origin's numbers**, so a device can
  pass them on. A second Mac would get the first Mac's edits through the
  phone.
- **Only the newest change per entity and field is kept**, so the log stays
  the size of what changed.
- **`sync_peers` stores, for each device, the highest number seen from each
  origin** (a version vector). "Send me what I haven't seen" is one query.

**Clock:** a hybrid logical clock (wall time, counter, device id). It never
goes backwards when a device's clock is adjusted, and ties are broken by
device id. "Newest" means the highest clock.

### Applying a change

- **A field change** applies when its clock is newer than the field's
  (`field_clock`). It is recorded in `song_revisions` with the origin device
  as author, so history and Undo show it.
- **A play** is added if it isn't there already. Plays never conflict.
- **A file row** is upserted or removed. Each location has a single writer.
- **Playlist order** uses fractional positions (sort keys between their
  neighbours). A song added on each device while apart both survive, and a
  move is a change to one entry's position.
- **A deletion** leaves a tombstone, which is final. A late edit doesn't
  bring the song back.
- **A merge** is a tombstone that names the song it went into. Every device
  moves its files, plays, playlist entries and features over, and the
  device that merged sends the filled-in fields as ordinary changes.

### The guard: convergence tests

These are core tests with several simulated devices, each an in-memory
database. They run random edits, plays, merges, deletions and playlist moves,
with exchanges in random order, devices cut off and rejoined, and the same
page delivered twice. After a full exchange, every catalogue must be
identical. This test decides whether 4.5 ships.

## Grey songs and downloads

- **Every song is in the Library on every device.** One that isn't here is
  grey, and says where it is:
  - "On Mac · Music"
  - "On Mac · Archive drive (not connected)"
  - "Nowhere": no device has a file. Missing songs have their own filter.
- **Download** a song, an album, an artist, or a playlist's missing songs
  ("12 songs, 480 MB").
- **The sender picks its best copy** (lossless, then bitrate). It writes
  the song's tags into a temporary copy, including the song's id in a
  private tag (`MAIAN_SONG`: Vorbis comment, MP4 freeform, ID3 `TXXX`).
- **The transfer** goes over whichever link is up: LAN, USB or remote. On a
  costly link the data-cost notice shows first, as for streaming. It
  resumes after a break, its hash is checked, and it is listed in Transfers.
- **The receiver** files it in its downloads place:
  - on the phone, `Music/Mai An/<Artist>/<Album>/`;
  - on the Mac, the folder marked "Downloads go here", by default the first
    folder.

  It attaches the file straight to the song, with no matching. It is
  playable at once, because its features are already in the catalogue.
- **When a file shows up on its own**, for example copied by hand, its
  `MAIAN_SONG` tag attaches it to the right song instead of making a
  duplicate.
- **Playing a list with grey songs** skips them, with "3 not on this phone"
  and a Download button. Auto-Play draws from songs on this device.
- **New files from anywhere** (Soulseek, the phone's downloads, a Mac folder
  scan) join the catalogue as they do now, and appear grey on the other
  devices.
- **Remove from this device** on the last copy anywhere says so first: the
  song would stay in the library with no file.

## Schema: one, in `mai_an_core`, on every device

Both apps open the same schema through core. Today the phone has the Flet
layout and the 4.0 catalogue side by side, and the Mac has `companion.db`'s
copy and `catalogue.db`.

| Table | Holds |
|---|---|
| `devices` | uid, name, kind, last seen |
| `locations` | uid, device, kind (phone/folder/drive), name, root, volume, online, write tags, downloads go here |
| `artists` | uid, name, sort name, MusicBrainz id, country, genres (from today's `artist_enrichment`) |
| `artist_aliases` | alias → artist |
| `albums` | uid, title, album artist, year, MusicBrainz release, artwork |
| `songs` | uid, title, album, track, disc, genre, composer, ISRC, lyrics, artwork (when it differs from the album's), recording id, duration, match key, `meta_rev` |
| `song_artists` | song, artist, role (main, featured, composer…), position |
| `artwork` | hash, type, size; images in `art/<hash>`, with a small thumbnail |
| `files` | song, location, relative path, codec, bitrate, sample rate, bit depth, channels, size, mtime, duration, fingerprint, `written_rev`, added |
| `song_features` | song, features version, analysed from (codec), the scalars, timbre |
| `playlists` | uid, name (no longer unique: the same name made on two devices is two playlists), colour, smart rule, created |
| `playlist_entries` | uid, playlist, song, position (fractional) |
| `plays` | song, time, event, seconds, source, device |
| `song_revisions`, `proposals`, `match_review` | as in 4.0, plus origin device and clock |
| `sync_log`, `sync_peers`, `field_clock`, `tombstones` | sync |

Local, derived tables: the search index, counts (views), and the graph,
partitions and PCA keyed by song id.

Constraints: foreign keys everywhere, with `ON DELETE` rules. Today
`song_revisions`, `proposals`, `match_review` and `plays` hold song ids with
nothing enforcing them. Text fields that take a fixed set of values (event,
role, kind) get `CHECK` constraints.

**What goes:**

- **On the phone:**
  - the Flet tables `tracks`, `albums`, `artists`, `play_counts`,
    `playback_history`, `playlist_tracks` and `feature_cache`;
  - the path-keyed `track_neighbors` and `track_partitions`;
  - the 113 `track_path` uses in 12 files, which move to song ids;
  - the Flet-parity golden tests (`db_schema_test.dart` against Python).

  A 3.x or 4.x library is still upgraded once.
- **On the Mac:** `companion.db`'s `tracks`, `playlists`, `plays` and
  `features`. It keeps settings, transfers, health and reports;
  `catalogue.db` is the library. `songs.owner` and the mirror code
  (`mirrorSong`, `pruneMirror`) go too.

## The link

- **Protocol 3, minimum 3.** Both sides must run 4.5. An older device is
  told to update, through the 4.3 update paths.
- **`sync.hello {device, vector}`, then `sync.pull {vector}`** in pages of
  500, in both directions:
  - each page is one transaction;
  - the vector moves only after the commit;
  - a "new changes" ping makes the other side pull.
- **It works over every link** (LAN, USB, remote). Changes are small, and
  thumbnails ride along. Whole files move only on Download.
- **It replaces** `companion_changes`, epochs, snapshots and the catalogue
  copy.

## First start on 4.5

1. **Phone:**
   - Back up to `library.db.before-4.5`.
   - Migrate to the new schema in one transaction.
   - Check that songs, files, plays, playlist entries and features match
     before and after. If anything is off, roll back and stay on the old
     tables. Say so; never half-migrate.
2. **Mac:** snapshot both databases (the existing `VACUUM INTO` mechanism),
   then migrate `catalogue.db`. The phone's songs already share their uids
   with the Mac (they were copied by uid since 4.0), so nothing is
   renumbered.
3. **First sync:**
   - the full state goes both ways;
   - for a song with the same uid, each field takes the newest value;
   - the Mac's own songs appear on the phone grey;
   - an unsure match between a Mac song and a phone song goes to To review,
     as in 4.0.

Before release, the migration runs on a copy of the real phone database
(the Mac's backups hold the phone's state bundle) and the play count must
come out the same.

## Stages

Each stage leaves both apps working. Nothing ships until the end.

| # | Stage | Done when |
|---|---|---|
| A | **One schema.** The normalised schema in core: artists, albums, `song_artists`, artwork, features by song, playlists by song, keys and checks. The phone migrates from paths to songs, and its UI reads songs. The Mac's pages read `catalogue.db`. The old link keeps working, its rows produced from the new tables. | Phone, Mac and core tests pass; the real-database migration keeps every play and playlist |
| B | **Sync engine** in core: log, clock, vectors, applying changes, tombstones, merges. No UI. | Convergence tests pass over thousands of random runs |
| C | **Link protocol 3** and the first-sync merge. Mac edits work with the phone away; the copy code is gone. | Edit on the Mac offline, reconnect, and the phone shows it; edit both, and the newer wins |
| D | **Grey songs and downloads**, both ways, with the `MAIAN_SONG` tag, transfers, cost notice, Remove from this device, Delete from library | A Mac-only FLAC is downloaded to the phone and plays with Auto-Play, with no analysis on the phone |
| E | **Clean-up and release:** old tables and code gone, docs, CHANGELOG, 4.5.0 | Release checklist (RELEASING.md) |

## Stage A breakdown

What the code already gives us, which shapes the cut:

- On the phone the 4.0 catalogue (`songs`, `files`, `plays`) is **already the
  truth** for songs, files and plays. The Flet tables (`tracks`, `albums`,
  `artists`, `play_counts`, `playback_history`, `playlist_tracks`) are a
  projection of it, kept in step by `catalogue_sync.dart`. So the migration
  mostly moves what only the old tables hold: artist and album facts, aliases,
  playlists, DSP features, neighbours.
- The new `artists`, `albums` and `playlists` have the same names as Flet
  tables of another shape. The 4.5 migration therefore renames the Flet
  tables to `legacy_*` and builds the new ones in one transaction.
- A song's `artist`, `album_artist` and `album` stay **text fields on the
  song**: they are what the tags say, what an edit changes and what sync
  merges field by field. `artists`, `albums`, `song_artists` and `songs.album_id`
  are the grouping built from them, with ids derived from the folded names, so
  two devices converge on the same rows. Entities carry the facts (MusicBrainz
  id, country, genres, artwork).
- While the app's readers move over, **compatibility views** with the Flet
  names and shapes (`tracks`, `play_counts`, `playback_history`,
  `playlist_tracks`) serve them, so the 12 files can be converted in steps.
  `album_count` and `track_count` stay as stored columns, kept by triggers,
  until their readers compute them. The views and the triggers go in A9.

| # | Step | Status | Commit | What was done |
|---|---|---|---|---|
| A1 | **Core schema 2.** Keys and checks on the 4.0 tables; new `artists`, `artist_aliases`, `albums`, `song_artists`, `artwork`, `song_features`, `playlists`, `playlist_entries`; `Catalogue` links each song to its artists and album on every write. Gated on a database with no Flet tables, so the phone is untouched until A3 | done | 4c1c07f | `schema.dart` (`upgradeSchema`: rebuilds `locations`, `songs`, `files`, `song_revisions`, `proposals`, `match_review`, `plays` with `ON DELETE CASCADE` keys and `CHECK`s for kinds, events, roles and states, in one transaction with the keys set aside, then `foreign_key_check`; ids are kept) and `entities.dart` (`Entities`: artists and albums keyed by folded name, `link(song)` on insert, edit, absorb and mirror, `prune`, aliases that fold one artist into another). `Catalogue.normalised` is false while Flet tables hold the names (the phone until A3); it turns foreign keys on. Choices: a song's `artist`, `album_artist` and `album` stay text fields and the rows are the grouping built from them; names match by case, accents and spacing but **not** punctuation ("AC/DC" is not "AC DC"); an album's year and genre are what most of its songs say, so they match on every device without syncing; plays are unique per device (`UNIQUE (song_id, at, event, device)`, no device is `''`); playlists are no longer unique by name and entries have no unique (playlist, song), so a song added on two devices can't clash; no stored counts: A3's compatibility views compute them. 4.0 data that doesn't fit is mapped, not dropped: an unknown play event becomes `played` (not a listen). 19 new core tests (`schema_test.dart`), including an upgrade of a 4.0-shaped database and a refusal that leaves schema 1 as it was; a copy of the real Mac `catalogue.db` (1229 songs, 2206 plays) upgrades with every count equal, 359 artists, 646 albums, no key errors. Core 103, Mac 194, phone 1265 pass |
| A2 | **Core: adopt a legacy library.** One function takes a Flet + 4.0 database to schema 2: back up, one transaction, verify songs, files, plays, playlist entries and features before and after, roll back on any difference | done | fbe9e10 | `adoptFletLibrary` (`mai_an_core/lib/src/adopt.dart`). Copies the file first (`VACUUM INTO`, never over one that is there), runs the 4.0 import so every track is a song with a file, then in **one transaction**: drops every trigger (they watch tables that are rebuilt; the caller installs its own again), renames the Flet tables aside, builds schema 2, and moves: artist names and **aliases** (before songs are linked, so an alias folds at link time), albums' `genre_bucket`, playlists **with their ids**, smart rules (into `playlists.smart`), playlist rows as entries (position 1, 2, 3…), analyses (`song_features`), coordinates (`song_pca`), neighbours and partitions by song. **Before it commits it checks**: song and file counts unchanged, every track has a file, every history row has its play, every playlist its id, entries + kept-aside rows equal the old rows, analyses and neighbours equal the old resolvable ones, no song without an album, no key errors. Any difference throws `AdoptFailure` and the transaction is undone: Flet tables, triggers and rows exactly as before. Then the Flet tables go. **Kept apart, never dropped:** plays of a file that has left the phone (`play_orphans`) and playlist rows of one (`playlist_missing`); both come back to the song when a file turns up at that path (`Catalogue.addFile`), as the path-keyed tables did on their own. Choices: the names the old tables showed are the names the new rows keep ("Beyoncé", though a file says "Beyonce"); the lookup caches (`artist_enrichment`, releases, AI research, `genre_affinity`) are untouched for now (A4 moves artist facts into `artists`). Per-song play counts are not carried: they come from the plays. 9 new core tests (`adopt_test.dart`: counts, plays with source and seconds, playlist ids and order and rules, heal, analysis, artists, backup, rollback on a playlist row that can't be carried, an older library without the analysis columns). **On a copy of the real phone library from the newest bundle** (1226 tracks, 2120 history rows) plus synthetic playlists (none in the bundle): 1225 songs, 1226 files (two tracks were already one song), 2111 plays + 9 kept apart = 2120 history rows, 1278 listens + 4 kept apart = the 1282 `completed` rows, 55 playlist entries + 1 kept aside = 56, 1225 analyses, 13791 of 13822 neighbours (the rest pointed at files that are gone), 293 artists and 645 albums (as before), no key errors, in ~0.5 s on the Mac. Core 113 pass |
| A3a | **Phone: the compatibility layer** (`lib/data/library_compat.dart`). Views `tracks` (one row per file at this phone, `id` = the file's id), `play_counts`, `playback_history`, `playlist_tracks`, `track_neighbors`, `track_partitions` with the Flet columns, read through the song; `artists.album_count`/`track_count` and `albums.track_count` as columns kept by triggers that **recount** what they cover; the search index (`fts_search`, rowid = file id) kept by triggers on files, songs, albums and artists; `rebuildLibraryCompat` makes all of it again | done | 033921d | 18 tests (`library_compat_test.dart`): a Flet database made by the real `migrateLibrary`, nine of the app's reads taken before and after adoption give **the same rows** (tracks, joins, counts, play counts, history, playlist order, neighbours, partitions, two searches); then triggers: a new file, an edit of title/artist/album, a rename, a removed file, a song deleted with its file rows, plays and playlist entries read through the song, and after each the counts and the index equal a rebuild. Differences, on purpose: `tracks.bpm`/`energy`/`brightness` show the analysis (the Flet columns were never filled, 0 on the real library); plays of a song show against its first file here; counts only cover songs with a file at this phone, as `tracks` did. `adoptFletLibrary` now records the library's own location (`self_location`) however it was named; `artists.name` is `NOCASE`, as the Flet column was |
| A3b | **Phone: writers move to songs.** Scan (`insertTracksBatch`, `deleteTracksByPaths`, `updateTracksMetadata`), play ledger, features, graph and neighbours, playlists, maintenance, metadata (renames, merges, aliases), the assistant's one history row: each writes schema 2 through `Catalogue`/`Entities` | done | ce6c5e9 | Every writer in `lib/data` now writes songs, files, plays, `song_features`, `song_pca`, `song_neighbors`, `playlists` and `playlist_entries`; the Flet-named reads are the A3a views. **Behaviour that differs from Flet, on purpose:** (1) removing a file keeps its song, plays and playlist entries (a song is not its file); `playlist_missing` also keeps entries added for a path the library has no file for, and they attach when one appears; (2) clearing the index removes this phone's files and what only they held, not plays; (3) a song's year and genre are what most of its songs say, **earliest value on a tie**, so a merged album can show a different genre than Python picked; (4) an album with no file left at this phone stays (grey) until A4, and an artist that only performs on songs (no album of their own) is hidden by `album_count > 0`; (5) a file with no title tag is named for its file when scanned, in `catalogueScanned`, because a song needs a title; (6) a play count is its `completed` plays and `last_played` the latest completed one, so seeded counts without history are zeroed by the recount (tests use `seedCountsAsListens`); (7) the analysis scalars adoption carries are the `play_counts` value when > 0, else the `tracks` one. Readers that depended on Flet row order now say so (`ORDER BY t.id`; neighbours `weight DESC, added_date DESC, id DESC`, which is the order Python's builder inserted them in). `createLookupTables` makes `artist_enrichment` and the other lookup caches on open. **Tests:** all ~60 phone test files that seeded Flet tables now seed through `LibraryRepository.open(fletSeed:)`, which runs the real migration and adoption; 1290 pass. Frozen Python goldens were kept wherever schema 2 gives the same answer. Where it can't, the difference is named at the test: `assistant_agent.json` cases 11, 13, 24–27 and loop scenario 4, and `assistant_db.json` walk plain/avoid (a play ledger that is one row per play, empty album year/genre as NULL, no dangling playlist rows after a delete, move/reorder that keeps missing rows, zero-count `most_played` rows, playlist entry ids); `network_synthetic` leaves out the neighbour rows of `/m/gone.flac` (a neighbour is a song, so a path with no file has none); the real-library goldens (personal, not in the repo) compare the station graph by unit name and feed the acoustic build Python's row order (both were the rowid order of `play_counts`, which schema 2 does not keep) and the Z matrix then matches bit for bit; the artist tier leaves out the second file of one song (the same recording in two folders: one song, so one edge) and the acoustic coordinates leave out six analyses of tracks the library no longer has (a song-less analysis is not kept). The Python exporters are gone, so goldens were adjusted by hand, never regenerated from Dart. **Open, for A4:** `fixAndNormalizeTrackGenresJob` still writes `albums.genre` directly, but an album's genre is derived from its songs and recomputed whenever one of them is written, so a normalised genre lasts only until the next scan or edit of that album. A4 decides where the display genre lives (a column of its own, or the songs' genre) |
| A3c | **Phone: open sequence and the old link.** A library with Flet tables is adopted on first open (backup `library.db.before-4.5`, one transaction, rolled back and said so if anything is off); a new library is made in schema 2 directly; `companion_changes` is fed by triggers on the new tables; test fixtures that seed Flet-shaped files keep working because the open adopts them | done | ce6c5e9 | `openLibraryJob` (catalogue_sync.dart): a Flet library is migrated to the current Flet schema, its play counts recounted from history, then `adoptFletLibrary` with `<db>.before-4.5` (only when there are tracks, never over an existing copy), then the lookup tables and the compat views; a schema 2 library only gets its views and triggers again; a new one is made at schema 2. A failed adoption throws and the file is as it was. The companion log (`companion_log.dart`) watches the schema 2 tables, so the old link's rows are produced from them. **On a copy of the real phone library from the newest bundle, opened as the phone opens it:** 1226 files, 1225 songs, 2111 plays + 9 kept apart (`play_orphans`) = 2120 history rows, 1278 completed + 4 kept apart = 1282, 1225 analyses, 293 artists with albums, 645 albums, no key errors, integrity ok, backup written. Phone 1290, Mac 194, core 114 pass; both analyzers clean |
| A4 | **Phone readers move to songs.** `Track` carries the song id; queries read `songs`, `files` and `albums` instead of the views, file by file (browse, landing, playlists, network and stations, assistant, metadata, releases); `track_path` leaves the schema | **deferred** |  | Not done, by choice: the phone reads through the compatibility views (A3a), which are correct and tested; moving every reader (browse, landing, playlists, network, stations, assistant, metadata, releases) to `songs`/`files` is a large internal change with no visible effect and is the riskiest part left. Grey rows already carry their song (`Track.onPhone`, id = −song id). Do it as its own step, file by file |
| A5 | **Mac: features, playlists and plays into `catalogue.db`**, from the old link's rows; `companion.db`'s copies stop being written | done | `787cd09` | Done with C5: the Mac's features, playlists and plays live in `catalogue.db`; `companion.db` no longer gets them |
| A6 | **Mac pages read `catalogue.db`**: Library (browse, search, groups, played sort), song page, playlists, Listening, Where; `mirrorSong`, `pruneMirror` and `songs.owner` go | done | `787cd09`, leftovers decc44d | The Mac's pages read `catalogue.db` (C5). **Leftovers removed (after D6):** `mirrorSong`, `forgetSong`, `pruneMirror` and `clearPlaysOf` (no callers) are gone, and so is every branch on `songs.owner`: `editSong` no longer refuses another device's song, `mergeSongs` always fills and bumps the revision, projection always owns lyrics, `proposalList` no longer sends `owner`; on the Mac the song page is always editable with its history (`owner`/`ownerKind` gone from its JSON), MCP `edit_song`/`undo_edit` always edit (`held_by` gone from `get_song`), lookups always apply (`use` returns `{applied}`; no `cant` facts), `settle` always accepts here (or closes with `appliedThere`), removing a location no longer checks `owner`, and the page JS drops the "Held by…" text, the "Edit on the phone…" fallback and the phone-only gating in To review. **Kept on purpose:** the `songs.owner` column, `home.dart` clearing it on open and the backfill's `owner IS NULL`: that is the 4.x → 4.5 Mac migration (the backfill runs before the clear, so a 4.0 copy of a phone song is never logged with a stale stamp; B3). The column is documented as unused. `mirrorFile` stays (sync uses it). Tests: the core mirror group now covers `mirrorFile` and matching against a synced song; the old-Mac harness builds its copy with `insertSyncedSong` + `owner`; tests of removed behaviour went (forget/prune, the old link dropping a copy, another device's lyrics, lookups suggesting to the phone). Also: `tool/demo.dart` works again (it posted to the snapshot route C5 removed and sent no link protocol): it seeds through `test/seed_library.dart` and says protocol 3. Checked in the demo with `tool/shot.js`: the Library row menu (Download/Remove from this Mac/Delete from phone/Delete from library), the Delete from library dialog (now singular for one song), the song sheet and To review. Core 251, Mac 204, phone 1282 pass |
| A7 | **Real-data check**: the migration on a copy of the newest state bundle, plus a synthetic library with playlists; every play, playlist entry and feature kept | done | (this commit) | `real_migration_test.dart` takes the newest dated state bundle of each place this machine keeps them (`~/Library/Application Support/MaiAn/state_backups`, `tools/state_backups`; skipped when there is none), adds three playlists (66 rows, one for a path the library no longer has) to the old tables (the bundles hold none), and opens the copy as the app does. **Both bundles pass** (2026-12-03: 1226 files, 1225 songs, 2111 plays kept, 65 playlist entries + 1 waiting; 2026-11-02: 1216 files, 1215 songs, 1692 plays, 65 entries): every play is in `plays` or `play_orphans` and every completed one stays completed, every playlist row is an entry or waits, every analysis is on a song (two files of one recording share one), `library.db.before-4.5` exists, `foreign_key_check` and `integrity_check` are clean, the old change log is gone, and a second open moves nothing. **Note:** a legacy `playlist_tracks` row for a playlist that does not exist makes adoption refuse and roll back (the library then does not open on 4.5); a real library never had one, but dropping such rows is a choice worth making before release (made in D8: they are left behind) |
| A9 | **Compatibility views and Flet-parity goldens removed**; `companion.db` drops `tracks`, `playlists`, `plays`, `features` | **deferred** |  | Not done, with A4: the views (`library_compat.dart`) and the Flet-parity goldens stay until the readers have moved. `companion.db` already holds none of the library |

## Stage B breakdown

**Order.** Stage B is the gate for the whole release and needs only core, so it
is built **before A4–A9** (the phone's readers and the Mac's pages). A4–A9 move
what the apps read; B decides whether the model is right. Both apps keep
working and all suites keep passing at every step; nothing about B is wired
into an app yet.

Design rules, as built (`mai_an_core/lib/src/sync.dart`, `sync_schema.dart`):

- **The log is the state.** `sync_log(origin, seq, entity, key, field, value,
  clock)` has one row per (entity, key, field), the newest clock. The tables
  are a pure function of the log, so two devices with the same log hold the
  same catalogue whatever order the changes arrived in. That is what the
  convergence test checks.
- **Capture by SQL triggers** (`sx_*`), switched off while a change from
  another device is applied (`sync_state.applying`), so no code path that
  writes the catalogue can forget to log it.
- **Clock:** a hybrid logical clock as text (`'%013d-%04x-<device>'`), ticked
  in SQL so a trigger can stamp a row. A clock heard from the future moves
  ours forward; ties break on the device id.
- **Exchange:** each device has a vector `origin -> highest seq`. `pull(vector)`
  returns what the other lacks, `apply(rows)` is one savepoint, skips its own
  rows and rows older than what it holds (still counted as seen), and
  re-materialises what they touch. Delivery may repeat, reorder or be cut off.
- **Songs:** `''` creates, one row per field, `'!'` deletes for good. Two songs
  the same recording on two devices are joined by a `merge` edge
  (`src|dst`); the survivor is the **smallest uid** of the whole connected set,
  so every device picks the same one; **a delete anywhere in a merged set
  deletes the set** (a deleted song never comes back through a merge).
- **Files** are logged only by the device that holds them (`device` on the
  location); other devices keep them as `origin = 'mirror'`, which is how a
  song shows grey. A file's delete can be undone by a later create.
- **Plays** are create-only, keyed `device|song|ms|event`. **Playlist
  entries** log their `position` (REAL, so an insert between two needs no
  renumbering). **Features** travel as one record per song.
- **Pending:** a row whose parent has not arrived (an entry before its
  playlist, a file before its song) waits in `sync_pending` and is applied when
  the parent lands. Rows that cannot be read are skipped, not fatal.
- **First attach** backfills what the device already has, with clocks taken
  from the rows' own times, so a library that existed before 4.5 does not win
  every field by being logged late.

| # | Step | Status | Commit | What was done |
|---|---|---|---|---|
| B1 | **Engine and convergence test, for songs, files, locations, plays, playlists, entries and features** | done | `33ea1df` | `sync_schema.dart`, `sync.dart`, `Catalogue` hooks (`SyncHooks`: `mergeStarting`/`mergeDone`, `applySyncedFields`, `insertSyncedSong`), `locations.device`. `mergeSongs` now moves playlist entries and plays and refreshes the album; `removeSong` refreshes the album before pruning. **Tests:** `sync_test.dart` (20: edits per field, newer wins both ways, deletes, merges, files grey, plays, playlists, features, pending, repeat and reordered delivery); `sync_convergence_test.dart`: 40 seeds, three devices, 260 random steps each (edits, scans, merges, deletes, playlists, plays, features, cut-off exchanges, duplicate deliveries), then a full exchange must leave **identical catalogues** on all three, an empty `sync_pending`, `foreign_key_check` clean, and a second exchange moving 0 rows. A longer run (300 seeds, four devices, 400 steps) passed too. Core 173, Mac 194, phone 1284 pass |
| B2a | **Artist and album facts, names for artists, artwork, the `devices` table** | done | `b53d438` | Facts about an artist or an album (country, genres, MusicBrainz id, genre bucket, artwork…) are logged **per field**, so two devices editing different facts both survive. The fact row is strict: it equals the log cells for its uid, NULL where there are none, so every device ends with the same row. Facts re-apply when the artist or album row is created (`Entities.onCreated`) and for all rows after any alias change, so facts that arrive before the artist is known are there when it is. `artist_aliases` sync too; the alias set is **reconciled from the log in sorted key order** (`_aliases`, simulating `setAlias`, then diffing the table), so two devices that make each other's name an alias, cycles and undo all end the same. Local alias operations re-settle through `Entities.onAliasesChanged`. `_moveArtist` no longer copies artist facts onto the artist it folds into (facts belong to their own artist); `sx_album_rekey` re-logs an album's facts under its new uid. Artwork is its own record (hash, type, size, size in pixels, thumbnail); a song naming a cover that has not arrived gets a **stub** (type `''`, size 0) so foreign keys stay valid until the record comes. `devices(uid, name, kind, created)`: a device logs its own row only. **Log writes by trigger are DELETE then INSERT**, not upsert or `INSERT OR REPLACE`: a re-logged cell needs a new log id so id order equals seq order per origin (an outer `ON CONFLICT` overrides `OR REPLACE`; an upsert keeps the id and breaks pull order). **Tests:** `sync_test.dart` +8 (facts arrive, change and clear; facts before the artist; a cover in any order; alias regroups and undoes; album facts follow a fold; mutual aliases; undo reveals the hidden one); the convergence test's chaos gained seven operations on facts, aliases, artwork and devices, and its dump compares them. Core 181, Mac 194, phone 1284 pass |
| B2b | **To review: `proposals` and `match_review`** | done | `06e5be6` | Both tables have a `uid` (schema 2: `TEXT NOT NULL UNIQUE DEFAULT (lower(hex(randomblob(16))))`; `Catalogue` gives its own from `newUid()` once normalised). Only **open** rows are logged: `''` says what it is (song uid, file as `location uid|path`, source, field, value, reason, time), and a `state` cell when it closes. **Nothing closes one except a change of its state.** A song edit that arrives from another device (`applySyncedFields`) no longer supersedes proposals, and a merge applied by the engine (`moveSongInto(close: false)`) closes neither proposals nor reviews: the device that made the edit or merge sent what it closed. So devices that saw different things (a proposal made while another device edited the same field) end with the same open ones, and the user decides. A merge's cascade takes the dropped song's rows, so the engine makes the proposals and reviews of a merged set again on the row that stays. A proposal waits for its song, and (softly) for its file: it is made without the link and gets it when the file arrives; a file that is gone or whose song died is not waited for. A review needs both song and file here, and is dropped with either. A closed one that this device never had is not made. When another device turns a proposal down, the device that holds the file sets its `written_rev` to 0, so the file is written again from its song. `removeFile` now closes its reviews before the delete cascade takes them (it did it after, so it never logged). Backfill logs a device's open rows at the start. **Tests:** `sync_test.dart` +8 (arrive and decide anywhere; turned down elsewhere rewrites the file; waits for song then links file; closed ones are not open elsewhere; an edit made unseen leaves a proposal and one made after closes it; merge closes the dropped song's, keeps one made apart; a match arrives, closes anywhere, goes with its file, waits for file and song; what was open before sync began is there for the others); the convergence test's chaos gained seven To review operations (suggest, a copy with other tags, accept, reject, a match to look at, keep apart, merge from a review) and its dump compares open proposals and reviews. A longer run (200 seeds, four devices, 400 steps) passed too. Core 191, Mac 194, phone 1284 pass. A database made by an earlier 4.5 development build has no `uid` here: recreate it from the 4.x backup |
| B3 | **The old link's copies stay quiet; one meaning of `plays.device`** | done | `b316e3c` | What the old link copies from another device is that device's to say, and a copy dropped here must not say the original was (a `forgetSong` or `pruneMirror` after a partial listing would otherwise delete the song on every device, since a delete anywhere deletes the set). `SyncHooks.quiet` runs a body without logging; `mirrorSong`, `forgetSong`, `pruneMirror` and `clearPlaysOf` use it. **`plays.device`:** none (or `mac`, the Mac's old name for it) = heard here and logged here under this device's uid; any other value is a copy of what another device heard, never logged by this device (the trigger checks, so `recordPlay(device: l)` from the old link logs nothing). **Backfill** logs only songs this device holds (`owner IS NULL`; a copy's stamp is the time of copying, which would outvote the edits it missed), and only its own plays. `Catalogue.dropCopiedPlays()` forgets the copied plays for the migration that turns sync on (**Stage C, inside the snapshot-protected Mac migration, before the first sync**): the phone sends them again under its own device uid. Files were already safe (only a device's own locations log theirs). **Tests:** `sync_test.dart` +3 on a Mac as the old link left it (`DevOldMac`: its own song and a `mac` play, the phone's song, file and play as copies): a copy does not outvote the phone's later edit and logs no song; its own play travels once and the copies come back from the phone; dropping a copy logs no deletion and the phone keeps the song. Checked the first and third fail without the fix. Core 194, Mac 194, phone 1284 pass. **Left for A5/A6/C:** the Mac's pages still read `plays.device = 'mac'` (`library_where.dart`) and the old link still copies; both go when the Mac reads one catalogue |

## Stage C breakdown

**Order.** Stage B is done, so C comes before A4–A9: sync fills the Mac's
`catalogue.db` and the phone's `songs`, and the readers (A4–A6) are then
moved onto what is already there. During C the old link keeps running next to
sync (its copies are quiet, B3); it is switched off at C5, together with the
bump to protocol 3 and the minimum of 3.

**Shape.** The phone is the one that asks, over the REST link it already
has (LAN, USB, remote alike); the Mac answers and says "come and sync" over
the live link when it has something new. A round is `hello`, then the phone
**pulls** what the Mac has that it has not seen, then **pushes** what the Mac
lacks, each in pages (500) that are one transaction on the side that takes
them. This is the plan's `sync.hello` / `sync.pull` in both directions, with
the push carried as an `accept` because the Mac cannot call the phone over
REST. Core has the whole of it (`sync_link.dart`: `SyncStore`, `EngineStore`,
`RemoteStore`, `SyncResponder`, `syncWith`), so each app only adds a
transport.

| # | Step | Status | Commit | What was done |
|---|---|---|---|---|
| C1 | **The link driver in core** (`sync_link.dart`) | done | `9f3a050` | `syncWith(local, remote)`: hello (protocol and vectors; a device refuses itself and another protocol), pull pages until a short one, then push pages; the vector of the page's sender is merged only on the **last** page of an answer, computed at the same moment as its rows; a full page that moves nothing ends the round as not finished instead of looping; `stop` is asked between pages. `SyncResponder` is the answering end (`hello`, `pull`, `accept` as JSON). **Tests:** `sync_link_test.dart` (10 + 25 seeds): both sides end equal and a second round moves nothing; a Mac edit made while the phone was away shows when it returns; newer wins on both; a link cut at every call of a round keeps what came and the next round finishes; protocol refused before anything moves; stop; a lying peer; a song reaches a second phone through the Mac; page JSON; and the convergence chaos again with **every exchange through the whole link** (JSON, small pages, cut connections, phones only ever talking to the Mac). Core 229 pass |
| C2 | **Mac: engine on `catalogue.db`, endpoints, first-start migration** | done | `bbc289e` | `MaiAnHome.catalogue` attaches the engine (device kind `mac`, named for the Mac). **First start on 4.5** (no device row in `sync_state`, and a catalogue that existed): `catalogue.db` is copied with `VACUUM INTO` to `db_snapshots/catalogue/catalogue_before_4.5_<time>.db` (its own folder: the store prunes the files beside it to five) and `companion.db` to `db_snapshots/companion_before_4.5_<time>.db`, **before** the schema upgrade; then `dropCopiedPlays()`, then attach (which logs what the Mac holds). `POST /api/v1/sync/hello`, `pull`, `accept` (token required; the body is a core `SyncResponder` call); the ping carries `sync: {protocol, device}` for a paired phone only. **The old link stops copying plays** into `catalogue.db` (`_mirror`: no `recordPlay(device: l)`, no `clearPlaysOf`): they would arrive twice, once as the copy and once from the phone under its own device uid; companion.db's own copy of them (the Mac's Listening page) is unchanged until C5. `installSyncTriggers` leaves a trigger that is already right alone (a second connection that attaches, such as the scan isolate, no longer rewrites the schema); test: the schema cookie does not move. A user-decided merge now keeps the **smaller uid** on the surviving row (B1's rule), so `locations_test` finds the song by its file, not by the phone's uid. **Tests:** Mac `sync_link_test.dart` (8): the endpoints refuse a stranger; the ping; a phone and the Mac, in pages of 6, come to the same catalogue (the phone's play is on the Mac under the phone's device, the Mac's song is grey on the phone); a Mac edit while the phone is away reaches it; a bad request is answered; the first start (both copies exist and hold the old plays, only the Mac's own play is left and logged, a second start copies nothing) and an empty Mac makes none. `catalogue_mirror_test` no longer expects copied plays. Core 230, Mac 202 pass |
| C3 | **Phone: engine attached on open, sync client over the REST link** | done | `94da365` | `catalogueOf(db)` (the one place a connection gets its `Catalogue`) attaches the engine (device kind `phone`), so every write the phone makes (scan, edit, play, playlist) is logged. `LibrarySyncer` (`lib/sync/library_sync.dart`) runs core's `syncWith` against the Mac's `/api/v1/sync/*` through `CompanionClient.syncCall` (gzip, same token as the rest); the phone's side is three jobs on the database isolate (`library_sync_jobs.dart`: `hello`, `pull`, `accept` = `apply` + `mergeVector`, one transaction a page). One round at a time; a request during a round runs it once more at the end; `stop` is the link changing under it. `_shareWithMac` starts a round whenever the Mac's ping says it syncs (`sync: {protocol, device}`), and after a round that brought changes the screens read the library again. The database isolate's change watch now includes `sync_log`, so a phone write announces itself (the old companion log still does too until C5). **A bug the real-Mac test found:** the phone stamped its own plays with its location uid in `plays.device`, which sync reads as a copy of another device's play, so none of the phone's plays ever left it. Own plays are now written with no device everywhere (`recordPlayback`, the listen ledger, the 3.x import, adoption's orphans), and `Catalogue.claimPlays(stamp)` re-stamps ones an earlier build stored (run when the phone attaches; deleted and recorded again so the triggers log them). **Tests:** `library_sync_live_test.dart` runs the real Mac program (`maian serve`) and the phone's real library over real HTTP: the song, playlist and plays reach the Mac; a quiet round moves nothing; a playlist rename reaches the Mac; a title edited on the Mac (its own connection to `catalogue.db`) reaches the phone and the screens are told once; a last quiet round. Core `claimPlays` test; `companion_log_test` now expects an analysis write to be announced (4.5 syncs it). Core 231, Mac 201, phone 1285 pass |
| C4 | **Pokes, first-sync matching, state restore** | done | `efe1675` | **Pokes.** A change on the phone (any write that reaches `sync_log`) is a reason for a round, 300 ms after the last of a burst, whenever the Mac says it syncs (`_macSyncs`, beside the old link's `_macDelta`). The Mac pokes the live phones (`LiveLink.poke(what, except:)`) when a phone's changes were applied (not the one that sent them, unless matching changed something) and when its **own** changes move (noticed in the 5-second tick by its own number in the vector, so a scan's own connection counts too; only once a phone has opened the catalogue). **First-sync matching** (`Catalogue.matchAcrossDevices`, run on the Mac after a phone's `accept`, so it is decided once): every song not yet looked at (`match_checked`, local) is compared with the songs held **only by other devices** (holders = `locations.device`) by the same rules a new file is matched by (`_match`, now with an `allow` filter): fingerprint, ISRC, artist + title + album + length. A sure match is merged (the song edited more keeps its words; files, plays, playlist entries move); an unsure one becomes a To review entry (a file of the one, the other as the candidate), synced like any review. Songs on one device are left alone, a pair any review already joined is not proposed again (so *kept apart* stays), and another length is another recording. The phone that sent the songs is poked, since the join comes back to it. **Restore.** `renewSyncDevice(db)` makes a restored copy a **new device** in one transaction: the old uid stays as history (its last number is kept in `sync_vector`, so the others send what it said after the copy), the plays it heard become the old device's (they are keyed by it everywhere else), and its locations become the new device's (logged again). Called when the phone restores a state bundle and when the Mac puts back a staged backup. Without it the restored device's new changes reuse numbers the others had seen and are skipped (the test fails that way: it never catches up). **Tests:** core: 3 matching tests (sure merged on both with plays and files; unsure waits on both, kept apart stays, nothing proposed twice; another length left alone) and the restore test (a backup, the old self carries on, the copy comes back: it takes the Mac's edit, gets what it missed, no play twice); Mac: the same recording found when the phone sends it, a restored Mac has a new uid; phone: the poke test (with the manager and the real Mac, a phone edit reaches the Mac and a Mac edit reaches the phone by itself, **with the old link running beside it**: still one song) and a restored library is a new device. Core 235, Mac 202, phone 1287 pass. **Not done:** `devices` keeps a row for the old uid of a restored device (history; a screen that lists devices will need to hide a device that holds nothing and has been silent), and the matching runs on the Mac's main isolate (a first sync of a large library holds it for a moment) |
| C5 | **Cut-over: protocol 3, the old copy code removed** (with A5/A6: the Mac's pages read `catalogue.db`) | done | `787cd09` | **Mac:** `LibraryLink` is read from `catalogue.db`: the model is the songs that have a file on the phone (keyed by the phone's path, as the Mac's pages and the phone's `play_paths` expect), and Mac-only songs come through `LibraryWhere.macOnlyRows()` keyed `song:<id>`. Plain playlist edits (create, rename, colour, add, remove, order, delete, duplicate, sort) are **direct edits of the catalogue** made in one transaction, logged for sync like any write, and reach the phone by the next round. Only what needs the phone's station graph is still an ask (`smart`, `refresh`, `extend`): they wait in `library_ops`, are fetched with `GET /api/v1/library/ops`, acknowledged with `POST .../ack`, and name the playlist by `uid`. A playlist holds each song once. Stats and history count plays of every device. `songs.owner` ("held by the phone", pre-4.5) is cleared when the catalogue opens, after the engine attaches, and nothing sets it any more. The snapshot/delta routes, `companion.db`'s copy of tracks/playlists/plays and the import of the pre-4.0 `library.json` are gone. **Protocol 3 is the minimum on both sides** (`linkProtocol = minPhoneLink = 3`, `kLinkProtocol = kMinMacLink = 3`): an older phone or Mac is told to update by the 4.3 update paths, and ping/pair/update/report stay open on a mismatch. **Phone:** the old change log (`companion_changes`, the `trg_cc_*` triggers, `companion_meta`) is dropped when the library opens; `RepoCompanionLibrary` keeps `health`, `changes` and `apply` for the three asks; `_shareWithMac` is a sync round, the health report, the asks, and one more round if an ask changed anything. **A bug the tests found:** the phone's own downloader (`companionDownload`) sent no link header, so the Mac's minimum-3 gate turned away its transfers with 426; it now says `X-Link-Protocol` like every other request. **Tests:** Mac `library_link_test.dart` (new, 4.5 behaviour of the model) and `seed_library.dart` (a phone's library in the catalogue, for the other Mac tests); phone `companion_v2_test` (health; asks by uid; a real-Mac round trip of a smart ask), `link_protocol_test`, `companion_v3_live_test` now runs the real `LibrarySyncer`. Core 235, Mac 199 (+1 skipped), phone 1278 pass. **Open for Stage D:** Settings → Database Management on the phone deletes through the sync triggers, so Wipe DB empties the Mac's catalogue too (a delete anywhere is a delete everywhere) and Library Index removes the playlists everywhere; the dialogs say nothing of it yet |

### Stage D step log

| # | Step | Status | Commit | What was done |
|---|---|---|---|---|
| D1 | **The song tag** (`MAIAN_SONG`) | done | 4fb849f | A file can carry the uid of its song: `tagFlacBytes`/`tagMp3Bytes`/`tagMp4Bytes`/`tagFile` take `songUid` and write it as a Vorbis comment, an ID3 `TXXX` frame or an iTunes `----:com.apple.iTunes:MAIAN_SONG` atom, replacing an earlier one (never doubled) and keeping every other tag and the artwork. `projectFile` writes it from the song's `uid`, so every file the Mac rewrites says which song it is. `songUidOf(TinyTag)` reads it back; `scanLocation` hands it to `Catalogue.addFile(songUid:)`, which attaches the file to that song with no matching (outcome `matched`; its tags still become proposals) when the song is held and the file's length is within `unsureSeconds` of the song's, otherwise it falls back to tags, length and fingerprint. An unknown uid is ignored. `test/song_tag_test.dart`: flac, m4a, mp3 v2.3 and v2.4 (tag once, replaced not doubled, art kept), a download tagged through `tagFile`, a file naming its song joins it whatever its tags say, an unknown uid is ignored, a tag copied onto a recording of another length is not trusted. Core 247 pass |
| D2 | **Ask the Mac for a song** | done | d97698b | Mac: `POST /api/v1/songs/request {uids}` (`_songsRequest`, `sendSongs`): for each uid it picks the best Mac file (`playback.copies`: lossless, then bitrate), copies it to `outbox/<uid>/<name>`, runs `projectFile` on the copy so it carries the song's tags and `MAIAN_SONG` (an untagged copy goes if that fails), and queues it in the existing transfer queue (`stream_url`, `size`, `song_uid`), then pokes `transfers`. A song with no Mac file, or one that can't be copied, is returned as `missing`. `_cleanOutbox` also removes the empty per-song folder after the ack; the Mac's original is never touched. Phone: `CompanionClient.requestSongs`, `CompanionSyncManager.requestSongs(uids, bytes:, what:)` (connection check, `okToMove` cost notice, request, pending fetch, `downloadTransfers`) returning `SongRequestResult` (queued, missing, bytes, declined, error). The scanner reads `MAIAN_SONG` (`ScannedTrack.songUid` → `catalogueScanned` → `Catalogue.addFile(songUid:)`), so the saved file joins the song the phone already has and brings no new song. DSP features travel in the catalogue (`song_features`), so the phone analyses nothing. Tests: Mac `server_test` (a tagged copy, the original kept); phone `song_request_live_test.dart` runs the real Mac: a FLAC only the Mac holds is synced as a song with no file here, requested by uid, downloaded with `companionDownload`, scanned and joined to that song (no new song, no features), the Mac's file unchanged and its outbox emptied after the ack. Mac 200, phone 1275, core 247 pass |
| D3 | **Grey songs on the phone** | done | 03080f7 | Every song of the catalogue is a row of the Library; the ones with no file at this phone are grey (`Track.onPhone` false, id = −song id, no path) and say where they are ("On Studio Mac · Music", "… (not connected)", "Nowhere") and what the best copy weighs. `greyTracksJob` (`data/grey_songs.dart`) picks the best copy per song: a connected device first, a Mac before another phone, lossless before lossy, then bitrate; `canGet` is true only when a Mac that is connected holds it (a Mac can only send what it holds). **Songs tab:** a scope bar (All / On this phone / Not on this phone), counts ("3 of 4 tracks"); `LibraryController.rows` is the display list, `visible` stays the files here so every play context (queue, shuffle, Auto-Play, radio) draws only from songs that can play. A tap on a grey row opens a sheet (where, what it costs, Download, Select…); Select ticks grey and local rows, the bar's Download asks for the grey ones a Mac can send and says how many it could not. **Albums / Artists:** albums and artists that exist only elsewhere are listed (the subtitle says "· 2 not on this phone"); an opened album merges its grey songs by track number; the album and artist menus show Download with the size; playing an album or a selection says how many grey songs were skipped. **Playlists:** a playlist keeps its whole contents on every device; the songs this phone lacks wait in a "Not on this phone (N)" section under the list (so drag-reorder indices stay those of the playable rows) with Download for the ones a Mac can send; Play/Shuffle say "N songs are not on this phone, so they are skipped". A deleted file leaves its song as a grey "Nowhere" row. Downloads are `CompanionSyncManager.requestSongs` (D2), with the same cost notice on a relay or mobile data. Tests: `grey_songs_test` (where each grey song is, its size and format, an offline drive, a song only another phone holds, a song nowhere; a song held here is not grey), `grey_library_test` (Songs tab, filters, download, offline drive, select; albums and artists; the playlist page), `library_screen_test` (delete leaves a grey row). **Not done here:** artwork for grey rows (a placeholder shows), searching albums/artists through their grey songs, a persisted scope choice (it starts at All) |
| D4 | **The Mac downloads phone-only songs** | done | 5486fca | The Mac's Library page offers **Download to this Mac** (one song, a selection, an album, “Download to Mac” on the selection bar) only for songs the Mac lacks (`macHas`, `missingHere`), through the existing pull (`library.send_to_mac`) and the same upload path. The phone's upload now names the file it sends (`phone_path` in the meta); the Mac maps it to a song through its mirror rows (`_songOfPhonePath`) and sets a one-shot hint (`MacLocations.fileLanded(path, songUid:)`, relative path → uid) that the next scan of that folder passes to `scanLocation(songHints:)`, so the file joins its song with no tag and no matching (a file whose own tags differ becomes proposals, as in D1). **Downloads go here** is the `receive_dir` setting: unset, the first folder location, else `~/Music/MaiAn`; `ensureFolder` makes it a scanned library folder (added without scanning, so a file is never read before its hint is set); Library → Files shows the badge / “Use for downloads” (`/api/locations/downloads`). The file stays as sent (no tag rewrite). `MacLocations.stop()` cancels pending scans when the server stops. Tests: core hint scan; Mac `a song the Mac asked the phone for joins that song, whatever its tags`; phone `phone_path` in the push meta. **Not covered by a test:** a live phone↔Mac run, and a scan already running over the folder when the file lands (the file then becomes its own song and the hint finds it unchanged). |
| D5 | **Remove from this device, Delete from library; Stage D done-when** | done | 096042c | **Phone:** the track menu's “Delete Track” is two actions. *Remove from this device* (`LibraryController.removeFromDevice`: the file goes, `deleteTracksByPaths` drops its row, the song stays, grey if another device has it) asks first and, when `otherCopies(path)` (`otherCopiesJob`, grey_songs.dart) finds no file of the song anywhere else, says so: “the only copy… the song stays in your library with no file”. *Delete from library* (`deleteFromLibrary` → `deleteSongOfPathJob` → `catalogueSongDeleted` → `Catalogue.removeSong`, which the engine logs as the song's `'!'`) names every device, its plays and playlist places, and says other devices' files are not touched. The Mac's “Delete from phone” (`library.delete_tracks`) is `removeFromDevice`, with its text no longer saying the songs leave the library. Clear Library Index and Wipe DB dialogs (phone `kRemoteConfirms`, Mac `CARE_FALLBACK`) say they delete playlists / everything on every linked device. **Mac (parity):** Library menu **Remove from this Mac…** (`MacLocations.removeFiles`: delete this Mac's files of the songs, drop their rows, songs stay; a file that can't be deleted, e.g. an unplugged drive, stays and is named) and **Delete from library…** (`deleteSongs`: files, then `removeSong`, skipping a song whose file couldn't go), via `/api/library/remove_here` and `/api/library/delete_songs`; rows resolve to songs by `LibraryWhere.songIdOfRow`. **Stage D done-when:** `stage_d_done_test.dart` (a Mac-only FLAC with synced features is grey, is downloaded, joins its song, `tracksMissingFeatures` stays empty, `hasCurrentFeatures` is true, it has coordinates in Auto-Play's space) plus the live D2 test for the real download. **Known gap (fixed in D6):** the engine never touches files on disk, so after Delete from library another device's own file of that song was scanned in again as a new song. |
| D6 | **A deleted song stays deleted** | done | b429dd6 | *Delete from library* used to come back: the engine never touches files on disk, so another device's own file of the song (and a second copy on the deleting phone) was scanned in again as a new song. Now each device keeps a local, never-synced list of files to pass over, `ignored_files (location, path, size, mtime, song_uid, at)` (schema 2's `_createNew`, so existing 4.5 databases get it on open). `Catalogue.removeSong(id, forget: true)` puts this device's own listed files of the song on it (not `mirror` rows; `mtime` falls back to `added`, which is the phone's file time) and logs the deletion as `'!' = {"forget":1}` (the `sx_song_ad` trigger reads a `forget` flag in `sync_state`); the engine applying a `'!'` that says `forget` does the same with its own files. A plain `{}` deletion (Wipe DB, which deletes through the triggers, and every other `removeSong`) lists nothing, so its files are scanned in again. **Scanners:** core `scanLocation` (the Mac) passes over a file that is listed and unchanged (same size when both are known, time within 1 s; `LocationScanResult.ignored`) and drops the entry when the file changed or left (not on a cancelled scan); the phone's `LibraryScanner` does the same with `ignoredFiles`/`unignoreFiles` (time only: its walk has no size). Wipe DB empties the list (`ignored_files` in `wipeDatabaseJob`); Clear Library Index keeps it (the songs it covers are still deleted). Callers: the phone's `catalogueSongDeleted` and the Mac's `MacLocations.deleteSongs` pass `forget`. Dialogs now say other devices' files "stay on disk, but those devices stop listing them, so the song does not come back". **Tests:** core `delete_ignore_test.dart` (6: a phone delete leaves the Mac's file on disk and its scan adds nothing; a changed file is a new song; a file that leaves is off the list; a plain delete scans in again; the deleting Mac's second copy is passed over and nothing is listed for mirror rows; `clearIgnored`); phone `catalogue_sync_test` (a second copy on the phone stays out over two scans, the log says `forget`, a wipe brings it in, a changed file brings it in); Mac `locations_test` (its delete is logged with `forget`). |
| D7 | **A download read before its hint joins its song** | done | 3bfdd6c | The Mac's download folder could be mid-scan when a file the Mac asked the phone for landed: that scan read it with no hint, made it its own song, and the next scan found it unchanged and never used the hint. Now `scanLocation` reads a known file again when its hint names another song that is here, and `Catalogue.releaseFile` first lets go of the file's row and drops the song that scan made when nothing else is left of it (no file anywhere, no play, no playlist place); the file then joins the hinted song as in D4 (its differing tags become proposals). The stray song's deletion is a plain one (not *forget*), so it goes on every device that saw it. Test: core `song_tag_test` (read with no hint is a new song; the hinted rescan moves it, the stray song is gone, one song left; a third scan is unchanged). Core 252, Mac 204 pass |
| D8 | **Smaller gaps** | done | 36de66b | **Adoption:** a legacy `playlist_tracks` row of a playlist that is not there is left behind instead of making adoption refuse (it belonged to nothing; the count check compares the rows of playlists that exist). The rollback test now uses a track of an album that is not there. **Scope:** the Songs tab's scope is kept in `<data>/library_scope` (`LibraryController(scope:, onScope:)`, `LibraryScope.parse`, All when missing or unknown). **Search:** `idsWithMatchingTracks` looks through the grey songs too, so an album or artist only elsewhere is found by its songs' titles. **Matching off the main isolate:** the Mac's `matchAcrossDevices` runs in `Matcher` (`src/matching.dart`): its own connection with the engine attached (the engine's state is in the database, so its merges are logged as the Mac's), one at a time, in `Isolate.run`; the `accept` answer waits for it, so the phone's next pull has the joins, and a failure is a note, not a failed sync. Also: the Mac's scan result now carries `ignored`. Tests: core `adopt_test` (+1), phone `grey_library_test` (+1: scope kept and told, grey search). Core 253, Mac 204, phone 1283 pass |
| D9 | **Three gaps found in use: a grey song could not be deleted, a move between paths looked like a lost phone, a closed app dropped transfers** | done | c61b951 | **Delete a grey song:** the phone's grey-song sheet (`showGreySheet`) has *Delete from library* when the library is writable: `LibraryController.deleteGreyFromLibrary(uid)` → `deleteSongByUidJob` → `catalogueSongUidDeleted` → `removeSong(id, forget: true)`, as for a song with a file (D5/D6). Before, the action needed a file on the phone, so a song removed from the phone, or only on the Mac, could not be deleted there. The confirmation says other devices' files stay on disk, unlisted (left out for a song no device has a file of). **Moving between the cable, Wi-Fi and the relay:** the phone opened the new live link only after closing the old one, so the Mac saw the phone leave for a moment and a page read in flight failed ("Could not load… Try again") until tapped. Now it is make-before-break: `_syncLive` keeps the old path's link as `_handoff` until the new one is up (or 10 s), closes it with `moving`, and answers each call over the link it came on. The Mac keeps a replaced socket open for `LiveLink.handoff` (5 s) so answers to calls asked over it still arrive, then fails what is left and closes it; the new socket starts with the old one's `can`/`version`. `moving` has its own words in `PhoneAway.describe`. Settings, Audio & DSP and the Metadata Workbench no longer keep an `offline` read error: they read again once the phone is back. **Transfers with the app closed:** in the background the link was kept only while music played or Stay reachable was on, so swiping Mai An away dropped the remote tunnel and the transfers on it. A download from the Mac, a send to it, an offload or a backup upload now keep the link too (`_transferring` in `_keepUp`); each runs under a progress notification, whose foreground service keeps the process. When the last one ends (after its ack) the background rule applies again. **Tests:** phone `sync_manager_test` (a download keeps the remote link with the app closed and it goes after the ack; a send does the same), `companion_v3_live_test` against the real Mac (moving to another path: the Mac's live state never goes down and it logs no link down; fails on the old code), `grey_library_test` (a grey song deleted from the sheet); Mac `live_test` (a call asked over the old socket is answered there and nobody is told the phone left; a call left on a replaced socket fails when it closes). |
| D10 | **The scope bar becomes a tick in Sort** | done | 5aa1880 | The Songs tab's three-way bar (All / On this phone / Not on this phone) took a row under the search for a choice made rarely. It is now one tick in the Sort menu, *Show tracks not on this phone*, under the sort options, kept whatever the sort (`LibraryController.showAll` / `setShowAll`; `LibraryScope` is `all`/`here`, and a saved `away` reads as All). The tick shows when there are grey songs, or while it is off. *Not on this phone* as a filter is gone: grey rows are told apart by their look. Tests: `grey_library_test` (the tick hides grey rows, stays off across a sort change, and comes back on; scope parse keeps the old `away` as All). |

**Open, for C4:** a device restored from a backup goes back in its own
numbering while the others hold what it said later: its new changes would reuse
numbers they have seen, and be skipped. A restore therefore gets a new device
uid (its old rows stay, they are only history).

Branch `library/4.5` from master. The 4.3.1 fixes stay on `fix/4.3.1` and
ship on their own.

**Open, decide before E:** the spelling shown for an artist or album
(`artists.name`, `albums.title`) is the first one seen, so two devices can
show "Beyoncé" and "Beyonce" for the same folded key. Everything that is
compared or joined uses the folded key, so nothing diverges, but the screen
can differ. Fix when wanted: the most common spelling among the songs, ties
by the smallest, recomputed when a song leaves.

## Later, not in 4.5

- Play a grey song on the phone without downloading it (stream from the
  Mac). The Mac can already stream from the phone.
- A space budget that removes the least-played downloads.
- More than one Mac. The vectors allow it, but it is untested.
- Converting to AAC when downloading to the phone.
- Auto-Play suggesting grey songs as downloads.

## Stage E: before the release

Nothing here is done until the user says so: no version bump, tag, push or
release. In the order of RELEASING.md's *Making a release*:

1. **The version number: 4.5.0, decided by the user (2026-12-06)**, though
   RELEASING.md's rule would make it a major. `fix/4.3.1` was merged into
   `library/4.5` the same day (352a2f9), so its fixes ship in 4.5.0 and 4.3.1
   is not released on its own.
2. Done in 352a2f9: `[4.5.0] - 2026-12-06` in the CHANGELOG, app 4.5.0+14,
   Mac 4.5.0. Built locally (APK and the Mac zip); not tagged or published.
3. Tests: core `dart test`, Mac `dart test`, phone `flutter test` (all pass on
   `library/4.5` as of D8).
4. Build the APK, the engine and the Mac app.
5. **On the Pixel and the Mac, over the previous release** (4.3.0), beyond
   RELEASING.md's pairing/sync/USB/update checks:
   - the phone's first open adopts the real library: `library.db.before-4.5`
     is written and the counts in the log match (songs, plays, playlists);
   - the Mac's first open snapshots both databases into `db_snapshots/`;
   - the first sync: the same recordings on both are joined, unsure ones
     wait in To review, and the Mac's pages stay usable while it compares;
   - grey songs: download one from the Mac to the phone (D2/D3) and one from
     the phone to the Mac (D4, not yet run live);
   - *Remove from this device* and *Delete from library* on each side, with
     their confirmations (D5); after a delete, rescan the other device and the
     song does not come back (D6);
   - a download that lands while the Mac scans its folder ends as one song
     (D7);
   - an older phone or Mac is told to update (protocol 3);
   - a grey song deleted from the phone's sheet is gone on the Mac too (D9);
   - plug in the cable while on Wi-Fi, and come home while on the relay,
     with Settings or Audio open on the Mac: it never says the phone left
     or "Could not load" (D9);
   - start a download from the Mac over the relay and swipe Mai An away: it
     finishes, and the link goes afterwards (D9).
6. Merge `library/4.5` to `master`, tag, push; publish with the asset names
   RELEASING.md lists.

**2026-12-07:** the user reported the 4.5 features tested and asked to
publish. The changelog date moved to 2026-12-07; tests run again, APK, engine
and Mac zip rebuilt from this branch, then merged, tagged `v4.5.0` and
published.

## Open at the end of the build (2026-12-05)

Stages B, C and D are done; Stage A is done except A4 and A9; Stage E is
not released (no version bump, tag or push until the user says so). Known, in rough order of how much it matters:

1. ~~**A deleted song's file on another device comes back as a new song.**~~
   Fixed in D6 (a per-device list of files to pass over).
2. **A4 and A9** (above): the phone still reads through the compatibility
   views; their removal, with the Flet goldens, is a refactor with no visible
   effect. (The A6 leftovers are done.)
3. ~~**A scan already running over the Mac's download folder**~~ when a
   downloaded file lands: fixed in D7 (the next scan moves it to its song).
4. **Smart playlist fills** still run on the phone (the Mac asks); a plain
   playlist is edited on the Mac directly.
5. ~~**Matching on the Mac runs on the main isolate**~~: in its own isolate
   since D8.
6. **Grey rows:** artwork is a placeholder (the phone would have to ask the
   Mac for a cover it has no file for: a new link request). Search through grey
   songs and a remembered scope are done (D8).
7. **Wipe DB and Clear Library Index** propagate their deletions (the dialogs
   say so); old-uid device rows from a restored backup remain as history. (A
   dangling legacy `playlist_tracks` row no longer makes adoption refuse: D8.)
8. **Not run on devices:** no live phone↔Mac run of D4 (Mac downloading from
   the phone) or of the D5/D6 confirmations on a Pixel; the unit and widget
   tests cover each half. The live D2 test (real Mac, real FLAC) covers the
   phone's download. The Mac's Library menu and Delete from library dialog
   were checked in the demo page (`tool/demo.dart` + `tool/shot.js`).
