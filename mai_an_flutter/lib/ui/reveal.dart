import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'tokens.dart';

/// Opens its child out of the edge of what it belongs to, and closes it back
/// into there: a pill rising from the tab bar, rows unfolding under their
/// heading. The child stays while it closes, so an empty box never folds.
///
/// Null hides it. At rest it costs nothing: no clip and no ticker.
class Reveal extends StatefulWidget {
  const Reveal({
    super.key,
    required this.child,
    this.arrives = false,
    this.duration = Tokens.motionBase,
    this.onGone,
  });

  final Widget? child;

  /// Called once it is shut.
  final VoidCallback? onGone;

  /// Whether a child that is there from the start opens too, for something
  /// that comes to a page already on screen.
  final bool arrives;
  final Duration duration;

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  late final _open = AnimationController(
    vsync: this,
    value: widget.child == null || widget.arrives ? 0 : 1,
  );
  late final _eased = CurvedAnimation(
    parent: _open,
    curve: Tokens.curveIn,
    reverseCurve: Tokens.curveOut,
  );
  Widget? _last;

  @override
  void initState() {
    super.initState();
    _last = widget.child;
    _open.addStatusListener((status) {
      if (status.isDismissed && mounted) _shut();
    });
  }

  /// Lets go of what it showed.
  void _shut() {
    if (widget.child != null || _last == null) return;
    setState(() => _last = null);
    final gone = widget.onGone;
    if (gone == null) return;
    // With Reduce Motion this comes while the list itself is being built.
    SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks
        ? SchedulerBinding.instance.addPostFrameCallback((_) => gone())
        : gone();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _open.duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : widget.duration;
    if (widget.child != null && !_open.isCompleted) _open.forward();
  }

  @override
  void didUpdateWidget(Reveal old) {
    super.didUpdateWidget(old);
    if (widget.child != null) _last = widget.child;
    if ((widget.child == null) == (old.child == null)) return;
    widget.child == null ? _open.reverse() : _open.forward();
    // Shut at once, a controller that began open doesn't say so.
    if (_open.isDismissed) _shut();
  }

  @override
  void dispose() {
    _eased.dispose();
    _open.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final leaving = widget.child == null;
    return AnimatedBuilder(
      animation: _eased,
      child: IgnorePointer(
        ignoring: leaving,
        child: ExcludeSemantics(
          excluding: leaving,
          child: _last ?? const SizedBox.shrink(),
        ),
      ),
      builder: (context, child) {
        final t = _eased.value;
        return ClipRect(
          clipBehavior: t == 1 ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: t,
            child: child,
          ),
        );
      },
    );
  }
}

/// The rows of a list that changes while it is watched: a new one unfolds and
/// one that is gone folds away where it was. What was there first simply is
/// there.
class RevealRows {
  List<Widget>? _rows;
  final _gone = <Key>{};

  /// [rows], each with a key of its own, and those still folding away.
  /// [changed] is called when one of these is done, to build again.
  List<Widget> of(List<Widget> rows, {required VoidCallback changed}) {
    final before = _rows;
    final had = {for (final row in before ?? rows) row.key!};
    final now = {for (final row in rows) row.key!};
    final all = [...rows];
    var at = 0;
    for (final row in before ?? const <Widget>[]) {
      if (now.contains(row.key)) {
        at = all.indexWhere((r) => r.key == row.key) + 1;
      } else if (!_gone.contains(row.key)) {
        all.insert(at++, row);
      }
    }
    _gone.clear();
    _rows = all;
    return [
      for (final row in all)
        Reveal(
          key: row.key,
          arrives: !had.contains(row.key),
          onGone: () {
            _gone.add(row.key!);
            changed();
          },
          child: now.contains(row.key) ? row : null,
        ),
    ];
  }
}

/// Fades its child in when what it shows, [of], becomes something else. What
/// was there first simply is there.
class FadeOnChange extends StatefulWidget {
  const FadeOnChange({super.key, required this.of, required this.child});

  final Object? of;
  final Widget child;

  @override
  State<FadeOnChange> createState() => _FadeOnChangeState();
}

class _FadeOnChangeState extends State<FadeOnChange>
    with SingleTickerProviderStateMixin {
  late final _in = AnimationController(
    vsync: this,
    duration: Tokens.motionFast,
    value: 1,
  );
  late final _eased = _in.drive(CurveTween(curve: Tokens.curveIn));

  @override
  void didUpdateWidget(FadeOnChange old) {
    super.didUpdateWidget(old);
    if (widget.of == old.of || MediaQuery.disableAnimationsOf(context)) return;
    _in.forward(from: 0);
  }

  @override
  void dispose() {
    _in.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _eased, child: widget.child);
}

/// [FadeOnChange] for a part of a scrolling list.
class SliverFadeOnChange extends FadeOnChange {
  const SliverFadeOnChange({
    super.key,
    required super.of,
    required Widget sliver,
  }) : super(child: sliver);

  @override
  State<FadeOnChange> createState() => _SliverFadeOnChangeState();
}

class _SliverFadeOnChangeState extends _FadeOnChangeState {
  @override
  Widget build(BuildContext context) =>
      SliverFadeTransition(opacity: _eased, sliver: widget.child);
}

/// Runs [controller] over and over, or holds it still with Reduce Motion. For
/// `didChangeDependencies`.
void repeatUnlessStill(BuildContext context, AnimationController controller) {
  if (MediaQuery.disableAnimationsOf(context)) {
    controller.stop();
  } else if (!controller.isAnimating) {
    controller.repeat();
  }
}
