import 'dart:math' as math;

import 'station.dart';

/// Another way to go from a song: how it differs, in a word or two, and its
/// first songs.
typedef Alternative = ({String label, List<String> paths});

/// The fewest songs a way must have to be offered.
const _enough = 5;

/// The least affinity an artist of another genre may have. Less would be a
/// jump, not a turn.
const _related = .1;

/// At most two other ways to go after [seed]: one to a neighbouring genre and
/// one to a clearly calmer or livelier song by a closely related artist.
/// Nothing weak fills an empty place.
///
/// The station's own runners-up can't serve: they share the next song's main
/// genre, which is what a station is for.
///
/// It gives way between its parts, so that no frame waits for all of it.
Future<List<Alternative>> alternativesTo(
  StationSource src,
  String seed, {
  Set<String> avoid = const {},
  required StationHandle Function(String path, Set<String> avoid) open,
}) async {
  final s = src.indexOf[seed];
  if (s == null) return const [];
  final g = src.graph, u = g.unitOf[s], row = g.row(u);
  final near = [
    for (var v = 0; v < g.length; v++)
      if (v != u && row[v] >= _related) v,
  ]..sort((a, b) => row[b].compareTo(row[a]));

  /// How alike two songs sound, -1 to 1.
  double alike(int j) {
    var d = 0.0;
    for (var k = 0; k < src.dim; k++) {
      d += src.xUnit[s * src.dim + k] * src.xUnit[j * src.dim + k];
    }
    return d;
  }

  final taken = {...avoid, seed};
  List<String>? wayFrom(int j) {
    final path = src.paths[j];
    final more = open(path, {...taken, path}).take(_enough - 1);
    return more.length < _enough - 1 ? null : [path, ...more];
  }

  final out = <Alternative>[];

  // Another genre: the closest artist whose main one isn't among this one's.
  final mine = g.topTagsOf(u, limit: 3).toSet();
  if (mine.isNotEmpty) {
    var tries = 0;
    for (final v in near) {
      final tag = g.topTagsOf(v, limit: 1).firstOrNull;
      if (tag == null || mine.contains(tag)) continue;
      // Their song that follows this one best.
      int? best;
      for (final j in g.tracksOf[v]) {
        if (taken.contains(src.paths[j])) continue;
        if (best == null || alike(j) > alike(best)) best = j;
      }
      final way = best == null ? null : wayFrom(best);
      if (way != null) {
        out.add((label: tag, paths: way));
        taken.addAll(way);
        break;
      }
      // Each try opens a station.
      if (++tries == 3) break;
    }
  }
  await Future<void>.delayed(Duration.zero);

  // Another mood: clearly means by more than this library usually varies.
  final step = math.max(_energySpread(src), 1e-6);
  int? best;
  var bestScore = double.negativeInfinity;
  for (final v in near.take(25)) {
    if (row[v] < .4) break;
    for (final j in g.tracksOf[v]) {
      final far = (src.energy[j] - src.energy[s]).abs() / step;
      if (far < 1 || src.energy[j] <= 0 || taken.contains(src.paths[j])) {
        continue;
      }
      final score = row[v] + alike(j);
      if (score > bestScore) (best, bestScore) = (j, score);
    }
  }
  if (best != null && src.energy[s] > 0) {
    if (wayFrom(best) case final way?) {
      out.add((
        label: src.energy[best] < src.energy[s] ? 'Calmer' : 'More energy',
        paths: way,
      ));
    }
  }
  return out;
}

final _spreads = Expando<double>();

/// The standard deviation of the library's energy, over the songs that have
/// one.
double _energySpread(StationSource src) => _spreads[src] ??= () {
  final e = [
    for (final v in src.energy)
      if (v > 0) v,
  ];
  if (e.length < 2) return double.infinity;
  final mean = e.reduce((a, b) => a + b) / e.length;
  final sum = e.fold(0.0, (t, v) => t + (v - mean) * (v - mean));
  return math.sqrt(sum / e.length);
}();
