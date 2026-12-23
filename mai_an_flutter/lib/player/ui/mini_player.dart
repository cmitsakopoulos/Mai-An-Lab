import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../ui/dock_material.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../player_controller.dart';
import 'art_hero.dart';
import 'artwork.dart';
import 'now_playing.dart';
import 'outline_progress.dart';
import 'player_controls.dart';
import 'player_transport.dart';
import 'swipe_song.dart';

/// The floating pill above the tab bar: the cover filling its left end, what
/// plays, play/pause and Next. Its outline is the progress of the song. A tap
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
                          // The names decide the height, which grows with
                          // large text; the cover fills what there is.
                          child: Stack(
                            children: [
                              Positioned(
                                left: 0,
                                top: 0,
                                bottom: 0,
                                width: _cover,
                                child: _art(transport),
                              ),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: _cover,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    _cover + 12,
                                    8,
                                    0,
                                    8,
                                  ),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    heightFactor: 1,
                                    child: _names(
                                      context,
                                      title,
                                      artist,
                                      accent,
                                    ),
                                  ),
                                ),
                              ),
                            ],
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
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: ValueListenableBuilder(
                    valueListenable: player.position,
                    builder: (context, _, _) {
                      final d = transport.duration.inMilliseconds;
                      final at = transport.position.inMilliseconds;
                      return OutlineProgress(
                        value: d > 0 ? (at / d).clamp(0.0, 1.0) : 0,
                        color: accent,
                        radius: _radius,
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

  static const _radius = ArtHero.miniRadius;

  /// The cover's width, and the least height of the pill.
  static const _cover = 64.0;

  /// The pill itself cuts its corners.
  Widget _art(PlayerTransport transport) => ArtHero(
    path: transport.art,
    radius: 0,
    child: Artwork(
      path: transport.art,
      size: null,
      radius: 0,
      placeholder: Icons.music_note_rounded,
      placeholderSize: 26,
      cacheWidth: ArtHero.smallDecode,
    ),
  );

  Widget _names(
    BuildContext context,
    String title,
    String artist,
    Color accent,
  ) {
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
          Row(
            children: [
              if (player.autoplay?.enabled ?? false)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(
                    Icons.auto_awesome_rounded,
                    size: 12,
                    color: accent,
                  ),
                ),
              Expanded(
                child: Text(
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
              ),
            ],
          ),
        ],
      ],
    );
  }
}
