// 4.5 A3: the Flet names over schema 2 answer what the Flet tables did.
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/adopt.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_lab/data/browse_queries.dart';
import 'package:mai_an_lab/data/landing_queries.dart' show libraryCountsJob;
import 'package:mai_an_lab/data/library_compat.dart';
import 'package:mai_an_lab/data/library_schema.dart';
import 'package:mai_an_lab/data/metadata_queries.dart' show moveArtistFacts;
import 'package:mai_an_lab/sync/companion_library.dart' show libraryStatsJob;
import 'package:sqlite3/sqlite3.dart';

/// What the app's readers ask of the library, as rows, in a fixed order.
const _reads = <String, String>{
  'tracks':
      // (`tracks.bpm` was never filled: the view shows the analysis.)
      'SELECT t.path, t.title, t.track_num, t.duration, t.format, t.added_date, '
      't.bitrate FROM tracks t ORDER BY t.path',
  'track join':
      'SELECT t.path, al.title AS album, ar.name AS artist, al.year, al.genre '
      'FROM tracks t JOIN albums al ON al.id = t.album_id '
      'JOIN artists ar ON ar.id = al.artist_id ORDER BY t.path',
  'counts':
      'SELECT ar.name, al.title, al.track_count, ar.track_count AS artist_tracks, '
      'ar.album_count FROM albums al JOIN artists ar ON ar.id = al.artist_id '
      'ORDER BY ar.name, al.title',
  'play counts':
      'SELECT track_path, count, last_played, features_version, bpm, key_index, '
      'pca_coords IS NOT NULL AS pca FROM play_counts '
      'WHERE count > 0 OR features_version > 0 ORDER BY track_path',
  'history':
      'SELECT track_path, played_at, event FROM playback_history '
      'ORDER BY played_at, track_path',
  'playlists':
      'SELECT playlist_id, track_path, order_index FROM playlist_tracks '
      'ORDER BY playlist_id, order_index',
  'neighbours':
      'SELECT track_path, neighbor_path, weight, edge_kind FROM track_neighbors '
      'ORDER BY track_path, neighbor_path',
  'partitions':
      'SELECT track_path, mood, islet_id FROM track_partitions ORDER BY track_path',
  'search title':
      'SELECT t.path FROM fts_search f JOIN tracks t ON t.id = f.rowid '
      "WHERE fts_search MATCH 'drukqs' ORDER BY t.path",
  'search artist':
      'SELECT t.path FROM fts_search f JOIN tracks t ON t.id = f.rowid '
      "WHERE fts_search MATCH 'beyonce' ORDER BY t.path",
};

List<List<Object?>> _rows(Database db, String sql) => [
  for (final r in db.select(sql)) [...r.values],
];

void _seed(Database db) {
  db.execute('''
    INSERT INTO artists (id, name) VALUES (1, 'Aphex Twin'), (2, 'Unknown Artist'),
      (3, 'Beyoncé'), (4, 'Various Artists');
    INSERT INTO albums (id, artist_id, title, year, genre, genre_bucket) VALUES
      (1, 1, 'Drukqs', '2001', 'Electronic', 'electronic'),
      (2, 2, 'Unknown Album', NULL, NULL, NULL),
      (3, 3, 'I Am…', '2008', 'Pop', 'pop'),
      (4, 4, 'Hits', '1999', 'Rock', 'rock'),
      (5, 1, 'Syro', '2014', 'Electronic', 'electronic');
    INSERT INTO tracks (album_id, title, track_num, duration, path, format,
                        added_date, bitrate, artist_tag) VALUES
      (1, 'Jynweythek', 1, 141.0, '/m/drukqs/01.flac', 'flac', 1000, 900, 'AFX'),
      (1, 'Vordhosbn', 2, 271.0, '/m/drukqs/02.flac', 'flac', 1000, 950, NULL),
      (2, 'voice memo', NULL, 30.0, '/m/memo.m4a', 'm4a', 2000, NULL, NULL),
      (3, 'Halo', 3, 261.0, '/m/halo.m4a', 'm4a', 3000, 256, NULL),
      (4, 'Song A', 1, 200.0, '/m/hits/a.mp3', 'mp3', 4000, 192, NULL),
      (4, 'Song B', 2, 210.0, '/m/hits/b.mp3', 'mp3', 4000, 192, NULL),
      (5, 'minipops', 1, 300.0, '/m/syro/01.flac', 'flac', 5000, 800, NULL);
    INSERT INTO playback_history VALUES
      ('/m/drukqs/01.flac', 100, 'completed', NULL, 141),
      ('/m/drukqs/01.flac', 200, 'skipped_early', NULL, 5),
      ('/m/halo.m4a', 300, 'completed', NULL, 200),
      ('/m/halo.m4a', 400, 'completed', NULL, 200),
      ('/m/gone.mp3', 50, 'completed', NULL, 200);
    INSERT INTO play_counts (track_path, count, last_played, bpm, energy,
        brightness, pca_coords, timbre, features_version, key_index, cluster_id)
      VALUES ('/m/drukqs/01.flac', 1, 100, 128.5, 0.7, 0.4, x'0000803F', x'01', 5, 3, 2),
             ('/m/halo.m4a', 2, 400, 95, 0.5, 0.3, x'0000803F', x'02', 5, 7, 1);
    INSERT INTO track_neighbors VALUES
      ('/m/drukqs/01.flac', '/m/halo.m4a', 0.9, 'sound'),
      ('/m/halo.m4a', '/m/drukqs/01.flac', 0.8, 'sound');
    INSERT INTO track_partitions VALUES
      ('/m/drukqs/01.flac', 'calm', 4), ('/m/halo.m4a', 'calm', 5);
    INSERT INTO playlists (id, name, created, color) VALUES (7, 'Mix', 1000, '#f00');
    INSERT INTO playlist_tracks (playlist_id, track_path, order_index) VALUES
      (7, '/m/halo.m4a', 0), (7, '/m/drukqs/01.flac', 1), (7, '/m/hits/a.mp3', 2);
    INSERT INTO artist_aliases (alias, canonical, created_at)
      VALUES ('AFX', 'Aphex Twin', 1);
  ''');
}

void main() {
  late Database db;
  late Map<String, List<List<Object?>>> before;

  setUp(() {
    db = sqlite3.openInMemory();
    migrateLibrary(db);
    migrateLibrary(db); // the second start, as on a phone: adds cluster_id
    // The 3.x table a smart playlist's rule lived in.
    db.execute('''
      CREATE TABLE IF NOT EXISTS playlist_rules (
        playlist_id INTEGER PRIMARY KEY
                    REFERENCES playlists(id) ON DELETE CASCADE,
        rule        TEXT NOT NULL,
        refreshed   INTEGER
      )''');
    _seed(db);
    recountPlays(db);
    before = {for (final e in _reads.entries) e.key: _rows(db, e.value)};
  });
  tearDown(() => db.close());

  void adopt() {
    adoptFletLibrary(db, name: 'Pixel', locationUid: 'pixel')!;
    moveArtistFacts(db);
    installLibraryCompat(db);
    rebuildLibraryCompat(db);
  }

  for (final name in _reads.keys) {
    test('after the migration, "$name" reads as it did', () {
      adopt();
      final now = _rows(db, _reads[name]!);
      final was = before[name]!;
      // Plays and rows of files that were never here have no track: the
      // Flet table held them anyway; the migration keeps them aside.
      if (name == 'history') {
        expect(now, was.where((r) => r[0] != '/m/gone.mp3').toList());
      } else if (name == 'play counts') {
        expect(now, was);
      } else {
        expect(now, was);
      }
    });
  }

  test(
    'what the Flet reads gave is not empty (the test would prove nothing)',
    () {
      for (final e in before.entries) {
        expect(e.value, isNotEmpty, reason: e.key);
      }
    },
  );

  group('kept in step', () {
    late Catalogue cat;
    late int loc;
    setUp(() {
      adopt();
      cat = Catalogue(db);
      loc = cat.ensureLocation(uid: 'pixel', kind: 'phone', name: 'Pixel');
    });

    List<Object?> counts() => [
      for (final r in db.select(
        'SELECT name, album_count, track_count FROM artists ORDER BY name',
      ))
        '${r['name']}:${r['album_count']}/${r['track_count']}',
      for (final r in db.select(
        'SELECT title, track_count FROM albums ORDER BY title',
      ))
        '${r['title']}:${r['track_count']}',
    ];

    List<Object?> search(String q) => [
      for (final r in db.select(
        'SELECT t.path FROM fts_search f JOIN tracks t ON t.id = f.rowid '
        'WHERE fts_search MATCH ? ORDER BY t.path',
        [q],
      ))
        r['path'],
    ];

    void consistent() {
      final live = counts();
      final index = [
        for (final r in db.select(
          'SELECT rowid, title, album, artist FROM fts_search ORDER BY rowid',
        ))
          [...r.values],
      ];
      rebuildLibraryCompat(db);
      expect(counts(), live, reason: 'counts match a recount');
      expect(
        [
          for (final r in db.select(
            'SELECT rowid, title, album, artist FROM fts_search ORDER BY rowid',
          ))
            [...r.values],
        ],
        index,
        reason: 'the index matches a rebuild',
      );
    }

    test('a new file shows in the library, the counts and the search', () {
      cat.addFile(
        loc,
        '/m/new.flac',
        tags: {'title': 'Fresh', 'artist': 'Aphex Twin', 'album': 'Syro'},
        facts: const FileFacts(codec: 'flac', duration: 100, bitrate: 900),
      );
      expect(search('fresh'), ['/m/new.flac']);
      expect(
        db
            .select("SELECT track_count FROM albums WHERE title = 'Syro'")
            .single['track_count'],
        2,
      );
      expect(
        db
            .select(
              "SELECT track_count, album_count FROM artists WHERE name = 'Aphex Twin'",
            )
            .single
            .values,
        [4, 2],
      );
      consistent();
    });

    test('an album with no song on this phone is not counted as on it', () {
      final stats = libraryStatsJob(db), counts = libraryCountsJob(db);
      // The household's library holds albums of which nothing is here.
      db.execute(
        "INSERT INTO albums (uid, artist_id, title, fold) "
        "SELECT 'elsewhere', artist_id, 'Elsewhere', 'elsewhere' FROM albums LIMIT 1",
      );
      expect(libraryStatsJob(db)['albums'], stats['albums']);
      expect(libraryCountsJob(db).albums, counts.albums);
      expect(stats['albums'], isNot(0));
    });

    test(
      'an edit of title, artist or album reaches the search and the counts',
      () {
        final song = cat.fileAt(loc, '/m/halo.m4a')!.songId;
        cat.editSong(song, {'title': 'Halo (Live)'}, author: 'phone');
        expect(search('live'), ['/m/halo.m4a']);
        cat.editSong(song, {
          'artist': 'Destiny',
          'album': 'Other',
        }, author: 'phone');
        expect(search('destiny'), ['/m/halo.m4a']);
        expect(search('beyonce'), isEmpty);
        expect(
          db
              .select("SELECT track_count FROM albums WHERE title = 'I Am…'")
              .length,
          0,
          reason: 'an album nothing is in is gone',
        );
        consistent();
      },
    );

    test('renaming an artist or an album reaches the search', () {
      db.execute(
        "UPDATE artists SET name = 'Beyoncé Knowles' WHERE name = 'Beyoncé'",
      );
      expect(search('knowles'), ['/m/halo.m4a']);
      db.execute(
        "UPDATE albums SET title = 'Drukqs Remastered' WHERE title = 'Drukqs'",
      );
      expect(search('remastered'), ['/m/drukqs/01.flac', '/m/drukqs/02.flac']);
      consistent();
    });

    test(
      'removing a file, or a whole song, lowers the counts and the index',
      () {
        cat.removePath(loc, '/m/hits/a.mp3');
        expect(search('song'), ['/m/hits/b.mp3']);
        // The song stays in the library without a file here: it isn't counted.
        expect(
          db
              .select("SELECT track_count FROM albums WHERE title = 'Hits'")
              .single['track_count'],
          1,
        );
        final a = cat.fileAt(loc, '/m/hits/b.mp3')!.songId;
        cat.removeFile(cat.fileAt(loc, '/m/hits/b.mp3')!.fileId);
        expect(
          db
              .select("SELECT track_count FROM albums WHERE title = 'Hits'")
              .single['track_count'],
          0,
        );
        expect(
          db
              .select(
                "SELECT album_count FROM artists WHERE name = 'Various Artists'",
              )
              .single['album_count'],
          0,
        );
        cat.removeSong(a);
        consistent();
      },
    );

    test('a song is on the page of everyone on it', () {
      Object? of(String artist, String what) => db.select(
        'SELECT $what AS v FROM artists WHERE name = ?',
        [artist],
      ).firstOrNull?['v'];
      Map<String, int?> pages(String artist) => {
        for (final a in albumsByArtistJob(artist, null)(db))
          '${a.title}': a.trackCount,
      };
      final had = of('Aphex Twin', 'track_count')! as int;
      for (final (n, title, artist, album) in [
        (1, 'Duet (feat. Cy)', 'Aphex Twin & Bo', 'Bo'),
        (2, 'Alone', 'Bo', 'Bo'),
      ]) {
        db.execute(
          'INSERT INTO songs (uid, title, artist, album_artist, album, created, '
          "updated) VALUES (?, ?, ?, ?, 'Two', 1, 1)",
          ['duo$n', title, artist, album],
        );
        final id = db.lastInsertRowId;
        db.execute(
          'INSERT INTO files (location_id, path, song_id, added) '
          'VALUES (?, ?, ?, 1)',
          [loc, '/m/duo$n.flac', id],
        );
        cat.entities.link(id);
      }
      expect(pages('Aphex Twin')['Two'], 1);
      expect(pages('Bo'), {'Two': 2});
      expect(pages('Cy'), {'Two': 1});
      expect(of('Aphex Twin', 'track_count'), had + 1);
      expect(of('Bo', 'track_count'), 2);
      // A guest has a page, and no row of their own; a joint name neither.
      final rows = [for (final a in allArtistsJob('name')(db)) a.name];
      expect(rows, containsAll(['Aphex Twin', 'Bo']));
      expect(rows, isNot(contains('Cy')));
      expect(rows, isNot(contains('Aphex Twin & Bo')));
      // On somebody else's album only their own songs are meant.
      final under = albumsByArtistJob('Aphex Twin', null)(
        db,
      ).firstWhere((a) => a.title == 'Two');
      final songs = tracksByAlbumJob(under.title, under.artist)(db);
      expect(songs, hasLength(2));
      expect(songs.where(under.has).single.artist, 'Aphex Twin & Bo');
      final live = counts();
      rebuildLibraryCompat(db);
      expect(counts(), live, reason: 'counts match a recount');
      // One act after all: said once, and the pages follow.
      cat.entities.setParts('Aphex Twin & Bo', ['Aphex Twin & Bo']);
      expect(pages('Aphex Twin'), isNot(contains('Two')));
      expect(of('Aphex Twin', 'track_count'), had);
      expect(of('Aphex Twin & Bo', 'track_count'), 1);
    });

    test('a song deleted with its file rows still lowers the counts', () {
      final s = cat.fileAt(loc, '/m/syro/01.flac')!.songId;
      db.execute('DELETE FROM songs WHERE id = ?', [s]); // the files go with it
      expect(search('minipops'), isEmpty);
      consistent();
    });

    test('plays, features and playlists are read through the song', () {
      expect(
        db
            .select(
              "SELECT count FROM play_counts WHERE track_path = '/m/halo.m4a'",
            )
            .single['count'],
        2,
      );
      cat.recordPlay(
        cat.fileAt(loc, '/m/halo.m4a')!.songId,
        at: 999,
        event: 'completed',
        device: 'pixel',
      );
      expect(
        db
            .select(
              "SELECT count, last_played FROM play_counts WHERE track_path = '/m/halo.m4a'",
            )
            .single
            .values,
        [3, 999],
      );
      expect(
        db.select('SELECT COUNT(*) AS n FROM playback_history').single['n'],
        5, // four before (the fifth was a file that is gone), and this one
      );
      // A playlist row is the entry of the song, ordered by position.
      db.execute(
        "INSERT INTO playlist_entries (uid, playlist_id, song_id, position) "
        "VALUES ('x', 7, ?, 1.5)",
        [cat.fileAt(loc, '/m/syro/01.flac')!.songId],
      );
      expect(
        [
          for (final r in db.select(
            'SELECT track_path FROM playlist_tracks WHERE playlist_id = 7 '
            'ORDER BY order_index',
          ))
            r['track_path'],
        ],
        [
          '/m/halo.m4a',
          '/m/syro/01.flac',
          '/m/drukqs/01.flac',
          '/m/hits/a.mp3',
        ],
      );
    });
  });

  test('after another version had the library, it is not current', () {
    adopt();
    installLibraryCompat(db);
    expect(libraryCompatIsCurrent(db), isTrue);
    // An older one puts back its own, and leaves what it does not know.
    db.execute('DROP TRIGGER trg_cx_files_ai');
    db.execute(
      'CREATE TRIGGER trg_cx_files_ai AFTER INSERT ON files '
      'BEGIN SELECT 1; END',
    );
    expect(libraryCompatIsCurrent(db), isFalse);
    installLibraryCompat(db);
    expect(libraryCompatIsCurrent(db), isTrue);
  });

  test('no update goes through every file on the phone', () {
    adopt();
    final slow = <String>{};
    for (final t in db.select(
      "SELECT name, sql FROM sqlite_master WHERE type = 'trigger' "
      "AND (name LIKE 'trg!_cx!_%' ESCAPE '!' "
      "OR name LIKE 'trg!_fx!_%' ESCAPE '!')",
    )) {
      final sql = t['sql'] as String;
      final body = sql.substring(
        sql.indexOf('BEGIN') + 5,
        sql.lastIndexOf('END'),
      );
      for (final s in body.split(';').where((s) => s.trim().isNotEmpty)) {
        final one = s.replaceAll(RegExp(r'\b(NEW|OLD)\.\w+'), '1');
        for (final step in db.select('EXPLAIN QUERY PLAN $one')) {
          final how = step['detail'] as String;
          // By their place alone, or one after the other: all of them.
          if (how.endsWith('(location_id=?)') ||
              RegExp(r'^SCAN (f|f2|s|x)\b').hasMatch(how)) {
            slow.add('${t['name']}: $how');
          }
        }
      }
    }
    expect(slow, isEmpty);
  });

  test('installing twice changes nothing', () {
    adopt();
    final once = {for (final e in _reads.entries) e.key: _rows(db, e.value)};
    installLibraryCompat(db);
    installLibraryCompat(db);
    expect({for (final e in _reads.entries) e.key: _rows(db, e.value)}, once);
  });
}
