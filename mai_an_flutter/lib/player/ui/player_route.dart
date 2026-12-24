import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../ui/tokens.dart';
import 'art_hero.dart';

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

/// The full player's page: the mini player grows into it and it shrinks back
/// into there, by itself or under a finger. While a finger holds it the top of
/// the page is exactly where the finger put it; let go, it settles the way it
/// was moving.
///
/// The page itself stays where it is and is uncovered by the growing pill, so
/// the cover, which flies between the same two places, never leaves it.
/// Without a pill the page slides up from the bottom instead.
class PlayerRoute extends PageRoute<void> {
  PlayerRoute({required this.builder, this.pill, this.coverTag});

  final WidgetBuilder builder;

  /// The mini player's pill on the screen, as its render box.
  final RenderBox? Function()? pill;

  /// The flight of the cover between that mini player and the page. Each mini
  /// player has its own, so that a cover never flies from one to another.
  final Object? coverTag;

  Rect? _pillRect;

  /// Where the pill is now; where it last was when it is gone.
  Rect? get _from {
    final box = pill?.call(), page = navigator?.context.findRenderObject();
    if (box != null && page != null && box.attached && box.hasSize) {
      _pillRect = box.localToGlobal(Offset.zero, ancestor: page) & box.size;
    }
    return _pillRect;
  }

  /// How far the top of the page travels.
  double get _travel => _from?.top ?? navigator?.context.size?.height ?? 0;

  /// How much of the names and buttons shows: they come once the cover has
  /// passed over them, and go before it comes back.
  late final Animation<double> controls = pill == null
      ? kAlwaysCompleteAnimation
      : animation!.drive(CurveTween(curve: const Interval(.5, .95)));

  /// The pill gives way to the page at once, and the page to the pill when it
  /// is nearly there.
  double get _solid {
    final c = controller;
    if (c == null) return 1;
    final over = c.status == AnimationStatus.reverse && !_byHand ? .22 : .08;
    return (c.value / over).clamp(0.0, 1.0);
  }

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
      if (pill != null) {
        return CustomPaint(
          foregroundPainter: gone == 0
              ? null
              : _Edge(this, context.tones.solidEdge(context.tones.glassEdge)),
          child: ClipRRect(
            clipBehavior: gone == 0 ? Clip.none : Clip.antiAlias,
            clipper: _Growing(this),
            child: Opacity(opacity: _solid, child: child),
          ),
        );
      }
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

  /// The part of [page] uncovered so far.
  RRect _shape(Size page) {
    final full = Offset.zero & page, from = _from ?? full;
    final t = animation?.value ?? 1;
    // The pill's corners, a sheet's on the way, square once it fills the
    // screen.
    final radius =
        lerpDouble(ArtHero.miniRadius, Tokens.radiusSheet, t)! *
        ((1 - t) * 8).clamp(0.0, 1.0);
    return RRect.fromRectAndRadius(
      Rect.lerp(from, full, t)!,
      Radius.circular(radius),
    );
  }

  /// Whether the page is still and can be taken by a finger.
  bool get canDrag =>
      isCurrent && !_dragging && (controller?.isCompleted ?? false);

  void dragStart() {
    if (!canDrag) return;
    _byHand = _dragging = true;
    _held = navigator?..didStartUserGesture();
  }

  /// The navigator that was told a finger has the page. Until it is told that
  /// this is over, no page takes a tap: every way out must come by
  /// [_release].
  NavigatorState? _held;

  void _release() {
    final nav = _held;
    _held = null;
    if (nav != null && nav.mounted) nav.didStopUserGesture();
  }

  /// Closed by something else, such as Back, while a finger has it: it goes
  /// on closing by itself.
  @override
  bool didPop(void result) {
    _dragging = false;
    return super.didPop(result);
  }

  @override
  void dispose() {
    // Not at once: the whole app may be going.
    if (_held != null) {
      SchedulerBinding.instance
        ..addPostFrameCallback((_) => _release())
        ..ensureVisualUpdate();
    }
    super.dispose();
  }

  /// Moves the page down by [dy] logical pixels (up when negative).
  void dragBy(double dy) {
    if (!_dragging) return;
    final c = controller, travel = _travel;
    if (c == null || travel <= 0) return;
    c.value = (c.value - dy / travel).clamp(0.0, 1.0);
  }

  /// Let go at [velocity] px/s, positive downwards.
  void dragEnd([double velocity = 0]) {
    if (!_dragging) return;
    _dragging = false;
    final c = controller, nav = navigator;
    if (c == null || nav == null || !isActive) return _release();
    final close = velocity.abs() > _flick
        ? velocity > 0
        : c.value < 1 - _closePast;
    final left = close ? c.value : 1 - c.value;
    // The rest of the way at about the finger's speed.
    final ms = velocity.abs() > _flick
        ? (left * _travel / velocity.abs() * 1600).clamp(140, 320)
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
    if (!c.isAnimating) return _release();
    late final AnimationStatusListener done;
    done = (status) {
      if (status.isAnimating) return;
      _release();
      c.removeStatusListener(done);
    };
    c.addStatusListener(done);
  }
}

/// Reads the shape while painting, when the page underneath has been laid out
/// and the pill is where it will be seen.
class _Growing extends CustomClipper<RRect> {
  _Growing(this.route) : super(reclip: route.animation);
  final PlayerRoute route;

  @override
  RRect getClip(Size size) => route._shape(size);

  @override
  bool shouldReclip(_Growing old) => true;
}

/// The pill's edge, which stays around the page until it fills the screen.
class _Edge extends CustomPainter {
  _Edge(this.route, this.color) : super(repaint: route.animation);
  final PlayerRoute route;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = route._solid * color.a;
    canvas.drawRRect(
      route._shape(size).deflate(Tokens.edgeWidth / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = Tokens.edgeWidth
        ..color = color.withValues(alpha: alpha),
    );
  }

  @override
  bool shouldRepaint(_Edge old) => old.color != color;
}
