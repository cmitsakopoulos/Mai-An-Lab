import 'package:flutter/material.dart';

import '../data/library_repository.dart';
import '../ui/media_row.dart';
import '../ui/tokens.dart';

/// library.py `_track_row`: format badge, title, "artist · album", duration,
/// drawn by the shared [MediaRow].
class TrackRow extends StatelessWidget {
  const TrackRow({
    super.key,
    required this.track,
    this.playing = false,
    this.moves = true,
    this.depth = 0,
    this.inAlbum = false,
    this.onTap,
    this.onLongPress,
    this.selected,
    this.trailing,
    this.bright = false,
  });

  /// library.py ROW_H.
  static const height = MediaRow.height;

  /// [height], or more for large text on an iPhone.
  static double heightOf(BuildContext context) => MediaRow.heightFor(context);
  final Track track;
  final bool playing;

  /// Whether the song that plays moves, or is paused.
  final bool moves;

  /// Tree depth under an artist or album row.
  final int depth;

  /// Listed under its album (`album_context`): the subtitle leaves the album
  /// out.
  final bool inAlbum;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Selection mode (library.py `_selection_mode`): a checkbox in place of
  /// the badge, ticked when true. Null outside selection mode. [onTap] then
  /// toggles it.
  final bool? selected;

  /// In place of the duration: a playlist row's drag handle and remove
  /// button, or how far a song on its way here is.
  final Widget? trailing;

  /// A song this phone lacks isn't dimmed: it is on its way, or just came.
  final bool bright;

  /// The subtitle rules of `_track_row`: "Unknown" and a value equal to the
  /// title are left out, and the album when the row sits under it.
  static String subtitle(Track t, {bool inAlbum = false}) {
    bool keep(String v) =>
        v.isNotEmpty &&
        v != 'Unknown' &&
        v.trim().toLowerCase() != t.title.trim().toLowerCase();
    final parts = [
      if (keep(t.artist)) t.artist,
      if (!inAlbum && keep(t.album)) t.album,
    ];
    if (parts.isNotEmpty) return parts.join('  ·  ');
    return (t.artist.isNotEmpty && t.artist != 'Unknown') ? t.artist : '';
  }

  /// A song this phone lacks: its artist and where it is held.
  static String greySubtitle(Track t) {
    final artist = t.artist.isNotEmpty && t.artist != 'Unknown' ? t.artist : '';
    return [if (artist.isNotEmpty) artist, ?t.place].join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    final grey = !track.onPhone;
    final Widget? end;
    if (trailing case final t?) {
      end = t;
    } else if (grey && track.canGet) {
      end = Padding(
        padding: EdgeInsets.only(left: 12),
        child: Icon(
          Icons.cloud_download_outlined,
          size: 20,
          color: context.tones.dim,
        ),
      );
    } else if (track.duration > 0) {
      final accent = Theme.of(context).colorScheme.primary;
      end = Padding(
        padding: const EdgeInsets.only(left: 12),
        child: Text(
          track.durationLabel,
          style: TextStyle(
            color: playing ? accent : context.tones.textTertiary,
            fontSize: 12,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      );
    } else {
      end = null;
    }
    return MediaRow(
      badge: track.formatBadge,
      title: track.title,
      subtitle: grey ? greySubtitle(track) : subtitle(track, inAlbum: inAlbum),
      playing: playing,
      moves: moves,
      depth: depth,
      dimmed: grey && !bright,
      selected: selected,
      trailing: end,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}
