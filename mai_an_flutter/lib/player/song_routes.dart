import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/song_fork.dart';

import 'autoplay.dart';
import 'playback_backend.dart';
import 'player_controller.dart';
import 'queue_entry.dart';

/// Another way to go after the playing song: a run of songs, and in a word or
/// two how they differ ("Jazz", "Calmer").
class SongRoute {
  const SongRoute({
    required this.label,
    required this.songs,
    this.kind = WayKind.offer,
  });
  final String label;

  /// Empty only for a [WayKind.home] with nothing left, or shuffled again.
  final List<QueueEntry> songs;
  final WayKind kind;

  /// The listener has been there. One tap goes there: nothing is lost by it,
  /// because the road just left stays on the map.
  bool get known => kind != WayKind.offer;

  Way get way => Way(label, kind);
}

/// A turn that was just taken, for the road to turn with it: what was on
/// offer, which of it was [taken] and what was being looked at.
class RouteTurn {
  const RouteTurn({
    required this.routes,
    required this.taken,
    required this.picked,
    required this.main,
  });
  final List<SongRoute> routes;
  final int taken;
  final int? picked;

  /// Where the road that was straight ahead is now among
  /// [SongRoutes.routes], if it still leads anywhere.
  final int? main;
}

/// The other ways to go at the end of the playing song, and the one being
/// looked at. Looking changes nothing; [take] makes one edit of the queue.
class SongRoutes extends ChangeNotifier {
  /// Follows [player]: every song gets its own routes, looked for once and
  /// never waited for. Without one, [show] sets them.
  SongRoutes([this.player]) {
    _follow = player == null
        ? null
        : (Listenable.merge([
            player,
            ?player!.computer,
            ?player!.autoplay,
            player!.position,
          ])..addListener(_look));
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

  /// A single route turns right, not left.
  bool get mirrored => _mirrored;
  bool _mirrored = false;

  /// Whether the way [i] turns left.
  bool turnsLeft(int i) => _routes.length == 1 ? !_mirrored : i == 0;

  /// The last turn at this fork, wherever it was taken: here, in the list or
  /// on a computer. [turns] goes up with each.
  RouteTurn? get turn => _turn;
  RouteTurn? _turn;
  int get turns => _turnsHere;
  int _turnsHere = 0;

  /// The row the routes start from.
  QueueEntry? _from;

  /// [AutoPlay.turns] and [canGoBack], as last seen.
  late int _turnsSeen = player?.autoplay?.turns ?? 0;
  late bool _away = canGoBack;
  Timer? _wait;
  bool _disposed = false;

  /// The routes of a new song aren't known yet.
  bool get looking => _looking;
  bool _looking = false;

  /// Whether one of the roads leads home.
  bool get homeInSight => _routes.any((r) => r.kind == WayKind.home);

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
    if (prefs == null ||
        _routes.every((r) => r.known) ||
        prefs.getBool(hintPref)) {
      return;
    }
    prefs.set(hintPref, true);
    _hint = true;
    _hintOver = Timer(const Duration(seconds: 8), () {
      _hint = false;
      notifyListeners();
    });
  }

  void show(List<SongRoute> routes, {bool mirrored = false}) {
    if (_disposed || routes.isEmpty && _routes.isEmpty) return;
    _routes = routes;
    _mirrored = mirrored;
    _picked = null;
    _sayOnce();
    notifyListeners();
  }

  void _look() {
    final p = player;
    if (p == null || _disposed) return;
    final ap = p.autoplay;
    final turned = (ap?.turns ?? 0) != _turnsSeen, was = _away;
    _turnsSeen = ap?.turns ?? 0;
    _away = canGoBack;
    // The way back went without a turn (a radio was started): look again.
    if (!turned && was && !_away) _from = null;
    final from = hasFork(p) ? p.queue.current : null;
    if (identical(from, _from)) {
      if (from == null) return;
      if (turned) return _turned(ap!, was);
      if (_picked != null && _tooLate) cancel();
      _refreshHome(ap);
      return;
    }
    _from = from;
    _wait?.cancel();
    _looking = from != null;
    show(const []);
    if (from == null) return;
    _wait = Timer(settle, () async {
      final found = await p.autoplay?.offers() ?? const <SongRoute>[];
      if (_disposed || !identical(_from, from)) return;
      _looking = false;
      // Turned meanwhile: the roads are there already.
      if (_tooLate || _routes.isNotEmpty) return notifyListeners();
      _offer(found);
      notifyListeners();
    });
  }

  /// A new song's roads ([SongFork.offer]).
  void _offer(List<SongRoute> found) {
    final ap = player!.autoplay;
    if (ap == null) return;
    final fork = SongFork.offer(
      [for (final r in found) r.label],
      on: ap.back?.label,
      left: ap.left?.label,
    );
    _show(fork, found);
  }

  /// The roads of [fork], with what waits on each: the player's own record
  /// for the known ones, [from] for the rest.
  void _show(SongFork fork, List<SongRoute> from) {
    final ap = player!.autoplay!;
    show([
      for (final w in fork.ways)
        if (w == Way.home)
          _home(ap)
        else
          ?[?_leftRoad(ap), ...from].where((r) => r.way == w).firstOrNull,
    ], mirrored: fork.mirrored);
  }

  static SongRoute _home(AutoPlay ap) => SongRoute(
    label: Way.home.label,
    songs: ap.homeRows.take(3).toList(),
    kind: WayKind.home,
  );

  static SongRoute? _leftRoad(AutoPlay ap) => switch (ap.left) {
    final l? => SongRoute(
      label: Way.left(l.label).label,
      songs: l.songs,
      kind: WayKind.left,
    ),
    _ => null,
  };

  /// The queue took a turn at this fork, and the view turns with it
  /// ([SongFork.turned]).
  void _turned(AutoPlay ap, bool wasAway) {
    final before = _routes;
    final turn = SongFork(
      [for (final r in before) r.way],
      mirrored: _mirrored,
    ).turned(on: ap.back?.label, away: wasAway, left: ap.left?.label);
    _turn = switch (turn.taken) {
      final i? => RouteTurn(
        routes: before,
        taken: i,
        picked: _picked,
        main: turn.main,
      ),
      _ => null,
    };
    _turnsHere++;
    _wait?.cancel();
    _looking = false;
    _show(turn.fork, before);
  }

  /// Songs added on a route come first on the way home.
  void _refreshHome(AutoPlay? ap) {
    final i = _routes.indexWhere((r) => r.kind == WayKind.home);
    if (i < 0 || ap?.back == null) return;
    final now = _home(ap!);
    if (listEquals(now.songs, _routes[i].songs)) return;
    _routes = [..._routes]..[i] = now;
    notifyListeners();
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
    if (_routes[i].known) return;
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
  String? take() => switch (_picked) {
    final i? => go(i),
    _ => null,
  };

  /// Goes the way [i], looked at or not, like [take].
  String? go(int i) {
    final p = player;
    if (p == null || i < 0 || i >= _routes.length) return null;
    if (_tooLate || !identical(p.queue.current, _from)) {
      cancel();
      return null;
    }
    final said = goOn(p, _routes[i]);
    // The queue has said so already, unless nothing in it changed.
    if (said != null) _look();
    return said;
  }

  /// Goes [way] after [p]'s playing song, and says what changed.
  static String? goOn(PlayerController p, SongRoute way) {
    final ap = p.autoplay;
    if (ap == null) return null;
    final shuffled = p.shuffle, on = ap.enabled;
    if (way.kind == WayKind.home) {
      final b = ap.back;
      if (b == null) return null;
      ap.goBack();
      return [
        'Your queue after this song.',
        if (b.shuffled) 'Shuffle is on.',
        if (on && !ap.enabled) 'Auto-Play is off.',
      ].join(' ');
    }
    if (!ap.takeRoute(way.songs, label: way.label)) return null;
    return [
      '${way.label} after this song.',
      if (shuffled) 'Shuffle is off.',
      if (!on) 'Auto-Play is on.',
    ].join(' ');
  }

  void goBack() => player?.autoplay?.goBack();
}
