import 'package:flutter/material.dart';

import 'slide_track.dart';
import 'sliding_segmented.dart';
import 'tokens.dart';

class SlideOption<T> {
  const SlideOption(
    this.value,
    this.label, {
    this.says,
    this.icon,
    this.marked = false,
    this.corner,
  });

  final T value;
  final String label;

  /// What a screen reader says for it. Null: [label].
  final String? says;
  final IconData? icon;

  /// A dot under it: the household's default.
  final bool marked;

  /// At its top right: the devices that have this one.
  final Widget? corner;
}

/// One value out of a few (5.3): the tab bars' capsule and pill, on a page
/// or card. Each choice is as wide as its words ask; what doesn't fit in big
/// type goes on a second line.
class SlideChoice<T> extends StatelessWidget {
  const SlideChoice({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.height = 40,
  });

  /// One that no option has: nothing is chosen.
  final T value;
  final List<SlideOption<T>> options;

  /// Null: it can't be changed now.
  final ValueChanged<T>? onChanged;

  /// A single line of it, edge to edge.
  final double height;

  static const _style = TextStyle(fontSize: 13, fontWeight: FontWeight.w600);
  static const _inset = 3.0, _pad = 8.0, _icon = 16.0, _iconGap = 5.0;

  @override
  Widget build(BuildContext context) {
    final tones = context.tones, accent = Theme.of(context).colorScheme.primary;
    final change = onChanged, scaler = MediaQuery.textScalerOf(context);
    final text = TextPainter(
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    );
    var tallest = 0.0;
    final widths = [
      for (final o in options)
        () {
          text
            ..text = TextSpan(
              text: o.label,
              style: DefaultTextStyle.of(context).style.merge(_style),
            )
            ..layout();
          if (text.height > tallest) tallest = text.height;
          return text.width.ceilToDouble() +
              2 * _pad +
              (o.icon == null ? 0 : _icon + _iconGap);
        }(),
    ];
    text.dispose();
    final line = height - 2 * _inset, needs = tallest + 12;

    final track = SlideTrack(
      count: options.length,
      index: options.indexWhere((o) => o.value == value),
      widths: widths,
      lineHeight: needs > line ? needs : line,
      onSelect: change == null ? null : (i) => change(options[i].value),
      pill: (_, held) => SlidePill(color: accent, held: held),
      cell: (i, lit) {
        final o = options[i], ink = lit ? tones.text : tones.dim;
        final tap = change == null ? null : () => change(o.value);
        return Semantics(
          button: true,
          inMutuallyExclusiveGroup: true,
          enabled: change != null,
          selected: lit,
          label: '${o.says ?? o.label}${o.marked ? ', the default' : ''}',
          excludeSemantics: true,
          onTap: tap,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: tap,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (o.icon case final icon?) ...[
                      Icon(icon, size: _icon, color: lit ? accent : ink),
                      const SizedBox(width: _iconGap),
                    ],
                    Flexible(
                      child: AnimatedDefaultTextStyle(
                        duration: Tokens.motionFast,
                        style: DefaultTextStyle.of(
                          context,
                        ).style.merge(_style).copyWith(color: ink),
                        child: Text(
                          o.label,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.fade,
                        ),
                      ),
                    ),
                  ],
                ),
                if (o.corner case final c?)
                  Positioned(top: 0, right: 0, child: c),
                if (o.marked)
                  Positioned(
                    bottom: 3,
                    child: Container(
                      width: 4,
                      height: 4,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
      frame: (pill, cells) => Container(
        padding: const EdgeInsets.all(_inset),
        decoration: BoxDecoration(
          color: tones.text.withValues(alpha: .07),
          borderRadius: BorderRadius.circular(Tokens.radiusPill),
        ),
        child: Stack(
          children: [
            Positioned.fill(child: pill),
            cells,
          ],
        ),
      ),
    );
    return AnimatedOpacity(
      duration: Tokens.motionFast,
      opacity: change == null ? .4 : 1,
      child: track,
    );
  }
}
