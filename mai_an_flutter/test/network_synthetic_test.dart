// The song network's edges and queries against Python's output (PORT_MAP §0
// rule 3), on a synthetic library.
//
//   flutter test test/network_synthetic_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:sqlite3/sqlite3.dart';

final golden =
    jsonDecode(File('test/goldens/network_synthetic.json').readAsStringSync())
        as Map<String, dynamic>;

/// Python's dump of a neighbour row, for comparison.
List<Object?> neighborRow(NeighborRow n) => [
  n.path,
  n.weight,
  n.edgeKind,
  n.title,
  n.artist,
  n.album,
];

/// A JSON number may come back as an int (Python's 20.0 is written 20.0,
/// but 0 stays 0): compare numbers as doubles.
Object? norm(Object? v) => switch (v) {
  final int i => i.toDouble(),
  final double d => d,
  final List<Object?> l => [for (final x in l) norm(x)],
  final Map<String, Object?> m => {
    for (final e in m.entries) e.key: norm(e.value),
  },
  _ => v,
};

/// Python's neighbour rows could name a path the library no longer had a
/// track for (`/m/gone.flac`); in schema 2 a neighbour is a song, so such a
/// row cannot exist. The golden is frozen, so these rows are left out of it.
const _gone = '/m/gone.flac';

Object? noGone(Object? rows) => [
  for (final r in (rows as List).cast<List<dynamic>>())
    if (!r.contains(_gone)) r,
];

Uint8List blob(List<dynamic> xy) {
  final f = Float32List(8)..fillRange(0, 8, 0.25);
  for (var i = 0; i < xy.length; i++) {
    f[i] = (xy[i] as num).toDouble();
  }
  return f.buffer.asUint8List();
}

/// tool/export_network_goldens.py `_setup`, from the exported library.
List<(String, List<Object?>)> setup() {
  final out = <(String, List<Object?>)>[];
  var t = 1700000000;
  for (final (ai0, a) in (golden['library'] as List).indexed) {
    final ai = ai0 + 1;
    final [artist, album, genre, tracks] = a as List;
    out.add(('INSERT INTO artists (id, name) VALUES (?, ?)', [ai, artist]));
    out.add((
      'INSERT INTO albums (id, artist_id, title, genre) VALUES (?, ?, ?, ?)',
      [ai, ai, album, genre],
    ));
    for (final (n0, tr) in (tracks as List).indexed) {
      final n = n0 + 1;
      final [title, path, coords, pc] = tr as List;
      t++;
      final added = artist == 'Delta' ? 1700000000 : t;
      out.add((
        'INSERT INTO tracks (album_id, title, track_num, duration, path, '
            "format, added_date) VALUES (?, ?, ?, ?, ?, 'FLAC', ?)",
        [ai, title, n, 180.5 + n, path, added],
      ));
      if (pc != null) {
        // A play count is its completed plays: the library keeps the history.
        for (var i = 0; i < (pc as num); i++) {
          out.add((
            'INSERT INTO playback_history (track_path, played_at, event) '
                "VALUES (?, ?, 'completed')",
            [path, 1700100000 + i],
          ));
        }
        out.add((
          'INSERT INTO play_counts (track_path, count, pca_coords) '
              'VALUES (?, ?, ?)',
          [path, pc, if (coords == null) null else blob(coords as List)],
        ));
      }
    }
  }
  return out;
}

void main() {
  late Directory dir;
  late String path;
  late LibraryRepository repo;

  group('on the synthetic library', () {
    setUpAll(() async {
      dir = Directory.systemTemp.createTempSync('network');
      path = '${dir.path}/library.db';
      final empty = await LibraryRepository.open(
        '${dir.path}/empty.db',
        writable: true,
      );
      expect(await empty.hasPcaCoords(), golden['has_pca_empty']);
      await empty.close();
      repo = await LibraryRepository.open(
        path,
        writable: true,
        fletSeed: setup(),
      );
    });
    tearDownAll(() async {
      await repo.close();
      dir.deleteSync(recursive: true);
    });

    List<List<Object?>> edges() {
      final db = sqlite3.open(path, mode: OpenMode.readOnly);
      try {
        return [
          for (final r in db.select(
            'SELECT track_path, neighbor_path, weight, edge_kind '
            'FROM track_neighbors ORDER BY track_path, neighbor_path, edge_kind',
          ))
            [for (var i = 0; i < 4; i++) r.columnAt(i)],
        ];
      } finally {
        db.close();
      }
    }

    test(
      'build_metadata_edges, then get_neighbors and the coordinates',
      () async {
        final k3 = golden['edges_k3'] as Map<String, dynamic>;
        expect(await repo.buildMetadataEdges(3), (k3['count'] as List)[0]);
        expect(norm(edges()), norm(noGone(k3['rows'])));
        final k30 = golden['edges_k30'] as Map<String, dynamic>;
        expect(await repo.buildMetadataEdges(), (k30['count'] as List)[0]);
        expect(norm(edges()), norm(noGone(k30['rows'])));
        await repo.debugExecute([
          for (final e in (golden['extra_edges'] as List).cast<List<dynamic>>())
            (
              'INSERT OR REPLACE INTO song_neighbors '
                  '(song_id, neighbor_id, weight, edge_kind) '
                  'SELECT a.song_id, b.song_id, ?, ? FROM files a, files b '
                  'WHERE a.path = ? AND b.path = ?',
              [e[2], e[3], e[0], e[1]],
            ),
        ]);
        await repo.buildMetadataEdges();
        expect(norm(edges()), norm(noGone(golden['edges_final'])));

        expect(await repo.hasPcaCoords(), golden['has_pca']);
        for (final MapEntry(:key, :value)
            in (golden['neighbors'] as Map<String, dynamic>).entries) {
          final [p, k] = key.split('|');
          final got = await repo.networkNeighbors(p, int.parse(k));
          expect(
            norm([for (final n in got) neighborRow(n)]),
            norm(noGone(value)),
            reason: key,
          );
        }
      },
    );
  });
}
