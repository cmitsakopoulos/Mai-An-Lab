import 'dart:ui';

import 'package:flutter/animation.dart';
import 'package:mai_an_core/song_road.dart';

import '../queue_entry.dart';
import '../song_routes.dart';

/// Where a stop is drawn: x, height above the bottom of the road, and size.
typedef RoadPlace = ({double x, double up, double size, double seen});

RoadPlace lerpPlace(RoadPlace a, RoadPlace b, double t) => (
  x: lerpDouble(a.x, b.x, t)!,
  up: lerpDouble(a.up, b.up, t)!,
  size: lerpDouble(a.size, b.size, t)!,
  seen: lerpDouble(a.seen, b.seen, t)!,
);

/// How far [t] is from [a] to [b].
double part(double t, double a, double b, Curve curve) =>
    curve.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

/// Where the road beyond the next stop ends, y down, or null if it doesn't
/// go beyond.
double? roadEnd(SongRoad road, {required bool more, required double fade}) =>
    road.stops.isEmpty || road.stops.length == 1 && !more
    ? null
    : road.stops.last.at.y - (more ? 40 + fade / 2 : 0);

/// A stretch of road from the fork to a sign or a stop. Heights are measured
/// from the bottom edge (so they are negative): a road that gets taller
/// leaves it where it is.
class RoadBend {
  const RoadBend(this.from, this.c1, this.c2, this.to);

  factory RoadBend.of(RoadTurn t, SongRoad road) {
    Offset o(RoadPoint p) => Offset(p.x, p.y - road.height);
    return RoadBend(o(t.from), o(t.c1), o(t.c2), o(t.sign));
  }

  /// Straight on, to the next stop.
  factory RoadBend.ahead(SongRoad road) {
    final fork = Offset(road.fork.x, road.fork.y - road.height);
    final next = road.stops.firstOrNull?.at;
    final to = next == null ? fork : Offset(next.x, next.y - road.height);
    return RoadBend(
      fork,
      Offset.lerp(fork, to, 1 / 3)!,
      Offset.lerp(fork, to, 2 / 3)!,
      to,
    );
  }

  final Offset from, c1, c2, to;

  static RoadBend lerp(RoadBend a, RoadBend b, double t) => RoadBend(
    Offset.lerp(a.from, b.from, t)!,
    Offset.lerp(a.c1, b.c1, t)!,
    Offset.lerp(a.c2, b.c2, t)!,
    Offset.lerp(a.to, b.to, t)!,
  );

  /// All of it moved [dy] down.
  RoadBend dropped(double dy) {
    final o = Offset(0, dy);
    return RoadBend(from + o, c1 + o, c2 + o, to + o);
  }

  /// Its far end moved [dx] to the side.
  RoadBend pushed(double dx) =>
      RoadBend(from, c1, c2 + Offset(dx, 0), to + Offset(dx, 0));

  Path path(double height) => Path()
    ..moveTo(from.dx, from.dy + height)
    ..cubicTo(
      c1.dx,
      c1.dy + height,
      c2.dx,
      c2.dy + height,
      to.dx,
      to.dy + height,
    );
}

/// A way that was on offer at the fork and wasn't taken.
class RoadGone {
  const RoadGone({
    required this.route,
    required this.turn,
    required this.bend,
    required this.lit,
    required this.named,
  });
  final SongRoute route;
  final RoadTurn turn;
  final RoadBend bend;

  /// It was the one being looked at (taken elsewhere meanwhile).
  final double lit;

  /// How much of its name showed.
  final double named;
}

/// A stop, or only its names, that isn't on the road any more.
class RoadGhost {
  const RoadGhost({
    required this.row,
    required this.at,
    this.cover = true,
    this.label,
    this.before = false,
    this.follows = false,
  });
  final QueueEntry row;
  final RoadPlace at;
  final bool cover, before;

  /// Where its names were, from the bottom edge.
  final RoadBox? label;

  /// Moves along with the way that was taken.
  final bool follows;
}

/// The view turning with the road: the way that was taken straightens, and
/// what was ahead bends to the side. This is everything as it was drawn when
/// the turn was taken, also halfway through another one, so that it all goes
/// on from there.
class RoadSwing {
  const RoadSwing({
    required this.view,
    required this.taken,
    required this.route,
    required this.turn,
    required this.size,
    required this.lit,
    required this.named,
    required this.previews,
    required this.before,
    required this.ahead,
    required this.aheadEnd,
    required this.next,
    required this.main,
    required this.carried,
    required this.gone,
    required this.ghosts,
  });

  /// The height of the view then.
  final double view;

  static const time = Duration(milliseconds: 500);

  /// The way that was taken, the size of its sign, how far the line followed
  /// it and how much of its name showed.
  final RoadBend taken;
  final SongRoute route;
  final RoadTurn turn;
  final double size, lit, named;

  /// Its songs after the first, if they were being looked at.
  final List<RoadPlace> previews;

  /// Their names stood before the covers.
  final bool before;

  /// The road that was straight ahead, its end (from the bottom edge) and its
  /// first stop.
  final RoadBend ahead;
  final double? aheadEnd;
  final RoadPlace? next;

  /// Which of the ways now on offer it is.
  final int? main;

  /// The cover of that way is the stop that was next.
  final bool carried;

  final List<RoadGone> gone;
  final List<RoadGhost> ghosts;

  /// How far round, [v] (0 to 1) of the way through.
  static double turned(double v) => part(v, 0, .8, Curves.easeInOutCubic);

  /// What wasn't there before.
  static double settled(double v) => part(v, .55, 1, Curves.easeOut);

  /// What isn't there any more, from 1 to 0.
  static double leaving(double v) => 1 - part(v, 0, .4, Curves.linear);

  /// The line letting go of one way and following the other.
  static double line(double v) => part(v, 0, .3, Curves.easeInOut);

  /// The sign becoming the cover of the next song.
  static double unveiled(double v) => part(v, .25, .75, Curves.linear);

  /// The fork stands at a height under the top of the view, so what was
  /// measured from the bottom moves when the view gets shorter: a message
  /// opening under the road must not lift the turn. Along the edge of a
  /// narrow view the fork is measured from the bottom itself.
  double slip(SongRoad road) => road.aside ? 0 : view - road.view;

  RoadBend takenAt(SongRoad road, double v) =>
      RoadBend.lerp(taken.dropped(slip(road)), RoadBend.ahead(road), turned(v));

  RoadBend aheadAt(SongRoad road, double v) => switch (main) {
    final i? when i < road.turns.length => RoadBend.lerp(
      ahead.dropped(slip(road)),
      RoadBend.of(road.turns[i], road),
      turned(v),
    ),
    _ => ahead.dropped(slip(road)),
  };

  /// The stop [k] on its way to [to].
  RoadPlace placeAt(SongRoad road, int k, RoadPlace to, double v) {
    final x = taken.to.dx;
    final from = k == 0
        ? (x: x, up: -taken.to.dy, size: size, seen: 1.0)
        : k <= previews.length
        ? previews[k - 1]
        : (x: x, up: to.up, size: to.size, seen: 0.0);
    final up = k == 0 || k <= previews.length ? from.up - slip(road) : from.up;
    return lerpPlace(
      (x: from.x, up: up, size: from.size, seen: from.seen),
      to,
      turned(v),
    );
  }
}
