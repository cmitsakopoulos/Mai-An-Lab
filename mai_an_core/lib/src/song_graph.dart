import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'acoustic_geometry.dart';

/// The song graph every device builds for itself (5.1): coordinates in
/// `song_pca` and the artist tier of `song_neighbors`, both from what is
/// synced (`song_features`, songs, albums). The schema keeps these tables
/// per device and never syncs them; this is what fills them where the
/// phone's own builders (mai_an_flutter graph_build.dart and
/// network_queries.dart, over its compat views) don't run, so a computer
/// can draw the Queue Roadmap from its own catalogue.
///
/// Same maths as the phone ([buildAcousticGeometry]). Rows go in song-id
/// order, which may differ from the phone's, so the axes can come out
/// rotated or mirrored; distances and the roadmap's neighbourhoods don't.

/// `track_graph.DEFAULT_K_METADATA`.
const kSongArtistEdges = 30;

/// What a rebuild depends on: the analysed songs and the songs. When this
/// changes, [rebuildSongGraph] has something new to do.
String songGraphStamp(Database db) {
  final r = db
      .select(
        'SELECT (SELECT COUNT(*) FROM song_features) AS n, '
        '(SELECT MAX(analysed) FROM song_features) AS at, '
        '(SELECT COUNT(*) FROM songs) AS songs, '
        '(SELECT MAX(id) FROM songs) AS top',
      )
      .first;
  return '${r['n']}|${r['at']}|${r['songs']}|${r['top']}';
}

double _num(Object? v) => switch (v) {
  final num n => n.toDouble(),
  final String s => double.tryParse(s.trim()) ?? 0,
  _ => 0,
};

/// Where every analysed song sits by its sound, by song id; near ones sound
/// alike. Null while too few are analysed. Writes nothing.
AcousticGeometry? songGeometry(Database db, {int featuresVersion = 5}) {
  final rows = [
    for (final r in db.select(
      '''
      SELECT sf.song_id AS id, sf.timbre,
             COALESCE(sf.bpm, 0) AS bpm,
             COALESCE(sf.brightness, 0) AS brightness,
             COALESCE(sf.energy, 0) AS energy,
             COALESCE(sf.rolloff, 0) AS rolloff,
             COALESCE(sf.beat_strength, 0) AS beat_strength,
             COALESCE(sf.spectral_flatness, 0) AS spectral_flatness,
             COALESCE(sf.spectral_contrast, 0) AS spectral_contrast
      FROM song_features sf
      WHERE sf.timbre IS NOT NULL AND COALESCE(sf.version, 0) >= ?
      ORDER BY sf.song_id
      ''',
      [featuresVersion],
    ))
      FeatureInput(
        '${r['id']}',
        switch (r['timbre']) {
          final Uint8List b => b,
          _ => null,
        },
        [for (final k in kScalarOrder) _num(r[k])],
      ),
  ];
  return buildAcousticGeometry(rows);
}

/// Rebuilds the coordinates of every analysed song and the artist edges.
/// Returns how many songs got coordinates.
int rebuildSongGraph(Database db, {int featuresVersion = 5}) {
  final g = songGeometry(db, featuresVersion: featuresVersion);
  db.execute('BEGIN IMMEDIATE');
  try {
    if (g != null) {
      final up = db.prepare(
        'INSERT INTO song_pca (song_id, coords) VALUES (?, ?) '
        'ON CONFLICT(song_id) DO UPDATE SET coords = excluded.coords',
      );
      try {
        for (var i = 0; i < g.paths.length; i++) {
          up.execute([
            int.parse(g.paths[i]),
            Uint8List.sublistView(Float32List.fromList(g.row(i))),
          ]);
        }
      } finally {
        up.close();
      }
    }
    _artistEdges(db);
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
  return g?.paths.length ?? 0;
}

/// `build_metadata_edges` over songs: each song's same-album-artist songs,
/// newest added first, at most [kSongArtistEdges], weight 1.0.
void _artistEdges(Database db) {
  final byArtist = <int, List<int>>{};
  for (final r in db.select('''
      SELECT al.artist_id AS a, s.id AS id,
             (SELECT MIN(f.added) FROM files f WHERE f.song_id = s.id) AS added
      FROM songs s JOIN albums al ON al.id = s.album_id
      ORDER BY al.artist_id, added DESC, s.id
  ''')) {
    (byArtist[r['a'] as int] ??= []).add(r['id'] as int);
  }
  db.execute("DELETE FROM song_neighbors WHERE edge_kind = 'artist'");
  final ins = db.prepare(
    'INSERT OR REPLACE INTO song_neighbors '
    "(song_id, neighbor_id, weight, edge_kind) VALUES (?, ?, 1.0, 'artist')",
  );
  try {
    for (final ids in byArtist.values) {
      if (ids.length < 2) continue;
      for (final src in ids) {
        var n = 0;
        for (final dst in ids) {
          if (dst == src) continue;
          ins.execute([src, dst]);
          if (++n >= kSongArtistEdges) break;
        }
      }
    }
  } finally {
    ins.close();
  }
}

List<double>? _floats(Object? blob) {
  if (blob is! Uint8List || blob.lengthInBytes % 4 != 0) return null;
  final b = ByteData.sublistView(blob);
  return [
    for (var i = 0; i < blob.lengthInBytes; i += 4)
      b.getFloat32(i, Endian.little),
  ];
}

class _Song {
  _Song(
    this.id,
    this.coords,
    this.title,
    this.artist,
    this.genre,
    this.cluster,
  );
  final int id;
  final List<double> coords;
  final String title, artist, genre;
  final int? cluster;
}

/// The Queue Roadmap snapshot, as the phone's `stations.roadmap` answers it
/// (mai_an_flutter stations_rpc.dart `buildRoadmap`), from this catalogue.
///
/// [current] and [upcoming] are what the player shows: maps with `path`,
/// `title`, `artist` and `autoplay`; a path is any device's file of the
/// song, or the Mac player's `song:<id or uid>`. Neighbours and cluster
/// representatives are named by a file in the same place as the playing
/// one where there is one, else by a phone's file (what both players take
/// as a ref), so the player that plays it can.
Map<String, Object?> songRoadmap(
  Database db, {
  required Map<String, Object?>? current,
  List<Map<String, Object?>> upcoming = const [],
  double distance = 0.35,
  int maxNeighbors = 16,
  int maxClusters = 10,
  bool autoplay = false,
  String? autoplayGenre,
}) {
  const none = {
    'hasPca': false,
    'current': null,
    'upcoming': <Object?>[],
    'neighbors': <Object?>[],
    'clusters': <Object?>[],
  };
  final all = <int, _Song>{};
  for (final r in db.select('''
      SELECT p.song_id AS id, p.coords, p.cluster_id,
             s.title, COALESCE(ar.name, s.artist) AS artist,
             COALESCE(al.genre, s.genre) AS genre
      FROM song_pca p
      JOIN songs s ON s.id = p.song_id
      LEFT JOIN albums al ON al.id = s.album_id
      LEFT JOIN artists ar ON ar.id = al.artist_id
      WHERE p.coords IS NOT NULL
  ''')) {
    final c = _floats(r['coords']);
    if (c == null || c.length < 2) continue;
    final id = r['id'] as int;
    all[id] = _Song(
      id,
      c,
      (r['title'] as String?) ?? '',
      (r['artist'] as String?) ?? '',
      (r['genre'] as String?) ?? '',
      r['cluster_id'] as int?,
    );
  }
  if (all.isEmpty) return none;

  final songOf = db.prepare(
    'SELECT song_id, location_id FROM files WHERE path = ? LIMIT 1',
  );
  final fileIn = db.prepare(
    'SELECT f.path FROM files f JOIN locations l ON l.id = f.location_id '
    'WHERE f.song_id = ? '
    "ORDER BY (f.location_id = ?) DESC, (l.kind = 'phone') DESC, f.id LIMIT 1",
  );
  final byUid = db.prepare('SELECT id FROM songs WHERE uid = ?');
  try {
    (int, int)? resolve(Object? path) {
      if (path is! String || path.isEmpty) return null;
      if (path.startsWith('song:')) {
        final key = path.substring(5);
        final id =
            int.tryParse(key) ?? byUid.select([key]).firstOrNull?['id'] as int?;
        return id == null ? null : (id, -1);
      }
      final r = songOf.select([path]);
      return r.isEmpty
          ? null
          : (r.first['song_id'] as int, r.first['location_id'] as int);
    }

    final cur = resolve(current?['path']);
    final loc = cur?.$2 ?? -1;
    String pathOf(int song) {
      final r = fileIn.select([song, loc]);
      return r.isEmpty ? '' : r.first['path'] as String;
    }

    final curSong = cur == null ? null : all[cur.$1];
    final cx = curSong?.coords[0] ?? 0.0, cy = curSong?.coords[1] ?? 0.0;
    final used = <int>{?cur?.$1};

    final up = <Map<String, Object?>>[];
    for (final (i, e) in upcoming.take(12).indexed) {
      final s = resolve(e['path']);
      if (s != null) used.add(s.$1);
      final row = s == null ? null : all[s.$1];
      up.add({
        'step': i + 1,
        'path': e['path'],
        'title': e['title'] ?? row?.title ?? '',
        'artist': e['artist'] ?? row?.artist ?? '',
        'genre': row?.genre ?? '',
        'autoplay': e['autoplay'] == true,
        'x': row != null && curSong != null ? row.coords[0] - cx : null,
        'y': row != null && curSong != null ? row.coords[1] - cy : null,
      });
    }

    final neighbors = <Map<String, Object?>>[];
    if (cur != null && curSong != null) {
      for (final r in db.select(
        'SELECT neighbor_id AS id, weight, edge_kind FROM song_neighbors '
        'WHERE song_id = ? ORDER BY weight DESC, neighbor_id DESC LIMIT ?',
        [cur.$1, maxNeighbors],
      )) {
        final id = r['id'] as int;
        final s = all[id];
        if (s == null || used.contains(id)) continue;
        final path = pathOf(id);
        if (path.isEmpty) continue;
        used.add(id);
        neighbors.add({
          'path': path,
          'title': s.title,
          'artist': s.artist,
          'genre': s.genre,
          'weight': (r['weight'] as num).toDouble(),
          'edgeKind': r['edge_kind'],
          'x': s.coords[0] - cx,
          'y': s.coords[1] - cy,
        });
      }
    }

    final clusters = <Map<String, Object?>>[];
    if (curSong != null && distance > 0.05 && maxClusters > 0) {
      final byDist = <(_Song, double)>[];
      var maxD = 0.0;
      for (final s in all.values) {
        if (used.contains(s.id)) continue;
        final d = math.sqrt(
          math.pow(s.coords[0] - cx, 2) + math.pow(s.coords[1] - cy, 2),
        );
        if (d > maxD) maxD = d;
        byDist.add((s, d));
      }
      if (maxD > 0) {
        final limit = maxD * distance;
        final groups = <String, List<_Song>>{};
        for (final (s, d) in byDist) {
          if (d > limit) continue;
          final g = s.genre.trim();
          final label = g.isNotEmpty
              ? g
              : s.cluster != null
              ? 'Cluster ${s.cluster}'
              : 'Other';
          (groups[label] ??= []).add(s);
        }
        final sorted = groups.entries.toList()
          ..sort((a, b) => b.value.length.compareTo(a.value.length));
        for (final e in sorted.take(maxClusters)) {
          var sx = 0.0, sy = 0.0;
          for (final m in e.value) {
            sx += m.coords[0] - cx;
            sy += m.coords[1] - cy;
          }
          final mx = sx / e.value.length, my = sy / e.value.length;
          var rep = e.value.first;
          var best = double.infinity;
          for (final m in e.value) {
            final d = math.sqrt(
              math.pow(m.coords[0] - cx - mx, 2) +
                  math.pow(m.coords[1] - cy - my, 2),
            );
            if (d < best) {
              best = d;
              rep = m;
            }
          }
          clusters.add({
            'label': e.key,
            'count': e.value.length,
            'x': mx,
            'y': my,
            'representative': {
              'path': pathOf(rep.id),
              'title': rep.title,
              'artist': rep.artist,
              'genre': rep.genre.isEmpty ? e.key : rep.genre,
            },
          });
        }
      }
    }

    return {
      'hasPca': true,
      'distance': distance,
      'autoplay': autoplay,
      'autoplayGenre': autoplayGenre,
      'current': current == null
          ? null
          : {
              'path': current['path'],
              'title': current['title'] ?? curSong?.title ?? '',
              'artist': current['artist'] ?? curSong?.artist ?? '',
              'genre': curSong?.genre ?? '',
              'hasCoords': curSong != null,
              'x': 0.0,
              'y': 0.0,
            },
      'upcoming': up,
      'neighbors': neighbors,
      'clusters': clusters,
    };
  } finally {
    songOf.close();
    fileIn.close();
    byUid.close();
  }
}
