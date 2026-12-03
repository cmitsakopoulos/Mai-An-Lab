import 'dart:math' as math;

import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../stations/station.dart';
import 'rpc.dart';

typedef RoadmapLoader =
    Future<Map<String, Object?>> Function({
      required double distance,
      required int maxNeighbors,
      required int maxClusters,
    });

/// Phone-side RPC service for Stations, explained random walks (Phase B7),
/// and the live Queue Roadmap (Pack 1).
///
/// Runs deterministic walks on the phone's [StationSource] and returns the
/// full explain trace (seed, steps, candidate breakdowns, scores, why chosen)
/// plus the 2D artist/genre neighborhood subgraph for Mac canvas rendering.
class RemoteStationsService {
  RemoteStationsService({required this.stations, this.roadmapLoader});

  final Future<StationSource?> Function() stations;
  final RoadmapLoader? roadmapLoader;

  static const rpcMethodNames = [
    'stations.status',
    'stations.walk',
    'stations.roadmap',
  ];

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(
        name: 'stations.status',
        version: 1,
        mutates: false,
        handler: (_, _) => status(),
      ),
      RpcMethod(
        name: 'stations.walk',
        version: 1,
        mutates: false,
        handler: (p, _) => walk(p),
      ),
      if (roadmapLoader != null)
        RpcMethod(
          name: 'stations.roadmap',
          version: 1,
          mutates: false,
          handler: (p, _) => roadmap(p),
        ),
    ]);
  }

  Future<Map<String, Object?>> roadmap(Map<String, Object?> params) async {
    final loader = roadmapLoader;
    if (loader == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Queue roadmap is not available on this phone',
      );
    }
    final distance = ((params['distance'] as num?)?.toDouble() ?? 0.35).clamp(
      0.0,
      1.0,
    );
    final maxNeighbors = ((params['maxNeighbors'] as num?)?.toInt() ?? 16)
        .clamp(4, 32);
    final maxClusters = ((params['maxClusters'] as num?)?.toInt() ?? 10).clamp(
      0,
      20,
    );
    return loader(
      distance: distance,
      maxNeighbors: maxNeighbors,
      maxClusters: maxClusters,
    );
  }

  /// Build the Queue Roadmap snapshot from [repo] and [player], matching
  /// Android's `QueueRoadmap` widget.
  static Future<Map<String, Object?>> buildRoadmap({
    required LibraryRepository? repo,
    required PlayerController? player,
    double distance = 0.35,
    int maxNeighbors = 16,
    int maxClusters = 10,
  }) async {
    if (repo == null || player == null) {
      return const {
        'hasPca': false,
        'current': null,
        'upcoming': <Object?>[],
        'neighbors': <Object?>[],
        'clusters': <Object?>[],
      };
    }
    final hasPca = await repo.hasPcaCoords();
    if (!hasPca) {
      return const {
        'hasPca': false,
        'current': null,
        'upcoming': <Object?>[],
        'neighbors': <Object?>[],
        'clusters': <Object?>[],
      };
    }
    final all = await repo.allPcaCoords();
    final placeable = [
      for (final r in all)
        if (r.placeable) r,
    ];
    if (placeable.isEmpty) {
      return const {
        'hasPca': false,
        'current': null,
        'upcoming': <Object?>[],
        'neighbors': <Object?>[],
        'clusters': <Object?>[],
      };
    }
    final byPath = {for (final r in placeable) r.path: r};
    final curPath = player.currentPath;
    final curRow = byPath[curPath];
    final curCoords = curRow?.coords;
    final cx = curCoords != null ? curCoords[0] : 0.0;
    final cy = curCoords != null ? curCoords[1] : 0.0;

    final curEntry = player.nowPlaying;
    final currentJson = curEntry == null
        ? null
        : {
            'path': curEntry.path,
            'title': curEntry.title,
            'artist': curEntry.artist,
            'genre': curRow?.genre ?? '',
            'hasCoords': curCoords != null,
            'x': 0.0,
            'y': 0.0,
          };

    final used = <String>{if (curPath.isNotEmpty) curPath};
    final upcoming = <Map<String, Object?>>[];
    final upEntries = player.queue.isEmpty
        ? const <(int, dynamic)>[]
        : player.queue
              .upcoming(player.shuffleIndices)
              .skip(1)
              .take(12)
              .toList();
    for (var idx = 0; idx < upEntries.length; idx++) {
      final e = upEntries[idx].$2;
      final p = e.path as String;
      used.add(p);
      final r = byPath[p];
      final c = r?.coords;
      upcoming.add({
        'step': idx + 1,
        'path': p,
        'title': e.title,
        'artist': e.artist,
        'genre': r?.genre ?? '',
        'autoplay': e.autoplay == true,
        'x': c != null && curCoords != null ? c[0] - cx : null,
        'y': c != null && curCoords != null ? c[1] - cy : null,
      });
    }

    final neighbors = <Map<String, Object?>>[];
    if (curPath.isNotEmpty) {
      final rawNb = await repo.networkNeighbors(curPath, maxNeighbors);
      for (final n in rawNb) {
        if (used.contains(n.path)) continue;
        final r = byPath[n.path];
        final c = r?.coords;
        if (c == null || curCoords == null) continue;
        used.add(n.path);
        neighbors.add({
          'path': n.path,
          'title': n.title ?? r?.title ?? '',
          'artist': n.artist ?? r?.artist ?? '',
          'genre': r?.genre ?? '',
          'weight': double.parse(n.weight.toStringAsFixed(3)),
          'edgeKind': n.edgeKind,
          'x': c[0] - cx,
          'y': c[1] - cy,
        });
      }
    }

    final clusters = <Map<String, Object?>>[];
    if (curCoords != null && distance > 0.05 && maxClusters > 0) {
      final byDist = <(NetworkTrackRow, double)>[];
      var maxD = 0.0;
      for (final r in placeable) {
        if (used.contains(r.path)) continue;
        final c = r.coords!;
        final dx = c[0] - cx;
        final dy = c[1] - cy;
        final d = math.sqrt(dx * dx + dy * dy);
        if (d > maxD) maxD = d;
        byDist.add((r, d));
      }
      if (maxD > 0) {
        final limit = maxD * distance;
        final groups = <String, List<(NetworkTrackRow, double)>>{};
        for (final pair in byDist) {
          if (pair.$2 > limit) continue;
          final g = (pair.$1.genre ?? '').trim();
          final label = g.isNotEmpty
              ? g
              : (pair.$1.clusterId != null
                    ? 'Cluster ${pair.$1.clusterId}'
                    : 'Other');
          groups.putIfAbsent(label, () => []).add(pair);
        }
        final sortedGroups = groups.entries.toList()
          ..sort((a, b) => b.value.length.compareTo(a.value.length));
        for (final entry in sortedGroups.take(maxClusters)) {
          final members = entry.value;
          var sx = 0.0, sy = 0.0;
          for (final m in members) {
            sx += m.$1.coords![0] - cx;
            sy += m.$1.coords![1] - cy;
          }
          final mx = sx / members.length;
          final my = sy / members.length;
          // Representative = member closest to centroid.
          NetworkTrackRow rep = members.first.$1;
          var best = double.infinity;
          for (final m in members) {
            final ddx = (m.$1.coords![0] - cx) - mx;
            final ddy = (m.$1.coords![1] - cy) - my;
            final d = math.sqrt(ddx * ddx + ddy * ddy);
            if (d < best) {
              best = d;
              rep = m.$1;
            }
          }
          clusters.add({
            'label': entry.key,
            'count': members.length,
            'x': mx,
            'y': my,
            'representative': {
              'path': rep.path,
              'title': rep.title ?? '',
              'artist': rep.artist ?? '',
              'genre': rep.genre ?? entry.key,
            },
          });
        }
      }
    }

    return {
      'hasPca': true,
      'distance': distance,
      'autoplay': player.autoplay?.enabled ?? false,
      'autoplayGenre': player.autoplay?.currentGenre,
      'current': currentJson,
      'upcoming': upcoming,
      'neighbors': neighbors,
      'clusters': clusters,
    };
  }

  Future<Map<String, Object?>> status() async {
    final src = await stations();
    if (src == null || src.length == 0) {
      return {
        'ready': false,
        'indexedCount': 0,
        'artistCount': 0,
        'tagCount': 0,
        'dim': 0,
      };
    }
    return {
      'ready': true,
      'indexedCount': src.length,
      'artistCount': src.graph.length,
      'tagCount': src.graph.tags.length,
      'dim': src.dim,
      'hasTags': src.graph.hasTags,
    };
  }

  Future<Map<String, Object?>> walk(Map<String, Object?> params) async {
    final seed = params['seed'];
    if (seed is! String || seed.trim().isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing seed track path');
    }
    final src = await stations();
    if (src == null || src.length == 0) {
      throw const RpcException(
        RpcException.unavailable,
        'Acoustic graph is not built yet. Run audio analysis on the phone first.',
      );
    }
    if (!src.contains(seed)) {
      throw const RpcException(
        RpcException.notFound,
        'That track does not have acoustic coordinates yet. Analyse it first or pick another seed.',
      );
    }

    final length = ((params['length'] as num?)?.toInt() ?? 15).clamp(1, 80);
    final focused = params['focused'] == true;
    final maxPerArtist = ((params['maxPerArtist'] as num?)?.toInt() ?? 2).clamp(
      1,
      10,
    );
    final maxPerAlbum = ((params['maxPerAlbum'] as num?)?.toInt() ?? 1).clamp(
      1,
      10,
    );
    final maxCandidates = ((params['maxCandidates'] as num?)?.toInt() ?? 6)
        .clamp(1, 12);
    final avoid = [
      for (final p in (params['avoid'] as List? ?? const []))
        if (p is String && p.isNotEmpty) p,
    ];
    final reject = [
      for (final p in (params['reject'] as List? ?? const []))
        if (p is String && p.isNotEmpty) p,
    ];

    final trace = src.walkExplained(
      seed,
      length: length,
      avoid: avoid,
      reject: reject,
      maxPerArtist: maxPerArtist,
      maxPerAlbum: maxPerAlbum,
      focused: focused,
      maxCandidates: maxCandidates,
    );
    if (trace == null) {
      throw const RpcException(
        RpcException.notFound,
        'Could not start a station from that seed.',
      );
    }
    return trace;
  }
}
