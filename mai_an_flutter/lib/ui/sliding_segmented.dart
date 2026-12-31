import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'frost.dart';
import 'tokens.dart';

class Segment<T> {
  const Segment({
    required this.value,
    required this.label,
    this.icon,
    this.color,
    this.badge = 0,
    this.onMenu,
  });

  final T value;
  final String label;
  final IconData? icon;

  /// A count on the icon (unread chats on Together); none at 0.
  final int badge;

  /// Opens the segment's own choices, given the segment's context to grow
  /// from: held, or tapped while it is the selected one. Null: it has none.
  final ValueChanged<BuildContext>? onMenu;

  /// Null: the control's [SlidingSegmented.accent].
  final Color? color;
}

/// One capsule, equal-width segments, and a single pill that slides (and
/// recolours) to the selected one. Shared by the Library view bar, the
/// Search mode bar, and the floating bottom tab bar.
class SlidingSegmented<T> extends StatelessWidget {
  const SlidingSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onSelect,
    required this.accent,
    this.height = 40,
    this.fontSize = 11,
    this.hPad = 4,
    this.iconSize = 15,
    this.iconOnly = false,
    this.frosted = true,
    this.grouped = false,
    this.edgeColor,
    this.inactiveInk,
  });

  final List<Segment<T>> segments;
  final T selected;
  final ValueChanged<T> onSelect;
  final Color accent;
  final double height, fontSize, hPad, iconSize;
  final bool iconOnly;
  final bool frosted;
  final bool grouped;

  /// The capsule's outer edge (null: the glass edge), e.g. with Increase
  /// Contrast.
  final Color? edgeColor;

  /// The unselected labels and icons (null: the theme's dim).
  final Color? inactiveInk;

  /// The least height a finger needs on an iPhone (Apple's guideline).
  static const _iosTouch = 44.0;

  @override
  Widget build(BuildContext context) {
    // On an iPhone the segments take taps over the whole capsule and, when
    // it is a slim one, a little above and below it. It looks the same.
    final tall = Theme.of(context).platform == TargetPlatform.iOS;
    final n = segments.length;
    final index = segments.indexWhere((s) => s.value == selected);
    final shown = index >= 0 && n > 0;
    final pillColor = shown ? segments[index].color ?? accent : accent;
    final cells = Row(
      children: [
        for (final s in segments)
          Expanded(
            child: _Cell(
              label: s.label,
              icon: s.icon,
              badge: s.badge,
              active: s.value == selected,
              color: s.color ?? accent,
              fontSize: fontSize,
              iconSize: iconSize,
              hPad: hPad,
              iconOnly: iconOnly,
              inactive: inactiveInk,
              onTap: () => onSelect(s.value),
              onMenu: s.onMenu,
            ),
          ),
      ],
    );
    final content = SizedBox(
      height: height - 6,
      child: Stack(
        children: [
          AnimatedAlign(
            duration: Tokens.motionBase,
            curve: Tokens.curveIn,
            alignment: Alignment(
              n < 2 || !shown ? -1 : -1 + 2 * index / (n - 1),
              0,
            ),
            child: FractionallySizedBox(
              widthFactor: n == 0 ? 1 : 1 / n,
              heightFactor: 1,
              child: AnimatedOpacity(
                duration: Tokens.motionFast,
                opacity: shown ? 1 : 0,
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: pillColor),
                  duration: Tokens.motionBase,
                  builder: (context, c, _) => DecoratedBox(
                    decoration: BoxDecoration(
                      color: c!.withValues(alpha: 0.22),
                      border: Border.all(
                        color: context.tones.tintEdge(c),
                        width: Tokens.edgeWidth,
                      ),
                      borderRadius: BorderRadius.circular(
                        Tokens.radiusPill - 3,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!tall) cells,
        ],
      ),
    );

    final Widget capsule;
    if (frosted) {
      capsule = GlassSurface(
        radius: Tokens.radiusPill,
        padding: const EdgeInsets.all(3),
        grouped: grouped,
        borderColor: edgeColor,
        child: content,
      );
    } else {
      capsule = Container(
        height: height,
        padding: const EdgeInsets.all(3),
        decoration: cardDecoration(
          radius: Tokens.radiusPill,
          color: context.tones.surface,
          border: context.tones.edge,
        ),
        child: content,
      );
    }
    if (!tall) return capsule;
    return Stack(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            vertical: math.max(0, (_iosTouch - height) / 2),
          ),
          child: capsule,
        ),
        Positioned.fill(left: 3, right: 3, child: cells),
      ],
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({
    required this.label,
    required this.icon,
    this.badge = 0,
    required this.active,
    required this.color,
    required this.fontSize,
    required this.iconSize,
    required this.hPad,
    required this.iconOnly,
    required this.onTap,
    this.onMenu,
    this.inactive,
  });

  final String label;
  final IconData? icon;
  final int badge;
  final bool active;
  final Color color;
  final double fontSize, iconSize, hPad;
  final bool iconOnly;
  final VoidCallback onTap;
  final ValueChanged<BuildContext>? onMenu;
  final Color? inactive;

  @override
  Widget build(BuildContext context) {
    final dim = inactive ?? context.tones.dim;
    // A label without an icon normally takes the category colour. On dark
    // glass a saturated blue can disappear into its own selected fill.
    final useText =
        icon != null ||
        (!context.tones.isLight && color.computeLuminance() < .35);
    final child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: active && onMenu != null ? () => onMenu!(context) : onTap,
      onLongPress: onMenu == null ? null : () => onMenu!(context),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: iconOnly ? 2 : hPad),
        child: Center(
          child: iconOnly && icon != null
              ? TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: active ? color : dim),
                  duration: Tokens.motionBase,
                  builder: (_, c, _) => AnimatedSwitcher(
                    // Another icon takes its place: the old one shrinks away
                    // as the new one grows.
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : Tokens.motionSlow,
                    switchInCurve: Tokens.curveIn,
                    switchOutCurve: Tokens.curveIn.flipped,
                    transitionBuilder: (child, a) => FadeTransition(
                      opacity: a,
                      child: ScaleTransition(scale: a, child: child),
                    ),
                    child: Icon(
                      icon,
                      key: ValueKey(icon),
                      size: iconSize,
                      color: c,
                    ),
                  ),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      TweenAnimationBuilder<Color?>(
                        tween: ColorTween(end: active ? color : dim),
                        duration: Tokens.motionBase,
                        builder: (_, c, _) => Badge(
                          isLabelVisible: badge > 0,
                          label: Text(badge > 99 ? '99+' : '$badge'),
                          child: Icon(icon, size: iconSize, color: c),
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: AnimatedDefaultTextStyle(
                        duration: Tokens.motionBase,
                        style: TextStyle(
                          fontSize: fontSize,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: active
                              ? (useText ? context.tones.text : color)
                              : dim,
                        ),
                        child: Text(
                          label,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.fade,
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );

    if (!iconOnly) {
      return Semantics(
        selected: active,
        button: true,
        inMutuallyExclusiveGroup: true,
        child: child,
      );
    }
    return Semantics(
      label: label,
      selected: active,
      button: true,
      onLongPressHint: onMenu == null ? null : 'Choose what is listed',
      child: Tooltip(
        message: label,
        // Held, it opens its choices instead.
        triggerMode: onMenu == null ? null : TooltipTriggerMode.manual,
        child: child,
      ),
    );
  }
}
