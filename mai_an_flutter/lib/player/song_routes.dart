import 'package:flutter/foundation.dart';

import 'queue_entry.dart';

/// Another way to go after the playing song: a run of songs, and in a word or
/// two how they differ ("Jazz", "Calmer").
class SongRoute {
  const SongRoute({required this.label, required this.songs});
  final String label;
  final List<QueueEntry> songs;
}

/// The other ways to go at the end of the playing song, and the one being
/// looked at. Looking changes nothing.
class SongRoutes extends ChangeNotifier {
  /// At most two, nearest first.
  List<SongRoute> get routes => _routes;
  List<SongRoute> _routes = const [];

  int? get picked => _picked;
  int? _picked;
  SongRoute? get route => switch (_picked) {
    final i? when i < _routes.length => _routes[i],
    _ => null,
  };

  void show(List<SongRoute> routes) {
    if (identical(routes, _routes)) return;
    _routes = routes;
    _picked = null;
    notifyListeners();
  }

  void pick(int i) {
    if (i == _picked || i < 0 || i >= _routes.length) return;
    _picked = i;
    notifyListeners();
  }

  void cancel() {
    if (_picked == null) return;
    _picked = null;
    notifyListeners();
  }
}
