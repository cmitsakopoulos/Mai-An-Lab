import 'package:flutter/material.dart';

import '../../ui/tokens.dart';
import 'artwork.dart';

/// The cover that grows from the mini player into the full player and back.
///
/// Material's default flight curves and changes width before height, which
/// squashes a square cover on the way. This one keeps it square, and rounds
/// its corners in step with its size.
class ArtHero extends StatelessWidget {
  const ArtHero({super.key, required this.path, required this.child});

  /// The cover in flight.
  final String? path;
  final Widget child;

  static const miniRadius = Tokens.radiusThumb;
  static const fullRadius = 22.0;

  @override
  Widget build(BuildContext context) => Hero(
    tag: 'now_playing_artwork',
    createRectTween: (a, b) => RectTween(begin: a, end: b),
    flightShuttleBuilder: (_, animation, _, _, _) => AnimatedBuilder(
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
          miniRadius + (fullRadius - miniRadius) * animation.value,
        ),
        child: child,
      ),
    ),
    child: child,
  );
}
