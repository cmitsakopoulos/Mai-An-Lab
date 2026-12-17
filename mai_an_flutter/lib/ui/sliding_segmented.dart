import 'package:flutter/material.dart';

import 'dock_material.dart';
import 'frost.dart';
import 'tokens.dart';

class Segment<T> {
  const Segment({
    required this.value,
    required this.label,
    this.icon,
    this.color,
    this.badge = 0,
  });

  final T value;
  final String label;
  final IconData? icon;

  /// A count on the icon (unread chats on Together); none at 0.
  final int badge;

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

  @override
  Widget build(BuildContext context) {
    final n = segments.length;
    final index = segments.indexWhere((s) => s.value == selected);
    final shown = index >= 0 && n > 0;
    final pillColor = shown ? segments[index].color ?? accent : accent;
    final iphone = context.isIPhone;
    final scaled = MediaQuery.textScalerOf(context).scale(fontSize);
    // Target area excludes the padding and outline of the capsule.
    final cellHeight = iphone
        ? (scaled * 1.5 + 8).clamp(44.0, double.infinity)
        : height - 6;
    final content = SizedBox(
      height: cellHeight,
      child: Stack(
        children: [
          AnimatedAlign(
            duration: context.reduceMotion ? Duration.zero : Tokens.motionBase,
            curve: Tokens.curveIn,
            alignment: Alignment(
              n < 2 || !shown ? -1 : -1 + 2 * index / (n - 1),
              0,
            ),
            child: FractionallySizedBox(
              widthFactor: n == 0 ? 1 : 1 / n,
              heightFactor: 1,
              child: AnimatedOpacity(
                duration: context.reduceMotion
                    ? Duration.zero
                    : Tokens.motionFast,
                opacity: shown ? 1 : 0,
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: pillColor),
                  duration: context.reduceMotion
                      ? Duration.zero
                      : Tokens.motionBase,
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
          Row(
            children: [
              for (final s in segments)
                Expanded(
                  child: _Cell(
                    label: s.label,
                    icon: !iconOnly && iphone && scaled > 16 ? null : s.icon,
                    badge: s.badge,
                    active: s.value == selected,
                    color: s.color ?? accent,
                    fontSize: fontSize,
                    iconSize: iconSize,
                    hPad: iphone && scaled > 16 ? 2 : hPad,
                    iconOnly: iconOnly,
                    inactive: inactiveInk,
                    onTap: () => onSelect(s.value),
                  ),
                ),
            ],
          ),
        ],
      ),
    );

    if (frosted) {
      return GlassSurface(
        radius: Tokens.radiusPill,
        padding: const EdgeInsets.all(3),
        grouped: grouped,
        borderColor: edgeColor,
        child: content,
      );
    }
    return Container(
      height: height,
      padding: const EdgeInsets.all(3),
      decoration: cardDecoration(
        radius: Tokens.radiusPill,
        color: context.tones.surface,
      ),
      child: content,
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
  final Color? inactive;

  @override
  Widget build(BuildContext context) {
    final dim =
        inactive ??
        (context.isIPhone ? context.tones.dimOnTint : context.tones.dim);
    final activeInk = context.isIPhone
        ? DockMaterial.legible(
            color,
            Color.alphaBlend(
              color.withValues(alpha: .22),
              context.tones.surface,
            ),
            min: iconOnly ? 3 : 4.5,
            ink: context.tones.text,
          )
        : color;
    // A label without an icon normally takes the category colour. On dark
    // glass a saturated blue can disappear into its own selected fill.
    final useText =
        icon != null ||
        (!context.tones.isLight && color.computeLuminance() < .35);
    final child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: iconOnly ? 2 : hPad),
        child: Center(
          child: iconOnly && icon != null
              ? TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: active ? activeInk : dim),
                  duration: context.reduceMotion
                      ? Duration.zero
                      : Tokens.motionBase,
                  builder: (_, c, _) => Badge(
                    isLabelVisible: badge > 0,
                    label: Text(badge > 99 ? '99+' : '$badge'),
                    child: Icon(icon, size: iconSize, color: c),
                  ),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      TweenAnimationBuilder<Color?>(
                        tween: ColorTween(end: active ? activeInk : dim),
                        duration: context.reduceMotion
                            ? Duration.zero
                            : Tokens.motionBase,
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
                        duration: context.reduceMotion
                            ? Duration.zero
                            : Tokens.motionBase,
                        style: TextStyle(
                          fontSize: fontSize,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: active
                              ? (useText ? context.tones.text : activeInk)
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
                    if (icon == null && badge > 0) ...[
                      const SizedBox(width: 4),
                      Badge(
                        isLabelVisible: true,
                        label: Text(badge > 99 ? '99+' : '$badge'),
                      ),
                    ],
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
      inMutuallyExclusiveGroup: true,
      child: Tooltip(message: label, excludeFromSemantics: true, child: child),
    );
  }
}
