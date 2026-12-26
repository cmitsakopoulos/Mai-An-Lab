import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../ui/tokens.dart';

/// The Hub's stage (docs/HUB_REDESIGN.md): something in the middle and
/// others around it, filling whatever room the page has. The devices and
/// the friends are both drawn on it, so they are placed, sized and moved
/// the same way. Who is there are widgets (they follow the text size, say
/// who they are to a screen reader and give under a finger); what runs
/// between them is painted under them.

/// Where one of them stands: its centre, its radius, and whether its words
/// are over it (the upper half, so no link runs through a name). On the way
/// from one [side] (1, over) to the other (0) the words fade out and in.
@immutable
class HubPlace {
  const HubPlace(
    this.at,
    this.r, {
    bool above = false,
    double? side,
    this.alpha = 1,
  }) : side = side ?? (above ? 1 : 0);
  final Offset at;
  final double r, alpha, side;
  bool get above => side > 0.5;

  HubPlace faded(double by) => HubPlace(at, r, side: side, alpha: alpha * by);

  static HubPlace lerp(HubPlace a, HubPlace b, double t) => HubPlace(
    Offset.lerp(a.at, b.at, t)!,
    lerpDouble(a.r, b.r, t)!,
    side: lerpDouble(a.side, b.side, t),
    alpha: lerpDouble(a.alpha, b.alpha, t)!,
  );

  /// On the way from [a] to [b] around [mid] (where it was, where it goes),
  /// so nobody cuts across the middle and its words. Who comes out of the
  /// middle or goes back into it moves straight.
  static HubPlace around(
    HubPlace a,
    HubPlace b,
    double t, {
    required HubPlace from,
    required HubPlace to,
  }) {
    final straight = lerp(a, b, t);
    final u = a.at - from.at, v = b.at - to.at;
    if (a.alpha == 0 || b.alpha == 0) return straight;
    if (u.distance < from.r || v.distance < to.r) return straight;
    final turn =
        (v.direction - u.direction + 3 * math.pi) % (2 * math.pi) - math.pi;
    final at =
        Offset.lerp(from.at, to.at, t)! +
        Offset.fromDirection(
          u.direction + turn * t,
          lerpDouble(u.distance, v.distance, t)!,
        );
    return HubPlace(at, straight.r, side: straight.side, alpha: straight.alpha);
  }

  @override
  bool operator ==(Object other) =>
      other is HubPlace &&
      other.at == at &&
      other.r == r &&
      other.side == side &&
      other.alpha == alpha;

  @override
  int get hashCode => Object.hash(at, r, side, alpha);
}

/// The room a stage has, measured once: sizes follow the shorter side, so
/// a small phone, a tablet and a phone on its side each get their own.
class HubRoom {
  HubRoom(this.size, {this.words = 34});
  final Size size;

  /// The height the words take over or under a circle.
  final double words;

  static const wordsWidth = 104.0;

  double get _unit => math.min(size.width, size.height);
  bool get wide => size.width > size.height * 1.25;
  Offset get centre => size.center(Offset.zero);

  /// The one in the middle: the same in every view, so it stays put while
  /// the others change.
  double get middle => (_unit * 0.095).clamp(24.0, 46.0);

  double radius(int count) =>
      (_unit * 0.078).clamp(19.0, 38.0) *
      (count <= 5
          ? 1.0
          : count <= 8
          ? 0.9
          : 0.78);

  /// The outer orbit's half-axes for circles of radius [r].
  (double, double) orbit(double r) {
    final x = size.width / 2 - math.max(r, wordsWidth / 2) - 4;
    final y = size.height / 2 - r - words - 4;
    final rx = math.max(40.0, x), ry = math.max(40.0, y);
    // Neither a needle nor a pancake, and no longer than is comfortable.
    return (
      math.min(math.min(rx, math.max(ry * 2.2, 150)), 380),
      math.min(math.min(ry, rx * 1.45), 380),
    );
  }

  /// Too low for anybody over or under the middle: they stand beside it.
  bool flat(double r) => orbit(r).$2 < middle + 2 * r + 12;

  HubPlace _on(double angle, double r, (double, double) axes, double share) {
    final at =
        centre +
        Offset(
          axes.$1 * share * math.cos(angle),
          axes.$2 * share * math.sin(angle),
        );
    return HubPlace(at, r, above: at.dy < centre.dy - r * 0.6);
  }
}

/// The devices: [me] in the middle, [anchor] (the computer it is linked
/// to) at the top (left on a wide stage), the others around from there.
/// [weights] (0 to 1): how much each holds, which its size follows.
Map<String, HubPlace> placeDevices(
  HubRoom room, {
  required String me,
  String? anchor,
  required List<String> others,
  Map<String, double>? weights,
}) {
  final ring = [
    ?anchor,
    for (final o in others)
      if (o != anchor && o != me) o,
  ];
  final n = ring.length;
  final base = room.radius(n);
  double r(String id) => weights == null
      ? base
      : base * (0.72 + 0.5 * math.sqrt((weights[id] ?? 0).clamp(0.0, 1.0)));
  final axes = room.orbit(base * (weights == null ? 1 : 1.22));
  var start = room.wide ? math.pi : -math.pi / 2;
  // Nobody straight under the middle, where its words are.
  if (n == 2 && !room.wide) {
    start -= math.pi / 7;
  } else if (n > 2 && n.isEven && (!room.wide || n % 4 == 0)) {
    start -= math.pi / n;
  }
  final at = {
    me: HubPlace(room.centre, room.middle),
    for (final (i, id) in ring.indexed)
      id: room._on(
        start + i * 2 * math.pi / n,
        r(id),
        axes,
        // Many devices: every other one a step in.
        n > 8 && i.isOdd ? 0.66 : 1,
      ),
  };
  final top = at[anchor];
  if (top == null || anchor == me) return at;
  // The links come down from the computer: who stands lower than it has
  // its words underneath, out of their way.
  return {
    for (final e in at.entries)
      e.key: e.value.above && e.value.at.dy > top.at.dy + base
          ? HubPlace(e.value.at, e.value.r)
          : e.value,
  };
}

/// How many friends fit on the stage: around the outer orbit, a name each.
({int near, int far}) friendRoom(HubRoom room) {
  final r = room.radius(6);
  final (rx, ry) = room.orbit(r);
  final round =
      math.pi * (3 * (rx + ry) - math.sqrt((3 * rx + ry) * (rx + 3 * ry)));
  final far = room.flat(r) ? 4 : (round / 112).floor().clamp(4, 10);
  // An inner orbit only where a circle and its words clear the middle.
  final near = math.min(rx, ry) * 0.56 > room.middle + r + 20 ? 4 : 0;
  return (near: near, far: far);
}

/// The friends: [near] on the inner orbit, [far] on the outer one. Where
/// there is room for one orbit only, the [live] ones take a step in.
Map<String, HubPlace> placeFriends(
  HubRoom room, {
  required String me,
  required List<String> near,
  required List<String> far,
  Set<String> live = const {},
}) {
  final r = room.radius(6);
  final axes = room.orbit(r);
  // Never straight under the middle, where its words are.
  final flat = room.flat(r);
  final start = far.length.isOdd
      ? (flat ? math.pi : -math.pi / 2)
      : -math.pi / 2 + (far.isEmpty ? 0 : math.pi / far.length);
  final closer = flat ? 1.0 : 0.86;
  return {
    me: HubPlace(room.centre, room.middle),
    for (final (i, id) in near.indexed)
      id: room._on(
        -math.pi / 2 +
            (near.length.isEven ? math.pi / near.length : 0) +
            i * 2 * math.pi / near.length,
        r * 1.12,
        axes,
        far.isEmpty ? 0.8 : 0.56,
      ),
    for (final (i, id) in far.indexed)
      id: room._on(
        start + i * 2 * math.pi / far.length,
        live.contains(id) ? r * 1.12 : r,
        axes,
        live.contains(id) ? closer : 1,
      ),
  };
}

/// The link from [a] to [b]: straight from the middle, and otherwise bowed
/// outwards, clear of whoever is in the [middle] and its words.
Path hubLink(HubPlace a, HubPlace b, HubPlace middle) {
  final path = Path()..moveTo(a.at.dx, a.at.dy);
  if (a.at == middle.at || b.at == middle.at) {
    return path..lineTo(b.at.dx, b.at.dy);
  }
  final m = (a.at + b.at) / 2;
  final chord = b.at - a.at;
  final len = math.max(1.0, chord.distance);
  var out = m - middle.at;
  final off = out.distance;
  // Right across the middle: over it, as its words are under it.
  if (off < 8) {
    out = Offset(-chord.dy, chord.dx) / len;
    if (out.dy > 0) out = -out;
  } else {
    out = out / off;
  }
  final clear = math.max(middle.r + 16, HubRoom.wordsWidth / 2 + 4);
  final bow = math.max(len * 0.14, off < clear ? 2 * (clear - off) : 0.0);
  final c = m + out * bow;
  return path..quadraticBezierTo(c.dx, c.dy, b.at.dx, b.at.dy);
}

/// Someone on the stage.
class HubStageNode {
  const HubStageNode({
    required this.id,
    required this.name,
    required this.face,
    required this.said,
    this.sub = '',
    this.subColor,
    this.badge,
    this.badgeColor,
    this.corner,
    this.dim = false,
    this.onTap,
  });

  final String id, name, sub;

  /// What is read aloud.
  final String said;

  /// The circle, for a radius.
  final Widget Function(double r) face;
  final Color? subColor;

  /// At the top right: a count.
  final String? badge;
  final Color? badgeColor;

  /// At the bottom right: a small mark (online, playing).
  final Widget? corner;
  final bool dim;
  final VoidCallback? onTap;
}

typedef HubPainterOf =
    CustomPainter Function(
      ValueGetter<Map<String, HubPlace>> places,
      Listenable moving,
    );

/// Puts [nodes] where [place] says. A change glides: whoever moved goes to
/// the new place, who joined comes out of [origin], who left goes back.
/// [show] opens the stage from the middle (1) and folds it away (0).
///
/// Everyone is laid out once, at the size they end up with; a move only
/// puts the finished pictures elsewhere, so a frame of it costs next to
/// nothing.
class HubStage extends StatefulWidget {
  const HubStage({
    super.key,
    required this.nodes,
    required this.middle,
    required this.place,
    required this.painter,
    this.origin,
    this.show = kAlwaysCompleteAnimation,
    this.keepMiddle = false,
    this.wordLines = 2,
    this.onTapAt,
  });

  final List<HubStageNode> nodes;
  final String middle;

  /// Who newcomers come out of; the middle one when null.
  final String? origin;
  final Map<String, HubPlace> Function(HubRoom room) place;
  final HubPainterOf painter;
  final Animation<double> show;

  /// The middle's circle stays whole until the stage is folded away, for
  /// another stage to come up over it.
  final bool keepMiddle;

  /// Lines of words a circle has: its name, and what goes on.
  final int wordLines;

  /// A tap beside everyone (on a link, perhaps).
  final void Function(Offset at, Map<String, HubPlace> places)? onTapAt;

  static const glide = Duration(milliseconds: 560);

  /// Words follow the text size up to here, then stay.
  static const maxTextScale = 1.35;

  @override
  State<HubStage> createState() => _HubStageState();
}

class _HubStageState extends State<HubStage>
    with SingleTickerProviderStateMixin {
  late final _glide = AnimationController(vsync: this, duration: HubStage.glide)
    ..addStatusListener((s) {
      if (s != AnimationStatus.completed || !mounted) return;
      if (_gone.isNotEmpty) setState(_gone.clear);
      _arrived();
    });
  Curve _curve = Curves.fastOutSlowIn;
  Map<String, HubPlace> _from = const {}, _to = const {};
  Size? _size;
  final _gone = <String, HubStageNode>{};

  /// The radius each circle is laid out with.
  final _built = <String, double>{};
  final _pressed = ValueNotifier<String?>(null);
  final _flow = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.show.addStatusListener(_shown);
  }

  @override
  void didUpdateWidget(HubStage old) {
    super.didUpdateWidget(old);
    if (!identical(old.show, widget.show)) {
      old.show.removeStatusListener(_shown);
      widget.show.addStatusListener(_shown);
    }
    final now = {for (final n in widget.nodes) n.id};
    _gone.removeWhere((id, _) => now.contains(id));
    if (MediaQuery.disableAnimationsOf(context)) return _gone.clear();
    for (final n in old.nodes) {
      if (!now.contains(n.id)) _gone[n.id] = n;
    }
  }

  @override
  void dispose() {
    widget.show.removeStatusListener(_shown);
    _glide.dispose();
    _pressed.dispose();
    super.dispose();
  }

  void _shown(AnimationStatus s) {
    if (!s.isAnimating) _arrived();
  }

  /// A move is painted only: a screen reader is told where they ended up.
  void _arrived() =>
      _flow.currentContext?.findRenderObject()?.markNeedsSemanticsUpdate();

  Map<String, HubPlace> _gliding() {
    final t = _curve.transform(_glide.value);
    if (t >= 1 || _from.isEmpty) return _to;
    final to = _to[widget.middle], from = _from[widget.middle] ?? to;
    return {
      for (final e in _to.entries)
        e.key: from == null || to == null || e.key == widget.middle
            ? HubPlace.lerp(_from[e.key] ?? e.value, e.value, t)
            : HubPlace.around(
                _from[e.key] ?? e.value,
                e.value,
                t,
                from: from,
                to: to,
              ),
    };
  }

  /// Everyone's place now, the opening of the stage included.
  Map<String, HubPlace> _now() {
    final at = _gliding();
    final v = widget.show.value;
    final mid = at[widget.middle];
    if (v >= 1 || mid == null) return at;
    final n = math.max(1, at.length - 1);
    var i = 0;
    return {
      for (final e in at.entries)
        e.key: e.key == widget.middle
            ? e.value.faded((v / 0.35).clamp(0.0, 1.0))
            : () {
                // One after another, all within the opening.
                final lag = 0.35 * (i++ / n);
                final t = Curves.easeOutCubic.transform(
                  ((v - lag) / 0.65).clamp(0.0, 1.0),
                );
                return HubPlace(
                  Offset.lerp(mid.at, e.value.at, 0.25 + 0.75 * t)!,
                  e.value.r * (0.5 + 0.5 * t),
                  side: e.value.side,
                  alpha: e.value.alpha * t,
                );
              }(),
    };
  }

  void _aim(Map<String, HubPlace> next, Size size, bool still) {
    HubPlace fold(HubPlace p, Map<String, HubPlace> places) {
      final o = places[widget.origin] ?? places[widget.middle];
      return HubPlace(o?.at ?? p.at, p.r * 0.4, side: p.side, alpha: 0);
    }

    final target = {
      ...next,
      for (final id in _gone.keys)
        if (_to[id] case final p?) id: fold(p, next),
    };
    final resized = _size != null && _size != size;
    _size = size;
    if (_same(target, _to)) return;
    if (still || _to.isEmpty) {
      _from = _to = target;
      _glide.value = 1;
      return;
    }
    if (resized && _follows(target)) {
      // The page is making room, a little every frame: go along with it.
      // Starting a move each time would hold everyone back.
      final by = target[widget.middle]!.at - _to[widget.middle]!.at;
      _from = {
        for (final e in _from.entries)
          e.key: HubPlace(
            e.value.at + by,
            e.value.r,
            side: e.value.side,
            alpha: e.value.alpha,
          ),
      };
      _to = target;
      return;
    }
    final now = _gliding();
    _from = {
      for (final e in target.entries)
        e.key: now[e.key] ?? fold(e.value, {...target, ...now}),
    };
    _to = target;
    // Already on the move: carry on from there, not from a standstill.
    _curve = _glide.isAnimating ? Curves.easeOutCubic : Curves.fastOutSlowIn;
    _glide.forward(from: 0);
  }

  /// Whether [target] is the same people in nearly the same places around
  /// the middle.
  bool _follows(Map<String, HubPlace> target) {
    final a = _to[widget.middle], b = target[widget.middle];
    if (a == null || b == null || target.length != _to.length) return false;
    return target.entries.every((e) {
      final was = _to[e.key];
      return was != null &&
          was.side == e.value.side &&
          ((e.value.at - b.at) - (was.at - a.at)).distance < 24;
    });
  }

  static bool _same(Map<String, HubPlace> a, Map<String, HubPlace> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  /// The radius to lay [id] out with: where it is going, and kept through
  /// small changes, which are scaled.
  double _radius(String id) {
    final r = _to[id]?.r ?? 0, had = _built[id];
    if (had != null && (_gone.containsKey(id) || (r / had - 1).abs() < 0.05)) {
      return had;
    }
    return _built[id] = r;
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final scaler = MediaQuery.textScalerOf(
      context,
    ).clamp(maxScaleFactor: HubStage.maxTextScale);
    final words =
        5 +
        scaler.scale(12.5) * 1.3 +
        scaler.scale(11) * 1.3 * (widget.wordLines - 1);
    return LayoutBuilder(
      builder: (context, box) {
        final size = box.biggest;
        _aim(widget.place(HubRoom(size, words: words)), size, still);
        final moving = Listenable.merge([_glide, widget.show]);
        final all = [
          for (final n in [..._gone.values, ...widget.nodes])
            if (_to.containsKey(n.id)) n,
        ];
        _built.removeWhere((id, _) => !_to.containsKey(id));
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          // VoiceOver would stop on the whole stage, a button with no name;
          // the devices are its stops.
          excludeFromSemantics:
              Theme.of(context).platform == TargetPlatform.iOS,
          onTapUp: widget.onTapAt == null
              ? null
              : (d) => widget.onTapAt!(d.localPosition, _now()),
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: scaler),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: CustomPaint(painter: widget.painter(_now, moving)),
                  ),
                ),
                Positioned.fill(
                  child: Flow(
                    key: _flow,
                    clipBehavior: Clip.none,
                    delegate: _StageFlow(
                      ids: [for (final n in all) n.id],
                      built: [for (final n in all) _radius(n.id)],
                      places: _now,
                      middle: widget.middle,
                      whole: widget.keepMiddle,
                      show: widget.show,
                      moving: moving,
                    ),
                    children: [
                      for (final n in all) ...[
                        SizedBox.square(
                          key: ValueKey(n.id),
                          dimension: _built[n.id]! * 2,
                          child: _Face(
                            node: n,
                            r: _built[n.id]!,
                            pressed: _pressed,
                          ),
                        ),
                        SizedBox(
                          key: ValueKey('${n.id} words'),
                          width: HubRoom.wordsWidth,
                          child: _Words(node: n, pressed: _pressed),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Puts everyone where they are now: a circle and its words each, two
/// children of the flow per id.
class _StageFlow extends FlowDelegate {
  _StageFlow({
    required this.ids,
    required this.built,
    required this.places,
    required this.middle,
    required this.whole,
    required this.show,
    required Listenable moving,
  }) : super(repaint: moving);

  final List<String> ids;
  final List<double> built;
  final ValueGetter<Map<String, HubPlace>> places;
  final String middle;
  final bool whole;
  final Animation<double> show;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      constraints.loosen();

  @override
  void paintChildren(FlowPaintingContext context) {
    final at = places();
    for (final (i, id) in ids.indexed) {
      final p = at[id];
      if (p == null || built[i] <= 0) continue;
      final s = p.r / built[i];
      final face = whole && id == middle && show.value > 0 ? 1.0 : p.alpha;
      if (face > 0) {
        context.paintChild(
          i * 2,
          transform: Matrix4.translationValues(p.at.dx - p.r, p.at.dy - p.r, 0)
            ..scaleByDouble(s, s, 1, 1),
          opacity: face,
        );
      }
      // Changing sides: out on the one, in on the other.
      // The middle's go before another stage's come.
      final own = id == middle
          ? ((show.value - 0.2) / 0.3).clamp(0.0, 1.0)
          : p.alpha;
      final said = own * (2 * p.side - 1).abs();
      if (said <= 0) continue;
      final size = context.getChildSize(i * 2 + 1)!;
      context.paintChild(
        i * 2 + 1,
        transform: Matrix4.translationValues(
          p.at.dx - size.width / 2,
          p.above ? p.at.dy - p.r - 5 - size.height : p.at.dy + p.r + 5,
          0,
        ),
        opacity: said,
      );
    }
  }

  @override
  bool shouldRepaint(_StageFlow old) => true;
}

/// Takes the taps for [node], and shows them on its circle.
class _Press extends StatelessWidget {
  const _Press({
    required this.node,
    required this.pressed,
    required this.child,
  });
  final HubStageNode node;
  final ValueNotifier<String?> pressed;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapDown: node.onTap == null ? null : (_) => pressed.value = node.id,
    onTapCancel: () => pressed.value = null,
    onTapUp: (_) => pressed.value = null,
    onTap: node.onTap,
    child: child,
  );
}

class _Face extends StatelessWidget {
  const _Face({required this.node, required this.r, required this.pressed});
  final HubStageNode node;
  final double r;
  final ValueNotifier<String?> pressed;

  @override
  Widget build(BuildContext context) {
    final n = node;
    final tones = context.tones;
    final badge = n.badgeColor ?? Theme.of(context).colorScheme.primary;
    final face = SizedBox.square(
      dimension: r * 2,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: AnimatedOpacity(
              duration: Tokens.motionSlow,
              opacity: n.dim ? 0.55 : 1,
              child: n.face(r),
            ),
          ),
          if (n.corner case final c?)
            Positioned(right: -1, bottom: -1, child: c),
          if (n.badge case final b?)
            Positioned(
              left: r * 1.3,
              top: -5,
              // A new count pops in.
              child: TweenAnimationBuilder<double>(
                key: ValueKey(b),
                tween: Tween(begin: 0.5, end: 1),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : Tokens.motionSlow,
                curve: Curves.easeOutBack,
                builder: (_, s, child) =>
                    Transform.scale(scale: s, child: child),
                child: Container(
                  constraints: const BoxConstraints(minWidth: 19),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: badge,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tones.bg, width: 1.5),
                  ),
                  child: Text(
                    b,
                    textAlign: TextAlign.center,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      color: Tokens.onAccent(badge),
                      fontSize: 10.5,
                      height: 1.15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return Semantics(
      button: n.onTap != null,
      label: n.said,
      excludeSemantics: true,
      onTap: n.onTap,
      child: _Press(
        node: n,
        pressed: pressed,
        child: ValueListenableBuilder(
          valueListenable: pressed,
          builder: (_, id, child) => AnimatedScale(
            scale: id == n.id ? 0.92 : 1,
            duration: Tokens.motionFast,
            child: child,
          ),
          child: face,
        ),
      ),
    );
  }
}

class _Words extends StatelessWidget {
  const _Words({required this.node, required this.pressed});
  final HubStageNode node;
  final ValueNotifier<String?> pressed;

  @override
  Widget build(BuildContext context) {
    final n = node;
    final tones = context.tones;
    // A rim of the page's colour, so a link never cuts through a name.
    // Sharp: a blurred one is drawn anew on every frame of a move.
    final rim = [
      for (final o in const [
        Offset(1.2, 1.2),
        Offset(-1.2, -1.2),
        Offset(1.2, -1.2),
        Offset(-1.2, 1.2),
      ])
        Shadow(color: tones.bg, offset: o),
    ];
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          n.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: n.dim ? tones.dim : tones.text,
            fontSize: 12.5,
            height: 1.3,
            fontWeight: FontWeight.w600,
            shadows: rim,
          ),
        ),
        if (n.sub.isNotEmpty)
          Text(
            n.sub,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: n.subColor ?? tones.dim,
              fontSize: 11,
              height: 1.3,
              shadows: rim,
            ),
          ),
      ],
    );
    return ExcludeSemantics(
      child: _Press(node: n, pressed: pressed, child: words),
    );
  }
}

/// A device's or a control's circle.
class HubDisc extends StatelessWidget {
  const HubDisc({
    super.key,
    required this.icon,
    required this.r,
    this.tint,
    this.dashed = false,
  });
  final IconData icon;
  final double r;

  /// Its colour when it stands out (this phone); quiet when null.
  final Color? tint;

  /// Not there yet: a place to fill.
  final bool dashed;

  @override
  Widget build(BuildContext context) {
    final tones = context.tones;
    final glyph = Icon(icon, size: r, color: tint ?? tones.text);
    if (dashed) {
      return CustomPaint(
        painter: _DashedCircle(tint ?? tones.textTertiary, tones.bg),
        child: Center(child: glyph),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: tint == null
            ? tones.surface2
            : Color.alphaBlend(tint!.withValues(alpha: 0.2), tones.surface),
        border: Border.all(
          color: tint ?? tones.glassEdge,
          width: tint == null ? 1 : 2,
        ),
      ),
      child: Center(child: glyph),
    );
  }
}

class _DashedCircle extends CustomPainter {
  const _DashedCircle(this.color, this.fill);
  final Color color, fill;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawOval(rect, Paint()..color = fill);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.5
      ..color = color;
    const n = 18;
    for (var i = 0; i < n; i++) {
      canvas.drawArc(
        rect.deflate(1),
        i * 2 * math.pi / n,
        math.pi / n,
        false,
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_DashedCircle old) =>
      old.color != color || old.fill != fill;
}

/// The still ground of a stage: the light around the middle, and the
/// orbit the others stand on.
void paintHubGround(
  Canvas canvas,
  Size size,
  HubPlace middle,
  Iterable<(double, double)> orbits, {
  required Color glow,
  required Color line,
}) {
  final reach = middle.r * 3.2;
  canvas.drawCircle(
    middle.at,
    reach,
    Paint()
      ..shader = RadialGradient(
        colors: [
          glow.withValues(alpha: 0.2 * middle.alpha),
          glow.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromCircle(center: middle.at, radius: reach)),
  );
  final p = Paint()
    ..style = PaintingStyle.stroke
    ..color = line.withValues(alpha: line.a * middle.alpha);
  for (final (rx, ry) in orbits) {
    canvas.drawOval(
      Rect.fromCenter(center: middle.at, width: rx * 2, height: ry * 2),
      p,
    );
  }
}
