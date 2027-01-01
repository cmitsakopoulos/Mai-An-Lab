import 'package:flutter/material.dart';

import 'tokens.dart';

// A lookup that goes over the songs one by one, as it is shown while it
// runs: Fill in missing details, and a drive's Clean up and Check.

/// How far it is: [n] of [of]. The bar glides to where it gets.
class LookProgress extends StatelessWidget {
  const LookProgress(this.n, this.of, {super.key});
  final int n, of;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(3),
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: of <= 0 ? 0 : (n / of).clamp(0, 1).toDouble()),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : Tokens.motionSlow,
      curve: Tokens.curveIn,
      builder: (context, at, _) => LinearProgressIndicator(
        value: at,
        minHeight: 5,
        backgroundColor: context.tones.edge,
        semanticsLabel: 'Songs checked',
      ),
    ),
  );
}

/// A song looked at, and [under] it what was found of it.
class LookSongRow extends StatelessWidget {
  const LookSongRow({
    super.key,
    required this.icon,
    required this.color,
    required this.song,
    required this.under,
  });
  final IconData icon;
  final Color color;

  /// "Title – Artist".
  final String song;
  final Widget under;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : Tokens.motionBase,
            child: Icon(icon, key: ValueKey(icon), size: 18, color: color),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                song,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.tones.text, fontSize: 13.5),
              ),
              const SizedBox(height: 2),
              under,
            ],
          ),
        ),
      ],
    ),
  );
}

/// A place asked about a song, and what it said, as an icon and for a screen
/// reader.
class LookMark extends StatelessWidget {
  const LookMark(
    this.name, {
    super.key,
    required this.icon,
    required this.color,
    required this.says,
    this.strong = false,
  });
  final String name, says;
  final IconData icon;
  final Color color;

  /// It has the song.
  final bool strong;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$name $says',
    excludeSemantics: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : Tokens.motionFast,
          transitionBuilder: (child, t) => ScaleTransition(
            scale: t,
            child: FadeTransition(opacity: t, child: child),
          ),
          child: Icon(icon, key: ValueKey(icon), size: 14, color: color),
        ),
        const SizedBox(width: 3),
        Text(
          name,
          style: TextStyle(
            color: strong ? context.tones.text : context.tones.dim,
            fontSize: 12.5,
          ),
        ),
      ],
    ),
  );
}
