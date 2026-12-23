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

/// One line of timed lyrics. The current one stands at full size with a soft
/// glow; the others shrink and fade with their distance from it.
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
    required this.accent,
    required this.onTap,
    this.last = false,
  });

  final LyricLine line;
  final int index;
  final ValueListenable<LyricMoment> moment;
  final Color accent;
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
    final tones = context.tones;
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
                    : _words(context, tones.text, now),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _words(BuildContext context, Color text, bool now) {
    final words = widget.line.words;
    // On a light page a glow only reads as a smudge.
    final glow = context.tones.isLight ? 0.0 : .3;
    List<Shadow>? shine(double t) => t * glow <= 0
        ? null
        : [
            Shadow(
              blurRadius: 22,
              color: widget.accent.withValues(alpha: glow * t),
            ),
          ];
    TextStyle style(double lit) => TextStyle(
      fontSize: LyricLineView.fontSize,
      height: 1.22,
      fontWeight: FontWeight.w800,
      color: text,
      shadows: shine(lit),
    );
    // Only the current line, and the one just left, redraw their text.
    return TweenAnimationBuilder<double>(
      tween: Tween(end: now ? 1 : 0),
      duration: _look.move,
      builder: (context, lit, _) {
        if (words.isEmpty || !now) {
          return Text(widget.line.text, style: style(lit));
        }
        return TweenAnimationBuilder<double>(
          tween: Tween(end: _look.word.toDouble()),
          duration: _look.move == Duration.zero
              ? Duration.zero
              : Tokens.motionFast,
          builder: (context, sung, _) {
            final line = widget.line.text;
            return Text.rich(
              TextSpan(
                style: style(0),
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
                        shadows: shine(lit * (sung - i).clamp(0.0, 1.0)),
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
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
