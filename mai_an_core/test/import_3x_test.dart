import 'dart:io';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/import_3x.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// The 3.x phone tables the import reads, as `migrateLibrary` creates them
/// (mai_an_flutter/lib/data/library_schema.dart). The phone's own test (2.4)
/// runs the import on a database made by the real migration.
void create3x(Database db) {
  db.execute('''CREATE TABLE artists (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT UNIQUE COLLATE NOCASE NOT NULL,
    album_count INTEGER DEFAULT 0, track_count INTEGER DEFAULT 0)''');
  db.execute('''CREATE TABLE albums (
    id INTEGER PRIMARY KEY AUTOINCREMENT, artist_id INTEGER NOT NULL,
    title TEXT NOT NULL COLLATE NOCASE, year TEXT, genre TEXT,
    genre_bucket TEXT, track_count INTEGER DEFAULT 0,
    UNIQUE (artist_id, title))''');
  db.execute('''CREATE TABLE tracks (
    id INTEGER PRIMARY KEY AUTOINCREMENT, album_id INTEGER NOT NULL,
    title TEXT, track_num INTEGER, duration REAL, path TEXT UNIQUE NOT NULL,
    format TEXT, added_date REAL, bitrate INTEGER, bpm REAL DEFAULT 0,
    energy REAL DEFAULT 0, brightness REAL DEFAULT 0, artist_tag TEXT)''');
  db.execute('''CREATE TABLE playback_history (
    track_path TEXT NOT NULL, played_at REAL NOT NULL, event TEXT NOT NULL,
    seed_path TEXT, listened_s REAL)''');
}

void main() {
  late Database db;
  late Catalogue cat;
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('import3x');
    db = sqlite3.open('${tmp.path}/library.db');
    create3x(db);
    db.execute(
      "INSERT INTO artists (id, name) VALUES (1, 'Aphex Twin'), "
      "(2, 'Unknown Artist'), (3, 'Beyoncé')",
    );
    db.execute(
      "INSERT INTO albums (id, artist_id, title, year, genre) VALUES "
      "(1, 1, 'Drukqs', '2001', 'Electronic'), (2, 2, 'Unknown Album', NULL, NULL), "
      "(3, 3, 'I Am…', '2008', 'Pop')",
    );
    db.execute('''INSERT INTO tracks
      (album_id, title, track_num, duration, path, format, added_date, bitrate, artist_tag)
      VALUES
      (1, 'Jynweythek', 1, 141.0, '/m/drukqs/01.flac', 'flac', 1000, 900, NULL),
      (1, 'Vordhosbn', 2, 271.0, '/m/drukqs/02.flac', 'flac', 1000, 950, NULL),
      (2, 'voice memo', NULL, 30.0, '/m/memo.m4a', 'm4a', 2000, 0, NULL),
      (3, 'Halo', 3, 261.0, '/m/halo.m4a', 'm4a', 3000, 256, 'Beyonce')''');
    db.execute('''INSERT INTO playback_history VALUES
      ('/m/drukqs/01.flac', 100, 'completed', NULL, 141),
      ('/m/drukqs/01.flac', 200, 'skipped_early', NULL, 5),
      ('/m/halo.m4a', 300, 'completed', '/m/drukqs/02.flac', NULL),
      ('/m/deleted.mp3', 50, 'completed', NULL, 200)''');
    cat = Catalogue(db, random: Random(2));
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  ImportResult run({String? backup}) => importPhoneLibrary(
    cat,
    locationUid: 'pixel',
    name: 'Pixel',
    backupTo: backup,
  );

  test('each track becomes a song with a file at the phone', () {
    final r = run();
    expect(r.files, 4);
    expect(r.songs, 4);
    expect(r.plays, 3);
    expect(r.orphanPlays, 1);
    final loc = cat.locations().single;
    expect(loc['kind'], 'phone');
    expect(loc['is_master'], 1);

    final f = db
        .select(
          "SELECT s.*, f.codec, f.bitrate, f.duration AS fdur, f.added, f.origin "
          "FROM files f JOIN songs s ON s.id = f.song_id WHERE f.path = '/m/drukqs/02.flac'",
        )
        .single;
    expect(f['title'], 'Vordhosbn');
    expect(f['artist'], 'Aphex Twin');
    expect(f['album'], 'Drukqs');
    expect(f['track_no'], 2);
    expect(f['year'], '2001');
    expect(f['genre'], 'Electronic');
    expect(f['codec'], 'flac');
    expect(f['bitrate'], 950);
    expect(f['fdur'], 271.0);
    expect(f['added'], 1000);
    expect(f['created'], 1000);
    expect(f['origin'], '3x');
  });

  test('placeholders are not names, and an alias keeps the file artist', () {
    run();
    final memo = db
        .select(
          "SELECT s.* FROM songs s JOIN files f ON f.song_id = s.id WHERE f.path = '/m/memo.m4a'",
        )
        .single;
    expect(memo['artist'], isNull);
    expect(memo['album'], isNull);
    final halo = db
        .select(
          "SELECT s.* FROM songs s JOIN files f ON f.song_id = s.id WHERE f.path = '/m/halo.m4a'",
        )
        .single;
    expect(halo['artist'], 'Beyonce');
  });

  test('plays keep time, event, seconds and a Jarvis source', () {
    run();
    final p = db.select('SELECT * FROM plays ORDER BY at');
    expect([for (final r in p) r['at']], [100, 200, 300]);
    expect(p[0]['seconds'], 141);
    expect(p[1]['event'], 'skipped_early');
    expect(p[2]['source'], 'jarvis');
    expect(p[0]['source'], isNull);
    expect(p[0]['device'], '', reason: 'its own plays carry no device');
  });

  test('nothing is stale or proposed after import', () {
    run();
    expect(cat.summary(), containsPair('stale', 0));
    expect(cat.summary(), containsPair('proposals', 0));
  });

  test('a second run only adds what is new and drops what is gone', () {
    run();
    db.execute("DELETE FROM tracks WHERE path = '/m/memo.m4a'");
    db.execute(
      '''INSERT INTO tracks (album_id, title, track_num, duration, path, format)
      VALUES (1, 'Omgyjya Switch 7', 3, 271.5, '/m/drukqs/03.flac', 'flac')''',
    );
    db.execute('''INSERT INTO playback_history VALUES
      ('/m/drukqs/03.flac', 400, 'completed', NULL, 270)''');
    final r = run();
    expect(r.files, 1);
    expect(r.removed, 1);
    expect(r.plays, 1);
    expect(r.orphanPlays, 0);
    expect(cat.summary()['files'], 4);
    // The removed file's song stays, with its plays.
    expect(cat.summary()['songs'], 5);
    final again = run();
    expect(
      (again.files, again.songs, again.removed, again.plays),
      (0, 0, 0, 0),
    );
    expect(db.select('SELECT * FROM plays'), hasLength(4));
  });

  test('the first import backs the database up first, once', () {
    final b = '${tmp.path}/before-4.0.db';
    run(backup: b);
    final copy = sqlite3.open(b);
    expect(copy.select('SELECT COUNT(*) AS n FROM tracks').first['n'], 4);
    // Taken before the import.
    expect(
      copy.select("SELECT name FROM sqlite_master WHERE name = 'files'"),
      hasLength(1), // the schema exists (Catalogue made it), but…
    );
    expect(copy.select('SELECT COUNT(*) AS n FROM files').first['n'], 0);
    copy.close();
    File(b).deleteSync();
    run(backup: b);
    expect(File(b).existsSync(), isFalse);
  });

  test('the first scan replaces guesses with real tags, once', () {
    run();
    final loc = cat.locations().single['id'] as int;
    final r = cat.addFile(
      loc,
      '/m/halo.m4a',
      tags: {
        'title': 'Halo',
        'artist': 'Beyoncé',
        'album_artist': 'Beyoncé',
        'album': 'I Am… Sasha Fierce',
        'composer': 'Ryan Tedder',
        'track_no': 3,
      },
      facts: const FileFacts(sampleRate: 44100),
    );
    expect(r.outcome, 'absorbed');
    final s = cat.song(r.songId)!;
    expect(s['artist'], 'Beyoncé');
    expect(s['album'], 'I Am… Sasha Fierce');
    expect(s['composer'], 'Ryan Tedder');
    expect(s['meta_rev'], 1);
    expect(cat.history(r.songId), isEmpty);
    expect(cat.files(r.songId).single['sample_rate'], 44100);
    // From now on it's an ordinary file: a change is a proposal.
    final again = cat.addFile(
      loc,
      '/m/halo.m4a',
      tags: {'title': 'Halo', 'artist': 'Beyoncé', 'genre': 'R&B'},
    );
    expect(again.outcome, 'proposed');
  });

  test('a field edited before the first scan is kept', () {
    run();
    final loc = cat.locations().single['id'] as int;
    final id =
        db
                .select(
                  "SELECT song_id FROM files WHERE path = '/m/drukqs/01.flac'",
                )
                .single['song_id']
            as int;
    cat.editSong(id, {'genre': 'IDM'}, author: 'phone');
    // An imported file isn't rewritten until it has been read.
    expect(cat.staleFiles(), isEmpty);
    cat.addFile(
      loc,
      '/m/drukqs/01.flac',
      tags: {
        'title': 'Jynweythek',
        'artist': 'Aphex Twin',
        'genre': 'Electronic',
        'composer': 'Richard D. James',
      },
    );
    final s = cat.song(id)!;
    expect(s['genre'], 'IDM');
    expect(s['composer'], 'Richard D. James');
    // Now it's read, it follows the edit.
    expect(cat.staleFiles().single['path'], '/m/drukqs/01.flac');
  });

  test('a database without the 3.x tables imports nothing', () {
    final empty = sqlite3.openInMemory();
    final r = importPhoneLibrary(Catalogue(empty), locationUid: 'p', name: 'P');
    expect(r.files, 0);
    empty.close();
  });
}
