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

Branch `library/4.5` from master. The 4.3.1 fixes stay on `fix/4.3.1` and
ship on their own.

## Later, not in 4.5

- Play a grey song on the phone without downloading it (stream from the
  Mac). The Mac can already stream from the phone.
- A space budget that removes the least-played downloads.
- More than one Mac. The vectors allow it, but it is untested.
- Converting to AAC when downloading to the phone.
- Auto-Play suggesting grey songs as downloads.
