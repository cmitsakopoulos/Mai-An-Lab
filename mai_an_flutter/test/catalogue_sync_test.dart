// The 4.0 catalogue riding on the phone's library: the upgrade from 3.x,
// the scanner, the first read of imported files, deletes and Mac edits.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/data/library_schema.dart';
import 'package:mai_an_lab/data/play_ledger.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/scan/library_scanner.dart';
import 'package:mai_an_lab/sync/catalogue_rpc.dart';
import 'package:mai_an_lab/sync/companion_library.dart';
import 'package:mai_an_lab/sources/metadata_objects.dart';
import 'package:mai_an_lab/sources/tagger.dart';
import 'package:mai_an_core/catalogue.dart' show Catalogue;
import 'package:mai_an_core/tinytag.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late String root, dbPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('catalogue_sync');
    root = '${dir.path}/Music';
    Directory(root).createSync();
    dbPath = '${dir.path}/library.db';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  /// A real FLAC at [name] with a track artist and an album artist apart.
  Future<String> flac(
    String name, {
    required String title,
    String album = 'Selmasongs',
    String genre = 'Soundtrack',
  }) async {
    final p = '$root/$name';
    File(p).parent.createSync(recursive: true);
    File('../mai_an_core/test/fixtures/tagged.flac').copySync(p);
    await tagFile(
      p,
      TrackMetadata(
        id: p,
        title: title,
        artist: 'Björk feat. Thom Yorke',
        album: AlbumMetadata(
          id: 'a',
          album: album,
          artist: 'Björk',
          year: '2000',
          tracktotal: 7,
          disctotal: 1,
          genres: [genre],
        ),
        tracknumber: 3,
        discnumber: 1,
        composer: 'Björk',
      ),
    );
    return p;
  }

  List<Map<String, Object?>> rows(String sql, [List<Object?> args = const []]) {
    final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
    try {
      return [
        for (final r in db.select(sql, args)) {...r},
      ];
    } finally {
      db.close();
    }
  }

  Future<LibraryRepository> open() =>
      LibraryRepository.open(dbPath, writable: true);

  Future<void> scan(LibraryRepository repo) =>
      LibraryScanner(targetFolder: root, repo: repo).run();

  test('a scan makes songs with every tag, a delete drops the file', () async {
    final p = await flac('03.flac', title: "I've Seen It All");
    final repo = await open();
    await scan(repo);
    final s = rows(
      'SELECT s.*, f.codec, f.size, f.written_rev, f.origin FROM songs s '
      'JOIN files f ON f.song_id = s.id WHERE f.path = ?',
      [p],
    ).single;
    expect(s['title'], "I've Seen It All");
    expect(s['artist'], 'Björk feat. Thom Yorke');
    expect(s['album_artist'], 'Björk');
    expect(s['composer'], 'Björk');
    expect(s['disc_no'], 1);
    expect(s['codec'], 'FLAC');
    expect(s['size'], File(p).lengthSync());
    expect(s['written_rev'], 1);
    expect(s['origin'], isNull);
    // The 3.x table still folds the artists, as before.
    final t = await repo.debugSelect(
      'SELECT ar.name FROM tracks t JOIN albums al ON al.id = t.album_id '
      'JOIN artists ar ON ar.id = al.artist_id',
    );
    expect(t.single.single, 'Björk');

    File(p).deleteSync();
    await scan(repo);
    await repo.close();
    expect(rows('SELECT * FROM files'), isEmpty);
    expect(rows('SELECT * FROM songs'), hasLength(1));
    expect(rows('SELECT kind, name FROM locations').single, {
      'kind': 'phone',
      'name': 'This phone',
    });
  });

  test('a stale file is rewritten from its song after a scan', () async {
    final p = await flac('03.flac', title: "I've Seen It All");
    var repo = await open();
    await scan(repo);
    await repo.close();
    // An edit that didn't write the file (as a merge or a turned-down
    // proposal leaves it).
    final db = sqlite3.open(dbPath);
    final id = db.select('SELECT id FROM songs').single['id'] as int;
    Catalogue(db).editSong(id, {'genre': 'Art pop'}, author: 'test');
    db.close();
    expect(TinyTag.get(p).genre, 'Soundtrack');

    repo = await open();
    await scan(repo);
    await repo.close();
    expect(TinyTag.get(p).genre, 'Art pop');
    expect(TinyTag.get(p).composer, 'Björk', reason: 'the rest stays');
    final f = rows(
      'SELECT f.written_rev, s.meta_rev, f.size FROM files f '
      'JOIN songs s ON s.id = f.song_id',
    ).single;
    expect(f['written_rev'], f['meta_rev']);
    expect(f['size'], File(p).lengthSync());
  });

  test('the phone\'s review list, settled from the Mac', () async {
    await flac('a/03.flac', title: 'Scatterheart');
    await flac('b/03.flac', title: 'Scatterheart', album: 'Dancer in the Dark');
    final repo = await open();
    var scans = 0;
    final rpc = RemoteCatalogueService(
      repository: () => repo,
      afterChange: () => scans++,
    );
    await scan(repo);
    final third = await flac('a/zz.flac', title: 'Scatterheart', genre: 'Pop');
    await scan(repo);
    var box = await rpc.inbox();
    final reviews = box['reviews']! as List;
    expect(reviews, hasLength(1));
    final props = (box['proposals']! as List).cast<Map<String, Object?>>();
    final pop = props.singleWhere((p) => p['value'] == 'Pop');
    expect(pop['phone_path'], third, reason: 'the file that said it');
    expect(pop['phone_field'], 'genre');

    // Keep the song's genre: the file is rewritten by the next scan.
    expect(
      await rpc.settle({
        'ids': [pop['id']],
        'accept': false,
      }),
      {'settled': 1},
    );
    expect(scans, 1);
    await scan(repo);
    expect(TinyTag.get(third).genre, 'Soundtrack');

    // Same song: merged, and the Mac is told to fetch everything again.
    final epoch = (await repo.companionLogState())['epoch'];
    await rpc.review({'id': (reviews.single as Map)['id'], 'same': true});
    expect((await repo.companionLogState())['epoch'], isNot(epoch));
    expect(rows('SELECT DISTINCT song_id FROM files'), hasLength(1));
    box = await rpc.inbox();
    expect(box['reviews'], isEmpty);
    await expectLater(
      rpc.review({'id': (reviews.single as Map)['id'], 'same': true}),
      throwsA(isA<Object>()),
    );
    await repo.close();
  });

  test('a 3.x library is imported at start, backed up, then read once', () async {
    final p = await flac('03.flac', title: 'Scatterheart');
    final mtime = File(p).lastModifiedSync().microsecondsSinceEpoch / 1e6;
    // A 3.x database: the old tables only, as the 3.x app left them.
    final old = sqlite3.open(dbPath);
    migrateLibrary(old);
    old.execute("INSERT INTO artists (id, name) VALUES (1, 'Björk')");
    old.execute(
      "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'Selmasongs')",
    );
    old.execute(
      'INSERT INTO tracks (album_id, title, track_num, duration, path, format, '
      "added_date) VALUES (1, 'Scatterheart', 3, 1.0, ?, 'FLAC', ?)",
      [p, mtime],
    );
    old.execute(
      "INSERT INTO playback_history VALUES (?, 100, 'completed', NULL, 60)",
      [p],
    );
    old.close();

    final repo = await open();
    // Imported: guesses from the old tables, not yet read.
    var s = rows(
      'SELECT s.artist, s.album_artist, f.origin FROM songs s '
      'JOIN files f ON f.song_id = s.id',
    ).single;
    expect(s, {'artist': 'Björk', 'album_artist': null, 'origin': '3x'});
    expect(rows('SELECT seconds FROM plays').single['seconds'], 60);
    expect(File('$dbPath.before-4.5').existsSync(), isTrue);

    // Nothing changed on disk, so the scan reads no file for the old
    // tables, but it reads the imported ones once.
    await scan(repo);
    s = rows(
      'SELECT s.artist, s.album_artist, s.composer, s.meta_rev, f.origin '
      'FROM songs s JOIN files f ON f.song_id = s.id',
    ).single;
    expect(s, {
      'artist': 'Björk feat. Thom Yorke',
      'album_artist': 'Björk',
      'composer': 'Björk',
      'meta_rev': 1,
      'origin': null,
    });
    await repo.close();

    // A second start imports nothing more and doesn't back up again.
    File('$dbPath.before-4.5').deleteSync();
    final again = await open();
    await again.close();
    expect(File('$dbPath.before-4.5').existsSync(), isFalse);
    expect(rows('SELECT * FROM songs'), hasLength(1));
    expect(rows('SELECT * FROM plays'), hasLength(1));
  });

  test(
    'an edit from the Mac lands on the song, the file stays current',
    () async {
      final p = await flac('03.flac', title: 'New World');
      final repo = await open();
      await scan(repo);
      await repo.updateTracksMetadata([
        TrackMetadataPatch(
          path: p,
          title: 'New World (Reprise)',
          artist: 'Björk',
          album: 'Selmasongs',
          songChanges: const {'title': 'New World (Reprise)', 'genre': 'Score'},
          author: 'mac',
        ),
      ], const {});
      await repo.close();
      final s = rows('SELECT * FROM songs').single;
      expect(s['title'], 'New World (Reprise)');
      expect(s['genre'], 'Score');
      expect(s['meta_rev'], 2);
      expect(rows('SELECT written_rev FROM files').single['written_rev'], 2);
      final h = rows('SELECT author, field FROM song_revisions ORDER BY field');
      expect(h, [
        {'author': 'mac', 'field': 'genre'},
        {'author': 'mac', 'field': 'title'},
      ]);
    },
  );

  test('clearing the library index keeps songs and plays', () async {
    await flac('03.flac', title: 'Cvalda');
    final repo = await open();
    await scan(repo);
    await repo.clearLibraryIndex();
    expect(await repo.debugSelect('SELECT * FROM files'), isEmpty);
    expect(await repo.debugSelect('SELECT * FROM songs'), hasLength(1));
    // A rescan reattaches the file to its song.
    await scan(repo);
    expect(await repo.debugSelect('SELECT * FROM songs'), hasLength(1));
    expect(await repo.debugSelect('SELECT * FROM files'), hasLength(1));
    await repo.wipeDatabase();
    expect(await repo.debugSelect('SELECT * FROM songs'), isEmpty);
    await repo.close();
  });

  test('a listen becomes a play of the song, with who chose it', () async {
    final p = await flac('03.flac', title: 'In the Musicals');
    final repo = await open();
    await scan(repo);
    final lines = [
      '{"id": "file://$p", "ms": 120000, "dur": 240000, "end": 500, "src": "autoplay"}',
      '{"id": "file://$p", "ms": 3000, "dur": 240000, "end": 600, "src": "jarvis"}',
      '{"id": "file://$p", "ms": 90000, "dur": 240000, "end": 700}',
    ];
    final entries = parseLedgerLines(lines);
    expect([for (final e in entries) e.source], ['autoplay', 'jarvis', null]);
    await repo.recordListens(entries);
    // A replayed drain changes nothing.
    await repo.recordListens(entries);
    await repo.close();
    final plays = rows(
      'SELECT at, event, seconds, source FROM plays ORDER BY at',
    );
    expect(plays, [
      {'at': 500, 'event': 'completed', 'seconds': 120, 'source': 'autoplay'},
      {'at': 600, 'event': 'skipped_early', 'seconds': 3, 'source': 'jarvis'},
      {'at': 700, 'event': 'completed', 'seconds': 90, 'source': null},
    ]);
    // The next start's import of the history adds nothing.
    final again = await open();
    await again.close();
    expect(rows('SELECT * FROM plays'), hasLength(3));
  });

  test('the link carries songs, their ids and who chose each play', () async {
    final p = await flac('03.flac', title: 'Cvalda');
    final repo = await open();
    await scan(repo);
    await repo.recordListens(
      parseLedgerLines([
        '{"id": "file://$p", "ms": 120000, "dur": 240000, "end": 500, "src": "jarvis"}',
      ]),
    );
    final snap = await repo.read(librarySnapshotWithLogJob);
    final song = (snap['songs'] as List).single as Map;
    expect(song['title'], 'Cvalda');
    expect(song['artist'], 'Björk feat. Thom Yorke');
    expect(song['album_artist'], 'Björk');
    expect(song['composer'], 'Björk');
    expect(song.containsKey('lyrics'), isFalse);
    expect(snap['loc'], rows("SELECT uid FROM locations").single['uid']);
    final track = (snap['tracks'] as List).single as Map;
    expect(track['u'], song['u']);
    final play = (snap['plays'] as List).single as Map;
    expect(play['u'], song['u']);
    expect(play['src'], 'jarvis');

    // An edit resends the song.
    final s = await repo.companionLogState();
    await repo.updateTracksMetadata([
      TrackMetadataPatch(
        path: p,
        title: 'Cvalda',
        artist: 'Björk',
        album: 'Selmasongs',
        songChanges: const {'genre': 'Score'},
        author: 'mac',
      ),
    ], const {});
    final d = await repo.companionDelta(s['epoch'] as String, s['seq'] as int);
    final up = ((d['upserts'] as Map)['songs'] as List).single as Map;
    expect(up['genre'], 'Score');
    expect(up['rev'], 2);
    await repo.close();
  });

  test(
    'the first import starts a new epoch: the Mac resyncs with songs',
    () async {
      final p = await flac('03.flac', title: 'Scatterheart');
      final old = sqlite3.open(dbPath);
      migrateLibrary(old);
      // A log from before 4.5: its epoch, and a key it had logged.
      old.execute(
        'CREATE TABLE companion_meta (key TEXT PRIMARY KEY, value TEXT)',
      );
      old.execute(
        'CREATE TABLE companion_changes (seq INTEGER PRIMARY KEY AUTOINCREMENT, '
        'kind TEXT NOT NULL, key TEXT NOT NULL, UNIQUE (kind, key))',
      );
      old.execute(
        "INSERT INTO companion_meta VALUES ('epoch', 'oldoldoldold0001')",
      );
      old.execute(
        "INSERT INTO companion_changes (kind, key) VALUES ('track', '/x')",
      );
      old.execute("INSERT INTO artists (id, name) VALUES (1, 'Björk')");
      old.execute(
        "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'Selmasongs')",
      );
      old.execute(
        "INSERT INTO tracks (album_id, title, path, format) VALUES (1, 'S', ?, 'FLAC')",
        [p],
      );
      const before = 'oldoldoldold0001';
      old.close();
      final repo = await open();
      final s = await repo.companionLogState();
      expect(s['epoch'], isNot(before));
      expect(rows('SELECT * FROM companion_changes'), isEmpty);
      // From now on the catalogue's changes are logged.
      await scan(repo);
      await repo.close();
      expect(
        rows("SELECT kind FROM companion_changes WHERE kind = 'song'"),
        hasLength(1),
      );
    },
  );

  test('queue rows say who chose them', () {
    final t = Track(
      id: 1,
      path: '/a.flac',
      title: 'a',
      artist: 'b',
      album: 'c',
      duration: 1,
      format: 'FLAC',
    );
    expect(QueueEntry.fromTrack(t).source, 'you');
    final pl = QueueEntry.fromTrack(t, source: 'playlist');
    expect(pl.source, 'playlist');
    // Queued by hand: the listener's pick.
    expect(pl.asQueued().source, 'you');
    expect(QueueEntry({'path': '/a', kAutoplay: true}).source, 'autoplay');
  });
}
