import 'package:flutter/material.dart';

import 'media_row.dart' show RowLook;
import 'tokens.dart';

/// The chevron that turns a quarter when a Library or Search row opens.
class ExpandChevron extends StatelessWidget {
  const ExpandChevron({
    super.key,
    required this.expanded,
    required this.accent,
  });
  final bool expanded;
  final Color accent;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: expanded ? 0.25 : 0,
    duration: context.reduceMotion ? Duration.zero : Tokens.motionBase,
    curve: Curves.decelerate,
    child: Icon(
      Icons.chevron_right_rounded,
      size: 18,
      color: expanded ? accent : context.tones.dim,
    ),
  );
}

/// A row that opens inline onto its children: icon, title, subtitle,
/// trailing widgets and the turning chevron. The Library's artist, album,
/// genre and playlist rows, shared since 5.2 R4 so Search's albums,
/// folders and artists open the same way (U7).
class ExpandableTile extends StatelessWidget {
  const ExpandableTile({
    super.key,
    required this.icon,
    this.leading,
    required this.accent,
    required this.indent,
    required this.title,
    this.titleLines = 1,
    required this.subtitle,
    required this.expanded,
    this.tint = 0.07,
    this.trailing = const [],
    required this.onTap,
    this.onLongPress,
    this.look = RowLook.library,
  });

  final IconData icon;
  final Widget? leading;
  final Color accent;
  final double indent;
  final String title;
  final int titleLines;
  final String subtitle;
  final bool expanded;

  /// Background opacity of the accent while open (artist, genre 0.07;
  /// album 0.06).
  final double tint;
  final List<Widget> trailing;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final RowLook look;

  @override
  Widget build(BuildContext context) {
    final isSearch = look == RowLook.search;
    return Semantics(
      expanded: expanded,
      child: ListTile(
        contentPadding: EdgeInsets.only(
          left: (isSearch ? (expanded ? 12.0 : 0.0) : 16.0) + indent,
          right: isSearch ? (expanded ? 8.0 : 0.0) : 12.0,
        ),
        tileColor: expanded && !isSearch
            ? accent.withValues(alpha: tint)
            : null,
        // Neutral at rest, the category colour once open: a long list stays
        // calm and the open branch stands out.
        leading:
            leading ??
            AnimatedSwitcher(
              duration: Tokens.motionFast,
              child: Icon(
                icon,
                key: ValueKey(expanded),
                color: expanded ? accent : context.tones.dim,
              ),
            ),
        title: Text(
          title,
          maxLines: titleLines,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.tones.text,
            fontSize: isSearch || context.isIPhone ? 16 : 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.tones.dim,
            fontSize: isSearch ? 13 : 12,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...trailing,
            ExpandChevron(expanded: expanded, accent: accent),
          ],
        ),
        onTap: onTap,
        onLongPress: onLongPress,
      ),
    );
  }
}
