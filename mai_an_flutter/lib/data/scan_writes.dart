import 'package:mai_an_core/catalogue.dart' show Catalogue, FileFacts;
import 'package:sqlite3/sqlite3.dart';

import '../core/py_text.dart';
import 'catalogue_sync.dart';
import 'library_compat.dart';

/// One file as the scanner read it: `LibraryScanner._read_tags_batch`'s
/// dict. Sent between isolates, so plain fields only.
class ScannedTrack {
  const ScannedTrack({
    required this.title,
    required this.artist,
    required this.album,
    required this.path,
    required this.format,
    required this.addedDate,
    this.year,
    this.genre,
    this.duration = 0.0,
    this.bitrate = 0,
    this.trackNum,
    this.songTags = const {},
    this.songUid,
    this.facts,
  });

  final String title;
  final String artist;
  final String album;
  final String? year;
  final String? genre;
  final double duration;
  final String path;
  final String format;
  final double addedDate;

  /// kbit/s; tinytag's float, or the int 0 when it had none. SQLite's
  /// INTEGER affinity stores a whole float as an integer, as from Python.
  final num bitrate;
  final int? trackNum;

  /// Every tag as the 4.0 catalogue sees it (`songTagsOf`): the track
  /// artist and album artist apart, composer, disc, ISRC. The fields above
  /// fold them the way the 3.x tables do.
  final Map<String, Object?> songTags;

  /// The song the file says it is (its `MAIAN_SONG` tag), if it does.
  final String? songUid;

  /// The file's technical facts, for the catalogue.
  final FileFacts? facts;
}

/// A single track metadata update applied in-place (preserving `tracks.id` and
/// triggering FTS, album/artist counts, and companion change-log triggers).
class TrackMetadataPatch {
  const TrackMetadataPatch({
    required this.path,
    required this.title,
    required this.artist,
    required this.album,
    this.year,
    this.genre,
    this.trackNum,
    this.addedDate,
    this.updateAlbumYear = false,
    this.updateAlbumGenre = false,
    this.songChanges,
    this.author = 'phone',
    this.fileWritten = true,
  });

  final String path;
  final String title;
  final String artist;
  final String album;
  final String? year;
  final String? genre;
  final int? trackNum;
  final double? addedDate;
  final bool updateAlbumYear;
  final bool updateAlbumGenre;

  /// The catalogue fields written into the file (song field → value), so
  /// the edit lands on the song too; null leaves the catalogue alone.
  final Map<String, Object?>? songChanges;

  /// Who made the edit, for the song's history (`phone`, `mac`, …).
  final String author;

  /// The tags were written into the file (false: a format the tagger can't
  /// write, so the file stays behind the song).
  final bool fileWritten;
}

/// Read full metadata rows for [paths] from `tracks` joined with `albums` and
/// `artists`.
Map<String, Map<String, Object?>> Function(Database) trackMetadataByPathsJob(
  List<String> paths,
) => (db) {
  if (paths.isEmpty) return const {};
  final out = <String, Map<String, Object?>>{};
  for (var i = 0; i < paths.length; i += 400) {
    final chunk = paths.sublist(
      i,
      i + 400 > paths.length ? paths.length : i + 400,
    );
    final ph = List.filled(chunk.length, '?').join(',');
    final rows = db.select('''
      SELECT t.path, t.title, t.track_num, t.duration, t.format,
             t.added_date, t.bitrate, t.artist_tag,
             al.title AS album,
             -- the file's own tags: the album shows what most songs say
             COALESCE(NULLIF(s.year, ''), al.year) AS year,
             COALESCE(NULLIF(s.genre, ''), al.genre) AS genre,
             $shownArtist AS artist
      FROM tracks t
      JOIN files f ON f.id = t.id
      JOIN songs s ON s.id = f.song_id
      JOIN albums al ON al.id = t.album_id
      JOIN artists ar ON ar.id = al.artist_id
      WHERE t.path IN ($ph)
      ''', chunk);
    for (final r in rows) {
      final p = r['path'] as String;
      out[p] = {
        'path': p,
        'title': r['title'] as String? ?? '',
        'artist': r['artist'] as String? ?? '',
        'artist_tag': r['artist_tag'] as String?,
        'album': r['album'] as String? ?? '',
        'year': r['year'] as String? ?? '',
        'genre': r['genre'] as String? ?? '',
        'track_num': (r['track_num'] as num?)?.toInt(),
        'duration': (r['duration'] as num?)?.toDouble() ?? 0.0,
        'format': r['format'] as String? ?? '',
        'bitrate': r['bitrate'],
        'added_date': (r['added_date'] as num?)?.toDouble(),
      };
    }
  }
  return out;
};

/// Update existing tracks' metadata in place: each patch is an edit of the
/// file's song (the catalogue links it to its artist and album, and prunes
/// what nothing is left in). [aliases] stay for the callers: aliases are
/// resolved when a song is linked.
void Function(Database) updateTracksMetadataJob(
  List<TrackMetadataPatch> patches,
  Map<String, String> aliases,
) => (db) {
  if (patches.isEmpty) return;
  _transaction(db, () {
    catalogueEdited(db, patches);
    // The scanner tells a changed file by the time it holds: the edit wrote
    // the file, so that time is its own now.
    final loc = phoneLocation(db);
    for (final p in patches) {
      if (p.addedDate == null) continue;
      db.execute(
        'UPDATE files SET added = ?, mtime = ? '
        'WHERE location_id = ? AND path = ?',
        [p.addedDate, p.addedDate, loc, p.path],
      );
    }
  });
};

// The scanner's writes: db_manager.py's methods of the same names, as DB
// isolate jobs. Python's `clear_caches` has no counterpart: its artist and
// album caches only save a SELECT, and the jobs below look each name up
// again, which gives the same ids.

/// `get_path_mtime_map`. A row without `added_date` (older databases) maps
/// to null, which the scanner treats as changed. So does an M4A that may be
/// FLAC an older version took for AAC.
Map<String, double?> pathMtimeMapJob(Database db) => {
  for (final r in db.select(
    'SELECT path, added, ${Catalogue.maybeFlacWhere} AS again '
    'FROM files WHERE location_id = ?',
    [phoneLocation(db)],
  ))
    r['path'] as String: r['again'] == 1
        ? null
        : (r['added'] as num?)?.toDouble(),
};

/// The phone's files whose song was deleted from the library (here or on
/// another device): path → the time it had. The scanner passes over them
/// while unchanged.
Map<String, double?> ignoredFilesJob(Database db) => {
  for (final e in catalogueOf(db).ignoredAt(phoneLocation(db)).entries)
    e.key: e.value.mtime,
};

/// These paths are no longer passed over (the file changed or left).
void Function(Database) unignoreFilesJob(List<String> paths) =>
    (db) => catalogueOf(db).unignore(phoneLocation(db), paths);

/// `_load_aliases`: casefolded alias → canonical artist.
Map<String, String> artistAliasesJob(Database db) => {
  for (final r in db.select(
    'SELECT l.alias, a.name AS canonical FROM artist_aliases l '
    'JOIN artists a ON a.id = l.artist_id',
  ))
    pyCasefold(r['alias'] as String): r['canonical'] as String,
};

/// `delete_tracks_by_paths`: these files are gone from this phone. Their
/// songs stay in the library, with their plays and playlist places (a song
/// the phone has no file for shows grey); albums and artists follow their
/// songs. One transaction.
void Function(Database) deleteTracksByPathsJob(List<String> paths) => (db) {
  if (paths.isEmpty) return;
  _transaction(db, () => catalogueRemoved(db, paths));
};

/// Delete from library (4.5): the song of the file at [path], on every
/// device. The file itself is the caller's to delete.
void Function(Database) deleteSongOfPathJob(String path) =>
    (db) => _transaction(db, () => catalogueSongDeleted(db, path));

/// Delete from library (4.5) for a song this phone has no file of (a grey
/// row): the song with uid [uid], on every device.
void Function(Database) deleteSongByUidJob(String uid) =>
    (db) => _transaction(db, () => catalogueSongUidDeleted(db, uid));

/// `prune_orphans`: albums and artists nothing is left in.
void pruneOrphansJob(Database db) =>
    _transaction(db, () => catalogueOf(db).entities.prune());

/// `checkpoint`: fold the WAL back into the file.
void checkpointJob(Database db) {
  try {
    db.select('PRAGMA wal_checkpoint(TRUNCATE)');
  } on SqliteException {
    // Python logs and carries on.
  }
}

/// `begin_bulk_import`: the per-row counts and search triggers go for a
/// large scan; [endBulkImportJob] rebuilds what they kept in one pass.
void beginBulkImportJob(Database db) => suspendLibraryCompatTriggers(db);

/// `end_bulk_import`: the triggers back, the counts and the search index
/// made again.
void endBulkImportJob(Database db) => _transaction(db, () {
  installLibraryCompat(db);
  rebuildLibraryCompat(db);
});

/// `insert_tracks_batch`: each file joins (or makes) its song, which the
/// catalogue links to its artist and album, in one transaction. [aliases]
/// stay for the callers: aliases are resolved when a song is linked, and the
/// song keeps the file's own artist tag.
void Function(Database) insertTracksBatchJob(
  List<ScannedTrack> tracks,
  Map<String, String> aliases,
) => (db) {
  if (tracks.isEmpty) return;
  _transaction(db, () => catalogueScanned(db, tracks));
};

void _transaction(Database db, void Function() body) {
  db.execute('BEGIN IMMEDIATE');
  try {
    body();
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}
