import 'package:flutter/material.dart';

import '../../ui/dock_material.dart';
import '../../ui/tokens.dart';
import '../playback_backend.dart';
import '../player_controller.dart';
import 'player_menus.dart';
import 'player_transport.dart';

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
    final accent = controlAccent(context);
    final playing = transport.playing;
    final circle = compact ? 52.0 : 72.0;
    final skip = compact ? 30.0 : 40.0;
    Widget side(IconData icon, String tip, VoidCallback onTap) => IconButton(
      icon: Icon(icon),
      color: context.tones.text,
      iconSize: skip,
      tooltip: tip,
      onPressed: onTap,
    );
    // Half a small phone on its side is narrower than the three buttons.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          side(Icons.skip_previous_rounded, 'Previous', transport.previous),
          SizedBox(width: compact ? 18 : 24),
          Tooltip(
            message: playing ? 'Pause' : 'Play',
            child: Material(
              color: accent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: transport.toggle,
                child: SizedBox.square(
                  dimension: circle,
                  child: Center(
                    child: PlayPauseIcon(
                      playing: playing,
                      size: circle * .54,
                      color: Tokens.onAccent(accent),
                    ),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(width: compact ? 18 : 24),
          side(Icons.skip_next_rounded, 'Next', transport.next),
        ],
      ),
    );
  }
}

/// The seek bar, and under it the times with the quality between them.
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
    final large = MediaQuery.textScalerOf(context).scale(12) > 17;
    final quality = QualityButton(player: p, accent: accent);
    return ValueListenableBuilder(
      valueListenable: p.position,
      builder: (context, _, quality) {
        final dur = transport.duration;
        final has = dur > Duration.zero;
        final pos = _held != null ? dur * _held! : transport.position;
        final time = TextStyle(
          color: context.tones.dim,
          fontSize: 12,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        final times = Row(
          children: [
            Flexible(
              flex: large ? 1 : 0,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(fmtTime(pos), style: time),
              ),
            ),
            if (large)
              const Spacer()
            else
              Expanded(child: Center(child: quality)),
            Flexible(
              flex: large ? 1 : 0,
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
            if (large) quality!,
          ],
        );
      },
      child: quality,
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
    this.marks = const [],
    this.hint,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool lit;

  /// Small signs beside the icon, each with its meaning in words.
  final List<(IconData, String)> marks;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final accent = controlAccent(context);
    final color = lit ? accent : context.tones.text;
    final large = MediaQuery.textScalerOf(context).scale(12) > 17;
    return Expanded(
      child: Semantics(
        button: true,
        selected: lit,
        label: [label, for (final m in marks) m.$2].join(', '),
        hint: hint,
        excludeSemantics: true,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 24, color: color),
                    for (final m in marks)
                      Padding(
                        padding: const EdgeInsets.only(left: 5),
                        child: Icon(m.$1, size: 14, color: accent),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  // A third of the page holds a word only up to about twice
                  // its size; beyond that it would break in the middle.
                  textScaler: MediaQuery.textScalerOf(
                    context,
                  ).clamp(maxScaleFactor: 1.9),
                  maxLines: large ? null : 1,
                  overflow: large ? null : TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: lit ? accent : context.tones.dim,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
