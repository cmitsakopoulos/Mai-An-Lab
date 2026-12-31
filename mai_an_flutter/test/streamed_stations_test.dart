// 5.3: stations start from, and go on with, songs this phone only streams.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';

import 'fixtures.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;

  Uint8List timbre(int i) =>
      f32Blob([for (var k = 0; k < 68; k++) ((i * 7 + k * 3) % 11) / 11]);

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('streamed_stations');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
    );
    await repo.debugExecute([
      (
        "INSERT INTO devices (uid, name, kind, created) VALUES "
            "('mac1', 'Studio', 'mac', 1)",
        const [],
      ),
      (
        'INSERT INTO locations (uid, kind, name, root, online, device) '
            "VALUES ('music', 'folder', 'Music', '/m', 1, 'mac1')",
        const [],
      ),
      for (var a = 1; a <= 4; a++) ...[
        (
          'INSERT INTO artists (id, uid, name, fold) VALUES (?, ?, ?, ?)',
          [a, 'ar$a', 'Artist $a', 'artist $a'],
        ),
        (
          'INSERT INTO albums (id, uid, artist_id, title, fold, genre) '
              "VALUES (?, ?, ?, ?, ?, 'House')",
          [a, 'al$a', a, 'Album $a', 'album $a'],
        ),
      ],
      for (var i = 1; i <= 24; i++) ...[
        (
          'INSERT INTO songs (id, uid, title, artist, album_id, duration, '
              'created, updated) VALUES (?, ?, ?, ?, ?, 200, 1, 1)',
          [i, 'u$i', 'Song $i', 'Artist ${i % 4 + 1}', i % 4 + 1],
        ),
        (
          'INSERT INTO files (song_id, location_id, path, codec, duration, '
              "origin, added) SELECT ?, id, ?, 'flac', 200, 'mirror', 1 "
              "FROM locations WHERE uid = 'music'",
          [i, '/m/$i.flac'],
        ),
        (
          'INSERT INTO song_features (song_id, version, bpm, energy, '
              'brightness, timbre, analysed) VALUES (?, 5, ?, ?, ?, ?, 1)',
          [i, 100.0 + i, i / 24, i / 30, timbre(i)],
        ),
      ],
    ]);
  });

  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  /// Song [i] comes to this phone.
  Future<void> bring(int i) => repo.debugExecute([
    (
      'INSERT INTO files (song_id, location_id, path, codec, duration, '
          "origin, added) SELECT ?, id, ?, 'flac', 200, 'download', 1 "
          'FROM locations WHERE uid = (SELECT value FROM catalogue_meta '
          "WHERE key = 'self_location')",
      [i, '/phone/$i.flac'],
    ),
  ]);

  test('a phone with no files has the whole library to choose from', () async {
    final before = await repo.graphReadiness();
    expect((before.tracks, before.analysed, before.withCoords), (24, 24, 0));
    expect(await repo.hasCurrentFeatures('song:u1'), isTrue);
    expect(await repo.hasCurrentFeatures('song:nobody'), isFalse);
    expect((await repo.buildAcousticEdges()).tracks, 24);
    expect((await repo.graphReadiness()).withCoords, 24);

    final next = (await repo.stations()).open('song:u1').take(8);
    expect(next, isNotEmpty);
    expect(next.every((p) => p.startsWith('song:u')), isTrue);
    final t = (await repo.tracksBrief(next))[next.first]!;
    expect(t.playPath, next.first);
    expect(t.title, startsWith('Song '));
    expect(t.artist, startsWith('Artist '));
    expect((await repo.trackFull('song:u3'))!['title'], 'Song 3');
  });

  test(
    'a song that came here goes by its file, whatever it plays as',
    () async {
      await bring(1);
      await bring(2);
      await repo.buildAcousticEdges();
      final src = await repo.stations();
      expect(src.length, 24);
      expect(src.contains('/phone/1.flac'), isTrue);
      expect(src.contains('song:u1'), isFalse);
      expect(await repo.otherName('song:u1'), '/phone/1.flac');
      expect(await repo.otherName('/phone/1.flac'), 'song:u1');
      expect(await repo.otherName('song:u9'), isNull);
    },
  );

  test('while nothing streams, a station keeps to the songs here', () async {
    for (final i in [1, 2, 3, 4, 5, 6]) {
      await bring(i);
    }
    await repo.buildAcousticEdges();
    final library = LibraryController(() async => repo);
    await library.load();
    var streams = false;
    library.canStream = () async => streams;
    Future<List<String>> next() async => (await library.openStation(
      // Put on while it streamed; its file came since.
      'song:u1',
      avoid: const {},
      focused: false,
      maxPerArtist: 0,
      maxPerAlbum: 0,
      window: 0,
    ))!.take(12);
    final off = await next();
    expect(off, isNotEmpty);
    expect(off.every((p) => p.startsWith('/phone/')), isTrue);
    streams = true;
    expect((await next()).any((p) => p.startsWith('song:')), isTrue);
  });
}
