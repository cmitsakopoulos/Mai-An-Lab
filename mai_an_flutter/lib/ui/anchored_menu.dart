import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'frost.dart';
import 'tokens.dart';

/// One row of [showAnchoredMenu].
class AnchoredMenuItem<T> {
  const AnchoredMenuItem({
    required this.value,
    required this.label,
    this.subtitle,
    this.leading,
    this.dimmed = false,
    this.checked,
    this.dividerBefore = false,
  });

  final T value;
  final String label;
  final String? subtitle;
  final Widget? leading;

  /// Still selectable, drawn muted (a source that isn't set up).
  final bool dimmed;

  /// A tick of its own, apart from the menu's single choice (an on/off
  /// option under a list of sorts). Null: ticked when it is the selected
  /// value.
  final bool? checked;

  /// A thin line above this row, setting it apart from the rows before.
  final bool dividerBefore;
}

/// A small menu that grows out of the widget at [context] (scale and fade
/// from its corner, items arriving one after another). Returns the picked
/// value, or null when dismissed.
Future<T?> showAnchoredMenu<T>(
  BuildContext context, {
  required List<AnchoredMenuItem<T>> items,
  T? selected,
}) {
  final box = context.findRenderObject()! as RenderBox;
  final overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  final anchor = Rect.fromPoints(
    box.localToGlobal(Offset.zero, ancestor: overlay),
    box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
  );
  return Navigator.of(context).push(
    _AnchoredMenuRoute<T>(
      anchor: anchor,
      theme: Theme.of(context),
      items: items,
      selected: selected,
      accent: Theme.of(context).colorScheme.primary,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

class _AnchoredMenuRoute<T> extends PopupRoute<T> {
  _AnchoredMenuRoute({
    required this.anchor,
    required this.theme,
    required this.items,
    required this.selected,
    required this.accent,
    required this.barrierLabel,
  });

  final Rect anchor;
  final ThemeData theme;
  final List<AnchoredMenuItem<T>> items;
  final T? selected;
  final Color accent;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => const Color(0x33000000);

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => Tokens.motionSlow;

  @override
  Duration get reverseTransitionDuration => Tokens.motionFast;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final size = MediaQuery.sizeOf(context);
    const width = 260.0;
    final alignRight = anchor.center.dx > size.width / 2;
    final left = alignRight
        ? math.max(8.0, anchor.right - width)
        : math.min(anchor.left, size.width - width - 8);
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutBack,
      reverseCurve: Tokens.curveOut,
    );
    final n = items.length;
    final menu = Stack(
      children: [
        Positioned(
          left: left,
          top: anchor.bottom + 6,
          width: width,
          child: FadeTransition(
            opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
            child: ScaleTransition(
              alignment: alignRight ? Alignment.topRight : Alignment.topLeft,
              scale: Tween(begin: 0.85, end: 1.0).animate(curved),
              child: Material(
                color: Colors.transparent,
                // Frosted like the app's other floating chrome.
                child: GlassSurface(
                  key: const ValueKey('anchored-menu-glass'),
                  opacity: GlassScope.opacityOf(context).clamp(.82, 1.0),
                  radius: 18,
                  padding: const EdgeInsets.all(6),
                  // Ink from the rows has to paint above the glass fill.
                  child: Material(
                    type: MaterialType.transparency,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (i, item) in items.indexed)
                          _StaggeredItem(
                            animation: CurvedAnimation(
                              parent: animation,
                              curve: Interval(
                                0.1 + 0.4 * i / math.max(1, n),
                                math.min(1, 0.6 + 0.4 * i / math.max(1, n)),
                                curve: Tokens.curveIn,
                              ),
                            ),
                            child: _MenuRow(
                              item: item,
                              selected: item.checked ?? item.value == selected,
                              accent: accent,
                              onTap: () =>
                                  Navigator.of(context).pop(item.value),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
    // This popup is inserted above the tab's local theme by the Navigator.
    return Theme(data: theme, child: menu);
  }
}

class _StaggeredItem extends StatelessWidget {
  const _StaggeredItem({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: animation,
    child: SlideTransition(
      position: Tween(
        begin: const Offset(0, -0.25),
        end: Offset.zero,
      ).animate(animation),
      child: child,
    ),
  );
}

class _MenuRow<T> extends StatelessWidget {
  const _MenuRow({
    required this.item,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final AnchoredMenuItem<T> item;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final row = InkWell(
      borderRadius: BorderRadius.circular(Tokens.radiusControl),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.12) : null,
          borderRadius: BorderRadius.circular(Tokens.radiusControl),
        ),
        child: Row(
          children: [
            if (item.leading case final l?) ...[l, const SizedBox(width: 12)],
            Expanded(
              child: Opacity(
                opacity: item.dimmed ? 0.55 : 1,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      style: TextStyle(
                        color: selected ? accent : context.tones.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (item.subtitle case final s?) ...[
                      const SizedBox(height: 2),
                      Text(
                        s,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: selected
                              ? context.tones.dimOnTint
                              : context.tones.dim,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            AnimatedOpacity(
              opacity: selected ? 1 : 0,
              duration: Tokens.motionFast,
              child: Icon(Icons.check_rounded, color: accent, size: 18),
            ),
          ],
        ),
      ),
    );
    if (!item.dividerBefore) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(
          height: 13,
          thickness: Tokens.edgeWidth,
          indent: 10,
          endIndent: 10,
          color: context.tones.edge,
        ),
        row,
      ],
    );
  }
}
