import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show StreamStage;

import '../../ui/tokens.dart';

/// The quality pill's inside while a streamed song gets ready (5.3). While
/// its Optimised copy is made, colour fills the pill behind the original's
/// name. How far the copy is isn't known, so the colour stays around the
/// middle until it is made; only then it goes all the way, and one sweep
/// turns "FLAC 24/96" into "Opus 256". While the song is on its way a light
/// fills the pill from the left, by how much really came. Any other wait is
/// a light that passes over it. No words: they are in the menu behind it.
class QualityMorph extends StatefulWidget {
  const QualityMorph({
    super.key,
    required this.stage,
    required this.from,
    required this.to,
    required this.style,
    required this.accent,
    required this.child,
    this.arrived,
  });

  /// What the song waits for, null for nothing.
  final StreamStage? stage;

  /// How much of the song's first part came, while it is on the way.
  final double? arrived;

  /// The original's name, null when it isn't known.
  final String? from;

  /// The name of what will play.
  final String to;

  final TextStyle style;
  final Color accent;

  /// The pill's inside when nothing goes on.
  final Widget child;

  static const inset = EdgeInsets.symmetric(horizontal: 8, vertical: 3);

  @override
  State<QualityMorph> createState() => _QualityMorphState();
}

class _QualityMorphState extends State<QualityMorph>
    with TickerProviderStateMixin {
  /// How far the colour is, as a fraction of the pill.
  late final _front = AnimationController(vsync: this);

  /// The sweep from the one name to the other.
  late final _sweep = AnimationController(vsync: this);

  /// How strong the colour is: gone once the copy plays.
  late final _tint = AnimationController(
    vsync: this,
    duration: Tokens.motionSlow,
  );

  /// The light passing over the pill.
  late final _light = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  /// How far the song's first part is, and how strong that shows.
  late final _got = AnimationController(vsync: this);
  late final _gotTint = AnimationController(
    vsync: this,
    duration: Tokens.motionSlow,
  );

  bool _making = false, _coming = false;

  /// The names it goes between, and the wider one's width; null when no copy
  /// is made.
  ({String from, String to, double width})? _names;

  bool get _still => MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(QualityMorph old) {
    super.didUpdateWidget(old);
    _follow();
  }

  @override
  void dispose() {
    _front.dispose();
    _sweep.dispose();
    _tint.dispose();
    _light.dispose();
    _got.dispose();
    _gotTint.dispose();
    super.dispose();
  }

  void _follow() {
    final stage = widget.stage, from = widget.from;
    final making =
        stage == StreamStage.converting && (_making || from != widget.to);
    if (making && !_making) {
      _making = true;
      final to = widget.to;
      _names = (
        from: from ?? to,
        to: to,
        width: math.max(_widthOf(from ?? to), _widthOf(to)),
      );
      _start();
    } else if (!making && _making) {
      _making = false;
      _finish();
    }
    _arrive(stage == StreamStage.starting ? widget.arrived : null);
    final waits =
        !making &&
        !_coming &&
        _names == null &&
        stage != null &&
        stage != StreamStage.playing &&
        !_still;
    if (waits && !_light.isAnimating) {
      _light.repeat();
    } else if (!waits && _light.isAnimating) {
      _light.reset();
    }
  }

  /// The first part is [part] here; null once it is, or isn't on the way.
  void _arrive(double? part) {
    const step = Duration(milliseconds: 450);
    if (part != null) {
      if (!_coming) {
        _coming = true;
        _got.value = 0;
        _gotTint.value = 1;
      }
      // Never back: a part asked for again catches up first.
      if (part > _got.value) {
        _got.animateTo(part, duration: _still ? Duration.zero : step);
      }
    } else if (_coming) {
      _coming = false;
      _got.animateTo(1, duration: _still ? Duration.zero : step ~/ 2);
      _gotTint.reverse();
    }
  }

  double _widthOf(String text) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(widget.style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final w = p.width;
    p.dispose();
    return w;
  }

  void _start() {
    _tint.value = 1;
    _sweep.value = 0;
    if (_still) {
      _front.value = .5;
      return;
    }
    _front.value = 0;
    _front
        .animateTo(
          .6,
          duration: const Duration(milliseconds: 700),
          curve: Tokens.curveIn,
        )
        .whenComplete(() {
          if (!mounted || !_making) return;
          _front.repeat(
            min: .4,
            max: .6,
            reverse: true,
            period: const Duration(milliseconds: 1100),
          );
        });
  }

  /// On to the copy's name; back to the original's when that is what plays
  /// after all.
  void _finish() {
    final on = widget.to != _names?.from;
    final time = _still ? Duration.zero : const Duration(milliseconds: 420);
    if (on) _sweep.animateTo(1, duration: time, curve: Curves.easeInOut);
    _front
        .animateTo(on ? 1 : 0, duration: time, curve: Curves.easeInOut)
        .whenComplete(() {
          if (!mounted || _making) return;
          _tint.reverse().whenComplete(() {
            if (mounted && !_making) {
              setState(() => _names = null);
              _follow();
            }
          });
        });
  }

  @override
  Widget build(BuildContext context) {
    final names = _names;
    // The page behind doesn't repaint with it.
    return RepaintBoundary(
      child: CustomPaint(
        painter: _PillPainter(
          front: _front,
          tint: _tint,
          light: _light,
          got: _got,
          gotTint: _gotTint,
          morphs: names != null,
          accent: widget.accent,
          base: context.tones.text,
        ),
        child: Padding(
          padding: QualityMorph.inset,
          child: AnimatedSize(
            duration: Tokens.motionBase,
            curve: Tokens.curveIn,
            alignment: Alignment.centerLeft,
            child: names == null
                ? widget.child
                : AnimatedBuilder(
                    animation: _sweep,
                    builder: (context, _) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        if (_sweep.value < 1)
                          _half(names.from, widget.style, names.width, true),
                        if (_sweep.value > 0)
                          _half(names.to, widget.style, names.width, false),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  /// A name on its side of the sweep, [after] it or before, fading at the
  /// edge.
  Widget _half(String text, TextStyle style, double width, bool after) {
    final v = _sweep.value;
    final name = Text(text, maxLines: 1, style: style);
    if (v == 0 || v == 1) return name;
    const soft = 14.0;
    final x = v * (width + soft) - soft;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (_) => LinearGradient(
        colors: after
            ? const [Color(0x00000000), Color(0xFF000000)]
            : const [Color(0xFF000000), Color(0x00000000)],
      ).createShader(Rect.fromLTWH(x, 0, soft, 1)),
      child: name,
    );
  }
}

class _PillPainter extends CustomPainter {
  _PillPainter({
    required this.front,
    required this.tint,
    required this.light,
    required this.got,
    required this.gotTint,
    required this.morphs,
    required this.accent,
    required this.base,
  }) : super(repaint: Listenable.merge([front, tint, light, got, gotTint]));

  final Animation<double> front, tint, light, got, gotTint;
  final bool morphs;
  final Color accent, base;

  @override
  void paint(Canvas canvas, Size size) {
    final pill = Offset.zero & size;
    final shape = RRect.fromRectAndRadius(pill, Radius.circular(size.height));
    canvas.drawRRect(shape, Paint()..color = base.withValues(alpha: .09));
    if (morphs) {
      // Its edge is soft, and past the pill at the end.
      const soft = 12.0;
      final x = (size.width + soft) * front.value, a = tint.value;
      if (x <= 0) return;
      final behind = Rect.fromLTRB(0, 0, x, size.height);
      canvas
        ..save()
        ..clipRRect(shape)
        // Brighter towards its edge: it reads as moving, even at rest.
        ..drawRect(
          behind,
          Paint()
            ..shader = LinearGradient(
              colors: [
                accent.withValues(alpha: .14 * a),
                accent.withValues(alpha: .42 * a),
                accent.withValues(alpha: 0),
              ],
              stops: [0, math.max(0, 1 - soft / x), 1],
            ).createShader(behind),
        )
        ..restore();
    } else if (gotTint.value > 0) {
      canvas
        ..save()
        ..clipRRect(shape)
        ..drawRect(
          Rect.fromLTWH(0, 0, size.width * got.value, size.height),
          Paint()..color = base.withValues(alpha: .2 * gotTint.value),
        )
        ..restore();
    } else if (light.value > 0) {
      final wide = size.width * .7;
      final x = (size.width + wide) * light.value - wide;
      final band = Rect.fromLTWH(x, 0, wide, size.height);
      canvas
        ..save()
        ..clipRRect(shape)
        ..drawRect(
          band,
          Paint()
            ..shader = LinearGradient(
              colors: [
                base.withValues(alpha: 0),
                base.withValues(alpha: .2),
                base.withValues(alpha: 0),
              ],
            ).createShader(band),
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_PillPainter old) =>
      old.morphs != morphs || old.accent != accent || old.base != base;
}
