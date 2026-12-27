import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// The bars that say a song plays: they dance for a few seconds, then stand.
/// They still say it, and cost nothing while they do. Behind a friend who
/// listens ([PlayingBars]) and in the badge of the song that plays here
/// ([FormatBadge]).
class BarsDance extends StatefulWidget {
  const BarsDance({super.key, required this.builder});

  final Widget Function(BuildContext context, Animation<double> dance) builder;

  static const length = Duration(seconds: 5);
  static const _rest = [0.55, 1.0, 0.7, 0.85, 0.6];

  /// How high bar [i] stands at [t] of the dance, 0 to 1.
  static double height(int i, double t) {
    final s = t * length.inSeconds;
    // The dance dies down into the standing bars.
    final live = (1 - t) < 0.2 ? (1 - t) / 0.2 : 1.0;
    final dance = 0.6 + 0.4 * math.sin(s * (7 + i * 1.7) + i * 2);
    final rest = _rest[i % _rest.length];
    return rest + (dance - rest) * live;
  }

  @override
  State<BarsDance> createState() => _BarsDanceState();
}

class _BarsDanceState extends State<BarsDance>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: BarsDance.length);
  bool _begun = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.value = 1;
    } else if (!_begun) {
      _c.forward();
    }
    _begun = true;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: widget.builder(context, _c));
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
            builder: (context, dance) => CustomPaint(
              painter: _BarsPainter(dance, Tokens.onAccent(color)),
            ),
          ),
  );
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.t, this.color) : super(repaint: t);
  final Animation<double> t;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.8;
    for (var i = 0; i < 3; i++) {
      final h = 7.0 * BarsDance.height(i, t.value);
      final x = size.width / 2 + (i - 1) * 3.2;
      canvas.drawLine(
        Offset(x, size.height / 2 + 3.5),
        Offset(x, size.height / 2 + 3.5 - h),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.t != t || old.color != color;
}

/// Bars that fill their box from the bottom, to stand behind letters.
class BarsBehind extends CustomPainter {
  BarsBehind(this.t, this.color) : super(repaint: t);
  final Animation<double> t;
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
