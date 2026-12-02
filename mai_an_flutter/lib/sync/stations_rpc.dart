import '../stations/station.dart';
import 'rpc.dart';

/// Phone-side RPC service for Stations & explained random walks (Phase B7).
///
/// Runs deterministic walks on the phone's [StationSource] and returns the
/// full explain trace (seed, steps, candidate breakdowns, scores, why chosen)
/// plus the 2D artist/genre neighborhood subgraph for Mac canvas rendering.
class RemoteStationsService {
  RemoteStationsService({required this.stations});

  final Future<StationSource?> Function() stations;

  static const rpcMethodNames = ['stations.status', 'stations.walk'];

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
    ]);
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
      throw const RpcException(
        RpcException.badArgs,
        'Missing seed track path',
      );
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
    final maxPerArtist =
        ((params['maxPerArtist'] as num?)?.toInt() ?? 2).clamp(1, 10);
    final maxPerAlbum =
        ((params['maxPerAlbum'] as num?)?.toInt() ?? 1).clamp(1, 10);
    final maxCandidates =
        ((params['maxCandidates'] as num?)?.toInt() ?? 6).clamp(1, 12);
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
