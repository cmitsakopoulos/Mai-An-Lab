import 'package:flutter/material.dart';

import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_results.dart';
import '../ui/format_badge.dart';
import '../ui/choice_menu.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import '../settings/settings_kit.dart';
import 'local_search.dart';
import 'result_cover.dart';
import 'search_cards.dart';
import 'search_messages.dart';
import 'search_result_adapter.dart';

/// What the long-press sheet can do; a null action isn't shown.
typedef SearchResultActions = ({
  VoidCallback? download,
  String getLabel,
  String? conversion,
  VoidCallback? choose,
  VoidCallback? retry,
  VoidCallback? wishlist,
  VoidCallback? select,
  VoidCallback? user,
});

/// The Search long press, built like the Library's (track_menu.dart): a
/// card with everything the row leaves out (quality, size, length, who
/// shares it, their queue and speed, the path), then the actions. Each
/// action runs after the sheet has closed.
Future<void> showSearchResultMenu(
  BuildContext context,
  Map<String, Object?> item,
  SearchResultActions a,
) async {
  final owned = ownershipFromResult(item).isInLibrary;
  final user = '${item['username'] ?? ''}';
  final picked = await showFrostedSheet<VoidCallback>(
    context: context,
    minOpacity: .90,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      Widget action(
        IconData icon,
        String title,
        VoidCallback? run, {
        String? subtitle,
        Color? iconColor,
      }) => MenuRow(
        icon: icon,
        iconColor: iconColor,
        title: title,
        subtitle: subtitle,
        onTap: run == null ? null : () => Navigator.pop(sheet, run),
      );
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SearchResultCard(item: item),
              const SizedBox(height: 6),
              if (a.download case final run?)
                action(
                  owned ? Icons.download_done_rounded : Icons.download_rounded,
                  a.getLabel,
                  run,
                  subtitle:
                      a.conversion ??
                      (owned ? 'Already in your library' : null),
                ),
              if (a.choose case final run?)
                action(Icons.group_outlined, 'Choose source…', run),
              if (a.retry case final run?)
                action(Icons.refresh_rounded, 'Try someone else', run),
              if (a.wishlist case final run?)
                action(Icons.bookmark_add_outlined, 'Save to wishlist', run),
              if (a.select case final run?)
                action(
                  Icons.checklist_rounded,
                  'Select…',
                  run,
                  subtitle: 'Download several at once',
                ),
              if (a.user case final run?)
                action(
                  Icons.person_outline_rounded,
                  user,
                  run,
                  subtitle: 'Their info, their shared files, a message',
                  iconColor: sheet.tones.dim,
                ),
            ],
          ),
        ),
      );
    },
  );
  picked?.call();
}

/// The sheet's card: the row's badge or icon, title and subtitle, then the
/// details as label · value lines.
class SearchResultCard extends StatelessWidget {
  const SearchResultCard({super.key, required this.item});
  final Map<String, Object?> item;

  /// The detail lines for [item], in reading order.
  static List<(String, String)> details(Map<String, Object?> item) {
    final mType = '${item['media_type'] ?? 'track'}';
    final out = <(String, String)>[];
    if (item['source'] == 'soulseek') {
      if (item['slsk_file'] case final SoulseekFile f) {
        out.add(('Quality', _quality(f)));
      } else if (readResult(item).quality.label case final label
          when label.isNotEmpty) {
        out.add(('Quality', label));
      }
      if (mType == 'album') {
        final n = (item['num_tracks'] as num?)?.toInt() ?? 0;
        out.add(('Files', '$n'));
      }
      if ((item['size'] as num?)?.toInt() case final size? when size > 0) {
        out.add(('Size', SoulseekResultSet.formatSize(size)));
      }
      if (resultSeconds(item) case final s? when s > 0) {
        out.add((
          'Length',
          '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}',
        ));
      }
      if (item['source_count'] case final int count when count > 1) {
        out.add(('Sources', '$count matching peers'));
      }
      out.add(('Shared by', '${item['username'] ?? ''}'));
      out.add((
        'Their queue',
        item['free_slot'] == true
            ? 'A slot is free now'
            : '${item['queue_length'] ?? 0} waiting',
      ));
      if ((item['upload_speed'] as num?)?.toInt() case final b? when b > 0) {
        out.add(('Speed', _speed(b)));
      }
      final path =
          '${item['folder'] ?? _folderOf('${item['filename'] ?? ''}')}';
      if (path.isNotEmpty) out.add(('Folder', path));
      // The row shows the names read out of it.
      final file = '${item['filename'] ?? ''}'.split(RegExp(r'[\\/]')).last;
      if (mType == 'track' && file.isNotEmpty && item['about'] != null) {
        out.add(('File', file));
      }
    } else {
      final album = stripMarkup('${item['album'] ?? ''}');
      if (mType == 'track' && album.isNotEmpty) out.add(('Album', album));
      final year = '${item['year'] ?? ''}';
      if (year.isNotEmpty && year != 'N/A') out.add(('Released', year));
      final n = (item['num_tracks'] as num?)?.toInt() ?? 0;
      if (mType == 'album' && n > 0) out.add(('Tracks', '$n'));
      final src = '${item['source'] ?? ''}';
      if (src.isNotEmpty) {
        out.add(('From', '${src[0].toUpperCase()}${src.substring(1)}'));
      }
    }
    final own = ownershipFromResult(item);
    if (own.badgeLabel case final label?) out.add(('Library', label));
    return out;
  }

  static String _quality(SoulseekFile f) {
    final ext = f.extension.toUpperCase();
    final parts = <String>[ext];
    if (f.bitDepth != null) parts.add('${f.bitDepth}-bit');
    if (f.sampleRate != null) {
      final khz = f.sampleRate! / 1000;
      parts.add(
        '${khz == khz.roundToDouble() ? khz.toStringAsFixed(0) : khz.toStringAsFixed(1)} kHz',
      );
    }
    if (f.bitRate != null) {
      parts.add('${f.bitRate} kbps${f.isVbr ? ' VBR' : ''}');
    }
    return parts.join(' · ');
  }

  static String _speed(int bytesPerSecond) => bytesPerSecond >= 1 << 20
      ? '${(bytesPerSecond / (1 << 20)).toStringAsFixed(1)} MB/s'
      : '${(bytesPerSecond / 1024).round()} KB/s';

  static String _folderOf(String filename) {
    final i = filename.lastIndexOf(RegExp(r'[\\/]'));
    return i <= 0 ? '' : filename.substring(0, i);
  }

  @override
  Widget build(BuildContext context) {
    final mType = '${item['media_type'] ?? 'track'}';
    final title = resultTitle(item);
    final about = resultAbout(item);
    final sub = resultSubtitle(item);
    final format = mType == 'track' ? resultFormat(item) : null;
    final lines = details(item);
    return MediaMenuCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: about != null
                    ? ResultCover(
                        artist: about.artist,
                        album: about.album,
                        icon: searchTypeIcon(mType),
                      )
                    : format != null
                    ? FormatBadge(label: format)
                    : SizedBox(
                        width: 42,
                        child: Icon(
                          searchTypeIcon(mType),
                          color: searchRowAccent(
                            mType,
                            Theme.of(context).colorScheme.primary,
                            palette: CategoryPalette.of(context),
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.tones.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    if (sub.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        sub,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.dimOnTint,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (lines.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final (label, value) in lines)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 84,
                      child: Text(
                        label,
                        style: TextStyle(
                          color: context.tones.dimOnTint,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Expanded(
                      child: SelectableText(
                        value,
                        minLines: 1,
                        maxLines: label == 'Folder' ? 3 : 1,
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    // ⓘ: what the line means (M5).
                    if (kSearchInfo[label] case (final t, final info))
                      SettingsInfoButton(title: t, info: info),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
