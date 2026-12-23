import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../ui/tokens.dart';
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

  /// The corners of this end of the flight, in the full player.
  final double radius;

  static const miniRadius = Tokens.radiusThumb;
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
      hero.findAncestorWidgetOfExactType<ArtHero>()?.radius ?? miniRadius;

  Widget _flight(Animation<double> animation, double radius) => AnimatedBuilder(
    animation: animation,
    // The mini player's small copy is already decoded, so the flight never
    // starts blank while the large one loads over it.
    child: Stack(
      fit: StackFit.expand,
      children: [
        for (final width in [128, 1024])
          if (width == 128 || (path ?? '').isNotEmpty)
            Artwork(
              path: path,
              size: null,
              radius: 0,
              placeholder: width == 128 ? Icons.album_rounded : null,
              placeholderSize: 42,
              cacheWidth: width,
            ),
      ],
    ),
    builder: (_, child) => ClipRRect(
      // 0 is the mini player on the way in and on the way back alike.
      borderRadius: BorderRadius.circular(
        miniRadius + (radius - miniRadius) * animation.value,
      ),
      child: child,
    ),
  );
}
