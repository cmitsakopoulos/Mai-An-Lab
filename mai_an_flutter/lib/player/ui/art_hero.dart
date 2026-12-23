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
    this.radius = fullRadius,
  });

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
  Widget build(BuildContext context) => Hero(
    tag: 'now_playing_artwork',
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
    // The mini player's small copy is already decoded, so the flight never
    // starts blank while the large one loads over it.
    child: Stack(
      fit: StackFit.expand,
      children: [
        for (final width in [smallDecode, 1024])
          if (width == smallDecode || (path ?? '').isNotEmpty)
            Artwork(
              path: path,
              size: null,
              radius: 0,
              placeholder: width == smallDecode ? Icons.album_rounded : null,
              placeholderSize: 42,
              cacheWidth: width,
            ),
      ],
    ),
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
