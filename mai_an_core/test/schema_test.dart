import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// The 4.0 tables as 4.0 shipped them (no keys, no checks), for upgrade tests.
const _schema1 = '''
  CREATE TABLE catalogue_meta (key TEXT PRIMARY KEY, value TEXT);
  INSERT INTO catalogue_meta VALUES ('schema', '1');
  CREATE TABLE locations (
    id INTEGER PRIMARY KEY AUTOINCREMENT, uid TEXT UNIQUE NOT NULL,
    kind TEXT NOT NULL, name TEXT NOT NULL, root TEXT, volume TEXT,
    is_master INTEGER NOT NULL DEFAULT 0, online INTEGER NOT NULL DEFAULT 1,
    last_seen REAL, write_tags INTEGER NOT NULL DEFAULT 1);
  CREATE TABLE songs (
    id INTEGER PRIMARY KEY AUTOINCREMENT, uid TEXT UNIQUE NOT NULL, title TEXT,
    artist TEXT, album_artist TEXT, album TEXT, track_no INTEGER, disc_no INTEGER,
    year TEXT, genre TEXT, composer TEXT, isrc TEXT, lyrics TEXT, artwork TEXT,
    mb_recording TEXT, duration REAL, match_key TEXT,
    meta_rev INTEGER NOT NULL DEFAULT 1, owner TEXT,
    created REAL NOT NULL, updated REAL NOT NULL);
  CREATE TABLE files (
    id INTEGER PRIMARY KEY AUTOINCREMENT, song_id INTEGER NOT NULL REFERENCES songs(id),
    location_id INTEGER NOT NULL REFERENCES locations(id), path TEXT NOT NULL,
    codec TEXT, bitrate INTEGER, sample_rate INTEGER, bit_depth INTEGER,
    channels INTEGER, size INTEGER, mtime REAL, duration REAL, fingerprint TEXT,
    written_rev INTEGER NOT NULL DEFAULT 0, origin TEXT, added REAL NOT NULL,
    UNIQUE (location_id, path));
  CREATE TABLE song_revisions (
    id INTEGER PRIMARY KEY AUTOINCREMENT, song_id INTEGER NOT NULL, rev INTEGER NOT NULL,
    at REAL NOT NULL, author TEXT NOT NULL, field TEXT NOT NULL, before TEXT, after TEXT);
  CREATE TABLE proposals (
    id INTEGER PRIMARY KEY AUTOINCREMENT, song_id INTEGER NOT NULL, file_id INTEGER,
    at REAL NOT NULL, source TEXT NOT NULL, field TEXT NOT NULL, value TEXT,
    state TEXT NOT NULL DEFAULT 'open');
  CREATE TABLE match_review (
    id INTEGER PRIMARY KEY AUTOINCREMENT, file_id INTEGER NOT NULL,
    song_id INTEGER NOT NULL, at REAL NOT NULL, reason TEXT NOT NULL,
    state TEXT NOT NULL DEFAULT 'open');
  CREATE TABLE plays (
    id INTEGER PRIMARY KEY AUTOINCREMENT, song_id INTEGER NOT NULL, at REAL NOT NULL,
    event TEXT NOT NULL, seconds REAL, source TEXT, device TEXT,
    UNIQUE (song_id, at, event));
''';

void main() {
  late Database db;
  late Catalogue cat;
  late int loc;

  setUp(() {
    db = sqlite3.openInMemory();
    cat = Catalogue(db, random: Random(1));
    loc = cat.ensureLocation(uid: 'p1', kind: 'phone', name: 'Pixel');
  });
  tearDown(() => db.close());

  int song(Map<String, Object?> tags, [String? path]) => cat
      .addFile(
        loc,
        path ?? '/m/${tags['title']}.flac',
        tags: tags,
        facts: const FileFacts(duration: 200),
      )
      .songId;

  Map<String, Object?> row(String sql, [List<Object?> args = const []]) => {
    ...db.select(sql, args).first,
  };

  int count(String table) =>
      db.select('SELECT COUNT(*) AS n FROM $table').first['n'] as int;

  test('a new catalogue is at schema 2 with every key in place', () {
    expect(cat.normalised, isTrue);
    expect(schemaVersionOf(db), kSchemaVersion);
    expect(db.select('PRAGMA foreign_keys').first.values.first, 1);
    expect(db.select('PRAGMA foreign_key_check'), isEmpty);
    for (final t in [
      'artists',
      'artist_aliases',
      'albums',
      'song_artists',
      'artwork',
      'song_features',
      'playlists',
      'playlist_entries',
    ]) {
      expect(
        db.select(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
          [t],
        ),
        isNotEmpty,
        reason: t,
      );
    }
    // Opening it again changes nothing.
    Catalogue.ensureSchema(db);
    Catalogue(db);
    expect(schemaVersionOf(db), kSchemaVersion);
  });

  group('linking', () {
    test('a song is under its album and artist; placeholders fill gaps', () {
      final a = song({'title': 'Halo', 'artist': 'Beyoncé', 'album': 'I Am'});
      final b = song({'title': 'Untitled'});
      final s = row('SELECT * FROM songs WHERE id = ?', [a]);
      final al = row('SELECT * FROM albums WHERE id = ?', [s['album_id']]);
      expect(al['title'], 'I Am');
      expect(
        row('SELECT name FROM artists WHERE id = ?', [al['artist_id']])['name'],
        'Beyoncé',
      );
      expect(
        row('SELECT artist_id FROM song_artists WHERE song_id = ?', [
          a,
        ])['artist_id'],
        al['artist_id'],
      );
      final u = row('SELECT * FROM songs WHERE id = ?', [b]);
      final ual = row('SELECT * FROM albums WHERE id = ?', [u['album_id']]);
      expect(ual['title'], Entities.unknownAlbum);
      expect(
        row('SELECT name FROM artists WHERE id = ?', [
          ual['artist_id'],
        ])['name'],
        Entities.unknownArtist,
      );
    });

    test(
      'case and spacing make one artist; accents and punctuation do not',
      () {
        song({'title': 'a', 'artist': 'Björk'});
        song({'title': 'b', 'artist': 'BJÖRK'});
        song({'title': 'c', 'artist': ' björk  '});
        song({'title': 'd', 'artist': 'AC/DC'});
        song({'title': 'e', 'artist': 'AC DC'});
        song({'title': 'f', 'artist': 'Bjork'});
        final names = [
          for (final r in db.select('SELECT name FROM artists ORDER BY id'))
            r['name'],
        ];
        expect(names, ['Björk', 'AC/DC', 'AC DC', 'Bjork']);
      },
    );

    test('ids come from the names, so another device makes the same ones', () {
      final other = Catalogue(sqlite3.openInMemory(), random: Random(99));
      final l2 = other.ensureLocation(uid: 'm', kind: 'folder', name: 'Music');
      other.addFile(
        l2,
        '/x/1.flac',
        tags: {'title': 't', 'artist': 'RADIOHEAD', 'album': 'ok computer'},
      );
      song({'title': 't', 'artist': 'Radiohead', 'album': 'OK Computer'});
      Map<String, Object?> ids(Database d) => {
        'artist': d.select('SELECT uid FROM artists').first['uid'],
        'album': d.select('SELECT uid FROM albums').first['uid'],
      };
      expect(ids(other.db), ids(db));
      other.db.close();
    });

    test('a compilation: the album is its album artist\'s, songs keep theirs', () {
      final a = song({
        'title': 'One',
        'artist': 'X',
        'album_artist': 'Various Artists',
        'album': 'Hits',
      });
      final b = song({
        'title': 'Two',
        'artist': 'Y',
        'album_artist': 'Various Artists',
        'album': 'Hits',
      });
      expect(count('albums'), 1);
      expect(
        row('SELECT album_id FROM songs WHERE id = ?', [a])['album_id'],
        row('SELECT album_id FROM songs WHERE id = ?', [b])['album_id'],
      );
      final main = db.select(
        'SELECT ar.name FROM song_artists sa JOIN artists ar ON ar.id = sa.artist_id '
        "WHERE sa.role = 'main' ORDER BY sa.song_id",
      );
      expect([for (final r in main) r['name']], ['X', 'Y']);
      expect(
        row(
          'SELECT ar.name FROM albums al JOIN artists ar ON ar.id = al.artist_id',
        )['name'],
        'Various Artists',
      );
    });

    test('an edit moves the song, and what it leaves empty goes', () {
      final a = song({'title': 'A', 'artist': 'Old', 'album': 'First'});
      song({'title': 'B', 'artist': 'Keep', 'album': 'Other'});
      cat.editSong(a, {'artist': 'New', 'album': 'Second'}, author: 'phone');
      expect(count('albums'), 2);
      final names = [
        for (final r in db.select('SELECT name FROM artists ORDER BY name'))
          r['name'],
      ];
      expect(names, ['Keep', 'New']);
      expect(
        row(
          'SELECT al.title FROM songs s JOIN albums al ON al.id = s.album_id '
          'WHERE s.id = ?',
          [a],
        )['title'],
        'Second',
      );
    });

    test('an album shows the year and genre most of its songs say', () {
      song({
        'title': '1',
        'artist': 'A',
        'album': 'L',
        'year': '1999',
        'genre': 'Rock',
      });
      song({
        'title': '2',
        'artist': 'A',
        'album': 'L',
        'year': '2001',
        'genre': 'Rock',
      });
      final c = song({
        'title': '3',
        'artist': 'A',
        'album': 'L',
        'year': '2001',
      });
      var al = row('SELECT year, genre FROM albums');
      expect(al['year'], '2001');
      expect(al['genre'], 'Rock');
      cat.editSong(c, {'year': '1999'}, author: 'phone');
      al = row('SELECT year FROM albums');
      expect(al['year'], '1999'); // 2 to 1; was 2001 with 2 to 1
    });

    test('removing a song removes what only it held; facts keep an artist', () {
      final a = song({'title': 'A', 'artist': 'Solo', 'album': 'Only'});
      final b = song({'title': 'B', 'artist': 'Known', 'album': 'Gone'});
      db.execute("UPDATE artists SET mbid = 'x' WHERE name = 'Known'");
      cat.removeFile(cat.fileAt(loc, '/m/A.flac')!.fileId);
      cat.removeSong(a);
      cat.removeFile(cat.fileAt(loc, '/m/B.flac')!.fileId);
      cat.removeSong(b);
      expect(count('albums'), 0);
      expect(
        [for (final r in db.select('SELECT name FROM artists')) r['name']],
        ['Known'],
      );
      expect(count('song_artists'), 0);
    });

    test('an alias folds an artist into the one it stands for', () {
      final a = song({
        'title': 'A',
        'artist': 'The Beatles',
        'album': 'Abbey Road',
      });
      final b = song({
        'title': 'B',
        'artist': 'Beatles',
        'album': 'Abbey Road',
      });
      expect(count('artists'), 2);
      expect(count('albums'), 2);
      cat.entities.setAlias('Beatles', 'The Beatles');
      expect(count('artists'), 1);
      expect(count('albums'), 1);
      expect(
        row('SELECT album_id FROM songs WHERE id = ?', [a])['album_id'],
        row('SELECT album_id FROM songs WHERE id = ?', [b])['album_id'],
      );
      // The song's own tag text is untouched: what the file says stays.
      expect(
        row('SELECT artist FROM songs WHERE id = ?', [b])['artist'],
        'Beatles',
      );
      // A new song under the alias lands on the canonical artist.
      song({'title': 'C', 'artist': 'beatles', 'album': 'Abbey Road'});
      expect(count('artists'), 1);
      // Undone, songs go back to their own names.
      cat.entities.removeAlias('Beatles');
      expect(count('artists'), 2);
      expect(count('albums'), 2);
    });

    test('an album an alias brings along can be given back', () {
      song({'title': 'A', 'artist': 'The Beatles', 'album': 'Abbey Road'});
      song({'title': 'B', 'artist': 'Beatles', 'album': 'Revolver'});
      cat.entities.setAlias('Beatles', 'The Beatles');
      expect(count('artists'), 1);
      expect(count('albums'), 2);
      // Revolver moved to the artist the alias stands for, and has its id.
      expect(
        row("SELECT uid FROM albums WHERE title = 'Revolver'")['uid'],
        Entities.albumUid('the beatles', 'revolver'),
      );
      cat.entities.removeAlias('Beatles');
      expect(count('artists'), 2);
      expect(
        row("SELECT uid FROM albums WHERE title = 'Revolver'")['uid'],
        Entities.albumUid('beatles', 'revolver'),
      );
    });
  });

  group('keys and checks', () {
    test('a play of a song that isn\'t there is refused', () {
      expect(
        () => db.execute(
          "INSERT INTO plays (song_id, at, event) VALUES (999, 1, 'completed')",
        ),
        throwsA(isA<SqliteException>()),
      );
    });

    test('events, roles, kinds and states are closed sets', () {
      final a = song({'title': 'A', 'artist': 'X'});
      // recordPlay ignores what it can't keep, as it does a repeat.
      cat.recordPlay(a, at: 1, event: 'liked');
      expect(count('plays'), 0);
      expect(
        () => db.execute(
          "INSERT INTO plays (song_id, at, event) VALUES ($a, 1, 'liked')",
        ),
        throwsA(isA<SqliteException>()),
      );
      expect(
        () => db.execute(
          "INSERT INTO song_artists (song_id, artist_id, role) "
          "VALUES ($a, 1, 'drummer')",
        ),
        throwsA(isA<SqliteException>()),
      );
      expect(
        () => cat.ensureLocation(uid: 'z', kind: 'cloud', name: 'Z'),
        throwsA(isA<SqliteException>()),
      );
      expect(
        () => db.execute(
          "INSERT INTO proposals (song_id, at, source, field, state) "
          "VALUES ($a, 1, 's', 'title', 'maybe')",
        ),
        throwsA(isA<SqliteException>()),
      );
    });

    test('a song takes its files, plays, history and analysis with it', () {
      final a = song({'title': 'A', 'artist': 'X'});
      cat.recordPlay(a, at: 5, event: 'completed', device: 'p1');
      cat.editSong(a, {'genre': 'Jazz'}, author: 'phone');
      db.execute(
        'INSERT INTO song_features (song_id, version, bpm) VALUES (?, 5, 120)',
        [a],
      );
      db.execute("INSERT INTO playlists (uid, name) VALUES ('pl', 'Mix')");
      db.execute(
        "INSERT INTO playlist_entries (uid, playlist_id, song_id, position) "
        "VALUES ('e1', 1, ?, 1.0)",
        [a],
      );
      db.execute('DELETE FROM songs WHERE id = ?', [a]);
      for (final t in [
        'files',
        'plays',
        'song_revisions',
        'song_features',
        'playlist_entries',
        'song_artists',
      ]) {
        expect(count(t), 0, reason: t);
      }
      expect(count('playlists'), 1); // the playlist stays
    });

    test('two devices can each hear a song at the same second', () {
      final a = song({'title': 'A', 'artist': 'X'});
      cat.recordPlay(a, at: 5, event: 'completed', device: 'phone');
      cat.recordPlay(a, at: 5, event: 'completed', device: 'mac');
      cat.recordPlay(a, at: 5, event: 'completed', device: 'mac'); // a repeat
      expect(count('plays'), 2);
    });

    test('playlists are not unique by name', () {
      db.execute("INSERT INTO playlists (uid, name) VALUES ('a', 'Running')");
      db.execute("INSERT INTO playlists (uid, name) VALUES ('b', 'running')");
      expect(count('playlists'), 2);
    });
  });

  group('upgrading a 4.0 database', () {
    late Database old;
    setUp(() {
      old = sqlite3.openInMemory();
      old.execute(_schema1);
      old.execute(
        "INSERT INTO locations (uid, kind, name, is_master) VALUES ('p1', 'phone', 'Pixel', 1)",
      );
      for (final (i, a, al) in [
        (1, 'Beyoncé', 'I Am'),
        (2, 'BEYONCÉ', 'I AM'),
        (3, null, null),
      ]) {
        old.execute(
          'INSERT INTO songs (uid, title, artist, album, year, meta_rev, created, updated) '
          "VALUES ('u$i', 't$i', ?, ?, '2008', 3, 1, 1)",
          [a, al],
        );
        old.execute(
          "INSERT INTO files (song_id, location_id, path, written_rev, added) VALUES ($i, 1, '/m/$i.flac', 3, 1)",
        );
        old.execute(
          "INSERT INTO song_revisions (song_id, rev, at, author, field, before, after) VALUES ($i, 3, 1, 'phone', 'year', NULL, '2008')",
        );
      }
      old.execute(
        "INSERT INTO plays (song_id, at, event, device) VALUES (1, 10, 'completed', 'p1')",
      );
      old.execute(
        "INSERT INTO plays (song_id, at, event, device) VALUES (1, 11, 'skipped_early', NULL)",
      );
      old.execute(
        "INSERT INTO plays (song_id, at, event, device) VALUES (2, 12, 'strange', 'p1')",
      );
      old.execute(
        "INSERT INTO proposals (song_id, file_id, at, source, field, value, state) VALUES (1, 1, 1, 's', 'genre', 'Pop', 'open')",
      );
      old.execute(
        "INSERT INTO match_review (file_id, song_id, at, reason) VALUES (2, 1, 1, 'maybe')",
      );
    });
    tearDown(() => old.close());

    test('every row keeps its id; songs are linked; checks hold', () {
      final c = Catalogue(old);
      expect(c.normalised, isTrue);
      expect(old.select('PRAGMA foreign_key_check'), isEmpty);
      for (final t in [
        'songs',
        'files',
        'song_revisions',
        'plays',
        'proposals',
        'match_review',
        'locations',
      ]) {
        expect(
          old.select('SELECT COUNT(*) AS n FROM $t').first['n'],
          // 4: the open proposal that filled a blank was settled (5.2.1).
          t == 'song_revisions' ? anyOf(1, 2, 3, 4) : anyOf(1, 2, 3),
          reason: t,
        );
      }
      expect(
        [
          for (final r in old.select('SELECT id, uid FROM songs ORDER BY id'))
            '${r['id']}:${r['uid']}',
        ],
        ['1:u1', '2:u2', '3:u3'],
      );
      // Beyoncé and BEYONCÉ are one artist now; the placeholder is another.
      expect(old.select('SELECT COUNT(*) AS n FROM artists').first['n'], 2);
      expect(old.select('SELECT COUNT(*) AS n FROM albums').first['n'], 2);
      expect(
        old.select('SELECT COUNT(*) AS n FROM songs WHERE album_id IS NULL'),
        [
          {'n': 0},
        ],
      );
      // A play with no device is the empty device; an unknown event is not a
      // listen.
      expect(
        [
          for (final r in old.select(
            'SELECT event, device FROM plays ORDER BY at',
          ))
            '${r['event']}/${r['device']}',
        ],
        ['completed/p1', 'skipped_early/', 'played/p1'],
      );
      // The files are still the song's, with their written revision.
      expect(
        old
            .select('SELECT written_rev FROM files WHERE id = 1')
            .first['written_rev'],
        3,
      );
    });

    test('a second open changes nothing', () {
      Catalogue(old);
      final before = old.select('SELECT COUNT(*) AS n FROM artists').first['n'];
      Catalogue(old);
      expect(
        old.select('SELECT COUNT(*) AS n FROM artists').first['n'],
        before,
      );
      expect(schemaVersionOf(old), kSchemaVersion);
    });

    test('a failure leaves schema 1 as it was', () {
      // A song pointing at a location that isn't there can't keep its file.
      old.execute('PRAGMA foreign_keys = OFF');
      old.execute(
        "INSERT INTO files (song_id, location_id, path, added) VALUES (1, 99, '/x', 1)",
      );
      expect(() => Catalogue(old), throwsA(isA<StateError>()));
      expect(schemaVersionOf(old), 1);
      expect(
        old.select("SELECT 1 FROM sqlite_master WHERE name = 'artists'"),
        isEmpty,
      );
      expect(old.select('SELECT COUNT(*) AS n FROM songs').first['n'], 3);
    });
  });

  group('the phone before its migration', () {
    test('Flet tables in the way keep the database at schema 1', () {
      final flet = sqlite3.openInMemory();
      flet.execute(
        'CREATE TABLE artists (id INTEGER PRIMARY KEY, name TEXT, album_count INTEGER)',
      );
      final c = Catalogue(flet);
      expect(c.normalised, isFalse);
      expect(schemaVersionOf(flet), 1);
      // Songs still work, unlinked.
      final l = c.ensureLocation(uid: 'p', kind: 'phone', name: 'Pixel');
      final s = c
          .addFile(l, '/a.flac', tags: {'title': 'T', 'artist': 'A'})
          .songId;
      expect(c.song(s)!['artist'], 'A');
      expect(flet.select('SELECT COUNT(*) AS n FROM artists').first['n'], 0);
      flet.close();
    });

    test('a transaction in progress defers the upgrade', () {
      final d = sqlite3.openInMemory();
      d.execute(_schema1);
      d.execute('BEGIN');
      Catalogue.ensureSchema(d);
      expect(schemaVersionOf(d), 1);
      d.execute('ROLLBACK');
      Catalogue(d);
      expect(schemaVersionOf(d), kSchemaVersion);
      d.close();
    });
  });
}
