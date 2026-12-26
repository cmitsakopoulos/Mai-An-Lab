import 'package:flutter/material.dart';

import 'tokens.dart';

/// A page opened over the shell, on an iPhone on its side: clear of the
/// notch or island and the round corners, which take about 60 pt on each
/// side. The shell does this for its own pages. Upright, and on Android,
/// nothing changes.
class IPhoneSides extends StatelessWidget {
  const IPhoneSides({super.key, this.color, required this.child});

  /// What shows beside the page; the app's background unless given.
  final Color? color;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.iOS
      ? ColoredBox(
          color: color ?? context.tones.bg,
          child: SafeArea(top: false, bottom: false, child: child),
        )
      : child;
}
