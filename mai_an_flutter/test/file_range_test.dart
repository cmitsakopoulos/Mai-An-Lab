// Any part of the phone's files, for a device that streams them (5.0 D2.4).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/sync/file_range_rpc.dart';
import 'package:mai_an_lab/sync/link_cost.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';

void main() {
  late Directory dir;
  late String path;
  late File song;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_file_range');
    path = '${dir.path}/library.db';
    song = File('${dir.path}/1.flac')..writeAsStringSync('0123456789');
    final db = sqlite3.open(path);
    createLibrarySchema(db);
    db.execute('''
      INSERT INTO artists (id, name, album_count, track_count) VALUES
        (1, 'Artist', 1, 1);
      INSERT INTO albums (id, artist_id, title, genre_bucket, track_count)
        VALUES (1, 1, 'Album', 'Electronic', 1);
    ''');
    db.execute(
      'INSERT INTO tracks (id, album_id, title, track_num, path, added_date, '
      'duration) VALUES (1, 1, ?, 1, ?, 100, 200)',
      ['First', song.path],
    );
    db.close();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('a part of its own files, by hash or by name; nothing else', () async {
    final lib = LibraryController(
      () => LibraryRepository.open(path, writable: true),
    );
    await lib.load();
    final repo = lib.repository!;
    final sha = (await LibraryController.hashOf(song.path))!;
    await repo.keepFileHashes({song.path: sha});

    // Another device's file, known to the catalogue.
    final db = sqlite3.open(path);
    final songId =
        db.select('SELECT song_id FROM files').single['song_id'] as int;
    final loc =
        db
                .select("SELECT uid FROM locations WHERE kind = 'phone'")
                .single['uid']
            as String;
    db.execute(
      "INSERT INTO locations (uid, kind, name, device) "
      "VALUES ('box-loc', 'folder', 'The Box', 'dev-box')",
    );
    db.execute(
      'INSERT INTO files (song_id, location_id, path, added, sha256) '
      "VALUES (?, ?, '/box/1.flac', 0, 'beef')",
      [songId, db.lastInsertRowId],
    );
    db.execute('UPDATE files SET size = 10 WHERE path = ?', [song.path]);
    db.close();

    final staged = <String, List<int>>{};
    var connected = true;
    final kept = <(Map<String, Object?>, String, int, int, int)>[];
    final svc = FileRangeService(
      onKeep: (k, p, start, length, total) =>
          kept.add((k, p, start, length, total)),
      find: repo.ownFile,
      upload: () => connected
          ? (bytes) async {
              final h = 'h${staged.length}';
              staged[h] = bytes;
              return h;
            }
          : null,
    );

    final a = await svc.range({'sha': sha, 'start': 2, 'length': 3});
    expect(a, {
      'handle': 'h0',
      'start': 2,
      'length': 3,
      'total': 10,
      'sha': sha,
    });
    expect(String.fromCharCodes(staged['h0']!), '234');

    final b = await svc.range({
      'loc': loc,
      'path': song.path,
      'start': 7,
      'length': 100,
    });
    expect((b['length'], b['total']), (3, 10));
    expect(String.fromCharCodes(staged['h1']!), '789');
    expect(kept, isEmpty, reason: 'a part played as it streams');
    // A part the computer copies whole for its queue says so.
    await svc.range({
      'sha': sha,
      'start': 4,
      'length': 2,
      'keep': {'i': 1, 'n': 3},
    });
    expect(kept.single.$1, {'i': 1, 'n': 3});
    expect(kept.single.$2, song.path);
    expect((kept.single.$3, kept.single.$4, kept.single.$5), (4, 2, 10));

    Future<String?> code(Map<String, Object?> p) async {
      try {
        await svc.range(p);
        return null;
      } on RpcException catch (e) {
        return e.code;
      }
    }

    expect(
      await code({
        'loc': 'box-loc',
        'path': '/box/1.flac',
        'start': 0,
        'length': 1,
      }),
      RpcException.notFound,
      reason: 'another device\'s file',
    );
    expect(
      await code({'sha': 'beef', 'start': 0, 'length': 1}),
      RpcException.notFound,
    );
    expect(
      await code({'path': song.path, 'start': 0, 'length': 1}),
      RpcException.badArgs,
      reason: 'a bare path names nothing',
    );
    expect(
      await code({'sha': sha, 'start': 10, 'length': 1}),
      RpcException.badArgs,
    );
    connected = false;
    expect(
      await code({'sha': sha, 'start': 0, 'length': 1}),
      RpcException.unavailable,
    );

    // A costly link asks before the first part, not after.
    connected = true;
    var verdict = HeavyVerdict.ask;
    final costly = FileRangeService(
      find: repo.ownFile,
      upload: () =>
          (bytes) async => 'c',
      cost: () async =>
          (const LinkCost(relayed: true, metered: false), verdict),
    );
    final q = await costly.range({'sha': sha, 'start': 0, 'length': 4});
    expect(q['needsConfirm'], true);
    expect(q['message'], contains('through a relay'));
    expect(q.containsKey('handle'), isFalse);
    final yes = await costly.range({
      'sha': sha,
      'start': 0,
      'length': 4,
      'confirmed': true,
    });
    expect(yes['length'], 4);
    expect(
      (await costly.range({'sha': sha, 'start': 4, 'length': 2}))['length'],
      2,
      reason: 'later parts of a song agreed to',
    );
    verdict = HeavyVerdict.go;
    expect(
      (await costly.range({'sha': sha, 'start': 0, 'length': 1}))['length'],
      1,
    );
    lib.dispose();
  });
}
