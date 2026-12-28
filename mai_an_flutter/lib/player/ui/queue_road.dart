import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:mai_an_core/song_fork.dart';
import 'package:mai_an_core/song_road.dart';

import '../../core/haptics.dart';
import '../../library/song_cover.dart';
import '../../ui/tokens.dart';
import '../playback_backend.dart';
import '../player_controller.dart';
import '../queue_entry.dart';
import '../song_clock.dart';
import '../song_routes.dart';
import 'cover_flight.dart';
import 'player_controls.dart';
import 'player_transport.dart';
import 'road_swing.dart';

/// The road's colours: the accent for the way that will be played, greys for
/// everything else.
class RoadColors {
  RoadColors.of(BuildContext context)
    : accent = controlAccent(context),
      ground = context.tones.bg,
      road = Color.lerp(context.tones.bg, context.tones.text, .26)!,
      side = Color.lerp(context.tones.bg, context.tones.text, .15)!,
      badge = Color.lerp(context.tones.bg, context.tones.text, .22)!,
      text = context.tones.text,
      dim = context.tones.dim;

  final Color accent, ground, road, side, badge, text, dim;
  Color get onAccent => Tokens.onAccent(accent);

  @override
  bool operator ==(Object other) =>
      other is RoadColors &&
      other.accent == accent &&
      other.ground == ground &&
      other.text == text;

  @override
  int get hashCode => Object.hash(accent, ground, text);
}

/// What is on the road: the playing song and the ones after it.
@visibleForTesting
class RoadScene {
  RoadScene(this.now, this.ahead, {this.more = false});

  /// Null while a computer plays something this queue doesn't hold.
  final QueueEntry? now;
  final List<QueueEntry> ahead;

  /// The road goes on past the last one shown.
  final bool more;

  static const _most = 10;

  factory RoadScene.of(PlayerTransport t) {
    final p = t.player;
    final now = p.queue.isEmpty || t.currentIndex == null
        ? null
        : p.queue.entries[t.currentIndex!];
    if (p.repeat == Repeat.one && now != null) return RoadScene(now, [now]);
    final after = t.upcoming.skip(now == null ? 0 : 1).take(_most + 1);
    final ahead = [for (final (_, row) in after) row];
    final loops = p.repeat == Repeat.all && ahead.length <= _most;
    if (loops && now != null) {
      // Round again from the top. Shuffled, the next round's order isn't
      // known yet, so the road just goes on.
      if (!p.shuffle) {
        ahead.addAll(
          p.queue.entries.take(
            math.min(p.queue.currentIndex + 1, _most - ahead.length),
          ),
        );
      }
      return RoadScene(now, ahead.take(_most).toList(), more: true);
    }
    return RoadScene(
      now,
      ahead.take(_most).toList(),
      more: ahead.length > _most || (p.autoplay?.enabled ?? false),
    );
  }

  bool same(RoadScene o) {
    if (!identical(now, o.now) ||
        more != o.more ||
        ahead.length != o.ahead.length) {
      return false;
    }
    for (var i = 0; i < ahead.length; i++) {
      if (!identical(ahead[i], o.ahead[i])) return false;
    }
    return true;
  }

  /// The same song can be queued, or come round, more than once.
  List<(QueueEntry, int)> get keys {
    final seen = Map<QueueEntry, int>.identity();
    return [
      for (final row in ahead)
        (row, seen.update(row, (n) => n + 1, ifAbsent: () => 0)),
    ];
  }
}

/// The queue as a road (docs/PLAYER_REDESIGN.md): the playing song is an
/// arrow driving towards the next one. Drag the arrow to seek, the road to
/// look ahead, tap a song for what can be done with it, or a grey road to go
/// another way.
///
/// The player leads and this follows: nothing here waits for an animation,
/// and none of them starts or stops playback. While driving it redraws only
/// the arrow, a few times a second at most.
class QueueRoad extends StatefulWidget {
  const QueueRoad({
    super.key,
    required this.player,
    required this.routes,
    required this.onSong,
    required this.onTurn,
    this.flight,
  });

  final PlayerController player;
  final SongRoutes routes;

  /// The covers arriving from the list.
  final CoverFlight? flight;

  /// A stop was tapped.
  final void Function(QueueEntry row, {required bool first}) onSong;

  /// A road the listener has been on before was tapped: to go there at once.
  final void Function(int way) onTurn;

  @override
  State<QueueRoad> createState() => _QueueRoadState();
}

class _QueueRoadState extends State<QueueRoad> with TickerProviderStateMixin {
  PlayerController get player => widget.player;
  SongRoutes get routes => widget.routes;
  PlayerTransport get transport => PlayerTransport(player);

  late final _follow = Listenable.merge([
    player,
    ?player.computer,
    ?player.autoplay,
  ]);
  late final SongClock _clock;
  final _scroll = ScrollController();

  late RoadScene _scene = RoadScene.of(transport);
  SongRoad? _road;

  /// The arrow: how far through the song it is drawn, 0 to 1.
  late final _at = AnimationController(vsync: this, value: _progress);

  /// 0 parked, 1 driving.
  late final _go = AnimationController(
    vsync: this,
    duration: Tokens.motionBase,
    value: transport.playing ? 1 : 0,
  );

  late bool _driving = transport.playing;

  /// The way ahead drawn once, when the road appears.
  late final _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  )..forward();

  /// From the places things had to the ones they have now.
  late final _trip = AnimationController(
    vsync: this,
    duration: Tokens.motionSong,
    value: 1,
  );
  Map<(QueueEntry, int), RoadPlace> _from = {};

  /// The song that just became the playing one, where it stood as a stop.
  (QueueEntry, RoadPlace)? _arriving;
  double _arrowFrom = 0;

  /// The view turning with a turn that was taken, for as long as [_trip].
  RoadSwing? _swing;
  late int _turnsSeen = routes.turns;

  /// The other ways coming into view, and one being picked.
  late final _turnsIn = AnimationController(
    vsync: this,
    duration: Tokens.motionSlow,
    value: routes.routes.isEmpty ? 0 : 1,
  );
  late final _pick = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );

  /// The route last picked: it stays drawn while the line swings back.
  int? _picked;

  /// The arrow is under a finger.
  bool _held = false;
  late final _grow = AnimationController(
    vsync: this,
    duration: Tokens.motionFast,
  );
  double _heldFrom = 0;
  bool _atEnd = false;

  double get _progress {
    final t = transport, whole = t.duration.inMilliseconds;
    return whole <= 0
        ? 0
        : (t.livePosition.inMilliseconds / whole).clamp(0.0, 1.0);
  }

  @override
  void initState() {
    super.initState();
    _clock = SongClock(player, next: _nextMove, onTime: _onTime);
    _follow.addListener(_sync);
    routes.addListener(_routesChanged);
    _trip.addStatusListener((s) {
      if (s.isCompleted && _swing != null) setState(() => _swing = null);
    });
  }

  @override
  void dispose() {
    _follow.removeListener(_sync);
    routes.removeListener(_routesChanged);
    _clock.dispose();
    _scroll.dispose();
    for (final c in [_at, _go, _intro, _trip, _turnsIn, _pick, _grow]) {
      c.dispose();
    }
    super.dispose();
  }

  // ── following the player ─────────────────────────────────────────────────

  /// When the arrow will have moved by a pixel. Never more than 8 times a
  /// second, however short the song.
  Duration? _nextMove(Duration now) {
    final road = _road, whole = transport.duration.inMilliseconds;
    if (road == null || whole <= 0) return null;
    final pixels =
        (road.start.y - road.fork.y) * MediaQuery.devicePixelRatioOf(context);
    return now + Duration(milliseconds: math.max(125, (whole / pixels).ceil()));
  }

  void _onTime(Duration now) {
    if (!mounted || _held) return;
    final to = _progress;
    // On its way already, after a seek or a change of song.
    if (_at.isAnimating) {
      if ((to - _slidingTo).abs() < .02) return;
    }
    if ((to - _at.value).abs() > .03) {
      _slidingTo = to;
      _at.animateTo(to, duration: Tokens.motionBase, curve: Curves.easeOut);
    } else {
      _at.value = to;
    }
  }

  double _slidingTo = 0;

  void _sync() {
    if (!mounted) return;
    final t = transport;
    if (t.playing != _driving) {
      _driving = t.playing;
      _driving ? _go.forward() : _go.reverse();
    }
    final scene = RoadScene.of(t);
    if (scene.same(_scene)) return;
    final road = _road;
    if (road == null) {
      _scene = scene;
      return;
    }
    final moved = !identical(scene.now, _scene.now);
    if (_swing != null && !moved && routes.routes.isNotEmpty) {
      // Auto-Play still adding its songs: they come round with the rest.
      setState(() => _scene = scene);
      return;
    }
    final arrow = _arrowUp(road);
    final places = _places(road);
    setState(() {
      _swing = null;
      _arriving = null;
      if (moved) {
        final now = scene.now;
        final stood = now == null ? null : places[(now, 0)];
        if (stood != null) _arriving = (now!, stood);
        // Going back: the song that was playing is a stop again, and comes
        // from where the arrow was.
        final was = _scene.now;
        if (was != null) {
          places[(was, 0)] = (x: road.start.x, up: arrow, size: 24, seen: 0);
        }
        _arrowFrom = arrow;
        _at
          ..stop()
          ..value = _progress;
        if (_scroll.hasClients && _scroll.offset > 0) {
          _scroll.animateTo(
            0,
            duration: Tokens.motionSlow,
            curve: Tokens.curveIn,
          );
        }
      }
      _from = places;
      _moved = moved;
      _scene = scene;
    });
    _trip
      ..duration = _arriving != null
          ? Tokens.motionSong
          : const Duration(milliseconds: 260)
      ..forward(from: 0);
  }

  bool _moved = false;

  void _toFork() {
    if (!_scroll.hasClients || _scroll.offset == 0) return;
    _scroll.animateTo(0, duration: Tokens.motionBase, curve: Tokens.curveIn);
  }

  void _routesChanged() {
    if (!mounted) return;
    if (routes.turns != _turnsSeen) {
      _turnsSeen = routes.turns;
      _turnRound();
      return;
    }
    setState(() {
      if (routes.picked case final i?) {
        if (_swing != null) {
          _swing = null;
          _trip.value = 1;
        }
        _picked = i;
        _pick.forward(from: 0);
        _toFork();
      } else if (routes.routes.isEmpty) {
        _pick.value = 0;
        _picked = null;
      } else {
        _pick.reverse();
      }
      if (routes.routes.isEmpty) {
        _turnsIn.value = 0;
      } else if (_turnsIn.value == 0) {
        _turnsIn.forward();
      }
    });
  }

  /// The queue took a turn at this fork, here or on a computer: the view
  /// turns with it. The song and the arrow go on as they were.
  void _turnRound() {
    final swing = MediaQuery.disableAnimationsOf(context) ? null : _asItWas();
    setState(() {
      _picked = null;
      _pick.value = 0;
      _turnsIn.value = routes.routes.isEmpty ? 0 : 1;
      _swing = swing;
      _arriving = null;
      _moved = false;
      _scene = RoadScene.of(transport);
    });
    _toFork();
    if (swing == null) {
      _trip.value = 1;
      return;
    }
    _trip
      ..duration = RoadSwing.time
      ..forward(from: 0);
  }

  /// Everything as it is drawn this moment, for a turn to start from.
  RoadSwing? _asItWas() {
    final turn = routes.turn, road = _road, was = _swing, v = _trip.value;
    if (turn == null ||
        road == null ||
        road.turns.length != turn.routes.length ||
        road.stops.length != _scene.ahead.length) {
      return null;
    }
    final pick = _picked == null ? 0.0 : Tokens.curveIn.transform(_pick.value);
    double lit(int i) => i == _picked ? pick : 0;
    double named(int i) =>
        (road.turns[i].centred ? 1 - lit(i) : 1) *
        (was == null ? 1 : RoadSwing.settled(v));
    RoadBend bend(int i) => was != null && i == was.main
        ? was.aheadAt(road, v)
        : RoadBend.of(road.turns[i], road);
    RoadBox up(RoadBox b) =>
        RoadBox(b.left, b.top - road.height, b.width, b.height);

    final keys = _scene.keys, places = _places(road);
    RoadPlace? next;
    if (places[keys.firstOrNull] case final p?) {
      next = (
        x: p.x,
        up: p.up,
        size: ui.lerpDouble(p.size, 36, pick)!,
        seen: p.seen * (1 - .5 * pick),
      );
    }
    final looked = lit(turn.taken);
    final main = turn.main == null ? null : routes.routes[turn.main!];
    final carried =
        next != null &&
        main?.songs.firstOrNull?.path == _scene.ahead.first.path;
    final previews = [
      if (_picked case final i? when pick > 0 && i < road.turns.length)
        for (final (k, s) in road.turns[i].stops.indexed)
          if (k + 1 < turn.routes[i].songs.length)
            (s, turn.routes[i].songs[k + 1]),
    ];
    RoadPlace previewed(RoadStop s) =>
        (x: s.at.x, up: road.height - s.at.y, size: s.size, seen: pick);
    final before = looked > 0 && previews.any((p) => p.$1.before);
    return RoadSwing(
      view: road.view,
      taken: bend(turn.taken),
      route: turn.routes[turn.taken],
      turn: road.turns[turn.taken],
      named: named(turn.taken),
      size: was != null && turn.taken == was.main && was.carried
          ? _carriedSize(was)
          : SongRoad.signSize + 8 * looked,
      lit: looked,
      previews: [
        if (looked > 0)
          for (final (s, _) in previews) previewed(s),
      ],
      before: before,
      ahead: was?.takenAt(road, v) ?? RoadBend.ahead(road),
      aheadEnd: switch (roadEnd(road, more: _scene.more, fade: _Roads._fade)) {
        final y? => y - road.height,
        _ => null,
      },
      next: next,
      main: turn.main,
      carried: carried,
      gone: [
        for (final (i, r) in turn.routes.indexed)
          if (i != turn.taken)
            RoadGone(
              route: r,
              turn: road.turns[i],
              bend: bend(i),
              lit: lit(i),
              named: named(i),
            ),
      ],
      ghosts: [
        for (final (k, key) in keys.indexed)
          if (places[key]!.seen * (1 - pick) > 0)
            RoadGhost(
              row: key.$1,
              at: (
                x: places[key]!.x,
                up: places[key]!.up,
                size: places[key]!.size,
                seen: places[key]!.seen * (1 - pick),
              ),
              cover: k > 0 || !carried,
              label: switch (road.stops[k].label) {
                final b? => up(b),
                _ => null,
              },
            ),
        // Names that stood before their covers go to the other side of them.
        if (before || looked == 0)
          for (final (s, row) in previews)
            RoadGhost(
              row: row,
              at: previewed(s),
              cover: looked == 0,
              label: up(s.label!),
              before: s.before,
              follows: before,
            ),
      ],
    );
  }

  /// The size of the cover on its way from being the next stop to a sign.
  double _carriedSize(RoadSwing w) => ui.lerpDouble(
    w.next!.size,
    SongRoad.signSize,
    RoadSwing.turned(_trip.value),
  )!;

  // ── where things are ─────────────────────────────────────────────────────

  /// Everything but the arrow moves in the second part of a change of song,
  /// once it has reached the stop.
  double get _glide => _swing != null
      ? RoadSwing.turned(_trip.value)
      : _arriving == null
      ? Tokens.curveIn.transform(_trip.value)
      : part(_trip.value, .4, 1, Curves.easeInOutCubic);

  /// The arrow's height above the bottom of the road.
  double _arrowUp(SongRoad road) {
    final rest = road.height - road.at(_at.value).y;
    if (!_moved || _trip.isCompleted) return rest;
    final stop = _arriving?.$2.up;
    if (stop == null) return ui.lerpDouble(_arrowFrom, rest, _glide)!;
    if (_trip.value < .4) {
      final t = part(_trip.value, 0, .4, Curves.easeInOut);
      return ui.lerpDouble(_arrowFrom, stop, t)!;
    }
    return ui.lerpDouble(stop, rest, _glide)!;
  }

  RoadPlace _rest(SongRoad road, int k) {
    final s = road.stops[k];
    return (x: s.at.x, up: road.height - s.at.y, size: s.size, seen: 1);
  }

  /// Every stop as it is drawn this moment.
  Map<(QueueEntry, int), RoadPlace> _places(SongRoad road) {
    final t = _glide;
    return {
      for (final (k, key) in _scene.keys.indexed)
        if (k < road.stops.length) key: _placeOf(road, k, key, t),
    };
  }

  RoadPlace _placeOf(SongRoad road, int k, (QueueEntry, int) key, double t) {
    final to = _rest(road, k);
    if (_trip.isCompleted) return to;
    if (_swing case final w?) return w.placeAt(road, k, to, _trip.value);
    final from = _from[key];
    if (from == null) return (x: to.x, up: to.up, size: to.size, seen: t);
    return lerpPlace(from, to, t);
  }

  // ── the arrow under a finger ─────────────────────────────────────────────

  /// It stops just short of the end: dragging seeks, it never skips.
  double get _furthest {
    final whole = transport.duration.inMilliseconds;
    return whole <= 0 ? 0 : math.max(0, 1 - 1500 / whole);
  }

  void _hold(double y) {
    if (transport.duration <= Duration.zero) return;
    Haptics.current?.trigger('select');
    _at.stop();
    _heldFrom = _at.value;
    _atEnd = false;
    setState(() => _held = true);
    _grow.forward();
  }

  void _drag(double dy) {
    final road = _road;
    if (!_held || road == null) return;
    final to = _at.value - dy / (road.start.y - road.fork.y);
    final end = to <= 0 || to >= _furthest;
    if (end && !_atEnd) Haptics.current?.trigger('select');
    _atEnd = end;
    _at.value = to.clamp(0.0, _furthest);
  }

  void _letGo({bool seek = true}) {
    if (!_held) return;
    final to = _at.value;
    setState(() => _held = false);
    _grow.reverse();
    if (seek) {
      transport.seek(transport.duration * to);
    } else {
      _clock.replan();
    }
  }

  // ── drawing ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final colors = RoadColors.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final road = _road = SongRoad.lay(
          width: box.maxWidth,
          height: math.max(240, box.maxHeight),
          stops: _scene.ahead.length,
          turns: routes.routes.length,
          mirrored: routes.mirrored,
          textScale: MediaQuery.textScalerOf(context).scale(13) / 13,
        );
        return Stack(
          children: [
            // Upside down: the road starts at the bottom, and dragging it
            // down shows what lies further ahead.
            SingleChildScrollView(
              controller: _scroll,
              reverse: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: routes.cancel,
                child: SizedBox(
                  width: road.width,
                  height: road.height,
                  child: _all(context, road, colors),
                ),
              ),
            ),
            // Stops slip away under the card rather than being cut off.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 34,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        colors.ground,
                        colors.ground.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 12,
              bottom: 12,
              child: _Recentre(scroll: _scroll, colors: colors),
            ),
          ],
        );
      },
    );
  }

  Widget _all(BuildContext context, SongRoad road, RoadColors colors) {
    final shown = _picked;
    // Built once here, and only moved while something glides.
    final stops = [
      for (final (k, key) in _scene.keys.indexed)
        (
          key,
          _Cover(
            row: key.$1,
            onTap: () => routes.picked != null
                ? routes.cancel()
                : widget.onSong(key.$1, first: k == 0),
            order: k == 0 ? 1 : 4.0 + k,
            next: k == 0,
          ),
          switch (road.stops[k].label) {
            final box? => _Names(
              row: key.$1,
              colors: colors,
              width: box.width,
              height: box.height,
            ),
            _ => null,
          },
        ),
    ];
    final arriving = _arriving;
    final arrivingCover = arriving == null
        ? null
        : _Art(arriving.$1, arriving.$2.size);
    final previews = [
      if (shown != null && shown < road.turns.length)
        for (final (k, s) in road.turns[shown].stops.indexed)
          if (k + 1 < routes.routes[shown].songs.length)
            (s, routes.routes[shown].songs[k + 1]),
    ];
    final swing = _swing;
    final ghosts = [
      for (final g in swing?.ghosts ?? const <RoadGhost>[])
        (
          g,
          g.cover ? _Art(g.row, g.at.size) : null,
          g.label == null
              ? null
              : _Names(
                  row: g.row,
                  colors: colors,
                  width: g.label!.width,
                  height: g.label!.height,
                  align: g.before ? TextAlign.end : TextAlign.start,
                ),
        ),
    ];
    return Stack(
      children: [
        Positioned.fill(
          child: CoverFlight.rest(
            widget.flight,
            RepaintBoundary(
              child: CustomPaint(
                painter: _Roads(
                  road: road,
                  colors: colors,
                  more: _scene.more,
                  turnsIn: _turnsIn,
                  pick: _pick,
                  picked: shown,
                  swing: swing,
                  trip: _trip,
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: AnimatedBuilder(
            animation: Listenable.merge([_trip, _pick, _turnsIn]),
            builder: (context, _) {
              final t = _glide;
              final pick = Tokens.curveIn.transform(_pick.value);
              final turns = Tokens.curveIn.transform(_turnsIn.value);
              return Stack(
                children: [
                  if (swing != null)
                    ..._leaving(road, swing, ghosts, colors, _trip.value),
                  if (arrivingCover != null && _trip.value < 1)
                    _at0(
                      road,
                      arriving!.$2,
                      arrivingCover,
                      seen: 1 - part(_trip.value, .15, .45, Curves.linear),
                    ),
                  // Under the stops: the way that is taken goes in front.
                  for (final (i, turn) in road.turns.indexed)
                    ..._turn(
                      road,
                      turn,
                      i,
                      colors,
                      // Beside a narrow road the picked way runs past the
                      // other's sign.
                      road.aside && shown != null && i != shown
                          ? turns * (1 - pick)
                          : turns,
                      i == shown ? pick : 0,
                    ),
                  for (final (k, (key, cover, names)) in stops.indexed)
                    ..._stop(road, k, key, cover, names, t, pick, colors),
                  for (final (s, row) in previews) ...[
                    Positioned(
                      left: s.at.x - s.size / 2,
                      top: s.at.y - s.size / 2,
                      child: _Fade(seen: pick, child: _Art(row, s.size)),
                    ),
                    Positioned(
                      left: s.label!.left,
                      top: s.label!.top,
                      child: _Fade(
                        seen: pick,
                        child: _Names(
                          row: row,
                          colors: colors,
                          width: s.label!.width,
                          height: s.label!.height,
                          align: s.before ? TextAlign.end : TextAlign.start,
                        ),
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _Drive(
                  road: road,
                  colors: colors,
                  arrowUp: () => _arrowUp(road),
                  tail: () => _arriving == null || _trip.isCompleted
                      ? 0
                      : part(_trip.value, 0, .3, Curves.easeIn) -
                            part(_trip.value, .4, .95, Curves.easeIn),
                  hasNext: _scene.ahead.isNotEmpty,
                  held: _held ? _heldFrom : null,
                  picked: shown,
                  swing: swing,
                  trip: _trip,
                  go: _go,
                  intro: _intro,
                  pick: _pick,
                  grow: _grow,
                  moves: Listenable.merge([
                    _at,
                    _go,
                    _intro,
                    _pick,
                    _grow,
                    _trip,
                  ]),
                ),
              ),
            ),
          ),
        ),
        _nowPlaying(road, colors),
      ],
    );
  }

  static Widget _at0(
    SongRoad road,
    RoadPlace p,
    Widget cover, {
    required double seen,
  }) => Positioned(
    left: p.x - p.size / 2,
    top: road.height - p.up - p.size / 2,
    child: _Fade(seen: seen, child: cover),
  );

  List<Widget> _stop(
    SongRoad road,
    int k,
    (QueueEntry, int) key,
    _Cover cover,
    _Names? names,
    double t,
    double pick,
    RoadColors colors,
  ) {
    final place = _placeOf(road, k, key, t);
    // Another way is being looked at: the next song steps back and the ones
    // after it go.
    final size = k == 0 ? ui.lerpDouble(place.size, 36, pick)! : place.size;
    final seen = place.seen * (k == 0 ? 1 - .5 * pick : 1 - pick);
    if (seen <= 0) return const [];
    final y = road.height - place.up;
    final swing = _swing, v = _trip.value;
    // The sign that was taken, turning into the song it led to.
    final sign = k == 0 && swing != null && !swing.route.known
        ? 1 - RoadSwing.unveiled(v)
        : 0.0;
    // To touch, never smaller than a fingertip.
    final touch = math.max(48.0, size + 6);
    return [
      Positioned(
        key: ValueKey(key),
        left: place.x - touch / 2,
        top: y - touch / 2,
        width: touch,
        height: touch,
        child: _Fade(
          seen: seen,
          child: Center(
            child: FlyingCover(
              row: key.$1,
              order: k,
              flight: key.$2 == 0 ? widget.flight : null,
              child: Container(
                width: size + 6,
                height: size + 6,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  // The next song is outlined; the others only stand clear of
                  // the road.
                  color: k > 0
                      ? colors.ground
                      : Color.lerp(
                          colors.accent,
                          colors.ground,
                          swing == null ? pick : 1 - RoadSwing.unveiled(v),
                        ),
                  borderRadius: BorderRadius.circular(
                    Tokens.tileRadius(size) + 3,
                  ),
                ),
                child: SizedBox.square(
                  dimension: size,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      FittedBox(child: cover),
                      if (sign > 0)
                        IgnorePointer(
                          child: _Fade(
                            seen: sign,
                            child: _Face(
                              swing!.turn.left
                                  ? Icons.turn_left_rounded
                                  : Icons.turn_right_rounded,
                              colors: colors,
                              lit: swing.lit,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      if (names != null)
        Positioned(
          left: road.stops[k].label!.left + place.x - road.stops[k].at.x,
          top: y - names.height / 2,
          // While it comes round it ends where the road's edge is.
          width: swing == null
              ? null
              : math.max(0, names.width - place.x + road.stops[k].at.x),
          child: _Fade(
            seen: swing == null
                ? place.seen * (1 - pick)
                : k == 0
                ? RoadSwing.settled(v)
                : place.seen *
                      // Those that were looked at come along with their song.
                      (swing.previews.isEmpty || swing.before
                          ? part(v, .5, 1, Curves.linear)
                          : 1),
            child: CoverFlight.rest(widget.flight, names),
          ),
        ),
    ];
  }

  /// What isn't on the road any more, fading as the view turns away from it.
  List<Widget> _leaving(
    SongRoad road,
    RoadSwing swing,
    List<(RoadGhost, _Art?, _Names?)> ghosts,
    RoadColors colors,
    double v,
  ) {
    final seen = RoadSwing.leaving(v);
    if (seen <= 0) return const [];
    final taken = swing.takenAt(road, v).to, slip = swing.slip(road);
    final along = taken.dx - swing.taken.to.dx;
    Widget name(Offset to, SongRoute route, RoadTurn turn, double named) =>
        Positioned(
          left: turn.label.left + to.dx - turn.sign.x,
          top: road.height + to.dy + turn.label.top - turn.sign.y,
          child: _Fade(seen: seen * named, child: _nameOf(route, turn, colors)),
        );
    Widget sign(Offset to, SongRoute route, bool left, double lit) =>
        Positioned(
          left: to.dx - 26,
          top: road.height + to.dy - 26,
          width: 52,
          height: 52,
          child: _Fade(
            seen: seen,
            child: Center(
              child: _Sign(
                route: route,
                left: left,
                shuffled: player.shuffle,
                colors: colors,
                lit: lit,
              ),
            ),
          ),
        );
    return [
      for (final (g, cover, names) in ghosts) ...[
        if (cover != null)
          Positioned(
            left: g.at.x - g.at.size / 2,
            top: road.height + slip - g.at.up - g.at.size / 2,
            child: _Fade(seen: g.at.seen * seen, child: cover),
          ),
        if (names != null)
          Positioned(
            left: g.label!.left + (g.follows ? along : 0),
            top: road.height + slip + g.label!.top,
            child: _Fade(seen: g.at.seen * seen, child: names),
          ),
      ],
      for (final g in swing.gone) ...[
        sign(_pushed(g, v, slip).to, g.route, g.turn.left, g.lit),
        name(_pushed(g, v, slip).to, g.route, g.turn, g.named),
      ],
      name(taken, swing.route, swing.turn, swing.named),
      // The road ends at this song now: the sign has nothing to become.
      if (_scene.ahead.isEmpty)
        sign(taken, swing.route, swing.turn.left, swing.lit),
    ];
  }

  Widget _nameOf(SongRoute route, RoadTurn turn, RoadColors colors) =>
      ExcludeSemantics(
        child: _TwoLines(
          route.label,
          route.songs.firstOrNull?.title ??
              (player.autoplay?.back?.shuffled == true
                  ? 'Shuffled'
                  : 'Ends here'),
          colors: colors,
          width: turn.label.width,
          height: turn.label.height,
          align: turn.centred ? TextAlign.center : TextAlign.start,
        ),
      );

  List<Widget> _turn(
    SongRoad road,
    RoadTurn turn,
    int i,
    RoadColors colors,
    double seen,
    double pick,
  ) {
    if (seen <= 0 || i >= routes.routes.length) return const [];
    final route = routes.routes[i];
    final song = route.songs.firstOrNull;
    final picked = routes.picked == i;
    final swing = _swing, v = _trip.value;
    var at = Offset(turn.sign.x, turn.sign.y);
    var size = SongRoad.signSize + 8 * pick;
    var named = seen, scale = .7 + .3 * seen;
    Color? edge;
    if (swing != null) {
      named = RoadSwing.settled(v);
      if (i != swing.main) {
        seen = named;
        scale = .7 + .3 * seen;
      } else {
        // The road that was ahead, on its way to the side.
        at = swing.aheadAt(road, v).to + Offset(0, road.height);
        if (swing.carried) {
          final t = RoadSwing.turned(v);
          seen = ui.lerpDouble(swing.next!.seen, 1, t)!;
          size = _carriedSize(swing);
          edge = Color.lerp(
            Color.lerp(colors.accent, colors.ground, swing.lit),
            colors.ground,
            t,
          );
        } else {
          seen = part(v, 0, .5, Curves.linear);
        }
      }
    }
    final says = song == null ? '' : '${song.title} by ${song.artist}';
    return [
      Positioned(
        key: ValueKey((route.kind, route.label)),
        left: at.dx - 26,
        top: at.dy - 26,
        width: 52,
        height: 52,
        child: Semantics(
          button: true,
          selected: picked,
          sortKey: OrdinalSortKey(2.0 + i),
          label: switch (route.kind) {
            WayKind.offer => 'Another way: ${route.label}. $says',
            WayKind.home => 'Back to my queue',
            WayKind.left => 'Back to ${route.label}',
          },
          value: !route.known || song == null ? null : 'Next: $says',
          hint: picked || route.known
              ? null
              : 'Look at this route. Nothing changes yet.',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (picked) return;
              if (route.known) return widget.onTurn(i);
              Haptics.current?.trigger('route_pick');
              routes.pick(i);
            },
            child: _Fade(
              seen: seen,
              child: OverflowBox(
                minWidth: 0,
                minHeight: 0,
                maxWidth: 60,
                maxHeight: 60,
                child: Transform.scale(
                  scale: scale,
                  child: _Sign(
                    route: route,
                    left: turn.left,
                    shuffled: player.autoplay?.back?.shuffled == true,
                    colors: colors,
                    lit: pick,
                    size: size,
                    edge: edge,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: turn.label.left + at.dx - turn.sign.x,
        top: turn.label.top + at.dy - turn.sign.y,
        child: _Fade(
          // Its name makes room for its songs.
          seen: named * (turn.centred ? 1 - pick : 1),
          child: _nameOf(route, turn, colors),
        ),
      ),
    ];
  }

  /// The arrow's names or, while it is dragged, the time; and the place to
  /// take hold of it.
  Widget _nowPlaying(SongRoad road, RoadColors colors) {
    final box = road.nowLabel(road.start.y);
    final names = _TwoLines(
      transport.title ?? '',
      transport.artist ?? '',
      colors: colors,
      width: box.width,
      height: box.height,
      strong: true,
    );
    return Positioned.fill(
      child: AnimatedBuilder(
        animation: Listenable.merge([_at, _trip, _grow]),
        builder: (context, _) {
          final y = road.height - _arrowUp(road);
          final names0 = _held
              ? null
              : Positioned(
                  left: box.left,
                  top: road.nowLabel(y).top,
                  child: _Fade(
                    // New names once the arrow has arrived.
                    seen: _moved && _arriving != null
                        ? part(_trip.value, .45, .9, Curves.linear)
                        : 1,
                    child: MergeSemantics(
                      child: Semantics(
                        sortKey: const OrdinalSortKey(0),
                        label: transport.playing ? 'Playing' : 'Paused',
                        child: names,
                      ),
                    ),
                  ),
                );
          return Stack(
            children: [
              ?names0,
              if (_held)
                Positioned(
                  left: road.start.x + 42,
                  top: y - 18,
                  child: _Time(transport.duration * _at.value, colors: colors),
                ),
              Positioned(
                left: road.start.x - 28,
                top: y - 28,
                width: 56,
                height: 56,
                child: ExcludeSemantics(
                  child: GestureDetector(
                    key: const ValueKey('road arrow'),
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragStart: (d) => _hold(d.localPosition.dy),
                    onVerticalDragUpdate: (d) => _drag(d.primaryDelta ?? 0),
                    onVerticalDragEnd: (_) => _letGo(),
                    onVerticalDragCancel: () => _letGo(seek: false),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ── pieces ─────────────────────────────────────────────────────────────────

/// Opacity that costs nothing at either end.
class _Fade extends StatelessWidget {
  const _Fade({required this.seen, required this.child});
  final double seen;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Opacity(opacity: seen.clamp(0.0, 1.0), child: child);
}

/// A cover at any size, decoded once for all of them: one that grows or
/// shrinks is never loaded again.
class _Art extends StatelessWidget {
  const _Art(this.row, this.size);
  final QueueEntry row;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: FittedBox(child: SongCover.of(row, size: 52)),
  );
}

/// A road sign: which way it turns, or for a road the listener knows the song
/// that is waiting there.
class _Sign extends StatelessWidget {
  const _Sign({
    required this.route,
    required this.left,
    required this.shuffled,
    required this.colors,
    required this.lit,
    this.size = SongRoad.signSize,
    this.edge,
  });

  final SongRoute route;
  final bool left, shuffled;
  final RoadColors colors;

  /// How much it is the one being looked at.
  final double lit;
  final double size;
  final Color? edge;

  @override
  Widget build(BuildContext context) {
    final song = route.known ? route.songs.firstOrNull : null;
    return Container(
      width: size + 6,
      height: size + 6,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: edge ?? colors.ground,
        borderRadius: BorderRadius.circular(
          song == null ? 13 : Tokens.tileRadius(size) + 3,
        ),
      ),
      child: song != null
          ? _Art(song, size)
          : _Face(
              route.known
                  ? shuffled
                        ? Icons.shuffle_rounded
                        : Icons.flag_rounded
                  : left
                  ? Icons.turn_left_rounded
                  : Icons.turn_right_rounded,
              colors: colors,
              lit: lit,
            ),
    );
  }
}

class _Face extends StatelessWidget {
  const _Face(this.icon, {required this.colors, required this.lit});
  final IconData icon;
  final RoadColors colors;
  final double lit;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Color.lerp(colors.badge, colors.accent, lit),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(
      icon,
      size: 22 + 5 * lit,
      color: Color.lerp(
        colors.text.withValues(alpha: .85),
        colors.onAccent,
        lit,
      ),
    ),
  );
}

class _Cover extends StatelessWidget {
  const _Cover({
    required this.row,
    required this.onTap,
    required this.order,
    required this.next,
  });

  final QueueEntry row;
  final VoidCallback onTap;
  final double order;
  final bool next;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    sortKey: OrdinalSortKey(order),
    label: '${next ? 'Next: ' : ''}${row.title} by ${row.artist}',
    excludeSemantics: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SongCover.of(row, size: 52),
    ),
  );
}

class _Names extends StatelessWidget {
  const _Names({
    required this.row,
    required this.colors,
    required this.width,
    required this.height,
    this.align = TextAlign.start,
  });

  final QueueEntry row;
  final RoadColors colors;
  final double width, height;
  final TextAlign align;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: _TwoLines(
      row.title,
      row.artist,
      colors: colors,
      width: width,
      height: height,
      align: align,
    ),
  );
}

class _TwoLines extends StatelessWidget {
  const _TwoLines(
    this.first,
    this.second, {
    required this.colors,
    required this.width,
    required this.height,
    this.align = TextAlign.start,
    this.strong = false,
  });

  final String first, second;
  final RoadColors colors;
  final double width, height;
  final TextAlign align;
  final bool strong;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          first,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: align,
          style: TextStyle(
            color: colors.text,
            fontSize: strong ? 15 : 13,
            height: 1.2,
            fontWeight: strong ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
        if (second.isNotEmpty)
          Text(
            second,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
            style: TextStyle(color: colors.dim, fontSize: 12, height: 1.2),
          ),
      ],
    ),
  );
}

class _Time extends StatelessWidget {
  const _Time(this.time, {required this.colors});
  final Duration time;
  final RoadColors colors;

  @override
  Widget build(BuildContext context) => Container(
    height: 36,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: colors.accent,
      borderRadius: BorderRadius.circular(Tokens.radiusChip),
    ),
    child: Text(
      fmtTime(time),
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4),
      style: TextStyle(
        color: colors.onAccent,
        fontSize: 16,
        height: 1,
        fontWeight: FontWeight.w700,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}

/// Back to the arrow, once the road has been dragged away from it.
class _Recentre extends StatelessWidget {
  const _Recentre({required this.scroll, required this.colors});
  final ScrollController scroll;
  final RoadColors colors;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scroll,
    builder: (context, _) {
      final away =
          scroll.hasClients &&
          scroll.position.hasContentDimensions &&
          scroll.offset > 40;
      return AnimatedSwitcher(
        duration: Tokens.motionBase,
        child: !away
            ? const SizedBox.shrink(key: ValueKey('here'))
            : FilledButton.icon(
                key: const ValueKey('away'),
                onPressed: () => scroll.animateTo(
                  0,
                  duration: Tokens.motionSlow,
                  curve: Tokens.curveIn,
                ),
                icon: const Icon(Icons.navigation_rounded, size: 18),
                label: const Text('Recentre'),
                style: FilledButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
              ),
      );
    },
  );
}

/// What comes next and when, above the road; or the route being looked at.
class RoadCard extends StatelessWidget {
  const RoadCard({super.key, required this.player, required this.routes});

  final PlayerController player;
  final SongRoutes routes;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      player,
      ?player.computer,
      ?player.autoplay,
      routes,
    ]),
    builder: (context, _) {
      final colors = RoadColors.of(context);
      final t = PlayerTransport(player);
      final scene = RoadScene.of(t);
      final next = scene.ahead.firstOrNull;
      final route = routes.route;
      final song = route?.songs.first ?? next;
      final (icon, title) = switch ((route, next)) {
        (_?, _) => (
          routes.turnsLeft(routes.picked!)
              ? Icons.turn_left_rounded
              : Icons.turn_right_rounded,
          song!.title,
        ),
        (_, null) => (Icons.flag_rounded, 'The road ends here'),
        _ when player.repeat == Repeat.one => (
          Icons.repeat_one_rounded,
          'This song again',
        ),
        _ => (Icons.straight_rounded, song!.title),
      };
      Widget detail(String text, {int lines = 2}) => Text(
        text,
        maxLines: lines,
        textWidthBasis: TextWidthBasis.longestLine,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: colors.dim,
          fontSize: 13,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
      final ap = player.autoplay;
      return Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.fromLTRB(12, 8, 14, 8),
        decoration: BoxDecoration(
          color: context.tones.surfaceElevated.withValues(alpha: .7),
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
        ),
        child: Row(
          children: [
            Expanded(
              child: MergeSemantics(
                child: Row(
                  children: [
                    AnimatedSwitcher(
                      duration: Tokens.motionBase,
                      child: Icon(
                        icon,
                        key: ValueKey(icon),
                        size: 28,
                        color: colors.accent,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        key: const ValueKey('road card'),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.text,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          if (route != null)
                            detail('${route.label} · after this song')
                          else if (routes.hint)
                            detail('Tap a grey road to change direction')
                          else if (next == null)
                            detail(
                              ap != null && !ap.enabled && !player.shuffle
                                  ? 'Turn on Auto-Play to keep going'
                                  : 'Nothing after this song',
                            )
                          else
                            // The only thing here that changes by itself, once a
                            // second.
                            ListenableBuilder(
                              listenable: t.ticks,
                              builder: (context, _) {
                                final left = t.duration - t.position;
                                final when = left > Duration.zero
                                    ? 'in ${fmtTime(left)}'
                                    : '';
                                final who = player.repeat == Repeat.one
                                    ? ''
                                    : next.artist;
                                if (who.isEmpty ||
                                    when.isEmpty ||
                                    MediaQuery.textScalerOf(context).scale(1) >
                                        1.35) {
                                  return detail(
                                    [
                                      who,
                                      when,
                                    ].where((s) => s.isNotEmpty).join(' · '),
                                  );
                                }
                                // Always one line: a second one would push the
                                // road down in the middle of a turn.
                                return LayoutBuilder(
                                  builder: (context, box) => Row(
                                    children: [
                                      Flexible(child: detail(who, lines: 1)),
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: box.maxWidth * .8,
                                        ),
                                        child: detail(' · $when', lines: 1),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // The way back is a road. Only where there is none to be seen (a
            // song that repeats, its last seconds) is it a button.
            if (!routes.canGoBack || route != null)
              const SizedBox.shrink()
            else if (routes.homeInSight || routes.looking)
              _OnRoute(ap!.back!.label, colors: colors)
            else
              TextButton.icon(
                onPressed: routes.goBack,
                icon: const Icon(Icons.undo_rounded, size: 18),
                label: const Text(
                  'My queue',
                  semanticsLabel: 'Back to my queue',
                ),
                style: TextButton.styleFrom(
                  foregroundColor: colors.accent,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
          ],
        ),
      );
    },
  );
}

/// The name of the route being followed.
class _OnRoute extends StatelessWidget {
  const _OnRoute(this.label, {required this.colors});
  final String label;
  final RoadColors colors;

  @override
  Widget build(BuildContext context) => label.isEmpty
      ? const SizedBox.shrink()
      : Container(
          key: const ValueKey('on route'),
          margin: const EdgeInsets.only(left: 10),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          constraints: const BoxConstraints(maxWidth: 120),
          decoration: BoxDecoration(
            color: colors.accent.withValues(alpha: .16),
            borderRadius: BorderRadius.circular(Tokens.radiusChip),
          ),
          child: Text(
            label,
            semanticsLabel: 'On the route: $label',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.accent,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        );
}

/// Accepts or drops the route being looked at. It takes the place of the
/// playback buttons meanwhile.
class RouteButtons extends StatelessWidget {
  const RouteButtons({
    super.key,
    required this.accent,
    required this.onCancel,
    required this.onTake,
  });

  final Color accent;
  final VoidCallback onCancel, onTake;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: FilledButton(
          onPressed: onCancel,
          style: FilledButton.styleFrom(
            backgroundColor: context.tones.surfaceElevated,
            foregroundColor: context.tones.text,
            minimumSize: const Size(0, 52),
          ),
          child: const FittedBox(child: Text('Cancel')),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        flex: 2,
        child: FilledButton(
          onPressed: onTake,
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: Tokens.onAccent(accent),
            minimumSize: const Size(0, 52),
          ),
          child: const FittedBox(child: Text('Take this route')),
        ),
      ),
    ],
  );
}

// ── painters ───────────────────────────────────────────────────────────────

Offset _o(RoadPoint p) => Offset(p.x, p.y);

Path _curve(RoadTurn t) => Path()
  ..moveTo(t.from.x, t.from.y)
  ..cubicTo(t.c1.x, t.c1.y, t.c2.x, t.c2.y, t.sign.x, t.sign.y);

/// A way that wasn't taken, pushed out of the view as it turns.
RoadBend _pushed(RoadGone g, double v, double slip) => g.bend
    .dropped(slip)
    .pushed(
      (g.turn.left ? -1 : 1) *
          (g.turn.sign.x - g.turn.from.x).abs() *
          .55 *
          RoadSwing.turned(v),
    );

Paint _stroke(Color color, double width) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeCap = StrokeCap.round
  ..color = color;

/// The roads themselves. Drawn again only when the queue or the choice of
/// route changes.
class _Roads extends CustomPainter {
  _Roads({
    required this.road,
    required this.colors,
    required this.more,
    required this.turnsIn,
    required this.pick,
    required this.picked,
    required this.swing,
    required this.trip,
  }) : super(
         repaint: Listenable.merge([turnsIn, pick, if (swing != null) trip]),
       );

  final SongRoad road;
  final RoadColors colors;
  final bool more;
  final Animation<double> turnsIn, pick, trip;
  final int? picked;
  final RoadSwing? swing;

  /// A road that goes on: it fades out over its last [_fade] pixels.
  static const _fade = 44.0;

  void _goesOn(
    Canvas canvas,
    Offset from,
    double to,
    Color color, {
    double end = 0,
  }) {
    final top = Offset(from.dx, to);
    canvas.drawLine(
      from,
      top,
      Paint()
        ..strokeWidth = SongRoad.roadWidth
        ..shader = ui.Gradient.linear(top, top + const Offset(0, _fade), [
          color.withValues(alpha: color.a * end),
          color,
        ]),
    );
  }

  /// The roads while the view turns.
  void _turning(Canvas canvas, RoadSwing s, double v) {
    const w = SongRoad.roadWidth;
    final h = road.height, slip = s.slip(road);
    final t = RoadSwing.turned(v), leaving = RoadSwing.leaving(v);
    Color see(Color c, double seen) => c.withValues(alpha: c.a * seen);
    final low = Offset(0, h);

    if (leaving > 0) {
      for (final g in s.gone) {
        canvas.drawPath(
          _pushed(g, v, slip).path(h),
          _stroke(see(colors.side, leaving), w),
        );
      }
    }
    for (final (i, turn) in road.turns.indexed) {
      if (i == s.main) continue;
      canvas.drawPath(
        _curve(turn),
        _stroke(see(colors.side, RoadSwing.settled(v)), w),
      );
    }

    // What was ahead bends away, and what lay beyond it goes.
    final ahead = s.aheadAt(road, v), away = s.main == null ? leaving : 1.0;
    final was = Color.lerp(
      Color.lerp(colors.road, colors.side, s.lit),
      colors.side,
      t,
    )!;
    final beyond = (1 - s.lit) * leaving;
    if (s.aheadEnd case final end? when beyond > 0) {
      _goesOn(canvas, ahead.to + low, end + h + slip, see(was, beyond));
    }
    if (away > 0) canvas.drawPath(ahead.path(h), _stroke(see(was, away), w));

    // The way that was taken becomes the road.
    final taken = s.takenAt(road, v), to = taken.to + low;
    final now = Color.lerp(
      Color.lerp(colors.side, colors.road, s.lit),
      colors.road,
      t,
    )!;
    final looked = s.previews.isEmpty
        ? null
        : h + slip - s.previews.last.up - 40;
    final end = roadEnd(road, more: more, fade: _fade);
    final on = ui.lerpDouble(
      looked == null ? 0 : s.lit,
      end == null ? 0 : 1,
      t,
    )!;
    if (on > 0 && (looked ?? end) != null) {
      _goesOn(
        canvas,
        to,
        ui.lerpDouble(looked ?? end, end ?? looked, t)!,
        see(now, on),
        end: more ? 0 : t,
      );
    }
    canvas
      ..drawPath(taken.path(h), _stroke(now, w))
      ..drawLine(_o(road.start), taken.from + low, _stroke(colors.road, w));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (swing case final s?) return _turning(canvas, s, trip.value);
    const w = SongRoad.roadWidth;
    final p = picked == null ? 0.0 : Tokens.curveIn.transform(pick.value);
    final seen = turnsIn.value;
    if (seen > 0) {
      for (final (i, t) in road.turns.indexed) {
        if (i == picked && p > 0) continue;
        final left = road.aside ? seen * (1 - p) : seen;
        canvas.drawPath(
          _curve(t),
          _stroke(colors.side.withValues(alpha: left), w),
        );
      }
    }
    // The main road, which steps back while another way is looked at.
    final fork = _o(road.fork);
    final next = road.stops.firstOrNull;
    final main = Color.lerp(colors.road, colors.side, p)!;
    if (next != null) {
      final last = road.stops.last.at;
      final past = p > 0 ? 1 - p : 1.0;
      final end = roadEnd(road, more: more, fade: _fade);
      if (past > 0 && end != null) {
        final color = main.withValues(alpha: past);
        if (more) {
          _goesOn(canvas, _o(next.at), end, color);
        } else {
          canvas.drawLine(_o(next.at), _o(last), _stroke(color, w));
        }
      }
      canvas.drawLine(fork, _o(next.at), _stroke(main, w));
    }
    if (picked case final i? when p > 0 && i < road.turns.length) {
      final t = road.turns[i];
      final color = Color.lerp(colors.side, colors.road, p)!;
      canvas.drawPath(_curve(t), _stroke(color, w));
      if (t.stops.isNotEmpty) {
        _goesOn(
          canvas,
          _o(t.sign),
          t.stops.last.at.y - 40,
          color.withValues(alpha: p),
        );
      }
    }
    final leaves = p > 0 && picked! < road.turns.length
        ? _o(road.turns[picked!].from)
        : fork;
    canvas.drawLine(_o(road.start), leaves, _stroke(colors.road, w));
  }

  @override
  bool shouldRepaint(_Roads old) =>
      old.road != road ||
      old.colors != colors ||
      old.more != more ||
      old.picked != picked ||
      old.swing != swing;
}

/// The arrow, what it has driven and the line it will follow: the one layer
/// that is drawn again while the song plays.
class _Drive extends CustomPainter {
  _Drive({
    required this.road,
    required this.colors,
    required this.arrowUp,
    required this.tail,
    required this.hasNext,
    required this.held,
    required this.picked,
    required this.swing,
    required this.trip,
    required this.go,
    required this.intro,
    required this.pick,
    required this.grow,
    required Listenable moves,
  }) : super(repaint: moves);

  final SongRoad road;
  final RoadColors colors;

  /// The arrow's height above the bottom.
  final double Function() arrowUp;

  /// How strongly the road driven under the last song still shows while the
  /// view moves on.
  final double Function() tail;
  final bool hasNext;

  /// Where the arrow was when it was taken hold of.
  final double? held;
  final int? picked;
  final RoadSwing? swing;
  final Animation<double> trip, go, intro, pick, grow;

  /// The line while the view turns: it lets go of the one way and follows the
  /// other, unless that was looked at and it does so already.
  void _turning(Canvas canvas, Offset at, RoadSwing s, double v, Paint ahead) {
    final h = road.height, low = Offset(0, h), slip = s.slip(road);
    final t = RoadSwing.turned(v), over = RoadSwing.line(v);
    Paint seen(double part) =>
        _stroke(ahead.color.withValues(alpha: ahead.color.a * part), 4)
          ..strokeCap = StrokeCap.butt;
    void along(RoadBend bend, double part, double short) {
      if (part <= 0) return;
      final path = bend.path(h).computeMetrics().firstOrNull;
      if (path == null || path.length <= short) return;
      canvas.drawPath(path.extractPath(0, path.length - short), seen(part));
    }

    const sign = SongRoad.signSize / 2 + 6;
    final taken = s.takenAt(road, v), next = road.stops.firstOrNull;
    final from = taken.from + low;
    if (from.dy < at.dy) canvas.drawLine(at, from, ahead);
    along(
      taken,
      s.lit + (1 - s.lit) * over,
      ui.lerpDouble(sign, next == null ? sign : next.size / 2 + 5, t)!,
    );
    if (s.next case final n?) {
      along(s.aheadAt(road, v), (1 - s.lit) * (1 - over), n.size / 2 + 5);
    }
    for (final g in s.gone) {
      along(_pushed(g, v, slip), g.lit * (1 - over), sign);
    }
    if (s.previews.firstOrNull case final p? when over < 1) {
      final to = taken.to + low;
      canvas.drawLine(
        to - const Offset(0, SongRoad.signSize / 2 + 8),
        Offset(to.dx, h + slip - p.up + p.size / 2 + 5),
        seen(s.lit * (1 - over)),
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final x = road.start.x;
    final at = Offset(x, road.height - arrowUp());
    final fork = _o(road.fork);
    final moving = go.value;

    // The way ahead, dimmer while paused.
    // Flat ends: two see-through round ones would show where they overlap.
    final ahead = _stroke(
      colors.accent.withValues(alpha: .28 + .34 * moving),
      4,
    )..strokeCap = StrokeCap.butt;
    if (swing case final s?) _turning(canvas, at, s, trip.value, ahead);
    final next = road.stops.firstOrNull;
    final p = picked == null || picked! >= road.turns.length
        ? 0.0
        : Curves.easeInOut.transform(pick.value);
    final target = hasNext && next != null
        ? next.at.y + next.size / 2 + 5
        : fork.dy;
    // While a route is picked the line lets go of the main road and swings
    // onto the other one.
    final leaves = p > 0 ? road.turns[picked!].from.y : fork.dy;
    final straight = ui.lerpDouble(target, leaves, p)!;
    final to = ui.lerpDouble(
      at.dy,
      straight,
      Curves.easeOut.transform(intro.value),
    )!;
    if (to < at.dy && swing == null) {
      canvas.drawLine(at, Offset(x, to), ahead);
    }
    if (p > 0) {
      final t = road.turns[picked!];
      final metric = _curve(t).computeMetrics().first;
      canvas.drawPath(
        metric.extractPath(0, (metric.length - SongRoad.signSize / 2 - 6) * p),
        ahead,
      );
      if (t.stops.isNotEmpty) {
        final first = t.stops.first;
        final from = t.sign.y - SongRoad.signSize / 2 - 8;
        final end = first.at.y + first.size / 2 + 5;
        canvas.drawLine(
          Offset(t.sign.x, from),
          Offset(t.sign.x, end),
          _stroke(ahead.color.withValues(alpha: ahead.color.a * p), 4),
        );
      }
    }

    // What is behind it.
    final start = _o(road.start);
    if (at.dy < start.dy) {
      canvas.drawLine(start, at, _stroke(colors.accent, SongRoad.roadWidth));
    }
    final left = tail();
    if (left > 0) {
      canvas.drawLine(
        Offset(x, math.max(at.dy, start.dy)),
        Offset(x, size.height + 20),
        _stroke(colors.accent.withValues(alpha: left), SongRoad.roadWidth),
      );
    }
    if (held case final from?) {
      canvas.drawCircle(_o(road.at(from)), 5, Paint()..color = colors.ground);
    }

    final scale = 1 + .3 * Curves.easeOut.transform(grow.value);
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..scale(scale)
      ..drawCircle(
        Offset.zero,
        SongRoad.arrow + 3,
        Paint()..color = colors.ground,
      )
      ..drawCircle(Offset.zero, SongRoad.arrow, Paint()..color = colors.accent)
      ..drawPath(_mark(moving), Paint()..color = colors.onAccent)
      ..restore();
  }

  /// The arrow at 1, a parked dot at 0.
  static Path _mark(double t) {
    final e = Curves.easeInOut.transform(t);
    if (e <= 0) {
      return Path()..addOval(Rect.fromCircle(center: Offset.zero, radius: 6));
    }
    double mix(double a, double b) => a + (b - a) * e;
    // Four corners from a small rounded square to the arrow's.
    final path = Path()
      ..moveTo(0, mix(-6, -11))
      ..lineTo(mix(6, 8.5), mix(0, 8.5))
      ..lineTo(0, mix(6, 4))
      ..lineTo(mix(-6, -8.5), mix(0, 8.5))
      ..close();
    return e >= 1
        ? path
        : Path.combine(
            PathOperation.union,
            path,
            Path()..addOval(
              Rect.fromCircle(center: Offset.zero, radius: 6 * (1 - e)),
            ),
          );
  }

  @override
  bool shouldRepaint(_Drive old) => true;
}
