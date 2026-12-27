import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show LyricLine;

import '../../ui/tokens.dart';

/// What the lyrics show at one moment of the song.
@immutable
class LyricMoment {
  const LyricMoment({
    this.line = -2,
    this.word = 0,
    this.gap = 0,
    this.move = Duration.zero,
    this.reading = false,
  });

  /// The line being sung; -1 before the first.
  final int line;

  /// How many of its words have started, for files that time them.
  final int word;

  /// How far a gap has got, in [LyricGapDots.steps].
  final int gap;

  /// How long the change of line takes to settle.
  final Duration move;

  /// The listener is scrolling by hand: every line is readable.
  final bool reading;

  @override
  bool operator ==(Object other) =>
      other is LyricMoment &&
      other.line == line &&
      other.word == word &&
      other.gap == gap &&
      other.move == move &&
      other.reading == reading;

  @override
  int get hashCode => Object.hash(line, word, gap, move, reading);
}

/// One line of timed lyrics. The current one stands at full size beside the
/// [LyricMarker]; the others shrink and fade with their distance from it.
///
/// The text is laid out once, at full size, and scaled down: nothing wraps
/// or moves while it animates. A line rebuilds only when its own look
/// changes, so a new line touches a handful of them, not the whole song.
class LyricLineView extends StatefulWidget {
  const LyricLineView({
    super.key,
    required this.line,
    required this.index,
    required this.moment,
    required this.onTap,
    this.last = false,
  });

  final LyricLine line;
  final int index;
  final ValueListenable<LyricMoment> moment;
  final VoidCallback onTap;

  /// Nothing is sung after it: a gap here has no end to count to.
  final bool last;

  /// The size the other lines settle at.
  static const restScale = .86;
  static const fontSize = 26.0;

  @override
  State<LyricLineView> createState() => _LyricLineViewState();
}

/// How one line looks; equal looks don't rebuild.
typedef _Look = ({int away, int word, int gap, Duration move, bool reading});

class _LyricLineViewState extends State<LyricLineView> {
  late _Look _look = _of(widget.moment.value);

  _Look _of(LyricMoment m) {
    final away = (widget.index - m.line).clamp(-3, 3);
    final now = away == 0;
    return (
      away: away,
      word: now ? m.word : 0,
      gap: now ? m.gap : 0,
      move: m.move,
      reading: m.reading,
    );
  }

  void _changed() {
    final next = _of(widget.moment.value);
    // The time a move takes is no change of look by itself.
    if ((
          away: next.away,
          word: next.word,
          gap: next.gap,
          reading: next.reading,
        ) ==
        (
          away: _look.away,
          word: _look.word,
          gap: _look.gap,
          reading: _look.reading,
        )) {
      return;
    }
    setState(() => _look = next);
  }

  @override
  void initState() {
    super.initState();
    widget.moment.addListener(_changed);
  }

  @override
  void didUpdateWidget(LyricLineView old) {
    super.didUpdateWidget(old);
    if (old.moment != widget.moment) {
      old.moment.removeListener(_changed);
      widget.moment.addListener(_changed);
    }
    _look = _of(widget.moment.value);
  }

  @override
  void dispose() {
    widget.moment.removeListener(_changed);
    super.dispose();
  }

  double _strength(BuildContext context) {
    if (_look.away == 0) return 1;
    final least = MediaQuery.highContrastOf(context) || _look.reading
        ? .7
        : 0.0;
    final s = switch (_look.away) {
      1 => .5,
      2 => .38,
      -1 => .36,
      > 0 => .28,
      _ => .24,
    };
    return s < least ? least : s;
  }

  @override
  Widget build(BuildContext context) {
    final now = _look.away == 0;
    final gap = widget.line.text.isEmpty;
    return Semantics(
      selected: now,
      label: gap ? 'Instrumental' : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.radiusControl),
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: now ? 1 : 0),
            duration: _look.move,
            curve: Tokens.curveIn,
            builder: (context, focus, child) => Transform.scale(
              scale: lerpDouble(LyricLineView.restScale, 1, focus),
              alignment: Alignment.centerLeft,
              child: child,
            ),
            child: AnimatedOpacity(
              opacity: _strength(context),
              duration: _look.move,
              curve: Tokens.curveIn,
              child: SizedBox(
                width: double.infinity,
                child: gap
                    ? LyricGapDots(
                        filled: now ? (widget.last ? 0 : _look.gap) : 0,
                        still: _look.move == Duration.zero,
                      )
                    : _words(context.tones.text, now),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _words(Color text, bool now) {
    final line = widget.line.text, words = widget.line.words;
    final style = TextStyle(
      fontSize: LyricLineView.fontSize,
      height: 1.22,
      fontWeight: FontWeight.w800,
      color: text,
    );
    if (words.isEmpty || !now) return Text(line, style: style);
    // Only the current line redraws its text, as its words are sung.
    return TweenAnimationBuilder<double>(
      tween: Tween(end: _look.word.toDouble()),
      duration: _look.move == Duration.zero ? Duration.zero : Tokens.motionFast,
      builder: (context, sung, _) => Text.rich(
        TextSpan(
          style: style,
          children: [
            for (final (i, w) in words.indexed)
              TextSpan(
                text: line.substring(
                  w.at,
                  i + 1 < words.length ? words[i + 1].at : line.length,
                ),
                style: TextStyle(
                  color: text.withValues(
                    alpha: .45 + .55 * (sung - i).clamp(0.0, 1.0),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Three dots that fill up until the next line: how long the singer rests.
class LyricGapDots extends StatelessWidget {
  const LyricGapDots({super.key, required this.filled, required this.still});

  /// Steps done, of [steps].
  final int filled;

  /// Without animation (Reduce Motion).
  final bool still;

  /// Four to a dot: smooth enough to read as time passing, few enough to
  /// draw next to nothing.
  static const steps = 12;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.textScalerOf(context).scale(LyricLineView.fontSize),
    child: Row(
      children: [
        for (var d = 0; d < 3; d++)
          Padding(
            padding: const EdgeInsets.only(right: 9),
            child: AnimatedOpacity(
              duration: still ? Duration.zero : Tokens.motionSlow,
              opacity: .3 + .7 * ((filled - d * 4) / 4).clamp(0.0, 1.0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: context.tones.text,
                  shape: BoxShape.circle,
                ),
                child: const SizedBox.square(dimension: 11),
              ),
            ),
          ),
      ],
    ),
  );
}

/// The half-disc beside the middle of the timed lyrics, where the current
/// line comes to rest. It gives way as a line leaves and swells back as the
/// next one lands, in the same time as the lines themselves; between lines
/// it stands still. While the listener scrolls by hand it draws back to a
/// sliver.
class LyricMarker extends StatefulWidget {
  const LyricMarker({super.key, required this.moment, required this.color});

  final ValueListenable<LyricMoment> moment;
  final Color color;

  static const radius = 10.0;

  /// How wide it is, of its full width, halfway through a change of line.
  static const caught = .6;

  /// And while the listener reads by hand.
  static const aside = .25;

  @override
  State<LyricMarker> createState() => LyricMarkerState();
}

@visibleForTesting
class LyricMarkerState extends State<LyricMarker>
    with SingleTickerProviderStateMixin {
  late final _run = AnimationController(vsync: this, value: 1);
  late LyricMoment _was;
  late Animatable<double> _path;

  /// How much of its width shows.
  double get extent => _path.evaluate(_run);

  static double _rest(LyricMoment m) => m.reading ? LyricMarker.aside : 1;

  void _changed() {
    final was = _was, now = _was = widget.moment.value;
    if (now.reading != was.reading) {
      _go(
        Tween(
          begin: extent,
          end: _rest(now),
        ).chain(CurveTween(curve: Tokens.curveIn)),
        MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : Tokens.motionBase,
      );
    } else if (now.line != was.line && !now.reading) {
      _go(
        TweenSequence([
          TweenSequenceItem(
            tween: Tween(
              begin: extent,
              end: LyricMarker.caught,
            ).chain(CurveTween(curve: Curves.easeOut)),
            weight: 35,
          ),
          TweenSequenceItem(
            tween: Tween(
              begin: LyricMarker.caught,
              end: 1.0,
            ).chain(CurveTween(curve: Tokens.curveIn)),
            weight: 65,
          ),
        ]),
        now.move,
      );
    }
  }

  /// Starts from where it is, also in the middle of another change.
  void _go(Animatable<double> path, Duration time) {
    _path = path;
    if (time == Duration.zero) {
      _run.value = 1;
    } else {
      _run
        ..duration = time
        ..forward(from: 0);
    }
  }

  @override
  void initState() {
    super.initState();
    _was = widget.moment.value;
    _path = ConstantTween(_rest(_was));
    widget.moment.addListener(_changed);
  }

  @override
  void didUpdateWidget(LyricMarker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.moment == widget.moment) return;
    oldWidget.moment.removeListener(_changed);
    widget.moment.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    widget.moment.removeListener(_changed);
    _run.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        size: const Size(LyricMarker.radius, LyricMarker.radius * 2),
        painter: _MarkerPainter(this, widget.color),
      ),
    ),
  );
}

class _MarkerPainter extends CustomPainter {
  _MarkerPainter(this.marker, this.color) : super(repaint: marker._run);

  final LyricMarkerState marker;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // The right half of an oval: the flat side stays where it is.
    final w = size.width * marker.extent;
    canvas.drawArc(
      Rect.fromLTRB(-w, 0, w, size.height),
      -math.pi / 2,
      math.pi,
      true,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_MarkerPainter old) =>
      old.color != color || old.marker != marker;
}
