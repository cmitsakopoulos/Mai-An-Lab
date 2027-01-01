import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;

import '../ui/expandable_tile.dart' show ExpandChevron;
import '../ui/format_card.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'keep_sections.dart' show diskLabel;
import 'settings_kit.dart';

// The rows of a drive (5.3), this phone's and those of the computer: the
// same ones, in the same words, as on the computer's own page.

String songsWord(int n) => '${countWord(n)} song${n == 1 ? '' : 's'}';

String filesWord(int n) => '${countWord(n)} file${n == 1 ? '' : 's'}';

String countWord(int n) =>
    '$n'.replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

/// "61 / 931 GB".
String roomWord(int used, int total) {
  final t = diskLabel(total), u = diskLabel(used), unit = t.split(' ').last;
  return '${u.endsWith(' $unit') ? u.substring(0, u.length - unit.length - 1) : u} / $t';
}

/// "Mostly FLAC", "Opus", "FLAC and MP3".
String? kindsWord(Map<String, int> types) {
  if (types.isEmpty) return null;
  String name(String t) => t == 'OPUS' ? 'Opus' : t;
  final all = types.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final sum = all.fold(0, (n, e) => n + e.value), first = name(all.first.key);
  return all.length == 1
      ? first
      : all.first.value / sum > .6
      ? 'Mostly $first'
      : '$first and ${name(all[1].key)}';
}

/// A drive: what it is and how full, and under it, once tapped, its controls.
class DriveTile extends StatefulWidget {
  const DriveTile({
    super.key,
    required this.icon,
    required this.title,
    required this.line,
    required this.children,
    this.right,
    this.away = false,
    this.open = false,
    this.onOpen,
  });
  final IconData icon;
  final String title, line;

  /// How full it is, "61 / 931 GB".
  final String? right;
  final bool away;

  /// Whether it starts open: the only drive there is.
  final bool open;
  final VoidCallback? onOpen;
  final List<Widget> children;

  @override
  State<DriveTile> createState() => _DriveTileState();
}

class _DriveTileState extends State<DriveTile> {
  late bool _open = widget.open;

  @override
  Widget build(BuildContext context) {
    final w = widget, accent = Theme.of(context).colorScheme.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: SettingsTile(
            leading: SettingsIcon(
              w.icon,
              color: w.away ? context.warning : null,
            ),
            title: w.title,
            subtitle: w.line,
            titleColor: context.tones.text,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (w.away || w.right != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width * .3,
                    ),
                    child: Text(
                      w.away ? 'Not connected' : w.right!,
                      textAlign: TextAlign.end,
                      style: SettingsStyle.subtitle(context).copyWith(
                        color: w.away ? context.warning : null,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                const SizedBox(width: 4),
                ExpandChevron(expanded: _open, accent: accent, size: 20),
              ],
            ),
            onTap: () {
              setState(() => _open = !_open);
              if (_open) w.onOpen?.call();
            },
          ),
        ),
        Reveal(
          child: !_open
              ? null
              : SettingsUnder(indent: SettingsStyle.hPad, children: w.children),
        ),
      ],
    );
  }
}

/// A row that says its value, and opens to change it.
class ValueTile extends StatefulWidget {
  const ValueTile({
    super.key,
    required this.title,
    this.value,
    this.info,
    required this.child,
  });
  final String title;
  final String? value, info;
  final Widget child;

  @override
  State<ValueTile> createState() => _ValueTileState();
}

class _ValueTileState extends State<ValueTile> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final w = widget, accent = Theme.of(context).colorScheme.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: SettingsTile(
            title: w.title,
            info: w.info,
            titleColor: context.tones.text,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (w.value case final v?)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width * .36,
                    ),
                    child: Text(
                      v,
                      textAlign: TextAlign.end,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: context.tones.dim, fontSize: 14),
                    ),
                  ),
                const SizedBox(width: 4),
                ExpandChevron(expanded: _open, accent: accent, size: 20),
              ],
            ),
            onTap: () => setState(() => _open = !_open),
          ),
        ),
        Reveal(
          child: !_open
              ? null
              : Padding(
                  padding: const EdgeInsets.fromLTRB(
                    SettingsStyle.hPad,
                    0,
                    SettingsStyle.hPad,
                    Tokens.s12,
                  ),
                  child: w.child,
                ),
        ),
      ],
    );
  }
}

/// A row that folds open to rows of its own.
class FoldTile extends StatefulWidget {
  const FoldTile({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  State<FoldTile> createState() => _FoldTileState();
}

class _FoldTileState extends State<FoldTile> {
  bool _open = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        button: true,
        expanded: _open,
        child: SettingsTile(
          title: widget.title,
          trailing: ExpandChevron(
            expanded: _open,
            accent: Theme.of(context).colorScheme.primary,
            size: 20,
          ),
          onTap: () => setState(() => _open = !_open),
        ),
      ),
      Reveal(
        child: !_open
            ? null
            : SettingsUnder(
                indent: SettingsStyle.hPad,
                children: widget.children,
              ),
      ),
    ],
  );
}

/// What copies come to in one quality. [passed]: songs an Immutable drive
/// doesn't take.
typedef CopySize = ({int songs, int have, int passed, int bytes, int? free});

/// The room copies would take, and the button that starts: nothing is copied
/// before.
class CopyPlan extends StatefulWidget {
  const CopyPlan({
    super.key,
    required this.size,
    required this.label,
    required this.onGo,
    this.as,
    this.more = false,
  });
  final Future<CopySize?> Function() size;
  final String label;
  final Future<void> Function() onGo;

  /// The quality they are copied in, where no row by it says so.
  final String? as;

  /// The copies add to those there, for a mirror that is not whole.
  final bool more;

  @override
  State<CopyPlan> createState() => _CopyPlanState();
}

class _CopyPlanState extends State<CopyPlan> {
  CopySize? _size;
  bool _failed = false, _going = false;

  @override
  void initState() {
    super.initState();
    unawaited(_look());
  }

  Future<void> _look() async {
    CopySize? s;
    try {
      s = await widget.size();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _size = s;
      _failed = s == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final w = widget, s = _size;
    final full = s?.free != null && s!.bytes > s.free!;
    // A mirror starts also when all is there: new songs come from then on.
    final none = s != null && s.songs == 0 && w.as != null;
    final title = _failed
        ? 'Couldn’t count the songs'
        : s == null
        ? 'Counting…'
        : s.songs == 0
        ? 'All of them are here already'
        : '${w.more || s.have > 0 ? '${countWord(s.songs)} more' : songsWord(s.songs)}, '
              '${diskLabel(s.bytes)}${w.as == null ? '' : ' as ${w.as}'}';
    final line = [
      if (full) 'Only ${diskLabel(s.free!)} is free. Pick a smaller quality.',
      if (s != null && s.passed > 0)
        '${songsWord(s.passed)} with no lossless file stay out',
    ].join(' ');
    return SettingsTile(
      title: title,
      subtitle: line.isEmpty ? null : line,
      trailing: FilledButton(
        onPressed: _going || s == null || full || none
            ? null
            : () async {
                setState(() => _going = true);
                await w.onGo();
                if (mounted) setState(() => _going = false);
              },
        child: Text(w.label),
      ),
    );
  }
}

/// Asks [title], and whether to [go] on.
Future<bool> sure(
  BuildContext context,
  String title,
  String text,
  String go,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(go),
          ),
        ],
      ),
    ) ??
    false;

/// One of several, each with what it comes to.
class PickRow extends StatelessWidget {
  const PickRow({
    super.key,
    required this.on,
    required this.title,
    this.line,
    required this.onTap,
  });
  final bool on;
  final String title;
  final String? line;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = context.palette.accent;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: on,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.s12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: on ? accent : context.tones.borderSubtle,
                      width: on ? 6 : 2,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: SettingsStyle.title(context)),
                      if (line case final l?)
                        Text(l, style: SettingsStyle.subtitle(context)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A quality, the room the copies would take in it, and the button that
/// starts: nothing is copied before.
class CopyCard extends StatefulWidget {
  const CopyCard({
    super.key,
    required this.format,
    required this.offers,
    required this.usual,
    required this.size,
    required this.label,
    required this.onGo,
    this.onCancel,
    this.once = false,
    this.car = false,
  });
  final FormatProfile format, usual;
  final List<FormatProfile> offers;
  final Future<CopySize?> Function(FormatProfile f) size;
  final String label;
  final Future<void> Function(FormatProfile f) onGo;
  final VoidCallback? onCancel;

  /// Nothing to start when all the songs are there.
  final bool once;

  /// Whether the drive may be for a car: what plays there is said.
  final bool car;

  @override
  State<CopyCard> createState() => _CopyCardState();
}

class _CopyCardState extends State<CopyCard> {
  late FormatProfile _f = widget.format;
  CopySize? _size;
  bool _failed = false, _going = false;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_look());
  }

  Future<void> _look() async {
    final n = ++_asked;
    CopySize? s;
    try {
      s = await widget.size(_f);
    } catch (_) {}
    if (!mounted || n != _asked) return;
    setState(() {
      _size = s;
      _failed = s == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final w = widget, s = _size, small = SettingsStyle.subtitle(context);
    final full = s?.free != null && s!.bytes > s.free!;
    return Padding(
      padding: const EdgeInsets.only(top: Tokens.s8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.tones.surface,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Padding(
          padding: const EdgeInsets.all(Tokens.s12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FormatCard(
                value: _f,
                offers: w.offers,
                usual: w.usual,
                onPick: (f) {
                  setState(() {
                    _f = f!;
                    _size = null;
                    _failed = false;
                  });
                  unawaited(_look());
                },
              ),
              const SizedBox(height: 8),
              Text(
                _failed
                    ? "Couldn't count the songs."
                    : s == null
                    ? 'Counting…'
                    : s.songs == 0
                    ? 'All of them are here already.'
                    : full
                    ? '${songsWord(s.songs)} take about ${diskLabel(s.bytes)}, '
                          'and only ${diskLabel(s.free!)} is free. Choose a '
                          'smaller quality.'
                    : '${s.have > 0 ? '${countWord(s.songs)} more '
                                    'song${s.songs == 1 ? '' : 's'}' : songsWord(s.songs)}, '
                          'about ${diskLabel(s.bytes)}.'
                          '${s.free == null ? '' : ' ${diskLabel(s.free!)} is free.'}',
                style: small.copyWith(color: full ? context.danger : null),
              ),
              if (w.car && _f.wire.startsWith('opus')) ...[
                const SizedBox(height: 4),
                Text(
                  'For a car or an older player, pick MP3: it plays nearly '
                  'everywhere.',
                  style: small,
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed:
                        _going ||
                            (s == null && (!_failed || w.once)) ||
                            full ||
                            (w.once && s!.songs == 0)
                        ? null
                        : () async {
                            setState(() => _going = true);
                            await w.onGo(_f);
                            if (mounted) setState(() => _going = false);
                          },
                    child: Text(w.label),
                  ),
                  if (w.onCancel case final f?)
                    TextButton(onPressed: f, child: const Text('Cancel')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What is kept, or isn't: a playlist here, or a place for one.
class KeepSwitch extends StatelessWidget {
  const KeepSwitch({
    super.key,
    required this.name,
    required this.line,
    required this.on,
    required this.onChanged,
  });
  final String name, line;
  final bool on;

  /// Null: it is as it is, and [line] says why.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(Tokens.s12),
    onTap: onChanged == null ? null : () => onChanged!(!on),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: SettingsStyle.title(context)),
                Text(line, style: SettingsStyle.subtitle(context)),
              ],
            ),
          ),
          AppSwitch(value: on, onChanged: onChanged),
        ],
      ),
    ),
  );
}
