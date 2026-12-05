import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/adopt.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// The Flet library as `migrateLibrary` leaves it (the tables the phone's
/// code reads), with a little music, played, analysed and put in playlists.
void flet(Database db) {
  db.execute('''
    CREATE TABLE artists (id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT UNIQUE COLLATE NOCASE NOT NULL, album_count INTEGER DEFAULT 0,
      track_count INTEGER DEFAULT 0);
    CREATE TABLE albums (id INTEGER PRIMARY KEY AUTOINCREMENT,
      artist_id INTEGER NOT NULL REFERENCES artists(id) ON DELETE CASCADE,
      title TEXT NOT NULL COLLATE NOCASE, year TEXT, genre TEXT,
      genre_bucket TEXT, track_count INTEGER DEFAULT 0,
      UNIQUE (artist_id, title));
    CREATE TABLE tracks (id INTEGER PRIMARY KEY AUTOINCREMENT,
      album_id INTEGER NOT NULL REFERENCES albums(id) ON DELETE CASCADE,
      title TEXT, track_num INTEGER, duration REAL, path TEXT UNIQUE NOT NULL,
      format TEXT, added_date REAL, bitrate INTEGER, bpm REAL DEFAULT 0,
      energy REAL DEFAULT 0, brightness REAL DEFAULT 0, artist_tag TEXT);
    CREATE TABLE play_counts (track_path TEXT PRIMARY KEY, count INTEGER DEFAULT 0,
      last_played INTEGER, bpm REAL DEFAULT 0, energy REAL DEFAULT 0,
      brightness REAL DEFAULT 0, pca_coords BLOB, timbre BLOB,
      features_version INTEGER DEFAULT 0, rolloff REAL DEFAULT 0,
      beat_strength REAL DEFAULT 0, spectral_flatness REAL DEFAULT 0,
      spectral_contrast REAL DEFAULT 0, key_index INTEGER DEFAULT 0,
      cluster_id INTEGER);
    CREATE TABLE playback_history (track_path TEXT NOT NULL,
      played_at REAL NOT NULL, event TEXT NOT NULL, seed_path TEXT,
      listened_s REAL);
    CREATE TABLE playlists (id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL UNIQUE COLLATE NOCASE, created INTEGER, color TEXT);
    CREATE TABLE playlist_tracks (id INTEGER PRIMARY KEY AUTOINCREMENT,
      playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
      track_path TEXT NOT NULL, order_index INTEGER NOT NULL DEFAULT 0,
      UNIQUE (playlist_id, track_path));
    CREATE TABLE playlist_rules (playlist_id INTEGER PRIMARY KEY
      REFERENCES playlists(id) ON DELETE CASCADE, rule TEXT NOT NULL,
      refreshed INTEGER);
    CREATE TABLE track_neighbors (track_path TEXT NOT NULL,
      neighbor_path TEXT NOT NULL, weight REAL NOT NULL, edge_kind TEXT NOT NULL,
      PRIMARY KEY (track_path, neighbor_path, edge_kind));
    CREATE TABLE track_partitions (track_path TEXT, mood TEXT, islet_id INTEGER,
      PRIMARY KEY (track_path, mood));
    CREATE TABLE artist_aliases (alias TEXT PRIMARY KEY COLLATE NOCASE,
      canonical TEXT NOT NULL COLLATE NOCASE, enrichment TEXT,
      created_at REAL NOT NULL);
    CREATE TABLE artist_enrichment (artist_name TEXT PRIMARY KEY, mbid TEXT);
    -- Flet's own trigger on tracks: it must not survive the tables it watches.
    CREATE TRIGGER trg_tracks_insert_counts AFTER INSERT ON tracks BEGIN
      UPDATE albums SET track_count = track_count + 1 WHERE id = NEW.album_id;
    END;
  ''');
  db.execute(
    "INSERT INTO artists (id, name) VALUES (1, 'Aphex Twin'), (2, 'Unknown Artist'), (3, 'Beyoncé')",
  );
  db.execute(
    "INSERT INTO albums (id, artist_id, title, year, genre, genre_bucket) VALUES "
    "(1, 1, 'Drukqs', '2001', 'Electronic', 'electronic'), "
    "(2, 2, 'Unknown Album', NULL, NULL, NULL), (3, 3, 'I Am…', '2008', 'Pop', 'pop')",
  );
  db.execute('''INSERT INTO tracks
    (album_id, title, track_num, duration, path, format, added_date, bitrate, artist_tag)
    VALUES
    (1, 'Jynweythek', 1, 141.0, '/m/drukqs/01.flac', 'flac', 1000, 900, 'AFX'),
    (1, 'Vordhosbn', 2, 271.0, '/m/drukqs/02.flac', 'flac', 1000, 950, NULL),
    (2, 'voice memo', NULL, 30.0, '/m/memo.m4a', 'm4a', 2000, 0, NULL),
    (3, 'Halo', 3, 261.0, '/m/halo.m4a', 'm4a', 3000, 256, 'Beyonce')''');
  db.execute('''INSERT INTO playback_history VALUES
    ('/m/drukqs/01.flac', 100, 'completed', NULL, 141),
    ('/m/drukqs/01.flac', 200, 'skipped_early', NULL, 5),
    ('/m/halo.m4a', 300, 'completed', '/m/drukqs/02.flac', 200),
    ('/m/halo.m4a', 400, 'completed', NULL, 200),
    ('/m/halo.m4a', 500, 'played', NULL, NULL),
    ('/m/deleted.mp3', 50, 'completed', NULL, 200),
    ('/m/deleted.mp3', 60, 'skipped_early', NULL, 3)''');
  final blob = Uint8List.fromList(List.generate(68 * 4, (i) => i % 251));
  db.execute(
    '''INSERT INTO play_counts (track_path, count, last_played, bpm, energy,
      brightness, pca_coords, timbre, features_version, key_index, cluster_id)
      VALUES ('/m/drukqs/01.flac', 1, 200, 128.5, 0.7, 0.4, ?, ?, 5, 3, 2),
      ('/m/halo.m4a', 2, 500, 95, 0.5, 0.3, ?, ?, 5, 7, 1),
      ('/m/drukqs/02.flac', 0, NULL, 0, 0, 0, NULL, NULL, 0, 0, NULL),
      ('/m/deleted.mp3', 1, 50, 0, 0, 0, NULL, NULL, 0, 0, NULL)''',
    [blob, blob, blob, blob],
  );
  db.execute('''INSERT INTO track_neighbors VALUES
    ('/m/drukqs/01.flac', '/m/halo.m4a', 0.9, 'sound'),
    ('/m/halo.m4a', '/m/drukqs/01.flac', 0.8, 'sound'),
    ('/m/halo.m4a', '/m/gone.mp3', 0.1, 'sound')''');
  db.execute('''INSERT INTO track_partitions VALUES
    ('/m/drukqs/01.flac', 'calm', 4), ('/m/halo.m4a', 'calm', 5)''');
  db.execute(
    "INSERT INTO playlists (id, name, created, color) VALUES (7, 'Mix', 1000, '#f00'), (9, 'Smart', 2000, NULL)",
  );
  db.execute(
    '''INSERT INTO playlist_tracks (playlist_id, track_path, order_index) VALUES
    (7, '/m/halo.m4a', 0), (7, '/m/lost.flac', 1), (7, '/m/drukqs/01.flac', 2),
    (9, '/m/drukqs/02.flac', 0)''',
  );
  db.execute(
    "INSERT INTO playlist_rules VALUES (9, '{\"genre\":\"Electronic\"}', 5)",
  );
  db.execute(
    "INSERT INTO artist_aliases VALUES ('AFX', 'Aphex Twin', '{\"x\":1}', 123.0)",
  );
}

void main() {
  late Directory tmp;
  late Database db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('adopt');
    db = sqlite3.open('${tmp.path}/library.db');
    flet(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  int n(String sql, [List<Object?> args = const []]) =>
      db.select(sql, args).first.values.first as int;
  Set<String> tables() => {
    for (final r in db.select(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    ))
      r['name'] as String,
  };

  AdoptResult adopt({String? backup}) => adoptFletLibrary(
    db,
    name: 'Pixel',
    locationUid: 'pixel',
    backupTo: backup,
  )!;

  test('everything is kept, the Flet tables are gone', () {
    final r = adopt();
    expect(r.songs, 4);
    expect(r.files, 4);
    expect(r.plays, 5); // the deleted file's two plays are kept apart
    expect(r.listens, 3);
    expect(r.playOrphans, 2);
    expect(r.playlists, 2);
    expect(r.entries, 3);
    expect(r.missingEntries, 1);
    expect(r.features, 2);
    expect(r.neighbours, 2);
    expect(r.partitions, 2);
    expect(r.aliases, 1);
    for (final t in [
      'tracks',
      'play_counts',
      'playback_history',
      'playlist_tracks',
      'playlist_rules',
      'track_neighbors',
      'track_partitions',
    ]) {
      expect(tables(), isNot(contains(t)));
      expect(tables(), isNot(contains('legacy_$t')));
    }
    expect(tables(), contains('artist_enrichment')); // a lookup cache: kept
    expect(
      db.select("SELECT 1 FROM sqlite_master WHERE type = 'trigger'"),
      isEmpty,
    );
    expect(schemaVersionOf(db), kSchemaVersion);
    expect(db.select('PRAGMA foreign_key_check'), isEmpty);
    expect(adoptFletLibrary(db, name: 'Pixel'), isNull); // nothing left to do
  });

  test('plays keep their time, event, length and who chose them', () {
    adopt();
    expect(
      [
        for (final r in db.select(
          'SELECT s.title, p.at, p.event, p.seconds, p.source, p.device '
          'FROM plays p JOIN songs s ON s.id = p.song_id ORDER BY p.at',
        ))
          '${r['title']}/${r['at']}/${r['event']}/${r['seconds']}/${r['source']}/${r['device']}',
      ],
      [
        'Jynweythek/100.0/completed/141.0/null/',
        'Jynweythek/200.0/skipped_early/5.0/null/',
        'Halo/300.0/completed/200.0/jarvis/',
        'Halo/400.0/completed/200.0/null/',
        'Halo/500.0/played/null/null/',
      ],
    );
    // Plays of the file that is gone: apart, with what they said.
    expect(
      [
        for (final r in db.select('SELECT * FROM play_orphans ORDER BY at'))
          '${r['path']}/${r['at']}/${r['event']}',
      ],
      ['/m/deleted.mp3/50.0/completed', '/m/deleted.mp3/60.0/skipped_early'],
    );
  });

  test('playlists keep ids, order and rules; a gone track is kept aside', () {
    adopt();
    expect(
      [
        for (final r in db.select(
          'SELECT id, name, color, smart, created FROM playlists ORDER BY id',
        ))
          '${r['id']}/${r['name']}/${r['color']}/${r['smart']}/${r['created']}',
      ],
      ['7/Mix/#f00/null/1000', '9/Smart/null/{"genre":"Electronic"}/2000'],
    );
    expect(
      [
        for (final r in db.select(
          'SELECT s.title FROM playlist_entries e JOIN songs s ON s.id = e.song_id '
          'WHERE e.playlist_id = 7 ORDER BY e.position',
        ))
          r['title'],
      ],
      ['Halo', 'Jynweythek'],
    );
    expect(
      db
          .select('SELECT playlist_id, path, position FROM playlist_missing')
          .single,
      containsPair('path', '/m/lost.flac'),
    );
    // The new playlist rows come with new ids that don't clash.
    db.execute("INSERT INTO playlists (uid, name) VALUES ('x', 'New')");
    expect(n('SELECT MAX(id) FROM playlists'), 10);
  });

  test('a file turning up again takes its playlist rows and plays back', () {
    adopt();
    final cat = Catalogue(db);
    final loc = cat.ensureLocation(uid: 'pixel', kind: 'phone', name: 'Pixel');
    final f = cat.addFile(
      loc,
      '/m/lost.flac',
      tags: {'title': 'Lost', 'artist': 'X'},
      facts: const FileFacts(duration: 100),
    );
    expect(
      db.select('SELECT playlist_id FROM playlist_entries WHERE song_id = ?', [
        f.songId,
      ]).single['playlist_id'],
      7,
    );
    expect(n('SELECT COUNT(*) FROM playlist_missing'), 0);
    cat.addFile(
      loc,
      '/m/deleted.mp3',
      tags: {'title': 'Back', 'artist': 'Y'},
      facts: const FileFacts(duration: 200),
    );
    expect(n('SELECT COUNT(*) FROM play_orphans'), 0);
    expect(
      n(
        "SELECT COUNT(*) FROM plays p JOIN songs s ON s.id = p.song_id WHERE s.title = 'Back'",
      ),
      2,
    );
  });

  test('analysis, coordinates, neighbours and partitions follow the songs', () {
    adopt();
    final f = db.select(
      'SELECT s.title, f.version, f.bpm, f.key_index, length(f.timbre) AS t '
      'FROM song_features f JOIN songs s ON s.id = f.song_id ORDER BY s.title',
    );
    expect(
      [
        for (final r in f)
          '${r['title']}/${r['version']}/${r['bpm']}/${r['key_index']}/${r['t']}',
      ],
      ['Halo/5/95.0/7/272', 'Jynweythek/5/128.5/3/272'],
    );
    expect(
      db
          .select('SELECT cluster_id FROM song_pca ORDER BY cluster_id')
          .map((r) => r['cluster_id']),
      [1, 2],
    );
    expect(
      n(
        "SELECT COUNT(*) FROM song_neighbors k JOIN songs a ON a.id = k.song_id "
        "JOIN songs b ON b.id = k.neighbor_id WHERE a.title = 'Halo' AND b.title = 'Jynweythek'",
      ),
      1,
    );
    expect(n('SELECT COUNT(*) FROM song_partitions'), 2);
  });

  test('artists: the alias folds AFX into Aphex Twin; buckets are kept', () {
    adopt();
    expect(
      [
        for (final r in db.select(
          'SELECT s.title, ar.name FROM song_artists sa '
          'JOIN songs s ON s.id = sa.song_id JOIN artists ar ON ar.id = sa.artist_id '
          'ORDER BY s.title',
        ))
          '${r['title']}/${r['name']}',
      ],
      [
        'Halo/Beyoncé',
        'Jynweythek/Aphex Twin',
        'Vordhosbn/Aphex Twin',
        'voice memo/Unknown Artist',
      ],
    );
    expect(
      db.select("SELECT alias, enrichment, created FROM artist_aliases").single,
      containsPair('enrichment', '{"x":1}'),
    );
    expect(
      [
        for (final r in db.select(
          'SELECT title, genre_bucket, year, genre FROM albums ORDER BY title',
        ))
          '${r['title']}/${r['genre_bucket']}/${r['year']}/${r['genre']}',
      ],
      [
        'Drukqs/electronic/2001/Electronic',
        'I Am…/pop/2008/Pop',
        'Unknown Album/null/null/null',
      ],
    );
    // The song keeps its file's own artist text.
    expect(
      db
          .select("SELECT artist FROM songs WHERE title = 'Jynweythek'")
          .single['artist'],
      'AFX',
    );
  });

  test('a copy is made first, and never over another', () {
    final copy = '${tmp.path}/library.db.before-4.5';
    final r = adopt(backup: copy);
    expect(r.backup, copy);
    final old = sqlite3.open(copy);
    expect(
      old.select('SELECT COUNT(*) AS n FROM tracks').first['n'],
      4,
      reason: 'the copy is the Flet library',
    );
    old.close();
    // A library adopted twice (a restore, say) doesn't overwrite it.
    final other = sqlite3.open('${tmp.path}/second.db');
    flet(other);
    other.execute("DELETE FROM tracks WHERE path = '/m/memo.m4a'");
    adoptFletLibrary(
      other,
      name: 'Pixel',
      locationUid: 'pixel',
      backupTo: copy,
    );
    other.close();
    final still = sqlite3.open(copy);
    expect(still.select('SELECT COUNT(*) AS n FROM tracks').first['n'], 4);
    still.close();
  });

  test('a playlist row of a playlist that is gone is left behind', () {
    db.execute("PRAGMA foreign_keys = OFF");
    db.execute(
      "INSERT INTO playlist_tracks (playlist_id, track_path, order_index) VALUES (99, '/m/halo.m4a', 0)",
    );
    final r = adopt();
    expect(r.playlists, 2);
    expect(r.entries + r.missingEntries, 4);
    expect(
      n('SELECT COUNT(*) FROM playlist_entries WHERE playlist_id = 99'),
      0,
    );
  });

  test('anything that does not fit undoes everything', () {
    // A track of an album that isn't there: it can't be carried.
    db.execute("PRAGMA foreign_keys = OFF");
    db.execute(
      "INSERT INTO tracks (album_id, title, path) VALUES (99, 'Lost', '/m/lost-album.flac')",
    );
    expect(() => adopt(), throwsA(anything));
    expect(tables(), contains('tracks'));
    expect(tables(), contains('playlist_tracks'));
    expect(tables(), isNot(contains('legacy_tracks')));
    expect(tables(), isNot(contains('song_features')));
    expect(n('SELECT COUNT(*) FROM tracks'), 5);
    expect(n('SELECT COUNT(*) FROM playback_history'), 7);
    expect(
      n(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = 'trg_tracks_insert_counts'",
      ),
      1,
      reason: 'the triggers are back',
    );
    // Fix it, and it goes through.
    db.execute("DELETE FROM tracks WHERE path = '/m/lost-album.flac'");
    expect(adopt().songs, 4);
  });

  test('a library with nothing from Flet has nothing to adopt', () {
    final d = sqlite3.openInMemory();
    expect(adoptFletLibrary(d, name: 'Mac'), isNull);
    Catalogue(d);
    expect(adoptFletLibrary(d, name: 'Mac'), isNull);
    d.close();
  });

  test('an older library without the analysis columns adopts too', () {
    final d = sqlite3.openInMemory();
    d.execute('''
      CREATE TABLE artists (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL);
      CREATE TABLE albums (id INTEGER PRIMARY KEY AUTOINCREMENT, artist_id INTEGER NOT NULL,
        title TEXT NOT NULL, year TEXT, genre TEXT);
      CREATE TABLE tracks (id INTEGER PRIMARY KEY AUTOINCREMENT, album_id INTEGER NOT NULL,
        title TEXT, track_num INTEGER, duration REAL, path TEXT UNIQUE NOT NULL,
        format TEXT, added_date REAL, bitrate INTEGER, artist_tag TEXT);
      INSERT INTO artists VALUES (1, 'A');
      INSERT INTO albums VALUES (1, 1, 'B', NULL, NULL);
      INSERT INTO tracks (album_id, title, duration, path, format) VALUES (1, 'T', 10, '/a', 'mp3');
    ''');
    final r = adoptFletLibrary(d, name: 'Pixel')!;
    expect(r.songs, 1);
    expect(r.features, 0);
    d.close();
  });
}
