// This phone as a drive (5.3): Check and Clean up on real files, and what
// each may and may not delete.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/drive_here.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';
import 'sync_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late String path;
  late LibraryController lib;
  late CompanionSyncManager m;
  late DriveHere drive;
  LibraryRepository? repo;
  final time = DateTime(2026, 5, 1);

  File file(String name, String bytes) => File('${dir.path}/$name')
    ..writeAsStringSync(bytes)
    ..setLastModifiedSync(time);

  T read<T>(T Function(Database db) f) {
    final db = sqlite3.open(path);
    try {
      return f(db);
    } finally {
      db.close();
    }
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('mai_an_drive_here');
    path = '${dir.path}/library.db';
    NotificationBridge.instance = RecordingBridge();
    for (final (n, b) in [
      ('1.flac', 'one'),
      ('2.flac', 'two'),
      ('3.flac', 'three'),
      ('4.mp3', 'four'),
    ]) {
      file(n, b * 100);
    }
    final db = sqlite3.open(path);
    createLibrarySchema(db, credits: false);
    db.execute('''
      INSERT INTO artists (id, name, album_count, track_count) VALUES
        (1, 'Artist', 1, 4);
      INSERT INTO albums (id, artist_id, title, genre_bucket, track_count)
        VALUES (1, 1, 'Album', 'Electronic', 4);
    ''');
    for (final (i, n) in ['1.flac', '2.flac', '3.flac', '4.mp3'].indexed) {
      db.execute(
        'INSERT INTO tracks (id, album_id, title, track_num, path, '
        'added_date, duration) VALUES (?, 1, ?, ?, ?, 100, ?)',
        [i + 1, 'Song ${i + 1}', i + 1, '${dir.path}/$n', 200 + i * 20],
      );
    }
    db.close();
    lib = LibraryController(
      () async => repo = await LibraryRepository.open(path, writable: true),
    );
    await lib.load();
    read(
      (db) => db
        ..execute('UPDATE files SET mtime = ?, size = NULL', [
          time.millisecondsSinceEpoch / 1000,
        ])
        ..execute(
          "UPDATE files SET codec = iif(path LIKE '%.mp3', 'mp3', 'flac')",
        ),
    );
    final host = AppSyncHost(
      prefs: Prefs(dir.path),
      navigator: GlobalKey<NavigatorState>(),
      onSnack: (text, {icon, color}) {},
      library: lib,
    );
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(FakeMac(), h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => const [],
      deviceName: () async => 'Pixel 8',
    );
    drive = DriveHere(m, lib);
  });
  tearDown(() async {
    drive.dispose();
    await m.stop();
    await repo?.close();
    dir.deleteSync(recursive: true);
  });

  Future<Map<String, Object?>> looked(String what) async {
    await drive.ask({'do': 'look', 'what': what});
    for (var i = 0; i < 200; i++) {
      final l = (await drive.ask({'do': 'looked'}))[what] as Map?;
      if (l != null && l['running'] != true) {
        expect(l['failed'], isNull);
        return (l['result']! as Map).cast();
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    throw StateError('It never ended');
  }

  /// The Box holds the song of [name] too, as [sha].
  void alsoOnBox(String name, String? sha) => read((db) {
    db.execute(
      "INSERT OR IGNORE INTO locations (uid, kind, name, device) "
      "VALUES ('box-loc', 'folder', 'The Box', 'dev-box')",
    );
    db.execute(
      'INSERT INTO files (song_id, location_id, path, added, codec, sha256) '
      'SELECT f.song_id, l.id, ?, 0, \'flac\', ? FROM files f, locations l '
      "WHERE f.path = ? AND l.uid = 'box-loc'",
      ['/box/$name', sha, '${dir.path}/$name'],
    );
  });

  test(
    'Check finds what is damaged, missing and lossy, nothing else',
    () async {
      var r = await looked('check');
      expect(r['seen'], 4);
      expect(r.keys, {'seen', 'lossy'});
      expect((r['lossy']! as Map)['n'], 1);
      // It knows their bytes from here on.
      expect(
        read(
          (db) => db.select('SELECT sha256 FROM files'),
        ).every((f) => f['sha256'] != null),
        isTrue,
      );

      // One goes bad on the disk, one is gone.
      file('1.flac', 'onf' * 100);
      File('${dir.path}/2.flac').deleteSync();
      alsoOnBox('2.flac', null);
      r = await looked('check');
      expect((r['damaged']! as Map)['n'], 1);
      expect((r['damaged']! as Map)['nowhere'], 1);
      expect((r['missing']! as Map)['n'], 1);
      expect((r['missing']! as Map)['nowhere'], 0);
      expect((r['damaged']! as Map).containsKey('ids'), isFalse);

      // Kept while the app was closed, and still known to be damaged.
      final later = DriveHere(m, lib);
      addTearDown(later.dispose);
      expect(
        ((await later.ask({'do': 'looked'}))['check']! as Map)['result'],
        r,
      );
      r = await looked('check');
      expect((r['damaged']! as Map)['n'], 1);

      // A damaged file nothing can replace stays.
      await drive.ask({'do': 'mend', 'what': 'damaged'});
      expect(File('${dir.path}/1.flac').existsSync(), isTrue);
      // The missing one comes again.
      final mended = await drive.ask({'do': 'mend', 'what': 'missing'});
      expect(mended['coming'], 1);
      expect(m.keepHere.keep, hasLength(1));
    },
  );

  test('Clean up shows first, and deletes only the very same file', () async {
    alsoOnBox('1.flac', await LibraryController.hashOf('${dir.path}/1.flac'));
    alsoOnBox('2.flac', 'beef');
    await expectLater(drive.ask({'do': 'clean'}), throwsStateError);
    final r = await looked('clean');
    expect(r['files'], 1);
    expect(r['where'], {'The Box': 1});
    expect(File('${dir.path}/1.flac').existsSync(), isTrue);

    final gone = await drive.ask({'do': 'clean'});
    expect(gone['files'], 1);
    expect(File('${dir.path}/1.flac').existsSync(), isFalse);
    for (final n in ['2.flac', '3.flac', '4.mp3']) {
      expect(File('${dir.path}/$n').existsSync(), isTrue, reason: n);
    }

    // A mirror would copy it back.
    await drive.ask({'do': 'rule', 'from': 'all'});
    await expectLater(
      drive.ask({'do': 'look', 'what': 'clean'}),
      throwsStateError,
    );
  });

  test('Immutable holds the quality whoever asks', () async {
    await drive.ask({'do': 'rule', 'from': 'all', 'format': 'opus_192k'});
    expect(
      (await drive.ask({'do': 'fixed', 'accepts': 'auto'}))['fixed'],
      'quality',
    );
    await expectLater(
      drive.ask({'do': 'rule', 'format': 'aac_256k'}),
      throwsStateError,
    );
    expect(m.keepHere.format.wire, 'opus_192k');
    await expectLater(
      drive.ask({'do': 'fixed', 'accepts': 'lossless'}),
      throwsArgumentError,
    );
  });
}
