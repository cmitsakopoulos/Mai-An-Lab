import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/db_worker.dart';
import '../core/text_fold.dart';
import '../data/browse_queries.dart';
import '../data/library_repository.dart';
import 'library_controller.dart';
import 'm3u.dart';
import 'playlist_undo.dart';
import 'smart_playlists.dart';
import 'smart_playlists.dart' as smart show extendWalk;
import 'track_query.dart';

/// The Library tab's views. Bar order and the initial view follow library.py
/// (`_visible_view_modes`, `__init__`).
enum LibraryView {
  playlists('Playlists'),
  genres('Genres'),
  artists('Artists'),
  albums('Albums'),
  tracks('Tracks');

  const LibraryView(this.label);
  final String label;

  /// The ported views among config's [visible] ones (library.py mode
  /// names), in bar order; Tracks when none is left.
  static List<LibraryView> fromConfig(List<String> visible) {
    final out = [
      for (final m in visible)
        for (final v in values)
          if (v.name == m) v,
    ];
    return out.isEmpty ? const [LibraryView.tracks] : out;
  }

  /// library.py's starting view: the first shown of tracks, albums, artists,
  /// genres, playlists.
  static LibraryView initial(List<LibraryView> shown) => [
    tracks,
    albums,
    artists,
    genres,
    playlists,
  ].firstWhere(shown.contains, orElse: () => shown.first);
}

/// Artists tab sort (library.py `_open_sort_menu`).
enum ArtistSort {
  name('Artist (A–Z)'),
  tracks('Most Tracks'),
  albums('Most Albums');

  const ArtistSort(this.label);
  final String label;
}

/// Genres tab sort.
enum GenreSort {
  name('Genre (A–Z)'),
  tracks('Most Tracks'),
  albums('Most Albums'),
  artists('Most Artists');

  const GenreSort(this.label);
  final String label;
}

/// The one-shot sorts of a playlist's ⋯ menu.
enum PlaylistOrder {
  title('Title'),
  artist('Artist'),
  album('Album'),
  added('Date added'),
  duration('Length'),
  reverse('Reverse current order');

  const PlaylistOrder(this.label);
  final String label;

  int compare(Track a, Track b) {
    int text(String x, String y) => x.toLowerCase().compareTo(y.toLowerCase());
    return switch (this) {
      title => text(a.title, b.title),
      artist =>
        text(a.artist, b.artist) != 0
            ? text(a.artist, b.artist)
            : text(a.album, b.album) != 0
            ? text(a.album, b.album)
            : (a.trackNum ?? 0).compareTo(b.trackNum ?? 0),
      album =>
        text(a.album, b.album) != 0
            ? text(a.album, b.album)
            : (a.trackNum ?? 0).compareTo(b.trackNum ?? 0),
      added => (b.addedDate ?? 0).compareTo(a.addedDate ?? 0),
      duration => a.duration.compareTo(b.duration),
      reverse => 0,
    };
  }
}

/// Playlists tab sort (db_manager `get_all_playlists`). Flet coerces the
/// shared sort to "date" on entering the tab unless it is already "name" or
/// "date", which makes Date Created the usual start.
enum PlaylistSort {
  name('Name (A–Z)'),
  date('Date Created');

  const PlaylistSort(this.label);
  final String label;
}

/// One row of the Genres / Artists / Albums / Playlists tree (library.py's flat list
/// with `depth`): a genre opens onto its artists, an artist onto its albums,
/// an album onto its tracks.
sealed class BrowseNode {
  const BrowseNode(this.key, this.depth);

  /// Unique within the tree; a child's key extends its parent's with '/'.
  final String key;
  final int depth;
}

final class GenreNode extends BrowseNode {
  const GenreNode(super.key, super.depth, this.genre);
  final GenreRow genre;
}

final class ArtistNode extends BrowseNode {
  const ArtistNode(super.key, super.depth, this.artist, {this.genre});
  final ArtistRow artist;

  /// Set under a genre: only the artist's albums in that genre open.
  final String? genre;
}

final class AlbumNode extends BrowseNode {
  const AlbumNode(super.key, super.depth, this.album);
  final AlbumRow album;
}

final class TrackNode extends BrowseNode {
  const TrackNode(super.key, super.depth, this.track, this.context);
  final Track track;

  /// The album the row sits in: tapping plays it from this track
  /// (`source=("album", …)`).
  final List<Track> context;
}

/// A playlist row. Playlists open as their own page (playlist_page.dart),
/// not inline, so this row never expands.
final class PlaylistNode extends BrowseNode {
  const PlaylistNode(super.key, super.depth, this.playlist);
  final PlaylistRow playlist;
}

/// A row that was opened onto [rows], or closed over them.
class Fold {
  const Fold(this.key, this.rows, {required this.open});
  final String key;
  final List<BrowseNode> rows;
  final bool open;
}

/// State for the Albums, Artists and Genres views. The Tracks view stays in
/// [LibraryController], which also owns the shared search box: this listens
/// to it.
///
/// Rows come from db_manager's queries in their SQL order (see
/// browse_queries.dart). Search runs in memory, with the Tracks view's
/// semantics: every word, accent-blind; an album or artist also matches
/// through its tracks, as Flet's FTS subquery does; then the same
/// closest-match fallback.
class BrowseController extends ChangeNotifier {
  BrowseController(this.library, {required this.views})
    : view = LibraryView.initial(views) {
    library.addListener(_onLibrary);
    _onLibrary();
  }

  final LibraryController library;
  PlaylistUndo? playlistUndo;

  /// The views the bar shows.
  List<LibraryView> views;
  LibraryView view;

  /// Settings → Appearance changed which views show (Flet rebuilds the UI,
  /// `restart_ui`). The open view stays when it is still shown.
  void setViews(List<LibraryView> shown) {
    if (listEquals(shown, views)) return;
    views = shown;
    if (views.contains(view)) {
      notifyListeners();
    } else {
      view = LibraryView.initial(views);
      _reset();
    }
  }

  ArtistSort artistSort = ArtistSort.name;
  GenreSort genreSort = GenreSort.name;
  PlaylistSort playlistSort = PlaylistSort.date;

  /// Top-level rows after the search, then the expanded children: what the
  /// list shows. Empty in the Tracks view.
  List<BrowseNode> rows = const [];

  /// Top-level rows shown, and in all.
  int shown = 0;
  int total = 0;
  bool closestMatch = false;
  bool loading = false;
  String? error;

  // Top-level lists by sort mode, each row with its folded search key.
  final _albums = <String, List<(AlbumRow, String)>>{};
  final _artists = <String, List<(ArtistRow, String)>>{};
  final _genres = <String, List<(GenreRow, String)>>{};
  final _playlists = <String, List<(PlaylistRow, String)>>{};

  List<BrowseNode> _top = const [];
  final Set<String> _expanded = {};
  final Map<String, List<BrowseNode>> _children = {};

  /// The row each child is under.
  final Map<String, BrowseNode> _parents = {};
  final Set<String> _toggling = {};

  /// Bumped whenever the visible tree is rebuilt from scratch (view, sort or
  /// search changed), so a late expansion doesn't land in the new tree.
  int _generation = 0;
  String? _query;
  LibrarySort? _trackSort;
  bool _opened = false;
  int _dataGeneration = 0;

  bool isExpanded(BrowseNode n) => _expanded.contains(n.key);

  /// The rows [n] is under, the outermost first, each with whether it has
  /// more rows further down than the one [n] is in.
  List<(BrowseNode, {bool goesOn})> above(BrowseNode n) {
    final out = <(BrowseNode, {bool goesOn})>[];
    for (var at = n; _parents[at.key] != null;) {
      final parent = _parents[at.key]!;
      out.add((parent, goesOn: _children[parent.key]?.last.key != at.key));
      at = parent;
    }
    return out.reversed.toList();
  }

  /// Whether [n], once opened, has anything under it.
  bool hasRows(BrowseNode n) => _children[n.key]?.isNotEmpty ?? false;

  /// The row last opened or closed, for the list to show it happening. Null
  /// once the rows changed for any other reason.
  Fold? lastFold;

  /// Moves when the rows are a new list to be read from its top (another
  /// search or order). Until then each view keeps its place.
  int listing = 0;

  /// Each view keeps its open rows and its place.
  void setView(LibraryView v) {
    if (v == view) return;
    view = v;
    _reset(keepOpen: true);
  }

  void setArtistSort(ArtistSort s) {
    if (s == artistSort) return;
    artistSort = s;
    listing++;
    _reset();
  }

  void setGenreSort(GenreSort s) {
    if (s == genreSort) return;
    genreSort = s;
    listing++;
    _reset();
  }

  void setPlaylistSort(PlaylistSort s) {
    if (s == playlistSort) return;
    playlistSort = s;
    listing++;
    _reset();
  }

  /// library.py `_toggle_node`: open a row onto its children (loaded once),
  /// or close it and everything under it.
  Future<void> toggle(BrowseNode n) async {
    if (n is TrackNode || n is PlaylistNode) return;
    if (_expanded.remove(n.key)) {
      _expanded.removeWhere((k) => k.startsWith('${n.key}/'));
      final under = _under(n);
      _flatten();
      lastFold = Fold(n.key, under, open: false);
      notifyListeners();
      return;
    }
    if (!_toggling.add(n.key)) return;
    final gen = _generation;
    try {
      if (!_children.containsKey(n.key)) await _fill(n);
      if (gen != _generation) return;
      _expanded.add(n.key);
      _flatten();
      lastFold = Fold(n.key, _under(n), open: true);
      notifyListeners();
    } catch (e) {
      debugPrint('library: could not open ${n.key}: $e');
    } finally {
      _toggling.remove(n.key);
    }
  }

  /// An album's tracks in disc order (`get_tracks_by_album`).
  Future<List<Track>> albumTracks(AlbumRow a) async => [
    ...?(await library.repository?.tracksByAlbum(
      a.title,
      a.artist,
    ))?.where(a.has),
  ];

  /// [albumTracks] with the album's songs this phone streams, in order.
  Future<List<Track>> albumSongs(AlbumRow a) async =>
      _inOrder([...await albumTracks(a), ...library.greyOfAlbum(a)]);

  /// Stable: a file here before a streamed song of the same number.
  static List<Track> _inOrder(List<Track> songs) {
    if (songs.every((t) => t.onPhone)) return songs;
    int no(Track t) => t.trackNum ?? 1 << 30;
    final at = {for (final (i, t) in songs.indexed) t: i};
    return songs..sort((a, b) {
      final c = no(a).compareTo(no(b));
      return c != 0 ? c : at[a]!.compareTo(at[b]!);
    });
  }

  /// A genre's songs, here and streamed, newest first
  /// (`get_tracks_by_genre`): what its play button queues.
  Future<List<Track>> genreTracks(String genre) async {
    final repo = library.repository;
    if (repo == null) return const [];
    final here = await repo.tracksByGenre(genre);
    final away = await repo.greyInGenre(genre);
    if (away.isEmpty) return here;
    return [...here, ...away]
      ..sort((a, b) => (b.addedDate ?? 0).compareTo(a.addedDate ?? 0));
  }

  // ── internals ───────────────────────────────────────────────────────────

  /// The rows showing under [n].
  List<BrowseNode> _under(BrowseNode n) {
    final start = rows.indexWhere((r) => r.key == n.key) + 1;
    if (start == 0) return const [];
    var end = start;
    while (end < rows.length && rows[end].key.startsWith('${n.key}/')) {
      end++;
    }
    return rows.sublist(start, end);
  }

  void _onLibrary() {
    var changed = false;
    if (library.query != _query) {
      _query = library.query;
      listing++;
      changed = true; // Flet collapses everything on every keystroke.
    }
    // Albums share the Tracks view's sort, as in Flet.
    if (library.sort != _trackSort) {
      _trackSort = library.sort;
      listing++;
      if (view == LibraryView.albums) changed = true;
    }
    if (library.repository != null && !_opened) {
      _opened = true;
      changed = true;
    }
    // A scan changed the rows: what was cached is stale.
    if (library.dataGeneration != _dataGeneration) {
      _dataGeneration = library.dataGeneration;
      _albums.clear();
      _artists.clear();
      _genres.clear();
      _playlists.clear();
      _children.clear();
      _parents.clear();
      changed = true;
    }
    if (changed) {
      _playlistGeneration = library.playlistGeneration;
      _reset();
    } else if (library.playlistGeneration != _playlistGeneration) {
      // Edited on the Mac: reload the listing, keeping what is open.
      _playlistGeneration = library.playlistGeneration;
      unawaited(_playlistsChanged());
      notifyListeners();
    }
  }

  int _playlistGeneration = 0;

  void _reset({bool keepOpen = false}) {
    _generation++;
    lastFold = null;
    if (!keepOpen) _expanded.clear();
    if (view == LibraryView.tracks) {
      rows = const [];
      notifyListeners();
      return;
    }
    _refresh(_generation);
  }

  Future<void> _refresh(int gen) async {
    final repo = library.repository;
    if (repo == null || _disposed) return;
    loading = true;
    try {
      switch (view) {
        case LibraryView.albums:
          final sort = library.sort.name;
          final list = _albums[sort] ??= [
            for (final a in await repo.allAlbums(sort))
              (a, fold('${a.title ?? ''}\u0000${a.artist ?? ''}')),
          ];
          if (gen != _generation) return;
          _top = _filter(
            list,
            matchedIds: (w) => library.idsWithMatchingTracks(w),
            id: (a) => a.id,
            fields: (a) => [a.title ?? '', a.artist ?? ''],
            node: (a) => AlbumNode('al\u0001${a.id}', 0, a),
          );
        case LibraryView.artists:
          final sort = artistSort.name;
          final list = _artists[sort] ??= [
            for (final a in await repo.allArtists(sort))
              (a, fold(a.name ?? '')),
          ];
          if (gen != _generation) return;
          _top = _filter(
            list,
            matchedIds: (w) => library.idsWithMatchingTracks(w, byArtist: true),
            id: (a) => a.id,
            fields: (a) => [a.name ?? ''],
            node: (a) => ArtistNode('a\u0001${a.id}', 0, a),
          );
        case LibraryView.genres:
          final sort = genreSort.name;
          final list = _genres[sort] ??= [
            for (final g in await repo.allGenres(sort)) (g, fold(g.name)),
          ];
          if (gen != _generation) return;
          _top = _filter(
            list,
            fields: (g) => [g.name],
            node: (g) => GenreNode('g\u0001${g.name}', 0, g),
          );
        case LibraryView.playlists:
          final sort = playlistSort.name;
          final list = _playlists[sort] ??= [
            for (final p in await repo.allPlaylists(sort))
              (p, fold(p.name ?? '')),
          ];
          if (gen != _generation) return;
          covers = await repo.playlistCoverTracks();
          if (gen != _generation) return;
          _top = _filter(
            list,
            fields: (p) => [p.name ?? ''],
            node: (p) => PlaylistNode('p\u0001${p.id}', 0, p),
          );
        case LibraryView.tracks:
          return;
      }
      // Rows left open across a reload (a playlist edited) open again.
      for (final n in _top) {
        if (_expanded.contains(n.key) && !_children.containsKey(n.key)) {
          await _fill(n);
          if (gen != _generation) return;
        }
      }
      error = null;
    } catch (e) {
      if (gen != _generation) return;
      error = '$e';
      _top = const [];
      total = 0;
    } finally {
      if (gen == _generation) loading = false;
    }
    lastFold = null;
    _flatten();
    notifyListeners();
  }

  List<BrowseNode> _filter<T>(
    List<(T, String)> list, {
    Set<int> Function(List<String> words)? matchedIds,
    int Function(T)? id,
    required List<String> Function(T) fields,
    required BrowseNode Function(T) node,
  }) {
    total = list.length;
    final (hits, closest) = searchRows(
      list,
      library.query,
      fields: fields,
      matchedIds: matchedIds,
      id: id,
    );
    closestMatch = closest;
    shown = hits.length;
    return [for (final r in hits) node(r)];
  }

  Future<void> _fill(BrowseNode n) async {
    final rows = _children[n.key] = await _load(n);
    for (final c in rows) {
      _parents[c.key] = n;
    }
  }

  Future<List<BrowseNode>> _load(BrowseNode n) async {
    final repo = library.repository;
    if (repo == null) return const [];
    final d = n.depth + 1;
    switch (n) {
      case GenreNode(:final genre):
        return [
          for (final a in await repo.artistsByGenre(genre.name))
            ArtistNode('${n.key}/a\u0001${a.id}', d, a, genre: genre.name),
        ];
      case ArtistNode(:final artist, :final genre):
        return [
          for (final a in await repo.albumsByArtist(artist.name, genre: genre))
            AlbumNode('${n.key}/al\u0001${a.id}', d, a),
        ];
      case AlbumNode(:final album):
        final songs = await albumSongs(album);
        return [
          for (final t in songs)
            TrackNode('${n.key}/t\u0001${t.id}', d, t, songs),
        ];
      case TrackNode() || PlaylistNode():
        return const [];
    }
  }

  void _flatten() {
    final out = <BrowseNode>[];
    void add(BrowseNode n) {
      out.add(n);
      if (!_expanded.contains(n.key)) return;
      for (final c in _children[n.key] ?? const <BrowseNode>[]) {
        add(c);
      }
    }

    for (final n in _top) {
      add(n);
    }
    rows = out;
  }

  // ── playlists ────────────────────────────────────────────────────────────
  // Every write returns an error message, or null when it worked, and
  // reloads the listing. [playlistRevision] moves on each change (here or
  // from the Mac) so an open playlist page reloads too.

  /// Each playlist's cover tracks (up to four albums), for the mosaics.
  Map<int, List<Track>> covers = const {};

  /// Bumped whenever any playlist may have changed.
  int playlistRevision = 0;

  /// The playlists, by name, for the Add to Playlist sheet.
  Future<List<PlaylistRow>> playlistsByName() async =>
      await library.repository?.allPlaylists('name') ?? const [];

  /// One playlist as listed now, or null when it is gone.
  Future<PlaylistRow?> playlist(int id) async =>
      library.repository?.playlist(id);

  /// The playlist's songs still in the library, here and streamed, in order.
  Future<List<Track>> playlistTracks(int id) async =>
      await library.repository?.songsInPlaylist(id) ?? const [];

  /// The playlist's rows whose file has left the library.
  Future<List<String>> missingPaths(int id) async =>
      await library.repository?.missingPlaylistPaths(id) ?? const [];

  /// `create_playlist` (+ `add_track_to_playlist` for [paths]). Returns the
  /// new id, or the error.
  Future<(int?, String?)> createPlaylist(
    String name, {
    List<String> paths = const [],
    String? rule,
  }) async {
    final repo = library.repository;
    if (repo == null) return (null, 'The library is not open.');
    try {
      final id = await repo.createPlaylist(name);
      if (rule != null) await repo.setPlaylistRule(id, rule);
      if (paths.isNotEmpty) await repo.addTracksToPlaylist(id, paths);
      await _playlistsChanged();
      return (id, null);
    } catch (e) {
      return (null, _err(e));
    }
  }

  Future<String?> addToPlaylist(int id, List<String> paths) =>
      _playlistWrite((r) => r.addTracksToPlaylist(id, paths));

  /// A playlist was changed in its Edit.
  Future<void> playlistEdited() => _playlistsChanged();

  Future<String?> deletePlaylist(int id) =>
      _playlistWrite((r) => r.deletePlaylist(id));

  Future<String?> removeFromPlaylist(int id, String path) =>
      _playlistWrite((r) => r.removeTrackFromPlaylist(id, path));

  Future<String?> removeManyFromPlaylist(int id, List<String> paths) =>
      _playlistWrite((r) => r.removeTracksFromPlaylist(id, paths));

  /// The playlist's present tracks in [paths]' order; the missing rows
  /// follow, as they were.
  Future<String?> reorderPlaylist(int id, List<String> paths) =>
      _playlistWrite((r) => r.reorderPlaylist(id, paths));

  /// Undo of a removal: [paths] go back, then the whole playlist takes
  /// [order] (what it was before).
  Future<String?> restoreToPlaylist(
    int id,
    List<String> paths,
    List<String> order,
  ) => _playlistWrite((r) async {
    await r.addTracksToPlaylist(id, paths);
    await r.reorderPlaylist(id, order);
  });

  Future<String?> removeMissing(int id) =>
      _playlistWrite((r) => r.removeMissingFromPlaylist(id));

  /// One-shot sort: the order is written once, so later edits keep it.
  Future<String?> sortPlaylist(
    int id,
    PlaylistOrder by, {
    bool reverse = false,
  }) async {
    final tracks = [...await playlistTracks(id)];
    if (by != PlaylistOrder.reverse) tracks.sort(by.compare);
    final order = [for (final t in tracks) t.playPath];
    return reorderPlaylist(
      id,
      by == PlaylistOrder.reverse || reverse ? order.reversed.toList() : order,
    );
  }

  /// A plain copy (the rule isn't copied). Returns the new id and name.
  Future<(int?, String?, String?)> duplicatePlaylist(PlaylistRow p) async {
    final repo = library.repository;
    if (repo == null) return (null, null, 'The library is not open.');
    try {
      final name = await repo.freePlaylistName('${p.displayName} copy');
      final id = await repo.duplicatePlaylist(p.id, name);
      await _playlistsChanged();
      return (id, name, null);
    } catch (e) {
      return (null, null, _err(e));
    }
  }

  /// A smart playlist is a plain one again: its songs stay as they are.
  Future<String?> makePlain(int id) =>
      _playlistWrite((r) => r.setPlaylistRule(id, null));

  // ── smart playlists ──────────────────────────────────────────────────────

  /// A new smart playlist, filled at once. Returns its id, or the error.
  Future<(int?, String?)> createSmart(
    String name,
    SmartRule rule, {
    String? color,
  }) async {
    final repo = library.repository;
    if (repo == null) return (null, 'The library is not open.');
    final List<String> paths;
    try {
      paths = await resolveSmartRule(rule, repo, library.stations);
    } catch (e) {
      return (null, _err(e));
    }
    if (paths.isEmpty) {
      return (null, 'Nothing matches yet, so the playlist would be empty.');
    }
    final (id, err) = await createPlaylist(
      name,
      paths: paths,
      rule: rule.encode(),
    );
    if (id != null && color != null) {
      await _playlistWrite((r) => r.updatePlaylist(id, color: color));
    }
    return (id, err);
  }

  /// Refill a smart playlist from its rule. Quiet when nothing changed.
  /// [rule] replaces the stored one (a new size, say).
  Future<String?> refreshSmart(
    int id,
    SmartRule rule, {
    bool save = false,
  }) async {
    final repo = library.repository;
    if (repo == null) return 'The library is not open.';
    try {
      final paths = await resolveSmartRule(rule, repo, library.stations);
      if (save) await repo.setPlaylistRule(id, rule.encode());
      final changed = await repo.replacePlaylistTracks(id, paths);
      if (changed || save) await _playlistsChanged();
      return null;
    } catch (e) {
      return _err(e);
    }
  }

  /// A live playlist refills itself before it is shown or played.
  Future<void> refreshIfLive(PlaylistRow p) async {
    final rule = SmartRule.decode(p.rule);
    if (rule == null || !rule.live || !library.canWrite) return;
    final err = await refreshSmart(p.id, rule);
    if (err != null) debugPrint('playlists: refresh of ${p.id} failed: $err');
  }

  /// Continue a seed walk past the songs it holds, or with [from] walk on
  /// from one of them (any playlist the user edits). Returns how many came.
  Future<(int, String?)> extendWalk(
    int id,
    SmartRule? rule, {
    int count = 10,
    String? from,
  }) async {
    final repo = library.repository;
    if (repo == null) return (0, 'The library is not open.');
    try {
      final have = [
        ...[for (final t in await playlistTracks(id)) t.playPath],
        ...await missingPaths(id),
      ];
      final more = await smart.extendWalk(
        rule,
        library.stations,
        have: have,
        count: count,
        from: from,
      );
      if (more.isEmpty) return (0, 'No more songs like these were found.');
      final err = await addToPlaylist(id, more);
      return (err == null ? more.length : 0, err);
    } catch (e) {
      return (0, _err(e));
    }
  }

  // ── M3U ──────────────────────────────────────────────────────────────────

  /// Write the playlist as an `.m3u8` into [dir]. Returns the file path.
  Future<(String?, String?)> exportM3u(PlaylistRow p, String dir) async {
    try {
      // A file is what an M3U lists.
      final tracks = [
        for (final t in await playlistTracks(p.id))
          if (t.onPhone) t,
      ];
      final path = await writeM3u(dir, p.displayName, tracks);
      return (path, null);
    } catch (e) {
      return (null, _err(e));
    }
  }

  /// A new playlist from an M3U file. Returns its id, how many entries
  /// matched and how many didn't, or the error.
  Future<(int?, int, int, String?)> importM3u(String file) async {
    final repo = library.repository;
    if (repo == null) return (null, 0, 0, 'The library is not open.');
    try {
      final parsed = await readM3u(file);
      final (paths, unmatched) = matchM3u(parsed, library.allTracks);
      if (paths.isEmpty) {
        return (
          null,
          0,
          unmatched,
          'None of its ${parsed.entries.length} songs are in your library.',
        );
      }
      final name = await repo.freePlaylistName(parsed.name);
      final (id, err) = await createPlaylist(name, paths: paths);
      return (id, paths.length, unmatched, err);
    } catch (e) {
      return (null, 0, 0, _err(e));
    }
  }

  Future<String?> _playlistWrite(
    Future<void> Function(LibraryRepository) write,
  ) async {
    final repo = library.repository;
    if (repo == null) return 'The library is not open.';
    try {
      await write(repo);
    } catch (e) {
      await _playlistsChanged();
      return _err(e);
    }
    await _playlistsChanged();
    return null;
  }

  /// Playlist rows changed: the listing (counts, names, colours, covers) is
  /// reloaded in the Playlists tab, and open pages hear of it.
  Future<void> _playlistsChanged() async {
    _playlists.clear();
    playlistRevision++;
    if (view != LibraryView.playlists) {
      notifyListeners();
      return;
    }
    await _refresh(++_generation);
  }

  static String _err(Object e) => e is DbWorkerException ? e.message : '$e';

  bool _disposed = false;

  @override
  void dispose() {
    library.removeListener(_onLibrary);
    // A query still in flight finds its generation stale and drops out.
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
