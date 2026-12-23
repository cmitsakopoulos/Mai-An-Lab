import 'package:flutter/material.dart';

/// Swiping a cover or a title to another song: it moves with the finger, and
/// past a point (or flicked) leaves that way while the next one comes in from
/// the other side. A short pull springs back.
class SwipeSong extends StatefulWidget {
  const SwipeSong({
    super.key,
    required this.onNext,
    required this.onPrevious,
    required this.child,
    this.enabled = true,
  });

  final VoidCallback onNext, onPrevious;
  final Widget child;
  final bool enabled;

  @override
  State<SwipeSong> createState() => _SwipeSongState();
}

class _SwipeSongState extends State<SwipeSong>
    with SingleTickerProviderStateMixin {
  /// How far it has moved, in widths of itself.
  late final _at = AnimationController.unbounded(vsync: this);
  double _width = 1;
  int _swipe = 0;

  /// Counts the songs swiped to. Each comes in as itself: it is already
  /// arriving from the side, so it doesn't also fade out of the last one.
  int _song = 0;

  static const _flick = 350.0;
  static const _far = .32;

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  Future<void> _end(double velocity) async {
    final n = ++_swipe;
    final at = _at.value;
    final next = velocity.abs() > _flick ? velocity < 0 : at < 0;
    final go =
        (velocity.abs() > _flick && velocity.sign == at.sign) ||
        at.abs() > _far;
    if (!go) return _settle();
    await _at.animateTo(
      next ? -1.1 : 1.1,
      duration: const Duration(milliseconds: 130),
      curve: Curves.easeOut,
    );
    if (!mounted || n != _swipe) return;
    next ? widget.onNext() : widget.onPrevious();
    setState(() => _song++);
    _at.value = next ? .5 : -.5;
    await _settle();
  }

  Future<void> _settle() => _at.animateTo(
    0,
    duration: const Duration(milliseconds: 260),
    curve: Curves.easeOutCubic,
  );

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onHorizontalDragStart: widget.enabled
        ? (_) {
            _swipe++;
            _at.stop();
            _width = context.size?.width ?? 1;
          }
        : null,
    onHorizontalDragUpdate: widget.enabled
        ? (d) => _at.value += (d.primaryDelta ?? 0) / _width
        : null,
    onHorizontalDragEnd: widget.enabled
        ? (d) => _end(d.primaryVelocity ?? 0)
        : null,
    onHorizontalDragCancel: widget.enabled ? _settle : null,
    child: AnimatedBuilder(
      animation: _at,
      child: KeyedSubtree(key: ValueKey(_song), child: widget.child),
      builder: (context, child) {
        final at = _at.value;
        // At rest there is no layer to composite.
        if (at == 0) return child!;
        return Opacity(
          opacity: (1 - at.abs() * .9).clamp(0.0, 1.0),
          child: FractionalTranslation(
            translation: Offset(at, 0),
            transformHitTests: false,
            child: child,
          ),
        );
      },
    ),
  );
}
