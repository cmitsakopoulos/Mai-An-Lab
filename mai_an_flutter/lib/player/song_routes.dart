import 'dart:async';

import 'package:flutter/foundation.dart';

import 'playback_backend.dart';
import 'player_controller.dart';
import 'queue_entry.dart';

/// Another way to go after the playing song: a run of songs, and in a word or
/// two how they differ ("Jazz", "Calmer").
class SongRoute {
  const SongRoute({required this.label, required this.songs});
  final String label;
  final List<QueueEntry> songs;
}

/// The other ways to go at the end of the playing song, and the one being
/// looked at. Looking changes nothing; [take] makes one edit of the queue.
class SongRoutes extends ChangeNotifier {
  /// Follows [player]: every song gets its own routes, looked for once and
  /// never waited for. Without one, [show] sets them.
  SongRoutes([this.player]) {
    _follow = player == null
        ? null
        : (Listenable.merge([player, ?player!.computer, player!.position])
            ..addListener(_look));
    _look();
  }

  final PlayerController? player;
  late final Listenable? _follow;

  /// The search starts once a change of song has settled.
  @visibleForTesting
  static Duration settle = const Duration(milliseconds: 700);

  /// The player prepares the next song before this one ends. Looking stops
  /// when this little is left, and nothing can be taken after it.
  static const deadline = Duration(milliseconds: 2500);

  /// At most two, nearest first.
  List<SongRoute> get routes => _routes;
  List<SongRoute> _routes = const [];

  int? get picked => _picked;
  int? _picked;
  SongRoute? get route => switch (_picked) {
    final i? when i < _routes.length => _routes[i],
    _ => null,
  };

  /// The row the routes start from.
  QueueEntry? _from;
  bool _away = false;
  Timer? _wait;
  bool _disposed = false;

  bool get canGoBack => player?.autoplay?.back != null;

  @override
  void dispose() {
    _disposed = true;
    _wait?.cancel();
    _hintOver?.cancel();
    _follow?.removeListener(_look);
    super.dispose();
  }

  /// Whether to say how this works. Once, the first time there is another way
  /// to go, for long enough to read it.
  bool get hint => _hint && _routes.isNotEmpty;
  bool _hint = false;
  Timer? _hintOver;
  static const hintPref = 'road_hint_seen';

  void _sayOnce() {
    final prefs = player?.prefs;
    if (prefs == null || _routes.isEmpty || prefs.getBool(hintPref)) return;
    prefs.set(hintPref, true);
    _hint = true;
    _hintOver = Timer(const Duration(seconds: 8), () {
      _hint = false;
      notifyListeners();
    });
  }

  void show(List<SongRoute> routes) {
    if (_disposed || routes.isEmpty && _routes.isEmpty) return;
    _routes = routes;
    _picked = null;
    _sayOnce();
    notifyListeners();
  }

  void _look() {
    final p = player;
    if (p == null || _disposed) return;
    // Back on the own queue, by whichever switch: the same forks again.
    if (_away && !canGoBack) _from = null;
    _away = canGoBack;
    final from = hasFork(p) ? p.queue.current : null;
    if (identical(from, _from)) {
      if (_picked != null && _tooLate) cancel();
      return;
    }
    _from = from;
    _wait?.cancel();
    show(const []);
    if (from == null) return;
    _wait = Timer(settle, () async {
      final found = await p.autoplay?.routesFrom(from.path) ?? const [];
      if (identical(_from, from) && !_tooLate) show(found);
    });
  }

  bool get _tooLate => player != null && tooLate(player!);

  static bool tooLate(PlayerController p) =>
      p.duration > Duration.zero && p.duration - p.livePosition < deadline;

  /// Whether the playing song has a fork at its end: one that repeats has
  /// none, and a computer plays its own queue.
  static bool hasFork(PlayerController p) =>
      p.computer?.active != true && p.repeat != Repeat.one && !p.stopped;

  void pick(int i) {
    if (i == _picked || i < 0 || i >= _routes.length || _tooLate) return;
    _picked = i;
    _hint = false;
    _hintOver?.cancel();
    notifyListeners();
  }

  void cancel() {
    if (_picked == null) return;
    _picked = null;
    notifyListeners();
  }

  /// Goes the picked way after the playing song. What changed, in words, or
  /// null when the song had moved on.
  String? take() {
    final p = player, way = route;
    if (p == null || way == null) return null;
    if (_tooLate || !identical(p.queue.current, _from)) {
      cancel();
      return null;
    }
    final said = go(p, way);
    // The fork has been passed. The next song brings its own.
    if (said != null) show(const []);
    return said;
  }

  /// Goes [way] after [p]'s playing song, and says what changed.
  static String? go(PlayerController p, SongRoute way) {
    final ap = p.autoplay;
    if (ap == null) return null;
    final shuffled = p.shuffle, on = ap.enabled;
    if (!ap.takeRoute(way.songs)) return null;
    return [
      '${way.label} after this song.',
      if (shuffled) 'Shuffle is off.',
      if (!on) 'Auto-Play is on.',
    ].join(' ');
  }

  void goBack() => player?.autoplay?.goBack();
}
