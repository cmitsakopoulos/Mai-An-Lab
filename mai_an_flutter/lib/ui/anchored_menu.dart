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
    this.enabled = true,
    this.checked,
    this.dividerBefore = false,
  });

  final T value;
  final String label;
  final String? subtitle;
  final Widget? leading;

  /// Still selectable, drawn muted (a source that isn't set up).
  final bool dimmed;

  /// Not to be picked for now: greyed, and a tap does nothing.
  final bool enabled;

  /// A tick of its own, apart from the menu's single choice (an on/off
  /// option under a list of sorts). Null: ticked when it is the selected
  /// value.
  final bool? checked;

  /// A thin line above this row, setting it apart from the rows before.
  final bool dividerBefore;
}

/// A small menu that grows out of the widget at [context] (scale and fade
/// from its corner, items arriving one after another). Returns the picked
/// value, or null when dismissed. It opens upward when there's more room
/// above, and scrolls when it's taller than the room it has.
///
/// [onToggle] makes it a list of on/off items that stays open: each tap
/// flips the item's tick ([AnchoredMenuItem.checked]) and calls it.
/// [alignRight] pins it to the anchor's right edge (null: the side the
/// anchor is on). [width] defaults to 260.
Future<T?> showAnchoredMenu<T>(
  BuildContext context, {
  required List<AnchoredMenuItem<T>> items,
  T? selected,
  void Function(T value, bool on)? onToggle,
  bool? alignRight,
  double width = 260,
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
      themes: InheritedTheme.capture(
        from: context,
        to: Navigator.of(context).context,
      ),
      items: items,
      selected: selected,
      onToggle: onToggle,
      alignRight: alignRight,
      width: width,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

class _AnchoredMenuRoute<T> extends PopupRoute<T> {
  _AnchoredMenuRoute({
    required this.anchor,
    required this.themes,
    required this.items,
    required this.selected,
    required this.barrierLabel,
    this.onToggle,
    this.alignRight,
    this.width = 260,
  });

  final Rect anchor;
  final CapturedThemes themes;
  final List<AnchoredMenuItem<T>> items;
  final T? selected;
  final void Function(T value, bool on)? onToggle;
  final bool? alignRight;
  final double width;

  /// The toggles' ticks while the menu is open ([onToggle]).
  late final Map<int, bool> _on = {
    for (final (i, x) in items.indexed) i: x.checked ?? false,
  };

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
    final pad = MediaQuery.paddingOf(context);
    final width = math.min(this.width, size.width - 16);
    final alignRight = this.alignRight ?? anchor.center.dx > size.width / 2;
    final left = alignRight
        ? math.max(8.0, anchor.right - width)
        : math.min(anchor.left, size.width - width - 8);
    // A rough height, to choose a side: rows are ~38 px, subtitles add
    // ~26, dividers 13, the glass 12.
    final guess = items.fold<double>(
      12,
      (h, x) =>
          h + 38 + (x.subtitle == null ? 0 : 26) + (x.dividerBefore ? 13 : 0),
    );
    final below = size.height - pad.bottom - anchor.bottom - 14;
    final above = anchor.top - pad.top - 14;
    final up = guess > below && above > below;
    final room = math.max(120.0, up ? above : below);
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutBack,
      reverseCurve: Tokens.curveOut,
    );
    final n = items.length;
    final corner = switch ((up, alignRight)) {
      (false, true) => Alignment.topRight,
      (false, false) => Alignment.topLeft,
      (true, true) => Alignment.bottomRight,
      (true, false) => Alignment.bottomLeft,
    };
    final menu = Stack(
      children: [
        Positioned(
          left: left,
          top: up ? null : anchor.bottom + 6,
          bottom: up ? size.height - anchor.top + 6 : null,
          width: width,
          child: FadeTransition(
            opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
            child: ScaleTransition(
              alignment: corner,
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
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: room - 12),
                      child: SingleChildScrollView(
                        child: StatefulBuilder(
                          builder: (context, setLocal) => Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final (i, item) in items.indexed)
                                _StaggeredItem(
                                  animation: CurvedAnimation(
                                    parent: animation,
                                    curve: Interval(
                                      0.1 + 0.4 * i / math.max(1, n),
                                      math.min(
                                        1,
                                        0.6 + 0.4 * i / math.max(1, n),
                                      ),
                                      curve: Tokens.curveIn,
                                    ),
                                  ),
                                  child: _MenuRow(
                                    item: item,
                                    selected: onToggle != null
                                        ? _on[i]!
                                        : item.checked ??
                                              item.value == selected,
                                    onTap: !item.enabled
                                        ? null
                                        : onToggle == null
                                        ? () => Navigator.of(
                                            context,
                                          ).pop(item.value)
                                        : () {
                                            setLocal(() => _on[i] = !_on[i]!);
                                            onToggle!(item.value, _on[i]!);
                                          },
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
            ),
          ),
        ),
      ],
    );
    // This popup is inserted above the tab's local theme by the Navigator.
    return themes.wrap(menu);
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
    required this.onTap,
  });

  final AnchoredMenuItem<T> item;
  final bool selected;

  /// Null: greyed.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    Widget row = InkWell(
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
    if (onTap == null) {
      row = Semantics(enabled: false, child: Opacity(opacity: .38, child: row));
    }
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

/// An icon button that opens [showAnchoredMenu]: a ⋮ and the like. The
/// [items] are asked for as it opens; the pick goes to [onSelected].
class AnchoredMenuButton<T> extends StatefulWidget {
  const AnchoredMenuButton({
    super.key,
    required this.items,
    required this.onSelected,
    required this.tooltip,
    this.icon = const Icon(Icons.more_vert_rounded),
    this.enabled = true,
    this.alignRight,
    this.style,
    this.padding,
    this.constraints,
  });

  final List<AnchoredMenuItem<T>> Function() items;
  final ValueChanged<T> onSelected;
  final String tooltip;
  final Widget icon;
  final bool enabled;

  /// As in [showAnchoredMenu].
  final bool? alignRight;

  /// The button's own look, as in [IconButton].
  final ButtonStyle? style;
  final EdgeInsetsGeometry? padding;
  final BoxConstraints? constraints;

  @override
  State<AnchoredMenuButton<T>> createState() => _AnchoredMenuButtonState<T>();
}

class _AnchoredMenuButtonState<T> extends State<AnchoredMenuButton<T>> {
  Future<void> _open() async {
    final pick = await showAnchoredMenu<T>(
      context,
      items: widget.items(),
      alignRight: widget.alignRight,
    );
    // The row it was on may have gone in the meantime.
    if (pick != null && mounted) widget.onSelected(pick);
  }

  @override
  Widget build(BuildContext context) => IconButton(
    icon: widget.icon,
    color: context.tones.dim,
    tooltip: widget.tooltip,
    style: widget.style,
    padding: widget.padding,
    constraints: widget.constraints,
    onPressed: widget.enabled ? _open : null,
  );
}

/// A themed dropdown in a pill: "[label] ⌄", opening [showAnchoredMenu]
/// with [items]; the pick goes to [onChanged] (5.3 fixes S3).
class DropdownPill<T> extends StatelessWidget {
  const DropdownPill({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<AnchoredMenuItem<T>> items;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final tones = context.tones;
    return Material(
      color: tones.surface2,
      shape: StadiumBorder(
        side: BorderSide(color: tones.edge, width: Tokens.edgeWidth),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onChanged == null
            ? null
            : () async {
                final v = await showAnchoredMenu<T>(
                  context,
                  items: items,
                  selected: value,
                );
                if (v != null) onChanged!(v);
              },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tones.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.expand_more_rounded, size: 18, color: tones.dim),
            ],
          ),
        ),
      ),
    );
  }
}
