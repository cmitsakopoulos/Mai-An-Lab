import '../player/player_controller.dart';
import '../player/song_routes.dart';
import 'rpc.dart';

/// The other ways to go after a song (docs/PLAYER_REDESIGN.md), for the
/// Companion's road: found by the phone's station engine, whoever plays, and
/// taken by the phone's player with the same rules as on the phone.
class RoutesRpc {
  RoutesRpc(this.player);

  final PlayerController? Function() player;

  static const rpcMethodNames = [
    'player.routes',
    'player.take_route',
    'player.route_back',
  ];

  void registerRpc(RpcRegistry rpc) => rpc.registerAll([
    RpcMethod(name: 'player.routes', version: 1, handler: (p, _) => routes(p)),
    RpcMethod(
      name: 'player.take_route',
      version: 1,
      mutates: true,
      summarize: (p) => 'label=${p['label']}',
      handler: (p, _) => take(p),
    ),
    RpcMethod(
      name: 'player.route_back',
      version: 1,
      mutates: true,
      handler: (_, _) => back(),
    ),
  ]);

  static List<String> _paths(Object? raw, int most) => [
    if (raw is List)
      for (final p in raw.take(most))
        if (p is String && p.isNotEmpty) p,
  ];

  /// The routes after `path`: the song playing on the phone, or with `here`
  /// one that plays on the computer. `avoid`: what is queued there.
  Future<Map<String, Object?>> routes(Map<String, Object?> f) async {
    final p = player();
    final path = f['path'];
    if (path is! String || path.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Which song?');
    }
    final forked =
        p?.autoplay != null &&
        (f['here'] == true || p!.currentPath == path && SongRoutes.hasFork(p));
    final found = forked
        ? await p!.autoplay!.routesFrom(
            path,
            avoid: _paths(f['avoid'], 500).toSet(),
          )
        : const <SongRoute>[];
    return {
      'path': path,
      'routes': [
        for (final r in found)
          {
            'label': r.label,
            'songs': [
              for (final s in r.songs)
                {
                  'path': s.path,
                  'title': s.title,
                  'artist': s.artist,
                  'dur': (s.duration * 1000).round(),
                },
            ],
          },
      ],
    };
  }

  /// Goes on with `paths` after `from`, which must still be playing.
  Future<Map<String, Object?>> take(Map<String, Object?> f) async {
    final p = player();
    final ap = p?.autoplay;
    if (p == null || ap == null) {
      throw const RpcException(RpcException.unavailable, 'Nothing is loaded');
    }
    final paths = _paths(f['paths'], 20);
    if (paths.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Which songs?');
    }
    final songs = await ap.rowsOf(paths);
    if (songs.isEmpty) {
      throw const RpcException(
        RpcException.notFound,
        'Those songs are not on the phone',
      );
    }
    final said =
        p.currentPath == f['from'] &&
            SongRoutes.hasFork(p) &&
            !SongRoutes.tooLate(p)
        ? SongRoutes.goOn(
            p,
            SongRoute(label: '${f['label'] ?? 'Another way'}', songs: songs),
          )
        : null;
    if (said == null) {
      throw const RpcException(
        RpcException.unavailable,
        'The song has moved on',
      );
    }
    return {'ok': true, 'said': said};
  }

  Map<String, Object?> back() {
    final ap = player()?.autoplay;
    if (ap?.back == null) {
      throw const RpcException(
        RpcException.unavailable,
        'There is no queue to go back to',
      );
    }
    ap!.goBack();
    return {'ok': true};
  }
}
