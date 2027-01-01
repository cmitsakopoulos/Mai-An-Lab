import 'package:flutter/material.dart';

/// Something that comes to a page already on screen: it fades in and rises
/// into its place, once, [delay] after it was put there.
class Arrive extends StatefulWidget {
  const Arrive({
    super.key,
    required this.child,
    required this.moves,
    this.delay = Duration.zero,
  });

  final Widget child;

  /// Read when it is put there; false shows it at once.
  final bool moves;
  final Duration delay;

  @override
  State<Arrive> createState() => _ArriveState();
}

class _ArriveState extends State<Arrive> with SingleTickerProviderStateMixin {
  static const _lasts = Duration(milliseconds: 240);

  /// Only while it moves: at rest it costs nothing.
  AnimationController? _c;
  late Animation<double> _at;
  final _child = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (!widget.moves) return;
    final all = widget.delay + _lasts;
    final c = _c = AnimationController(vsync: this, duration: all);
    _at = CurvedAnimation(
      parent: c,
      curve: Interval(
        widget.delay.inMilliseconds / all.inMilliseconds,
        1,
        curve: Curves.easeOutCubic,
      ),
    );
    c.forward().whenComplete(() {
      if (!mounted) return;
      setState(() => _c = null);
      c.dispose();
    });
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = KeyedSubtree(key: _child, child: widget.child);
    if (_c == null) return child;
    return FadeTransition(
      opacity: _at,
      child: AnimatedBuilder(
        animation: _at,
        builder: (_, child) => Transform.translate(
          offset: Offset(0, 10 * (1 - _at.value)),
          child: child,
        ),
        child: child,
      ),
    );
  }
}
