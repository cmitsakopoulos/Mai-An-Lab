import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../ui/dock_material.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../player_controller.dart';
import 'art_hero.dart';
import 'artwork.dart';
import 'now_playing.dart';
import 'player_controls.dart';
import 'player_transport.dart';
import 'swipe_song.dart';

/// The floating pill above the tab bar: what plays, play/pause and Next. A tap
/// or a pull up opens the player; a swipe changes the song, going back too.
/// Hidden until something has played; dimmed when playback stopped.
class MiniPlayer extends StatefulWidget {
  const MiniPlayer({super.key, required this.player, this.grouped = false});

  final PlayerController player;

  /// True when inside [AppShell]'s bottom [BackdropGroup].
  final bool grouped;

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  PlayerController get player => widget.player;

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
    final pill = ListenableBuilder(
      listenable: Listenable.merge([
        player,
        ?player.computer,
        ?player.autoplay,
      ]),
      builder: (context, _) {
        final transport = PlayerTransport(player);
        if (transport.remote == null &&
            (!player.hasEverPlayed || player.nowPlaying == null)) {
          return const SizedBox.shrink();
        }
        return _pill(context, transport);
      },
    );
    return ValueListenableBuilder(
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
  }

  Widget _pill(BuildContext context, PlayerTransport transport) {
    final tones = context.tones;
    final contrast = MediaQuery.highContrastOf(context);
    final primary = Theme.of(context).colorScheme.primary;
    final accent = DockMaterial.legible(
      primary,
      tones.surface,
      min: contrast ? 4.5 : 3,
    );
    final hPad = Tokens.dockPad(context);
    final title = transport.title ?? 'Unknown';
    final artist = transport.artist ?? '';
    return AnimatedOpacity(
      duration: Tokens.motionBase,
      curve: Tokens.curveIn,
      opacity: transport.remote == null && player.stopped ? 0.55 : 1,
      child: GlassSurface(
        radius: _radius,
        grouped: widget.grouped,
        borderColor: DockMaterial.edge(
          light: tones.isLight,
          highContrast: contrast,
        ),
        margin: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
        child: Stack(
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: _open,
              // It gives a little, then the player opens.
              onVerticalDragUpdate: (d) => _pullBy(d.primaryDelta ?? 0),
              onVerticalDragEnd: (d) => _letGo(d.primaryVelocity ?? 0),
              onVerticalDragCancel: () => _letGo(0),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      // One stop that names the song and opens the player.
                      button: true,
                      excludeSemantics: true,
                      label: artist.isEmpty ? title : '$title, $artist',
                      onTapHint: 'Open the player',
                      onTap: _open,
                      customSemanticsActions: {
                        const CustomSemanticsAction(label: 'Previous song'):
                            transport.previous,
                      },
                      // The song slides under the pill's edge and buttons.
                      child: ClipRect(
                        child: SwipeSong(
                          onNext: transport.next,
                          onPrevious: transport.previous,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(10, 9, 0, 13),
                            child: Row(
                              children: [
                                _art(transport, primary),
                                const SizedBox(width: 11),
                                Expanded(child: _names(context, title, artist)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: PlayPauseIcon(
                      playing: transport.playing,
                      size: 30,
                      color: accent,
                    ),
                    tooltip: transport.playing ? 'Pause' : 'Play',
                    onPressed: transport.toggle,
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next_rounded),
                    color: tones.text.withValues(alpha: contrast ? 1 : .82),
                    iconSize: 26,
                    tooltip: 'Next',
                    onPressed: transport.next,
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            // Just inside the edge, clear of the round corners.
            Positioned(
              left: _radius - 6,
              right: _radius - 6,
              bottom: 5,
              child: ExcludeSemantics(
                child: RepaintBoundary(
                  child: ValueListenableBuilder(
                    valueListenable: player.position,
                    builder: (context, _, _) {
                      final d = transport.duration.inMilliseconds;
                      final at = transport.position.inMilliseconds;
                      return LinearProgressIndicator(
                        value: d > 0 ? (at / d).clamp(0.0, 1.0) : 0,
                        minHeight: 2,
                        borderRadius: BorderRadius.circular(1),
                        color: accent,
                        backgroundColor: tones.text.withValues(alpha: .1),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const _radius = 20.0;

  /// The cover, with a ring in the accent while Auto-Play is on.
  Widget _art(PlayerTransport transport, Color primary) => ArtHero(
    path: transport.art,
    radius: ArtHero.miniRadius,
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Tokens.radiusThumb),
        border: player.autoplay?.enabled ?? false
            ? Border.all(color: primary, width: 1.5)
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
  );

  Widget _names(BuildContext context, String title, String artist) {
    final tones = context.tones;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: tones.text,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (artist.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: MediaQuery.highContrastOf(context)
                  ? tones.text
                  : tones.dim,
              fontSize: 12,
            ),
          ),
        ],
      ],
    );
  }
}
