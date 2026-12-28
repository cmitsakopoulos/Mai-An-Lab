import 'dart:math' as math;

/// Where everything on the song road sits (docs/PLAYER_REDESIGN.md): the
/// playing song drives up a road that takes as long as the song, the next
/// songs are stops along it, and other ways to go branch off at its end.
///
/// One geometry for the phone's painter and the Companion's SVG. It holds no
/// songs, colours or time: the same input always gives the same road.

/// A point, y down.
class RoadPoint {
  const RoadPoint(this.x, this.y);
  final double x, y;

  RoadPoint operator +(RoadPoint o) => RoadPoint(x + o.x, y + o.y);

  List<double> toJson() => [_round(x), _round(y)];

  @override
  String toString() => '(${_round(x)}, ${_round(y)})';
}

class RoadBox {
  const RoadBox(this.left, this.top, this.width, this.height);
  final double left, top, width, height;
  double get right => left + width;
  double get bottom => top + height;

  bool overlaps(RoadBox o) =>
      left < o.right && o.left < right && top < o.bottom && o.top < bottom;

  List<double> toJson() => [
    _round(left),
    _round(top),
    _round(width),
    _round(height),
  ];
}

double _round(double v) => (v * 10).roundToDouble() / 10;

/// A song ahead: its cover's middle and side, and the room for its names.
class RoadStop {
  const RoadStop(this.at, this.size, this.label, {this.before = false});
  final RoadPoint at;
  final double size;

  /// Null where the names don't fit beside the cover (the next stop, between
  /// two other ways to go: the card above the road names it).
  final RoadBox? label;

  /// The names stand before the cover, against it, not after it.
  final bool before;

  Map<String, Object?> toJson() => {
    'at': at.toJson(),
    'size': _round(size),
    'label': ?label?.toJson(),
    if (before) 'before': true,
  };
}

/// Another way to go: a curve from the road to a sign, and the stops beyond.
class RoadTurn {
  const RoadTurn({
    required this.left,
    required this.from,
    required this.c1,
    required this.c2,
    required this.sign,
    required this.label,
    required this.centred,
    required this.stops,
  });

  /// Which way it turns, for the sign.
  final bool left;

  /// The curve: from the road, two handles, to the sign.
  final RoadPoint from, c1, c2, sign;
  final RoadBox label;

  /// The label is centred over the sign, or else starts beside it.
  final bool centred;

  /// Its first songs, shown while it is selected.
  final List<RoadStop> stops;

  /// The point [t] (0 to 1) of the way along the curve.
  RoadPoint at(double t) {
    final u = 1 - t;
    double mix(double a, double b, double c, double d) =>
        u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d;
    return RoadPoint(
      mix(from.x, c1.x, c2.x, sign.x),
      mix(from.y, c1.y, c2.y, sign.y),
    );
  }

  Map<String, Object?> toJson() => {
    'left': left,
    'curve': [
      for (final p in [from, c1, c2, sign]) p.toJson(),
    ],
    'label': label.toJson(),
    'centred': centred,
    'stops': [for (final s in stops) s.toJson()],
  };
}

class SongRoad {
  const SongRoad._({
    required this.width,
    required this.height,
    required this.view,
    required this.start,
    required this.fork,
    required this.stops,
    required this.turns,
    required this.aside,
    required this.labelHeight,
  });

  /// The whole drawing. It is taller than [view] when there are many stops:
  /// the bottom [view] of it is what shows first.
  final double width, height, view;

  /// Where the playing song starts, and where it ends.
  final RoadPoint start, fork;

  /// The next songs, nearest first.
  final List<RoadStop> stops;
  final List<RoadTurn> turns;

  /// The road runs along the left edge with every song named beside it: for
  /// narrow places and large text.
  final bool aside;

  /// Two lines of names.
  final double labelHeight;

  static const roadWidth = 14.0;
  static const arrow = 19.0;
  static const signSize = 36.0;

  /// The playing song [t] (0 to 1) of the way through.
  RoadPoint at(double t) =>
      RoadPoint(start.x, start.y + (fork.y - start.y) * t.clamp(0.0, 1.0));

  /// How far through the song a point at height [y] is.
  double progressAt(double y) =>
      ((start.y - y) / (start.y - fork.y)).clamp(0.0, 1.0);

  /// The room for the playing song's names beside the arrow at [y]. Near the
  /// fork it stays below the turnings.
  RoadBox nowLabel(double y) {
    final left = start.x + arrow + 15;
    final middle = math.max(y, fork.y + 4 + labelHeight / 2);
    return RoadBox(
      left,
      middle - labelHeight / 2,
      width - left - _edge,
      labelHeight,
    );
  }

  static const _edge = 12.0;

  /// A road in a place of [width] by [height], for [stops] songs ahead and
  /// [turns] (at most two) other ways to go, each showing up to [preview]
  /// songs. [textScale] is the reader's text size. The first way turns left
  /// and the second right; [mirrored], a single one turns right.
  factory SongRoad.lay({
    required double width,
    required double height,
    required int stops,
    int turns = 0,
    int preview = 2,
    double textScale = 1,
    bool mirrored = false,
  }) {
    final aside = width < 320 || textScale > 1.35;
    final label = 35.0 * textScale;
    return aside
        ? _aside(width, height, stops, turns, preview, label)
        : _middle(width, height, stops, turns, preview, label, mirrored);
  }

  static SongRoad _middle(
    double w,
    double view,
    int stops,
    int turns,
    int preview,
    double label,
    bool mirrored,
  ) {
    const big = 52.0, small = 38.0;
    final x = w / 2;
    // Beside a turning's names there must be room for the next song's.
    final gap = math.max(84.0, 28 + label * 1.5);
    final reach = (view * .21).clamp(76.0, 100.0);
    final start = view - 28;
    final next = math.min(168.0, view * .36);
    final fork = next + reach;
    final lane = math.min(130.0, w * .3);

    // Everything above moves down by [up] once the height is known.
    final ahead = math.max(stops - 1, turns > 0 ? preview : 0);
    final up = math.max(0.0, ahead * gap + 40 - next);

    RoadStop stop(double x, int k, double size) {
      final y = next - gap * k + up;
      final left = x + size / 2 + 12;
      return RoadStop(
        RoadPoint(x, y),
        size,
        k == 0 && turns > 0
            ? null
            : RoadBox(left, y - label / 2, w - left - _edge, label),
      );
    }

    RoadTurn turn(int i) {
      final left = turns == 1 ? !mirrored : i == 0;
      final sx = left ? x - lane : x + lane;
      final sy = next + 8 + up;
      final from = RoadPoint(x, fork + up);
      // As wide as fits between the edge and the next song's cover.
      final half = math.min(lane - big / 2 - 8, x - lane - 6);
      return RoadTurn(
        left: left,
        from: from,
        c1: RoadPoint(x, from.y - reach * .5),
        c2: RoadPoint(sx, sy + reach * .62),
        sign: RoadPoint(sx, sy),
        label: RoadBox(
          sx - half,
          sy - signSize / 2 - 8 - label,
          half * 2,
          label,
        ),
        centred: true,
        stops: [
          for (var k = 1; k <= preview; k++)
            RoadStop(
              RoadPoint(sx, sy - gap * k),
              small,
              // On the right there is only room to the left of the cover.
              left
                  ? RoadBox(
                      sx + small / 2 + 12,
                      sy - gap * k - label / 2,
                      w - (sx + small / 2 + 12) - _edge,
                      label,
                    )
                  : RoadBox(
                      _edge,
                      sy - gap * k - label / 2,
                      sx - small / 2 - 12 - _edge,
                      label,
                    ),
              before: !left,
            ),
        ],
      );
    }

    return SongRoad._(
      width: w,
      height: view + up,
      view: view,
      start: RoadPoint(x, start + up),
      fork: RoadPoint(x, fork + up),
      stops: [for (var k = 0; k < stops; k++) stop(x, k, k == 0 ? big : small)],
      turns: [for (var i = 0; i < math.min(2, turns); i++) turn(i)],
      aside: false,
      labelHeight: label,
    );
  }

  static SongRoad _aside(
    double w,
    double view,
    int stops,
    int turns,
    int preview,
    double label,
  ) {
    const size = 44.0, x = 42.0, sx = x + 58;
    final row = math.max(64.0, label + 20);
    final start = view - math.max(28.0, label / 2 + 4);
    final fork = start - math.max(130.0, math.min(220.0, view * .4));
    // The turnings leave one above the other, then the next song.
    double turnY(int i) => fork - 26 - label / 2 - row * i;
    final next = turns > 0
        ? turnY(turns - 1) - row
        : fork - math.max(60.0, label / 2 + 30);
    final top = math.min(
      next - row * math.max(0, stops - 1),
      turns > 0 ? turnY(turns - 1) - row * preview : next,
    );
    final up = math.max(0.0, row / 2 + 12 - top);

    RoadStop stop(double x, double y) => RoadStop(
      RoadPoint(x, y + up),
      size,
      RoadBox(
        x + size / 2 + 12,
        y + up - label / 2,
        w - (x + size / 2 + 12) - _edge,
        label,
      ),
    );

    return SongRoad._(
      width: w,
      height: view + up,
      view: view,
      start: RoadPoint(x, start + up),
      fork: RoadPoint(x, fork + up),
      stops: [for (var k = 0; k < stops; k++) stop(x, next - row * k)],
      turns: [
        for (var i = 0; i < math.min(2, turns); i++)
          () {
            final y = turnY(i) + up;
            return RoadTurn(
              left: false,
              from: RoadPoint(x, y + 30),
              c1: RoadPoint(x, y + 6),
              c2: RoadPoint(x + 12, y),
              sign: RoadPoint(sx, y),
              label: RoadBox(
                sx + signSize / 2 + 12,
                y - label / 2,
                w - (sx + signSize / 2 + 12) - _edge,
                label,
              ),
              centred: false,
              stops: [
                for (var k = 1; k <= preview; k++)
                  stop(sx, turnY(turns - 1) - row * k),
              ],
            );
          }(),
      ],
      aside: true,
      labelHeight: label,
    );
  }

  Map<String, Object?> toJson() => {
    'w': _round(width),
    'h': _round(height),
    'view': _round(view),
    'start': start.toJson(),
    'fork': fork.toJson(),
    'stops': [for (final s in stops) s.toJson()],
    'turns': [for (final t in turns) t.toJson()],
    'aside': aside,
  };
}
