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
import '../sources/streamrip_search.dart';
import '../soulseek/soulseek_engine.dart';
import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_results.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_through_mac.dart';
import 'local_search.dart';
import 'preview_player.dart';
import 'result_list.dart';
import 'result_selection.dart';
import 'search_history.dart';
import 'search_messages.dart';
import 'search_refine.dart';
import 'search_sources.dart';
import 'soulseek_query.dart';
import 'soulseek_query_ui.dart';

export 'preview_player.dart' show PreviewDownloader, kProgressConnecting;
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
/// - [PreviewPlayer]: 30 s previews;
/// - [ResultSelection]: multi-select, like the Library's.
///
/// What stays here is running a search (local half, Qobuz/Deezer, the
/// Soulseek stream), ownership stamps, opening rows and Soulseek downloads.
/// The getters below forward to the pieces so the page reads one object.

const kProgressSearching = 'Searching…';
const kProgressContacting = 'Contacting API…';

/// Qobuz/Deezer results asked for at a time, per kind; more are asked for
/// as the list nears its end (5.2 P2).
const kSearchPageSize = 100;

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
    this.searcher,
    this.config,
    this.prefs,
    this.searchHistory,
    this.player,
    this.haptics,
    this.dataDir,
    this.onSnack,
    this.previewDownloader,
    this.previewStreamTimeout = const Duration(seconds: 6),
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
    preview = PreviewPlayer(
      keyOf: selection.keyOf,
      sourceConfig: () => sourceConfig,
      player: player,
      searcher: searcher,
      dataDir: dataDir,
      downloader: previewDownloader,
      onSnack: onSnack,
      streamTimeout: previewStreamTimeout,
      fallbackSource: () => sources.selected,
    );
    for (final piece in [sources, results, selection, preview]) {
      piece.addListener(_notify);
    }
    _lastIPhoneMode = soulseek?.iphoneMode;
    _lastRoute = soulseek?.connectedRoute;
    _syncSourceToConfig();
    config?.addListener(_onConfigChanged);
    if (soulseek?.isIPhone == true) soulseek!.addListener(_onIPhoneModeChanged);
  }

  final LibraryRepository? Function() repository;
  final StreamripSearcher? searcher;
  final ConfigController? config;
  final Prefs? prefs;
  final SearchHistoryStore? searchHistory;
  final ValueListenable<PlayerController?>? player;
  final Haptics? haptics;
  final String? dataDir;
  final void Function(String message)? onSnack;
  final PreviewDownloader? previewDownloader;
  final Duration previewStreamTimeout;

  /// The Soulseek session; null leaves Soulseek out of the switch.
  final SoulseekSession? soulseek;

  /// "Search as typed" texts and chosen corrections, shared with the Public
  /// Search screen for this app run (iPhone only).
  final SoulseekQueryMemory queryMemory;
  late final _spellingCache = SpellingVocabularyCache(memory: queryMemory);

  /// iPhone: the text as typed when the search tidied it, else null. The
  /// field keeps showing it; [activeQuery] is what went to Soulseek.
  String? _typedQuery;
  String? get typedQuery => _typedQuery;

  /// What the Soulseek server received for the search on screen, and
  /// whether "Search as typed" would send different words.
  String _searchedWire = '';
  String get searchedText => _searchedWire;
  bool _offersAsTyped = false;
  bool get offersAsTyped => _offersAsTyped;

  /// iPhone: "Did you mean?" choices for the search on screen, from names
  /// on this iPhone. Showing them sends nothing.
  List<SpellingChoice> _spelling = const [];
  List<SpellingChoice> get didYouMean => _spelling;
  SpellingChoice? _chosen;

  /// iPhone: why the submitted text could not be searched (no word to look
  /// for). Nothing was sent.
  String? _queryProblem;
  String? get queryProblem => _queryProblem;

  /// Locked files Soulseek peers offered alongside the usable ones shown.
  int _lockedHidden = 0;
  int get lockedHidden => _lockedHidden;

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
  late final PreviewPlayer preview;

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
    if (_lastIPhoneMode == mode && _lastRoute == route) return;
    _lastIPhoneMode = mode;
    _lastRoute = route;
    final interrupted = _directSearch != null;
    _cancelSoulseekSearch();
    _soulseekResults = null;
    results.put('soulseek', emptyBuckets());
    if (isSoulseek) {
      exitSelection();
      results.resetTree();
      _remotePending = false;
      _searchProgressVisible = false;
      _searchSummary = null;
      _remoteError = interrupted
          ? 'Search interrupted. Check the connection.'
          : null;
    }
    _onConfigChanged();
  }

  /// True when remote search is wired AND at least one source has credentials.
  bool get hasAnyCredentials => configuredSources.isNotEmpty;

  /// True when remote search is enabled (searcher provided).
  bool get remoteEnabled => searcher != null;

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
  bool isLoadingMore(Map<String, Object?> sentinel) =>
      results.isLoadingMore('${sentinel['id']}:${sentinel['offset']}');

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

  /// The last Soulseek search ended with no answer while this iPhone turned
  /// peers away (SoulseekSearchIncomplete): a retry, not an empty result.
  bool _soulseekIncomplete = false;
  bool get soulseekIncomplete => _soulseekIncomplete;

  /// The last Soulseek search was answered, but some replies were turned
  /// away: the summary says a new search may find more.
  bool _soulseekPartial = false;
  bool get soulseekPartial => _soulseekPartial;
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
    if (stoppingSoulseek) {
      return const SearchMessage('Stopping…', MessageTone.working);
    }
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
    if (selection.toggle(r)) haptics?.trigger('selection');
  }

  /// Select every selectable result shown.
  void selectAllShown() {
    final added = selection.addAll([for (final row in visibleRows()) row.item]);
    if (added > 0) haptics?.trigger('selection');
  }

  // ── Previews ─────────────────────────────────────────────────────────────

  bool get previewCardVisible => preview.cardVisible;
  String get previewStatus => preview.status;
  String get previewDetail => preview.detail;
  String previewStateFor(Map<String, Object?> r) => preview.stateFor(r);

  /// True when the audio player is currently playing this search track row.
  bool isRowPlaying(Map<String, Object?> r) => preview.isPlaying(r);

  Future<void> togglePreview(int index, Map<String, Object?> item) =>
      preview.toggle(index, item);

  void cancelPreview() => preview.cancel();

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
    _searchSummary = null;
    sources.select(src);
    results.fitViewMode();
    _syncHold();

    exitSelection();
    _searchId++;
    _loadingMoreOf.clear();
    _artistMoreFailed.clear();
    _moreError = null;
    results.resetTree();
    preview.reset();
    _remoteError = null;
    _remotePending = false;
    _searchProgressVisible = false;

    if (_activeQuery.isEmpty || _draft) {
      _notify();
      return;
    }

    if (results.isFresh(src, _activeQuery)) {
      // iPhone: the kept Soulseek answers come back with their summary.
      if (src == 'soulseek' &&
          soulseek?.isIPhone == true &&
          _kept?.query == _activeQuery &&
          identical(_kept?.answers, _soulseekResults)) {
        _restoreSoulseek(_activeQuery);
        return;
      }
      _notify();
      return;
    }

    // Switching source re-runs the query already typed; on the iPhone that
    // is not a new search, so it never starts a Soulseek session.
    await search(_typedQuery ?? _activeQuery, connect: false);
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
    _searchId++;
    _searchSummary = null;
    _resetQueryNotes();
    _resetMore();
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
    final id = ++_searchId;
    _activeQuery = raw;
    _draft = true;
    _resetQueryNotes();
    _cancelSoulseekSearch();
    _soulseekResults = null;
    results.clearAll();
    preview.reset();
    _resetMore();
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

  /// Runs [rawQuery] on the selected source. On the iPhone with Soulseek
  /// selected and no session open, a search the user submits ([connect])
  /// starts one on the selected route first, as on Android, and the query
  /// goes to Soulseek once, after login (SoulseekSession.startForSearch).
  ///
  /// On the iPhone the text is tidied first under the one on-device policy
  /// (soulseek_query.dart) unless [asTyped] or the user chose that for this
  /// text before; text with nothing to look for sends nothing. [choice] is a
  /// "Did you mean?" the user tapped.
  Future<void> search(
    String rawQuery, {
    SearchViewMode? mode,
    bool connect = true,
    bool asTyped = false,
    SpellingChoice? choice,
  }) async {
    var query = rawQuery.trim();
    final tidyHere = soulseek?.isIPhone == true;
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
        _refuseQuery(query, problem);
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
    _soulseekIncomplete = false;
    _soulseekPartial = false;
    _missingCredentials = false;
    exitSelection();
    _resetMore();
    _activeQuery = query;
    results.fitViewMode(mode);
    _draft = false;
    _iphoneLimit = _initialIPhoneMatches;
    // The text filter belongs to the last search's results.
    results.clearTextFilters();
    _localMatches = LocalMatches.empty;
    _ownedTracks = const {};
    _localExpanded = searcher == null; // collapsed by default when remote runs
    _searchingLocal = true;
    _remoteError = null;
    results.resetTree();
    preview.reset();

    unawaited(searchHistory?.add(query));
    preview.cleanDir();
    _cancelSoulseekSearch();

    final iphone = soulseek?.isIPhone == true;
    Future<void>? earlyLocal;
    // iPhone: a source switch re-running the query ([connect] false) sends
    // no Soulseek request; the last finished answers for it are kept.
    final switching = iphone && !connect;
    if (iphone) {
      if (!switching) {
        results.put('soulseek', emptyBuckets());
        _soulseekResults = null;
      }
      if (!isSoulseek && soulseek!.connectedRoute != null && !switching) {
        unawaited(_runSoulseekSearch(query, id, supplemental: true));
      }
      // D23 "Use it there": no session started on this iPhone, but the
      // paired Mac is online on Soulseek: search through the Mac.
      final mac = isSoulseek && soulseek!.connectedRoute == null
          ? throughMac?.call()
          : null;
      final viaMac = mac != null && await mac.online();
      if (_disposed || _searchId != id) return;
      if (isSoulseek && soulseek!.connectedRoute == null && !viaMac) {
        if (connect) {
          // As on Android: the search the user submitted starts the
          // session on the selected route, then goes to Soulseek once.
          _showSoulseekConnecting(iphone: true, signingIn: true);
          earlyLocal = _runLocalSearch(query, id);
          final open = await _startIPhoneSession(id);
          if (_disposed || _searchId != id) return;
          if (!open) {
            _remotePending = false;
            _searchProgressVisible = false;
            _signal = const SignalState();
            results.put('soulseek', emptyBuckets());
            _localExpanded = true;
            _notify();
            await earlyLocal;
            return;
          }
        } else {
          _remoteError = 'Not connected. Search again to connect.';
          _remoteBlock = SoulseekBlock.chooseMode;
          _localExpanded = true;
          _remotePending = false;
          _searchProgressVisible = false;
          _signal = const SignalState();
          _notify();
          await _runLocalSearch(query, id);
          return;
        }
      }
    }
    // This includes a linked Mac that is online without a local session.
    // Switching sources must not dispatch a search through that route either.
    if (switching && isSoulseek) {
      _restoreSoulseek(query);
      await _runLocalSearch(query, id);
      return;
    }
    if (isSoulseek && soulseek != null) {
      _showSoulseekConnecting(
        iphone: iphone,
        sending: iphone && soulseek!.connectedRoute != null,
      );
      earlyLocal ??= _runLocalSearch(query, id);
      await _runSoulseekSearch(query, id);
      await earlyLocal;
      if (!_disposed &&
          _searchId == id &&
          _localMatches.isNotEmpty &&
          !hasRemoteResults) {
        _localExpanded = true;
        _notify();
      }
      return;
    }

    final remote = searcher;
    String? missingHint;
    if (remote != null) {
      missingHint = missingCredentialsFor(_selectedSource, sourceConfig);
      if (missingHint != null) {
        _remotePending = false;
        _remoteError = missingHint;
        _missingCredentials = true;
        _searchProgressVisible = false;
        _signal = const SignalState();
        results.put(_selectedSource, emptyBuckets());
        onSnack?.call(missingHint);
      } else {
        _remotePending = true;
        _searchProgressVisible = true;
        _searchProgressStatus = kProgressSearching;
        _searchProgressDetail = kProgressConnecting;
        _signal = const SignalState(visible: true, level: 1);
      }
    } else {
      _remotePending = false;
      _searchProgressVisible = false;
    }
    _notify();

    // 1. Run local library search in parallel with remote search.
    final localFuture = _runLocalSearch(query, id);
    if (remote == null || missingHint != null) {
      await localFuture;
      if (!_disposed && _searchId == id && _localMatches.isNotEmpty) {
        _localExpanded = true;
        _notify();
      }
      return;
    }

    // 2. Run remote source search.
    final res = await remote.search(
      query,
      source: _selectedSource,
      mediaTypes: const ['track', 'album', 'artist'],
      limit: kSearchPageSize,
      offset: 0,
      progressCallback: (status, detail) {
        if (_disposed || _searchId != id) return;
        _updateSearchProgress(status, detail);
      },
    );

    // Wait for local search so final render has both halves.
    await localFuture;
    if (_disposed || _searchId != id) return;

    _remotePending = false;
    _searchProgressVisible = false;

    if (res.error != null) {
      _remoteError = res.error;
      results.put(_selectedSource, emptyBuckets());
      _signal = const SignalState();
      if (_localMatches.isNotEmpty) _localExpanded = true;
      _notify();
      return;
    }

    _signal = const SignalState(visible: true, level: 4, connected: true);

    final items = [for (final r in res.items) Map<String, Object?>.of(r)];
    await _annotateAll(items);
    if (_disposed || _searchId != id) return;

    final buckets = <String, List<Map<String, Object?>>>{
      'track': [],
      'album': [],
      'artist': [],
    };
    for (final item in items) {
      final mType = '${item['media_type'] ?? 'track'}';
      buckets[mType]?.add(item);
    }
    results.put(_selectedSource, buckets, query: query);
    _notify();
  }

  /// The last finished Soulseek answers on this iPhone and what the page
  /// said about them, so switching source back shows them without asking
  /// Soulseek again.
  ({
    SoulseekResultSet answers,
    String query,
    SearchMessage? summary,
    bool confirmedEmpty,
    bool offerRetry,
    bool partial,
    bool complete,
    int locked,
  })?
  _kept;

  /// Shows the kept answers for [query] after a source switch, or says that
  /// a search is needed. Sends nothing.
  void _restoreSoulseek(String query) {
    final kept = _kept;
    _remotePending = false;
    _searchProgressVisible = false;
    if (kept == null ||
        kept.query != query ||
        !identical(kept.answers, _soulseekResults)) {
      _soulseekResults = null;
      results.put('soulseek', emptyBuckets());
      _signal = const SignalState();
      _remoteError = 'Not searched on Soulseek yet. Search to ask once.';
      _localExpanded = true;
      _notify();
      return;
    }
    final answers = kept.answers;
    results.put('soulseek', {
      'track': answers.ungrouped(folders: false),
      'album': answers.ungrouped(folders: true),
      'artist': [],
    });
    if (kept.complete) results.markComplete('soulseek', query);
    _searchSummary = kept.summary;
    _confirmedEmpty = kept.confirmedEmpty;
    _offerSearchRetry = kept.offerRetry;
    _soulseekPartial = kept.partial;
    _lockedHidden = kept.locked;
    _signal = answers.fileCount > 0
        ? const SignalState(visible: true, level: 4, connected: true)
        : const SignalState();
    _notify();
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

  /// Text with nothing to search for: say so and send nothing.
  void _refuseQuery(String text, String problem) {
    _searchId++;
    _cancelSoulseekSearch();
    _soulseekResults = null;
    _resetQueryNotes();
    _queryProblem = problem;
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

  void _showSoulseekConnecting({
    required bool iphone,
    bool signingIn = false,
    bool sending = false,
  }) {
    _remotePending = true;
    _remoteError = null;
    _searchProgressVisible = true;
    // iPhone: say which step is pending; the search goes out once, after
    // sign-in, and replies only come after that.
    _searchProgressStatus = signingIn
        ? 'Signing in to Soulseek\u2026'
        : sending
        ? 'Sending your search\u2026'
        : 'Connecting to Soulseek\u2026';
    _searchProgressDetail = signingIn
        ? 'Your search goes out once you are signed in'
        : sending
        ? 'Replies can take a few seconds'
        : iphone
        ? 'Waiting for peers to answer'
        : 'Checking your VPN';
    _signal = const SignalState(visible: true, level: 1);
    _localExpanded = false;
    _notify();
  }

  /// Starts the iPhone session on the selected route for search [id]
  /// (SoulseekSession.startForSearch). True when it is open and [id] is
  /// still the search on screen; otherwise says why it is not.
  Future<bool> _startIPhoneSession(int id) async {
    final session = soulseek!;
    try {
      await session.startForSearch();
    } catch (e) {
      if (_disposed || _searchId != id) return false;
      _remoteError = e is SoulseekBlockedException ? e.message : 'Soulseek: $e';
      _remoteBlock = e is SoulseekBlockedException ? e.block : null;
      return false;
    }
    if (_disposed || _searchId != id) return false;
    if (session.connectedRoute != null) return true;
    // Gone offline, left the app or closed Mac Companion before a session
    // opened: nothing goes to Soulseek and nothing retries.
    _remoteError = session.note ?? 'Not connected. Search again to connect.';
    _remoteBlock = SoulseekBlock.chooseMode;
    return false;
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

  Future<void> _annotateAll(List<Map<String, Object?>> items) async {
    final repo = repository();
    if (repo == null || items.isEmpty) return;
    await Future.wait([for (final r in items) _annotateOne(repo, r)]);
  }

  Future<void> _annotateOne(
    LibraryRepository repo,
    Map<String, Object?> r,
  ) async {
    final mType = '${r['media_type'] ?? 'track'}';
    if (mType != 'track' && mType != 'album' && mType != 'artist') return;
    final info = await annotateOwnership(
      repo,
      mediaType: mType,
      title: '${r['ui_title'] ?? r['name'] ?? ''}',
      artist: '${r['ui_subtitle'] ?? r['artist'] ?? ''}',
      numTracks: (r['num_tracks'] as num?)?.toInt() ?? 0,
    );
    r['is_in_library'] = info.isInLibrary;
    r['owned_tracks'] = info.ownedTracks;
  }

  void _updateSearchProgress(String status, String detail) {
    var level = 1;
    if (status.contains('DNS')) {
      level = 1;
    } else if (status.contains('TCP')) {
      level = 2;
    } else if (status.contains('TLS') ||
        status.contains('SSL') ||
        status.contains('Handshake')) {
      level = 3;
    } else if (status.contains('HTTP') ||
        status.contains('Request') ||
        status.contains('Data') ||
        status.contains('Streaming') ||
        status.contains('Searching') ||
        status.contains('Processing')) {
      level = 4;
    }
    _searchProgressVisible = true;
    _searchProgressStatus = status;
    _searchProgressDetail = detail;
    _signal = SignalState(visible: true, level: level);
    _notify();
  }

  /// Expand or collapse an artist (fetches albums) or album (fetches tracks).
  Future<void> toggleNode(Map<String, Object?> item) async {
    final mType = '${item['media_type'] ?? ''}';
    if (mType != 'artist' && mType != 'album') return;
    final source = '${item['source'] ?? _selectedSource}';
    if (_disposed || source != _selectedSource) return;
    final generation = _searchId;
    bool current() => !_disposed && _searchId == generation;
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
    if (item['source'] == 'soulseek') {
      // A peer folder's files came with the search: nothing to fetch.
      _notify();
      return;
    }
    final remote = searcher;
    if (remote == null) {
      _notify();
      return;
    }

    results.setLoading(nid, true);
    _notify();
    final id = '${item['id'] ?? ''}';
    try {
      final rawChildren = mType == 'artist'
          ? await remote.getArtistAlbums(id, source: source)
          : await remote.getAlbumTracks(id, source: source);
      if (!current()) return;
      final children = [
        for (final c in rawChildren) Map<String, Object?>.of(c),
      ];
      await _annotateAll(children);
      if (!current()) return;
      results.setChildren(nid, children);
    } catch (e) {
      if (!current()) return;
      debugPrint('Node expansion failed for $nid: $e');
      results.collapse(nid);
      onSnack?.call('Could not load details: $e');
    } finally {
      if (current()) {
        results.setLoading(nid, false);
        _notify();
      }
    }
  }

  // ── More results as the list nears its end (P2) ─────────────────────────

  /// Per source and kind: no more to ask for, or a request running.
  final Map<String, Set<String>> _exhausted = {};
  final Map<String, Set<String>> _loadingMoreOf = {};

  String get _viewType => switch (viewMode) {
    SearchViewMode.tracks => 'track',
    SearchViewMode.albums => 'album',
    SearchViewMode.artists => 'artist',
  };

  /// Qobuz/Deezer may have more of the current kind.
  bool get canLoadMore =>
      !isSoulseek &&
      searcher != null &&
      _activeQuery.isNotEmpty &&
      !_remotePending &&
      _remoteError == null &&
      cachedResults[_viewType]!.isNotEmpty &&
      !(_exhausted[_selectedSource]?.contains(_viewType) ?? false);

  bool get loadingMoreResults =>
      _loadingMoreOf[_selectedSource]?.contains(_viewType) ?? false;

  /// The last request for more failed; nothing is asked again on its own
  /// until [retryLoadMore].
  String? _moreError;
  String? get loadMoreError => _moreError;

  void retryLoadMore() {
    _moreError = null;
    unawaited(loadMoreResults());
  }

  /// Asks the source for the next [kSearchPageSize] results of the current
  /// kind and appends the new ones. Stops asking once a page brings
  /// nothing new.
  Future<void> loadMoreResults() async {
    if (!canLoadMore || loadingMoreResults || _moreError != null) return;
    final remote = searcher!;
    final source = _selectedSource, type = _viewType, query = _activeQuery;
    final id = _searchId;
    final have = cachedResults[type]!;
    (_loadingMoreOf[source] ??= {}).add(type);
    _notify();
    try {
      final res = await remote.search(
        query,
        source: source,
        mediaTypes: [type],
        limit: kSearchPageSize,
        offset: have.length,
      );
      if (_disposed || _searchId != id || _selectedSource != source) return;
      if (res.error != null) {
        _moreError = res.error;
        return;
      }
      final known = {for (final m in have) '${m['id']}'};
      final fresh = [
        for (final r in res.items)
          if ('${r['media_type'] ?? 'track'}' == type &&
              known.add('${r['id']}'))
            Map<String, Object?>.of(r),
      ];
      if (fresh.isEmpty) {
        (_exhausted[source] ??= {}).add(type);
        return;
      }
      await _annotateAll(fresh);
      if (_disposed || _searchId != id) return;
      results.put(source, {
        ...cachedResults,
        type: [...have, ...fresh],
      }, query: query);
    } finally {
      if (!_disposed && _searchId == id) {
        _loadingMoreOf[source]?.remove(type);
        _notify();
      }
    }
  }

  void _resetMore() {
    _exhausted.clear();
    _loadingMoreOf.clear();
    _artistMoreFailed.clear();
    _moreError = null;
  }

  // "More albums" rows that failed: not asked again on their own.
  final Set<String> _artistMoreFailed = {};

  /// An artist's "More albums" row came into view: load it, once.
  void autoLoadArtistAlbums(Map<String, Object?> sentinel) {
    final key = '${sentinel['id']}:${sentinel['offset']}';
    if (_artistMoreFailed.contains(key) || isLoadingMore(sentinel)) return;
    unawaited(loadMoreArtistAlbums(sentinel));
  }

  /// Fetch the next page of albums under an expanded artist node.
  Future<void> loadMoreArtistAlbums(Map<String, Object?> sentinel) async {
    final remote = searcher;
    if (remote == null) return;
    final artistId = '${sentinel['id'] ?? ''}';
    final offset = (sentinel['offset'] as num?)?.toInt() ?? 30;
    final limit = (sentinel['limit'] as num?)?.toInt() ?? 30;
    final source = '${sentinel['source'] ?? _selectedSource}';
    if (_disposed || source != _selectedSource) return;
    final generation = _searchId;
    bool current() => !_disposed && _searchId == generation;
    final loadKey = '$artistId:$offset';
    if (!results.startLoadingMore(loadKey)) return;
    _notify();
    try {
      final rawMore = await remote.getArtistAlbums(
        artistId,
        limit: limit,
        offset: offset,
        source: source,
      );
      if (!current()) return;
      final more = [for (final c in rawMore) Map<String, Object?>.of(c)];
      await _annotateAll(more);
      if (!current()) return;

      results.replaceSentinel('artist_$artistId', sentinel, more);
    } catch (e) {
      if (!current()) return;
      debugPrint('Load more albums failed: $e');
      _artistMoreFailed.add(loadKey);
      onSnack?.call('Could not load more albums: $e');
    } finally {
      if (current()) {
        results.endLoadingMore(loadKey);
        _notify();
      }
    }
  }

  // ── Soulseek ─────────────────────────────────────────────────────────────

  SoulseekResultSet? _soulseekResults;
  StreamSubscription<SoulseekResponse>? _soulseekSub;
  Timer? _soulseekPublish;
  Completer<void>? _soulseekDone;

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

  void stopSoulseekSearch() => _finishSoulseek(SearchStop.stop);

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
    _via = null;
    _viaSearchId = null;
    try {
      // D22/D23: logged in here, or the computer isn't → search here.
      final mac = session.isConnected ? null : throughMac?.call();
      if (mac != null && await mac.online()) {
        if (_disposed || _searchId != id) return;
        final (macId, macStream) = await mac.search(query);
        _via = mac;
        _viaSearchId = macId;
        stream = macStream;
      } else {
        if (session.isIPhone &&
            session.iphoneMode == IPhoneSoulseekMode.direct) {
          control = DirectSearchControl();
        }
        stream = await session.search(query, control: control);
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

    _soulseekIncomplete = false;
    _soulseekPartial = false;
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
    if (session.isIPhone) {
      _kept = (
        answers: answers,
        query: query,
        summary: null,
        confirmedEmpty: false,
        offerRetry: false,
        partial: false,
        complete: false,
        locked: 0,
      );
    }
    if (!supplemental) {
      _remotePending = false;
      _searchProgressVisible = false;
      _signal = answers.fileCount > 0
          ? const SignalState(visible: true, level: 4, connected: true)
          : const SignalState();
      // Busy is not "nobody answered": the problem line says so instead,
      // and a later switch back searches again rather than reusing it.
      if (_remoteError == null) {
        final people = answers.responseCount;
        final files = answers.fileCount;
        final stopped =
            control?.stopped == true || control?.requested == SearchStop.stop;
        final capped =
            control?.truncated == true || control?.requested == SearchStop.cap;
        _soulseekPartial |= control?.incomplete == true;
        final unavailable = people > 0 && files == 0 && control != null;
        _confirmedEmpty =
            people == 0 && !stopped && !capped && !_soulseekPartial;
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
        if (_chosen case final chosen?
            when files > 0 && chosen.query == query) {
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
        if (session.isIPhone) {
          _kept = (
            answers: answers,
            query: query,
            summary: _searchSummary,
            confirmedEmpty: _confirmedEmpty,
            offerRetry: _offerSearchRetry,
            partial: _soulseekPartial,
            complete: !stopped && !capped && !_soulseekPartial,
            locked: _lockedHidden,
          );
        }
      } else {
        _searchSummary = null;
      }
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
    if (!transfer.state.isFinished) {
      soulseek?.cancel(
        transfer,
        by: 'replaced',
        detail: '${next['username'] ?? 'another person'}',
      );
    }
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
    for (final piece in [sources, results, selection, preview]) {
      piece.removeListener(_notify);
    }
    preview.dispose();
    if (soulseek?.isIPhone == true) {
      soulseek!.removeListener(_onIPhoneModeChanged);
    }
    super.dispose();
  }
}
