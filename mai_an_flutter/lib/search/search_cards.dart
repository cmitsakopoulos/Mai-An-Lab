import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/notification_health.dart';

import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_results.dart';
import '../ui/format_badge.dart';
import '../ui/expandable_tile.dart';
import '../ui/media_row.dart';
import '../ui/selection_bar.dart';
import '../ui/tokens.dart';
import 'local_search.dart';
import 'search_result_adapter.dart';
import 'search_controller.dart';

Color searchRowAccent(
  String mediaType,
  Color fallback, {
  CategoryPalette? palette,
}) => switch (mediaType) {
  'artist' => palette?.artist ?? Tokens.libArtist,
  'album' => palette?.album ?? Tokens.libAlbum,
  'track' => palette?.track ?? Tokens.libTrack,
  _ => fallback,
};

IconData searchTypeIcon(String mediaType) => switch (mediaType) {
  'artist' => CategoryIcons.artist,
  'album' => CategoryIcons.album,
  'track' => CategoryIcons.track,
  _ => CategoryIcons.track,
};

/// Compact skeleton placeholder row shown while remote search runs.
class SearchSkeletonRow extends StatelessWidget {
  const SearchSkeletonRow({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaRow.heightFor(context, look: RowLook.search),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: context.tones.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(color: context.tones.edge),
      ),
      child: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: context.tones.surface2,
              borderRadius: BorderRadius.circular(Tokens.tileRadius(24)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  height: 11,
                  width: 160,
                  decoration: BoxDecoration(
                    color: context.tones.surface2,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  height: 9,
                  width: 100,
                  decoration: BoxDecoration(
                    color: context.tones.surface2.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Banner shown at the top of the Search landing when Soulseek is not set
/// up yet (the only online source since 5.3).
class MissingCredentialsBanner extends StatelessWidget {
  const MissingCredentialsBanner({super.key, required this.onConnect});

  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.tones.surface,
        border: Border.all(color: context.tones.tintEdge(accent)),
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(Tokens.tileRadius(40)),
            ),
            child: Icon(Icons.lock_person_rounded, color: accent, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Soulseek Setup',
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Add a Soulseek account in Settings to search and download.',
                  style: TextStyle(color: context.tones.dim, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: const Size(0, 34),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: onConnect,
            child: const Text(
              'Connect',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

/// Home's card while the app's notifications are off (PLAN_NOTIFICATIONS.md,
/// N6). The app's messages are only OS notifications, so with them off it
/// says so here, once, until closed; a closed card comes back when a message
/// is missed.
class NotificationsOffBanner extends StatelessWidget {
  const NotificationsOffBanner({super.key, this.health});

  final AppNotifications? health;

  @override
  Widget build(BuildContext context) {
    final h = health ?? AppNotifications.instance;
    return ListenableBuilder(
      listenable: h,
      builder: (context, _) {
        if (!h.showCard) return const SizedBox.shrink();
        final warn = context.tones.isLight ? context.warning : Tokens.amber;
        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.fromLTRB(14, 14, 6, 14),
          decoration: BoxDecoration(
            color: context.tones.surface,
            border: Border.all(color: context.tones.tintEdge(warn)),
            borderRadius: BorderRadius.circular(Tokens.radiusCard),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: warn.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(Tokens.tileRadius(40)),
                ),
                child: Icon(
                  Icons.notifications_off_rounded,
                  color: warn,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      h.summary,
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      "The app's messages, like finished downloads and "
                      "problems, appear only as notifications.",
                      style: TextStyle(color: context.tones.dim, fontSize: 11),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: warn,
                  foregroundColor: Tokens.onAccent(warn),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  minimumSize: const Size(0, 34),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: h.turnOn,
                child: const Text(
                  'Turn on',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded, size: 18),
                color: context.tones.dim,
                onPressed: h.close,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// What a list with nothing to show says (5.2 M3, U14): one component for
/// every cause (nothing found, filtered out, a source that failed or isn't
/// set up, VPN off): an icon, one sentence and at most one action. A
/// problem is drawn in the error colour; [compact] sits above other
/// results (the library matches) instead of filling the list.
class SearchEmptyState extends StatelessWidget {
  const SearchEmptyState({
    super.key,
    required this.icon,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.problem = false,
    this.compact = false,
  });

  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool problem;
  final bool compact;

  /// The action button fits beside the message on one row, leaving the
  /// message at least a few words' room ([compact] only).
  bool _actionFits(BuildContext context, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    final label = TextPainter(
      text: TextSpan(
        text: actionLabel,
        style:
            Theme.of(context).textTheme.labelLarge ??
            const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
      textScaler: scaler,
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final button = math.max(64.0, label.width + 48);
    label.dispose();
    final message = width - 20 - 10 - 6 - button;
    return message >= scaler.scale(12) * 6;
  }

  @override
  Widget build(BuildContext context) {
    final tone = problem
        ? context.status(const Color(0xFFFF6B6B))
        : context.tones.dim;
    final action = actionLabel == null || onAction == null
        ? null
        : OutlinedButton(onPressed: onAction, child: Text(actionLabel!));
    final text = Text(
      message,
      textAlign: compact ? TextAlign.start : TextAlign.center,
      style: TextStyle(
        color: problem ? context.tones.text : context.tones.dim,
        fontSize: compact ? 12 : 14,
        fontWeight: compact ? FontWeight.w400 : FontWeight.w600,
      ),
    );
    if (compact &&
        (action == null || MediaQuery.textScalerOf(context).scale(14) <= 20)) {
      return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        decoration: BoxDecoration(
          color: problem ? tone.withValues(alpha: 0.08) : null,
          border: Border.all(color: context.tones.tintEdge(tone)),
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            final row = Row(
              children: [
                Icon(icon, color: tone, size: 20),
                const SizedBox(width: 10),
                Expanded(child: text),
                if (action != null) ...[const SizedBox(width: 6), action],
              ],
            );
            if (action == null || _actionFits(context, box.maxWidth)) {
              return row;
            }
            // Large text or a narrow phone: the button goes under the
            // message so neither is cut off.
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(icon, color: tone, size: 20),
                    const SizedBox(width: 10),
                    Expanded(child: text),
                  ],
                ),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 30),
                  child: action,
                ),
              ],
            );
          },
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
      child: Column(
        children: [
          Icon(icon, color: tone, size: 36),
          const SizedBox(height: 8),
          text,
          if (action != null) ...[const SizedBox(height: 12), action],
        ],
      ),
    );
  }
}

/// Batch actions on the same surface as Library selection.
class SearchSelectionBar extends StatelessWidget {
  const SearchSelectionBar({
    super.key,
    required this.count,
    required this.onExit,
    required this.onSelectAll,
    required this.onDownload,
  });

  final int count;
  final VoidCallback onExit;
  final VoidCallback onSelectAll;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    return SelectionBar(
      count: count,
      onExit: onExit,
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 44),
            padding: EdgeInsets.zero,
          ),
          onPressed: onSelectAll,
          child: const Text('All'),
        ),
        SizedBox(
          width: 114,
          child: TextButton(
            onPressed: count == 0 ? null : onDownload,
            child: const FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('Get selected'),
            ),
          ),
        ),
      ],
    );
  }
}

/// Ownership helper reading the stamped fields on a remote result map.
OwnershipInfo ownershipFromResult(Map<String, Object?> m) {
  final r = readResult(m);
  return OwnershipInfo(
    mediaType: '${m['media_type'] ?? 'track'}',
    isInLibrary: r.isInLibrary,
    ownedTracks: r.ownedTracks,
    numTracks: r.numTracks,
  );
}

/// A search result's file format for the row's badge (FLAC, MP3…), or null
/// when the source doesn't say (the source picks the quality at
/// download).
String? resultFormat(Map<String, Object?> item) {
  final r = readResult(item);
  if (!r.isSoulseek) return null;
  final ext = r.quality.extension.toUpperCase();
  return ext.isEmpty || ext.length > 5 ? null : ext;
}

/// A track result's length in seconds, when known.
int? resultSeconds(Map<String, Object?> item) {
  if (item['slsk_file'] case final SoulseekFile f) return f.lengthSeconds;
  final d = item['duration'];
  return d is num && d > 0 ? d.round() : null;
}

/// The row's second line, Library style: "artist · album" for a track,
/// "artist · 12 tracks" for an album or folder.
String resultSubtitle(Map<String, Object?> item) {
  final mType = '${item['media_type'] ?? 'track'}';
  final title = stripMarkup('${item['ui_title'] ?? item['name'] ?? ''}');
  bool keep(String v) =>
      v.trim().isNotEmpty &&
      v != 'Unknown' &&
      v.trim().toLowerCase() != title.trim().toLowerCase();
  final soulseek = item['source'] == 'soulseek';
  final sourceCount = item['source_count'] as int? ?? 1;
  final sourcesLabel = soulseek
      ? '$sourceCount ${sourceCount == 1 ? 'source' : 'sources'}'
      : null;
  switch (mType) {
    case 'track':
      if (soulseek) {
        // "Artist — Album" from the shared path, plus source count, format, size (T3).
        final file = item['slsk_file'];
        final bytes = file is SoulseekFile
            ? file.size
            : (item['size'] as num?)?.toInt();
        return [
          ...stripMarkup('${item['ui_subtitle'] ?? ''}').split(' — '),
          ?sourcesLabel,
          ?resultFormat(item),
          if (bytes != null && bytes > 0) SoulseekResultSet.formatSize(bytes),
        ].where(keep).join('  ·  ');
      }
      return [
        stripMarkup('${item['artist'] ?? item['ui_subtitle'] ?? ''}'),
        stripMarkup('${item['album'] ?? ''}'),
      ].where(keep).join('  ·  ');
    case 'album':
      final n = (item['num_tracks'] as num?)?.toInt() ?? 0;
      final year = '${item['year'] ?? ''}';
      return [
        stripMarkup('${item['artist'] ?? item['ui_subtitle'] ?? ''}'),
        if (!soulseek && year.isNotEmpty && year != 'N/A') year,
        if (n > 0) '$n ${soulseek ? 'file' : 'track'}${n == 1 ? '' : 's'}',
        if (resultFormat(item) case final format? when soulseek) format,
        ?sourcesLabel,
        if (item['missing'] case final List<Object?> missing)
          'Missing track ${missing.join(', ')}',
      ].where(keep).join('  ·  ');
    default:
      return stripMarkup('${item['ui_subtitle'] ?? ''}');
  }
}

/// The Library’s [MediaRow] and [ExpandableTile] with Search actions.
class SearchResultRow extends StatelessWidget {
  const SearchResultRow({
    super.key,
    required this.item,
    required this.depth,
    required this.selectionMode,
    required this.selected,
    required this.expanded,
    required this.loadingChildren,
    required this.onTap,
    required this.onLongPress,
    required this.onDownload,
    this.downloadProgress,
    this.online = true,
    this.onRetry,
  });

  final Map<String, Object?> item;
  final int depth;
  final bool selectionMode;
  final bool selected;
  final bool expanded;
  final bool loadingChildren;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onDownload;
  final double? downloadProgress;
  final bool online;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final mType = '${item['media_type'] ?? 'track'}';

    if (mType == 'search_exhausted') {
      return Padding(
        padding: EdgeInsets.only(left: depth * 16.0, top: 12, bottom: 12),
        child: Center(
          child: Text(
            'End of discography',
            style: TextStyle(color: context.tones.dim, fontSize: 11),
          ),
        ),
      );
    }

    final accent = searchRowAccent(mType, primary, palette: context.palette);
    final title = stripMarkup(
      '${item['ui_title'] ?? item['name'] ?? 'Unknown'}',
    );
    final file = item['slsk_file'];
    final subtitle = depth > 0 && file is SoulseekFile
        ? [
            if (file.lengthSeconds case final seconds? when seconds > 0)
              fmtTime(Duration(seconds: seconds)),
            SoulseekResultSet.formatSize(file.size),
          ].join(' · ')
        : resultSubtitle(item);
    final soulseek = item['source'] == 'soulseek';
    final owned = ownershipFromResult(item).isInLibrary;
    final selecting = selectionMode && SearchTabController.isSelectable(item);
    final available = online && item['offline'] != true;
    final free = item['free_slot'] == true;
    final availability = !available
        ? 'Offline'
        : free
        ? 'Free slot'
        : 'Queue · ${item['queue_length'] ?? 0} waiting';
    final sourceWidgets = [
      if (soulseek)
        Tooltip(
          message: availability,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Icon(
              Icons.circle,
              size: 8,
              color: available
                  ? (free ? context.success : context.warning)
                  : context.tones.dim,
            ),
          ),
        ),
    ];
    final loading = SizedBox.square(
      dimension: 15,
      child: CircularProgressIndicator(strokeWidth: 2, color: primary),
    );

    if (mType == 'album' || mType == 'artist') {
      return ExpandableTile(
        icon: searchTypeIcon(mType),
        accent: accent,
        indent: depth * 12.0,
        title: title,
        titleLines: 2,
        subtitle: subtitle,
        expanded: expanded,
        look: RowLook.search,
        leading: selecting
            ? Checkbox(value: selected, onChanged: (_) => onTap())
            : null,
        trailing: [
          if (loadingChildren) loading,
          if (!selectionMode && soulseek) ...sourceWidgets,
        ],
        onTap: onTap,
        onLongPress: onLongPress,
      );
    }

    final quality = readResult(item).quality;
    final progress = downloadProgress;
    return SizedBox(
      height: MediaRow.heightFor(context, look: RowLook.search),
      child: MediaRow(
        look: RowLook.search,
        badge:
            resultFormat(item) ?? sourceDisplayName('${item['source'] ?? ''}'),
        badgeTone: quality.hiRes
            ? FormatBadgeTone.hiRes
            : quality.lossless
            ? FormatBadgeTone.lossless
            : FormatBadgeTone.lossy,
        title: title,
        subtitle: subtitle,
        depth: depth,
        selected: selecting ? selected : null,
        trailing: selectionMode
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (owned)
                    Tooltip(
                      message: 'In your library',
                      child: Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: context.success,
                      ),
                    ),
                  ...sourceWidgets,
                  if (progress != null)
                    Tooltip(
                      message: 'Downloading · ${(progress * 100).round()}%',
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(
                            value: progress,
                            strokeWidth: 2,
                          ),
                        ),
                      ),
                    )
                  else
                    IconButton(
                      icon: Icon(
                        onRetry == null
                            ? Icons.arrow_circle_down_rounded
                            : Icons.refresh_rounded,
                        size: 20,
                      ),
                      color: onRetry == null
                          ? context.tones.dim
                          : context.warning,
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      tooltip: onRetry != null
                          ? 'Try someone else'
                          : owned
                          ? 'In your library · Redownload'
                          : 'Get $title',
                      onPressed: onRetry ?? onDownload,
                    ),
                ],
              ),
        onTap: onTap,
        onLongPress: onLongPress,
      ),
    );
  }
}
