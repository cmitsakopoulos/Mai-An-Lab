import 'package:flutter/material.dart';

import '../core/notification_health.dart';

import '../soulseek/soulseek_models.dart';
import '../ui/format_badge.dart';
import '../ui/tokens.dart';
import 'local_search.dart';
import 'search_controller.dart';

/// UI building blocks for `SearchScreen` (`StreamripApp/ui/views/search.py`):
/// 4-bar connection signal (the source picker, sort and filters are in
/// search_toolbar.dart), floating search/preview
/// status cards, skeleton rows, expandable result rows (drawn like the
/// Library's rows; details live in the long-press sheet,
/// search_result_menu.dart), selection bar, pagination bar, and
/// credentials/error banners.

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

/// `search.py` `ConnectionSignal`: 4 bars with heights 4, 7, 10, 13.
class ConnectionSignal extends StatelessWidget {
  const ConnectionSignal({super.key, required this.state});

  final SignalState state;

  @override
  Widget build(BuildContext context) {
    if (!state.visible) return const SizedBox.shrink();
    final activeColor = state.connected
        ? context.decor(const Color(0xFF00E676))
        : Theme.of(context).colorScheme.primary;
    final inactiveColor = activeColor.withValues(alpha: 0.2);
    const heights = [4.0, 7.0, 10.0, 13.0];
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < 4; i++) ...[
          if (i > 0) const SizedBox(width: 1.5),
          Container(
            width: 3,
            height: heights[i],
            decoration: BoxDecoration(
              color: i < state.level ? activeColor : inactiveColor,
              borderRadius: BorderRadius.circular(1),
            ),
          ),
        ],
      ],
    );
  }
}

/// Floating progress card overlaid at the top of the results area (used for
/// both search progress and stream preview progress).
class SearchOverlayCard extends StatelessWidget {
  const SearchOverlayCard({
    super.key,
    required this.status,
    required this.detail,
    this.onCancel,
    this.cancelLabel,
  });

  final String status;
  final String detail;
  final VoidCallback? onCancel;

  /// A text button ("Stop") instead of the close icon.
  final String? cancelLabel;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Tokens.surface,
        border: Border.all(color: Tokens.tintEdge(accent)),
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Tokens.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Tokens.dim, fontSize: 11),
                  ),
                ],
              ],
            ),
          ),
          if (onCancel != null && cancelLabel != null)
            TextButton(
              onPressed: onCancel,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                cancelLabel!,
                style: TextStyle(color: accent, fontWeight: FontWeight.w700),
              ),
            )
          else if (onCancel != null)
            IconButton(
              icon: const Icon(Icons.close_rounded, size: 16),
              color: Tokens.dim,
              tooltip: 'Cancel Preview',
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              onPressed: onCancel,
            ),
        ],
      ),
    );
  }
}

/// Compact skeleton placeholder row shown while remote search runs.
class SearchSkeletonRow extends StatelessWidget {
  const SearchSkeletonRow({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 58,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Tokens.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(color: Tokens.edge),
      ),
      child: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: Tokens.surface2,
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
                    color: Tokens.surface2,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  height: 9,
                  width: 100,
                  decoration: BoxDecoration(
                    color: Tokens.surface2.withValues(alpha: 0.7),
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
        color: Tokens.surface,
        border: Border.all(color: Tokens.tintEdge(accent)),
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
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Streaming Setup',
                  style: TextStyle(
                    color: Tokens.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Link Qobuz or Deezer in Settings for lossless search & downloads.',
                  style: TextStyle(color: Tokens.dim, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Tokens.bg,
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
        const warn = Tokens.amber;
        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.fromLTRB(14, 14, 6, 14),
          decoration: BoxDecoration(
            color: Tokens.surface,
            border: Border.all(color: Tokens.tintEdge(warn)),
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
                child: const Icon(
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
                      style: const TextStyle(
                        color: Tokens.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      "The app's messages, like finished downloads and "
                      "problems, appear only as notifications.",
                      style: TextStyle(color: Tokens.dim, fontSize: 11),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: warn,
                  foregroundColor: Tokens.bg,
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
                color: Tokens.dim,
                onPressed: h.close,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Inline remote-error banner shown above local library matches.
class SearchErrorBanner extends StatelessWidget {
  const SearchErrorBanner({
    super.key,
    required this.sourceLabel,
    required this.message,
    required this.onSettings,
    required this.onRetry,
  });

  final String sourceLabel;
  final String message;
  final VoidCallback? onSettings;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final errColor = context.status(const Color(0xFFFF6B6B));
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        color: errColor.withValues(alpha: 0.08),
        border: Border.all(color: Tokens.tintEdge(errColor)),
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded, color: errColor, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Couldn't search $sourceLabel",
                  style: const TextStyle(
                    color: Tokens.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Tokens.dim, fontSize: 11),
                ),
              ],
            ),
          ),
          if (onSettings != null)
            TextButton(onPressed: onSettings, child: const Text('Settings')),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}

/// Full-area error view shown when remote search fails and no local hits exist.
class SearchErrorState extends StatelessWidget {
  const SearchErrorState({
    super.key,
    required this.message,
    required this.onSettings,
    required this.onRetry,
  });

  final String message;
  final VoidCallback? onSettings;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              color: context.status(const Color(0xFFFF6B6B)),
              size: 48,
            ),
            const SizedBox(height: 8),
            const Text(
              "Search couldn't connect",
              style: TextStyle(
                color: Tokens.text,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            SelectableText(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Tokens.dim, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (onSettings != null)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Tokens.bg,
                    ),
                    onPressed: onSettings,
                    icon: const Icon(Icons.settings_rounded, size: 16),
                    label: const Text('Check Settings'),
                  ),
                TextButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Selection action bar swapping into the mode-bar slot during multi-select.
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
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      height: 40,
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(4, 2, 6, 2),
      decoration: BoxDecoration(
        color: Tokens.surface,
        border: Border.all(color: Tokens.tintEdge(accent)),
        borderRadius: BorderRadius.circular(Tokens.radiusPill),
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 18),
            color: Tokens.dim,
            tooltip: 'Exit selection',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onExit,
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Text(
              count > 0 ? '$count selected' : 'Select items',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Tokens.text,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onSelectAll,
            child: Text(
              'Select all',
              style: TextStyle(
                color: accent,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (count > 0) ...[
            const SizedBox(width: 4),
            InkWell(
              borderRadius: BorderRadius.circular(Tokens.radiusPill),
              onTap: onDownload,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(Tokens.radiusPill),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.download_rounded, color: Tokens.bg, size: 15),
                    SizedBox(width: 4),
                    Text(
                      'Download',
                      style: TextStyle(
                        color: Tokens.bg,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Ownership helper reading the stamped fields on a remote result map.
OwnershipInfo ownershipFromResult(Map<String, Object?> r) => OwnershipInfo(
  mediaType: '${r['media_type'] ?? 'track'}',
  isInLibrary: r['is_in_library'] == true,
  ownedTracks: (r['owned_tracks'] as num?)?.toInt() ?? 0,
  numTracks: (r['num_tracks'] as num?)?.toInt() ?? 0,
);

/// A search result's file format for the row's badge (FLAC, MP3…), or null
/// when the source doesn't say (Qobuz and Deezer pick the quality at
/// download).
String? resultFormat(Map<String, Object?> item) {
  if (item['source'] != 'soulseek') return null;
  final name = '${item['filename'] ?? ''}';
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return null;
  final ext = name.substring(dot + 1).toUpperCase();
  return ext.length > 5 ? null : ext;
}

/// A track result's length in seconds, when known.
int? resultSeconds(Map<String, Object?> item) {
  if (item['slsk_file'] case final SoulseekFile f) return f.lengthSeconds;
  final d = item['duration'];
  return d is num && d > 0 ? d.round() : null;
}

String _clock(int seconds) {
  final m = seconds ~/ 60, s = seconds % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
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
  switch (mType) {
    case 'track':
      if (soulseek) {
        // "Artist — Album" from the shared path.
        return stripMarkup(
          '${item['ui_subtitle'] ?? ''}',
        ).split(' — ').where(keep).join('  ·  ');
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
      ].where(keep).join('  ·  ');
    default:
      return stripMarkup('${item['ui_subtitle'] ?? ''}');
  }
}

/// One search result, drawn like the Library's rows (track_row.dart,
/// browse_view.dart): a track is a format badge, title, "artist · album"
/// and its length; an album, folder or artist is an icon, title, a short
/// line and a chevron. Everything else (quality, size, who shares it, their
/// queue, preview, select, the user) is in the long-press sheet.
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
        child: const Center(
          child: Text(
            'End of discography',
            style: TextStyle(color: Tokens.dim, fontSize: 11),
          ),
        ),
      );
    }

    final palette = CategoryPalette.of(context);
    final accent = searchRowAccent(mType, primary, palette: palette);
    final selectable = SearchTabController.isSelectable(item);
    final previewing = playing || previewState != 'idle';
    final title = stripMarkup(
      '${item['ui_title'] ?? item['name'] ?? 'Unknown'}',
    );
    final subtitle = resultSubtitle(item);
    final owned = ownershipFromResult(item).isInLibrary;
    final isTrack = mType == 'track';
    final downloadable = isTrack || mType == 'album';
    final format = isTrack ? resultFormat(item) : null;

    // Leading: a checkbox while selecting, else the format badge (tracks)
    // or the kind's icon, neutral at rest and coloured when open, like the
    // Library.
    final Widget leading;
    if (selectionMode && selectable) {
      leading = SizedBox(
        width: 42,
        child: Checkbox(value: selected, onChanged: (_) => onTap()),
      );
    } else if (isTrack && previewState == 'loading') {
      leading = SizedBox(
        width: 42,
        child: Center(
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: primary),
          ),
        ),
      );
    } else if (isTrack && previewing) {
      leading = SizedBox(
        width: 42,
        child: Icon(Icons.graphic_eq_rounded, color: primary, size: 20),
      );
    } else if (format != null) {
      leading = FormatBadge(label: format);
    } else {
      leading = SizedBox(
        width: 42,
        child: Icon(
          searchTypeIcon(mType),
          size: 20,
          color: expanded
              ? accent
              : selectionMode
              ? Tokens.dim.withValues(alpha: 0.4)
              : Tokens.dim,
        ),
      );
    }

    final seconds = isTrack ? resultSeconds(item) : null;
    final titleColor = previewing ? primary : Tokens.text;
    final bg = selected
        ? primary.withValues(alpha: 0.16)
        : previewing
        ? primary.withValues(alpha: 0.1)
        : expanded
        ? accent.withValues(alpha: 0.06)
        : Colors.transparent;

    return Material(
      color: bg,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: EdgeInsets.only(left: 16.0 + depth * 16, right: 6),
            child: Row(
              children: [
                leading,
                const SizedBox(width: 16),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: isTrack ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: titleColor,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: previewing ? primary : Tokens.dim,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (seconds != null && seconds > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    _clock(seconds),
                    style: TextStyle(
                      color: previewing ? primary : Tokens.textTertiary,
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                if (!selectionMode && downloadable)
                  IconButton(
                    icon: Icon(
                      owned
                          ? Icons.check_circle_rounded
                          : Icons.arrow_circle_down_rounded,
                      size: 20,
                    ),
                    color: owned ? primary : Tokens.dim,
                    tooltip: owned
                        ? 'In your library · Redownload'
                        : 'Download',
                    constraints: const BoxConstraints(
                      minWidth: 40,
                      minHeight: 40,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: onDownload,
                  )
                else if (!isTrack)
                  const SizedBox(width: 10),
                if (mType == 'artist' || mType == 'album')
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: Center(
                      child: loadingChildren
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: accent,
                              ),
                            )
                          : AnimatedRotation(
                              turns: expanded ? 0.25 : 0,
                              duration: Tokens.motionFast,
                              child: Icon(
                                Icons.chevron_right_rounded,
                                color: expanded ? accent : Tokens.dim,
                                size: 20,
                              ),
                            ),
                    ),
                  )
                else if (selectionMode || !downloadable)
                  const SizedBox(width: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `search.py` `_pagination_bar` with tap arrows and horizontal swipe gesture.
class SearchPaginationBar extends StatelessWidget {
  const SearchPaginationBar({
    super.key,
    required this.currentPage,
    required this.totalPages,
    required this.onChangePage,
  });

  final int currentPage;
  final int totalPages;
  final ValueChanged<int> onChangePage;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final hasPrev = currentPage > 0;
    final hasNext = currentPage < totalPages - 1;
    return GestureDetector(
      onHorizontalDragEnd: (details) {
        final vx = details.primaryVelocity ?? 0;
        if (vx.abs() < 300) return;
        if (vx < 0 && hasNext) onChangePage(currentPage + 1);
        if (vx > 0 && hasPrev) onChangePage(currentPage - 1);
      },
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 4, 14, 6),
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 16),
        decoration: BoxDecoration(
          color: Tokens.surface.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
          border: Border.all(color: Tokens.edge),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left_rounded, size: 20),
              color: hasPrev ? accent : Tokens.dim,
              tooltip: 'Previous Page',
              onPressed: hasPrev ? () => onChangePage(currentPage - 1) : null,
            ),
            const SizedBox(width: 12),
            Text(
              'Page ${currentPage + 1} of $totalPages',
              style: const TextStyle(
                color: Tokens.text,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 12),
            IconButton(
              icon: const Icon(Icons.chevron_right_rounded, size: 20),
              color: hasNext ? accent : Tokens.dim,
              tooltip: 'Next Page',
              onPressed: hasNext ? () => onChangePage(currentPage + 1) : null,
            ),
          ],
        ),
      ),
    );
  }
}
