import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'tokens.dart';

/// Hold a row and keep moving to pick many: every row from the one held to
/// the one under the finger is picked, and moving back lets go of them
/// again. At the top or bottom edge the list scrolls on by itself, faster
/// the nearer the edge. Held and let go without moving, a row opens its menu
/// ([SweepRow.onHold]); while picking ([picking]) it is picked instead.
///
/// The gesture belongs to the list, not to a row, so it lives on when the row
/// it began on has scrolled away. Rows say where they are by being a
/// [SweepRow].
class SweepSelect<T> extends StatefulWidget {
  const SweepSelect({
    super.key,
    required this.rows,
    required this.picking,
    required this.onStart,
    required this.onSweep,
    required this.onEnd,
    this.onHeld,
    this.onStep,
    this.insets = EdgeInsets.zero,
    this.enabled = true,
    required this.child,
  });

  /// The rows that can be picked, from the top, each with its [SweepRow.id].
  final List<(Object, T)> Function() rows;

  /// Whether rows are being picked already.
  final bool Function() picking;

  /// The first row of a sweep. [onSweep] follows with it alone.
  final void Function(T first) onStart;

  /// All rows the sweep covers now, from the top.
  final void Function(List<T> covered) onSweep;
  final VoidCallback onEnd;

  /// A row is held (a haptic), and the sweep reached another row.
  final VoidCallback? onHeld, onStep;

  /// What lies over the list at its top and bottom.
  final EdgeInsets insets;
  final bool enabled;
  final Widget child;

  /// How far a held finger moves before it picks: less is a hand that shakes.
  static const slop = 12.0;

  /// How close to the edge the list starts to scroll by itself, and how fast
  /// it goes at the edge, in pixels a second.
  static const edge = 88.0, speed = 1300.0;

  @override
  State<SweepSelect<T>> createState() => _SweepSelectState<T>();
}

/// What a [SweepRow] needs of the list it is in.
abstract interface class _SweepList {
  ValueNotifier<Object?> get held;
  bool get enabled;
  void add(_SweepRowState row);
  void remove(_SweepRowState row);
}

class _SweepScope extends InheritedWidget {
  const _SweepScope({
    required this.list,
    required this.enabled,
    required super.child,
  });
  final _SweepList list;
  final bool enabled;

  @override
  bool updateShouldNotify(_SweepScope old) => old.enabled != enabled;
}

class _SweepSelectState<T> extends State<SweepSelect<T>>
    with SingleTickerProviderStateMixin
    implements _SweepList {
  final _rows = <_SweepRowState>{};
  late final Ticker _scroller;

  /// The row that is held and not yet let go of or moved from.
  @override
  final held = ValueNotifier<Object?>(null);
  @override
  bool get enabled => widget.enabled;

  @override
  void add(_SweepRowState row) => _rows.add(row);
  @override
  void remove(_SweepRowState row) => _rows.remove(row);

  Offset _from = Offset.zero, _finger = Offset.zero;
  ScrollPosition? _position;
  Duration _ticked = Duration.zero;

  /// The sweep under way: the rows as they were when it began, where each is,
  /// the first one and the last one reached.
  List<(Object, T)>? _order;
  Map<Object, int> _places = const {};
  int _first = 0;
  int? _last;

  @override
  void initState() {
    super.initState();
    _scroller = createTicker(_scroll);
  }

  @override
  void dispose() {
    _scroller.dispose();
    held.dispose();
    super.dispose();
  }

  static Rect? _rectOf(_SweepRowState row) {
    if (!row.mounted) return null;
    final box = row.context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
  }

  _SweepRowState? _rowAt(Offset at) {
    for (final row in _rows) {
      if (_rectOf(row)?.contains(at) ?? false) return row;
    }
    return null;
  }

  /// The row nearest [y]: headings lie between rows, and a finger may be past
  /// the last one.
  int? _placeNear(double y) {
    int? place;
    var nearest = double.infinity;
    for (final row in _rows) {
      final at = _places[row.widget.id], rect = _rectOf(row);
      if (at == null || rect == null) continue;
      final away = y < rect.top
          ? rect.top - y
          : y > rect.bottom
          ? y - rect.bottom
          : 0.0;
      if (away < nearest) {
        nearest = away;
        place = at;
      }
    }
    return place;
  }

  /// The part of the list nothing lies over, on the screen.
  Rect get _open {
    final box = context.findRenderObject()! as RenderBox;
    return widget.insets.deflateRect(box.localToGlobal(Offset.zero) & box.size);
  }

  void _start(LongPressStartDetails d) {
    final row = _rowAt(d.globalPosition);
    if (row == null) return;
    _from = _finger = d.globalPosition;
    _position = Scrollable.maybeOf(row.context)?.position;
    widget.onHeld?.call();
    held.value = row.widget.id;
    if (widget.picking()) _sweep();
  }

  void _move(LongPressMoveUpdateDetails d) {
    _finger = d.globalPosition;
    if (_order == null) {
      if (held.value == null || (_finger - _from).distance < SweepSelect.slop) {
        return;
      }
      _sweep();
    }
    _reach();
    if (!_scroller.isActive && _pull != 0) {
      _ticked = Duration.zero;
      _scroller.start();
    }
  }

  /// The row held is the first of a sweep.
  void _sweep() {
    final id = held.value;
    held.value = null;
    final order = widget.rows();
    final places = {for (final (i, r) in order.indexed) r.$1: i};
    final first = places[id];
    if (first == null) return;
    _order = order;
    _places = places;
    _first = first;
    _last = null;
    widget.onStart(order[first].$2);
    _cover(first);
  }

  void _reach() {
    final open = _open;
    if (_order == null || open.isEmpty) return;
    final at = _placeNear(_finger.dy.clamp(open.top, open.bottom));
    if (at != null) _cover(at);
  }

  void _cover(int last) {
    if (last == _last) return;
    if (_last != null) widget.onStep?.call();
    _last = last;
    final (a, b) = last < _first ? (last, _first) : (_first, last);
    widget.onSweep([for (var i = a; i <= b; i++) _order![i].$2]);
  }

  /// How hard the finger pulls the list on: -1 at the top edge to 1 at the
  /// bottom one, 0 away from both.
  double get _pull {
    final open = _open;
    final edge = SweepSelect.edge.clamp(0.0, open.height / 3);
    if (edge == 0) return 0;
    final up = (open.top + edge - _finger.dy) / edge;
    final down = (_finger.dy - open.bottom + edge) / edge;
    return up > 0
        ? -up.clamp(0.0, 1.0)
        : down > 0
        ? down.clamp(0.0, 1.0)
        : 0;
  }

  void _scroll(Duration at) {
    final p = _position, pull = _pull;
    if (p == null || !p.hasPixels || _order == null || pull == 0) {
      return _scroller.stop();
    }
    // The rows it scrolled in last time are in their places now.
    _reach();
    final seconds = (at - _ticked).inMicroseconds / 1e6;
    _ticked = at;
    final to = (p.pixels + pull * pull.abs() * SweepSelect.speed * seconds)
        .clamp(p.minScrollExtent, p.maxScrollExtent);
    if (to != p.pixels) p.jumpTo(to);
  }

  void _end({required bool letGo}) {
    _scroller.stop();
    final id = held.value;
    held.value = null;
    _position = null;
    if (_order != null) {
      _order = null;
      _places = const {};
      widget.onEnd();
    } else if (letGo && id != null) {
      for (final row in _rows) {
        if (row.widget.id == id) return row.widget.onHold?.call();
      }
    }
  }

  @override
  Widget build(BuildContext context) => _SweepScope(
    list: this,
    enabled: widget.enabled,
    child: RawGestureDetector(
      // Rows say themselves what holding them does.
      excludeFromSemantics: true,
      gestures: {
        if (widget.enabled)
          _HoldRow: GestureRecognizerFactoryWithHandlers<_HoldRow>(
            () => _HoldRow((at) => _rowAt(at) != null),
            (g) => g
              ..onLongPressStart = _start
              ..onLongPressMoveUpdate = _move
              ..onLongPressEnd = ((_) => _end(letGo: true))
              ..onLongPressCancel = () => _end(letGo: false),
          ),
      },
      child: widget.child,
    ),
  );
}

/// A long press that begins on a row and nowhere else, so headings and
/// buttons keep their own.
class _HoldRow extends LongPressGestureRecognizer {
  _HoldRow(this.onRow);
  final bool Function(Offset at) onRow;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      super.isPointerAllowed(event) && onRow(event.position);
}

/// A row that [SweepSelect] can pick. It sinks a little while it is held, and
/// is tinted while it is picked.
class SweepRow extends StatefulWidget {
  const SweepRow({
    super.key,
    required this.id,
    required this.onHold,
    required this.picked,
    required this.builder,
  });

  /// What it is known by among [SweepSelect.rows].
  final Object id;

  /// Held and let go: its menu.
  final VoidCallback? onHold;
  final bool picked;

  /// The row; it takes the long press itself when it is in no [SweepSelect].
  final Widget Function(BuildContext context, VoidCallback? onLongPress)
  builder;

  @override
  State<SweepRow> createState() => _SweepRowState();
}

class _SweepRowState extends State<SweepRow> {
  _SweepList? _list;
  bool _held = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = context.dependOnInheritedWidgetOfExactType<_SweepScope>();
    final list = scope != null && scope.enabled ? scope.list : null;
    if (identical(list, _list)) return;
    _leave();
    _list = list;
    list?.add(this);
    list?.held.addListener(_look);
  }

  void _leave() {
    _list?.remove(this);
    _list?.held.removeListener(_look);
  }

  void _look() {
    final held = _list?.held.value == widget.id;
    if (held != _held) setState(() => _held = held);
  }

  @override
  void dispose() {
    _leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final accent = Theme.of(context).colorScheme.primary;
    final sweeps = _list != null;
    return Semantics(
      onLongPress: sweeps ? widget.onHold : null,
      child: AnimatedScale(
        scale: _held && !still ? .97 : 1,
        duration: Tokens.motionFast,
        curve: Tokens.curveIn,
        child: AnimatedContainer(
          duration: still ? Duration.zero : Tokens.motionFast,
          curve: Tokens.curveIn,
          decoration: BoxDecoration(
            color: accent.withValues(
              alpha: _held
                  ? .16
                  : widget.picked
                  ? .09
                  : 0,
            ),
            borderRadius: BorderRadius.circular(_held ? Tokens.radiusCard : 0),
          ),
          child: widget.builder(context, sweeps ? null : widget.onHold),
        ),
      ),
    );
  }
}
