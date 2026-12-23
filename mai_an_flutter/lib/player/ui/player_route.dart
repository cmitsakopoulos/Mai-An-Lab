import 'package:flutter/material.dart';

import '../../ui/tokens.dart';

/// The page's progress: eased by itself, exact under a finger. The page and
/// the cover's flight both read this one, so they stay together.
class _Progress extends Animation<double>
    with AnimationWithParentMixin<double> {
  _Progress(this.parent, this._byHand);

  @override
  final Animation<double> parent;
  final bool Function() _byHand;

  @override
  double get value {
    final t = parent.value;
    if (_byHand()) return t;
    return parent.status == AnimationStatus.reverse
        ? Curves.easeInCubic.transform(t)
        : Tokens.curveIn.transform(t);
  }
}

/// The full player's page: it rises from the mini player and goes back down,
/// by itself or under a finger. While a finger holds it the page is exactly
/// where the finger put it; let go, it settles the way it was moving.
class PlayerRoute extends PageRoute<void> {
  PlayerRoute({required this.builder});

  final WidgetBuilder builder;

  static PlayerRoute? of(BuildContext context) {
    final route = ModalRoute.of(context);
    return route is PlayerRoute ? route : null;
  }

  /// Let go slower than this (px/s), the page settles to the nearer end.
  static const _flick = 500.0;

  /// How much of the page must be gone before letting go closes it.
  static const _closePast = .22;

  @override
  bool get opaque => true;
  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  bool get maintainState => true;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 360);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 280);

  /// Where the finger is, not a curve through it. Set and cleared only at the
  /// ends, where the two agree, so the page never jumps.
  bool _byHand = false;
  bool _dragging = false;

  bool get dragging => _dragging;

  @override
  Animation<double> createAnimation() =>
      _Progress(super.createAnimation(), () => _byHand);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => builder(context);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => AnimatedBuilder(
    animation: animation,
    child: child,
    builder: (context, child) {
      final gone = 1 - animation.value;
      // Round while it moves, square once it fills the screen.
      return FractionalTranslation(
        translation: Offset(0, gone),
        child: ClipRRect(
          clipBehavior: gone == 0 ? Clip.none : Clip.antiAlias,
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(
              Tokens.radiusSheet * (gone * 8).clamp(0.0, 1.0),
            ),
          ),
          child: child,
        ),
      );
    },
  );

  /// Whether the page is still and can be taken by a finger.
  bool get canDrag =>
      isCurrent && !_dragging && (controller?.isCompleted ?? false);

  void dragStart() {
    if (!canDrag) return;
    _byHand = _dragging = true;
    navigator?.didStartUserGesture();
  }

  /// Moves the page down by [dy] logical pixels (up when negative).
  void dragBy(double dy) {
    if (!_dragging) return;
    final c = controller, height = navigator?.context.size?.height ?? 0;
    if (c == null || height <= 0) return;
    c.value = (c.value - dy / height).clamp(0.0, 1.0);
  }

  /// Let go at [velocity] px/s, positive downwards.
  void dragEnd([double velocity = 0]) {
    if (!_dragging) return;
    _dragging = false;
    final c = controller, nav = navigator;
    if (c == null || nav == null || !isActive) return;
    final close = velocity.abs() > _flick
        ? velocity > 0
        : c.value < 1 - _closePast;
    final left = close ? c.value : 1 - c.value;
    // The rest of the way at about the finger's speed.
    final height = nav.context.size?.height ?? 800;
    final ms = velocity.abs() > _flick
        ? (left * height / velocity.abs() * 1600).clamp(140, 320)
        : 260;
    final time = Duration(milliseconds: ms.round());
    if (close) {
      nav.pop();
      if (c.isAnimating) {
        c.animateBack(0, duration: time, curve: Curves.easeOut);
      }
    } else {
      c
          .animateTo(1, duration: time, curve: Curves.easeOut)
          .whenCompleteOrCancel(() {
            if (c.isCompleted) _byHand = false;
          });
    }
    // The artwork stays in flight until the page has settled.
    if (!c.isAnimating) {
      nav.didStopUserGesture();
      return;
    }
    late final AnimationStatusListener done;
    done = (status) {
      if (status.isAnimating) return;
      nav.didStopUserGesture();
      c.removeStatusListener(done);
    };
    c.addStatusListener(done);
  }
}
