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
      color: Colors.white.withValues(alpha: 0.06),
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

/// The menu behind Now playing's quality and plays-on buttons (5.0 D2.7),
/// built on the long-press menu's sheet and rows. The entry chosen runs
/// after the sheet has closed; the one ticked does nothing.
Future<void> showChoiceMenu(
  BuildContext context, {
  required String title,
  required List<ChoiceEntry> entries,
  String? note,
}) async {
  final picked = await showFrostedSheet<VoidCallback>(
    context: context,
    backgroundColor: context.tones.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      final accent = Theme.of(sheet).colorScheme.primary;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text(
                  title,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (entries.isEmpty)
                Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Nothing to choose from',
                    style: TextStyle(color: context.tones.dim),
                  ),
                ),
              for (final e in entries)
                MenuRow(
                  icon: e.icon,
                  title: e.title,
                  subtitle: [?e.detail, ?e.why].join('\n'),
                  iconColor: e.enabled || e.chosen ? accent : context.tones.dim,
                  trailing: e.chosen
                      ? Icon(Icons.check_rounded, color: accent)
                      : null,
                  onTap: e.chosen
                      ? () => Navigator.pop(sheet)
                      : e.enabled
                      ? () => Navigator.pop(sheet, e.onChoose)
                      : null,
                ),
              if (note != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Text(
                    note,
                    style: TextStyle(color: context.tones.dim, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
  picked?.call();
}
