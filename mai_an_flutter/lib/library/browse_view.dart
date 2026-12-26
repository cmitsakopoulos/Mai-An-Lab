import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/browse_queries.dart';
import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../ui/sliding_segmented.dart';
import '../ui/expandable_tile.dart';
import '../ui/tokens.dart';
import 'browse_controller.dart';
import 'genre_colors.dart';
import 'library_pictures.dart';
import 'playlist_actions.dart';
import 'playlist_cover.dart';
import 'smart_playlists.dart';
import 'selection.dart';
import 'track_row.dart';

/// The Genres, Artists, Albums and Playlists views: library.py's expandable
/// rows (`_genre_row`, `_artist_row`, `_album_row`, `_playlist_row`, and
/// `_track_row` under an album or a playlist). Tapping a row opens or closes
/// it; a playlist row opens the playlist's own page. With the metadata workbench
/// wired in, an artist row carries "Fix artist info" and a genre row
/// "Curate in Workbench".
class BrowseList extends StatelessWidget {
  const BrowseList({
    super.key,
    required this.controller,
    required this.player,
    required this.onPlayTrack,
    required this.onTrackMenu,
    required this.onAlbumMenu,
    required this.onArtistMenu,
    required this.onGreyTrack,
    required this.onPlayGenre,
    required this.selection,
    required this.playlists,
    this.onEditArtist,
    this.onCurateGenre,
    this.topPadding = 0,
    this.bottomPadding = 20,
  });

  final BrowseController controller;
  final ValueListenable<PlayerController?> player;

  /// A track row tapped: [context] is its album or playlist, as shown.
  final void Function(Track track, List<Track> context) onPlayTrack;
  final void Function(Track track) onTrackMenu;
  final void Function(AlbumRow album) onAlbumMenu;

  /// A long press on an artist that has songs this phone lacks.
  final void Function(ArtistRow artist) onArtistMenu;

  /// A song this phone lacks, tapped: where it is, Download.
  final void Function(Track track) onGreyTrack;
  final void Function(GenreRow genre) onPlayGenre;
  final SelectionController selection;

  /// Opening, playing and making playlists.
  final PlaylistActions playlists;

  /// `open_artist_metadata_editor`: the workbench focused on one artist.
  final void Function(String artist)? onEditArtist;

  /// `open_genre_metadata_workbench`: the workbench filtered to a genre
  /// ("" from the empty Genres view: the whole workbench).
  final void Function(String genre)? onCurateGenre;

  final double topPadding;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.error case final e?) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                e,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.tones.dim),
              ),
            ),
          );
        }
        if (controller.loading && controller.rows.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
        final noPlaylists =
            controller.view == LibraryView.playlists &&
            !controller.loading &&
            controller.total == 0;
        if (noPlaylists) {
          // One centred invitation; the header's + does the same.
          final palette = CategoryPalette.of(context);
          return Padding(
            padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
            child: Center(
              child: SingleChildScrollView(
                child: _EmptyBrowse(
                  icon: CategoryIcons.playlist,
                  accent: palette.playlist,
                  title: 'No playlists yet',
                  body:
                      'Make one by hand, let a smart playlist fill itself,\n'
                      'or bring one in from an M3U file.',
                  actionIcon: Icons.add_rounded,
                  actionLabel: 'New playlist',
                  filled: true,
                  onAction: playlists.canWrite
                      ? () => playlists.createMenu(context)
                      : null,
                ),
              ),
            ),
          );
        }
        final noGenres =
            controller.view == LibraryView.genres &&
            !controller.loading &&
            controller.rows.isEmpty;
        return ValueListenableBuilder(
          valueListenable: player,
          builder: (context, p, _) => ListenableBuilder(
            // Only the track rows depend on the playing track and the
            // selection.
            listenable: Listenable.merge([?p, controller, selection]),
            builder: (context, _) {
              final playing = p?.stopped == false ? p?.nowPlaying?.path : null;
              final rows = controller.rows;
              final palette = CategoryPalette.of(context);
              if (noGenres) {
                return ListView(
                  padding: EdgeInsets.only(
                    top: topPadding,
                    bottom: bottomPadding,
                  ),
                  children: [
                    _EmptyBrowse(
                      icon: CategoryIcons.genre,
                      accent: palette.genre,
                      title: 'No genres found.',
                      body:
                          'Enrich artist tags in Settings to classify genres.',
                      actionIcon: Icons.tune_rounded,
                      actionLabel: 'METADATA WORKBENCH',
                      onAction: onCurateGenre == null
                          ? null
                          : () => onCurateGenre!(''),
                    ),
                  ],
                );
              }
              return _FoldingRows(
                // Each view keeps its place; a new search or order starts at
                // the top.
                key: PageStorageKey(
                  'library-${controller.view.name}-${controller.listing}',
                ),
                fold: controller.lastFold,
                rows: rows,
                padding: EdgeInsets.only(
                  top: topPadding,
                  bottom: bottomPadding,
                ),
                row: (n) => _row(context, n, playing),
              );
            },
          ),
        );
      },
    );
  }

  Widget _track(BuildContext context, TrackNode n, String? playing) {
    final t = n.track;
    final picking = selection.active;
    return SizedBox(
      key: ValueKey(n.key),
      height: TrackRow.heightOf(context),
      child: TrackRow(
        track: t,
        depth: n.depth,
        inAlbum: true,
        playing: t.onPhone && t.path == playing,
        selected: picking
            ? selection.contains(SelectionController.keyOf(t))
            : null,
        onTap: picking
            ? () => selection.toggle(t)
            : t.onPhone
            ? () => onPlayTrack(t, n.context)
            : () => onGreyTrack(t),
        onLongPress: t.onPhone ? () => onTrackMenu(t) : () => onGreyTrack(t),
      ),
    );
  }

  Widget _row(BuildContext context, BrowseNode n, String? playing) =>
      switch (n) {
        GenreNode(:final genre) => _GenreTile(
          key: ValueKey(n.key),
          genre: genre,
          expanded: controller.isExpanded(n),
          onTap: () => controller.toggle(n),
          onPlay: () => onPlayGenre(genre),
          onCurate: onCurateGenre == null
              ? null
              : () => onCurateGenre!(genre.name),
        ),
        ArtistNode(:final artist) => _ArtistTile(
          key: ValueKey(n.key),
          artist: artist,
          grey: controller.library.greyOfArtist(artist.id).length,
          greyAlbums: controller.library.greyOnlyAlbums(artist.id),
          onLongPress: controller.library.greyOfArtist(artist.id).isEmpty
              ? null
              : () => onArtistMenu(artist),
          depth: n.depth,
          expanded: controller.isExpanded(n),
          onTap: () => controller.toggle(n),
          onEdit: onEditArtist == null || artist.name == null
              ? null
              : () => onEditArtist!(artist.name!),
        ),
        AlbumNode(:final album) => _AlbumTile(
          key: ValueKey(n.key),
          album: album,
          grey: controller.library.greyOfAlbum(album.id).length,
          depth: n.depth,
          expanded: controller.isExpanded(n),
          onTap: () => controller.toggle(n),
          onLongPress: () => onAlbumMenu(album),
        ),
        TrackNode() => _track(context, n, playing),
        PlaylistNode(:final playlist) => _PlaylistTile(
          key: ValueKey(n.key),
          playlist: playlist,
          cover: controller.covers[playlist.id] ?? const [],
          onTap: () => playlists.open(context, playlist),
          onLongPress: () => playlists.rowMenu(context, playlist),
          onPlay: () => playlists.play(context, playlist),
          onShuffle: () => playlists.play(context, playlist, shuffle: true),
        ),
      };
}

/// The rows, unfolding from under the one that was opened and folding back
/// under it. Only as many as fit the screen move, as one block: the rest wait
/// below it until it is done, so a genre of a thousand artists opens as easily
/// as one of three.
class _FoldingRows extends StatefulWidget {
  const _FoldingRows({
    required PageStorageKey<String> super.key,
    required this.fold,
    required this.rows,
    required this.padding,
    required this.row,
  });

  final Fold? fold;
  final List<BrowseNode> rows;
  final EdgeInsets padding;
  final Widget Function(BrowseNode) row;

  @override
  State<_FoldingRows> createState() => _FoldingRowsState();
}

class _FoldingRowsState extends State<_FoldingRows>
    with SingleTickerProviderStateMixin {
  late final AnimationController _size;
  late final _eased = _size.drive(CurveTween(curve: Tokens.curveIn));

  /// The fold under way. One from before this list was shown is over.
  Fold? _fold;

  /// No row is lower than this.
  static const _least = 48.0;

  @override
  void initState() {
    super.initState();
    _size = AnimationController(vsync: this, duration: Tokens.motionBase)
      ..addStatusListener(_done);
  }

  void _done(AnimationStatus status) {
    if (status.isCompleted && mounted) setState(() => _fold = null);
  }

  @override
  void didUpdateWidget(_FoldingRows old) {
    super.didUpdateWidget(old);
    final fold = widget.fold;
    if (identical(fold, old.fold)) return;
    if (fold == null ||
        fold.rows.isEmpty ||
        MediaQuery.disableAnimationsOf(context)) {
      _fold = null;
      return;
    }
    _fold = fold;
    _size.forward(from: 0);
  }

  @override
  void dispose() {
    _size.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows, fold = _fold;
    final at = fold == null ? -1 : rows.indexWhere((r) => r.key == fold.key);
    // Unchanged below the opened row, so its place in the list holds.
    if (fold == null || at < 0) {
      return ListView.builder(
        padding: widget.padding,
        itemCount: rows.length,
        itemBuilder: (context, i) => widget.row(rows[i]),
      );
    }
    final fits = (MediaQuery.sizeOf(context).height / _least).ceil();
    // Those being opened are in the rows already; those being closed aren't.
    final skip = fold.open ? fold.rows.length : 0;
    return ListView.builder(
      padding: widget.padding,
      itemCount: rows.length - skip + 1,
      itemBuilder: (context, i) => i <= at
          ? widget.row(rows[i])
          : i == at + 1
          ? IgnorePointer(
              ignoring: !fold.open,
              child: SizeTransition(
                sizeFactor: fold.open ? _eased : ReverseAnimation(_eased),
                alignment: Alignment.topCenter,
                child: Column(
                  children: [
                    for (final r in fold.rows.take(fits)) widget.row(r),
                  ],
                ),
              ),
            )
          : widget.row(rows[i - 1 + skip]),
    );
  }
}

/// "… · 5 not on this phone", or "… · not on this phone" when none of it is.
String _withGrey(String text, int grey, int here) => grey == 0
    ? text
    : here == 0
    ? '$text  ·  not on this phone'
    : '$text  ·  $grey not on this phone';

class _GenreTile extends StatelessWidget {
  const _GenreTile({
    super.key,
    required this.genre,
    required this.expanded,
    required this.onTap,
    required this.onPlay,
    this.onCurate,
  });

  final GenreRow genre;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onPlay;
  final VoidCallback? onCurate;

  @override
  Widget build(BuildContext context) {
    final palette = CategoryPalette.of(context);
    // Per-genre hues only in Multi-Color; otherwise the category colour.
    final accent = palette.style == CategoryStyle.multi
        ? context.tones.ink(genreColor(genre.name))
        : palette.genre;
    return ExpandableTile(
      icon: CategoryIcons.genre,
      accent: accent,
      indent: 0,
      title: genre.name,
      titleLines: 2,
      subtitle:
          '${genre.artistCount} artists  ·  ${genre.albumCount} albums  ·  '
          '${genre.trackCount} tracks',
      expanded: expanded,
      tint: 0.07,
      trailing: [
        IconButton(
          icon: const Icon(Icons.play_arrow_rounded, size: 20),
          color: accent.withValues(alpha: 0.85),
          tooltip: 'Play ${genre.name}',
          onPressed: onPlay,
        ),
        if (onCurate != null)
          IconButton(
            icon: const Icon(Icons.tune_rounded, size: 18),
            color: context.tones.dim.withValues(alpha: 0.6),
            tooltip: 'Curate ${genre.name} in Workbench',
            onPressed: onCurate,
          ),
      ],
      onTap: onTap,
    );
  }
}

class _ArtistTile extends StatelessWidget {
  const _ArtistTile({
    super.key,
    required this.artist,
    required this.depth,
    required this.expanded,
    required this.onTap,
    this.onEdit,
    this.onLongPress,
    this.grey = 0,
    this.greyAlbums = 0,
  });

  final ArtistRow artist;

  /// Songs of the artist this phone has no file of, and the albums that are
  /// only such songs.
  final int grey, greyAlbums;
  final VoidCallback? onLongPress;
  final int depth;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: LibraryPictures.artists,
      builder: (context, pictures, _) => _tile(context, pictures),
    );
  }

  /// With [pictures] in the library every artist has a round one, those
  /// without a picture their icon in it; with none, the icon alone.
  Widget _tile(BuildContext context, Map<int, String> pictures) {
    final palette = CategoryPalette.of(context);
    return ExpandableTile(
      icon: CategoryIcons.artist,
      leading: pictures.isEmpty
          ? null
          : LibraryPicture(pictures[artist.id], size: 40, artist: true),
      accent: palette.artist,
      indent: depth * 16.0,
      title: artist.displayName,
      titleLines: 3,
      subtitle: _withGrey(
        '${(artist.albumCount ?? 0) + greyAlbums} albums  ·  '
        '${(artist.trackCount ?? 0) + grey} tracks',
        grey,
        artist.trackCount ?? 0,
      ),
      expanded: expanded,
      tint: 0.07,
      trailing: [
        if (onEdit != null)
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 20),
            color: context.tones.dim.withValues(alpha: 0.6),
            tooltip: 'Fix artist info',
            onPressed: onEdit,
          ),
      ],
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

class _AlbumTile extends StatelessWidget {
  const _AlbumTile({
    super.key,
    required this.album,
    required this.depth,
    required this.expanded,
    required this.onTap,
    required this.onLongPress,
    this.grey = 0,
  });

  final AlbumRow album;

  /// Songs of the album this phone has no file of.
  final int grey;
  final int depth;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final palette = CategoryPalette.of(context);
    return ExpandableTile(
      icon: CategoryIcons.album,
      accent: palette.album,
      indent: depth * 20.0,
      title: album.displayTitle,
      titleLines: 3,
      subtitle: grey == 0
          ? '${album.displayArtist}  ·  ${album.trackCount ?? '?'} tracks'
          : _withGrey(
              '${album.displayArtist}  ·  '
              '${(album.trackCount ?? 0) + grey} tracks',
              grey,
              album.trackCount ?? 0,
            ),
      expanded: expanded,
      tint: 0.06,
      trailing: const [],
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

/// Flet's `#RRGGBB` playlist colour, or null when unset or malformed.
Color? playlistColor(String? hex) {
  if (hex == null || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex)) return null;
  return Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));
}

/// Keep swatches and saved colours intact. Adjust only the displayed ink.
Color playlistAccent(BuildContext context, String? hex) {
  final custom = playlistColor(hex);
  return custom == null ? context.palette.playlist : context.tones.ink(custom);
}

class _PlaylistTile extends StatelessWidget {
  const _PlaylistTile({
    super.key,
    required this.playlist,
    required this.cover,
    required this.onTap,
    required this.onLongPress,
    required this.onPlay,
    required this.onShuffle,
  });

  final PlaylistRow playlist;
  final List<Track> cover;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onPlay;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    final accent = playlistAccent(context, playlist.color);
    final smart = SmartRule.decode(playlist.rule);
    final has = playlist.present > 0;
    // An index card: a big cover, the name and its size, and Play/Shuffle
    // right beside them. A smart playlist says so with a small badge on the
    // cover instead of a line of text.
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 5, 12, 5),
      child: Material(
        color: context.tones.surface2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusCard + 4),
          side: BorderSide(color: context.tones.edge),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    PlaylistCover(
                      tracks: cover,
                      accent: accent,
                      size: 88,
                      icon: smart == null
                          ? CategoryIcons.playlist
                          : Icons.auto_awesome_rounded,
                    ),
                    if (smart != null)
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: context.tones.bg.withValues(alpha: 0.8),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.auto_awesome_rounded,
                            size: 14,
                            color: accent,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        playlist.displayName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        playlistSubtitle(playlist),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          IconButton.filled(
                            style: IconButton.styleFrom(
                              backgroundColor: accent,
                              foregroundColor: Tokens.onAccent(accent),
                            ),
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.play_arrow_rounded),
                            tooltip: 'Play ${playlist.displayName}',
                            onPressed: has ? onPlay : null,
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.shuffle_rounded, size: 20),
                            color: context.tones.dim,
                            tooltip: 'Shuffle ${playlist.displayName}',
                            onPressed: has ? onShuffle : null,
                          ),
                        ],
                      ),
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

/// library.py's `_empty_label` inside a browse view: "No playlists yet."
/// (CREATE PLAYLIST) or "No genres found." (METADATA WORKBENCH, when the
/// workbench is available).
class _EmptyBrowse extends StatelessWidget {
  const _EmptyBrowse({
    required this.icon,
    required this.accent,
    required this.title,
    required this.body,
    required this.actionIcon,
    required this.actionLabel,
    required this.onAction,
    this.filled = false,
  });
  final bool filled;
  final IconData icon;
  final Color accent;
  final String title;
  final String body;
  final IconData actionIcon;
  final String actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 40),
    child: Column(
      children: [
        Icon(icon, color: accent.withValues(alpha: 0.3), size: 80),
        const SizedBox(height: 12),
        Text(
          title,
          style: TextStyle(
            color: context.tones.text,
            fontSize: 20,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          body,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.tones.dim, fontSize: 14),
        ),
        if (onAction != null && !filled) ...[
          const SizedBox(height: 22),
          TextButton.icon(
            onPressed: onAction,
            style: TextButton.styleFrom(foregroundColor: accent),
            icon: Icon(actionIcon, size: 16),
            label: Text(actionLabel, style: const TextStyle(fontSize: 13)),
          ),
        ],
        if (onAction != null && filled) ...[
          const SizedBox(height: 22),
          FilledButton.icon(
            onPressed: onAction,
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Tokens.onAccent(accent),
              minimumSize: const Size(180, 44),
            ),
            icon: Icon(actionIcon, size: 18),
            label: Text(actionLabel),
          ),
        ],
      ],
    ),
  );
}

/// library.py `CupertinoSegmentedBar` for the view tabs: one capsule, the
/// active segment tinted in its category colour.
class ViewBar extends StatelessWidget {
  const ViewBar({
    super.key,
    required this.views,
    required this.selected,
    required this.onSelect,
    this.grouped = false,
    this.labelFor,
  });

  final List<LibraryView> views;
  final LibraryView selected;
  final ValueChanged<LibraryView> onSelect;
  final bool grouped;
  final String Function(LibraryView)? labelFor;

  static IconData icon(LibraryView v) => switch (v) {
    LibraryView.playlists => CategoryIcons.playlist,
    LibraryView.genres => CategoryIcons.genre,
    LibraryView.artists => CategoryIcons.artist,
    LibraryView.albums => CategoryIcons.album,
    LibraryView.tracks => CategoryIcons.track,
  };

  static Color color(CategoryPalette p, LibraryView v) => switch (v) {
    LibraryView.playlists => p.playlist,
    LibraryView.genres => p.genre,
    LibraryView.artists => p.artist,
    LibraryView.albums => p.album,
    LibraryView.tracks => p.track,
  };

  @override
  Widget build(BuildContext context) {
    final cyan = Theme.of(context).colorScheme.primary;
    final palette = CategoryPalette.of(context);
    return SlidingSegmented<LibraryView>(
      segments: [
        for (final v in views)
          Segment(
            value: v,
            label: labelFor?.call(v) ?? v.label,
            icon: labelFor == null ? icon(v) : null,
            color: color(palette, v),
          ),
      ],
      selected: selected,
      onSelect: onSelect,
      accent: cyan,
      height: labelFor == null ? 42 : 38,
      iconSize: 20,
      iconOnly: labelFor == null,
      grouped: grouped,
    );
  }
}
