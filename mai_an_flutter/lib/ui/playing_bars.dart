import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'tokens.dart';

/// The dance as it is now: how long it has gone on, in seconds, and how lively
/// it is, from 0 (the bars stand) to 1.
typedef DanceStep = ({double at, double live});

/// The bars that say a song plays: they dance for a few seconds, then stand.
/// They still say it, and cost nothing while they do. Drawn at
/// [Tokens.flickerFrame]. Behind a friend who listens ([PlayingBars]), in the
/// badge of the song that plays here ([FormatBadge]), and while songs are
/// analysed ([ActivityPill]).
class BarsDance extends StatefulWidget {
  const BarsDance({super.key, this.moves = true, required this.builder});

  /// Whether the music moves. Paused, the bars settle and stand; going on,
  /// they dance again.
  final bool moves;

  final Widget Function(BuildContext context, ValueListenable<DanceStep> dance)
  builder;

  /// How long they dance, the last [settles] of it dying down.
  static const length = Duration(seconds: 5), settles = Duration(seconds: 1);
  static const _rest = [0.55, 1.0, 0.7, 0.85, 0.6];

  /// How high bar [i] stands, 0 to 1.
  static double height(int i, DanceStep step) {
    final dance = 0.6 + 0.4 * math.sin(step.at * (7 + i * 1.7) + i * 2);
    final rest = _rest[i % _rest.length];
    return rest + (dance - rest) * step.live;
  }

  @override
  State<BarsDance> createState() => _BarsDanceState();
}

class _BarsDanceState extends State<BarsDance> {
  static int _frames(Duration d) =>
      (d.inMicroseconds / Tokens.flickerFrame.inMicroseconds).round();
  static final _settle = _frames(BarsDance.settles);
  static final _lively = _frames(BarsDance.length) - _settle;

  late final _step = ValueNotifier<DanceStep>((
    at: 0,
    live: widget.moves ? 1 : 0,
  ));

  /// Frames drawn, how many are left before the bars settle, and how lively
  /// they are, in frames of [_settle].
  int _frame = 0;
  late int _left = widget.moves ? _lively : 0;
  late int _live = widget.moves ? _settle : 0;
  Timer? _beat;

  bool get _stands => _left == 0 && _live == 0;

  void _draw(Timer _) {
    if (_left > 0) {
      _left--;
      if (_live < _settle) _live++;
    } else {
      _live--;
    }
    _step.value = (
      at: ++_frame * Tokens.flickerFrame.inMicroseconds / 1e6,
      live: _live / _settle,
    );
    if (_stands) _stop();
  }

  void _stop() {
    _beat?.cancel();
    _beat = null;
  }

  void _run() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _left = _live = 0;
      _step.value = (at: 0, live: 0);
    }
    // Not on a hidden tab, nor under another page.
    if (_stands || !TickerMode.valuesOf(context).enabled) return _stop();
    _beat ??= Timer.periodic(Tokens.flickerFrame, _draw);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(BarsDance old) {
    super.didUpdateWidget(old);
    if (old.moves == widget.moves) return;
    _left = widget.moves ? _lively : 0;
    _run();
  }

  @override
  void dispose() {
    _stop();
    _step.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: widget.builder(context, _step));
}

/// Plays: three bars in a small disc, on a friend's picture.
class PlayingBars extends StatelessWidget {
  const PlayingBars({super.key, required this.color, this.joined = false});
  final Color color;

  /// Headphones instead of bars: listening along, nothing playing now.
  final bool joined;

  @override
  Widget build(BuildContext context) => Container(
    width: 20,
    height: 20,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: context.tones.bg, width: 2),
    ),
    child: joined
        ? Icon(
            Icons.headphones_rounded,
            size: 10,
            color: Tokens.onAccent(color),
          )
        : BarsDance(
            builder: (context, dance) =>
                CustomPaint(painter: ThreeBars(dance, Tokens.onAccent(color))),
          ),
  );
}

/// Three round-ended bars in the middle of their box.
class ThreeBars extends CustomPainter {
  ThreeBars(
    this.t,
    this.color, {
    this.wide = 1.8,
    this.gap = 1.4,
    this.high = 7,
  }) : super(repaint: t);
  final ValueListenable<DanceStep> t;
  final Color color;

  /// Each bar's width, the room between two, and the height of a full one.
  final double wide, gap, high;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = wide;
    for (var i = 0; i < 3; i++) {
      final h = high * BarsDance.height(i, t.value);
      final x = size.width / 2 + (i - 1) * (wide + gap);
      canvas.drawLine(
        Offset(x, (size.height + high) / 2),
        Offset(x, (size.height + high) / 2 - h),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(ThreeBars old) =>
      old.t != t ||
      old.color != color ||
      old.wide != wide ||
      old.gap != gap ||
      old.high != high;
}

/// Bars that fill their box from the bottom, to stand behind letters.
class BarsBehind extends CustomPainter {
  BarsBehind(this.t, this.color) : super(repaint: t);
  final ValueListenable<DanceStep> t;
  final Color color;

  static const _bars = 5, _gap = 1.5;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color;
    final wide = (size.width - _gap * (_bars - 1)) / _bars;
    for (var i = 0; i < _bars; i++) {
      final x = i * (wide + _gap);
      final top = size.height * (1 - .95 * BarsDance.height(i, t.value));
      canvas.drawRect(Rect.fromLTRB(x, top, x + wide, size.height), p);
    }
  }

  @override
  bool shouldRepaint(BarsBehind old) => old.t != t || old.color != color;
}
