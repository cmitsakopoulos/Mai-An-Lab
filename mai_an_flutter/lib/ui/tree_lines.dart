import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'tokens.dart';

/// The line of one open row above: its colour, and whether it runs on past
/// this row to another one below.
typedef TreeLine = ({Color color, bool goesOn});

/// Joins an open row to what it opened onto: a line runs down out of its icon
/// and turns off to each row under it with an arrow. Every row draws its own
/// piece, so a long list costs no more than what shows of it.
///
/// As a row opens the line runs down from it and the arrows shoot out as it
/// passes ([TreeReveal]); as it closes they go back into it.
class TreeLines extends StatefulWidget {
  const TreeLines({
    super.key,
    required this.above,
    required this.open,
    required this.color,
    this.icon = 24,
    required this.child,
  });

  /// The open rows this one is under, the outermost first. Its own place in
  /// from the left is one [step] for each.
  final List<TreeLine> above;

  /// It is open itself, onto at least one row.
  final bool open;

  /// The line that leaves it when [open].
  final Color color;

  /// How tall its icon or picture is.
  final double icon;
  final Widget child;

  /// How far in each level is. Leaves room for the arrow beside the line.
  static const step = 24.0;

  /// From a row's left edge to its first icon, and to that icon's middle,
  /// where the line runs.
  static const edge = 16.0, _middle = edge + 12;

  @override
  State<TreeLines> createState() => _TreeLinesState();
}

class _TreeLinesState extends State<TreeLines>
    with SingleTickerProviderStateMixin {
  /// The line out of this row's icon. Made the first time it opens: most rows
  /// never do.
  AnimationController? _own;
  TreeReveal? _reveal;

  AnimationController _controller(double value) => AnimationController(
    vsync: this,
    duration: TreeReveal.opening,
    reverseDuration: TreeReveal.closing,
    value: value,
  );

  @override
  void initState() {
    super.initState();
    // Scrolled back into view: it is open already.
    if (widget.open) _own = _controller(1);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reveal = context.dependOnInheritedWidgetOfExactType<TreeReveal>();
  }

  @override
  void didUpdateWidget(TreeLines old) {
    super.didUpdateWidget(old);
    if (old.open == widget.open) return;
    final own = _own ??= _controller(0);
    if (MediaQuery.disableAnimationsOf(context)) {
      own.value = widget.open ? 1 : 0;
    } else {
      widget.open ? own.forward() : own.reverse();
    }
  }

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  /// How far down from this row's top the line has come.
  double _tip() {
    final reveal = _reveal, box = context.findRenderObject();
    final block = reveal?.block.currentContext?.findRenderObject();
    if (reveal == null || box is! RenderBox || block is! RenderBox) {
      return double.infinity;
    }
    return reveal.line.value * (block.size.height + _TreePainter.turn) -
        box.localToGlobal(Offset.zero, ancestor: block).dy;
  }

  @override
  Widget build(BuildContext context) {
    final own = _own, reveal = _reveal;
    // Always there: the row keeps its state, its picture too, as it opens.
    return CustomPaint(
      foregroundPainter: own == null && widget.above.isEmpty
          ? null
          : _TreePainter(
              own: own,
              above: widget.above,
              color: widget.color,
              icon: widget.icon,
              ground: context.tones.bg,
              tip: _tip,
              reveal: reveal?.line,
            ),
      child: widget.child,
    );
  }
}

/// Around the rows that are unfolding: how far the line has run down them.
class TreeReveal extends InheritedWidget {
  const TreeReveal({
    super.key,
    required this.line,
    required this.block,
    required super.child,
  });

  /// From 0, at the top of [block], to 1, past its end.
  final Animation<double> line;

  /// The box that holds the rows.
  final GlobalKey block;

  /// The line outlasts the unfolding, to be seen on its way.
  static const opening = Tokens.motionSong, closing = Tokens.motionBase;

  @override
  bool updateShouldNotify(TreeReveal old) =>
      old.line != line || old.block != block;
}

class _TreePainter extends CustomPainter {
  _TreePainter({
    required this.own,
    required this.above,
    required this.color,
    required this.icon,
    required this.ground,
    required this.tip,
    required this.reveal,
  }) : super(repaint: Listenable.merge([own, reveal]));

  final Animation<double>? own, reveal;
  final List<TreeLine> above;
  final Color color, ground;
  final double icon;
  final double Function() tip;

  /// The line's turn towards a row, and how far from the line the arrow ends.
  static const _bend = 7.0, _reach = 9.5, _head = 3.5;

  /// How much further the line runs while an arrow shoots out of it.
  static const turn = 40.0;

  static double _x(int level) => TreeLines._middle + level * TreeLines.step;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.height / 2;
    // Opaque: where a line and its turn overlap nothing shows.
    Paint pen(Color c, [double strength = .6]) => Paint()
      ..color = Color.lerp(ground, c, strength)!
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Those further out pass by.
    for (var i = 0; i < above.length - 1; i++) {
      if (!above[i].goesOn) continue;
      canvas.drawLine(
        Offset(_x(i), 0),
        Offset(_x(i), size.height),
        pen(above[i].color),
      );
    }

    if (above.lastOrNull case final line?) {
      final x = _x(above.length - 1), from = middle - _bend, at = tip();
      final down = at.clamp(0.0, line.goesOn ? size.height : from);
      if (down > 0) {
        canvas.drawLine(Offset(x, 0), Offset(x, down), pen(line.color));
      }
      final out = Curves.easeOut.transform(
        ((at - from) / turn).clamp(0.0, 1.0),
      );
      if (out > 0) {
        final path = Path()
          ..moveTo(x, from)
          ..quadraticBezierTo(x, middle, x + _bend, middle)
          ..lineTo(x + _reach, middle);
        if (out < 1) {
          for (final m in path.computeMetrics()) {
            canvas.drawPath(m.extractPath(0, m.length * out), pen(line.color));
          }
        } else {
          canvas.drawPath(path, pen(line.color));
        }
        // The head opens as the arrow arrives.
        final head = _head * ((out - .5) * 2).clamp(0.0, 1.0);
        if (head > 0) {
          canvas.drawPath(
            Path()
              ..moveTo(x + _reach - head, middle - head)
              ..lineTo(x + _reach, middle)
              ..lineTo(x + _reach - head, middle + head),
            pen(line.color, 1),
          );
        }
      }
    }

    final grown = ((own?.value ?? 0) / .2).clamp(0.0, 1.0);
    if (grown > 0) {
      final x = _x(above.length), from = middle + icon / 2 + 4;
      canvas.drawLine(
        Offset(x, from),
        Offset(x, from + (size.height - from) * grown),
        pen(color),
      );
    }
  }

  @override
  bool shouldRepaint(_TreePainter old) =>
      old.own != own ||
      old.reveal != reveal ||
      old.color != color ||
      old.icon != icon ||
      old.ground != ground ||
      !listEquals(old.above, above);
}
