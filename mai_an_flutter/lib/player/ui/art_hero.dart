import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'artwork.dart';

/// The cover that grows from the mini player into the full player and back.
///
/// Material's default flight curves and changes width before height, which
/// squashes a square cover on the way. This one keeps it square, and rounds
/// its corners in step with its size.
class ArtHero extends StatelessWidget {
  const ArtHero({
    super.key,
    required this.path,
    required this.child,
    required this.tag,
    this.radius = fullRadius,
  });

  /// The mini player and the page it opened share one; null stays put.
  final Object? tag;

  /// The cover in flight.
  final String? path;
  final Widget child;

  /// The corners of this end of the flight: 0 in the mini player, which cuts
  /// them itself.
  final double radius;

  /// The mini player's pill, whose left end the cover fills.
  static const miniRadius = 20.0;
  static const _mini = BorderRadius.horizontal(
    left: Radius.circular(miniRadius),
  );

  /// The width the small cover is decoded at, wherever it shows, so that it
  /// is decoded once.
  static const smallDecode = 192;
  static const fullRadius = 22.0;

  @override
  Widget build(BuildContext context) => switch (tag) {
    final tag? => _hero(tag),
    null => child,
  };

  Widget _hero(Object tag) => Hero(
    tag: tag,
    // Under a finger the cover goes down with the page.
    transitionOnUserGestures: true,
    // [PlayerRoute] eases its own animation; the cover keeps to it.
    curve: Curves.linear,
    createRectTween: (a, b) => RectTween(begin: a, end: b),
    flightShuttleBuilder: (_, animation, _, from, to) => _flight(
      animation,
      // Whichever end is in the full player.
      math.max(_radiusOf(from), _radiusOf(to)),
    ),
    child: child,
  );

  static double _radiusOf(BuildContext hero) =>
      hero.findAncestorWidgetOfExactType<ArtHero>()?.radius ?? 0;

  Widget _flight(Animation<double> animation, double radius) => AnimatedBuilder(
    animation: animation,
    child: CoverInFlight(path: path),
    builder: (_, child) => ClipRRect(
      // 0 is the mini player on the way in and on the way back alike.
      borderRadius: BorderRadius.lerp(
        _mini,
        BorderRadius.circular(radius),
        animation.value,
      )!,
      child: child,
    ),
  );
}

/// A cover on its way between its small and its large place. The small copy is
/// already decoded, so it never starts blank while the large one loads over
/// it.
class CoverInFlight extends StatelessWidget {
  const CoverInFlight({super.key, required this.path});

  final String? path;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      for (final width in [ArtHero.smallDecode, 1024])
        if (width == ArtHero.smallDecode || (path ?? '').isNotEmpty)
          Artwork(
            path: path,
            size: null,
            radius: 0,
            placeholder: width == ArtHero.smallDecode
                ? Icons.album_rounded
                : null,
            placeholderSize: 42,
            cacheWidth: width,
          ),
    ],
  );
}
