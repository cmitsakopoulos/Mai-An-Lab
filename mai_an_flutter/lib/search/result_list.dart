import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/search_groups.dart';

import '../player/queue_store.dart';
import '../soulseek/soulseek_results.dart';
import 'local_search.dart';
import 'search_refine.dart';
import 'search_sources.dart';
import 'stable_order.dart';

/// Flattened visible tree row (used by typed Artists/Albums/Tracks pages).
class SearchTreeRow {
  const SearchTreeRow({required this.item, required this.depth});

  final Map<String, Object?> item;
  final int depth;
}

typedef ResultBuckets = Map<String, List<Map<String, Object?>>>;

ResultBuckets emptyBuckets() => {'track': [], 'album': [], 'artist': []};

/// The results Search shows (5.2 R2): each source's answers for its last
/// query, the sort and filters on them (kept per source in prefs), the
/// view (Tracks / Albums / Artists), what's opened inline, and the visible
/// rows.
class ResultList extends ChangeNotifier {
  ResultList({
    required this.source,
    this.prefs,
    this.soulseekResults,
    this.soulseekTier,
  }) {
    for (final src in kSearchSources) {
      final r = SearchRefine.fromJson(
        prefs?['search_refine_$src'],
        source: src,
      );
      if (!r.isDefault) _refine[src] = r;
    }
  }

  /// The current source.
  final String Function() source;
  final Prefs? prefs;

  /// The running Soulseek search's answers (folder files for the filters).
  final SoulseekResultSet? Function()? soulseekResults;

  final String Function()? soulseekTier;

  bool get _isSoulseek => source() == 'soulseek';

  // ── Per-source answers ─────────────────────────────────────────────────

  final Map<String, ResultBuckets> _cache = {};
  final Map<String, String> _cacheQuery = {};

  /// The current source's answers before the sort and filters.
  ResultBuckets get raw => _cache.putIfAbsent(source(), emptyBuckets);

  /// Replaces [src]'s answers; [query] marks them as complete for it (a
  /// later switch back reuses them).
  void put(String src, ResultBuckets buckets, {String? query}) {
    if (src == 'soulseek') {
      _nodeCache.clear();
      if (buckets.values.every((list) => list.isEmpty)) _chosenMembers.clear();
    }
    _cache[src] = buckets;
    if (query != null) {
      _cacheQuery[src] = query;
    } else {
      _cacheQuery.remove(src);
    }
    notifyListeners();
  }

  /// Marks [src]'s answers complete for [query].
  void markComplete(String src, String query) => _cacheQuery[src] = query;

  bool isFresh(String src, String query) {
    if (_cacheQuery[src] != query) return false;
    final b = _cache[src];
    return b != null && b.values.any((l) => l.isNotEmpty);
  }

  void clearAll() {
    for (final s in _stable.values) {
      s.release();
    }
    _stableMemo.clear();
    _hold = false;
    _refinedMemo.clear();
    _cache.clear();
    _cacheQuery.clear();
    _expanded.clear();
    _loadingNodes.clear();
    _nodeCache.clear();
    _chosenMembers.clear();
    notifyListeners();
  }

  // ── Sort & filters ─────────────────────────────────────────────────────

  final Map<String, SearchRefine> _refine = {};
  final Map<
    String,
    (
      List<Map<String, Object?>>,
      SearchRefine,
      String,
      List<Map<String, Object?>>,
    )
  >
  _refinedMemo = {};

  SearchRefine get refine => _refine[source()] ?? SearchRefine.none;

  SearchRefine refineFor(String src) => _refine[src] ?? SearchRefine.none;

  void setRefine(SearchRefine next) {
    final prev = refine;
    if (identical(prev, next)) return;
    final src = source();
    _refine[src] = next;
    _expanded.clear();
    // The user changed the order or filters: show it as asked.
    for (final s in _stable.values) {
      s.release();
    }
    _stableMemo.clear();
    // Folder children were thinned by the old file filters.
    if (_isSoulseek) _nodeCache.clear();
    final keep = next.toJson();
    if (keep.toString() != prev.toJson().toString()) {
      unawaited(prefs?.set('search_refine_$src', keep));
    }
    notifyListeners();
  }

  /// The text filter belongs to the last search's results: a new search
  /// drops it on every source (sort and other filters stay).
  void clearTextFilters() {
    for (final e in _refine.entries.toList()) {
      if (e.value.text.isNotEmpty) _refine[e.key] = e.value.copyWith(text: '');
    }
  }

  List<Map<String, Object?>> get tracks => _refined('track');
  List<Map<String, Object?>> get albums => _refined('album');
  List<Map<String, Object?>> get artists => _refined('artist');

  bool get hasAnswers => raw.values.any((l) => l.isNotEmpty);

  bool get filteredToNothing =>
      hasAnswers && tracks.isEmpty && albums.isEmpty && artists.isEmpty;

  // ── Soulseek rows that stay put (P3) ─────────────────────────────────

  final Map<String, StableOrder> _stable = {
    'track': StableOrder(),
    'album': StableOrder(),
  };
  bool _hold = false;
  final Map<
    String,
    (List<Map<String, Object?>>, bool, List<Map<String, Object?>>)
  >
  _stableMemo = {};

  /// While true, Soulseek rows already shown keep their place and better
  /// matches wait behind [betterPending] (the search is running, or the
  /// user has scrolled).
  bool get holdOrder => _hold;
  set holdOrder(bool on) {
    if (_hold == on) return;
    _hold = on;
    notifyListeners();
  }

  /// Better Soulseek matches held back in the current view.
  int get betterPending {
    if (!_isSoulseek) return 0;
    activeList; // arranges the current answers first
    return _stable[_viewType]?.pending ?? 0;
  }

  /// "N better matches — show": the plain ranking again.
  void showBetterMatches() {
    for (final s in _stable.values) {
      s.release();
    }
    _stableMemo.clear();
    notifyListeners();
  }

  String get _viewType => switch (_viewMode) {
    SearchViewMode.tracks => 'track',
    SearchViewMode.albums => 'album',
    SearchViewMode.artists => 'artist',
  };

  List<Map<String, Object?>> _refined(String type) {
    final ranked = _ranked(type);
    final stable = _stable[type];
    if (!_isSoulseek || stable == null) return ranked;
    final memo = _stableMemo[type];
    if (memo != null && identical(memo.$1, ranked) && memo.$2 == _hold) {
      return memo.$3;
    }
    final arranged = stable.arrange(ranked, hold: _hold);
    final out = _chosenMembers.isEmpty
        ? arranged
        : [for (final row in arranged) _withChosenMember(row)];
    _stableMemo[type] = (ranked, _hold, out);
    return out;
  }

  List<Map<String, Object?>> _ranked(String type) {
    final list = raw[type]!;
    final r = refine;
    if (list.isEmpty) return list;
    final results = _isSoulseek ? soulseekResults?.call() : null;
    if (r.isDefault && results == null) return list;
    return _rank(
      list,
      r,
      results,
      folders: type == 'album',
      cacheKey: '${source()}:$type',
    );
  }

  List<Map<String, Object?>> _rank(
    List<Map<String, Object?>> list,
    SearchRefine r,
    SoulseekResultSet? results, {
    required bool folders,
    required String cacheKey,
  }) {
    // Each Soulseek publish supplies a fresh list as the files change.
    final tier = results == null ? '' : soulseekTier?.call() ?? '';
    final memo = _refinedMemo[cacheKey];
    if (memo != null &&
        identical(memo.$1, list) &&
        identical(memo.$2, r) &&
        memo.$3 == tier) {
      return memo.$4;
    }
    final out =
        results?.grouped(list, r, folders: folders, tier: tier) ??
        r.apply(list);
    _refinedMemo[cacheKey] = (list, r, tier, out);
    return out;
  }

  final _chosenMembers = <String, String>{};

  void chooseSource(Map<String, Object?> row, int index) {
    final picked = selectGroupSource(row, index);
    _chosenMembers['${row['id']}'] = activeMemberId(picked);
    _nodeCache.clear();
    _stableMemo.clear();
    notifyListeners();
  }

  Map<String, Object?> soulseekSource(Map<String, Object?> row, int index) {
    final picked = selectGroupSource(row, index);
    if (picked['media_type'] == 'album') return picked;
    final file = soulseekResults?.call()?.trackById(activeMemberId(picked));
    return file == null ? picked : {...picked, ...file, 'id': row['id']};
  }

  Map<String, Object?> _withChosenMember(Map<String, Object?> row) {
    final chosen = _chosenMembers[row['id']];
    final sources = row['sources'];
    if (chosen == null || sources is! List) return row;
    final index = sources.indexWhere(
      (s) => s is Map && s['member_id'] == chosen,
    );
    return index < 0 ? row : soulseekSource(row, index);
  }

  /// A Soulseek folder's files that pass the file filters (what opening or
  /// downloading the folder gives).
  List<Map<String, Object?>> soulseekFolderFiles(Map<String, Object?> folder) {
    final files = soulseekResults?.call()?.filesOf(folder) ?? const [];
    final r = refineFor('soulseek');
    if (!r.hasFileFilters && !r.hideOwned) return files;
    return [
      for (final f in files)
        if ((!r.hideOwned || f['is_in_library'] != true) && r.fileMatches(f)) f,
    ];
  }

  /// Keep the selected folder's track order and file paths. Give each
  /// visible file only the alternates from copies of this same release.
  List<Map<String, Object?>> _folderChildren(Map<String, Object?> folder) {
    final files = soulseekFolderFiles(folder);
    final sources = folder['sources'];
    final results = soulseekResults?.call();
    if (sources is! List || sources.length < 2 || results == null) return files;
    final groups = groupTracks([
      for (final peer in sources)
        if (peer is Map && peer['member_id'] is String)
          ...results.filesByMemberId(peer['member_id'] as String),
    ], tier: soulseekTier?.call() ?? '');
    final byId = <String, Map<String, Object?>>{};
    for (final group in groups) {
      final members = group['sources']! as List;
      final index = members.indexWhere(
        (m) => m['username'] == folder['username'],
      );
      if (index < 0) continue;
      final chosen = soulseekSource(group, index);
      byId[activeMemberId(chosen)] = _withChosenMember(chosen);
    }
    return [for (final file in files) byId[file['id']] ?? file];
  }

  // ── View ───────────────────────────────────────────────────────────────

  SearchViewMode _viewMode = SearchViewMode.tracks;
  SearchViewMode get viewMode => _viewMode;

  /// The tabs over the results. Soulseek has no artist objects and is
  /// browsed by folder, so Folders comes first there.
  List<SearchViewMode> get viewModes => _isSoulseek
      ? const [SearchViewMode.albums, SearchViewMode.tracks]
      : const [
          SearchViewMode.tracks,
          SearchViewMode.albums,
          SearchViewMode.artists,
        ];

  String viewModeLabel(SearchViewMode mode) =>
      _isSoulseek && mode == SearchViewMode.albums ? 'Folders' : mode.label;

  void setViewMode(SearchViewMode mode) {
    if (_viewMode == mode) return;
    _viewMode = mode;
    _expanded.clear();
    notifyListeners();
  }

  /// Puts the view on one this source offers (after a source switch), or
  /// on [mode] when given.
  void fitViewMode([SearchViewMode? mode]) {
    if (mode != null) _viewMode = mode;
    if (!viewModes.contains(_viewMode)) _viewMode = viewModes.first;
  }

  List<Map<String, Object?>> get activeList => switch (_viewMode) {
    SearchViewMode.tracks => tracks,
    SearchViewMode.albums => albums,
    SearchViewMode.artists => artists,
  };

  /// Shown / found for the current view, e.g. "120 of 3,400".
  ({int shown, int total}) get counts {
    final results = _isSoulseek ? soulseekResults?.call() : null;
    int n(String type) {
      final list = raw[type]!;
      if (results == null) return list.length;
      if (!refine.hasFilters) return _ranked(type).length;
      return _rank(
        list,
        SearchRefine.none,
        results,
        folders: type == 'album',
        cacheKey: 'total:$type',
      ).length;
    }

    return switch (_viewMode) {
      SearchViewMode.tracks => (shown: tracks.length, total: n('track')),
      SearchViewMode.albums => (shown: albums.length, total: n('album')),
      SearchViewMode.artists => (shown: artists.length, total: n('artist')),
    };
  }

  // ── Opened inline ──────────────────────────────────────────────────────

  final Set<String> _expanded = {};
  final Set<String> _loadingNodes = {};
  final Map<String, List<Map<String, Object?>>> _nodeCache = {};
  final Set<String> _loadingMore = {};

  static String nodeId(Map<String, Object?> item) =>
      '${item['source'] == null ? '' : '${item['source']}:'}${item['media_type'] ?? 'track'}_${item['id'] ?? ''}';

  bool isExpanded(Map<String, Object?> item) =>
      _expanded.contains(nodeId(item));
  bool isLoading(Map<String, Object?> item) =>
      _loadingNodes.contains(nodeId(item));
  bool isLoadingMore(String key) => _loadingMore.contains(key);

  bool hasChildren(String nid) => _nodeCache.containsKey(nid);
  List<Map<String, Object?>>? childrenOf(String nid) => _nodeCache[nid];

  /// Forgets what's open and what was fetched (a new search or source).
  void resetTree() {
    _expanded.clear();
    _loadingNodes.clear();
    _nodeCache.clear();
    _loadingMore.clear();
  }

  void expand(String nid) => _expanded.add(nid);

  /// Closes [nid] and anything open under it.
  void collapse(String nid) {
    _expanded.remove(nid);
    for (final c in _nodeCache[nid] ?? const <Map<String, Object?>>[]) {
      _expanded.remove(nodeId(c));
    }
  }

  void setLoading(String nid, bool loading) =>
      loading ? _loadingNodes.add(nid) : _loadingNodes.remove(nid);

  void setChildren(String nid, List<Map<String, Object?>> children) =>
      _nodeCache[nid] = children;

  /// Returns false when [key] is already loading.
  bool startLoadingMore(String key) => _loadingMore.add(key);
  void endLoadingMore(String key) => _loadingMore.remove(key);

  /// Replaces the "Load more" row [sentinel] under [nid] with [more].
  void replaceSentinel(
    String nid,
    Map<String, Object?> sentinel,
    List<Map<String, Object?>> more,
  ) {
    final existing = _nodeCache[nid];
    if (existing == null) return;
    final idx = existing.indexOf(sentinel);
    if (idx >= 0) existing.replaceRange(idx, idx + 1, more);
  }

  /// Every row of the current view, with anything opened inline under its
  /// row: one list, drawn lazily (5.2 P1, no pages).
  List<SearchTreeRow> visibleRows({bool withGet = false}) {
    final list = activeList;
    if (list.isEmpty) return const [];
    final out = <SearchTreeRow>[];

    void appendWithChildren(Map<String, Object?> item, int depth) {
      out.add(SearchTreeRow(item: item, depth: depth));
      final mType = '${item['media_type'] ?? ''}';
      if (mType != 'artist' && mType != 'album') return;
      final nid = nodeId(item);
      if (!_expanded.contains(nid)) return;
      final children = item['source'] == 'soulseek'
          ? _nodeCache.putIfAbsent(nid, () => _folderChildren(item))
          : _nodeCache[nid];
      if (children == null) return;
      for (final child in children) {
        appendWithChildren(child, depth + 1);
      }
      if (withGet && mType == 'album' && children.isNotEmpty) {
        out.add(
          SearchTreeRow(
            item: {...item, 'media_type': 'get_album', 'album_result': item},
            depth: depth + 1,
          ),
        );
      }
    }

    for (final item in list) {
      appendWithChildren(item, 0);
    }
    return out;
  }
}
