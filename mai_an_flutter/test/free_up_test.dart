// Free up space on the phone (5.0 D.5): longest unplayed first, each file
// only when another device holds the very same bytes, marks kept.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';

void main() {
  late Directory dir;
  late String path;
  late File first, second;
  LibraryRepository? repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_free_up');
    path = '${dir.path}/library.db';
    first = File('${dir.path}/1.flac')..writeAsStringSync('one' * 100);
    second = File('${dir.path}/2.flac')..writeAsStringSync('two' * 200);
    final db = sqlite3.open(path);
    createLibrarySchema(db, credits: false);
    db.execute('''
      INSERT INTO artists (id, name, album_count, track_count) VALUES
        (1, 'Artist', 1, 2);
      INSERT INTO albums (id, artist_id, title, genre_bucket, track_count)
        VALUES (1, 1, 'Album', 'Electronic', 2);
    ''');
    db.execute(
      'INSERT INTO tracks (id, album_id, title, track_num, path, added_date, '
      'duration) VALUES (1, 1, ?, 1, ?, 100, 200), (2, 1, ?, 2, ?, 200, 61)',
      ['First', first.path, 'Second', second.path],
    );
    db.close();
  });

  tearDown(() async {
    // Closed first: its files go while the folder is being removed.
    await repo?.close();
    dir.deleteSync(recursive: true);
  });

  test('frees what is safe elsewhere, keeps the rest', () async {
    final lib = LibraryController(
      () async => repo = await LibraryRepository.open(path, writable: true),
    );
    await lib.load();

    // A computer holds the very same First, and another Second.
    final db = sqlite3.open(path);
    int songOf(File f) =>
        db.select('SELECT song_id FROM files WHERE path = ?', [
              f.path,
            ]).single['song_id']
            as int;
    final firstSong = songOf(first);
    final firstUid =
        db.select('SELECT uid FROM songs WHERE id = ?', [
              firstSong,
            ]).single['uid']
            as String;
    db.execute(
      "INSERT INTO locations (uid, kind, name, device) "
      "VALUES ('box-loc', 'folder', 'The Box', 'dev-box')",
    );
    final box = db.lastInsertRowId;
    db.execute(
      'INSERT INTO files (song_id, location_id, path, added, sha256) '
      'VALUES (?, ?, ?, 0, ?), (?, ?, ?, 0, ?)',
      [
        firstSong,
        box,
        '/box/1.flac',
        (await LibraryController.hashOf(first.path))!,
        songOf(second),
        box,
        '/box/2.flac',
        'beef',
      ],
    );
    db.close();

    // Marked to keep here: First stays; Second isn't the same file.
    var r = await lib.freeUp(1 << 30, keep: {firstUid});
    expect(r.files, 0);
    expect(r.kept, 1);
    expect(first.existsSync(), isTrue);

    // Only what a person was shown.
    r = await lib.freeUp(1 << 30, only: {second.path});
    expect(r.files, 0);
    expect(first.existsSync(), isTrue);

    final released = <String>[];
    r = await lib.freeUp(1 << 30, release: released.add);
    expect(r.files, 1);
    expect(r.bytes, 300);
    expect(r.kept, 1);
    expect(r.failed, isNull);
    expect(first.existsSync(), isFalse);
    expect(second.existsSync(), isTrue);
    expect(released, [first.path]);

    lib.dispose();
  });
}
