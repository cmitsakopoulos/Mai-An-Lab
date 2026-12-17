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

/// Banner shown at the top of the Search landing when neither Qobuz nor Deezer
/// credentials are configured yet.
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
                  'Streaming Setup',
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Link Qobuz or Deezer in Settings for lossless search & downloads.',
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

  @override
  Widget build(BuildContext context) {
    final tone = problem
        ? context.status(const Color(0xFFFF6B6B))
        : context.tones.dim;
    final action = actionLabel == null || onAction == null
        ? null
        : OutlinedButton(onPressed: onAction, child: Text(actionLabel!));
    final text = Semantics(
      liveRegion: problem,
      child: Text(
        message,
        textAlign: compact ? TextAlign.start : TextAlign.center,
        style: TextStyle(
          color: problem ? context.tones.text : context.tones.dim,
          fontSize: compact ? 12 : 14,
          fontWeight: compact ? FontWeight.w400 : FontWeight.w600,
        ),
      ),
    );
    if (compact) {
      return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        decoration: BoxDecoration(
          color: problem ? tone.withValues(alpha: 0.08) : null,
          border: Border.all(color: context.tones.tintEdge(tone)),
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
        ),
        child: context.isIPhone && action != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [text, const SizedBox(height: 6), action],
              )
            : Row(
                children: [
                  Icon(icon, color: tone, size: 20),
                  const SizedBox(width: 10),
                  Expanded(child: text),
                  if (action != null) ...[const SizedBox(width: 6), action],
                ],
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
/// when the source doesn't say (Qobuz and Deezer pick the quality at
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
    required this.loadingMore,
    required this.playing,
    required this.previewState,
    required this.onTap,
    required this.onLongPress,
    required this.onDownload,
    required this.onLoadMore,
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
  final bool loadingMore;
  final bool playing;
  final String previewState;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onDownload;
  final VoidCallback onLoadMore;
  final double? downloadProgress;
  final bool online;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final mType = '${item['media_type'] ?? 'track'}';

    if (mType == 'load_more_artist') {
      return Padding(
        padding: EdgeInsets.fromLTRB(depth * 16.0 + 16, 6, 16, 6),
        child: TextButton.icon(
          onPressed: loadingMore ? null : onLoadMore,
          icon: loadingMore
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: primary,
                  ),
                )
              : const Icon(Icons.add_rounded, size: 18),
          label: Text(loadingMore ? 'Loading…' : 'More albums'),
        ),
      );
    }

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
    final unknownSize = file is SoulseekFile && file.size <= 0;
    final progress = downloadProgress;
    return SizedBox(
      height: MediaRow.heightFor(context, look: RowLook.search),
      child: MediaRow(
        look: RowLook.search,
        badge:
            resultFormat(item) ?? sourceDisplayName('${item['source'] ?? ''}'),
        badgeTone: quality.hiRes
            ? FormatBadgeTone.hiRes
            : (quality.lossless ||
                  item['source'] == 'qobuz' ||
                  item['source'] == 'deezer')
            ? FormatBadgeTone.lossless
            : FormatBadgeTone.lossy,
        title: title,
        subtitle: subtitle,
        playing: playing || previewState != 'idle',
        depth: depth,
        selected: selecting ? selected : null,
        trailing: selectionMode
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (playing)
                    Icon(Icons.graphic_eq_rounded, color: primary, size: 18)
                  else if (previewState != 'idle')
                    loading,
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
                      message: unknownSize
                          ? 'Downloading'
                          : 'Downloading · ${(progress * 100).round()}%',
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(
                            value: unknownSize ? null : progress,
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
                      visualDensity: context.isIPhone
                          ? VisualDensity.standard
                          : VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: BoxConstraints(
                        minWidth: context.isIPhone ? 44 : 36,
                        minHeight: context.isIPhone ? 44 : 36,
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
