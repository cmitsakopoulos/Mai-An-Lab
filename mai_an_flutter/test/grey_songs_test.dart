// 4.5 D3: the songs this phone has no file of, as the Library lists them.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('grey_songs');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
        (
          "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
          const [],
        ),
        (
          'INSERT INTO tracks (id, album_id, title, track_num, path, '
              "duration, format) VALUES (1, 1, 'Here', 1, '/m/here.flac', "
              "200, 'flac')",
          const [],
        ),
      ],
    );
  });

  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  Future<int> album() async =>
      (await repo.debugSelect('SELECT id FROM albums')).first.first! as int;

  Future<void> song(
    String uid,
    String title, {
    List<(String loc, String codec, int? kbps, int size)> files = const [],
  }) async {
    final a = await album();
    await repo.debugExecute([
      (
        'INSERT INTO songs (uid, title, album_id, duration, created, updated) '
            "VALUES ('$uid', '$title', $a, 200, 1000, 1000)",
        const [],
      ),
      for (final (loc, codec, kbps, size) in files)
        (
          'INSERT INTO files (song_id, location_id, path, codec, bitrate, '
              'size, duration, origin, added) '
              "SELECT s.id, l.id, '/x/$uid.$codec', '$codec', ${kbps ?? 'NULL'}, "
              "$size, 201.5, 'mirror', 2000 FROM songs s, locations l "
              "WHERE s.uid = '$uid' AND l.uid = '$loc'",
          const [],
        ),
    ]);
  }

  test('a song only others hold is grey, with where and what size; a song '
      'held here is not', () async {
    await repo.debugExecute([
      (
        "INSERT INTO devices (uid, name, kind, created) VALUES "
            "('mac1', 'Studio Mac', 'mac', 1), ('ph2', 'Pixel 7', 'phone', 1)",
        const [],
      ),
      (
        'INSERT INTO locations (uid, kind, name, root, online, device) '
            "VALUES ('l-music', 'folder', 'Music', '/Users/x/Music', 1, 'mac1'),"
            "('l-arch', 'drive', 'Archive drive', '/Volumes/A', 0, 'mac1'),"
            "('l-ph2', 'phone', 'This phone', NULL, 1, 'ph2')",
        const [],
      ),
    ]);
    // Best copy: lossless beats a higher-bitrate lossy one.
    await song(
      'u-flac',
      'On the Mac',
      files: [
        ('l-music', 'mp3', 320, 8000000),
        ('l-music', 'flac', null, 31000000),
      ],
    );
    await song(
      'u-arch',
      'Drive away',
      files: [('l-arch', 'flac', null, 20000000)],
    );
    await song(
      'u-ph2',
      'Elsewhere phone',
      files: [('l-ph2', 'mp3', 256, 6000000)],
    );
    await song('u-none', 'No file anywhere');
    // Held here and on the Mac: not grey.
    await song('u-both', 'Both', files: [('l-music', 'flac', null, 1000)]);
    await repo.debugExecute([
      (
        'INSERT INTO files (song_id, location_id, path, codec, duration, added) '
            "SELECT s.id, (SELECT l.id FROM locations l WHERE l.uid = "
            "(SELECT value FROM catalogue_meta WHERE key = 'self_location')), "
            "'/m/both.flac', 'flac', 200, 3000 FROM songs s WHERE s.uid = 'u-both'",
        const [],
      ),
    ]);

    final grey = {for (final t in await repo.greyTracks()) t.songUid!: t};
    expect(grey.keys, {'u-flac', 'u-arch', 'u-ph2', 'u-none'});

    final flac = grey['u-flac']!;
    expect(flac.onPhone, isFalse);
    expect(flac.path, isEmpty);
    expect(flac.id, lessThan(0));
    expect(flac.format, 'flac');
    expect(flac.size, 31000000);
    expect(flac.place, 'On Studio Mac · Music');
    expect(flac.canGet, isTrue);
    expect(flac.title, 'On the Mac');
    expect(flac.album, 'One');
    expect(flac.artist, 'Ana');
    expect(flac.duration, 201.5);

    final arch = grey['u-arch']!;
    expect(arch.place, 'On Studio Mac · Archive drive (not connected)');
    expect(arch.canGet, isFalse);

    // Only another phone has it: a Mac can't serve it.
    expect(grey['u-ph2']!.place, 'On Pixel 7');
    expect(grey['u-ph2']!.canGet, isFalse);

    expect(grey['u-none']!.place, 'Nowhere');
    expect(grey['u-none']!.canGet, isFalse);
    expect(grey['u-none']!.size, isNull);

    // The phone's own list stays the files here.
    final mine = await repo.allTracks();
    expect(mine.map((t) => t.title), containsAll(['Here', 'Both']));
    expect(mine.every((t) => t.onPhone), isTrue);
    expect(mine, hasLength(2));
  });

  test('a friend\'s song card finds the song as a Library row', () async {
    final here = await repo.songUidAt('/m/here.flac');
    expect(here, isNotNull);
    final mine = await repo.trackOfSong(here!);
    expect(mine?.path, '/m/here.flac');
    expect(mine?.title, 'Here');

    await song('u-away', 'Away');
    final away = await repo.trackOfSong('u-away');
    expect(away?.path, isEmpty);
    expect(away?.songUid, 'u-away');
    expect(away?.title, 'Away');

    expect(await repo.trackOfSong('u-nope'), isNull);
  });

  test('the copies elsewhere of a phone file, and Delete from library', () async {
    await repo.debugExecute([
      (
        "INSERT INTO devices (uid, name, kind, created) VALUES "
            "('mac1', 'Studio Mac', 'mac', 1)",
        const [],
      ),
      (
        'INSERT INTO locations (uid, kind, name, root, online, device) '
            "VALUES ('l-music', 'folder', 'Music', '/Users/x/Music', 1, 'mac1')",
        const [],
      ),
    ]);
    // The only copy anywhere: nothing elsewhere.
    expect(await repo.otherCopies('/m/here.flac'), isEmpty);
    expect(await repo.otherCopies('/m/unknown.flac'), isEmpty);

    // The Mac has it too.
    await repo.debugExecute([
      (
        'INSERT INTO files (song_id, location_id, path, codec, size, duration, '
            "origin, added) SELECT f.song_id, l.id, 'Here.flac', 'FLAC', 9, 200, "
            "'mirror', 2000 FROM files f, locations l "
            "WHERE f.path = '/m/here.flac' AND l.uid = 'l-music'",
        const [],
      ),
    ]);
    expect(await repo.otherCopies('/m/here.flac'), ['Music']);

    // Delete from library: the song, its files and its plays go, and every
    // device is told.
    await repo.deleteSongOfPath('/m/here.flac');
    Future<Object?> count(String sql) async =>
        (await repo.debugSelect(sql)).first.first;
    expect(await count('SELECT COUNT(*) FROM songs'), 0);
    expect(await count('SELECT COUNT(*) FROM files'), 0);
    expect(
      await count(
        "SELECT COUNT(*) FROM sync_log WHERE entity = 'song' AND field = '!'",
      ),
      1,
    );
    // A path nothing knows does nothing.
    await repo.deleteSongOfPath('/m/unknown.flac');
  });
}
