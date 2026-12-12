import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../soulseek/soulseek_ui.dart';
import '../downloads/download_dock.dart' show sourceColor;
import '../ui/app_switch.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'search_cards.dart';
import 'search_controller.dart';
import 'search_refine.dart';
import 'search_screen.dart' show thousands;

/// The row above the search bar: the source picker (a compact chip that
/// opens an animated menu), the connection signal, and, once there are
/// results, how many show, the sort and the filters.
class SearchToolbar extends StatelessWidget {
  const SearchToolbar({super.key, required this.ctrl});

  final SearchTabController ctrl;

  @override
  Widget build(BuildContext context) {
    final showRefine =
        ctrl.hasActiveQuery &&
        !ctrl.remotePending &&
        (ctrl.hasRemoteResults || !ctrl.refine.isDefault);
    final counts = ctrl.resultCounts;
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          // The chip may shrink (its name ellipsizes) only after the count.
          Flexible(flex: 4, child: SourcePickerChip(ctrl: ctrl)),
          const SizedBox(width: 8),
          ConnectionSignal(state: ctrl.signal),
          // The count gives way first on a narrow phone.
          Expanded(
            flex: 1,
            child: AnimatedOpacity(
              opacity: showRefine && counts.total > 0 ? 1 : 0,
              duration: Tokens.motionBase,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    counts.shown == counts.total
                        ? thousands(counts.total)
                        : '${thousands(counts.shown)} of '
                              '${thousands(counts.total)}',
                    key: const ValueKey('result-count'),
                    maxLines: 1,
                    style: const TextStyle(
                      color: Tokens.dim,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ),
          AnimatedSwitcher(
            duration: Tokens.motionBase,
            switchInCurve: Tokens.curveIn,
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0.15, 0),
                  end: Offset.zero,
                ).animate(a),
                child: child,
              ),
            ),
            child: showRefine
                ? Row(
                    key: const ValueKey('refine'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SortChip(ctrl: ctrl),
                      const SizedBox(width: 6),
                      FilterButton(ctrl: ctrl),
                    ],
                  )
                : const SizedBox.shrink(key: ValueKey('none')),
          ),
        ],
      ),
    );
  }
}

// ── Source picker ──────────────────────────────────────────────────────────

class SourcePickerChip extends StatefulWidget {
  const SourcePickerChip({super.key, required this.ctrl});

  final SearchTabController ctrl;

  @override
  State<SourcePickerChip> createState() => _SourcePickerChipState();
}

class _SourcePickerChipState extends State<SourcePickerChip> {
  bool _open = false;

  Future<void> _pick() async {
    final ctrl = widget.ctrl;
    setState(() => _open = true);
    final picked = await showAnchoredMenu<String>(
      context,
      selected: ctrl.selectedSource,
      items: [
        for (final src in ctrl.switchSources)
          AnchoredMenuItem(
            value: src,
            label: sourceDisplayName(src),
            subtitle: ctrl.sourceStatus(src).text,
            dimmed: !ctrl.sourceStatus(src).ready,
            leading: _SourceDot(
              color: context.decor(sourceColor(src)),
              size: 10,
            ),
          ),
      ],
    );
    if (!mounted) return;
    setState(() => _open = false);
    if (picked != null) await ctrl.setSource(picked);
    final session = ctrl.soulseek;
    if (mounted &&
        picked == 'soulseek' &&
        session != null &&
        session.isIPhone) {
      await showSoulseekSheet(context, session);
    }
  }

  @override
  Widget build(BuildContext context) {
    final src = widget.ctrl.selectedSource;
    final color = context.decor(sourceColor(src));
    return Semantics(
      button: true,
      label: 'Search source: ${sourceDisplayName(src)}',
      child: Tooltip(
        message: 'Change source',
        child: GestureDetector(
          onTap: _pick,
          // The same frosted glass as the search bar, tinted with the
          // source's colour; it grows and shrinks to fit the name.
          child: TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: color),
            duration: Tokens.motionBase,
            builder: (context, c, child) => GlassSurface(
              key: const ValueKey('source-chip-glass'),
              radius: 999,
              elevated: false,
              tintColor: Color.alphaBlend(
                c!.withValues(alpha: _open ? 0.26 : 0.16),
                Tokens.surface,
              ),
              borderColor: c.withValues(alpha: _open ? 0.65 : 0.4),
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
              child: SizedBox(
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _SourceDot(color: c, size: 8),
                    const SizedBox(width: 8),
                    Flexible(
                      child: AnimatedSize(
                        duration: Tokens.motionBase,
                        curve: Tokens.curveIn,
                        alignment: Alignment.centerLeft,
                        child: AnimatedSwitcher(
                          duration: Tokens.motionBase,
                          layoutBuilder: (current, previous) => Stack(
                            alignment: Alignment.centerLeft,
                            children: [...previous, ?current],
                          ),
                          child: Text(
                            sourceDisplayName(src),
                            key: ValueKey(src),
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: c,
                              fontSize: 14,
                              height: 1.0,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: _open ? 0.5 : 0,
                      duration: Tokens.motionBase,
                      curve: Tokens.curveIn,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: c,
                        size: 18,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SourceDot extends StatelessWidget {
  const _SourceDot({required this.color, required this.size});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

// ── Sort & filter ──────────────────────────────────────────────────────────

class SortChip extends StatelessWidget {
  const SortChip({super.key, required this.ctrl});

  final SearchTabController ctrl;

  Future<void> _pick(BuildContext context) async {
    final picked = await showAnchoredMenu<SearchSort>(
      context,
      selected: ctrl.refine.sort,
      items: [
        for (final s in ctrl.sortOptions)
          AnchoredMenuItem(value: s, label: s.label, subtitle: s.hint),
      ],
    );
    if (picked != null) ctrl.setSort(picked);
  }

  @override
  Widget build(BuildContext context) {
    final sort = ctrl.refine.sort;
    final on = sort != SearchSort.relevance;
    final accent = Theme.of(context).colorScheme.primary;
    return _ToolbarPill(
      tooltip: 'Sort',
      active: on,
      onTap: () => _pick(context),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.swap_vert_rounded,
            size: 16,
            color: on ? accent : Tokens.dim,
          ),
          // Just the icon until a sort is chosen; then its name.
          AnimatedSize(
            duration: Tokens.motionBase,
            curve: Tokens.curveIn,
            child: on
                ? Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Text(
                      sort.label,
                      maxLines: 1,
                      style: TextStyle(
                        color: accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class FilterButton extends StatelessWidget {
  const FilterButton({super.key, required this.ctrl});

  final SearchTabController ctrl;

  @override
  Widget build(BuildContext context) {
    final n = ctrl.refine.filterCount;
    final accent = Theme.of(context).colorScheme.primary;
    return _ToolbarPill(
      tooltip: 'Filter results',
      active: n > 0,
      onTap: () => showRefineSheet(context, ctrl),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.tune_rounded,
            size: 16,
            color: n > 0 ? accent : Tokens.dim,
          ),
          AnimatedSize(
            duration: Tokens.motionBase,
            curve: Tokens.curveIn,
            child: n == 0
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(left: 5),
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 16),
                      height: 16,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '$n',
                        style: const TextStyle(
                          color: Tokens.bg,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _ToolbarPill extends StatelessWidget {
  const _ToolbarPill({
    required this.tooltip,
    required this.active,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final bool active;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Tokens.radiusPill),
          onTap: onTap,
          child: AnimatedContainer(
            duration: Tokens.motionFast,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: active
                  ? accent.withValues(alpha: 0.14)
                  : Tokens.surface2.withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(Tokens.radiusPill),
              border: Border.all(
                color: active ? Tokens.tintEdge(accent) : Tokens.edge,
              ),
            ),
            child: Center(child: child),
          ),
        ),
      ),
    );
  }
}

/// Sort and filters in one sheet. Everything applies as it changes; the
/// page behind updates live.
Future<void> showRefineSheet(BuildContext context, SearchTabController ctrl) =>
    showFrostedSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.8,
          ),
          child: _RefineSheet(ctrl: ctrl),
        ),
      ),
    );

class _RefineSheet extends StatefulWidget {
  const _RefineSheet({required this.ctrl});

  final SearchTabController ctrl;

  @override
  State<_RefineSheet> createState() => _RefineSheetState();
}

class _RefineSheetState extends State<_RefineSheet> {
  late final _text = TextEditingController(text: widget.ctrl.refine.text);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.ctrl,
      builder: (context, _) {
        final ctrl = widget.ctrl;
        final r = ctrl.refine;
        final accent = Theme.of(context).colorScheme.primary;
        final counts = ctrl.resultCounts;
        void set(SearchRefine next) => ctrl.setRefine(next);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Sort & filter · ${ctrl.sourceLabel}',
                      style: const TextStyle(
                        color: Tokens.text,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: r.isDefault
                        ? null
                        : () {
                            _text.clear();
                            set(SearchRefine.none);
                          },
                    child: const Text('Reset'),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                children: [
                  const _SheetLabel('Sort by'),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final s in ctrl.sortOptions)
                        _Choice(
                          label: s.label,
                          selected: r.sort == s,
                          onTap: () => set(r.copyWith(sort: s)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const _SheetLabel('Within these results'),
                  TextField(
                    controller: _text,
                    onChanged: (v) => set(r.copyWith(text: v)),
                    textInputAction: TextInputAction.done,
                    style: const TextStyle(color: Tokens.text, fontSize: 14),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: ctrl.isSoulseek
                          ? 'Artist, album, folder, user…'
                          : 'Artist, album or title…',
                      prefixIcon: const Icon(Icons.filter_list_rounded),
                      suffixIcon: r.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close_rounded, size: 18),
                              tooltip: 'Clear',
                              onPressed: () {
                                _text.clear();
                                set(r.copyWith(text: ''));
                              },
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (ctrl.isSoulseek) ...[
                    _SwitchRow(
                      label: 'Lossless only',
                      hint: 'FLAC, ALAC, WAV, AIFF, APE, WavPack',
                      value: r.losslessOnly,
                      onChanged: (v) => set(r.copyWith(losslessOnly: v)),
                    ),
                    _SwitchRow(
                      label: 'Free upload slot only',
                      hint: 'Peers who can send right away, no queue',
                      value: r.freeSlotOnly,
                      onChanged: (v) => set(r.copyWith(freeSlotOnly: v)),
                    ),
                    const SizedBox(height: 8),
                    const _SheetLabel('Formats'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _Choice(
                          label: 'Any',
                          selected: r.formats.isEmpty,
                          onTap: () => set(r.copyWith(formats: const {})),
                        ),
                        for (final f in SoulseekFormat.values)
                          _Choice(
                            label: f.label,
                            selected: r.formats.contains(f),
                            onTap: () {
                              final next = {...r.formats};
                              if (!next.remove(f)) next.add(f);
                              set(r.copyWith(formats: next));
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const _SheetLabel('Lowest bitrate (lossy files)'),
                    Opacity(
                      opacity: r.losslessOnly ? 0.4 : 1,
                      child: IgnorePointer(
                        ignoring: r.losslessOnly,
                        child: Wrap(
                          spacing: 6,
                          children: [
                            for (final b in SearchRefine.bitrateSteps)
                              _Choice(
                                label: b == 0 ? 'Any' : '$b kbps',
                                selected: r.minBitrate == b,
                                onTap: () => set(r.copyWith(minBitrate: b)),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ] else
                    _SwitchRow(
                      label: 'Hide what I already have',
                      hint: 'Tracks and full albums in your library',
                      value: r.hideOwned,
                      onChanged: (v) => set(r.copyWith(hideOwned: v)),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Tokens.bg,
                  minimumSize: const Size.fromHeight(44),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  counts.total == 0
                      ? 'Done'
                      : 'Show ${thousands(counts.shown)} '
                            'result${counts.shown == 1 ? '' : 's'}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SheetLabel extends StatelessWidget {
  const _SheetLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text.toUpperCase(),
      style: const TextStyle(
        color: Tokens.dim,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.4,
      ),
    ),
  );
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.radiusPill),
        onTap: onTap,
        child: AnimatedContainer(
          duration: Tokens.motionFast,
          curve: Tokens.curveIn,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: 0.18)
                : Tokens.surface2.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(Tokens.radiusPill),
            border: Border.all(
              color: selected ? Tokens.tintEdge(accent) : Tokens.edge,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? accent : Tokens.text,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.label,
    required this.hint,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final String hint;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(10),
    onTap: () => onChanged(!value),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    color: Tokens.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  hint,
                  style: const TextStyle(color: Tokens.dim, fontSize: 12),
                ),
              ],
            ),
          ),
          AppSwitch(value: value, onChanged: onChanged),
        ],
      ),
    ),
  );
}

/// The results are empty only because of the filters.
class FilteredEmptyState extends StatelessWidget {
  const FilteredEmptyState({
    super.key,
    required this.total,
    required this.onClear,
  });

  final int total;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
    child: Column(
      children: [
        const Icon(Icons.filter_alt_off_rounded, color: Tokens.dim, size: 36),
        const SizedBox(height: 8),
        Text(
          'Your filters hide all ${thousands(total)} results',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Tokens.text,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: onClear,
          icon: const Icon(Icons.close_rounded, size: 16),
          label: const Text('Clear filters'),
        ),
      ],
    ),
  );
}

// ── Anchored menu ──────────────────────────────────────────────────────────

class AnchoredMenuItem<T> {
  const AnchoredMenuItem({
    required this.value,
    required this.label,
    this.subtitle,
    this.leading,
    this.dimmed = false,
  });

  final T value;
  final String label;
  final String? subtitle;
  final Widget? leading;

  /// Still selectable, drawn muted (a source that isn't set up).
  final bool dimmed;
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
    required this.items,
    required this.selected,
    required this.accent,
    required this.barrierLabel,
  });

  final Rect anchor;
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
    return Stack(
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
                              selected: item.value == selected,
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
  Widget build(BuildContext context) => InkWell(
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
                      color: selected ? accent : Tokens.text,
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
                      style: const TextStyle(color: Tokens.dim, fontSize: 11),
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
}
