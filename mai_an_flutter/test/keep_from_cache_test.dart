// Keep on this phone from the cache (5.0 D2.8): a streamed song's file
// joins its song at once, with the hash the cache checked.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_keep_cache');
    path = '${dir.path}/library.db';
    final song = File('${dir.path}/1.flac')..writeAsStringSync('0123456789');
    final db = sqlite3.open(path);
    createLibrarySchema(db, credits: false);
    db.execute('''
      INSERT INTO artists (id, name, album_count, track_count) VALUES
        (1, 'Björk', 1, 1);
      INSERT INTO albums (id, artist_id, title, genre_bucket, track_count)
        VALUES (1, 1, 'Post', 'Electronic', 1);
    ''');
    db.execute(
      'INSERT INTO tracks (id, album_id, title, track_num, path, added_date, '
      'duration) VALUES (1, 1, ?, 1, ?, 100, 200)',
      ['Isobel', song.path],
    );
    db.close();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('a kept file joins its song at once, with its hash', () async {
    final lib = LibraryController(
      () => LibraryRepository.open(path, writable: true),
    );
    await lib.load();
    final repo = lib.repository!;

    // The song is held on a computer too; this phone drops its own file.
    final db = sqlite3.open(path);
    final songId =
        db.select('SELECT song_id FROM files').single['song_id'] as int;
    final uid =
        db.select('SELECT uid FROM songs WHERE id = ?', [songId]).single['uid']
            as String;
    db.execute(
      "INSERT INTO locations (uid, kind, name, device) "
      "VALUES ('box-loc', 'folder', 'The Box', 'dev-box')",
    );
    db.execute(
      'INSERT INTO files (song_id, location_id, path, added, sha256, codec, '
      "size) VALUES (?, ?, 'Björk/Post/Isobel.flac', 0, 'beef', 'flac', 10)",
      [songId, db.lastInsertRowId],
    );
    db.execute(
      "DELETE FROM files WHERE location_id IN "
      "(SELECT id FROM locations WHERE kind = 'phone')",
    );
    db.close();

    expect(await repo.songFolders(uid), (artist: 'Björk', album: 'Post'));
    expect(await repo.songFolders('nope'), isNull);
    final copies = await repo.songCopies(uid);
    final box = copies.single;
    expect(box.here, isFalse);

    final kept = '${dir.path}/Music/Björk/Post/Isobel.flac';
    await repo.keepJoin(kept, uid, box, 10, 'beef');
    expect(await repo.songUidAt(kept), uid);
    final now = await repo.songCopies(uid);
    final here = now.firstWhere((c) => c.here);
    expect((here.path, here.sha, here.size), (kept, 'beef', 10));
    expect(here.format, 'flac');
  });
}
