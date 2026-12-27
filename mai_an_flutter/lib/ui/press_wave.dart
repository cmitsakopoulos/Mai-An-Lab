import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// What a press looks like, everywhere: a small soft dot under the finger that
/// runs out as a wave once the press counts, and fades when it doesn't (the
/// finger went on to scroll). The row around it doesn't light up. It is the
/// theme's splash ([Tokens.theme]), so every ink well has it.
///
/// Rows that open in place answer at their chevron instead: [QuietPress].
class PressWave extends InteractiveInkFeature {
  PressWave({
    required MaterialInkController controller,
    required super.referenceBox,
    required super.color,
    required this.position,
    required this.textDirection,
    required this.clip,
    required this.borderRadius,
    super.customBorder,
    super.onRemoved,
  }) : super(controller: controller) {
    _press = AnimationController(
      vsync: controller.vsync,
      duration: Tokens.motionFast,
    )..addListener(controller.markNeedsPaint);
    _end = AnimationController(vsync: controller.vsync)
      ..addListener(controller.markNeedsPaint)
      ..addStatusListener((status) {
        if (status.isCompleted) dispose();
      });
    controller.addInkFeature(this);
    _press.forward();
  }

  static const InteractiveInkFeatureFactory factory = _PressWaveFactory();

  /// How far the dot and the wave reach, whatever the size of the row.
  static const dot = 13.0, reach = 27.0;

  /// The splash colour of the theme, from its accent.
  static Color colorOf(Color accent) => accent.withValues(alpha: .5);

  final Offset position;
  final TextDirection textDirection;
  final RectCallback? clip;
  final BorderRadius borderRadius;

  late final AnimationController _press, _end;
  bool _runs = false;

  /// Reduce Motion. A splash has no context to ask.
  static bool get _still => WidgetsBinding
      .instance
      .platformDispatcher
      .accessibilityFeatures
      .disableAnimations;

  @override
  void confirm() => _finish(runs: !_still);

  @override
  void cancel() => _finish(runs: false);

  void _finish({required bool runs}) {
    if (_end.isAnimating) return;
    _runs = runs;
    _end
      ..duration = runs ? Tokens.motionSong : Tokens.motionBase
      ..forward();
  }

  @override
  void dispose() {
    _press.dispose();
    _end.dispose();
    super.dispose();
  }

  @override
  void paintFeature(Canvas canvas, Matrix4 transform) {
    canvas.save();
    if (MatrixUtils.getAsTranslation(transform) case final offset?) {
      canvas.translate(offset.dx, offset.dy);
    } else {
      canvas.transform(transform.storage);
    }
    if (clip?.call() case final rect?) {
      if (customBorder case final border?) {
        canvas.clipPath(
          border.getOuterPath(rect, textDirection: textDirection),
        );
      } else {
        canvas.clipRRect(borderRadius.toRRect(rect));
      }
    }
    final gone = _end.value;
    // The dot gives way to the wave.
    final left = _runs ? (1 - gone * 2.5).clamp(0.0, 1.0) : 1 - gone;
    final held = Tokens.curveIn.transform(_press.value);
    if (held > 0 && left > 0) {
      final spot = Rect.fromCircle(
        center: position,
        radius: math.max(.1, dot * (.5 + .5 * held)),
      );
      final strength = color.a * held * left;
      canvas.drawOval(
        spot,
        Paint()
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: strength),
              color.withValues(alpha: strength * .7),
              color.withValues(alpha: 0),
            ],
            stops: const [0, .5, 1],
          ).createShader(spot),
      );
    }
    if (_runs) {
      paintWave(canvas, position, dot * .4, reach, gone, color);
    }
    canvas.restore();
  }
}

class _PressWaveFactory extends InteractiveInkFeatureFactory {
  const _PressWaveFactory();

  @override
  InteractiveInkFeature create({
    required MaterialInkController controller,
    required RenderBox referenceBox,
    required Offset position,
    required Color color,
    required TextDirection textDirection,
    bool containedInkWell = false,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    ShapeBorder? customBorder,
    double? radius,
    VoidCallback? onRemoved,
  }) => PressWave(
    controller: controller,
    referenceBox: referenceBox,
    position: position,
    color: color,
    textDirection: textDirection,
    clip: containedInkWell
        ? rectCallback ?? () => Offset.zero & referenceBox.size
        : null,
    borderRadius: borderRadius ?? BorderRadius.zero,
    customBorder: customBorder,
    onRemoved: onRemoved,
  );
}

/// The app's wave: two soft rings, one after the other, that widen from
/// [from] to [to] around [center] and fade as [t] goes from 0 to 1.
void paintWave(
  Canvas canvas,
  Offset center,
  double from,
  double to,
  double t,
  Color color,
) {
  const second = .24;
  for (final start in const [0.0, second]) {
    final p = (t - start) / (1 - second);
    if (p <= 0 || p >= 1) continue;
    final strength = color.a * (1 - p);
    Color at(double part) => color.withValues(alpha: strength * part);
    final ring = Rect.fromCircle(
      center: center,
      radius: from + (to - from) * Tokens.curveIn.transform(p),
    );
    canvas.drawOval(
      ring,
      Paint()
        ..shader = RadialGradient(
          colors: [at(.15), at(.2), at(1), at(0)],
          stops: const [0, .5, .8, 1],
        ).createShader(ring),
    );
  }
}
