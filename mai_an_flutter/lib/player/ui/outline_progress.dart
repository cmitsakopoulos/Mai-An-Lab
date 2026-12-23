import 'package:flutter/material.dart';

import '../../ui/tokens.dart';

/// Progress drawn on the outline of a rounded box: two lines leave the middle
/// of the left side together, run along the top and the bottom, and meet in
/// the middle of the right side at the end.
class OutlineProgress extends StatefulWidget {
  const OutlineProgress({
    super.key,
    required this.value,
    required this.color,
    required this.radius,
  });

  /// 0 to 1.
  final double value;
  final Color color;

  /// The box's own corners, at its very edge.
  final double radius;

  static const width = 2.0;

  @override
  State<OutlineProgress> createState() => _OutlineProgressState();
}

class _OutlineProgressState extends State<OutlineProgress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _at = AnimationController(
    vsync: this,
    value: widget.value,
  );

  @override
  void didUpdateWidget(OutlineProgress old) {
    super.didUpdateWidget(old);
    if (widget.value == old.value) return;
    // A second further needs no animation: that would never rest. A seek or
    // another song does.
    if ((widget.value - _at.value).abs() < .02) {
      _at.value = widget.value;
    } else {
      _at.animateTo(
        widget.value,
        duration: Tokens.motionSong,
        curve: Tokens.curveIn,
      );
    }
  }

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _Outline(at: _at, color: widget.color, radius: widget.radius),
    size: Size.infinite,
  );
}

class _Outline extends CustomPainter {
  _Outline({required this.at, required this.color, required this.radius})
    : super(repaint: at);

  final Animation<double> at;
  final Color color;
  final double radius;

  Size? _size;
  late Path _top;

  /// The upper line at full length. The lower one mirrors it.
  Path _whole(Size size) {
    if (_size == size) return _top;
    _size = size;
    const inset = OutlineProgress.width / 2;
    final middle = size.height / 2;
    final r = Radius.circular((radius - inset).clamp(0, middle - inset));
    return _top = Path()
      ..moveTo(inset, middle)
      ..lineTo(inset, inset + r.y)
      ..arcToPoint(Offset(inset + r.x, inset), radius: r)
      ..lineTo(size.width - inset - r.x, inset)
      ..arcToPoint(Offset(size.width - inset, inset + r.y), radius: r)
      ..lineTo(size.width - inset, middle);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (at.value <= 0 || size.isEmpty) return;
    final metric = _whole(size).computeMetrics().first;
    final line = metric.extractPath(0, metric.length * at.value);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = OutlineProgress.width
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawPath(line, paint)
      ..save()
      ..translate(0, size.height)
      ..scale(1, -1)
      ..drawPath(line, paint)
      ..restore();
  }

  @override
  bool shouldRepaint(_Outline old) =>
      at != old.at || color != old.color || radius != old.radius;
}
