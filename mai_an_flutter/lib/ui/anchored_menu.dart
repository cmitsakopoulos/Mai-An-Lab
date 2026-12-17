import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'dock_material.dart';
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
      reduceMotion: context.reduceMotion,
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
    required this.reduceMotion,
    required this.theme,
    required this.items,
    required this.selected,
    required this.accent,
    required this.barrierLabel,
  });

  final Rect anchor;
  final bool reduceMotion;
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
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : Tokens.motionSlow;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : Tokens.motionFast;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final size = MediaQuery.sizeOf(context);

    final safe = MediaQuery.viewPaddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context);
    final top = safe.top + 8;
    final bottom = size.height - math.max(safe.bottom, keyboard.bottom) - 8;
    final start = safe.left + 8;
    final end = size.width - safe.right - 8;
    final width = math.min(
      end - start,
      math.max(260.0, MediaQuery.textScalerOf(context).scale(14) * 260 / 14),
    );
    final alignRight = anchor.center.dx > size.width / 2;
    final left = (alignRight ? anchor.right - width : anchor.left).clamp(
      start,
      math.max(start, end - width),
    );
    // Grow toward the larger free area. The keyboard may still be leaving
    // when the menu opens, and the Library has more sorts than fit at AX sizes.
    final below = math.max(top, anchor.bottom + 6);
    final above = math.min(bottom, anchor.top - 6);
    final up = above - top > bottom - below;
    final height = math.max(0.0, up ? above - top : bottom - below);
    final n = items.length;
    Widget entry(int i, AnchoredMenuItem<T> item) {
      final row = _MenuRow(
        item: item,
        selected: item.checked ?? item.value == selected,
        accent: accent,
        onTap: () => Navigator.of(context).pop(item.value),
      );
      if (reduceMotion) return row;
      return _StaggeredItem(
        animation: animation.drive(
          CurveTween(
            curve: Interval(
              0.1 + 0.4 * i / n,
              0.6 + 0.4 * i / n,
              curve: Tokens.curveIn,
            ),
          ),
        ),
        child: row,
      );
    }

    Widget menu = GlassSurface(
      key: const ValueKey('anchored-menu-glass'),
      opacity: context.isIPhone
          ? DockMaterial.opacity(
              user: GlassScope.opacityOf(context),
              light: theme.brightness == Brightness.light,
              highContrast: MediaQuery.highContrastOf(context),
              reduceTransparency: false,
            )
          : GlassScope.opacityOf(context).clamp(.82, 1.0),
      radius: 18,
      padding: const EdgeInsets.all(6),
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: MaterialLocalizations.of(context).popupMenuLabel,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [for (final (i, item) in items.indexed) entry(i, item)],
          ),
        ),
      ),
    );
    if (!reduceMotion) {
      menu = FadeTransition(
        opacity: animation.drive(CurveTween(curve: Curves.easeOut)),
        child: ScaleTransition(
          alignment: Alignment(alignRight ? 1 : -1, up ? 1 : -1),
          scale: animation
              .drive(CurveTween(curve: Curves.easeOutBack))
              .drive(Tween(begin: .85, end: 1.0)),
          child: menu,
        ),
      );
    }
    return Theme(
      data: theme,
      child: Stack(
        children: [
          Positioned(
            left: left.toDouble(),
            top: up ? null : below,
            bottom: up ? size.height - above : null,
            width: width,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: height),
              child: menu,
            ),
          ),
        ],
      ),
    );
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
    final tint = selected ? accent.withValues(alpha: .12) : Colors.transparent;
    final bg = Color.alphaBlend(tint, context.tones.surface);
    final ink = DockMaterial.legible(
      accent,
      bg,
      min: 4.5,
      ink: context.tones.text,
    );
    final row = Semantics(
      button: true,
      selected: item.checked == null ? selected : null,
      checked: item.checked,
      inMutuallyExclusiveGroup: item.checked == null,
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.radiusControl),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: tint,
            borderRadius: BorderRadius.circular(Tokens.radiusControl),
          ),
          child: Row(
            children: [
              if (item.leading case final l?) ...[l, const SizedBox(width: 12)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      style: TextStyle(
                        color: selected
                            ? ink
                            : item.dimmed
                            ? context.tones.dimOnTint
                            : context.tones.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (item.subtitle case final s?) ...[
                      const SizedBox(height: 2),
                      Text(
                        s,
                        style: TextStyle(
                          color: DockMaterial.legible(
                            context.tones.dimOnTint,
                            bg,
                            min: 4.5,
                            ink: context.tones.text,
                          ),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (selected)
                Icon(Icons.check_rounded, color: ink, size: 18)
              else
                const SizedBox(width: 18),
            ],
          ),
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
