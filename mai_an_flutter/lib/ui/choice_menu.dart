import 'package:flutter/material.dart';

import 'frost.dart';
import 'tokens.dart';

/// One row of a sheet menu: the long-press menu's row, shared with the
/// quality and plays-on menus (5.0 D2.7). A null [onTap] greys it.
class MenuRow extends StatelessWidget {
  const MenuRow({
    super.key,
    required this.icon,
    required this.title,
    this.onTap,
    this.subtitle,
    this.iconColor,
    this.titleColor,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final VoidCallback? onTap;
  final String? subtitle;
  final Color? iconColor, titleColor;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return ListTile(
      leading: Icon(icon, color: iconColor ?? accent),
      title: Text(title, style: TextStyle(color: titleColor)),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: TextStyle(color: context.tones.dim, fontSize: 12),
            ),
      trailing: trailing,
      enabled: onTap != null,
      onTap: onTap,
    );
  }
}

/// A media summary at the top of a long-press sheet.
class MediaMenuCard extends StatelessWidget {
  const MediaMenuCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: context.tones.text.withValues(alpha: 0.06),
      border: Border.all(color: context.tones.edge),
      borderRadius: BorderRadius.circular(Tokens.radiusCard),
    ),
    child: child,
  );
}

/// An entry of [showChoiceMenu]: a [title], a [detail] line ("112 MB ·
/// Studio Mac · streams"), a tick when [chosen], and greyed with [why]
/// when it can't be chosen.
class ChoiceEntry {
  const ChoiceEntry({
    required this.title,
    this.detail,
    this.icon = Icons.circle_outlined,
    this.chosen = false,
    this.why,
    this.onChoose,
  });

  final String title;
  final String? detail;
  final IconData icon;
  final bool chosen;
  final String? why;
  final VoidCallback? onChoose;

  bool get enabled => why == null && onChoose != null;
}

/// What a menu is about, at its top: "Playing now", the song's quality,
/// and where it comes from.
typedef ChoiceHead = ({String over, String title, String? detail});

/// The menu behind Now playing's quality and plays-on buttons (5.0 D2.7),
/// built on the long-press menu's sheet and rows. The entry chosen runs
/// after the sheet has closed; the one ticked does nothing. [head] and the
/// [lead] rows, with [leadNote] under them, come first (5.3: the streaming
/// quality above the copies, which then sit under [title], and are left out
/// when there are none to choose from). [liveText] is asked again whenever
/// [live] changes, and takes the place of the head's detail while it has
/// something to say; without a head it is a line under [title].
Future<void> showChoiceMenu(
  BuildContext context, {
  required String title,
  required List<ChoiceEntry> entries,
  String? note,
  ChoiceHead? head,
  List<ChoiceEntry> lead = const [],
  String? leadNote,
  Listenable? live,
  String? Function()? liveText,
}) async {
  final picked = await showFrostedSheet<VoidCallback>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      final accent = Theme.of(sheet).colorScheme.primary;
      Widget heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
        child: Text(
          text,
          style: TextStyle(
            color: sheet.tones.text,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      Widget small(String text, {bool flush = false}) => Padding(
        padding: flush
            ? EdgeInsets.zero
            : const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: Text(
          text,
          style: TextStyle(color: sheet.tones.dim, fontSize: 12),
        ),
      );
      Widget now(Widget Function(String? text) line) => live == null
          ? line(null)
          : ListenableBuilder(
              listenable: live,
              builder: (_, _) => AnimatedSize(
                duration: Tokens.motionBase,
                curve: Tokens.curveIn,
                alignment: Alignment.topLeft,
                child: line(liveText?.call()),
              ),
            );
      Widget row(ChoiceEntry e) => Semantics(
        selected: e.chosen,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Material(
            // The one in use stands out before anything is read.
            color: e.chosen
                ? accent.withValues(alpha: .12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(Tokens.radiusCard),
            clipBehavior: Clip.antiAlias,
            child: MenuRow(
              icon: e.icon,
              title: e.title,
              subtitle: e.detail == null && e.why == null
                  ? null
                  : [?e.detail, ?e.why].join('\n'),
              iconColor: e.enabled || e.chosen ? accent : sheet.tones.dim,
              trailing: e.chosen
                  ? Icon(Icons.check_rounded, color: accent)
                  : null,
              onTap: e.chosen
                  ? () => Navigator.pop(sheet)
                  : e.enabled
                  ? () => Navigator.pop(sheet, e.onChoose)
                  : null,
            ),
          ),
        ),
      );
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (head != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      small(head.over, flush: true),
                      Text(
                        head.title,
                        style: TextStyle(
                          color: sheet.tones.text,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      now(
                        (text) => (text ?? head.detail) == null
                            ? const SizedBox.shrink()
                            : small(text ?? head.detail!, flush: true),
                      ),
                    ],
                  ),
                ),
              if (lead.isNotEmpty) ...[
                for (final e in lead) row(e),
                if (leadNote != null) small(leadNote),
              ],
              if (entries.isNotEmpty || (lead.isEmpty && head == null)) ...[
                if (lead.isNotEmpty) const SizedBox(height: 18),
                heading(title),
                if (head == null)
                  now(
                    (text) => text == null
                        ? const SizedBox(width: double.infinity)
                        : Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: small(text, flush: true),
                          ),
                  ),
              ],
              if (entries.isEmpty && lead.isEmpty && head == null)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Nothing to choose from',
                    style: TextStyle(color: sheet.tones.dim),
                  ),
                ),
              for (final e in entries) row(e),
              if (note != null && entries.isNotEmpty) small(note),
            ],
          ),
        ),
      );
    },
  );
  picked?.call();
}
