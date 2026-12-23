import 'dart:io';

import 'package:flutter/material.dart';

import '../../ui/tokens.dart';

/// Cover art from a local file or an `http(s)` URL (stream previews, new
/// releases), cross-fading when it changes, with the Flet placeholder (an
/// icon on SURFACE2) underneath while there is none.
class Artwork extends StatelessWidget {
  const Artwork({
    super.key,
    required this.path,
    required this.size,
    required this.radius,
    required this.placeholder,
    this.placeholderSize,
    this.cacheWidth,
  });

  /// Local file path or `http://` / `https://` URL.
  final String? path;

  /// Null to fill the parent.
  final double? size;
  final double radius;

  /// Null leaves the box empty, for art laid over something else.
  final IconData? placeholder;
  final double? placeholderSize;

  /// Decode width in physical pixels (the art is at most 512 px anyway).
  final int? cacheWidth;

  static bool isNetworkUrl(String value) {
    final lower = value.toLowerCase();
    return lower.startsWith('https://') || lower.startsWith('http://');
  }

  /// Decodes a local cover before it is needed, for an [Artwork] with the
  /// same [cacheWidth].
  static void ready(BuildContext context, String? path, int cacheWidth) {
    if (path == null || path.isEmpty || isNetworkUrl(path)) return;
    precacheImage(
      ResizeImage.resizeIfNeeded(cacheWidth, null, FileImage(File(path))),
      context,
      onError: (_, _) {},
    );
  }

  // Cached results may carry provider URLs even when online Search
  // is blocked. Image.network cannot use the native VPN lease.
  static bool needsProviderRoute(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return [
      'qobuz.com',
      'qobuz.fr',
      'deezer.com',
      'dzcdn.net',
    ].any((domain) => host == domain || host.endsWith('.$domain'));
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final p = path;
    final base = Container(
      width: size,
      height: size,
      color: context.tones.surface2,
      alignment: Alignment.center,
      child: Icon(placeholder, color: accent, size: placeholderSize),
    );
    Widget imageFor(String src) {
      if (isNetworkUrl(src)) {
        if (Platform.isIOS && needsProviderRoute(src)) {
          return const SizedBox.shrink();
        }
        return Image.network(
          src,
          key: ValueKey(src),
          fit: BoxFit.cover,
          cacheWidth: cacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        );
      }
      return Image.file(
        File(src),
        key: ValueKey(src),
        fit: BoxFit.cover,
        cacheWidth: cacheWidth,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (placeholder != null) base,
            AnimatedSwitcher(
              duration: Tokens.motionSong,
              // The old cover stays whole underneath until the new one covers
              // it. Two half-clear covers would let the page through.
              switchOutCurve: const Threshold(0),
              // Filling the box, also when that isn't square.
              layoutBuilder: (now, was) =>
                  Stack(fit: StackFit.expand, children: [...was, ?now]),
              child: p == null || p.isEmpty
                  ? const SizedBox.shrink()
                  : imageFor(p),
            ),
          ],
        ),
      ),
    );
  }
}
