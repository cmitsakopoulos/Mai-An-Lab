import 'package:mai_an_core/song_fork.dart';

import '../player/player_controller.dart';
import '../player/queue_entry.dart';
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
    'player.fork',
    'player.take_route',
    'player.route_back',
  ];

  void registerRpc(RpcRegistry rpc) => rpc.registerAll([
    RpcMethod(name: 'player.routes', version: 1, handler: (p, _) => routes(p)),
    RpcMethod(name: 'player.fork', version: 1, handler: (_, _) => fork()),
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

  static Map<String, Object?> _song(QueueEntry s) => {
    'path': s.path,
    'title': s.title,
    'artist': s.artist,
    'dur': (s.duration * 1000).round(),
  };

  /// Where the listener has been, as this phone keeps it: the route being
  /// followed ([AutoPlay.back]), what waits in their own queue, the route
  /// left last, and how many turns were taken. The Companion only shows it.
  Map<String, Object?> fork() {
    final ap = player()?.autoplay;
    final left = ap?.left;
    return {
      'turns': ap?.turns ?? 0,
      if (ap?.back case final b?) ...{
        'on': b.label,
        if (b.shuffled) 'shuffled': true,
        'home': [for (final s in ap!.homeRows.take(3)) _song(s)],
      },
      if (left != null)
        'left': {
          'label': left.label,
          'songs': [for (final s in left.songs.take(_most)) _song(s)],
        },
    };
  }

  /// Songs of a route sent, or taken, at once.
  static const _most = 20;

  /// The routes after `path`: the song playing on the phone, or with `here`
  /// one that plays on the computer. `avoid`: what is queued there.
  Future<Map<String, Object?>> routes(Map<String, Object?> f) async {
    final p = player();
    final path = f['path'];
    if (path is! String || path.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Which song?');
    }
    final ap = p?.autoplay;
    final found = ap == null
        ? const <SongRoute>[]
        : f['here'] == true
        ? await ap.routesFrom(path, avoid: _paths(f['avoid'], 500).toSet())
        : p!.currentPath == path && SongRoutes.hasFork(p)
        ? await ap.offers()
        : const <SongRoute>[];
    return {
      'path': path,
      'routes': [
        for (final r in found)
          {
            'label': r.label,
            'songs': [for (final s in r.songs) _song(s)],
          },
      ],
      'fork': fork(),
    };
  }

  /// Goes on with `paths` after `from`, which must still be playing.
  Future<Map<String, Object?>> take(Map<String, Object?> f) async {
    final p = player();
    final ap = p?.autoplay;
    if (p == null || ap == null) {
      throw const RpcException(RpcException.unavailable, 'Nothing is loaded');
    }
    final paths = _paths(f['paths'], _most);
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
    final modes = _modes(p);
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
    return {'ok': true, 'said': said, ..._after(p, modes)};
  }

  static (bool, bool?) _modes(PlayerController p) =>
      (p.shuffle, p.autoplay?.enabled);

  /// What a turn left behind. `more`: Auto-Play or shuffle changed as well,
  /// which the road can't show.
  Map<String, Object?> _after(PlayerController p, (bool, bool?) before) => {
    'more': _modes(p) != before,
    'fork': fork(),
  };

  Map<String, Object?> back() {
    final p = player();
    if (p?.autoplay?.back == null) {
      throw const RpcException(
        RpcException.unavailable,
        'There is no queue to go back to',
      );
    }
    final modes = _modes(p!);
    final said = SongRoutes.goOn(
      p,
      const SongRoute(label: '', songs: [], kind: WayKind.home),
    );
    return {'ok': true, 'said': said, ..._after(p, modes)};
  }
}
