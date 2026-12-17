import 'package:flutter/material.dart';

import '../soulseek/soulseek_ui.dart';
import '../ui/dock_material.dart';
import '../ui/anchored_menu.dart';
import '../ui/app_switch.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import '../ui/page_header.dart';
import 'search_controller.dart';
import 'search_refine.dart';
import 'search_screen.dart' show thousands;

// ── Source picker ──────────────────────────────────────────────────────────

class SourcePickerChip extends StatefulWidget {
  const SourcePickerChip({super.key, required this.ctrl, this.compact = false});

  final SearchTabController ctrl;

  /// Compact mode when embedded inside [GlassSearchBar] (F1).
  final bool compact;

  @override
  State<SourcePickerChip> createState() => _SourcePickerChipState();
}

class _SourcePickerChipState extends State<SourcePickerChip> {
  bool _open = false;

  Future<void> _pick() async {
    final ctrl = widget.ctrl;
    bool computerOnly(String source) =>
        context.isIPhone && (source == 'qobuz' || source == 'deezer');
    setState(() => _open = true);
    final picked = await showAnchoredMenu<String>(
      context,
      selected: ctrl.selectedSource,
      items: [
        for (final src in ctrl.switchSources)
          AnchoredMenuItem(
            value: src,
            label: sourceDisplayName(src),
            subtitle: computerOnly(src)
                ? 'Online search needs a protected computer'
                : ctrl.sourceStatus(src).text,
            dimmed: computerOnly(src) || !ctrl.sourceStatus(src).ready,
            leading: _SourceDot(color: context.source(src), size: 10),
          ),
      ],
    );
    if (!mounted) return;
    setState(() => _open = false);
    final session = ctrl.soulseek;
    if (mounted &&
        picked == 'soulseek' &&
        session != null &&
        session.isIPhone &&
        // A saved route is ready for Search. Choose Soulseek again to
        // manage it, or open setup here if no route has been chosen.
        (session.iphoneMode == null || ctrl.isSoulseek)) {
      await showSoulseekSheet(context, session);
      if (!mounted || session.iphoneMode == null) return;
    }
    if (picked != null) await ctrl.setSource(picked);
  }

  @override
  Widget build(BuildContext context) {
    final src = widget.ctrl.selectedSource;
    final color = context.source(src);
    // On a narrow phone the scrolled header also holds Back to the top.
    // Spend decorative space on the full name at accessibility sizes.
    final tight =
        context.isIPhone &&
        widget.compact &&
        MediaQuery.sizeOf(context).width < 360 &&
        MediaQuery.textScalerOf(context).scale(13) > 16;
    final duration = context.reduceMotion ? Duration.zero : Tokens.motionBase;
    return Semantics(
      button: true,
      expanded: _open,
      onTap: _pick,
      excludeSemantics: true,
      hint: 'Change source',
      label: 'Search source: ${sourceDisplayName(src)}',
      child: Tooltip(
        message: 'Change source',
        child: GestureDetector(
          onTap: _pick,
          // The same frosted glass as the search bar, tinted with the
          // source's colour; it grows and shrinks to fit the name.
          child: TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: color),
            duration: duration,
            builder: (context, c, child) => GlassSurface(
              key: const ValueKey('source-chip-glass'),
              radius: 999,
              elevated: false,
              tintColor: Color.alphaBlend(
                c!.withValues(alpha: _open ? 0.26 : 0.16),
                context.tones.surface,
              ),
              borderColor: c.withValues(alpha: _open ? 0.65 : 0.4),
              padding: tight
                  ? const EdgeInsets.symmetric(horizontal: 5)
                  : widget.compact
                  ? const EdgeInsets.fromLTRB(10, 0, 6, 0)
                  : const EdgeInsets.fromLTRB(14, 0, 10, 0),
              child: SizedBox(
                height: context.isIPhone
                    ? 44
                    : widget.compact
                    ? 34
                    : 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (!tight) ...[
                      _SourceDot(color: c, size: widget.compact ? 7 : 8),
                      SizedBox(width: widget.compact ? 6 : 8),
                    ],
                    Flexible(
                      child: AnimatedSize(
                        duration: duration,
                        curve: Tokens.curveIn,
                        alignment: Alignment.centerLeft,
                        child: AnimatedSwitcher(
                          duration: duration,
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
                              color: context.isIPhone
                                  ? DockMaterial.legible(
                                      c,
                                      Color.alphaBlend(
                                        c.withValues(alpha: _open ? .26 : .16),
                                        context.tones.surface,
                                      ),
                                      min: 4.5,
                                      ink: context.tones.text,
                                    )
                                  : c,
                              fontSize: widget.compact ? 13 : 14,
                              height: 1.0,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (!tight ||
                        MediaQuery.textScalerOf(context).scale(13) < 36) ...[
                      SizedBox(width: widget.compact ? 2 : 4),
                      AnimatedRotation(
                        turns: _open ? 0.5 : 0,
                        duration: duration,
                        curve: Tokens.curveIn,
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: c,
                          size: widget.compact ? 16 : 18,
                        ),
                      ),
                    ],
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

class SearchFilterAction extends StatelessWidget {
  const SearchFilterAction({super.key, required this.ctrl});

  final SearchTabController ctrl;

  @override
  Widget build(BuildContext context) {
    final count = ctrl.refine.filterCount;
    if (context.isIPhone && count > 0) {
      final colors = Theme.of(context).colorScheme;
      return MergeSemantics(
        child: Semantics(
          value: count == 1 ? '1 active filter' : '$count active filters',
          child: IconButton(
            tooltip: 'Filter results',
            style: HeaderAction.style,
            onPressed: () => showRefineSheet(context, ctrl),
            icon: SizedBox.square(
              dimension: 44,
              child: Stack(
                children: [
                  PositionedDirectional(
                    start: 4,
                    bottom: 4,
                    child: Icon(
                      Icons.tune_rounded,
                      size: HeaderAction.iconSize,
                      color: colors.primary,
                    ),
                  ),
                  // One digit (at most seven groups) is part of the icon.
                  // Speak the count on the button and leave labels scalable.
                  PositionedDirectional(
                    end: 0,
                    top: 0,
                    child: ExcludeSemantics(
                      child: Container(
                        width: 18,
                        height: 18,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: colors.primary,
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          '$count',
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(
                            color: colors.onPrimary,
                            fontSize: 12,
                            height: 1,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Badge(
      isLabelVisible: count > 0,
      label: Text('$count'),
      offset: const Offset(-5, 5),
      backgroundColor: Theme.of(context).colorScheme.primary,
      textColor: Theme.of(context).colorScheme.onPrimary,
      child: HeaderAction(
        icon: Icons.tune_rounded,
        tooltip: 'Filter results',
        accent: count > 0,
        onPressed: () => showRefineSheet(context, ctrl),
      ),
    );
  }
}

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
        // At accessibility sizes a pinned title and Reset can fill the
        // sheet on a short iPhone. Scroll them with the options instead.
        final reflow =
            context.isIPhone && MediaQuery.textScalerOf(context).scale(16) > 24;
        final title = Text(
          'Sort & filter · ${ctrl.sourceLabel}',
          style: TextStyle(
            color: context.tones.text,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        );
        final reset = TextButton(
          onPressed: r.isDefault
              ? null
              : () {
                  _text.clear();
                  set(SearchRefine.none);
                },
          child: const Text('Reset'),
        );
        final action = counts.total == 0
            ? 'Done'
            : 'Show ${thousands(counts.shown)} '
                  'result${counts.shown == 1 ? '' : 's'}';
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!reflow)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
                child: Row(
                  children: [
                    Expanded(child: title),
                    reset,
                  ],
                ),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                children: [
                  if (reflow) ...[
                    title,
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: reset,
                    ),
                  ],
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
                    style: TextStyle(color: context.tones.text, fontSize: 14),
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
                  foregroundColor: Theme.of(context).colorScheme.onPrimary,
                  minimumSize: const Size.fromHeight(44),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  reflow ? 'Done' : action,
                  semanticsLabel: reflow ? action : null,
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
      style: TextStyle(
        color: context.tones.dim,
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
      child: Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(Tokens.radiusPill),
          onTap: onTap,
          child: AnimatedContainer(
            constraints: BoxConstraints(minHeight: context.isIPhone ? 44 : 0),
            duration: context.reduceMotion ? Duration.zero : Tokens.motionFast,
            curve: Tokens.curveIn,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: selected
                  ? accent.withValues(alpha: 0.18)
                  : context.tones.surface2.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(Tokens.radiusPill),
              border: Border.all(
                color: selected
                    ? context.tones.tintEdge(accent)
                    : context.tones.edge,
              ),
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: TextStyle(
                  color: selected ? accent : context.tones.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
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
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  hint,
                  style: TextStyle(color: context.tones.dim, fontSize: 12),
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
