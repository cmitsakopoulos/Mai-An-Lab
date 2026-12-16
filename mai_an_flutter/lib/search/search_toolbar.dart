import 'package:flutter/material.dart';

import '../downloads/download_dock.dart';
import '../downloads/download_queue.dart';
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

/// The source chip stays above the search field.
class SearchToolbar extends StatelessWidget {
  const SearchToolbar({
    super.key,
    required this.ctrl,
    this.downloads,
    this.onSnack,
  });

  final SearchTabController ctrl;
  final DownloadQueue? downloads;
  final ValueChanged<String>? onSnack;

  @override
  Widget build(BuildContext context) {
    final source = Align(
      alignment: Alignment.centerLeft,
      child: SourcePickerChip(ctrl: ctrl),
    );
    final queue = downloads;
    if (!context.isIPhone || queue == null) return source;
    // Unlike the activity pill, this remains after the last job stops.
    final status = DownloadSummary.of(queue);
    final compact =
        MediaQuery.textScalerOf(context).scale(14) > 18 ||
        MediaQuery.sizeOf(context).width < 350;
    final icon = Badge(
      isLabelVisible: status.needsAttention || status.active > 0,
      backgroundColor: status.needsAttention
          ? context.warning
          : context.success,
      child: const Icon(Icons.download_rounded, size: 21),
    );
    void open() {
      FocusScope.of(context).unfocus();
      showDownloadSheet(context, queue, onSnack ?? (_) {});
    }

    return Row(
      children: [
        Expanded(child: source),
        const SizedBox(width: 8),
        Semantics(
          button: true,
          label: 'Downloads',
          value: status.label,
          onTap: open,
          excludeSemantics: true,
          child: compact
              ? IconButton(
                  tooltip: 'Downloads',
                  onPressed: open,
                  icon: icon,
                  style: HeaderAction.style,
                )
              : TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: context.tones.text,
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: icon,
                  onPressed: open,
                  label: const Text('Downloads'),
                ),
        ),
      ],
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
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
              child: SizedBox(
                height: context.isIPhone
                    ? MediaQuery.textScalerOf(
                            context,
                          ).scale(14).clamp(32.0, double.infinity) +
                          12
                    : 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _SourceDot(color: c, size: 8),
                    const SizedBox(width: 8),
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
                      duration: duration,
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

class SearchSortAction extends StatelessWidget {
  const SearchSortAction({super.key, required this.ctrl});

  final SearchTabController ctrl;

  @override
  Widget build(BuildContext context) => Builder(
    // The menu grows out of the button, so it needs the button's context.
    builder: (anchor) => HeaderAction(
      icon: Icons.sort_rounded,
      tooltip: 'Sort',
      onPressed: () async {
        final picked = await showAnchoredMenu<SearchSort>(
          anchor,
          selected: ctrl.refine.sort,
          items: [
            for (final sort in ctrl.sortOptions)
              AnchoredMenuItem(value: sort, label: sort.label),
          ],
        );
        if (picked != null) ctrl.setSort(picked);
      },
    ),
  );
}

class SearchFilterAction extends StatelessWidget {
  const SearchFilterAction({super.key, required this.ctrl});

  final SearchTabController ctrl;

  @override
  Widget build(BuildContext context) {
    final count = ctrl.refine.filterCount;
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
                      style: TextStyle(
                        color: context.tones.text,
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
