import 'dart:async';

import 'package:flutter/material.dart';

import '../core/haptics.dart';
import 'tokens.dart';

/// What every selector in the app moves on (5.3): choices side by side and
/// one pill, which slides to the choice tapped, or is dragged along under a
/// finger, ticking past each choice, and taken where it is let go. How it
/// looks is the caller's: [SlidingSegmented] for the bars, [SlideChoice] for
/// a value.
class SlideTrack extends StatefulWidget {
  const SlideTrack({
    super.key,
    required this.count,
    required this.index,
    required this.onSelect,
    required this.cell,
    required this.pill,
    required this.frame,
    this.widths,
    this.lineHeight,
  });

  final int count;

  /// The choice taken; -1: none, and no pill.
  final int index;

  /// Null: it can't be changed now.
  final ValueChanged<int>? onSelect;

  /// Choice [i], [lit] while the pill is on it. Its own tap is its to take.
  final Widget Function(int i, bool lit) cell;

  /// The pill's look on choice [lit], and while a finger has it.
  final Widget Function(int lit, bool held) pill;

  /// Lays the pill under the cells; both fill the room they are given.
  final Widget Function(Widget pill, Widget cells) frame;

  /// The least each choice needs; room to spare is shared out. What doesn't
  /// fit goes on a next line. Null: all as wide as each other, on one line.
  final List<double>? widths;

  /// With it the cells ask for this much height a line; else they fill what
  /// they get.
  final double? lineHeight;

  /// The pill, for tests.
  static const pillKey = ValueKey('slide-pill');

  @override
  State<SlideTrack> createState() => _SlideTrackState();
}

class _SlideTrackState extends State<SlideTrack>
    with SingleTickerProviderStateMixin {
  late final _move = AnimationController(vsync: this, value: 1);
  final _finger = ValueNotifier<Offset?>(null);
  final _area = GlobalKey();

  /// Where the pill is, and where its present move began.
  Rect? _shown, _from;

  /// The choice under the finger, then the one it was let go on until the
  /// caller has taken it ([_held] gives up waiting).
  int? _over;
  Timer? _held;

  int get _lit => _over ?? widget.index;

  @override
  void didUpdateWidget(SlideTrack old) {
    super.didUpdateWidget(old);
    if (widget.count != old.count || widget.onSelect == null) _letGo();
    if (widget.index != old.index && _finger.value == null) {
      final there = _over == widget.index;
      _letGo();
      if (!there) _slide(from: old.index < 0 ? null : _shown);
    }
  }

  @override
  void dispose() {
    _held?.cancel();
    _move.dispose();
    _finger.dispose();
    super.dispose();
  }

  void _letGo() {
    _held?.cancel();
    _over = null;
    _finger.value = null;
  }

  void _slide({required Rect? from, Duration time = Tokens.motionBase}) {
    _from = from;
    if (from == null || MediaQuery.disableAnimationsOf(context)) {
      _move.value = 1;
    } else {
      _move.duration = time;
      _move.forward(from: 0);
    }
  }

  void _drag(Offset at, {bool start = false}) {
    final box = _area.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || widget.count < 2) return;
    final p = box.globalToLocal(at);
    final cells = _lay(widget.widths, widget.count, box.size);
    final near = Offset(
      p.dx.clamp(0, box.size.width - .1),
      p.dy.clamp(0, box.size.height - .1),
    );
    final over = cells.indexWhere((r) => r.contains(near));
    final was = _lit, oneLine = cells.last.top == cells.first.top;
    if (start) _held?.cancel();
    _finger.value = p;
    if (over >= 0 && over != was) {
      unawaited(Haptics.current?.trigger('eq_drag'));
    }
    if (start || over != was && over >= 0) {
      setState(() => _over = over < 0 ? was : over);
    }
    // It catches up with the finger, then stays under it; across lines it
    // goes from choice to choice.
    if (start || !oneLine && over != was) {
      _slide(from: widget.index < 0 && start ? null : _shown, time: _catchUp);
    }
  }

  static const _catchUp = Duration(milliseconds: 120);

  void _drop() {
    final to = _over;
    if (_finger.value == null || to == null) return;
    setState(() => _finger.value = null);
    _slide(from: _shown, time: Tokens.motionFast);
    if (to == widget.index) {
      _over = null;
      return;
    }
    // A caller that saves first answers a little later; one that refuses
    // gets its old choice back.
    _held = Timer(const Duration(milliseconds: 800), () {
      if (!mounted) return;
      setState(() => _over = null);
      _slide(from: _shown);
    });
    widget.onSelect?.call(to);
  }

  void _cancel() {
    if (_finger.value == null) return;
    setState(_letGo);
    _slide(from: _shown);
  }

  Rect _pillIn(Size size) {
    final cells = _lay(widget.widths, widget.count, size);
    if (cells.isEmpty) return Rect.zero;
    final f = _finger.value, lit = _lit;
    final Rect to;
    if (f != null && cells.last.top == cells.first.top) {
      to = _under(cells, f.dx);
    } else {
      to = lit < 0 || lit >= cells.length ? _shown ?? cells.first : cells[lit];
    }
    final t = Tokens.curveIn.transform(_move.value);
    return _shown = _from == null || t >= 1 ? to : Rect.lerp(_from, to, t)!;
  }

  /// The pill with its middle at [x], as wide as what it lies on.
  static Rect _under(List<Rect> cells, double x) {
    if (x <= cells.first.center.dx) return cells.first;
    for (var i = 1; i < cells.length; i++) {
      final a = cells[i - 1], b = cells[i];
      if (x > b.center.dx) continue;
      return Rect.lerp(a, b, (x - a.center.dx) / (b.center.dx - a.center.dx))!;
    }
    return cells.last;
  }

  @override
  Widget build(BuildContext context) {
    final lit = _lit, held = _finger.value != null, can = widget.onSelect;
    final framed = widget.frame(
      CustomSingleChildLayout(
        key: _area,
        delegate: _PillLayout(this),
        child: AnimatedOpacity(
          key: SlideTrack.pillKey,
          duration: Tokens.motionFast,
          opacity: lit >= 0 ? 1 : 0,
          child: widget.pill(lit, held),
        ),
      ),
      CustomMultiChildLayout(
        delegate: _CellLayout(widget.widths, widget.count, widget.lineHeight),
        children: [
          for (var i = 0; i < widget.count; i++)
            LayoutId(id: i, child: widget.cell(i, i == lit)),
        ],
      ),
    );
    return GestureDetector(
      excludeFromSemantics: true,
      onHorizontalDragStart: can == null
          ? null
          : (d) => _drag(d.globalPosition, start: true),
      onHorizontalDragUpdate: can == null
          ? null
          : (d) {
              if (_finger.value != null) _drag(d.globalPosition);
            },
      onHorizontalDragEnd: can == null ? null : (_) => _drop(),
      onHorizontalDragCancel: can == null ? null : _cancel,
      child: framed,
    );
  }
}

/// The choices of each line, by number.
List<List<int>> _lines(List<double> widths, double room) {
  final lines = <List<int>>[[]];
  var used = 0.0;
  for (final (i, w) in widths.indexed) {
    if (lines.last.isNotEmpty && used + w > room + .5) {
      lines.add([]);
      used = 0;
    }
    lines.last.add(i);
    used += w;
  }
  return lines;
}

List<Rect> _lay(List<double>? widths, int n, Size size) {
  if (n == 0) return const [];
  if (widths == null) {
    final w = size.width / n;
    return [
      for (var i = 0; i < n; i++) Rect.fromLTWH(w * i, 0, w, size.height),
    ];
  }
  final lines = _lines(widths, size.width), h = size.height / lines.length;
  final out = <Rect>[];
  for (final (y, line) in lines.indexed) {
    final need = line.fold(0.0, (a, i) => a + widths[i]);
    final more = (size.width - need) / line.length;
    var x = 0.0;
    for (final i in line) {
      out.add(Rect.fromLTWH(x, y * h, widths[i] + more, h));
      x = out.last.right;
    }
  }
  return out;
}

class _PillLayout extends SingleChildLayoutDelegate {
  _PillLayout(this.of)
    : super(relayout: Listenable.merge([of._move, of._finger]));
  final _SlideTrackState of;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) =>
      BoxConstraints.tight(of._pillIn(c.biggest).size);

  @override
  Offset getPositionForChild(Size size, Size child) => of._pillIn(size).topLeft;

  @override
  bool shouldRelayout(_PillLayout old) => true;
}

class _CellLayout extends MultiChildLayoutDelegate {
  _CellLayout(this.widths, this.count, this.lineHeight);
  final List<double>? widths;
  final int count;
  final double? lineHeight;

  @override
  Size getSize(BoxConstraints c) {
    final asked = widths?.fold(0.0, (a, b) => a + b) ?? 0;
    final w = c.hasBoundedWidth ? c.maxWidth : asked;
    final line = lineHeight, all = widths;
    final h = line == null
        ? (c.hasBoundedHeight ? c.maxHeight : 0.0)
        : line * (all == null ? 1 : _lines(all, w).length);
    return c.constrain(Size(w, h));
  }

  @override
  void performLayout(Size size) {
    for (final (i, r) in _lay(widths, count, size).indexed) {
      layoutChild(i, BoxConstraints.tight(r.size));
      positionChild(i, r.topLeft);
    }
  }

  @override
  bool shouldRelayout(_CellLayout old) =>
      old.count != count ||
      old.lineHeight != lineHeight ||
      '${old.widths}' != '$widths';
}
