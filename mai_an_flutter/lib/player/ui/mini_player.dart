import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../ui/dock_material.dart';
import '../../ui/frost.dart';
import '../../ui/reveal.dart';
import '../../ui/tokens.dart';
import '../player_controller.dart';
import 'art_hero.dart';
import 'artwork.dart';
import 'now_playing.dart';
import 'outline_progress.dart';
import 'stream_says.dart';
import 'player_transport.dart';
import 'queue_lever.dart';

/// The floating pill above the tab bar: the cover filling its left end, what
/// plays, and play/pause. Its outline is the progress of the song. A tap or a
/// pull up opens the player; holding play/pause goes through the queue
/// ([QueueLever]).
/// Hidden until something has played; dimmed when playback stopped.
class MiniPlayer extends StatefulWidget {
  const MiniPlayer({
    super.key,
    required this.player,
    this.grouped = false,
    this.arrives = false,
  });

  final PlayerController player;

  /// True when inside [AppShell]'s bottom [BackdropGroup].
  final bool grouped;

  /// True when it comes to a page already on screen: it then rises from the
  /// tab bar with the song it has, as it does for the first song ever.
  final bool arrives;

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
  static const _rises = Duration(milliseconds: 280);

  late final _lever = QueueLever(player);
  late final _says = StreamSays(player);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _says.active = ModalRoute.isCurrentOf(context) ?? true;
  }

  /// The pill without its margins, for the player to grow out of.
  final _glass = GlobalKey();
  final _coverTag = Object();

  @override
  void dispose() {
    _pull.dispose();
    _lever.dispose();
    _says.dispose();
    super.dispose();
  }

  void _open() {
    _pull.value = 0;
    NowPlaying.open(
      context,
      player,
      pill: () => _glass.currentContext?.findRenderObject() as RenderBox?,
      coverTag: _coverTag,
    );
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
        final empty =
            transport.remote?.now == null &&
            (!player.hasEverPlayed || player.nowPlaying == null);
        return Reveal(
          arrives: widget.arrives,
          duration: _rises,
          child: empty ? null : _pill(context, transport),
        );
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
          key: _glass,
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
                        const CustomSemanticsAction(label: 'Next song'):
                            transport.next,
                        const CustomSemanticsAction(label: 'Previous song'):
                            transport.previous,
                      },
                      // Names coming in slide under the pill's edge and button.
                      child: ClipRect(
                        child: ListenableBuilder(
                          listenable: Listenable.merge([_lever, _says]),
                          builder: (context, _) =>
                              _song(context, transport, accent),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  LeverButton(
                    lever: _lever,
                    transport: transport,
                    accent: accent,
                    color: tones.text.withValues(alpha: contrast ? 1 : .82),
                  ),
                ],
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: ListenableBuilder(
                    listenable: transport.ticks,
                    builder: (context, _) {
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

  /// The cover and the names: of the song that plays, or of the one a held
  /// play/pause button has got to.
  Widget _song(BuildContext context, PlayerTransport transport, Color accent) {
    final by = _lever.by, to = _lever.song;
    final String title, artist;
    if (by == 0) {
      title = transport.title ?? 'Unknown';
      artist = _lever.leaving
          ? 'Let go to stay on this song'
          : _lever.held
          ? 'Slide to go through the queue'
          : _says.value.words ?? transport.artist ?? '';
    } else {
      final far = '${by.abs()} ${by > 0 ? 'ahead' : 'back'}';
      title = to?.title ?? (by > 0 ? 'Next song' : 'Previous song');
      artist = to == null
          ? (player.continuesAtEnd ? 'Auto-Play picks it' : far)
          : to.artist.isEmpty
          ? far
          : '$far · ${to.artist}';
    }
    return Stack(
      children: [
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: _cover,
          child: _art(
            by == 0
                ? transport.art
                : to == null
                ? null
                : player.backend.artFor(to.src),
          ),
        ),
        // The names decide the height, which grows with large text; the cover
        // fills what there is.
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _cover),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(_cover + 12, 8, 0, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              heightFactor: 1,
              child: _Arriving(
                by: by,
                child: _names(context, title, artist, accent),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The pill itself cuts its corners.
  Widget _art(String? path) => ArtHero(
    path: path,
    tag: _coverTag,
    radius: 0,
    child: Artwork(
      path: path,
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

/// The names of the next song in the queue come in from the side it is on.
class _Arriving extends StatefulWidget {
  const _Arriving({required this.by, required this.child});

  final int by;
  final Widget child;

  @override
  State<_Arriving> createState() => _ArrivingState();
}

class _ArrivingState extends State<_Arriving>
    with SingleTickerProviderStateMixin {
  late final _in = AnimationController(
    vsync: this,
    duration: Tokens.motionFast,
    value: 1,
  );
  double _way = 1;

  @override
  void didUpdateWidget(_Arriving old) {
    super.didUpdateWidget(old);
    // Letting go leaves the names where they are.
    if (widget.by == old.by || widget.by == 0) return;
    if (MediaQuery.disableAnimationsOf(context)) return;
    _way = widget.by > old.by ? 1 : -1;
    _in.forward(from: 0);
  }

  @override
  void dispose() {
    _in.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _in,
    child: widget.child,
    builder: (context, child) {
      final left = 1 - Tokens.curveIn.transform(_in.value);
      return Transform.translate(
        offset: Offset(18 * _way * left, 0),
        child: child,
      );
    },
  );
}
