import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../ui/dock_material.dart';
import '../../ui/tokens.dart';
import '../playback_backend.dart';
import '../player_controller.dart';
import 'player_transport.dart';
import 'stream_says.dart';

/// The accent as the player's controls use it: the user's colour, moved just
/// enough to stay visible on the page behind it.
Color controlAccent(BuildContext context) => DockMaterial.legible(
  Theme.of(context).colorScheme.primary,
  context.tones.bg,
  min: MediaQuery.highContrastOf(context) ? 4.5 : 3,
);

/// Play and pause as one shape that changes into the other.
class PlayPauseIcon extends StatefulWidget {
  const PlayPauseIcon({
    super.key,
    required this.playing,
    required this.size,
    required this.color,
  });

  final bool playing;
  final double size;
  final Color color;

  @override
  State<PlayPauseIcon> createState() => _PlayPauseIconState();
}

class _PlayPauseIconState extends State<PlayPauseIcon>
    with SingleTickerProviderStateMixin {
  late final _shape = AnimationController(
    vsync: this,
    duration: Tokens.motionBase,
    value: widget.playing ? 1 : 0,
  );
  late final _curved = CurvedAnimation(parent: _shape, curve: Curves.easeInOut);

  @override
  void didUpdateWidget(PlayPauseIcon old) {
    super.didUpdateWidget(old);
    if (old.playing != widget.playing) {
      widget.playing ? _shape.forward() : _shape.reverse();
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    _shape.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedIcon(
    icon: AnimatedIcons.play_pause,
    progress: _curved,
    size: widget.size,
    color: widget.color,
  );
}

/// Play or pause, in its circle.
class PlayButton extends StatelessWidget {
  const PlayButton({super.key, required this.transport, required this.size});

  final PlayerTransport transport;
  final double size;

  @override
  Widget build(BuildContext context) {
    final accent = controlAccent(context);
    final playing = transport.playing;
    return Tooltip(
      message: playing ? 'Pause' : 'Play',
      child: Material(
        color: accent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: transport.toggle,
          child: SizedBox.square(
            dimension: size,
            child: Center(
              child: PlayPauseIcon(
                playing: playing,
                size: size * .54,
                color: Tokens.onAccent(accent),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Widget _skip(
  BuildContext context,
  PlayerTransport transport,
  double size, {
  required bool next,
}) => IconButton(
  icon: Icon(next ? Icons.skip_next_rounded : Icons.skip_previous_rounded),
  color: context.tones.text,
  iconSize: size,
  tooltip: next ? 'Next' : 'Previous',
  onPressed: next ? transport.next : transport.previous,
);

/// Previous, play or pause, next.
class TransportRow extends StatelessWidget {
  const TransportRow({
    super.key,
    required this.transport,
    this.compact = false,
  });

  final PlayerTransport transport;

  /// The smaller one under the queue.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final skip = compact ? 30.0 : 40.0;
    final gap = SizedBox(width: compact ? 18 : 24);
    // Half a small phone on its side is narrower than the three buttons.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _skip(context, transport, skip, next: false),
          gap,
          PlayButton(transport: transport, size: compact ? 52 : 72),
          gap,
          _skip(context, transport, skip, next: true),
        ],
      ),
    );
  }
}

/// Play at the hub and everything else around it on one half circle, an equal
/// angle apart: Previous, the three [places], Next.
class PlayerDial extends StatelessWidget {
  const PlayerDial({
    super.key,
    required this.transport,
    required this.places,
    this.pill,
    this.tight = false,
  });

  final PlayerTransport transport;

  /// From left to right.
  final List<PlayerPlace> places;

  /// Something small at the top right of the middle place.
  final Widget? pill;

  /// Beside the middle place's icon, and how far the circle goes down for
  /// the pill to stand a little higher than it.
  static const _beside = 17.0, _raise = 8.0;

  /// For a short screen.
  final bool tight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final hub = tight ? 66.0 : 76.0;
      final skip = tight ? 36.0 : 40.0;
      final skipBox = skip + 16;
      final r = math.min(tight ? 98.0 : 126.0, (box.maxWidth - skipBox) / 2);
      final step = math.pi / (places.length + 1);
      // As wide as two neighbours are apart.
      final wide = 2 * r * math.sin(step / 2);
      final above = PlayerPlace.iconAt + (pill == null ? 0 : _raise);
      final cx = box.maxWidth / 2, cy = r + above;
      Widget at(double angle, Size size, int order, Widget child) => Positioned(
        left: cx - r * math.cos(angle) - size.width / 2,
        top: cy - r * math.sin(angle) - size.height / 2,
        width: size.width,
        height: size.height,
        child: Semantics(sortKey: OrdinalSortKey(order * 1.0), child: child),
      );
      return Semantics(
        container: true,
        explicitChildNodes: true,
        child: SizedBox(
          height: cy + hub / 2,
          child: Stack(
            children: [
              for (final (i, place) in places.indexed)
                Positioned(
                  left: cx - r * math.cos(step * (i + 1)) - wide / 2,
                  // The icon is on the circle, its name hangs below.
                  top: cy - r * math.sin(step * (i + 1)) - PlayerPlace.iconAt,
                  width: wide,
                  child: Semantics(
                    sortKey: OrdinalSortKey(3.0 + i),
                    child: place,
                  ),
                ),
              at(
                0,
                Size.square(skipBox),
                0,
                _skip(context, transport, skip, next: false),
              ),
              Positioned(
                left: cx - hub / 2,
                top: cy - hub / 2,
                child: Semantics(
                  sortKey: const OrdinalSortKey(1),
                  child: PlayButton(transport: transport, size: hub),
                ),
              ),
              at(
                math.pi,
                Size.square(skipBox),
                2,
                _skip(context, transport, skip, next: true),
              ),
              if (pill case final pill?)
                Positioned(
                  left: cx + _beside,
                  top: 0,
                  right: 0,
                  child: Align(
                    alignment: Alignment.topLeft,
                    heightFactor: 1,
                    child: Semantics(
                      // Right after the place it belongs to.
                      sortKey: OrdinalSortKey(3.5 + places.length ~/ 2),
                      child: pill,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// The seek bar, and under it the times.
class SeekBar extends StatefulWidget {
  const SeekBar({super.key, required this.player, this.held});

  final PlayerController player;

  /// Told the time under the finger while it drags, and null after: the
  /// lyrics go along with it.
  final ValueNotifier<Duration?>? held;

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  /// While dragging, the slider shows the thumb, not the player.
  double? _held;

  late final _says = StreamSays(widget.player);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _says.active = ModalRoute.isCurrentOf(context) ?? true;
  }

  @override
  void dispose() {
    _says.dispose();
    super.dispose();
  }

  void _hold(double v) {
    setState(() => _held = v);
    widget.held?.value = PlayerTransport(widget.player).duration * v;
  }

  void _letGo(double v) {
    final transport = PlayerTransport(widget.player);
    setState(() => _held = null);
    transport.seek(transport.duration * v);
    widget.held?.value = null;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.player;
    final transport = PlayerTransport(p);
    final accent = controlAccent(context);
    return ListenableBuilder(
      listenable: Listenable.merge([transport.ticks, _says]),
      builder: (context, _) {
        final says = _says.value;
        final dur = transport.duration;
        final has = dur > Duration.zero;
        final pos = _held != null ? dur * _held! : transport.position;
        final time = TextStyle(
          color: context.tones.dim,
          fontSize: 12,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        final times = Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(fmtTime(pos), style: time),
              ),
            ),
            // Between the times, so nothing moves when it comes and goes.
            Expanded(
              flex: 6,
              child: StreamLine(says: _says, style: time, accent: accent),
            ),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(fmtTime(dur), style: time),
              ),
            ),
          ],
        );
        return Column(
          children: [
            SizedBox(
              height: 28,
              // Thicker under a finger, with the time above it.
              child: TweenAnimationBuilder(
                tween: Tween(end: _held == null ? 0.0 : 1.0),
                duration: Tokens.motionFast,
                curve: Tokens.curveIn,
                builder: (context, grip, _) => SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: accent,
                    inactiveTrackColor: context.tones.text.withValues(
                      alpha: .16,
                    ),
                    secondaryActiveTrackColor: context.tones.text.withValues(
                      alpha: .3,
                    ),
                    trackHeight: 4 + 4 * grip,
                    showValueIndicator: ShowValueIndicator.onDrag,
                    valueIndicatorShape:
                        const RoundedRectSliderValueIndicatorShape(),
                    valueIndicatorColor: accent,
                    valueIndicatorTextStyle: DefaultTextStyle.of(context).style
                        .copyWith(
                          color: Tokens.onAccent(accent),
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                    thumbShape: RoundSliderThumbShape(
                      enabledThumbRadius: 7 + 2 * grip,
                      elevation: 0,
                      pressedElevation: 0,
                    ),
                    trackShape: const _EdgeToEdgeTrack(),
                  ),
                  child: Slider(
                    value: has
                        ? (pos.inMilliseconds / dur.inMilliseconds).clamp(
                            0.0,
                            1.0,
                          )
                        : 0,
                    // What is here of a streamed song.
                    secondaryTrackValue: has
                        ? says.until?.clamp(0.0, 1.0)
                        : null,
                    label: fmtTime(pos),
                    semanticFormatterCallback: (v) => fmtTime(dur * v),
                    onChangeStart: has ? _hold : null,
                    onChanged: has ? _hold : null,
                    onChangeEnd: has ? _letGo : null,
                  ),
                ),
              ),
            ),
            times,
          ],
        );
      },
    );
  }
}

/// Trouble with a streamed song, or a long wait (5.3), in a few words; on a connection
/// too slow for the original, the way to the smaller copy.
class StreamLine extends StatelessWidget {
  const StreamLine({
    super.key,
    required this.says,
    required this.style,
    required this.accent,
  });

  final StreamSays says;
  final TextStyle style;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final v = says.value;
    final words = v.easier
        ? 'Weak connection · Use ${says.easier.transferLabel}'
        : v.words;
    return AnimatedSwitcher(
      duration: Tokens.motionBase,
      child: words == null
          ? const SizedBox(width: double.infinity)
          : Semantics(
              key: ValueKey(v.easier),
              liveRegion: true,
              button: v.easier,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: v.easier ? says.makeEasier : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    words,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: v.easier
                        ? style.copyWith(
                            color: accent,
                            fontWeight: FontWeight.w600,
                          )
                        : v.trouble
                        ? style.copyWith(color: context.tones.text)
                        : style,
                  ),
                ),
              ),
            ),
    );
  }
}

/// The track from edge to edge, in line with the title and the times.
class _EdgeToEdgeTrack extends RoundedRectSliderTrackShape {
  const _EdgeToEdgeTrack();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final h = sliderTheme.trackHeight ?? 4;
    return Rect.fromLTWH(
      offset.dx,
      offset.dy + (parentBox.size.height - h) / 2,
      parentBox.size.width,
      h,
    );
  }
}

/// The marks for what changes the order of the queue: shown on the player's
/// Queue button, where the switches are.
List<(IconData, String)> queueModes(PlayerController p) => [
  if (p.autoplay?.enabled ?? false)
    (Icons.auto_awesome_rounded, 'Auto-Play on')
  else if (p.shuffle)
    (Icons.shuffle_rounded, 'Shuffle on'),
  if (p.repeat == Repeat.one)
    (Icons.repeat_one_rounded, 'Repeating this song')
  else if (p.repeat == Repeat.all)
    (Icons.repeat_rounded, 'Repeating the queue'),
];

/// One of the three places the player leads to: lyrics, where it plays, the
/// queue. An icon with its name under it.
class PlayerPlace extends StatelessWidget {
  const PlayerPlace({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.lit = false,
    this.busy = false,
    this.marks = const [],
    this.hint,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool lit;

  /// Still on its way there: the icon breathes.
  final bool busy;

  /// Small signs beside the icon, each with its meaning in words.
  final List<(IconData, String)> marks;
  final String? hint;

  /// How far the middle of the icon is from the top.
  static const iconAt = 20.0;

  @override
  Widget build(BuildContext context) {
    final accent = controlAccent(context);
    final color = lit ? accent : context.tones.text;
    final large = MediaQuery.textScalerOf(context).scale(12) > 17;
    final name = Text(
      label,
      // A third of the page holds a word only up to about twice
      // its size; beyond that it would break in the middle.
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.9),
      maxLines: large ? null : 1,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: lit ? accent : context.tones.dim,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    );
    return Semantics(
      button: true,
      selected: lit,
      label: [label, for (final m in marks) m.$2].join(', '),
      hint: hint,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // The marks stand beside the icon without moving it.
              Stack(
                clipBehavior: Clip.none,
                children: [
                  _PlaceIcon(icon, color: color, busy: busy),
                  Positioned(
                    left: 24,
                    top: 5,
                    child: Row(
                      children: [
                        for (final m in marks)
                          Padding(
                            padding: const EdgeInsets.only(left: 5),
                            child: Icon(m.$1, size: 14, color: accent),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              // A word is never cut: it gives a little on one line, or wraps
              // when large.
              if (large)
                name
              else
                FittedBox(fit: BoxFit.scaleDown, child: name),
            ],
          ),
        ),
      ),
    );
  }
}

/// The icon of a [PlayerPlace]: another one takes its place softly, and
/// while [busy] it breathes.
class _PlaceIcon extends StatefulWidget {
  const _PlaceIcon(this.icon, {required this.color, required this.busy});

  final IconData icon;
  final Color color;
  final bool busy;

  @override
  State<_PlaceIcon> createState() => _PlaceIconState();
}

class _PlaceIconState extends State<_PlaceIcon>
    with SingleTickerProviderStateMixin {
  late final _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );
  late final _seen = _breath.drive(
    Tween(begin: 1.0, end: .35).chain(CurveTween(curve: Curves.easeInOut)),
  );

  bool get _still => MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _breathe();
  }

  @override
  void didUpdateWidget(_PlaceIcon old) {
    super.didUpdateWidget(old);
    if (old.busy != widget.busy) _breathe();
  }

  void _breathe() {
    if (widget.busy && !_still) {
      if (!_breath.isAnimating) _breath.repeat(reverse: true);
    } else if (_breath.value > 0 || _breath.isAnimating) {
      _breath.animateBack(0, duration: Tokens.motionFast);
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _seen,
    child: AnimatedSwitcher(
      duration: _still ? Duration.zero : Tokens.motionBase,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: ScaleTransition(
          scale: Tween(begin: .7, end: 1.0).animate(a),
          child: child,
        ),
      ),
      child: Icon(
        widget.icon,
        key: ValueKey(widget.icon),
        size: 24,
        color: widget.color,
      ),
    ),
  );
}
