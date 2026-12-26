import 'dart:typed_data';

import 'package:mai_an_lab/data/library_schema.dart' show migrateLibrary;
import 'package:sqlite3/sqlite3.dart';

/// float32 little-endian blob, the layout numpy writes for pca_coords.
Uint8List f32Blob(List<double> v) {
  final b = ByteData(v.length * 4);
  for (var i = 0; i < v.length; i++) {
    b.setFloat32(i * 4, v[i], Endian.little);
  }
  return b.buffer.asUint8List();
}

/// The subset of utils/db_manager.py's schema the Flutter app reads.
/// With [credits], who the songs are by too, as the app reads it from a
/// library it only reads; not for one it is to adopt.
void createLibrarySchema(Database db, {bool credits = true}) {
  db.execute('''
    CREATE TABLE artists (id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT UNIQUE COLLATE NOCASE NOT NULL, album_count INTEGER DEFAULT 0,
      track_count INTEGER DEFAULT 0);
    CREATE TABLE albums (id INTEGER PRIMARY KEY AUTOINCREMENT,
      artist_id INTEGER NOT NULL, title TEXT NOT NULL COLLATE NOCASE, year TEXT,
      genre TEXT, genre_bucket TEXT, track_count INTEGER DEFAULT 0,
      UNIQUE (artist_id, title));
    CREATE TABLE tracks (id INTEGER PRIMARY KEY AUTOINCREMENT,
      album_id INTEGER NOT NULL, title TEXT, track_num INTEGER, duration REAL,
      path TEXT UNIQUE NOT NULL, format TEXT, added_date REAL, bitrate INTEGER,
      bpm REAL DEFAULT 0, energy REAL DEFAULT 0, brightness REAL DEFAULT 0,
      artist TEXT, artist_tag TEXT);
    CREATE TABLE play_counts (track_path TEXT PRIMARY KEY, count INTEGER DEFAULT 0,
      last_played INTEGER, bpm REAL DEFAULT 0, energy REAL DEFAULT 0,
      brightness REAL DEFAULT 0, pca_coords BLOB, timbre BLOB,
      features_version INTEGER DEFAULT 0, beat_strength REAL DEFAULT 0,
      spectral_contrast REAL DEFAULT 0, cluster_id INTEGER);
    PRAGMA user_version = 2;
  ''');
  if (credits) {
    db.execute('''
      CREATE VIEW track_artists AS
        SELECT t.id AS track_id, al.artist_id, 'main' AS role, 0 AS position
        FROM tracks t JOIN albums al ON al.id = t.album_id;
      CREATE VIEW album_artists AS
        SELECT id AS album_id, artist_id, 'main' AS role FROM albums;
    ''');
  }
}

/// Takes away what [createLibrarySchema] made of `credits`: the library at
/// [path] is to be opened for writing, and so adopted.
void withoutCredits(String path) => sqlite3.open(path)
  ..execute('DROP VIEW track_artists; DROP VIEW album_artists')
  ..close();

/// A library file as the 3.x app left it (the Flet tables, current), open
/// for seeding with Flet SQL. Opening it with `LibraryRepository` afterwards
/// adopts it into the catalogue.
Database fletDb(String path) {
  final db = sqlite3.open(path);
  migrateLibrary(db);
  return db;
}
