// The Mac companion's change log (COMPANION_V3_PLAN.md, 6b): triggers log
// each changed key, deltas carry the current rows, acks prune, and a wipe
// or restore starts a new epoch.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/companion_log.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;

  // Each file its own song by default: files of one title, artist and length
  // are one song, so the title follows the path.
  ScannedTrack track(
    String path, {
    String? title,
    String artist = 'Artist',
    String album = 'Album',
  }) => ScannedTrack(
    title: title ?? 'T $path',
    artist: artist,
    album: album,
    path: path,
    format: 'flac',
    addedDate: 1,
    duration: 61.4,
  );

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('cclog');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
    );
  });
  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  Future<Map<String, Object?>> state() => repo.companionLogState();
  Future<String> epoch() async => (await state())['epoch'] as String;

  Future<Map<String, Object?>> delta(int from) async =>
      repo.companionDelta(await epoch(), from);

  List<Object?> upserted(Map<String, Object?> d, String kind) =>
      (d['upserts'] as Map)[kind] as List<Object?>;
  List<Object?> deleted(Map<String, Object?> d, String kind) =>
      (d['deletes'] as Map)[kind] as List<Object?>;

  test('a fresh library has an epoch and an empty log', () async {
    final s = await state();
    expect(s['epoch'], isA<String>());
    expect((s['epoch'] as String).length, 16);
    expect(s['seq'], 0);
    final d = await delta(0);
    expect(d['to'], 0);
    expect(d['more'], false);
    expect(upserted(d, 'tracks'), isEmpty);
  });

  test('scanned tracks arrive as rows the Mac takes', () async {
    await repo.insertTracksBatch([
      track('/m/a.flac', title: 'One'),
      track('/m/b.flac', title: 'Two'),
    ], const {});
    final d = await delta(0);
    // Each track, and its 4.0 song.
    expect(d['to'], 4);
    final tracks = upserted(d, 'tracks').cast<Map<String, Object?>>();
    final songs = upserted(d, 'songs').cast<Map<String, Object?>>();
    expect(songs.map((s) => s['title']), unorderedEquals(['One', 'Two']));
    expect(
      {for (final t in tracks) t['t']: t['u']},
      {for (final s in songs) s['title']: s['u']},
    );
    expect(songs.first, containsPair('rev', 1));
    expect(d['loc'], isA<String>());
    expect(
      [
        for (final t in tracks) {...t}..remove('u'),
      ],
      [
        {
          'p': '/m/a.flac',
          't': 'One',
          'a': 'Artist',
          'al': 'Album',
          'd': 61,
          'f': 'flac',
          'ad': 1,
        },
        {
          'p': '/m/b.flac',
          't': 'Two',
          'a': 'Artist',
          'al': 'Album',
          'd': 61,
          'f': 'flac',
          'ad': 1,
        },
      ],
    );
  });

  test('an artist rename resends every track of that artist', () async {
    await repo.insertTracksBatch([
      track('/m/a.flac'),
      track('/m/b.flac', album: 'Other'),
      track('/m/c.flac', artist: 'Someone else'),
    ], const {});
    final seq = (await state())['seq'] as int;
    // Same length, so the old fingerprint missed it.
    await repo.debugExecute([
      ("UPDATE artists SET name = 'Artisx' WHERE name = 'Artist'", []),
    ]);
    final d = await delta(seq);
    final rows = upserted(d, 'tracks').cast<Map<String, Object?>>();
    expect(
      rows.map((r) => r['p']),
      unorderedEquals(['/m/a.flac', '/m/b.flac']),
    );
    expect(rows.every((r) => r['a'] == 'Artisx'), isTrue);
  });

  test('an album rename resends its tracks only', () async {
    await repo.insertTracksBatch([
      track('/m/a.flac'),
      track('/m/b.flac', album: 'Other'),
    ], const {});
    final seq = (await state())['seq'] as int;
    await repo.debugExecute([
      ("UPDATE albums SET title = 'Albun' WHERE title = 'Album'", []),
    ]);
    final rows = upserted(
      await delta(seq),
      'tracks',
    ).cast<Map<String, Object?>>();
    expect(rows.map((r) => r['p']), ['/m/a.flac']);
    expect(rows.single['al'], 'Albun');
  });

  test(
    'a re-edit moves the key to the end; a no-op write logs nothing',
    () async {
      await repo.insertTracksBatch([
        track('/m/a.flac'),
        track('/m/b.flac'),
      ], const {});
      final seq = (await state())['seq'];
      await repo.debugExecute([
        (
          'UPDATE songs SET title = title WHERE id = '
              "(SELECT song_id FROM files WHERE path = '/m/a.flac')",
          [],
        ),
      ]);
      expect((await state())['seq'], seq);
      // An edit of a.flac (a re-read only proposes: the song's own tags
      // are the catalogue's to change).
      await repo.updateTracksMetadata([
        const TrackMetadataPatch(
          path: '/m/a.flac',
          title: 'New',
          artist: 'Artist',
          album: 'Album',
          songChanges: {'title': 'New'},
        ),
      ], const {});
      final rows = await repo.debugSelect(
        "SELECT key FROM companion_changes WHERE kind = 'track' ORDER BY seq",
      );
      expect(rows, [
        ['/m/b.flac'],
        ['/m/a.flac'],
      ]);
    },
  );

  test('deletes, and the playlists that held the track', () async {
    await repo.insertTracksBatch([
      track('/m/a.flac'),
      track('/m/b.flac'),
    ], const {});
    final pid = await repo.createPlaylist('Mix');
    await repo.addTracksToPlaylist(pid, ['/m/a.flac', '/m/b.flac']);
    var d = await delta(0);
    expect(upserted(d, 'playlists').single, {
      'id': pid,
      'name': 'Mix',
      'color': null,
      'created': isA<int>(),
      'paths': ['/m/a.flac', '/m/b.flac'],
    });
    final seq = d['to'] as int;
    await repo.deleteTracksByPaths(['/m/a.flac']);
    d = await delta(seq);
    expect(deleted(d, 'tracks'), ['/m/a.flac']);
    expect(
      (upserted(d, 'playlists').single! as Map<String, Object?>)['paths'],
      ['/m/b.flac'],
    );

    final seq2 = d['to'] as int;
    await repo.reorderPlaylist(pid, ['/m/b.flac']);
    await repo.deletePlaylist(pid);
    d = await delta(seq2);
    expect(deleted(d, 'playlists'), [pid]);
  });

  test('plays are logged as they happen', () async {
    await repo.insertTracksBatch([track('/m/a.flac')], const {});
    await repo.debugExecute([
      (
        'INSERT INTO plays (song_id, at, event, seconds) '
            'SELECT song_id, ?, ?, ? FROM files WHERE path = ?',
        [1000.5, 'completed', 200.0, '/m/a.flac'],
      ),
    ]);
    final plays = upserted(await delta(0), 'plays');
    expect(plays, [
      {
        'id': 1,
        'p': '/m/a.flac',
        'at': 1000.5,
        'e': 'completed',
        's': 200.0,
        'u': isA<String>(),
      },
    ]);
  });

  test('pages, acks prune, and a Mac behind the pruning resyncs', () async {
    await repo.insertTracksBatch([
      for (var i = 0; i < 1200; i++) track('/m/$i.flac'),
    ], const {});
    final e = await epoch();
    // 1200 tracks and their 1200 songs: five pages.
    int keys(Map<String, Object?> d) =>
        upserted(d, 'tracks').length + upserted(d, 'songs').length;
    var d = await delta(0);
    expect(keys(d), kCompanionPage);
    expect(d['more'], true);
    await repo.companionAck(e, d['to'] as int);
    var tracks = upserted(d, 'tracks').length;
    for (var page = 2; page <= 4; page++) {
      d = await delta(d['to'] as int);
      expect(keys(d), kCompanionPage);
      tracks += upserted(d, 'tracks').length;
    }
    d = await delta(d['to'] as int);
    expect(keys(d), 400);
    tracks += upserted(d, 'tracks').length;
    expect(tracks, 1200);
    expect(d['more'], false);
    // A second Mac that has nothing can't catch up from the log.
    expect((await delta(0))['resync'], true);
    // Nor can one from another epoch, or one claiming rows not written.
    expect((await repo.companionDelta('other', 1200))['resync'], true);
    expect((await delta(50000))['resync'], true);
  });

  test('a wipe starts a new epoch', () async {
    await repo.insertTracksBatch([track('/m/a.flac')], const {});
    final before = await epoch();
    await repo.wipeDatabase();
    final s = await state();
    expect(s['epoch'], isNot(before));
    expect((await repo.companionDelta(before, 1))['resync'], true);
    // Caught up at the new epoch's start.
    final d = await repo.companionDelta(s['epoch'] as String, s['seq'] as int);
    expect(d['resync'], isNull);
  });

  test('a restored file gets a new epoch', () {
    final path = '${dir.path}/library.db';
    final db = sqlite3.open(path);
    addTearDown(db.close);
    final before = companionLogStateJob(db)['epoch'];
    renewCompanionEpoch(db);
    expect(companionLogStateJob(db)['epoch'], isNot(before));
    // A file without the log is left alone.
    final bare = sqlite3.openInMemory();
    addTearDown(bare.close);
    renewCompanionEpoch(bare);
    expect(companionLogStateJob(bare), isEmpty);
  });

  test('a write that logs something is announced once', () async {
    await repo.allTracks();
    await pumpEventQueue(); // the open's own install
    var n = 0;
    final sub = repo.companionChanges.listen((_) => n++);
    addTearDown(sub.cancel);
    await repo.insertTracksBatch([
      track('/m/a.flac'),
      track('/m/b.flac'),
    ], const {});
    await repo.allTracks(); // a read: nothing
    await pumpEventQueue();
    expect(n, 1);
    await repo.debugExecute([
      (
        'INSERT INTO song_features (song_id, version, bpm) '
            "SELECT song_id, 5, 120 FROM files WHERE path = '/m/a.flac'",
        [],
      ),
    ]);
    await pumpEventQueue();
    // The old link's log does not copy analysis columns, but 4.5 syncs them,
    // so the write is announced once (for the sync, not for the old log).
    expect(n, 2, reason: 'analysis is synced now');
    expect(
      (await repo.companionDelta(
        (await state())['epoch'] as String,
        (await state())['seq'] as int,
      ))['resync'],
      isNull,
    );
  });
}
