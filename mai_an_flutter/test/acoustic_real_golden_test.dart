// Rebuild the graph on a copy of the real library and compare the matrix,
// eigenvalues and coordinates with the original Python exporter.
// Manual: MAIAN_REAL_FIXTURES=1 with what tool/prepare_flet_reference.py made
// (see README), or ACOUSTIC_GOLDEN naming a disposable copy of another export.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:sqlite3/sqlite3.dart';

import 'acoustic_build_test.dart' show checkScenario;
import 'support/flet_reference.dart';

void main() {
  final fixtures = fletFixtures();
  if (fixtures == null) {
    test('acoustic goldens', () {}, skip: kNoFletFixtures);
    return;
  }
  final file = fixtures.golden('acoustic.json', override: 'ACOUSTIC_GOLDEN');
  final want = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final library = insideFolder(file.parent.path, 'library.db');

  test('build_acoustic_edges on the real library', () async {
    final dir = Directory.systemTemp.createTempSync('acoustic_real');
    addTearDown(() => dir.deleteSync(recursive: true));
    final copy = '${dir.path}/library.db';
    final src = sqlite3.open(library);
    src.execute('VACUUM INTO ?', [copy]);
    // Python read the analysed tracks in the rowid order of play_counts.
    final order = [
      for (final r in src.select(
        'SELECT track_path FROM play_counts WHERE timbre IS NOT NULL '
        'ORDER BY rowid',
      ))
        r['track_path'] as String,
    ];
    // Python kept the coordinates of a track the library no longer has (its
    // play_counts row outlives it); schema 2 keeps the plays of such a track,
    // but an analysis belongs to a song, and there is none.
    final known = {
      for (final r in src.select('SELECT path FROM tracks'))
        r['path'] as String,
    };
    final orphaned = {
      for (final r in src.select(
        'SELECT track_path FROM play_counts WHERE pca_coords IS NOT NULL '
        'AND track_path NOT IN (SELECT path FROM tracks)',
      ))
        r['track_path'] as String,
    };
    src.close();
    final coords = want['coords'] as Map<String, dynamic>;
    final kept = {
      ...want,
      'coords': {
        for (final e in coords.entries)
          if (known.contains(e.key)) e.key: e.value,
      },
    };
    expect(coords.keys.toSet().difference(known), orphaned);
    // Migrated as the app opens it (Python's build ran after initialize).
    await (await LibraryRepository.open(copy, writable: true)).close();
    final db = sqlite3.open(copy);
    addTearDown(db.close);
    final clock = Stopwatch()..start();
    await checkScenario(kept, db, order: order);
    // ignore: avoid_print
    print('checked in ${clock.elapsedMilliseconds} ms');
  });

  test('the repository builds it and stations read it', () async {
    final dir = Directory.systemTemp.createTempSync('acoustic_real');
    addTearDown(() => dir.deleteSync(recursive: true));
    final copy = '${dir.path}/library.db';
    final src = sqlite3.open(library);
    src.execute('VACUUM INTO ?', [copy]);
    src.close();
    final repo = await LibraryRepository.open(copy, writable: true);
    addTearDown(repo.close);
    final clock = Stopwatch()..start();
    final res = await repo.buildAcousticEdges();
    // ignore: avoid_print
    print('repository build: ${clock.elapsedMilliseconds} ms');
    expect(res.tracks, want['returned']);
    expect(res.redundant.toList()..sort(), want['redundant']);
    final ready = await repo.graphReadiness();
    expect(ready.analysed, want['returned']);
    expect(ready.withCoords, greaterThanOrEqualTo(res.tracks));
    final stations = await repo.stations();
    expect(stations, isNotNull);
  });
}
