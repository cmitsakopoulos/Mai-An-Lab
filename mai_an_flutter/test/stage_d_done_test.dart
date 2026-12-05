// 4.5 Stage D, done when: a song only the Mac has (a FLAC, already analysed
// there) shows grey on the phone, is downloaded, joins the song it already
// was with the analysis that came with the catalogue, and takes its place in
// Auto-Play's graph — with nothing analysed on the phone.
//
// The download itself (the real Mac, the tagged copy, the scan) is
// song_request_live_test.dart; this is what the phone's library does with
// the file once it is here.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/sync/companion_client.dart' show FeatureRow;

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('stage_d');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
        (
          "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
          const [],
        ),
        for (var i = 0; i < 6; i++)
          (
            'INSERT INTO tracks (id, album_id, title, track_num, path, '
                "duration, format) VALUES (${i + 1}, 1, 'Here $i', ${i + 1}, "
                "'/m/here$i.flac', 200, 'flac')",
            const [],
          ),
      ],
    );
  });

  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  Uint8List timbre(int seed) {
    final r = math.Random(seed);
    return Float32List.fromList([
      for (var i = 0; i < 68; i++) r.nextDouble() * 2 - 1,
    ]).buffer.asUint8List();
  }

  Future<Object?> one(String sql) async =>
      (await repo.debugSelect(sql)).first.first;

  test('a Mac-only FLAC: grey, downloaded, in Auto-Play, nothing analysed '
      'here', () async {
    // The phone's own songs are analysed.
    await repo.storeFeatureRows([
      for (var i = 0; i < 6; i++)
        FeatureRow(
          path: '/m/here$i.flac',
          bpm: 90.0 + i * 7,
          energy: 0.2 + i * 0.1,
          brightness: 0.3 + i * 0.08,
          rolloff: 0.5,
          beatStrength: 0.4,
          spectralFlatness: 0.1 * i,
          spectralContrast: 0.5,
          keyIndex: i,
          timbre: timbre(i),
          featuresVersion: kFeaturesVersion,
        ),
    ]);

    // The Mac holds a FLAC the phone lacks, and has analysed it: the song
    // and its features reach the phone with the catalogue.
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
      (
        'INSERT INTO songs (uid, title, album_id, duration, created, updated) '
            "VALUES ('macsong', 'Only on the Mac', 1, 200, 1000, 1000)",
        const [],
      ),
      (
        'INSERT INTO files (song_id, location_id, path, codec, size, duration, '
            "origin, added) SELECT s.id, l.id, 'Only.flac', 'FLAC', 30000000, "
            "200, 'mirror', 2000 FROM songs s, locations l "
            "WHERE s.uid = 'macsong' AND l.uid = 'l-music'",
        const [],
      ),
      (
        'INSERT INTO song_features (song_id, version, codec, bpm, energy, '
            'brightness, rolloff, beat_strength, spectral_flatness, '
            'spectral_contrast, key_index, timbre, analysed) '
            "SELECT id, $kFeaturesVersion, 'FLAC', 111, 0.55, 0.45, 0.5, 0.4, "
            "0.2, 0.5, 3, ?, 5000 FROM songs WHERE uid = 'macsong'",
        [timbre(99)],
      ),
    ]);

    // Grey on the phone: listed, with where it is and what it weighs.
    final grey = await repo.greyTracks();
    expect(grey.map((t) => t.title), ['Only on the Mac']);
    expect(grey.single.onPhone, isFalse);
    expect(grey.single.size, 30000000);
    expect(await repo.tracksMissingFeatures(), isEmpty);

    // Downloaded: the tagged copy lands and the scan reads its MAIAN_SONG tag.
    const path = '/m/Only on the Mac.flac';
    await repo.insertTracksBatch([
      const ScannedTrack(
        title: 'Only on the Mac',
        artist: 'Ana',
        album: 'One',
        path: path,
        format: 'flac',
        addedDate: 3000,
        duration: 200,
        songUid: 'macsong',
      ),
    ], const {});

    // It is the same song (no second one), now held here.
    expect(await one('SELECT COUNT(*) FROM songs'), 7);
    expect(await repo.greyTracks(), isEmpty);
    expect(await one("SELECT COUNT(*) FROM tracks WHERE path = '$path'"), 1);

    // The analysis that came with the catalogue serves: nothing to analyse.
    expect(await repo.hasCurrentFeatures(path), isTrue);
    expect(await repo.tracksMissingFeatures(), isEmpty);

    // Auto-Play's graph takes it in...
    await repo.buildAcousticEdges();
    // ...it has a place in the acoustic space, with the rest (a station
    // walks that space).
    expect(
      await one(
        'SELECT COUNT(*) FROM play_counts WHERE pca_coords IS NOT NULL',
      ),
      7,
    );
    expect(
      await one(
        "SELECT COUNT(*) FROM play_counts WHERE track_path = '$path' "
        'AND pca_coords IS NOT NULL',
      ),
      1,
    );
  });
}
