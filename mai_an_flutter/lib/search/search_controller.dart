import 'soulseek_query.dart';
import 'soulseek_query_ui.dart';
import 'package:mai_an_core/formats.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/haptics.dart';
import 'search_result_adapter.dart';
import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../player/queue_store.dart';
import '../settings/config_controller.dart';
import '../sources/source_config.dart';
import '../soulseek/soulseek_engine.dart';
import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_results.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_through_mac.dart';
import 'local_search.dart';
import 'result_list.dart';
import 'result_selection.dart';
import 'search_history.dart';
import 'search_messages.dart';
import 'search_refine.dart';
import 'search_sources.dart';

export 'result_list.dart' show SearchTreeRow;
export 'search_sources.dart'
    show
        kMissingCredsHint,
        kSearchSources,
        sourceDisplayName,
        configuredSourcesFor,
        missingCredentialsFor;

/// Port of `StreamripApp/ui/views/search.py` state & orchestration. Since
/// 5.2 R2 it composes four pieces, each with its own tests:
///
/// - [SearchSources]: which source, which ones are set up, their status;
/// - [ResultList]: per-source answers, sort and filters, view, what's
///   open inline, the visible rows;
/// - [ResultSelection]: multi-select, like the Library's.
///
/// What stays here is running a search (local half and the Soulseek
/// stream), ownership stamps, opening rows and Soulseek downloads.
/// Qobuz and Deezer were removed in 5.3 (docs/archive/PLAN_REMOVE_STREAMING.md).
/// The getters below forward to the pieces so the page reads one object.

const kProgressSearching = 'Searching…';
const kProgressContacting = 'Contacting peers…';

/// Connection progress shown by the toolbar's signal bars.
class SignalState {
  const SignalState({
    this.visible = false,
    this.level = 0,
    this.connected = false,
  });

  final bool visible;
  final int level;
  final bool connected;
}

class SearchTabController extends ChangeNotifier {
  SearchTabController({
    required this.repository,
    this.config,
    this.prefs,
    this.searchHistory,
    this.player,
    this.haptics,
    this.dataDir,
    this.onSnack,
    this.soulseek,
    SoulseekQueryMemory? queryMemory,
  }) : queryMemory = queryMemory ?? SoulseekQueryMemory.shared {
    soulseek?.trySomeoneElse = _trySomeoneElse;
    sources = SearchSources(config: config, prefs: prefs, soulseek: soulseek);
    results = ResultList(
      source: () => sources.selected,
      prefs: prefs,
      soulseekResults: () => _soulseekResults,
      soulseekTier: () => sourceConfig.defaultQuality,
    );
    selection = ResultSelection(fallbackSource: () => sources.selected);
    for (final piece in [sources, results, selection]) {
      piece.addListener(_notify);
    }
    _lastIPhoneMode = soulseek?.iphoneMode;
    _lastRoute = soulseek?.connectedRoute;
    _syncSourceToConfig();
    config?.addListener(_onConfigChanged);
    if (soulseek?.isIPhone == true) soulseek!.addListener(_onIPhoneModeChanged);
  }

  final LibraryRepository? Function() repository;
  final ConfigController? config;
  final Prefs? prefs;
  final SearchHistoryStore? searchHistory;
  final ValueListenable<PlayerController?>? player;
  final Haptics? haptics;
  final String? dataDir;
  final void Function(String message)? onSnack;

  /// The Soulseek session; null leaves Soulseek out of the switch.
  final SoulseekSession? soulseek;

  /// The computer, while linked (5.2 D23): searches go through it when it
  /// is already online on Soulseek and this phone isn't.
  SoulseekThroughMac? Function()? throughMac;

  /// The computer the current Soulseek search runs through, or null.
  SoulseekThroughMac? _via;
  String? _viaSearchId;
  String? get soulseekThrough => _via?.name;

  late final SearchSources sources;
  late final ResultList results;
  late final ResultSelection selection;

  bool _disposed = false;

  // ── Sources ──────────────────────────────────────────────────────────────

  String get _selectedSource => sources.selected;
  String get selectedSource => sources.selected;
  String get sourceLabel => sources.label;
  SourceConfig get sourceConfig => sources.sourceConfig;
  List<String> get configuredSources => sources.configured;
  bool get soulseekAvailable => sources.soulseekAvailable;
  List<String> get switchSources => sources.switchable;
  bool get isSoulseek => sources.isSoulseek;
  ({String text, bool ready}) sourceStatus(String source) =>
      sources.status(source);

  /// "Search as typed" texts and chosen corrections, shared with the Public
  /// Search screen for this app run.
  final SoulseekQueryMemory queryMemory;
  late final _spellingCache = SpellingVocabularyCache(memory: queryMemory);

  /// Soulseek searches tidy the text and offer spellings: every search on
  /// iPhone, and on Android while Soulseek is the source and turned on (a
  /// library-only search keeps the text as it is).
  bool get tidiesQuery =>
      soulseek != null &&
      (soulseek!.isIPhone || (isSoulseek && soulseekAvailable));

  /// The text as typed when the search tidied it, else null. The
  /// field keeps showing it; [activeQuery] is what went to Soulseek.
  String? _typedQuery;
  String? get typedQuery => _typedQuery;

  /// What the Soulseek server received for the search on screen, and
  /// whether "Search as typed" would send different words.
  String _searchedWire = '';
  String get searchedText => _searchedWire;
  bool _offersAsTyped = false;
  bool get offersAsTyped => _offersAsTyped;

  /// "Did you mean?" choices for the search on screen, from names
  /// on this phone. Showing them sends nothing.
  List<SpellingChoice> _spelling = const [];
  List<SpellingChoice> get didYouMean => _spelling;
  SpellingChoice? _chosen;

  /// Why the submitted text could not be searched (no word to look
  /// for). Nothing was sent.
  String? _queryProblem;
  String? get queryProblem => _queryProblem;

  /// Locked files Soulseek peers offered alongside the usable ones shown.
  int _lockedHidden = 0;
  int get lockedHidden => _lockedHidden;
  IPhoneSoulseekMode? _lastIPhoneMode;
  Object? _lastRoute;
  bool _draft = false;
  bool get editingQuery => _draft;
  static const _initialIPhoneMatches = 5;
  int _iphoneLimit = _initialIPhoneMatches;
  List<Map<String, Object?>> get iphoneMatches =>
      _soulseekResults?.ungrouped(folders: false) ?? const [];
  int get iphoneLimit => _iphoneLimit;
  void moreIPhoneMatches() {
    _iphoneLimit += 20;
    _notify();
  }

  void _onIPhoneModeChanged() {
    if (!soulseek!.appVisible && soulseek!.retainsMacConnection) return;
    final mode = soulseek!.iphoneMode;
    final route = soulseek!.connectedRoute;
    final interrupted = _remotePending || soulseekSearching;
    final invalidated =
        interrupted && (!soulseek!.appVisible || !soulseek!.canChooseMode);
    if (_lastIPhoneMode == mode && _lastRoute == route && !invalidated) return;
    // Opening the requested route is part of this submission. All other
    // route changes invalidate the query, including during the Mac probe.
    final opened =
        _lastIPhoneMode == mode &&
        mode == IPhoneSoulseekMode.direct &&
        _lastRoute == null &&
        route != null &&
        _remotePending &&
        !soulseekSearching;
    _lastIPhoneMode = mode;
    _lastRoute = route;
    if (opened) {
      _notify();
      return;
    }
    _cancelSoulseekSearch();
    _soulseekResults = null;
    results.put('soulseek', emptyBuckets());
    if (isSoulseek) {
      exitSelection();
      results.resetTree();
      _remotePending = false;
      _searchProgressVisible = false;
      _searchSummary = null;
      _signal = const SignalState();
      _remoteBlock = null;
      _remoteError = interrupted || (hasActiveQuery && !_draft)
          ? 'Search interrupted. Check the connection and try again.'
          : null;
    }
    _onConfigChanged();
  }

  /// True when Soulseek is turned on and can search.
  bool get hasAnyCredentials => configuredSources.isNotEmpty;

  /// True when the app has a Soulseek session at all.
  bool get remoteEnabled => soulseek != null;

  int _searchId = 0;
  String _activeQuery = '';
  String get activeQuery => _activeQuery;
  bool get hasActiveQuery => _activeQuery.isNotEmpty;

  // ── Results ──────────────────────────────────────────────────────────────

  SearchViewMode get viewMode => results.viewMode;

  /// Per-source result cache: `{'track': [...], 'album': [...], 'artist': [...]}`.
  Map<String, List<Map<String, Object?>>> get cachedResults => results.raw;

  /// The results the page shows: the source's results after the sort and
  /// filters ([refine]).
  List<Map<String, Object?>> get tracks => results.tracks;
  List<Map<String, Object?>> get albums => results.albums;
  List<Map<String, Object?>> get artists => results.artists;

  /// Before the filters: whether the source answered at all.
  bool get hasRemoteResults => results.hasAnswers;

  /// Results exist but the filters hide every one.
  bool get filteredToNothing => results.filteredToNothing;

  SearchRefine get refine => results.refine;
  List<SearchSort> get sortOptions => SearchSort.forSource(_selectedSource);
  void setRefine(SearchRefine next) => results.setRefine(next);
  void setSort(SearchSort sort) => setRefine(refine.copyWith(sort: sort));
  void clearFilters() => setRefine(refine.cleared());

  /// Shown / found for the current view, e.g. "120 of 3,400".
  ({int shown, int total}) get resultCounts => results.counts;

  List<Map<String, Object?>> soulseekFolderFiles(Map<String, Object?> folder) =>
      results.soulseekFolderFiles(folder);

  List<SearchViewMode> get viewModes => results.viewModes;
  String viewModeLabel(SearchViewMode mode) => results.viewModeLabel(mode);
  void setViewMode(SearchViewMode mode) => results.setViewMode(mode);

  /// Every row of the current view (one lazy list, 5.2 P1).
  List<SearchTreeRow> visibleRows({bool withGet = false}) =>
      results.visibleRows(withGet: withGet);

  /// Soulseek: better matches held back so shown rows stay put (P3).
  int get betterMatches => results.betterPending;
  void showBetterMatches() => results.showBetterMatches();

  bool _userScrolled = false;

  /// The page reports whether the results are scrolled away from the top:
  /// then Soulseek rows keep their place even after the search ends.
  void noteScrolled(bool scrolled) {
    if (_userScrolled == scrolled) return;
    _userScrolled = scrolled;
    _syncHold();
  }

  void _syncHold() =>
      results.holdOrder = isSoulseek && (soulseekSearching || _userScrolled);

  bool isNodeExpanded(Map<String, Object?> item) => results.isExpanded(item);
  bool isNodeLoading(Map<String, Object?> item) => results.isLoading(item);

  // ── Local matches ────────────────────────────────────────────────────────

  LocalMatches _localMatches = LocalMatches.empty;
  LocalMatches get localMatches => _localMatches;

  // The local search already reads the library. Reuse its matches so
  // displaying a peer track never issues an individual database query.
  Set<(String, String)> _ownedTracks = const {};
  bool ownsTrack(Map<String, Object?> item) => _ownedTracks.contains((
    '${item['name'] ?? ''}'.toLowerCase(),
    '${item['artist'] ?? ''}'.toLowerCase(),
  ));

  bool _localExpanded = false;
  bool get localExpanded => _localExpanded;

  bool _searchingLocal = false;
  bool get searchingLocal => _searchingLocal;

  void toggleLocalExpanded() {
    _localExpanded = !_localExpanded;
    _notify();
  }

  // ── Remote progress & error ──────────────────────────────────────────────

  bool _remotePending = false;
  bool get remotePending => _remotePending;

  String? _remoteError;
  String? get remoteError => _remoteError;

  /// Why Soulseek refused the search (VPN, notifications…), when it did.
  SoulseekBlock? _remoteBlock;
  SoulseekBlock? get remoteBlock => _remoteBlock;

  /// The source has no account set up (the error says what to add).
  bool _missingCredentials = false;
  bool get missingCredentials => _missingCredentials;

  bool _searchProgressVisible = false;
  bool get searchProgressVisible => _searchProgressVisible;
  String _searchProgressStatus = kProgressSearching;
  String get searchProgressStatus => _searchProgressStatus;
  String _searchProgressDetail = kProgressContacting;
  String get searchProgressDetail => _searchProgressDetail;
  SignalState _signal = const SignalState();
  SignalState get signal => _signal;

  /// The header banner while a search runs (5.2 M2): null when idle.
  SearchMessage? get searchBanner {
    if (!_searchProgressVisible) return null;
    final r = _soulseekResults;
    if (isSoulseek && r != null && soulseekSearching) {
      return soulseekSearchMessage(
        running: true,
        people: r.responseCount,
        files: r.fileCount,
        through: _via?.name,
      );
    }
    final detail = _searchProgressDetail.trim();
    return SearchMessage(
      detail.isEmpty
          ? _searchProgressStatus
          : '$_searchProgressStatus · $detail',
      MessageTone.working,
    );
  }

  /// After a Soulseek search: "Done: 34 people answered" until the next
  /// search (M2).
  SearchMessage? _searchSummary;
  SearchMessage? get searchSummary => _searchSummary;

  // ── Multi-select ─────────────────────────────────────────────────────────

  bool get selectionMode => selection.active;
  int get selectedCount => selection.count;
  List<Map<String, Object?>> get selectedRecords => selection.records;
  String resultKey(Map<String, Object?> r) => selection.keyOf(r);
  static bool isSelectable(Map<String, Object?> r) =>
      ResultSelection.isSelectable(r);
  bool isSelected(Map<String, Object?> r) => selection.contains(r);

  void enterSelection([Map<String, Object?>? r]) {
    if (r != null && !isSelectable(r)) return;
    if (selection.enable(r)) haptics?.trigger('long_press');
  }

  void exitSelection() => selection.exit();

  void toggleSelection(Map<String, Object?> r) {
    if (selection.toggle(r)) haptics?.trigger('select');
  }

  /// Select every selectable result shown.
  void selectAllShown() {
    final added = selection.addAll([for (final row in visibleRows()) row.item]);
    if (added > 0) haptics?.trigger('select');
  }

  // ── Actions ──────────────────────────────────────────────────────────────

  void _onConfigChanged() {
    _syncSourceToConfig();
    _notify();
  }

  void _syncSourceToConfig() {
    final wasSoulseek = isSoulseek;
    if (sources.syncToConfig() && wasSoulseek && !isSoulseek) {
      _cancelSoulseekSearch();
    }
  }

  /// `search.py` `_set_source`: switches source, preserving per-source
  /// caches so switching back to the same query is instant.
  Future<void> setSource(String source) async {
    final src = source.toLowerCase();
    if (!switchSources.contains(src) || src == _selectedSource) return;
    if (src == 'soulseek' && soulseek?.isIPhone == true && !soulseekAvailable) {
      return;
    }
    _cancelSoulseekSearch();
    sources.select(src);
    results.fitViewMode();
    _syncHold();

    exitSelection();
    _searchId++;
    results.resetTree();
    _remoteError = null;
    _remotePending = false;
    _searchProgressVisible = false;

    if (soulseek?.isIPhone == true || _activeQuery.isEmpty || _draft) {
      _notify();
      return;
    }

    if (results.isFresh(src, _activeQuery)) {
      _notify();
      return;
    }

    await search(_activeQuery);
  }

  /// Shows [buckets] as the current source's answers to [query], as if a
  /// search had returned them.
  @visibleForTesting
  void debugShowResults(
    String query,
    Map<String, List<Map<String, Object?>>> buckets,
  ) {
    _activeQuery = query;
    results.put(_selectedSource, buckets, query: query);
    _notify();
  }

  /// Downloads history is an explicit submission for a specific source.
  /// On iPhone, never replay the previous query or silently use another
  /// source when the original session has not been configured.
  Future<bool> searchFromHistory(String query, String source) async {
    final src = source.toLowerCase();
    if (soulseek?.isIPhone == true) {
      if (!switchSources.contains(src) ||
          (src == 'soulseek' && !soulseekAvailable)) {
        return false;
      }
      if (src != _selectedSource) clearSearch();
    }
    await setSource(src);
    if (_disposed || (soulseek?.isIPhone == true && src != _selectedSource)) {
      return false;
    }
    await search(query);
    return true;
  }

  /// Entry point from Library → Long-press → Redownload.
  Future<void> startRedownloadSearch(String query) =>
      search(query, mode: SearchViewMode.tracks);

  void clearSearch() {
    _resetQueryNotes();
    _searchId++;
    _searchSummary = null;
    _cancelSoulseekSearch();
    _soulseekResults = null;
    exitSelection();
    _activeQuery = '';
    _draft = false;
    _localMatches = LocalMatches.empty;
    _ownedTracks = const {};
    _localExpanded = false;
    _searchingLocal = false;
    _remotePending = false;
    _remoteError = null;
    _searchProgressVisible = false;
    _signal = const SignalState();
    results.clearAll();
    _notify();
  }

  /// A draft only searches the device. Editing also invalidates all earlier remote callbacks.
  Future<void> editQuery(String raw) async {
    _resetQueryNotes();
    final id = ++_searchId;
    _activeQuery = raw;
    _draft = true;
    _cancelSoulseekSearch();
    _soulseekResults = null;
    results.clearAll();
    _searchSummary = null;
    _remoteError = null;
    _remotePending = false;
    _searchProgressVisible = false;
    results.resetTree();
    _localMatches = LocalMatches.empty;
    _localExpanded = true;
    _searchingLocal = raw.trim().isNotEmpty;
    exitSelection();
    _notify();
    if (_searchingLocal) await _runLocalSearch(raw.trim(), id);
  }

  /// Runs the search on screen again, as the user last submitted it.
  Future<void> retrySearch() => search(_typedQuery ?? _activeQuery);

  /// "Search as typed": the text exactly as typed, remembered for this app
  /// run so repeating it stays as typed in either screen.
  Future<void> searchAsTyped() async {
    final typed = _typedQuery;
    if (typed == null || !_offersAsTyped) return;
    await search(typed, asTyped: true);
  }

  /// A "Did you mean?" the user tapped: one search for it.
  Future<void> chooseSpelling(SpellingChoice choice) =>
      search(choice.query, choice: choice);

  void _resetQueryNotes() {
    _typedQuery = null;
    _searchedWire = '';
    _offersAsTyped = false;
    _spelling = const [];
    _chosen = null;
    _queryProblem = null;
    _lockedHidden = 0;
  }

  /// Text with nothing to search for: say so and send nothing. Android
  /// still looks in the library, where "M" can be a whole name.
  Future<void> _refuseQuery(String text, String problem) async {
    final id = ++_searchId;
    _cancelSoulseekSearch();
    _soulseekResults = null;
    _resetQueryNotes();
    _queryProblem = problem;
    _searchingLocal = false;
    _searchSummary = null;
    _activeQuery = text;
    _draft = false;
    _remotePending = false;
    _remoteError = null;
    _remoteBlock = null;
    _searchProgressVisible = false;
    _signal = const SignalState();
    _localMatches = LocalMatches.empty;
    exitSelection();
    results.clearAll();
    _notify();
    if (soulseek?.isIPhone == true) return;
    _searchingLocal = true;
    await _runLocalSearch(text, id);
    if (_disposed || _searchId != id || !_localMatches.isNotEmpty) return;
    _localExpanded = true;
    _notify();
  }

  /// Local only: the library's names and earlier choices, never the network.
  Future<void> _loadSpelling(String query, int id) async {
    final repo = repository();
    final vocabulary = await _spellingCache.of(() async => repo?.allTracks());
    if (_disposed || _searchId != id) return;
    final found = spellingChoices(query, vocabulary, memory: queryMemory);
    if (found.isEmpty) return;
    _spelling = found;
    _notify();
  }

  Future<void> search(
    String rawQuery, {
    SearchViewMode? mode,
    bool asTyped = false,
    SpellingChoice? choice,
  }) async {
    var query = rawQuery.trim();
    final tidyHere = tidiesQuery;
    String? typed;
    var wire = '';
    var asTypedOffered = false;
    if (tidyHere && query.isNotEmpty) {
      if (asTyped) queryMemory.keepAsTyped(query);
      // A chosen spelling is searched exactly as shown on its button.
      final t = asTyped || choice != null || queryMemory.asTyped(query)
          ? verbatimSoulseekQuery(query)
          : tidySoulseekQuery(query);
      if (t.problem case final problem?) {
        await _refuseQuery(query, problem);
        return;
      }
      if (t.showsChange) typed = t.original;
      wire = t.wire;
      asTypedOffered = t.offersAsTyped;
      query = t.query;
    }
    if (query.isEmpty) {
      clearSearch();
      return;
    }

    final id = ++_searchId;
    _resetQueryNotes();
    _typedQuery = typed;
    _searchedWire = wire;
    _offersAsTyped = asTypedOffered;
    _chosen = choice;
    if (tidyHere) unawaited(_loadSpelling(query, id));
    _searchSummary = null;
    _remoteBlock = null;
    _missingCredentials = false;
    exitSelection();
    _activeQuery = query;
    results.fitViewMode(mode);
    _draft = false;
    _iphoneLimit = _initialIPhoneMatches;
    // The text filter belongs to the last search's results.
    results.clearTextFilters();
    _localMatches = LocalMatches.empty;
    _ownedTracks = const {};
    _localExpanded = false; // collapsed while Soulseek answers
    _searchingLocal = true;
    _remoteError = null;
    results.resetTree();

    unawaited(searchHistory?.add(query));
    _cancelSoulseekSearch();

    final iphone = soulseek?.isIPhone == true;
    if (iphone) {
      results.put('soulseek', emptyBuckets());
      _soulseekResults = null;
      if (!isSoulseek && soulseek!.connectedRoute != null) {
        unawaited(_runSoulseekSearch(query, id, supplemental: true));
      }
    }
    if (isSoulseek && soulseek != null) {
      _remotePending = true;
      _remoteError = null;
      _searchProgressVisible = true;
      _searchProgressStatus = 'Connecting to Soulseek\u2026';
      _searchProgressDetail = iphone
          ? 'Waiting for peers to answer'
          : 'Checking your VPN';
      _signal = const SignalState(visible: true, level: 1);
      _localExpanded = false;
      _notify();
      final localFuture = _runLocalSearch(query, id);
      await _runSoulseekSearch(query, id);
      await localFuture;
      if (!_disposed &&
          _searchId == id &&
          _localMatches.isNotEmpty &&
          !hasRemoteResults) {
        _localExpanded = true;
        _notify();
      }
      return;
    }

    // Soulseek is off or unavailable: the library half alone, with a hint.
    final hint = kMissingCredsHint['soulseek']!;
    _remotePending = false;
    _remoteError = hint;
    _missingCredentials = true;
    _searchProgressVisible = false;
    _signal = const SignalState();
    results.put(_selectedSource, emptyBuckets());
    _notify();
    await _runLocalSearch(query, id);
    if (!_disposed && _searchId == id && _localMatches.isNotEmpty) {
      _localExpanded = true;
      _notify();
    }
  }

  Future<void> _runLocalSearch(String query, int id) async {
    final repo = repository();
    if (repo == null) {
      if (!_disposed && _searchId == id) {
        _searchingLocal = false;
        _notify();
      }
      return;
    }
    try {
      final matches = await loadLocalMatches(repo, query);
      if (_disposed || _searchId != id) return;
      _localMatches = matches;
      _ownedTracks = {
        for (final track in matches.tracks)
          (track.title.toLowerCase(), track.artist.toLowerCase()),
      };
      _searchingLocal = false;
      _notify();
    } catch (e) {
      debugPrint('Library half of the search failed: $e');
      if (_disposed || _searchId != id) return;
      _searchingLocal = false;
      _notify();
    }
  }

  /// Expand or collapse an artist (fetches albums) or album (fetches tracks).
  Future<void> toggleNode(Map<String, Object?> item) async {
    final mType = '${item['media_type'] ?? ''}';
    if (mType != 'artist' && mType != 'album') return;
    final source = '${item['source'] ?? _selectedSource}';
    if (_disposed || source != _selectedSource) return;
    final nid = ResultList.nodeId(item);
    if (results.isExpanded(item)) {
      // Collapses any expanded descendants too.
      results.collapse(nid);
      _notify();
      return;
    }

    results.expand(nid);
    if (results.hasChildren(nid) || results.isLoading(item)) {
      _notify();
      return;
    }
    // A peer folder's files came with the search: nothing to fetch.
    _notify();
  }

  // ── Soulseek ─────────────────────────────────────────────────────────────

  SoulseekResultSet? _soulseekResults;
  StreamSubscription<SoulseekResponse>? _soulseekSub;
  Timer? _soulseekPublish;
  Completer<void>? _soulseekDone;

  bool _soulseekIncomplete = false;
  bool get soulseekIncomplete => _soulseekIncomplete;
  bool _soulseekPartial = false;
  bool get soulseekPartial => _soulseekPartial;
  DirectSearchControl? _directSearch;
  Timer? _stopTimeout;
  bool get stoppingSoulseek => _directSearch?.requested != null;
  bool _offerSearchRetry = false;
  bool get offerSearchRetry => _offerSearchRetry;
  bool _confirmedEmpty = false;
  bool get confirmedEmpty => _confirmedEmpty;

  void _cancelSoulseekSearch() {
    _soulseekEpoch++;
    _stopTimeout?.cancel();
    _directSearch = null;
    _offerSearchRetry = false;
    _confirmedEmpty = false;
    _soulseekPartial = _soulseekIncomplete = false;
    _via = null;
    _viaSearchId = null;
    _soulseekPublish?.cancel();
    _soulseekPublish = null;
    final sub = _soulseekSub;
    _soulseekSub = null;
    if (sub != null) unawaited(sub.cancel());
    final done = _soulseekDone;
    _soulseekDone = null;
    if (done != null && !done.isCompleted) done.complete();
    _syncHold();
  }

  /// True while Soulseek answers are still arriving.
  bool get soulseekSearching => _soulseekDone != null;

  /// Keep what has arrived and stop listening for more answers.
  void stopSoulseekSearch() {
    final done = _soulseekDone;
    if (done == null) {
      if (soulseek?.isIPhone == true && _remotePending) {
        _cancelSoulseekSearch();
        _remotePending = _searchProgressVisible = false;
        _signal = const SignalState();
        _remoteError = 'Search stopped.';
        _notify();
      }
      return;
    }
    _finishSoulseek(SearchStop.stop);
  }

  void _finishSoulseek(SearchStop reason) {
    final done = _soulseekDone;
    if (done == null || done.isCompleted || stoppingSoulseek) return;
    final control = _directSearch;
    if (control != null) {
      // Stop the producer now. Keep this one subscription until searchDone
      // drains already accepted replies and the final refusal counts.
      final canDrain = control.send != null;
      control.request(reason);
      if (canDrain) {
        _stopTimeout = Timer(const Duration(seconds: 3), () {
          if (!identical(_soulseekDone, done) || done.isCompleted) return;
          control.incomplete = true;
          unawaited(_soulseekSub?.cancel());
          done.complete();
        });
        _notify();
        return;
      }
    }
    unawaited(_soulseekSub?.cancel());
    done.complete();
  }

  /// Peer responses stream in for the search window; the page redraws at
  /// most a few times a second while they do, and the progress card counts
  /// them. Every gate (VPN, notifications, cool-down) is the session's.
  int _soulseekEpoch = 0;
  Future<void> _runSoulseekSearch(
    String query,
    int id, {
    bool supplemental = false,
  }) async {
    final epoch = _soulseekEpoch;
    bool current() => !_disposed && _searchId == id && epoch == _soulseekEpoch;
    final session = soulseek!;
    final Stream<SoulseekResponse> stream;
    DirectSearchControl? control;
    try {
      // Probe once for routing. A new Direct login still runs the separate
      // beforeLogin check in case the account came online in the meantime.
      final mac = session.isConnected ? null : throughMac?.call();
      final viaMac = mac != null && await mac.online();
      if (!current()) return;
      if (viaMac && !session.isConnected) {
        final (macId, macStream) = await mac.search(query);
        stream = macStream;
        if (current()) {
          _via = mac;
          _viaSearchId = macId;
        }
      } else {
        if (session.isIPhone && session.connectedRoute == null) {
          await session.startDirectForSearch();
          if (!current()) return;
        }
        if (session.isIPhone &&
            session.iphoneMode == IPhoneSoulseekMode.direct) {
          control = DirectSearchControl();
        }
        stream = await session.search(
          query,
          control: control,
          stillCurrent: session.isIPhone ? current : null,
        );
      }
    } catch (e) {
      if (!current()) return;
      if (supplemental) {
        onSnack?.call('Soulseek search ended: $e');
        return;
      }
      _remotePending = false;
      _searchProgressVisible = false;
      _signal = const SignalState();
      _remoteError = e is SoulseekBlockedException ? e.message : 'Soulseek: $e';
      _remoteBlock = e is SoulseekBlockedException ? e.block : null;
      results.put('soulseek', emptyBuckets());
      _notify();
      return;
    }
    if (!current()) {
      unawaited(stream.listen(null).cancel());
      return;
    }

    _directSearch = control;
    final answers = _soulseekResults = SoulseekResultSet(
      includeAllFiles: session.isIPhone,
      countUsers: control != null,
    );
    final ownership = repository()
        ?.ownedSearchTracks()
        .then(answers.markOwned)
        .catchError((Object _) {});
    if (!supplemental) {
      _searchSummary = null;
      results.showBetterMatches(); // a new search starts from its own ranking
      results.put('soulseek', emptyBuckets());
      _searchProgressStatus = _via == null
          ? 'Searching Soulseek\u2026'
          : 'Searching Soulseek through ${_via!.name}\u2026';
      _searchProgressDetail = 'Waiting for peers to answer';
      _signal = const SignalState(visible: true, level: 3);
      _notify();
    }

    void publish() {
      _soulseekPublish = null;
      if (!current()) return;
      results.put('soulseek', {
        'track': answers.ungrouped(folders: false),
        'album': answers.ungrouped(folders: true),
        'artist': [],
      });
      if (supplemental) {
        _notify();
        return;
      }
      if (answers.fileCount > 0) _remotePending = false;
      _searchProgressDetail =
          '${answers.fileCount} files from ${answers.responseCount} '
          'peer${answers.responseCount == 1 ? '' : 's'}';
      _notify();
    }

    final done = _soulseekDone = Completer<void>();
    _syncHold();
    _soulseekSub = stream.listen(
      (r) {
        if (!current()) return;
        answers.add(r);
        _soulseekPublish ??= Timer(const Duration(milliseconds: 350), publish);
        if (answers.full) _finishSoulseek(SearchStop.cap);
      },
      onError: (Object e) {
        if (current() && supplemental) {
          onSnack?.call('Soulseek search ended: $e');
        }
        if (current() && !supplemental) {
          if (e is SoulseekSearchIncomplete &&
              (e.answered ||
                  answers.responseCount > 0 ||
                  stoppingSoulseek ||
                  control?.truncated == true ||
                  control?.stopped == true)) {
            // The answers stand; the summary says more may come.
            _soulseekPartial = true;
            return;
          }
          _remoteError = e is SoulseekBlockedException
              ? e.message
              : e is SoulseekSearchIncomplete
              ? e.message
              : control != null && e is SoulseekEngineException
              ? e.message
              : 'Soulseek search ended: $e';
          _soulseekIncomplete = e is SoulseekSearchIncomplete;
          _notify();
        }
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    await done.future;
    if (!current()) return;
    _stopTimeout?.cancel();
    await ownership;
    if (!current()) return;
    _directSearch = null;
    _soulseekSub = null;
    _soulseekDone = null;
    _soulseekPublish?.cancel();
    // Done: one re-sort, unless the user has scrolled (P3).
    _syncHold();
    publish();
    if (!supplemental) {
      _remotePending = false;
      _searchProgressVisible = false;
      _signal = answers.fileCount > 0
          ? const SignalState(visible: true, level: 4, connected: true)
          : const SignalState();
      if (session.isIPhone && _remoteError != null) {
        _notify();
        return;
      }
      final people = answers.responseCount;
      final files = answers.fileCount;
      final stopped =
          control?.stopped == true || control?.requested == SearchStop.stop;
      final capped =
          control?.truncated == true || control?.requested == SearchStop.cap;
      _soulseekPartial |= control?.incomplete == true;
      final unavailable = people > 0 && files == 0 && control != null;
      _confirmedEmpty = people == 0 && !stopped && !capped && !_soulseekPartial;
      _offerSearchRetry =
          control != null &&
          (stopped ||
              capped ||
              unavailable ||
              _soulseekPartial ||
              _confirmedEmpty);
      if (!stopped && !capped && !_soulseekPartial) {
        results.markComplete('soulseek', query);
      }
      _lockedHidden = files > 0 && control != null ? control.locked : 0;
      if (_chosen case final chosen? when files > 0 && chosen.query == query) {
        queryMemory.rememberChoice(chosen.from, chosen.query);
      }
      _searchSummary = soulseekSearchMessage(
        running: false,
        people: people,
        files: files,
        through: _via?.name,
        incomplete: _soulseekPartial,
        stopped: stopped,
        truncated: capped,
        locked: control?.locked,
      );
    }
    _notify();
  }

  /// Use only peers that shared this exact track. Downloads from a folder
  /// therefore retry a single failure, even after the user changes tabs.
  final _alternatives = <String, List<Map<String, Object?>>>{};

  void _trySomeoneElse(SoulseekTransfer transfer) {
    final phone = soulseek;
    if (phone != null && phone.isIPhone) {
      unawaited(
        phone.changeIPhoneSource(transfer, () => _lookupTrack(phone, transfer)),
      );
      return;
    }
    if (transfer.alternatives.isNotEmpty && soulseek != null) {
      unawaited(() async {
        try {
          final from = await soulseek!.retryAlternative(transfer);
          onSnack?.call(
            from == null
                ? 'No other source for this file. Search again to find more people.'
                : 'Queued from $from',
          );
        } on SoulseekBlockedException catch (e) {
          onSnack?.call(e.message);
        }
      }());
      return;
    }
    final candidates = _alternatives[transfer.id] ?? const [];
    final next = candidates
        .where((row) => row['username'] != transfer.username)
        .firstOrNull;
    if (next == null) {
      onSnack?.call(
        'No other source for this file. Search again to find more people.',
      );
      return;
    }
    if (!transfer.state.isFinished) soulseek?.cancel(transfer);
    _alternatives['${next['id']}'] = candidates;
    unawaited(downloadSoulseek([next], tier: transfer.requestedTier?.tierKey));
  }

  List<SoulseekPeerFile> _offers(List<Map<String, Object?>>? group) => [
    for (final row in group ?? const <Map<String, Object?>>[])
      if (row['slsk_file'] case final SoulseekFile file)
        (username: '${row['username']}', file: file),
  ];

  Future<List<SoulseekPeerFile>> _lookupTrack(
    SoulseekSession session,
    SoulseekTransfer t,
  ) async {
    final title = SoulseekResultSet.titleFromFilename(t.file.basename).trim();
    if (title.isEmpty || _disposed) return const [];
    final matches = SoulseekResultSet();
    // Seed the group with the original, even when that peer is offline.
    matches.add(
      SoulseekResponse(
        username: t.username,
        files: [t.file],
        hasFreeUploadSlot: false,
        uploadSpeed: 0,
        queueLength: 0,
      ),
    );
    final route = session.connectedRoute;
    final replies = await session.search(title);
    await for (final response in replies.timeout(const Duration(seconds: 25))) {
      if (_disposed ||
          route != session.connectedRoute ||
          t.state == TransferState.cancelled) {
        return const [];
      }
      matches.add(response);
      if (matches.full) break;
    }
    if (_disposed || route != session.connectedRoute) return const [];
    final grouped = _offers(_groupedFiles(matches)[t.id]);
    // A restored receipt only has the name and byte count. It cannot match
    // the quality key of a fully tagged peer. Require an exact name and
    // size for that case, and always use the new peer's own receipt.
    final file = t.file;
    if (t.queueKey != null &&
        file.bitDepth == null &&
        file.sampleRate == null &&
        file.bitRate == null) {
      return _offers(
        matches.tracks.where((row) {
          final other = row['slsk_file'] as SoulseekFile;
          return other.basename.toLowerCase() == file.basename.toLowerCase() &&
              other.size == file.size;
        }).toList(),
      );
    }
    return grouped;
  }

  Map<String, List<Map<String, Object?>>> _groupedFiles([
    SoulseekResultSet? lookup,
  ]) {
    final set = lookup ?? _soulseekResults;
    if (set == null) return const {};
    final groups = set.grouped(
      set.ungrouped(folders: false),
      SearchRefine.none,
      folders: false,
      tier: sourceConfig.defaultQuality,
    );
    final byId = <String, List<Map<String, Object?>>>{};
    for (final group in groups) {
      final sources = group['sources'];
      if (sources is! List || sources.length < 2) continue;
      final members = <Map<String, Object?>>[
        for (final member in sources.whereType<Map<Object?, Object?>>())
          ?set.trackById('${member['member_id']}'),
      ];
      for (final member in members) {
        byId['${member['id']}'] = members;
      }
    }
    return byId;
  }

  List<SearchResult> delegatedSoulseekFiles(
    List<Map<String, Object?>> records,
  ) {
    final sources = _groupedFiles();
    return [
      for (final record in records)
        for (final file
            in record['media_type'] == 'album'
                ? soulseekFolderFiles(record)
                : [record])
          readResult(file).copyWith(
            peerFiles: otherPeerOffers([
              for (final row
                  in sources[file['id']] ?? const <Map<String, Object?>>[])
                if (row['slsk_file'] case final SoulseekFile offered)
                  (username: '${row['username']}', file: offered),
            ], '${file['username']}'),
          ),
    ];
  }

  /// Download Soulseek tracks, or every file of peer folders.
  Future<void> downloadSoulseek(
    List<Map<String, Object?>> records, {
    String? tier,
    bool confirmedFolder = false,
  }) async {
    if (_via case final mac? when records.isNotEmpty) {
      return _downloadThroughMac(mac, records, tier: tier);
    }
    final session = soulseek;
    if (session == null || records.isEmpty) return;
    final route = session.connectedRoute;
    var queued = 0;
    final peers = <String>{};
    final candidates = _groupedFiles();
    final retained = session.transfers.map((item) => item.id).toSet();
    void remember(String id) {
      final group = candidates[id];
      if (group == null) return;
      if (session.isIPhone) {
        if (route == session.connectedRoute && !retained.contains(id)) {
          session.rememberIPhoneSources(id, _offers(group));
        }
      } else {
        _alternatives[id] = group;
      }
    }

    _alternatives.removeWhere((id, _) => !retained.contains(id));
    try {
      final tracks = [
        for (final record in records)
          if (record['media_type'] == 'album')
            ...soulseekFolderFiles(record)
          else
            record,
      ];
      if (session.iphoneMode == IPhoneSoulseekMode.direct &&
          (confirmedFolder || tracks.length > 1)) {
        final items = [
          for (final track in tracks)
            if (track['slsk_file'] case final SoulseekFile file)
              (peer: track['username'] as String, file: file),
        ];
        queued = await session.queueDirectSelection(
          items,
          requestedTier: FormatProfile.tryParseTier(
            tier ?? sourceConfig.defaultQuality,
          ),
        );
        for (final item in items) {
          final id = '${item.peer}|${item.file.filename}';
          remember(id);
        }
        peers.addAll(items.map((item) => item.peer));
      } else {
        for (final f in tracks) {
          if (session.isIPhone &&
              (route == null || session.connectedRoute != route)) {
            return;
          }
          final file = f['slsk_file'];
          if (file is! SoulseekFile) continue;
          if (await session.download(
            '${f['username']}',
            file,
            requestedTier: FormatProfile.tryParseTier(
              tier ?? sourceConfig.defaultQuality,
            ),
          )) {
            final id = '${f['username']}|${file.filename}';
            remember(id);
            queued++;
            peers.add('${f['username']}');
          }
        }
      }
    } on SoulseekBlockedException catch (e) {
      onSnack?.call(e.message);
      return;
    } on SoulseekEngineException catch (e) {
      onSnack?.call('Could not save the Soulseek queue: $e');
      return;
    }
    final from = peers.length == 1 ? peers.first : '${peers.length} peers';
    onSnack?.call(
      queued == 0
          ? 'Already in your Soulseek downloads.'
          : 'Queued $queued file${queued == 1 ? '' : 's'} from $from.',
    );
  }

  /// D23: the files are a job on the computer that found them; they land
  /// there and reach this phone through the one library.
  Future<void> _downloadThroughMac(
    SoulseekThroughMac mac,
    List<Map<String, Object?>> records, {
    String? tier,
  }) async {
    final byPeer = <String, List<SoulseekFile>>{};
    for (final record in records) {
      final files = record['media_type'] == 'album'
          ? soulseekFolderFiles(record)
          : [record];
      for (final f in files) {
        if (f['slsk_file'] case final SoulseekFile file) {
          (byPeer['${f['username']}'] ??= []).add(file);
        }
      }
    }
    var queued = 0;
    try {
      for (final MapEntry(key: user, value: files) in byPeer.entries) {
        queued += await mac.download(
          user,
          files,
          searchId: _viaSearchId,
          tier: tier ?? sourceConfig.defaultQuality,
        );
      }
    } catch (e) {
      onSnack?.call('${mac.name} could not queue that: $e');
      return;
    }
    if (queued == 0) return;
    onSnack?.call(
      'Queued $queued file${queued == 1 ? '' : 's'} on ${mac.name}. '
      'They reach this phone through your library.',
    );
  }

  /// Batch download of the current selection (Soulseek source).
  Future<void> downloadSoulseekSelection() async {
    final records = selectedRecords;
    exitSelection();
    await downloadSoulseek(records);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (soulseek?.trySomeoneElse == _trySomeoneElse) {
      soulseek?.trySomeoneElse = null;
    }
    _disposed = true;
    _cancelSoulseekSearch();
    config?.removeListener(_onConfigChanged);
    for (final piece in [sources, results, selection]) {
      piece.removeListener(_notify);
    }
    if (soulseek?.isIPhone == true) {
      soulseek!.removeListener(_onIPhoneModeChanged);
    }
    super.dispose();
  }
}
