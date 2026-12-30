import 'package:flutter/material.dart';

import 'frost.dart';
import 'tokens.dart';

/// The selection surface above the app's dock.
class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.count,
    required this.onExit,
    required this.actions,
    this.detail,
    this.below,
  });

  final int count;
  final VoidCallback onExit;

  /// Beside the count.
  final List<Widget> actions;

  /// What the ticked ones come to, under the count.
  final String? detail;

  /// What can be done with them, in a row of its own ([SelectionAction]s).
  final Widget? below;

  /// How tall the bar is with [below], for the list it lies over.
  static const tall = 118.0;

  @override
  Widget build(BuildContext context) {
    final top = Row(
      children: [
        IconButton(
          icon: const Icon(Icons.close_rounded),
          color: context.tones.dim,
          tooltip: 'Cancel Selection',
          onPressed: onExit,
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Pop(
                of: count,
                child: Text(
                  '$count selected',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.tones.text,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
              if (detail case final d?)
                Text(
                  d,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.tones.dim, fontSize: 11),
                ),
            ],
          ),
        ),
        ...actions,
      ],
    );
    return GlassSurface(
      radius: Tokens.radiusPill,
      margin: EdgeInsets.symmetric(horizontal: Tokens.dockPad(context)),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: below == null
          ? top
          : Column(mainAxisSize: MainAxisSize.min, children: [top, below!]),
    );
  }
}

/// One thing to do with what is ticked: an icon over its name.
class SelectionAction extends StatelessWidget {
  const SelectionAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.color,
    this.tooltip,
  });

  final IconData icon;
  final String label;

  /// Null: nothing ticked that it is for.
  final VoidCallback? onPressed;
  final Color? color;

  /// The whole of what it does, when [label] is short for it.
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final button = TextButton(
      style: TextButton.styleFrom(
        foregroundColor: color ?? Theme.of(context).colorScheme.primary,
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
        ),
      ),
      onPressed: onPressed,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 22),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: const TextStyle(fontSize: 11),
            ),
          ),
        ],
      ),
    );
    return Expanded(
      child: tooltip == null
          ? button
          : Tooltip(message: tooltip, child: button),
    );
  }
}

/// Its child swells a little and settles when [of] changes: a count that went
/// up under the finger.
class Pop extends StatefulWidget {
  const Pop({super.key, required this.of, required this.child});

  final Object of;
  final Widget child;

  @override
  State<Pop> createState() => _PopState();
}

class _PopState extends State<Pop> with SingleTickerProviderStateMixin {
  late final _swell = AnimationController(
    vsync: this,
    duration: Tokens.motionBase,
    value: 1,
  );
  late final _scale = _swell.drive(
    TweenSequence([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.1), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 1.1, end: 1.0), weight: 2),
    ]),
  );

  @override
  void didUpdateWidget(Pop old) {
    super.didUpdateWidget(old);
    if (widget.of == old.of || MediaQuery.disableAnimationsOf(context)) return;
    // A sweep changes it many times a second: one swell at a time.
    if (!_swell.isAnimating) _swell.forward(from: 0);
  }

  @override
  void dispose() {
    _swell.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScaleTransition(
    scale: _scale,
    alignment: Alignment.centerLeft,
    child: widget.child,
  );
}
