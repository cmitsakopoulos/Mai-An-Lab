// Compare real metadata edges and neighbourhoods with Flet.
// Manual: MAIAN_REAL_FIXTURES=1 with what tool/prepare_flet_reference.py made
// (see README), or NETWORK_GOLDEN naming a disposable copy of another export.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:sqlite3/sqlite3.dart';

import 'network_synthetic_test.dart' show neighborRow, norm;
import 'support/flet_reference.dart';

void main() {
  final fixtures = fletFixtures();
  if (fixtures == null) {
    test('network goldens', () {}, skip: kNoFletFixtures);
    return;
  }
  final file = fixtures.golden('network.json', override: 'NETWORK_GOLDEN');
  final golden = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final dbPath = insideFolder(file.parent.path, golden['db'] as String);

  test('build_metadata_edges writes the artist tier Python writes', () async {
    final dir = Directory.systemTemp.createTempSync('network_real');
    addTearDown(() => dir.deleteSync(recursive: true));
    final copy = '${dir.path}/library.db';
    File(dbPath).copySync(copy);
    final repo = await LibraryRepository.open(copy, writable: true);
    final want = golden['metadata_edges'] as Map<String, dynamic>;
    expect(await repo.buildMetadataEdges(), (want['count'] as List)[0]);
    await repo.close();
    final db = sqlite3.open(copy, mode: OpenMode.readOnly);
    addTearDown(db.close);
    final got = [
      for (final r in db.select(
        "SELECT track_path, neighbor_path FROM track_neighbors WHERE edge_kind = 'artist' "
        'ORDER BY track_path, neighbor_path, edge_kind',
      ))
        [r.columnAt(0), r.columnAt(1)],
    ];
    // A neighbour is a song in schema 2: a second file of a song (the same
    // recording copied to another folder) has no edges of its own, where
    // Python gave it, and everything pointing at it, an edge each.
    final second = {
      for (final r in db.select(
        'SELECT f.path FROM files f WHERE EXISTS (SELECT 1 FROM files o '
        'WHERE o.song_id = f.song_id AND o.location_id = f.location_id '
        'AND o.id < f.id)',
      ))
        r['path'] as String,
    };
    expect(second, isNotEmpty, reason: 'the real library has such a copy');
    expect(got, [
      for (final r in (want['rows'] as List).cast<List<dynamic>>())
        if (!second.contains(r[0]) && !second.contains(r[1])) r,
    ]);
  });

  test('neighbours of fixed seeds', () async {
    final repo = await LibraryRepository.open(dbPath);
    addTearDown(repo.close);
    for (final c in (golden['cases'] as List).cast<Map<String, dynamic>>()) {
      final got = await repo.networkNeighbors(
        c['seed'] as String,
        c['k'] as int,
      );
      expect(
        norm([for (final n in got) neighborRow(n)]),
        norm(c['neighbors']),
        reason: '${c['seed']} at ${c['k']}',
      );
    }
  });
}
