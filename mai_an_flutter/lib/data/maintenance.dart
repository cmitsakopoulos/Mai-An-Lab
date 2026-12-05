import 'package:sqlite3/sqlite3.dart';

import 'catalogue_sync.dart' show phoneLocation;

/// Settings → Database Management's three buttons, as main.py runs them:
/// foreign keys off, the deletes in one transaction, keys back on, then
/// VACUUM (whose failure is ignored). Tables Python guards with a bare
/// `try` (optional in old files) are skipped when absent.
///
/// Over the one library (4.5) a song is the catalogue's, not this phone's:
/// "the index" is this phone's files and what is built from them, and the
/// songs (with their plays and analyses) stay unless the whole database is
/// wiped.

List<String> _all(List<String> tables) => [
  for (final t in tables) 'DELETE FROM $t',
];

/// main.py `clear_library_index`: this phone's files, the playlists and
/// the edges go; plays, history and analyses stay (songs hold them), and a
/// rescan reattaches files to the songs.
void clearLibraryIndexJob(Database db) => _maintain(db, [
  ..._all([
    'playlist_entries',
    'playlist_missing',
    'playlists',
    'song_neighbors',
    'song_partitions',
    'song_pca',
  ]),
  'DELETE FROM files WHERE location_id = ${phoneLocation(db)}',
], optional: _all(['fts_search', 'match_review']));

/// main.py `wipe_database`: everything the library knows, play history
/// included. Settings and the music files are untouched.
void wipeDatabaseJob(Database db) => _maintain(
  db,
  _all([
    'playlist_entries',
    'playlist_missing',
    'playlists',
    'song_neighbors',
    'song_partitions',
    'song_pca',
    'song_features',
    'plays',
    'play_orphans',
    'song_artists',
    'files',
    'match_review',
    'proposals',
    'song_revisions',
    'songs',
    'albums',
    'artist_aliases',
    'artists',
    'artwork',
  ]),
  // Files of songs deleted before are scanned in again: the wipe starts
  // over from what is on disk.
  optional: _all([
    'artist_enrichment',
    'genre_affinity',
    'fts_search',
    'ignored_files',
  ]),
);

/// main.py `clear_dsp_features`: every track's analysis and coordinates,
/// and the acoustic edges; no foreign-key toggle and no VACUUM there.
void clearDspFeaturesJob(Database db) {
  db.execute('BEGIN');
  try {
    db.execute('DELETE FROM song_features');
    db.execute('DELETE FROM song_pca');
    db.execute("DELETE FROM song_neighbors WHERE edge_kind = 'acoustic'");
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

void _maintain(
  Database db,
  List<String> statements, {
  List<String> optional = const [],
}) {
  db.execute('PRAGMA foreign_keys = OFF');
  try {
    db.execute('BEGIN');
    try {
      for (final sql in statements) {
        db.execute(sql);
      }
      for (final sql in optional) {
        try {
          db.execute(sql);
        } on SqliteException {
          // Absent in this file: Python's bare `except: pass`.
        }
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  } finally {
    db.execute('PRAGMA foreign_keys = ON');
  }
  try {
    db.execute('VACUUM');
  } on SqliteException {
    // Python ignores it too.
  }
  // VACUUM renumbers playback_history's rowids: the catalogue's import mark
  // goes, and it rereads the history (a play it has is ignored).
  try {
    db.execute("DELETE FROM catalogue_meta WHERE key = 'history_rowid'");
  } on SqliteException {
    // no catalogue yet
  }
}
