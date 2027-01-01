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
import 'result_cover.dart';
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

/// Rows in the shape of results while the first are on their way: a soft
/// wave of light runs down them.
class SearchSkeleton extends StatefulWidget {
  const SearchSkeleton({super.key, this.rows = 8});

  final int rows;

  @override
  State<SearchSkeleton> createState() => _SearchSkeletonState();
}

class _SearchSkeletonState extends State<SearchSkeleton>
    with SingleTickerProviderStateMixin {
  late final _wave = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _wave.stop();
    } else if (!_wave.isAnimating) {
      _wave.repeat();
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: Column(
        children: [
          for (var i = 0; i < widget.rows; i++)
            FadeTransition(
              opacity: _wave.drive(_Glow(i * .09)),
              child: _SkeletonRow(i),
            ),
        ],
      ),
    ),
  );
}

class _Glow extends Animatable<double> {
  _Glow(this.late);
  final double late;

  @override
  double transform(double t) => .7 + .3 * math.cos((t - late) * 2 * math.pi);
}

class _SkeletonRow extends StatelessWidget {
  const _SkeletonRow(this.at);
  final int at;

  @override
  Widget build(BuildContext context) {
    Widget bar(double height, double share) => FractionallySizedBox(
      widthFactor: share,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: context.tones.surface2,
          borderRadius: BorderRadius.circular(height / 2),
        ),
      ),
    );
    return SizedBox(
      height: MediaRow.heightFor(context, look: RowLook.search),
      child: Row(
        children: [
          Container(
            width: ResultCover.size,
            height: ResultCover.size,
            decoration: BoxDecoration(
              color: context.tones.surface2,
              borderRadius: BorderRadius.circular(
                Tokens.tileRadius(ResultCover.size),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                bar(12, const [.62, .44, .71, .53][at % 4]),
                const SizedBox(height: 8),
                bar(9, const [.38, .5, .33, .45][at % 4]),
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
        child: Row(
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

/// The names read out of the folder a Soulseek result is shared in
/// (core `shared_name.dart`), or null.
({String title, String album, String artist, String year})? resultAbout(
  Map<String, Object?> item,
) {
  final about = item['about'];
  if (about is! Map) return null;
  String text(String key) => stripMarkup('${about[key] ?? ''}').trim();
  final album = text('album'), disc = text('disc');
  return (
    title: item['media_type'] == 'album'
        ? album.isEmpty || disc.isEmpty
              ? album
              : '$album\u00a0· CD\u00a0$disc'
        : text('title'),
    album: album,
    artist: text('artist'),
    year: text('year'),
  );
}

/// What a result is called: as an album or a song, else as it is shared.
String resultTitle(Map<String, Object?> item) =>
    switch (resultAbout(item)?.title) {
      final title? when title.isNotEmpty => title,
      _ => stripMarkup('${item['ui_title'] ?? item['name'] ?? 'Unknown'}'),
    };

// A song's place in its album, as its file says.
final _trackNo = RegExp(r'^\s*[A-Da-d]?(\d{1,3})(?!\d)');
final _trackNoWithin = RegExp(r' - (\d{1,3}) - ');

/// The number of a shared song, without zeros before it; empty without one.
String resultTrackNo(Map<String, Object?> item) {
  final name = '${item['filename'] ?? ''}'.split(RegExp(r'[\\/]')).last;
  final n = _trackNo.firstMatch(name) ?? _trackNoWithin.firstMatch(name);
  return n == null ? '' : '${int.parse(n[1]!)}';
}

/// The row's second line, Library style: "artist · album" for a track,
/// "artist · 12 tracks" for an album or folder. Without its [format] where
/// that is drawn beside it.
String resultSubtitle(Map<String, Object?> item, {bool format = true}) {
  final mType = '${item['media_type'] ?? 'track'}';
  final title = resultTitle(item);
  final about = resultAbout(item);
  final dot = about == null ? '  ·  ' : ' · ';
  bool keep(String v) =>
      v.trim().isNotEmpty &&
      v != 'Unknown' &&
      v.trim().toLowerCase() != title.trim().toLowerCase();
  final soulseek = item['source'] == 'soulseek';
  final sourceCount = item['source_count'] as int? ?? 1;
  // Beside names there is little room: one source goes without saying.
  final sourcesLabel = soulseek && (about == null || sourceCount > 1)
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
          if (about != null) ...[
            about.artist,
            about.album,
          ] else
            ...stripMarkup('${item['ui_subtitle'] ?? ''}').split(' — '),
          ?sourcesLabel,
          if (format) ?resultFormat(item),
          if (bytes != null && bytes > 0) SoulseekResultSet.formatSize(bytes),
        ].where(keep).join(dot);
      }
      return [
        stripMarkup('${item['artist'] ?? item['ui_subtitle'] ?? ''}'),
        stripMarkup('${item['album'] ?? ''}'),
      ].where(keep).join(dot);
    case 'album':
      final n = (item['num_tracks'] as num?)?.toInt() ?? 0;
      final year = '${item['year'] ?? ''}';
      return [
        about?.artist ??
            stripMarkup('${item['artist'] ?? item['ui_subtitle'] ?? ''}'),
        ?about?.year,
        if (!soulseek && year.isNotEmpty && year != 'N/A') year,
        if (n > 0) '$n ${soulseek ? 'file' : 'track'}${n == 1 ? '' : 's'}',
        if (format && soulseek) ?resultFormat(item),
        ?sourcesLabel,
        if (item['missing'] case final List<Object?> missing)
          'Missing track ${missing.join(', ')}',
      ].where(keep).join(dot);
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
    this.parent,
  });

  final Map<String, Object?> item;

  /// The album it is shown in: the song then has its number in place of the
  /// cover, and its format only where that differs.
  final Map<String, Object?>? parent;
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
    final title = resultTitle(item);
    final about = resultAbout(item);
    final file = item['slsk_file'];
    final subtitle = depth > 0 && file is SoulseekFile
        ? [
            if (file.lengthSeconds case final seconds? when seconds > 0)
              fmtTime(Duration(seconds: seconds)),
            SoulseekResultSet.formatSize(file.size),
          ].join(' · ')
        : resultSubtitle(item, format: about == null);
    final soulseek = item['source'] == 'soulseek';
    final owned = ownershipFromResult(item).isInLibrary;
    final format = resultFormat(item);
    final quality = readResult(item).quality;
    final tone = quality.hiRes
        ? FormatBadgeTone.hiRes
        : quality.lossless
        ? FormatBadgeTone.lossless
        : FormatBadgeTone.lossy;
    final inAlbum = depth > 0 && parent != null;
    final tag =
        about == null ||
            format == null ||
            inAlbum && format == resultFormat(parent!)
        ? null
        : FormatBadge(label: format, tone: tone, compact: true);
    final cover = about == null || inAlbum
        ? null
        : ResultCover(
            key: const ValueKey('cover'),
            artist: about.artist,
            album: about.album,
            icon: searchTypeIcon(mType),
            owned: owned,
          );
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
            ? SizedBox(
                width: cover == null ? null : ResultCover.size,
                child: Checkbox(value: selected, onChanged: (_) => onTap()),
              )
            : cover,
        tag: tag,
        trailing: [
          if (loadingChildren) loading,
          if (!selectionMode && soulseek) ...sourceWidgets,
        ],
        onTap: onTap,
        onLongPress: onLongPress,
      );
    }

    final progress = downloadProgress;
    return SizedBox(
      height: MediaRow.heightFor(context, look: RowLook.search),
      child: MediaRow(
        look: RowLook.search,
        badge: format ?? sourceDisplayName('${item['source'] ?? ''}'),
        badgeTone: tone,
        leading: about != null && inAlbum
            ? SizedBox(
                key: const ValueKey('number'),
                width: 34,
                child: Text(
                  resultTrackNo(item),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: context.tones.dim,
                    fontSize: 14,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              )
            : cover,
        tag: tag,
        title: title,
        subtitle: subtitle,
        depth: depth,
        selected: selecting ? selected : null,
        trailing: selectionMode
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (owned && cover == null)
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
