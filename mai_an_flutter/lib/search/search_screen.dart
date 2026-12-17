import 'package:mai_an_core/formats.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/search_groups.dart';

import '../core/notify.dart';
import '../data/library_repository.dart';
import '../downloads/download_queue.dart';
import '../downloads/quality_selector.dart';
import '../library/browse_controller.dart';
import '../library/browse_view.dart' show ViewBar;
import '../player/ui/artwork.dart';
import '../settings/settings_search.dart';
import '../ui/frost.dart';
import '../ui/page_header.dart';
import '../ui/glass_search_bar.dart';
import '../ui/choice_menu.dart';
import '../ui/progress_banner.dart';
import '../ui/tokens.dart';
import 'landing_controller.dart';
import 'local_search.dart';
import 'new_releases.dart';
import 'search_cards.dart';
import 'search_controller.dart';
import 'search_messages.dart';
import 'search_result_adapter.dart';
import 'search_result_menu.dart';
import 'search_history.dart';
import 'search_toolbar.dart';
import 'soulseek_query.dart';
import 'soulseek_query_ui.dart';
import '../ui/keyboard_guard.dart';
import '../soulseek/soulseek_chat_ui.dart';
import '../soulseek/iphone_soulseek_transfer.dart';
import '../soulseek/iphone_file_destination.dart';
import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_ui.dart'
    show ResumeDirectDownloads, showSoulseekSheet;

/// Search the library and connected sources, preview and get results.
class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.landing,
    required this.onPlayTrack,
    required this.onOpenInLibrary,
    this.controller,
    this.downloads,
    this.searchHistory,
    this.onOpenSettings,
    this.onSnack,
  });

  final LandingController landing;

  /// main.py `play_track(path)`: a Most Listened Tracks or local hit row.
  final ValueChanged<String> onPlayTrack;

  /// search.py `_open_in_library(mode, name)`: the Library on that view,
  /// filtered to [name] ("" for none).
  final void Function(LibraryView view, String name) onOpenInLibrary;

  /// Full remote + local search state controller (optional; when omitted, a
  /// local-only controller is created so lightweight tests keep working).
  final SearchTabController? controller;

  /// App-wide download queue for single & batch quality-sheet enqueues.
  final DownloadQueue? downloads;

  /// `utils/search_history.py`: persisted recent searches (`recent_searches.json`).
  final SearchHistoryStore? searchHistory;

  /// The header's settings shortcut (search.py: `_switch_tab(3)`).
  final void Function([SettingsPage?])? onOpenSettings;

  /// Optional app-level snackbar helper.
  final void Function(String text, {IconData? icon})? onSnack;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _queryController = TextEditingController();
  final _resultsScroll = ScrollController();
  SearchTabController? _ownedController;
  final Set<String> _seenRowKeys = {};
  String _seenPlaceKey = '';

  SearchTabController get _ctrl => widget.controller ?? _ownedController!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownedController = SearchTabController(
        repository: () => widget.landing.library.repository,
        searchHistory: widget.searchHistory,
      );
    }
    _ctrl.addListener(_syncQueryText);
    _syncQueryText();
    _resultsScroll.addListener(_onResultsScroll);
  }

  // Scrolled away from the top: Soulseek rows keep their place (P3), the
  // position is remembered for this source and view (P4), and far down a
  // button goes back to the top.
  void _onResultsScroll() {
    final pos = _livePos;
    if (pos == null) return;
    _ctrl.noteScrolled(pos.pixels > 24);
    _offsets[_placeKey] = pos.pixels;
    _showTop.value = pos.pixels > pos.viewportDimension * 1.5;
  }

  /// The list on screen now. While the results cross-fade (skeleton →
  /// results) the old and new lists are both attached to [_resultsScroll],
  /// so `.position` would throw; the newest one is the one that stays.
  ScrollPosition? get _livePos =>
      _resultsScroll.hasClients ? _resultsScroll.positions.last : null;

  /// Where each source and view was scrolled to, for the current query.
  final _offsets = <String, double>{};
  String _placeKey = '';
  final _showTop = ValueNotifier(false);

  String _keyOf(SearchTabController c) =>
      '${c.activeQuery}\u0000${c.selectedSource}\u0000${c.viewMode.name}';

  /// After a source or view switch: back to where that list was left.
  void _restorePlace(SearchTabController c) {
    final key = _keyOf(c);
    if (key == _placeKey) return;
    if (!key.startsWith('${c.activeQuery}\u0000') ||
        !_placeKey.startsWith('${c.activeQuery}\u0000')) {
      _offsets.clear(); // a new search starts at the top everywhere
    }
    _placeKey = key;
    final to = _offsets[key] ?? 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final pos = _livePos;
      if (!mounted || pos == null) return;
      pos.jumpTo(to.clamp(0, pos.maxScrollExtent));
    });
  }

  void _scrollToTop() {
    if (!_resultsScroll.hasClients) return;
    if (context.reduceMotion) {
      _resultsScroll.jumpTo(0);
      return;
    }
    unawaited(
      _resultsScroll.animateTo(
        0,
        duration: Tokens.motionBase,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _showBetter() {
    _ctrl.showBetterMatches();
    if (_resultsScroll.hasClients) {
      if (context.reduceMotion) {
        _resultsScroll.jumpTo(0);
        return;
      }
      unawaited(
        _resultsScroll.animateTo(
          0,
          duration: Tokens.motionFast,
          curve: Curves.easeOut,
        ),
      );
    }
  }

  @override
  void didUpdateWidget(SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _ownedController)?.removeListener(
        _syncQueryText,
      );
      if (widget.controller == null && _ownedController == null) {
        _ownedController = SearchTabController(
          repository: () => widget.landing.library.repository,
          searchHistory: widget.searchHistory,
        );
      }
      _ctrl.addListener(_syncQueryText);
      _syncQueryText();
    }
  }

  String? _lastControllerQuery;
  void _syncQueryText() {
    // A tidied iPhone search keeps the text as typed in the field.
    final active = _ctrl.typedQuery ?? _ctrl.activeQuery;
    if (_lastControllerQuery == active) return;
    _lastControllerQuery = active;
    if (!_ctrl.editingQuery &&
        active.isNotEmpty &&
        _queryController.text != active) {
      _queryController.text = active;
      _queryController.selection = TextSelection.collapsed(
        offset: active.length,
      );
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_syncQueryText);
    _ownedController?.dispose();
    _queryController.dispose();
    _resultsScroll.dispose();
    _showTop.dispose();
    super.dispose();
  }

  void _snack(String message, {IconData? icon}) {
    if (widget.onSnack != null) {
      widget.onSnack!(message, icon: icon);
      return;
    }
    notifyText('Search', message);
  }

  Future<void> _submitSearch(String raw, {SearchViewMode? mode}) async {
    if (context.isIPhone) dropTextFocus();
    final query = raw.trim();
    if (query.isEmpty) {
      _clearSearch();
      return;
    }
    if (_queryController.text != query) {
      _queryController.text = query;
      _queryController.selection = TextSelection.collapsed(
        offset: query.length,
      );
    }
    await _ctrl.search(query, mode: mode);
  }

  void _clearSearch() {
    _queryController.clear();
    _ctrl.clearSearch();
    widget.landing.onShow();
  }

  void _searchRelease(ReleaseItem rel) {
    final query = '${rel.artist} ${rel.title}'.trim();
    final mode = rel.type == 'single'
        ? SearchViewMode.tracks
        : SearchViewMode.albums;
    unawaited(_submitSearch(query, mode: mode));
  }

  Future<void> _openRecentSearches() async {
    final store = widget.searchHistory ?? _ctrl.searchHistory;
    if (store == null) return;
    final searches = await store.load();
    if (!mounted || searches.isEmpty) return;
    final picked = await showRecentSearchesSheet(context, searches);
    if (!mounted || picked == null) return;
    await _submitSearch(picked);
  }

  void _downloadOne(Map<String, Object?> record) {
    _get([record]);
  }

  void _get(List<Map<String, Object?>> records, {bool selection = false}) {
    if (records.isEmpty) return;
    final peer = records.first['source'] == 'soulseek';
    final queue = widget.downloads;
    if (peer &&
        _ctrl.soulseek?.isIPhone == true &&
        _ctrl.soulseekThrough == null) {
      unawaited(_downloadSoulseek(records, selection: selection));
      return;
    }
    if (queue == null) {
      if (peer) {
        unawaited(_ctrl.downloadSoulseek(records));
        if (selection) _ctrl.exitSelection();
        return;
      }
      _snack('Downloads are unavailable right now.');
      return;
    }
    unawaited(
      showQualitySelectorBatch(
        context,
        records: records,
        queue: queue,
        defaultQuality: _ctrl.sourceConfig.defaultQuality,
        onSnack: _snack,
        delegatedFiles: peer ? _ctrl.delegatedSoulseekFiles(records) : null,
        submit: peer
            ? (tier) => _ctrl.downloadSoulseek(records, tier: tier)
            : null,
        onDone: selection ? _ctrl.exitSelection : null,
      ),
    );
  }

  Future<void> _downloadSoulseek(
    List<Map<String, Object?>> records, {
    bool selection = false,
  }) async {
    final session = _ctrl.soulseek;
    if (session?.isIPhone == true) {
      final route = session!.connectedRoute;
      final query = _ctrl.activeQuery;
      if (route == null) {
        _snack(
          'Start a Soulseek session and search again to download this copy.',
        );
        return;
      }
      final tracks = [
        for (final r in records)
          if (r['media_type'] == 'album')
            ..._ctrl.soulseekFolderFiles(r)
          else
            r,
      ];
      bool current(Map<String, Object?> item) => _ctrl.iphoneMatches.any(
        (row) =>
            row['username'] == item['username'] &&
            identical(row['slsk_file'], item['slsk_file']),
      );
      if (tracks.isEmpty || tracks.any((r) => !current(r))) {
        _snack(
          'This copy is no longer in the results. Search again to refresh the sources.',
        );
        return;
      }
      final files = tracks.map((r) => r['slsk_file'] as SoulseekFile).toList();
      final peers = tracks.map((r) => r['username']).toSet();
      final permitted = await confirmSoulseekDownload(
        context,
        session,
        files,
        peers.length == 1 ? '${peers.first}' : '${peers.length} peers',
      );
      bool stillCurrent() {
        if (!mounted) return false;
        if (session.connectedRoute == route &&
            _ctrl.activeQuery == query &&
            tracks.every(current)) {
          return true;
        }
        _snack(
          'The session or results changed. Choose a current copy to download.',
        );
        return false;
      }

      if (!permitted || !mounted || !stillCurrent()) return;
      // Folder results can expand while the permission dialog is visible.
      // Queue exactly the rows shown in that confirmation.
      Future<void> submit([String? tier]) async {
        if (!stillCurrent()) return;
        await _ctrl.downloadSoulseek(
          tracks,
          tier: tier,
          confirmedFolder: records.any((r) => r['media_type'] == 'album'),
        );
        if (selection && mounted) _ctrl.exitSelection();
      }

      final queue = widget.downloads;
      if (queue == null || !files.any(indexesSoulseekFile)) {
        await submit();
      } else {
        await showQualitySelectorBatch(
          context,
          records: tracks,
          queue: queue,
          defaultQuality: _ctrl.sourceConfig.defaultQuality,
          onSnack: _snack,
          delegatedFiles: _ctrl.delegatedSoulseekFiles(tracks),
          submit: submit,
        );
      }
      return;
    }
    await _ctrl.downloadSoulseek(records);
  }

  /// The Soulseek search, saved: the engine runs it while online (M4).
  Future<void> _saveWish(SearchTabController ctrl) async {
    final term = ctrl.activeQuery;
    final why = await ctrl.soulseek!.chat.addWishlist(term);
    _snack(why ?? 'Saved "$term" to your Soulseek wishlist.');
  }

  void _downloadSelection() => _get(_ctrl.selectedRecords, selection: true);

  @override
  Widget build(BuildContext context) {
    final hasHistory = (widget.searchHistory ?? _ctrl.searchHistory) != null;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _ctrl,
        _ctrl.soulseek?.listenable,
        widget.downloads,
      ]),
      builder: (context, _) {
        final ctrl = _ctrl;
        if (ctrl.hasActiveQuery) _restorePlace(ctrl);
        final hPad = Tokens.pagePad(context);
        final counts = ctrl.hasActiveQuery && ctrl.remoteEnabled
            ? ctrl.resultCounts
            : null;
        final hiddenByFilters = counts != null && counts.shown > 0
            ? counts.total - counts.shown
            : 0;
        // Keep the first result and its Retry/Get targets below live iPhone
        // status. The floating banner can otherwise intercept their taps.
        final phoneSession = ctrl.soulseek?.isIPhone == true;
        // Keep the entire source name and leave the query its own line at
        // accessibility sizes. Reuse the title row instead of stacking bars.
        final size = MediaQuery.sizeOf(context);
        final separateSource =
            context.isIPhone &&
            ctrl.remoteEnabled &&
            MediaQuery.textScalerOf(context).scale(13) * 5 + 48 >
                size.width * .36;
        final short = separateSource && size.height < 700;
        // At maximum type the title row has room for just two actions.
        // Put Back to the top in the query bar's magnifier slot instead.
        final topInBar =
            short &&
            ctrl.hasActiveQuery &&
            MediaQuery.textScalerOf(context).scale(13) * 5 + 164 > size.width;
        Widget backToTop(Widget fallback) => ValueListenableBuilder(
          valueListenable: _showTop,
          builder: (_, show, _) => show
              ? HeaderAction(
                  icon: Icons.arrow_upward_rounded,
                  tooltip: 'Back to the top',
                  onPressed: _scrollToTop,
                )
              : fallback,
        );
        final banners = <Widget>[
          if (ctrl.searchBanner case final m?)
            ProgressBanner(
              value: null,
              status: m.line,
              overlay: !phoneSession,
              action: ctrl.soulseekSearching && !ctrl.stoppingSoulseek
                  ? TextButton(
                      onPressed: ctrl.stopSoulseekSearch,
                      child: const Text('Stop'),
                    )
                  : null,
            ),
          if (ctrl.previewCardVisible)
            ProgressBanner(
              value: null,
              overlay: !phoneSession,
              status: ctrl.previewDetail.trim().isEmpty
                  ? ctrl.previewStatus
                  : '${ctrl.previewStatus} · ${ctrl.previewDetail}',
              action: TextButton(
                onPressed: ctrl.cancelPreview,
                child: const Text('Stop'),
              ),
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: PageHeader(
                title: 'Search',
                titleControl: separateSource
                    ? Semantics(
                        header: true,
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: SourcePickerChip(ctrl: ctrl, compact: true),
                        ),
                      )
                    : null,
                actions: [
                  if (short && ctrl.hasActiveQuery && !topInBar)
                    backToTop(const SizedBox.shrink()),
                  if (counts != null) SearchFilterAction(ctrl: ctrl),
                  if (hasHistory && !ctrl.hasActiveQuery)
                    HeaderAction(
                      icon: Icons.history_rounded,
                      tooltip: 'Recent Searches',
                      onPressed: _openRecentSearches,
                    ),
                  if (widget.onOpenSettings case final open?)
                    HeaderAction(
                      icon: Icons.settings_outlined,
                      tooltip: 'Settings',
                      onPressed: () => open(),
                    ),
                ],
                bottom: [
                  GlassSearchBar(
                    controller: _queryController,
                    // The iOS Search key can commit a pending correction.
                    // Soulseek suggestions must require an explicit choice.
                    autocorrect: !(phoneSession && ctrl.isSoulseek),
                    leading: topInBar
                        ? backToTop(const Icon(Icons.search, size: 20))
                        : !ctrl.remoteEnabled || separateSource
                        ? null
                        : context.isIPhone
                        ? ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: MediaQuery.sizeOf(context).width * .36,
                            ),
                            child: SourcePickerChip(ctrl: ctrl, compact: true),
                          )
                        : SourcePickerChip(ctrl: ctrl, compact: true),
                    hintText: !ctrl.remoteEnabled
                        ? 'Search your library…'
                        : ctrl.isSoulseek
                        ? 'Search Soulseek: artist, album, file…'
                        : 'Artist, album or track…',
                    loading: ctrl.remotePending || ctrl.soulseekSearching,
                    textInputAction: TextInputAction.search,
                    grouped: true,
                    margin: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
                    onChanged: ctrl.soulseek?.isIPhone == true
                        ? ctrl.editQuery
                        : null,
                    onSubmitted: _submitSearch,
                    onClear: _clearSearch,
                  ),
                  if (ctrl.hasActiveQuery)
                    Padding(
                      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
                      child: _SearchModeBar(
                        modes: ctrl.viewModes,
                        labelFor: ctrl.viewModeLabel,
                        selected: ctrl.viewMode,
                        onSelect: ctrl.setViewMode,
                      ),
                    ),
                  AnimatedSize(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : Tokens.motionFast,
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : Tokens.motionFast,
                      // Direct results already include filter counts and a
                      // Clear filters action in their scrollable query notes.
                      child:
                          hiddenByFilters > 0 &&
                              !(phoneSession &&
                                  ctrl.isSoulseek &&
                                  !ctrl.soulseekSearching &&
                                  !ctrl.editingQuery)
                          ? Padding(
                              key: const ValueKey('filters-hidden-bar'),
                              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 4),
                              child: Row(
                                children: [
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => showRefineSheet(context, ctrl),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 4,
                                      ),
                                      child: Text(
                                        'Filters hide ${thousands(hiddenByFilters)}',
                                        style: TextStyle(
                                          color: context.tones.dim,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Text(
                                    ' · ',
                                    style: TextStyle(
                                      color: context.tones.dim,
                                      fontSize: 12,
                                    ),
                                  ),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: ctrl.clearFilters,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 4,
                                      ),
                                      child: Text(
                                        'Clear',
                                        style: TextStyle(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primary,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(
                              key: ValueKey('filters-hidden-empty'),
                            ),
                    ),
                  ),
                  if (phoneSession) ...banners,
                ],
                child: Builder(
                  builder: (context) {
                    final topChromeHeight = HeaderInsets.topOf(context);
                    final noMotion = MediaQuery.disableAnimationsOf(context);
                    final overlayBanners = phoneSession
                        ? const <Widget>[]
                        : banners;
                    // Clip the scrolling viewport below the measured header.
                    // Padding alone lets a scrolled retry sit under its hit box.
                    final inset = ctrl.hasActiveQuery && phoneSession
                        ? topChromeHeight
                        : 0.0;
                    // At large type the dock can cover an entire result.
                    // Exclude it from the viewport and count the inset once.
                    final dock = ShellInsets.bottomOf(context);
                    final clipDock = separateSource && ctrl.hasActiveQuery;
                    final results = ctrl.hasActiveQuery
                        ? _buildSearchResults(
                            context,
                            ctrl,
                            topPadding: topChromeHeight - inset,
                            bottomPadding: clipDock ? 0 : dock,
                            floatingTop: !short,
                          )
                        : null;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Positioned.fill(
                          top: inset,
                          bottom: clipDock ? dock : 0,
                          // The loading and results lists share a controller.
                          // A crossfade would attach both while restoring the
                          // iPhone's query and scroll position.
                          child: results != null
                              ? phoneSession
                                    ? results
                                    : AnimatedSwitcher(
                                        duration: noMotion
                                            ? Duration.zero
                                            : const Duration(milliseconds: 150),
                                        child: results,
                                      )
                              : ListenableBuilder(
                                  listenable: widget.landing,
                                  builder: (context, _) => ListView(
                                    padding: EdgeInsets.fromLTRB(
                                      hPad,
                                      topChromeHeight + 6,
                                      hPad,
                                      24 + ShellInsets.bottomOf(context),
                                    ),
                                    children: _cards(context, ctrl),
                                  ),
                                ),
                        ),
                        Positioned(
                          top: topChromeHeight + 4,
                          left: hPad,
                          right: hPad,
                          child: IgnorePointer(
                            ignoring: overlayBanners.isEmpty,
                            child: AnimatedSwitcher(
                              duration: noMotion
                                  ? Duration.zero
                                  : Tokens.motionFast,
                              switchInCurve: Curves.easeOutCubic,
                              switchOutCurve: Curves.easeInCubic,
                              transitionBuilder: (child, anim) =>
                                  AnimatedBuilder(
                                    animation: anim,
                                    builder: (_, c) => Transform.translate(
                                      offset: Offset(
                                        0,
                                        -6.0 * (1.0 - anim.value),
                                      ),
                                      child: FadeTransition(
                                        opacity: anim,
                                        child: c,
                                      ),
                                    ),
                                    child: child,
                                  ),
                              child: overlayBanners.isNotEmpty
                                  ? Column(
                                      key: ValueKey(
                                        'overlay-${overlayBanners.length}',
                                      ),
                                      mainAxisSize: MainAxisSize.min,
                                      children: overlayBanners,
                                    )
                                  : const SizedBox.shrink(
                                      key: ValueKey('overlay-empty'),
                                    ),
                            ),
                          ),
                        ),
                        if (ctrl.hasActiveQuery && !short)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom:
                                16 +
                                ShellInsets.bottomOf(context) +
                                (ctrl.selectionMode ? 60 : 0),
                            child: Center(
                              child: ValueListenableBuilder(
                                valueListenable: _showTop,
                                builder: (context, show, _) => AnimatedScale(
                                  scale: show ? 1 : 0,
                                  duration: noMotion
                                      ? Duration.zero
                                      : Tokens.motionFast,
                                  child: IconButton.filledTonal(
                                    tooltip: 'Back to the top',
                                    icon: const Icon(
                                      Icons.arrow_upward_rounded,
                                    ),
                                    onPressed: show ? _scrollToTop : null,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (ctrl.selectionMode)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: ShellInsets.bottomOf(context) + 6,
                            child: SearchSelectionBar(
                              count: ctrl.selectedCount,
                              onExit: ctrl.exitSelection,
                              onSelectAll: ctrl.selectAllShown,
                              onDownload: _downloadSelection,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSearchResults(
    BuildContext context,
    SearchTabController ctrl, {
    required bool floatingTop,
    required double topPadding,
    required double bottomPadding,
  }) {
    final openAuth = widget.onOpenSettings == null
        ? null
        : () => widget.onOpenSettings!(SettingsPage.account);
    final hasLocalForMode = switch (ctrl.viewMode) {
      SearchViewMode.tracks => ctrl.localMatches.tracks.isNotEmpty,
      SearchViewMode.albums => ctrl.localMatches.albums.isNotEmpty,
      SearchViewMode.artists => ctrl.localMatches.artists.isNotEmpty,
    };

    final session = ctrl.soulseek;
    final iphone = session?.isIPhone == true;
    final showSoulseek =
        iphone && !ctrl.editingQuery && session!.connectedRoute != null;
    // Nothing to search for in the submitted text: nothing was sent.
    if (ctrl.queryProblem case final problem?) {
      return ListView(
        controller: _resultsScroll,
        padding: EdgeInsets.fromLTRB(
          Tokens.pagePad(context),
          topPadding + 6,
          Tokens.pagePad(context),
          24 + bottomPadding,
        ),
        children: [
          SearchEmptyState(icon: Icons.edit_outlined, message: problem),
        ],
      );
    }
    // Pending remote search: spacer for overlay card, local hits if ready,
    // then skeleton rows.
    if (ctrl.remotePending) {
      return ListView(
        key: const ValueKey('search-skeleton'),
        controller: _resultsScroll,
        padding: EdgeInsets.fromLTRB(
          Tokens.pagePad(context),
          topPadding + 6,
          Tokens.pagePad(context),
          24 + bottomPadding,
        ),
        children: [
          ?_queryNotes(ctrl, finished: false),
          if (hasLocalForMode)
            LocalLibrarySection(
              query: ctrl.activeQuery,
              matches: ctrl.localMatches,
              mode: ctrl.viewMode,
              expanded: ctrl.localExpanded,
              onToggle: ctrl.toggleLocalExpanded,
              onPlayTrack: widget.onPlayTrack,
              onOpenInLibrary: widget.onOpenInLibrary,
            ),
          for (var i = 0; i < 8; i++) const SearchSkeletonRow(),
        ],
      );
    }

    // Remote failed and there are no local matches at all: the problem
    // fills the list (one empty-state component for every cause, M3).
    if (!showSoulseek &&
        ctrl.remoteError != null &&
        !ctrl.localMatches.isNotEmpty) {
      return ListView(
        controller: _resultsScroll,
        padding: EdgeInsets.fromLTRB(
          Tokens.pagePad(context),
          topPadding + 6,
          Tokens.pagePad(context),
          24 + bottomPadding,
        ),
        children: [
          ?_queryNotes(ctrl, finished: true),
          _problemState(ctrl, openAuth: openAuth, compact: false),
        ],
      );
    }

    final children = <Widget>[];
    if (ctrl.searchSummary case final done? when ctrl.offerSearchRetry) {
      // Only a completed, quiet Direct window gets query-specific tips.
      final quiet =
          iphone &&
          ctrl.confirmedEmpty &&
          session!.iphoneMode == IPhoneSoulseekMode.direct;
      children.add(
        SearchEmptyState(
          icon: Icons.info_outline_rounded,
          message: quiet ? soulseekQuietNote(ctrl.activeQuery) : done.line,
          actionLabel: 'Try again',
          onAction: () => unawaited(ctrl.retrySearch()),
          compact: true,
          problem: !ctrl.confirmedEmpty,
        ),
      );
    } else if (ctrl.searchSummary case final done?) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
          child: Semantics(
            liveRegion: true,
            child: Text(
              done.line,
              style: TextStyle(color: context.tones.dim, fontSize: 13),
            ),
          ),
        ),
      );
    }

    if (_queryNotes(ctrl, finished: true) case final notes?) {
      children.add(notes);
    }

    if (ctrl.betterMatches case final n when n > 0) {
      children.add(
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: ActionChip(
              avatar: const Icon(Icons.arrow_upward_rounded, size: 16),
              label: Text('$n better match${n == 1 ? '' : 'es'} — show'),
              onPressed: _showBetter,
            ),
          ),
        ),
      );
    }

    if (ctrl.remoteError != null) {
      children.add(_problemState(ctrl, openAuth: openAuth, compact: true));
    }

    if (ctrl.searchingLocal && !ctrl.remoteEnabled) {
      children.add(
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 20),
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    } else if (hasLocalForMode) {
      children.add(
        LocalLibrarySection(
          query: ctrl.activeQuery,
          matches: ctrl.localMatches,
          mode: ctrl.viewMode,
          expanded: ctrl.localExpanded,
          onToggle: ctrl.toggleLocalExpanded,
          onPlayTrack: widget.onPlayTrack,
          onOpenInLibrary: widget.onOpenInLibrary,
        ),
      );
    }

    if (iphone &&
        session!.iphoneMode == IPhoneSoulseekMode.direct &&
        session.directQueue?.paused == true &&
        widget.downloads?.soulseek == session &&
        session.transfers.every((t) => t.state == TransferState.paused) &&
        MediaQuery.textScalerOf(context).scale(16) > 20) {
      // Keep Resume in the list. The dock opens the same paused receipts,
      // including their progress, cancel and peer actions, in Downloads.
      children.add(ResumeDirectDownloads(session: session));
    } else if (iphone) {
      children.add(
        IPhoneSoulseekTransfers(
          session: session!,
          library: widget.landing.library,
          play: widget.onPlayTrack,
        ),
      );
    }
    if (showSoulseek) {
      final viaMac = session.iphoneMode == IPhoneSoulseekMode.companion;
      final route = viaMac
          ? (session.publicCompanion
                ? 'Via Mac Companion'
                : 'Via Mac Companion · Private fixture')
          : 'On this iPhone';
      children.add(
        Text(
          'Soulseek · $route',
          style: Theme.of(context).textTheme.titleSmall,
        ),
      );
      if (!ctrl.isSoulseek) {
        final matches = ctrl.iphoneMatches;
        if (matches.isEmpty) {
          children.add(
            Text(
              ctrl.soulseekSearching
                  ? 'Searching Soulseek…'
                  : 'No Soulseek matches',
            ),
          );
        }
        for (final item in matches.take(ctrl.iphoneLimit)) {
          children.add(
            SearchResultRow(
              item: item,
              depth: 0,
              selectionMode: false,
              selected: false,
              expanded: false,
              loadingChildren: false,
              loadingMore: false,
              playing: false,
              previewState: 'idle',
              onTap: () => _downloadOne(item),
              onDownload: () => _downloadOne(item),
              onLongPress: () => _openResultMenu(ctrl, 0, item),
              onLoadMore: () {},
            ),
          );
        }
        if (matches.length > ctrl.iphoneLimit) {
          children.add(
            TextButton(
              onPressed: ctrl.moreIPhoneMatches,
              child: const Text('More Soulseek matches'),
            ),
          );
        }
        if (ctrl.remoteEnabled && ctrl.remoteError == null) {
          children.add(
            Text(
              ctrl.sourceLabel,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          );
        }
      }
    }
    // One list, no pages (5.2 P1): the rows are built lazily as they
    // scroll in, so 2,000 results cost what's on screen.
    final rows = ctrl.visibleRows(withGet: !ctrl.selectionMode);
    final groups =
        <
          ({
            int startIndex,
            SearchTreeRow root,
            List<(int, SearchTreeRow)> children,
          })
        >[];
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      if (r.depth == 0 || groups.isEmpty) {
        groups.add((startIndex: i, root: r, children: []));
      } else {
        groups.last.children.add((i, r));
      }
    }
    final transfers = {
      for (final transfer
          in ctrl.soulseek?.transfers ?? const <SoulseekTransfer>[])
        transfer.id: transfer,
    };
    final job = widget.downloads?.currentJob;
    if (!ctrl.editingQuery && rows.isEmpty) {
      _appendEmpty(ctrl, children, hasLocal: hasLocalForMode);
    }

    final hPad = Tokens.pagePad(context);
    final noMotion = MediaQuery.disableAnimationsOf(context);
    if (_seenPlaceKey != _placeKey) {
      _seenPlaceKey = _placeKey;
      _seenRowKeys.clear();
    }
    final animateStreamed =
        !noMotion && ctrl.isSoulseek && ctrl.soulseekSearching;
    final hadSeenBefore = _seenRowKeys.isNotEmpty;
    return CustomScrollView(
      key: const ValueKey('search-results'),
      controller: _resultsScroll,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPad, topPadding + 6, hPad, 0),
          sliver: SliverList.list(children: children),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            hPad,
            0,
            hPad,
            24 + bottomPadding + (ctrl.selectionMode ? 60 : 0),
          ),
          sliver: SliverList.builder(
            key: ValueKey(_placeKey),
            itemCount: groups.length + 1,
            itemBuilder: (context, gi) {
              if (gi == groups.length) return _moreFooter(ctrl);
              final g = groups[gi];
              // Near the end: ask Qobuz/Deezer for the next page (P2).
              if (gi >= groups.length - 10 &&
                  ctrl.canLoadMore &&
                  !ctrl.loadingMoreResults &&
                  ctrl.loadMoreError == null) {
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => unawaited(ctrl.loadMoreResults()),
                );
              }
              final rk = ctrl.resultKey(g.root.item);
              final isFresh =
                  _seenRowKeys.add(rk) && hadSeenBefore && animateStreamed;
              Widget wrapFresh(Widget w) => isFresh
                  ? TweenAnimationBuilder<double>(
                      key: ValueKey('fresh:$rk'),
                      tween: Tween(begin: 0, end: 1),
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOut,
                      builder: (_, v, child) =>
                          Opacity(opacity: v, child: child),
                      child: w,
                    )
                  : w;
              final rootWidget = _buildResultRow(
                ctrl,
                g.startIndex,
                g.root.item,
                depth: g.root.depth,
                transfers: transfers,
                job: job,
              );
              final mType = '${g.root.item['media_type'] ?? 'track'}';
              if (mType != 'album' && mType != 'artist') {
                return wrapFresh(rootWidget);
              }
              final open = g.children.isNotEmpty;
              final childWidgets = [
                for (final (idx, child) in g.children) ...[
                  if (child.item['media_type'] == 'load_more_artist')
                    Builder(
                      builder: (context) {
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => ctrl.autoLoadArtistAlbums(child.item),
                        );
                        return _buildResultRow(
                          ctrl,
                          idx,
                          child.item,
                          depth: child.depth,
                          transfers: transfers,
                          job: job,
                        );
                      },
                    )
                  else
                    _buildResultRow(
                      ctrl,
                      idx,
                      child.item,
                      depth: child.depth,
                      transfers: transfers,
                      job: job,
                    ),
                ],
              ];
              return AnimatedContainer(
                duration: noMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                margin: EdgeInsets.symmetric(vertical: open ? 6 : 0),
                decoration: open
                    ? BoxDecoration(
                        color: context.tones.surface.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(Tokens.radiusCard),
                        border: Border.all(color: context.tones.edge),
                      )
                    : const BoxDecoration(),
                clipBehavior: open ? Clip.antiAlias : Clip.none,
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      rootWidget,
                      AnimatedSize(
                        duration: noMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child: AnimatedOpacity(
                          duration: noMotion
                              ? Duration.zero
                              : const Duration(milliseconds: 180),
                          opacity: open ? 1 : 0,
                          child: open
                              ? Padding(
                                  padding: const EdgeInsets.only(
                                    left: 8,
                                    right: 8,
                                    bottom: 6,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: childWidgets,
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        // The back-to-top action floats 16 px above the measured dock.
        // Leave its tap target plus the usual 8 px gap below the last Get.
        if (floatingTop)
          SliverToBoxAdapter(
            child: ValueListenableBuilder(
              valueListenable: _showTop,
              builder: (context, show, _) =>
                  SizedBox(height: show ? kMinInteractiveDimension : 0),
            ),
          ),
      ],
    );
  }

  /// Under the last row: loading more, or why more couldn't load.
  Widget _moreFooter(SearchTabController ctrl) {
    if (ctrl.loadingMoreResults) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (ctrl.loadMoreError case final why?) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                "Couldn't load more: $why",
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            ),
            TextButton(
              onPressed: ctrl.retryLoadMore,
              child: const Text('Try again'),
            ),
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  /// Nothing to list: every result filtered out, or nothing found.
  void _appendEmpty(
    SearchTabController ctrl,
    List<Widget> out, {
    required bool hasLocal,
  }) {
    if (ctrl.resultCounts.total > 0) {
      out.add(
        SearchEmptyState(
          icon: Icons.filter_alt_off_rounded,
          message:
              'Your filters hide all ${thousands(ctrl.resultCounts.total)} '
              'results',
          actionLabel: 'Clear filters',
          onAction: ctrl.clearFilters,
        ),
      );
      return;
    }
    if (ctrl.remoteError != null ||
        ctrl.searchingLocal ||
        ctrl.soulseekSearching ||
        (ctrl.offerSearchRetry && !ctrl.confirmedEmpty)) {
      return;
    }
    final q = ctrl.activeQuery;
    if (ctrl.isSoulseek && ctrl.soulseek != null) {
      final m = noAnswersMessage(
        q,
        direct: ctrl.soulseek?.iphoneMode == IPhoneSoulseekMode.direct,
      );
      out.add(
        SearchEmptyState(
          icon: Icons.travel_explore_rounded,
          message: m.line,
          actionLabel: m.action.label,
          onAction: () => unawaited(_saveWish(ctrl)),
          compact: hasLocal,
        ),
      );
      return;
    }
    out.add(
      SearchEmptyState(
        icon: Icons.search_off_rounded,
        message: hasLocal
            ? 'Nothing on ${ctrl.sourceLabel} for this search; your library '
                  'has the matches above.'
            : ctrl.remoteEnabled
            ? 'Nothing on ${ctrl.sourceLabel} matches “$q”. Try fewer words.'
            : 'Nothing in your library matches “$q”.',
        compact: hasLocal,
      ),
    );
  }

  /// A source that failed or can't search: what's wrong and the one thing
  /// that fixes it (Settings, notifications, or try again).
  Widget _problemState(
    SearchTabController ctrl, {
    required VoidCallback? openAuth,
    required bool compact,
  }) {
    // main.dart deliberately refuses direct provider connections on iOS.
    // Re-entering credentials or retrying cannot change the route.
    if (context.isIPhone && !ctrl.isSoulseek) {
      final view = switch (ctrl.viewMode) {
        SearchViewMode.artists => LibraryView.artists,
        SearchViewMode.albums => LibraryView.albums,
        SearchViewMode.tracks => LibraryView.tracks,
      };
      return SearchEmptyState(
        icon: Icons.vpn_lock_outlined,
        message:
            'Search ${ctrl.sourceLabel} on a protected computer. '
            'This iPhone can’t verify the provider VPN and DNS.',
        actionLabel: 'Open in Library',
        onAction: () => widget.onOpenInLibrary(view, ctrl.activeQuery),
        compact: compact,
      );
    }
    final block = ctrl.remoteBlock;
    final soulseek = ctrl.soulseek;
    final (String label, VoidCallback run) = switch (block) {
      // iPhone: a second login elsewhere, the account online on another
      // device or no connection chosen: the session sheet, whose Start
      // session keeps the take-over choice. A search never signs in here.
      SoulseekBlock.kicked ||
      SoulseekBlock.inUseElsewhere ||
      SoulseekBlock.chooseMode
          when ctrl.isSoulseek &&
              soulseek != null &&
              soulseek.isIPhone &&
              (block != SoulseekBlock.chooseMode ||
                  soulseek.iphoneMode == null ||
                  soulseek.kicked) =>
        ('Open Soulseek', () => unawaited(_openIPhoneSession(ctrl, soulseek))),
      SoulseekBlock.notifications when soulseek != null => (
        'Turn on notifications',
        () => unawaited(soulseek.platform.openNotificationSettings()),
      ),
      SoulseekBlock.disabled ||
      SoulseekBlock.credentials ||
      SoulseekBlock.port when openAuth != null => ('Open Settings', openAuth),
      _ when ctrl.missingCredentials && openAuth != null => (
        'Open Settings',
        openAuth,
      ),
      _
          when ctrl.isSoulseek &&
              soulseek != null &&
              !soulseek.isConnected &&
              block != SoulseekBlock.noVpn =>
        ('Go online', () => unawaited(ctrl.retrySearch())),
      _ => ('Try again', () => unawaited(ctrl.retrySearch())),
    };
    return SearchEmptyState(
      icon: block == SoulseekBlock.noVpn
          ? Icons.vpn_lock_rounded
          : Icons.cloud_off_rounded,
      message: ctrl.isSoulseek && ctrl.soulseekIncomplete
          ? 'Replies were incomplete. This iPhone was busy.'
          : block == SoulseekBlock.noVpn
          ? "This phone's VPN is off. Turn it on, then try again."
          : ctrl.isSoulseek &&
                soulseek?.iphoneMode == IPhoneSoulseekMode.direct &&
                block == null
          ? ctrl.remoteError!
          : "Couldn't search ${ctrl.sourceLabel}: ${ctrl.remoteError}",
      actionLabel: label,
      onAction: run,
      problem: true,
      compact: compact,
    );
  }

  /// The session sheet from a Search problem; a session the user opened
  /// there runs the query on screen once.
  Future<void> _openIPhoneSession(
    SearchTabController ctrl,
    SoulseekSession session,
  ) async {
    final query = ctrl.activeQuery;
    await showSoulseekSheet(context, session);
    if (!mounted ||
        query.isEmpty ||
        ctrl.activeQuery != query ||
        !ctrl.isSoulseek ||
        session.connectedRoute == null) {
      return;
    }
    await ctrl.retrySearch();
  }

  /// iPhone: what was actually searched, "Search as typed", "Did you
  /// mean?" and, once [finished], what is known about a quiet, locked or
  /// filtered outcome. Null when there is nothing to say.
  Widget? _queryNotes(SearchTabController ctrl, {required bool finished}) {
    if (ctrl.soulseek?.isIPhone != true || ctrl.editingQuery) return null;
    final direct = ctrl.soulseek?.iphoneMode == IPhoneSoulseekMode.direct;
    final searched = ctrl.typedQuery == null ? null : ctrl.searchedText;
    final counts = ctrl.resultCounts;
    final settled = finished && !ctrl.soulseekSearching && ctrl.isSoulseek;
    final hidden = settled && counts.shown > 0 && counts.shown < counts.total
        ? counts.total - counts.shown
        : 0;
    final hints = settled
        ? soulseekSearchHints(
            locked: direct ? ctrl.lockedHidden : 0,
            hidden: hidden,
          )
        : const <String>[];
    final choices = ctrl.didYouMean;
    if (!SoulseekQueryNotes.shows(
      searched: searched,
      choices: choices,
      hints: hints,
    )) {
      return null;
    }
    return SoulseekQueryNotes(
      searched: searched,
      typed: ctrl.typedQuery,
      onSearchAsTyped: ctrl.offersAsTyped
          ? () => unawaited(ctrl.searchAsTyped())
          : null,
      choices: choices,
      onChoose: (c) => unawaited(ctrl.chooseSpelling(c)),
      hints: hints,
      hintAction: hidden > 0 ? 'Clear filters' : null,
      onHintAction: hidden > 0 ? ctrl.clearFilters : null,
    );
  }

  Widget _buildResultRow(
    SearchTabController ctrl,
    int index,
    Map<String, Object?> item, {
    required int depth,
    required Map<String, SoulseekTransfer> transfers,
    required DownloadJob? job,
  }) {
    final mType = '${item['media_type'] ?? 'track'}';
    if (mType == 'track' &&
        item['source'] == 'soulseek' &&
        ctrl.ownsTrack(item)) {
      item = {...item, 'is_in_library': true};
    }
    final previewable =
        item['source'] != 'soulseek' &&
        mType == 'track' &&
        item['previewable'] != false;
    if (mType == 'get_album') {
      final album = item['album_result']! as Map<String, Object?>;
      return Padding(
        padding: EdgeInsets.only(left: depth * 16.0, right: 12, bottom: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            IconButton(
              tooltip: album['source'] == 'soulseek'
                  ? 'Folder details'
                  : 'Album details',
              icon: const Icon(Icons.more_horiz_rounded),
              onPressed: () => _openResultMenu(ctrl, index, album),
            ),
            Flexible(
              child: FilledButton(
                onPressed: () => _downloadOne(album),
                child: Text(_getLabel(album), textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
      );
    }
    final soulseek = item['source'] == 'soulseek';
    final transfer = soulseek ? transfers[activeMemberId(item)] : null;
    final failed = transfer?.state == TransferState.failed;
    final progress = switch (transfer?.state) {
      TransferState.transferring => transfer!.progress,
      _
          when !soulseek &&
              job?.state == JobState.downloading &&
              job?.source == item['source'] &&
              job?.metadata['id'] == item['id'] &&
              job?.mediaType == mType =>
        (job!.percent / 100).clamp(0.0, 1.0),
      _ => null,
    };
    return SearchResultRow(
      item: item,
      depth: depth,
      selectionMode: ctrl.selectionMode,
      selected: ctrl.isSelected(item),
      expanded: ctrl.isNodeExpanded(item),
      loadingChildren: ctrl.isNodeLoading(item),
      loadingMore: ctrl.isLoadingMore(item),
      playing: mType == 'track' && ctrl.isRowPlaying(item),
      previewState: ctrl.previewStateFor(item),
      downloadProgress: progress,
      online:
          !soulseek ||
          ctrl.soulseek?.isConnected != false ||
          ctrl.soulseekThrough != null,
      onRetry: failed && _hasAlternates(item)
          ? () => unawaited(_chooseSource(ctrl, item, retry: true))
          : null,
      onTap: () {
        if (ctrl.selectionMode && SearchTabController.isSelectable(item)) {
          ctrl.toggleSelection(item);
        } else if (previewable) {
          unawaited(ctrl.togglePreview(index, item));
        } else if (mType == 'artist' || mType == 'album') {
          unawaited(ctrl.toggleNode(item));
        } else {
          if (ctrl.soulseek?.isIPhone == true && item['source'] == 'soulseek') {
            _downloadOne(item);
          } else {
            _openResultMenu(ctrl, index, item);
          }
        }
      },
      onLongPress: () => ctrl.selectionMode
          ? ctrl.toggleSelection(item)
          : _openResultMenu(ctrl, index, item),
      onDownload: () => _downloadOne(item),
      onLoadMore: () => unawaited(ctrl.loadMoreArtistAlbums(item)),
    );
  }

  String _getLabel(Map<String, Object?> item) {
    final household = widget.downloads?.household;
    final destination =
        item['source'] == 'soulseek' && _ctrl.soulseekThrough != null
        ? _ctrl.soulseekThrough!
        : item['source'] == 'soulseek' && _ctrl.soulseek?.isIPhone == true
        ? 'This iPhone'
        : household?.needsComputer('${item['source']}') == true &&
              household!.targetFor('${item['source']}').isEmpty
        ? 'a protected computer'
        : household?.name(household.targetFor('${item['source']}')) ??
              'This phone';
    if (item['source'] == 'soulseek' &&
        normalizedDefaultTier(_ctrl.sourceConfig.defaultQuality) == null) {
      final quality = readResult(item).quality;
      final tier = quality.hiRes
          ? 'Hi-Res'
          : quality.lossless && quality.bitDepth == 16
          ? 'CD Quality'
          : quality.label.isEmpty
          ? 'Original'
          : quality.label;
      return 'Get · $tier · on $destination';
    }
    final tier = normalizedDefaultTier(_ctrl.sourceConfig.defaultQuality);
    return [
      'Get',
      for (final option in kQualityTiers)
        if (option.tier == tier) option.title,
      'on $destination',
    ].join(' · ');
  }

  String? _conversion(Map<String, Object?> item) {
    if (item['source'] != 'soulseek') return null;
    final tier = FormatProfile.tryParseTier(_ctrl.sourceConfig.defaultQuality);
    if (tier == null ||
        !tier.isLossy ||
        !tier.needsConversion(readResult(item).quality)) {
      return null;
    }
    return 'Will be converted to ${tier.transferLabel}';
  }

  bool _hasAlternates(Map<String, Object?> item) =>
      (item['source_count'] as int? ?? 0) > 1;

  Future<void> _chooseSource(
    SearchTabController ctrl,
    Map<String, Object?> item, {
    bool retry = false,
  }) async {
    final sources = item['sources'];
    if (sources is! List) return;
    await showChoiceMenu(
      context,
      title: retry ? 'Try someone else' : 'Choose source',
      entries: [
        for (final (index, source) in sources.indexed)
          if (source is Map &&
              (!retry || source['member_id'] != activeMemberId(item)))
            ChoiceEntry(
              title: '${retry ? 'Get from ' : ''}${source['username']}',
              detail: source['free_slot'] == true
                  ? 'Free slot'
                  : 'Queue · ${source['queue_length']} waiting',
              icon: Icons.person_outline_rounded,
              chosen: !retry && index == item['best_source'],
              onChoose: () {
                if (!mounted) return;
                ctrl.results.chooseSource(item, index);
                if (retry) {
                  _downloadOne(ctrl.results.soulseekSource(item, index));
                }
              },
            ),
      ],
    );
  }

  /// The Search long press: details and actions for one result.
  void _openResultMenu(
    SearchTabController ctrl,
    int index,
    Map<String, Object?> item,
  ) {
    final mType = '${item['media_type'] ?? 'track'}';
    final previewable =
        item['source'] != 'soulseek' &&
        mType == 'track' &&
        item['previewable'] != false;
    final user = item['username'];
    unawaited(
      showSearchResultMenu(context, item, (
        preview: previewable
            ? () => unawaited(ctrl.togglePreview(index, item))
            : null,
        download: mType == 'track' || mType == 'album'
            ? () => _downloadOne(item)
            : null,
        getLabel: _getLabel(item),
        conversion: _conversion(item),
        choose: _hasAlternates(item)
            ? () => unawaited(_chooseSource(ctrl, item))
            : null,
        retry:
            _hasAlternates(item) &&
                ctrl.soulseek?.transfers.any(
                      (t) =>
                          t.id == activeMemberId(item) &&
                          t.state == TransferState.failed,
                    ) ==
                    true
            ? () => unawaited(_chooseSource(ctrl, item, retry: true))
            : null,
        wishlist: item['source'] == 'soulseek' && ctrl.soulseek != null
            ? () => unawaited(_saveWish(ctrl))
            : null,
        select: SearchTabController.isSelectable(item)
            ? () => ctrl.enterSelection(item)
            : null,
        user: switch ((ctrl.soulseek, item['source'], user)) {
          (final SoulseekSession s, 'soulseek', final String name)
              when s.communityAvailable =>
            () => unawaited(showSoulseekUserSheet(context, s, name)),
          _ => null,
        },
      )),
    );
  }

  /// `_refresh_landing_page`'s order: missing-credentials banner (when remote
  /// search is enabled but no account is linked yet), New From Your Artists,
  /// what you play, then the stats.
  List<Widget> _cards(BuildContext context, SearchTabController ctrl) {
    final landing = widget.landing;
    final newReleasesCard = _buildNewReleasesCard(context);
    return [
      const NotificationsOffBanner(),
      if (ctrl.remoteEnabled &&
          !ctrl.hasAnyCredentials &&
          widget.onOpenSettings != null)
        MissingCredentialsBanner(
          onConnect: () => widget.onOpenSettings!(SettingsPage.account),
        ),
      ?newReleasesCard,
      if (landing.mostPlayed.isNotEmpty)
        LandingCard(
          title: 'Most Listened Tracks',
          icon: Icons.replay_rounded,
          child: Column(
            children: [
              for (final (i, t) in landing.mostPlayed.indexed)
                _RankedRow(
                  rank: i + 1,
                  leading: Icon(
                    Icons.play_circle_filled_rounded,
                    color: Theme.of(context).colorScheme.primary,
                    size: 18,
                  ),
                  title: _or(t.title, 'Untitled'),
                  subtitle: _or(t.artist, 'Unknown Artist'),
                  trailing: _PlaysPill(count: t.count),
                  tooltip: 'Play ${t.title ?? ''}',
                  onTap: () => widget.onPlayTrack(t.path),
                ),
            ],
          ),
        ),
      if (landing.topArtists.isNotEmpty)
        LandingCard(
          title: 'Most Listened Artists',
          icon: CategoryIcons.artist,
          child: _topList(
            landing.topArtists,
            CategoryIcons.artist,
            LibraryView.artists,
            (r) => '${r.plays} plays • ${r.secondary} tracks',
          ),
        ),
      if (landing.topGenres.isNotEmpty)
        LandingCard(
          title: 'Most Listened Genres',
          icon: CategoryIcons.genre,
          child: _topList(
            landing.topGenres,
            CategoryIcons.genre,
            LibraryView.genres,
            (r) => '${r.plays} plays • ${r.secondary} albums',
          ),
        ),
      if (landing.counts case final c?)
        LandingCard(
          title: 'Library at a Glance',
          icon: Icons.insert_chart_outlined_rounded,
          child: _stats(c),
        ),
    ];
  }

  /// `search.py` `_build_new_releases_card`.
  Widget? _buildNewReleasesCard(BuildContext context) {
    final landing = widget.landing;
    if (!landing.sections.newReleases) return null;
    final releases = landing.newReleases;
    final refreshing = landing.isRefreshingReleases;

    if (releases.isEmpty) {
      if (!refreshing) return null;
      final accent = Theme.of(context).colorScheme.primary;
      return LandingCard(
        title: 'New From Your Artists',
        icon: Icons.new_releases_rounded,
        child: Row(
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Checking your artists for new releases…',
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }

    final albums = releases.where((r) => r.type != 'single').take(12).toList();
    final singles = releases.where((r) => r.type == 'single').take(12).toList();

    return LandingCard(
      title: 'New From Your Artists',
      icon: Icons.new_releases_rounded,
      action: _ReleasesRefreshAction(
        refreshing: refreshing,
        latestSync: landing.latestReleaseSync,
        onRefresh: landing.triggerManualReleasesRefresh,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (albums.isNotEmpty) ...[
            _ReleaseShelf(
              label: 'Albums & EPs',
              items: albums,
              onSelect: _searchRelease,
            ),
            const SizedBox(height: 8),
          ],
          if (singles.isNotEmpty) ...[
            _ReleaseShelf(
              label: 'Singles',
              items: singles,
              onSelect: _searchRelease,
            ),
            const SizedBox(height: 8),
          ],
          Text(
            'From Deezer and MusicBrainz, checked daily. Tap one to search for it.',
            style: TextStyle(color: context.tones.dim, fontSize: 10),
          ),
        ],
      ),
    );
  }

  /// `_build_top_list_content`: tapping a row opens it in the Library.
  Widget _topList(
    List<MostPlayedGroup> rows,
    IconData icon,
    LibraryView view,
    String Function(MostPlayedGroup) subtitle,
  ) {
    final palette = CategoryPalette.of(context);
    final color = view == LibraryView.artists ? palette.artist : palette.genre;
    return Column(
      children: [
        for (final (i, r) in rows.indexed)
          _RankedRow(
            rank: i + 1,
            leading: Icon(icon, color: color, size: 18),
            title: r.name ?? '',
            subtitle: subtitle(r),
            trailing: Icon(
              Icons.arrow_forward_ios_rounded,
              color: context.tones.isLight
                  ? context.tones.dim
                  : Tokens.dim.withValues(alpha: 0.3),
              size: 11,
            ),
            tooltip: 'View ${r.name ?? ''} in Library',
            onTap: () => widget.onOpenInLibrary(view, r.name ?? ''),
          ),
      ],
    );
  }

  /// `_get_library_stats_content`: two rows of two.
  Widget _stats(LibraryCounts c) {
    final palette = CategoryPalette.of(context);
    Widget card(
      String label,
      int count,
      String subtitle,
      IconData icon,
      Color? color,
      LibraryView view,
    ) => Expanded(
      child: _StatCard(
        label: label,
        count: count,
        subtitle: subtitle,
        icon: icon,
        color: color,
        onTap: () => widget.onOpenInLibrary(view, ''),
      ),
    );
    return Column(
      children: [
        Row(
          children: [
            card(
              'Tracks',
              c.tracks,
              'Audio tracks in library',
              CategoryIcons.track,
              palette.track,
              LibraryView.tracks,
            ),
            const SizedBox(width: 12),
            card(
              'Albums',
              c.albums,
              'Full-length releases',
              CategoryIcons.album,
              palette.album,
              LibraryView.albums,
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            card(
              'Artists',
              c.artists,
              'Catalogued creators',
              CategoryIcons.artist,
              palette.artist,
              LibraryView.artists,
            ),
            const SizedBox(width: 12),
            card(
              'Playlists',
              c.playlists,
              'Curated mixes & sets',
              CategoryIcons.playlist,
              palette.playlist,
              LibraryView.playlists,
            ),
          ],
        ),
      ],
    );
  }
}

/// `search.py` `_show_recent_searches`: bounded, scrollable modal bottom sheet
/// listing recent queries. Returns the tapped query or null if dismissed.
Future<String?> showRecentSearchesSheet(
  BuildContext context,
  List<String> searches,
) {
  if (searches.isEmpty) return Future<String?>.value(null);
  return showFrostedSheet<String>(
    context: context,
    backgroundColor: context.tones.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Recent Searches',
              style: TextStyle(
                color: context.tones.text,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            Divider(color: context.tones.border),
            SizedBox(
              height: 300,
              child: Scrollbar(
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  itemCount: searches.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 2),
                  itemBuilder: (_, i) {
                    final q = searches[i];
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        Icons.history_rounded,
                        color: context.tones.dim,
                        size: 18,
                      ),
                      title: Text(
                        q,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: context.tones.text),
                      ),
                      onTap: () => Navigator.of(ctx).pop(q),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SearchModeBar extends StatelessWidget {
  const _SearchModeBar({
    required this.modes,
    required this.labelFor,
    required this.selected,
    required this.onSelect,
  });

  final List<SearchViewMode> modes;
  final String Function(SearchViewMode) labelFor;
  final SearchViewMode selected;
  final ValueChanged<SearchViewMode> onSelect;

  @override
  Widget build(BuildContext context) {
    const views = {
      SearchViewMode.tracks: LibraryView.tracks,
      SearchViewMode.albums: LibraryView.albums,
      SearchViewMode.artists: LibraryView.artists,
    };
    final byView = {for (final mode in modes) views[mode]!: mode};
    return ViewBar(
      views: byView.keys.toList(),
      selected: views[selected]!,
      onSelect: (view) => onSelect(byView[view]!),
      labelFor: (view) => labelFor(byView[view]!),
      grouped: true,
    );
  }
}

/// `search.py` `_build_releases_refresh_button`.
class _ReleasesRefreshAction extends StatelessWidget {
  const _ReleasesRefreshAction({
    required this.refreshing,
    required this.latestSync,
    required this.onRefresh,
  });

  final bool refreshing;
  final ReleaseSyncEntry? latestSync;
  final VoidCallback onRefresh;

  static String tooltipFor(ReleaseSyncEntry? sync, {DateTime? now}) {
    final finishedAt = sync?.finishedAt;
    if (finishedAt == null) return 'Check for new releases now';
    final dt = DateTime.fromMillisecondsSinceEpoch((finishedAt * 1000).round());
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    final dtDay = DateTime(dt.year, dt.month, dt.day);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final String timeStr;
    if (dtDay == today) {
      timeStr = 'Today $hh:$mm';
    } else if (dtDay == today.subtract(const Duration(days: 1))) {
      timeStr = 'Yesterday $hh:$mm';
    } else {
      const months = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ];
      final dd = dt.day.toString().padLeft(2, '0');
      timeStr = '${months[dt.month - 1]} $dd, $hh:$mm';
    }
    return 'Check for new releases (Last checked: $timeStr)';
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    if (refreshing) {
      return SizedBox(
        width: 28,
        height: 28,
        child: Center(
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: accent),
          ),
        ),
      );
    }
    return IconButton(
      icon: const Icon(Icons.refresh_rounded, size: 18),
      color: context.tones.dim,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      tooltip: tooltipFor(latestSync),
      onPressed: onRefresh,
    );
  }
}

/// Horizontal New From Your Artists shelf with prev/next chevron controls
/// (`_build_shelf_header`, `_shelf_nav`, `_release_tile`).
class _ReleaseShelf extends StatefulWidget {
  const _ReleaseShelf({
    required this.label,
    required this.items,
    required this.onSelect,
  });

  final String label;
  final List<ReleaseItem> items;
  final ValueChanged<ReleaseItem> onSelect;

  @override
  State<_ReleaseShelf> createState() => _ReleaseShelfState();
}

class _ReleaseShelfState extends State<_ReleaseShelf> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _nudge(double delta) {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final target = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              widget.label,
              style: TextStyle(
                color: context.tones.dim,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (widget.items.length > 3)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left_rounded, size: 18),
                    color: context.tones.dim,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                    tooltip: 'Scroll left',
                    onPressed: () => _nudge(-260),
                  ),
                  const SizedBox(width: 2),
                  IconButton(
                    icon: const Icon(Icons.chevron_right_rounded, size: 18),
                    color: context.tones.dim,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                    tooltip: 'Scroll right',
                    onPressed: () => _nudge(260),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 196,
          child: ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            itemCount: widget.items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (_, i) => _ReleaseTile(
              release: widget.items[i],
              onTap: () => widget.onSelect(widget.items[i]),
            ),
          ),
        ),
      ],
    );
  }
}

const _releaseTypeLabels = {'album': 'Album', 'ep': 'EP', 'single': 'Single'};

class _ReleaseTile extends StatelessWidget {
  const _ReleaseTile({required this.release, required this.onTap});

  final ReleaseItem release;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const size = 116.0;
    final kind = _releaseTypeLabels[release.type] ?? 'Release';
    return Tooltip(
      message: '${release.title} · ${release.artist}',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: SizedBox(
          width: size,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Artwork(
                  path: release.cover.isEmpty ? null : release.cover,
                  size: size,
                  radius: 10,
                  placeholder: Icons.album_rounded,
                  placeholderSize: 36,
                  cacheWidth: (size * 2).toInt(),
                ),
                const SizedBox(height: 4),
                Text(
                  release.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  release.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.tones.dim, fontSize: 11),
                ),
                const SizedBox(height: 2),
                Text(
                  '$kind · ${releaseDateLabel(release.date)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.tones.textTertiary,
                    fontSize: 10,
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

String _or(String? v, String fallback) =>
    (v == null || v.isEmpty) ? fallback : v;

/// search.py `_build_landing_card`.
class LandingCard extends StatelessWidget {
  const LandingCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.action,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return GlassCard(
      margin: const EdgeInsets.only(bottom: 16),
      flat: context.tones.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _IconBadge(icon: icon, color: accent, alpha: 0.12),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (action != null) ...[const SizedBox(width: 8), action!],
            ],
          ),
          Divider(color: context.tones.borderSubtle, height: 18),
          child,
        ],
      ),
    );
  }
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({
    required this.icon,
    required this.color,
    required this.alpha,
  });

  final IconData icon;
  final Color color;
  final double alpha;

  @override
  Widget build(BuildContext context) => Container(
    width: 28,
    height: 28,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: color.withValues(alpha: alpha),
      borderRadius: BorderRadius.circular(Tokens.tileRadius(28)),
    ),
    child: Icon(icon, color: color, size: 15),
  );
}

/// ui/tokens.py RANK_COLORS: gold, silver, bronze; DIM below.
const _rankColors = {
  1: Color(0xFFFFD60A),
  2: Color(0xFFAEAEB2),
  3: Color(0xFFFF9F0A),
};

/// One row of a Most Listened card: the rank badge, an icon, two lines and
/// a trailing widget.
class _RankedRow extends StatelessWidget {
  const _RankedRow({
    required this.rank,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.tooltip,
    required this.onTap,
  });

  final int rank;
  final Widget leading;
  final String title;
  final String subtitle;
  final Widget trailing;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final rankColor = context.status(_rankColors[rank] ?? context.tones.dim);
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: rank <= 3
                        ? rankColor.withValues(alpha: 0.12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(Tokens.tileRadius(22)),
                  ),
                  child: Text(
                    '$rank',
                    style: TextStyle(
                      color: rankColor,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                leading,
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaysPill extends StatelessWidget {
  const _PlaysPill({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(Tokens.radiusPill),
      ),
      child: Text(
        '$count plays',
        style: TextStyle(
          color: accent,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// search.py `_build_stat_card`: links to that Library view.
class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.count,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String label;
  final int count;
  final String subtitle;
  final IconData icon;

  /// Null: the accent.
  final Color? color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return Tooltip(
      message: 'View $label in Library',
      child: GlassCard(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _IconBadge(icon: icon, color: c, alpha: 0.14),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.tones.dim,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  color: context.tones.isLight
                      ? context.tones.dim
                      : Tokens.dim.withValues(alpha: 0.35),
                  size: 11,
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              thousands(count),
              style: TextStyle(
                color: context.tones.text,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.tones.textTertiary, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }
}

/// Python's `f"{n:,}"`.
String thousands(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}
