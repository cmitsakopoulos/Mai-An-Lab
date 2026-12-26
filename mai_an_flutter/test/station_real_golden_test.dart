// Compare the real artist graph, walks and radio stations with Flet.
// Manual: MAIAN_REAL_FIXTURES=1 with what tool/prepare_flet_reference.py made
// (see README), or STATION_GOLDEN naming a disposable copy of another export.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/stations/station.dart';

import 'support/flet_reference.dart';

void main() {
  final fixtures = fletFixtures();
  if (fixtures == null) {
    test('station goldens', () {}, skip: kNoFletFixtures);
    return;
  }
  final file = fixtures.golden('stations.json', override: 'STATION_GOLDEN');
  final golden = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final library = insideFolder(file.parent.path, golden['db'] as String);
  late StationSource src;
  late LibraryRepository repo;

  setUpAll(() async {
    repo = await LibraryRepository.open(library);
    src = await repo.stations();
  });
  tearDownAll(() => repo.close());

  test('artist graph matches', () {
    final g = src.graph;
    expect(src.length, golden['paths']);
    expect(g.hasTags, golden['has_tags']);
    expect(g.tags, golden['tags']);
    // Python's units come in the order of its rows (the rowid order of
    // play_counts), which schema 2 does not keep: the units are compared by
    // name.
    final units = golden['units'] as List;
    expect(g.units.toSet(), {for (final u in units) u['name'] as String});
    expect(g.units.length, units.length);
    final mine = {for (final (i, n) in g.units.indexed) n: i};
    for (final (gu, w) in units.indexed) {
      final want = w as Map;
      final name = want['name'] as String;
      final u = mine[name]!;
      expect(g.culture[u], want['culture'], reason: name);
      expect(g.inferred[u], want['inferred'], reason: name);
      expect(g.namesake[u], want['namesake'], reason: name);
      expect(g.tracksOf[u].length, want['tracks'], reason: name);
      final row = (golden['rows'] as Map)['$gu'] as List?;
      if (row == null) continue;
      final got = g.row(u);
      for (final (gv, v) in [for (final x in units) mine[x['name']]!].indexed) {
        expect(
          got[v],
          closeTo(row[gv] as num, 1e-5),
          reason: '$name ~ ${g.units[v]}',
        );
      }
    }
  });

  for (final c in golden['cases'] as List) {
    final seed = c['seed'] as String;
    test('Play Similar walk: ${seed.split('/').last}', () {
      expect(src.walk(seed, length: 20), c['walk']);
    });
    test('auto-play station: ${seed.split('/').last}', () {
      final st = src.open(
        seed,
        avoid: [seed],
        focused: true,
        maxPerArtist: 5,
        maxPerAlbum: 1,
        window: 24,
      );
      for (final s in c['station'] as List) {
        switch (s['op']) {
          case 'take':
            expect(st.take(s['n'] as int), s['out']);
            expect(st.flavour, s['flavour']);
          case 'accept':
            st.accept(s['path'] as String);
          case 'reject':
            st.reject([for (final p in s['paths'] as List) p as String]);
        }
      }
    });
  }
}
