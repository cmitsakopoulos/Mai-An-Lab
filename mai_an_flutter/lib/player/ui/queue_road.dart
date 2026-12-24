import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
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

/// Where a stop is drawn: x, height above the bottom of the road, and size.
typedef _Place = ({double x, double up, double size, double seen});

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
    this.flight,
  });

  final PlayerController player;
  final SongRoutes routes;

  /// The covers arriving from the list.
  final CoverFlight? flight;

  /// A stop was tapped.
  final void Function(QueueEntry row, {required bool first}) onSong;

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
  Map<(QueueEntry, int), _Place> _from = {};

  /// The song that just became the playing one, where it stood as a stop.
  (QueueEntry, _Place)? _arriving;
  double _arrowFrom = 0;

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
    final arrow = _arrowUp(road);
    final places = _places(road);
    final moved = !identical(scene.now, _scene.now);
    setState(() {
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

  void _routesChanged() {
    if (!mounted) return;
    setState(() {
      if (routes.picked case final i?) {
        _picked = i;
        _pick.forward(from: 0);
        if (_scroll.hasClients) {
          _scroll.animateTo(
            0,
            duration: Tokens.motionBase,
            curve: Tokens.curveIn,
          );
        }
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

  // ── where things are ─────────────────────────────────────────────────────

  static double _part(double t, double a, double b, Curve curve) =>
      curve.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  /// Everything but the arrow moves in the second part of a change of song,
  /// once it has reached the stop.
  double get _glide => _arriving == null
      ? Tokens.curveIn.transform(_trip.value)
      : _part(_trip.value, .4, 1, Curves.easeInOutCubic);

  /// The arrow's height above the bottom of the road.
  double _arrowUp(SongRoad road) {
    final rest = road.height - road.at(_at.value).y;
    if (!_moved || _trip.isCompleted) return rest;
    final stop = _arriving?.$2.up;
    if (stop == null) return ui.lerpDouble(_arrowFrom, rest, _glide)!;
    if (_trip.value < .4) {
      final t = _part(_trip.value, 0, .4, Curves.easeInOut);
      return ui.lerpDouble(_arrowFrom, stop, t)!;
    }
    return ui.lerpDouble(stop, rest, _glide)!;
  }

  _Place _rest(SongRoad road, int k) {
    final s = road.stops[k];
    return (x: s.at.x, up: road.height - s.at.y, size: s.size, seen: 1);
  }

  /// Every stop as it is drawn this moment.
  Map<(QueueEntry, int), _Place> _places(SongRoad road) {
    final t = _glide;
    return {
      for (final (k, key) in _scene.keys.indexed)
        if (k < road.stops.length) key: _placeOf(road, k, key, t),
    };
  }

  _Place _placeOf(SongRoad road, int k, (QueueEntry, int) key, double t) {
    final to = _rest(road, k);
    if (_trip.isCompleted) return to;
    final from = _from[key];
    if (from == null) return (x: to.x, up: to.up, size: to.size, seen: t);
    return (
      x: ui.lerpDouble(from.x, to.x, t)!,
      up: ui.lerpDouble(from.up, to.up, t)!,
      size: ui.lerpDouble(from.size, to.size, t)!,
      seen: ui.lerpDouble(from.seen, 1, t)!,
    );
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
        : SongCover.of(arriving.$1, size: arriving.$2.size);
    final previews = [
      if (shown != null && shown < road.turns.length)
        for (final (k, s) in road.turns[shown].stops.indexed)
          if (k + 1 < routes.routes[shown].songs.length)
            (s, routes.routes[shown].songs[k + 1]),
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
                  if (arrivingCover != null && _trip.value < 1)
                    _at0(
                      road,
                      arriving!.$2,
                      arrivingCover,
                      seen: 1 - _part(_trip.value, .15, .45, Curves.linear),
                    ),
                  for (final (k, (key, cover, names)) in stops.indexed)
                    ..._stop(road, k, key, cover, names, t, pick, colors),
                  for (final (s, row) in previews) ...[
                    Positioned(
                      left: s.at.x - s.size / 2,
                      top: s.at.y - s.size / 2,
                      child: _Fade(
                        seen: pick,
                        child: SongCover.of(row, size: s.size),
                      ),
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
                  for (final (i, turn) in road.turns.indexed)
                    ..._turn(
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
                      : _part(_trip.value, 0, .3, Curves.easeIn) -
                            _part(_trip.value, .4, .95, Curves.easeIn),
                  hasNext: _scene.ahead.isNotEmpty,
                  held: _held ? _heldFrom : null,
                  picked: shown,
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
    _Place p,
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
                  color: k == 0
                      ? Color.lerp(colors.accent, colors.ground, pick)
                      : colors.ground,
                  borderRadius: BorderRadius.circular(
                    Tokens.tileRadius(size) + 3,
                  ),
                ),
                child: SizedBox.square(
                  dimension: size,
                  child: FittedBox(child: cover),
                ),
              ),
            ),
          ),
        ),
      ),
      if (names != null)
        Positioned(
          left: road.stops[k].label!.left,
          top: y - names.height / 2,
          child: _Fade(
            seen: place.seen * (1 - pick),
            child: CoverFlight.rest(widget.flight, names),
          ),
        ),
    ];
  }

  List<Widget> _turn(
    RoadTurn turn,
    int i,
    RoadColors colors,
    double seen,
    double pick,
  ) {
    if (seen <= 0 || i >= routes.routes.length) return const [];
    final route = routes.routes[i];
    final song = route.songs.first;
    final size = SongRoad.signSize + 8 * pick;
    final picked = routes.picked == i;
    return [
      Positioned(
        left: turn.sign.x - 26,
        top: turn.sign.y - 26,
        width: 52,
        height: 52,
        child: Semantics(
          button: true,
          selected: picked,
          sortKey: OrdinalSortKey(2.0 + i),
          label:
              'Another way: ${route.label}. '
              '${song.title} by ${song.artist}',
          hint: picked ? null : 'Look at this route. Nothing changes yet.',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (picked) return;
              Haptics.current?.trigger('route_pick');
              routes.pick(i);
            },
            child: _Fade(
              seen: seen,
              child: Center(
                child: Transform.scale(
                  scale: .7 + .3 * seen,
                  child: Container(
                    width: size + 6,
                    height: size + 6,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: colors.ground,
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Color.lerp(colors.badge, colors.accent, pick),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        turn.left
                            ? Icons.turn_left_rounded
                            : Icons.turn_right_rounded,
                        size: 22 + 5 * pick,
                        color: Color.lerp(
                          colors.text.withValues(alpha: .85),
                          colors.onAccent,
                          pick,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: turn.label.left,
        top: turn.label.top,
        child: ExcludeSemantics(
          child: _Fade(
            // Its name makes room for its songs.
            seen: seen * (turn.centred ? 1 - pick : 1),
            child: _TwoLines(
              route.label,
              song.title,
              colors: colors,
              width: turn.label.width,
              height: turn.label.height,
              align: turn.centred ? TextAlign.center : TextAlign.start,
            ),
          ),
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
                        ? _part(_trip.value, .45, .9, Curves.linear)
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
          routes.picked == 0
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
      Widget detail(String text) => Text(
        text,
        maxLines: 2,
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
                                return detail(
                                  [
                                    if (player.repeat != Repeat.one)
                                      next.artist,
                                    if (left > Duration.zero)
                                      'in ${fmtTime(left)}',
                                  ].join(' · '),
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
            if (routes.canGoBack && route == null)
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
  }) : super(repaint: Listenable.merge([turnsIn, pick]));

  final SongRoad road;
  final RoadColors colors;
  final bool more;
  final Animation<double> turnsIn, pick;
  final int? picked;

  /// A road that goes on: it fades out over its last [_fade] pixels.
  static const _fade = 44.0;

  void _goesOn(Canvas canvas, Offset from, double to, Color color) {
    final end = Offset(from.dx, to);
    canvas.drawLine(
      from,
      end,
      Paint()
        ..strokeWidth = SongRoad.roadWidth
        ..shader = ui.Gradient.linear(end, end + const Offset(0, _fade), [
          color.withValues(alpha: 0),
          color,
        ]),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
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
      if (past > 0 && (road.stops.length > 1 || more)) {
        final color = main.withValues(alpha: past);
        if (more) {
          _goesOn(canvas, _o(next.at), last.y - 40 - _fade / 2, color);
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
      old.picked != picked;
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
  final Animation<double> go, intro, pick, grow;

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
    if (to < at.dy) canvas.drawLine(at, Offset(x, to), ahead);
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
