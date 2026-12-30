import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/browse_queries.dart';
import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../sync/coming.dart';
import '../ui/sliding_segmented.dart';
import '../ui/expandable_tile.dart';
import '../ui/tokens.dart';
import '../ui/tree_lines.dart';
import 'browse_controller.dart';
import 'genre_colors.dart';
import 'library_pictures.dart';
import 'live_track_row.dart';
import 'playlist_actions.dart';
import 'playlist_cover.dart';
import 'playlist_sheets.dart' show smartIcon;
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
    this.coming,
    this.onComing,
    this.onDownload,
    required this.onPlayGenre,
    required this.selection,
    required this.playlists,
    this.topPadding = 0,
    this.bottomPadding = 20,
  });

  final BrowseController controller;
  final ValueListenable<PlayerController?> player;

  /// A track row tapped: [context] is its album or playlist, as shown.
  final void Function(Track track, List<Track> context) onPlayTrack;
  final void Function(Track track) onTrackMenu;
  final void Function(AlbumRow album) onAlbumMenu;

  /// A long press on an artist.
  final void Function(ArtistRow artist) onArtistMenu;

  /// A song this phone lacks, tapped: where it is, Download.
  final void Function(Track track) onGreyTrack;

  /// The songs on their way here, and a tap on one's download button.
  final ComingSongs? coming;
  final VoidCallback? Function(Track track)? onComing;

  /// The button that downloads the songs of an album this phone lacks, next
  /// to the [here] it has; null when there is none to show.
  final Widget? Function(List<Track> grey, int here)? onDownload;
  final void Function(GenreRow genre) onPlayGenre;
  final SelectionController selection;

  /// Opening, playing and making playlists.
  final PlaylistActions playlists;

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
                      'By hand, from a song you like, or one that fills itself.',
                  actionIcon: Icons.add_rounded,
                  actionLabel: 'New playlist',
                  onAction: playlists.canWrite
                      ? (button) =>
                            playlists.createMenu(context, anchor: button)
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
        if (noGenres) {
          return ListView(
            padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
            children: [
              _EmptyBrowse(
                icon: CategoryIcons.genre,
                accent: CategoryPalette.of(context).genre,
                title: 'No genres found.',
                body:
                    'Hold an artist and tap Edit to give it one, or let '
                    'Settings → Metadata look genres up.',
              ),
            ],
          );
        }
        return _FoldingRows(
          // Each view keeps its place; a new search or order starts at the
          // top.
          key: PageStorageKey(
            'library-${controller.view.name}-${controller.listing}',
          ),
          fold: controller.lastFold,
          rows: controller.rows,
          padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
          row: (n) => _BrowseRow(
            key: ValueKey(n.key),
            node: n,
            expanded: controller.isExpanded(n),
            list: this,
            page: context,
          ),
        );
      },
    );
  }
}

/// One row of a [BrowseList]. It is drawn again only when it is opened or
/// closed or its [node] is a new one, which every change of the library makes
/// it: the list around it changes far more often. A song row looks after
/// itself ([LiveTrackRow]).
class _BrowseRow extends StatefulWidget {
  const _BrowseRow({
    super.key,
    required this.node,
    required this.expanded,
    required this.list,
    required this.page,
  });

  final BrowseNode node;
  final bool expanded;
  final BrowseList list;

  /// The list's own context, for the sheets a row opens: the row may be gone
  /// before they are.
  final BuildContext page;

  @override
  State<_BrowseRow> createState() => _BrowseRowState();
}

class _BrowseRowState extends State<_BrowseRow> {
  /// What was drawn. Flutter passes over a child that is the same object.
  Widget? _drawn;

  @override
  void didUpdateWidget(_BrowseRow old) {
    super.didUpdateWidget(old);
    if (!identical(old.node, widget.node) || old.expanded != widget.expanded) {
      _drawn = null;
    }
  }

  /// The text got larger, or another theme.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _drawn = null;
  }

  @override
  Widget build(BuildContext context) => _drawn ??= _joined(widget.node);

  // What a tap does is read from [widget] then, not kept from when the row
  // was drawn.
  BrowseList get _list => widget.list;
  void _toggle() => _list.controller.toggle(widget.node);

  /// The row with the lines that join it to those it is under and those
  /// under it.
  Widget _joined(BrowseNode n) {
    final row = _draw(n);
    if (n is PlaylistNode) return row;
    return ValueListenableBuilder(
      valueListenable: LibraryPictures.artists,
      builder: (context, pictures, row) => TreeLines(
        above: [
          for (final (node, :goesOn) in _list.controller.above(n))
            (color: _accentOf(context, node), goesOn: goesOn),
        ],
        open: widget.expanded && _list.controller.hasRows(n),
        color: _accentOf(context, n),
        icon: n is ArtistNode && pictures.isNotEmpty ? _picture : 24,
        child: row!,
      ),
      child: row,
    );
  }

  Widget _draw(BrowseNode n) {
    final library = _list.controller.library;
    return switch (n) {
      GenreNode(:final genre) => _GenreTile(
        genre: genre,
        accent: _accentOf(context, n),
        expanded: widget.expanded,
        onTap: _toggle,
        onPlay: () => _list.onPlayGenre(genre),
      ),
      ArtistNode(:final artist) => _ArtistTile(
        artist: artist,
        grey: library.greyOfArtist(artist.id).length,
        greyAlbums: library.greyOnlyAlbums(artist.id),
        depth: n.depth,
        expanded: widget.expanded,
        onTap: _toggle,
        onLongPress: () => _list.onArtistMenu(artist),
      ),
      AlbumNode(:final album) => _AlbumTile(
        album: album,
        grey: library.greyOfAlbum(album).length,
        download: _list.onDownload?.call(
          library.greyOfAlbum(album),
          album.trackCount ?? 0,
        ),
        depth: n.depth,
        expanded: widget.expanded,
        onTap: _toggle,
        onLongPress: () => _list.onAlbumMenu(album),
      ),
      TrackNode(:final track) => SizedBox(
        height: TrackRow.heightOf(context),
        child: LiveTrackRow(
          id: n.key,
          track: track,
          depth: n.depth,
          inAlbum: true,
          player: _list.player,
          selection: _list.selection,
          onPlay: () => _list.onPlayTrack(track, n.context),
          onMenu: () => _list.onTrackMenu(track),
          onGrey: () => _list.onGreyTrack(track),
          coming: _list.coming,
          onComing: _list.onComing,
        ),
      ),
      PlaylistNode(:final playlist) => _PlaylistTile(
        playlist: playlist,
        cover: _list.controller.covers[playlist.id] ?? const [],
        onTap: () => _list.playlists.open(widget.page, playlist),
        onMenu: (card) =>
            _list.playlists.rowMenu(widget.page, playlist, card: card),
        onPlay: () => _list.playlists.play(widget.page, playlist),
        onShuffle: () =>
            _list.playlists.play(widget.page, playlist, shuffle: true),
      ),
    };
  }
}

/// How large an artist's picture is.
const _picture = 40.0;

/// The colour of a row that opens, once it is open.
Color _accentOf(BuildContext context, BrowseNode n) {
  final palette = CategoryPalette.of(context);
  return switch (n) {
    // Per-genre hues only in Multi-Color; otherwise the category colour.
    GenreNode(:final genre) when palette.style == CategoryStyle.multi =>
      context.tones.ink(genreColor(genre.name)),
    GenreNode() => palette.genre,
    ArtistNode() => palette.artist,
    AlbumNode() || TrackNode() => palette.album,
    PlaylistNode() => palette.playlist,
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

  /// Opening, the rows are there halfway, and the line that joins them runs
  /// on down ([TreeLines]).
  late final _unfolded = _size.drive(
    CurveTween(curve: const Interval(0, .52, curve: Tokens.curveIn)),
  );
  late final _line = _size.drive(
    CurveTween(curve: const Interval(.1, 1, curve: Curves.easeOutQuad)),
  );
  late final _closing = ReverseAnimation(_eased);
  final _block = GlobalKey();

  /// The fold under way. One from before this list was shown is over.
  Fold? _fold;

  /// Where each row is in the list, by its key, for [_placed] and [_shift].
  Map<String, int> _places = const {};
  List<BrowseNode>? _placed;
  (int, int)? _shift;

  /// No row is lower than this.
  static const _least = 48.0;

  @override
  void initState() {
    super.initState();
    _size = AnimationController(vsync: this)..addStatusListener(_done);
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
    _size
      ..duration = fold.open ? TreeReveal.opening : TreeReveal.closing
      ..forward(from: 0);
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
    // Rows are found again by who they are, wherever they moved to: they are
    // kept, with their pictures, not made anew.
    final (moved, by) = fold == null || at < 0
        ? (rows.length, 0)
        : (at + 1 + (fold.open ? fold.rows.length : 0), at + 2);
    if (!identical(rows, _placed) || (moved, by) != _shift) {
      _placed = rows;
      _shift = (moved, by);
      _places = {
        for (var i = 0; i < rows.length; i++)
          if (by == 0 || i <= at)
            rows[i].key: i
          else if (i >= moved)
            rows[i].key: i - moved + by,
      };
    }
    int? place(Key key) => key is ValueKey<String> ? _places[key.value] : null;
    // Unchanged below the opened row, so its place in the list holds.
    if (fold == null || at < 0) {
      return ListView.builder(
        padding: widget.padding,
        itemCount: rows.length,
        findChildIndexCallback: place,
        itemBuilder: (context, i) => widget.row(rows[i]),
      );
    }
    final closing = _closing;
    final fits = (MediaQuery.sizeOf(context).height / _least).ceil();
    // Those being opened are in the rows already; those being closed aren't.
    final skip = fold.open ? fold.rows.length : 0;
    return ListView.builder(
      padding: widget.padding,
      itemCount: rows.length - skip + 1,
      findChildIndexCallback: place,
      itemBuilder: (context, i) => i <= at
          ? widget.row(rows[i])
          : i == at + 1
          ? IgnorePointer(
              ignoring: !fold.open,
              child: SizeTransition(
                sizeFactor: fold.open ? _unfolded : closing,
                alignment: Alignment.topCenter,
                child: TreeReveal(
                  line: fold.open ? _line : closing,
                  block: _block,
                  child: Column(
                    key: _block,
                    children: [
                      for (final r in fold.rows.take(fits)) widget.row(r),
                    ],
                  ),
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
    required this.genre,
    required this.accent,
    required this.expanded,
    required this.onTap,
    required this.onPlay,
  });

  final GenreRow genre;
  final Color accent;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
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
      trailing: [
        IconButton(
          icon: const Icon(Icons.play_arrow_rounded, size: 20),
          color: accent.withValues(alpha: 0.85),
          tooltip: 'Play ${genre.name}',
          onPressed: onPlay,
        ),
      ],
      onTap: onTap,
    );
  }
}

class _ArtistTile extends StatelessWidget {
  const _ArtistTile({
    required this.artist,
    required this.depth,
    required this.expanded,
    required this.onTap,
    required this.onLongPress,
    this.grey = 0,
    this.greyAlbums = 0,
  });

  final ArtistRow artist;

  /// Songs of the artist this phone has no file of, and the albums that are
  /// only such songs.
  final int grey, greyAlbums;
  final VoidCallback onLongPress;
  final int depth;
  final bool expanded;
  final VoidCallback onTap;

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
          : LibraryPicture(pictures[artist.id], size: _picture, artist: true),
      accent: palette.artist,
      indent: depth * TreeLines.step,
      title: artist.displayName,
      titleLines: 3,
      subtitle: _withGrey(
        '${(artist.albumCount ?? 0) + greyAlbums} albums  ·  '
        '${(artist.trackCount ?? 0) + grey} tracks',
        grey,
        artist.trackCount ?? 0,
      ),
      expanded: expanded,
      trailing: const [],
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

class _AlbumTile extends StatelessWidget {
  const _AlbumTile({
    required this.album,
    required this.depth,
    required this.expanded,
    required this.onTap,
    required this.onLongPress,
    this.grey = 0,
    this.download,
  });

  final AlbumRow album;

  /// Songs of the album this phone has no file of.
  final int grey;
  final Widget? download;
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
      indent: depth * TreeLines.step,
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
      trailing: [?download],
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
    required this.playlist,
    required this.cover,
    required this.onTap,
    required this.onMenu,
    required this.onPlay,
    required this.onShuffle,
  });

  final PlaylistRow playlist;
  final List<Track> cover;
  final VoidCallback onTap;

  /// Held; with the card, which the menu grows out of.
  final void Function(BuildContext card) onMenu;
  final VoidCallback onPlay;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    final accent = playlistAccent(context, playlist.color);
    final smart = SmartRule.decode(playlist.rule);
    final has = playlist.present > 0;
    // An index card: a big cover, the name and its size, and Play/Shuffle
    // right beside them. One that makes itself has a small sign before its
    // size.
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
          onLongPress: () => onMenu(context),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                PlaylistCover(
                  id: playlist.id,
                  tracks: cover,
                  accent: accent,
                  size: 88,
                  icon: smart == null
                      ? CategoryIcons.playlist
                      : smartIcon(smart.kind),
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
                      Row(
                        children: [
                          if (smart != null) ...[
                            Icon(
                              smartIcon(smart.kind),
                              size: 13,
                              color: accent,
                              semanticLabel: smart.describe(''),
                            ),
                            const SizedBox(width: 5),
                          ],
                          Flexible(
                            child: Text(
                              playlistSubtitle(playlist),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.tones.dim,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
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
/// (CREATE PLAYLIST) or "No genres found."
class _EmptyBrowse extends StatelessWidget {
  const _EmptyBrowse({
    required this.icon,
    required this.accent,
    required this.title,
    required this.body,
    this.actionIcon,
    this.actionLabel = '',
    this.onAction,
  });
  final IconData icon;
  final Color accent;
  final String title;
  final String body;
  final IconData? actionIcon;
  final String actionLabel;

  /// With the button, for what grows out of it.
  final void Function(BuildContext button)? onAction;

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
        if (onAction != null) ...[
          const SizedBox(height: 22),
          Builder(
            builder: (button) => FilledButton.icon(
              onPressed: () => onAction!(button),
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: Tokens.onAccent(accent),
                minimumSize: const Size(180, 44),
              ),
              icon: Icon(actionIcon, size: 18),
              label: Text(actionLabel),
            ),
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
