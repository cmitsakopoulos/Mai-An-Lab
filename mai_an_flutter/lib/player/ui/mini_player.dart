import 'package:flutter/material.dart';

import '../../ui/dock_material.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../player_controller.dart';
import 'art_tint.dart';
import 'art_hero.dart';
import 'artwork.dart';
import 'now_playing.dart';
import 'player_transport.dart';

/// ui/player/mini_player.py: the floating frosted glass pill above the bottom
/// tab bar. Hidden until something has played; dimmed when playback stopped.
class MiniPlayer extends StatefulWidget {
  const MiniPlayer({
    super.key,
    required this.player,
    this.grouped = false,
    this.dock = false,
    this.onHold,
    this.onRelease,
  });

  final PlayerController player;

  /// True when inside [AppShell]'s bottom [BackdropGroup].
  final bool grouped;

  /// The iPhone dock ([MiniPlayerPresence] shows and hides it): never
  /// dimmed (a paused player is only on screen because it was asked for),
  /// glyphs kept legible on its material, Increase Contrast honoured, and
  /// its controls named for VoiceOver.
  final bool dock;

  /// A finger went down on it / came up (the dock keeps it meanwhile).
  final VoidCallback? onHold, onRelease;

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  PlayerController get player => widget.player;
  bool get grouped => widget.grouped;
  bool get dock => widget.dock;
  VoidCallback? get onHold => widget.onHold;
  VoidCallback? get onRelease => widget.onRelease;

  /// How far a finger has pulled it up. The player opens from there: Flutter
  /// takes the finger away from this page as soon as another one is pushed,
  /// so the page itself can't be pulled up from here.
  final _pull = ValueNotifier(0.0);
  static const _opensAt = 32.0;

  @override
  void dispose() {
    _pull.dispose();
    super.dispose();
  }

  void _open() {
    _pull.value = 0;
    NowPlaying.open(context, player);
  }

  void _pullBy(double dy) {
    _pull.value = (_pull.value - dy).clamp(0.0, _opensAt);
    if (_pull.value >= _opensAt) _open();
  }

  void _letGo(double velocity) {
    // A short flick often ends too slowly to count as one.
    if (_pull.value > _opensAt / 2 || (_pull.value > 0 && velocity < -200)) {
      return _open();
    }
    _pull.value = 0;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        player,
        ?player.computer,
        ?player.autoplay,
      ]),
      builder: (context, _) {
        final transport = PlayerTransport(player);
        if (transport.remote == null &&
            (!player.hasEverPlayed ||
                player.nowPlaying == null ||
                (dock && player.queue.isEmpty))) {
          return const SizedBox.shrink();
        }
        final base = Theme.of(context).colorScheme.primary;
        final similar = player.autoplay?.enabled ?? false;
        final hPad = Tokens.dockPad(context);
        final contrast = dock && MediaQuery.highContrastOf(context);
        final secondary = contrast
            ? (context.tones.isLight
                  ? context.tones.text
                  : const Color(0xFFD1D1D6))
            : context.tones.dim;
        final title = transport.title ?? 'Unknown';
        final artist = transport.artist ?? '';
        return ArtTint(
          path: transport.art,
          fallback: base,
          builder: (context, tint) {
            // The artwork's tint can be too dark for a glyph on dark glass.
            final accent = dock || context.tones.isLight
                ? DockMaterial.legible(
                    tint,
                    context.tones.surface,
                    min: contrast ? 4.5 : 3,
                  )
                : tint;
            final pill = AnimatedOpacity(
              duration: Tokens.motionBase,
              curve: Tokens.curveIn,
              opacity: !dock && transport.remote == null && player.stopped
                  ? 0.55
                  : 1,
              child: GlassSurface(
                radius: 20,
                grouped: grouped,
                borderColor: DockMaterial.edge(
                  light: context.tones.isLight,
                  highContrast: contrast,
                ),
                margin: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
                child: Stack(
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => NowPlaying.open(context, player),
                      // It gives a little, then the player opens.
                      onVerticalDragUpdate: (d) {
                        _pullBy(d.primaryDelta ?? 0);
                      },
                      onVerticalDragEnd: (d) => _letGo(d.primaryVelocity ?? 0),
                      onVerticalDragCancel: () => _letGo(0),
                      onHorizontalDragEnd: (d) {
                        final v = d.primaryVelocity ?? 0;
                        if (v < -250) {
                          transport.next();
                        } else if (v > 250) {
                          transport.previous();
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 10, 6, 8),
                        child: Row(
                          children: [
                            ArtHero(
                              path: transport.art,
                              radius: ArtHero.miniRadius,
                              child: DecoratedBox(
                                position: DecorationPosition.foreground,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    Tokens.radiusThumb,
                                  ),
                                  border: similar
                                      ? Border.all(color: base, width: 1.5)
                                      : null,
                                ),
                                child: Artwork(
                                  path: transport.art,
                                  size: 42,
                                  radius: Tokens.radiusThumb,
                                  placeholder: Icons.music_note_rounded,
                                  placeholderSize: 22,
                                  cacheWidth: 128,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Semantics(
                                // VoiceOver: one stop that names the song
                                // and opens the player.
                                button: dock,
                                excludeSemantics: dock,
                                label: dock
                                    ? (artist.isEmpty
                                          ? title
                                          : '$title, $artist')
                                    : null,
                                onTapHint: dock ? 'Open the player' : null,
                                onTap: dock
                                    ? () => NowPlaying.open(context, player)
                                    : null,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: context.tones.text,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: secondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.skip_previous_rounded),
                              color: secondary,
                              iconSize: 22,
                              tooltip: dock ? 'Previous' : null,
                              onPressed: transport.previous,
                            ),
                            IconButton(
                              icon: Icon(
                                transport.playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                              color: accent,
                              iconSize: 28,
                              tooltip: dock
                                  ? (transport.playing ? 'Pause' : 'Play')
                                  : null,
                              onPressed: transport.toggle,
                            ),
                            IconButton(
                              icon: const Icon(Icons.skip_next_rounded),
                              color: secondary,
                              iconSize: 22,
                              tooltip: dock ? 'Next' : null,
                              onPressed: transport.next,
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Accent-colored progress hairline along the top edge so it
                    // stays legible even over dark album art.
                    Positioned(
                      top: 0,
                      left: 16,
                      right: 16,
                      child: ValueListenableBuilder(
                        valueListenable: player.position,
                        builder: (context, _, _) {
                          final pos = transport.position;
                          final d = transport.duration.inMilliseconds;
                          return ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              value: d > 0
                                  ? (pos.inMilliseconds / d).clamp(0.0, 1.0)
                                  : 0,
                              minHeight: 2.5,
                              color: accent,
                              backgroundColor: context.tones.text.withValues(
                                alpha: 0.08,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
            final lifted = ValueListenableBuilder(
              valueListenable: _pull,
              builder: (context, up, child) => AnimatedSlide(
                // Under the finger at once, back down softly.
                duration: up > 0 ? Duration.zero : Tokens.motionBase,
                curve: Tokens.curveIn,
                offset: Offset(0, -up / 140),
                child: child,
              ),
              child: pill,
            );
            if (!dock) return lifted;
            return Listener(
              onPointerDown: (_) => onHold?.call(),
              onPointerUp: (_) => onRelease?.call(),
              onPointerCancel: (_) => onRelease?.call(),
              child: lifted,
            );
          },
        );
      },
    );
  }
}
