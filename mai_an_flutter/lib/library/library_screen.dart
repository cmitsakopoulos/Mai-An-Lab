import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_core/song_match.dart' show EditKind;

import '../core/haptics.dart';
import '../core/notify.dart';
import '../data/browse_queries.dart';
import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../player/ui/mini_player.dart';
import '../settings/settings_search.dart';
import '../sync/send.dart';
import '../sync/sync_manager.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'browse_controller.dart';
import 'browse_view.dart';
import 'coming_ui.dart';
import '../convert/transcoder.dart';
import 'convert_copies.dart';
import 'grey_actions.dart';
import 'play_songs.dart';
import 'library_controller.dart';
import 'live_track_row.dart';
import 'scan_banner.dart';
import 'library_dialogs.dart';
import 'playlist_actions.dart';
import 'selection.dart';
import 'song_cover.dart';
import 'edit_sheet.dart';
import 'track_menu.dart';
import '../settings/friend_cards_ui.dart' show cardFriends, sendToFriend;
import '../settings/friend_playlists_ui.dart' show addToShared, canAddShared;
import 'track_query.dart';
import 'track_row.dart';
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/selection_bar.dart';
import '../ui/sweep_select.dart';
import '../ui/page_header.dart';
import '../ui/glass_search_bar.dart';

const _appChannel = MethodChannel('mai_an/app');

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.controller,
    required this.browse,
    required this.player,
    required this.haptics,
    this.selection,
    this.onOpenSettings,
    this.sync,
    this.onRedownloadTrack,
    this.onOpenDownloads,
  });

  final LibraryController controller;

  /// The Genres, Artists and Albums views, and which view is open.
  final BrowseController browse;
  final Haptics haptics;

  /// Null until the player has started (after the permission prompts).
  final ValueListenable<PlayerController?> player;

  /// The shell's (AppShell owns back, and with it leaving selection mode).
  /// Null when the screen stands alone (tests): then it owns both, and the
  /// mini player.
  final SelectionController? selection;

  /// The header's settings button and the empty library's two
  /// (main.py `switch_to_settings`); null leaves them out.
  final void Function([SettingsPage?])? onOpenSettings;

  /// The Companion manager: Send to the computer in the menus and the selection
  /// bar. Null leaves them out.
  final CompanionSyncManager? sync;

  /// Long-press → Redownload (Different Quality): opens Search tab on Tracks
  /// with `"<title> <artist>"`.
  final ValueChanged<Track>? onRedownloadTrack;

  /// The Downloads page, from the card of what is coming.
  final VoidCallback? onOpenDownloads;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  LibraryController get controller => widget.controller;
  BrowseController get browse => widget.browse;
  late final _conversion = ConvertCopies(controller, (message) {
    if (mounted) _snack(message);
  }, fixed: () => widget.sync?.keepHere.fixed ?? false);

  bool get _canConvert =>
      controller.canWrite &&
      (isLocalPhoneTranscoderSupported || widget.sync?.isConnected == true);

  void _convert(List<Track> tracks) {
    final sync = widget.sync;
    unawaited(
      _conversion.show(
        context,
        tracks,
        host: sync?.isConnected == true ? sync?.client : null,
        hostName: sync?.macName('Connected computer'),
      ),
    );
  }

  StreamSubscription<String>? _messages;
  StreamSubscription<String>? _libraryMessages;

  /// library.py's multi-select, shared by every view.
  late final SelectionController selection =
      widget.selection ?? SelectionController();
  bool get _standalone => widget.selection == null;

  /// The search box. `show_filtered` (the Search landing) sets the query
  /// from outside, so the box follows the controller.
  late final _search = TextEditingController(text: controller.query);

  /// Playlists, from here and from the player's screens.
  late final playlists = PlaylistActions(
    browse: browse,
    player: widget.player,
    haptics: widget.haptics,
    sync: widget.sync,
  );

  @override
  void initState() {
    super.initState();
    PlaylistActions.current = playlists;
    widget.player.addListener(_bindMessages);
    _bindMessages();
    _libraryMessages = controller.messages.listen(_snack);
    controller.addListener(_syncSearch);
    selection.addListener(_onSelection);
  }

  /// Selecting began or ended: the list makes room for the bar. What is
  /// ticked is for the rows and the bar to show.
  late bool _picking = selection.active;
  void _onSelection() {
    if (selection.active != _picking) {
      setState(() => _picking = selection.active);
    }
  }

  void _syncSearch() {
    if (_search.text != controller.query) _search.text = controller.query;
  }

  void _bindMessages() {
    _messages?.cancel();
    _messages = widget.player.value?.messages.listen(_snack);
  }

  void _snack(String text) => notifyText('Library', text);

  @override
  void dispose() {
    widget.player.removeListener(_bindMessages);
    _messages?.cancel();
    _libraryMessages?.cancel();
    controller.removeListener(_syncSearch);
    selection.removeListener(_onSelection);
    if (identical(PlaylistActions.current, playlists)) {
      PlaylistActions.current = null;
    }
    _search.dispose();
    if (_standalone) selection.dispose();
    super.dispose();
  }

  PlayerController? _playerOrSnack() {
    final player = widget.player.value;
    if (player == null) _snack('The player is still starting.');
    return player;
  }

  void _play(Track t) {
    final player = _playerOrSnack();
    if (player == null) return;
    unawaited(
      playSong(
        widget.sync,
        player,
        t,
        context: controller.rows,
        generalView: controller.isGeneralView && !controller.closestMatch,
        say: _snack,
      ),
    );
  }

  /// A track under an album or playlist row plays that album or playlist
  /// from it (`source=("album", artist, album)` / `("playlist", id)`).
  void _playInContext(Track t, List<Track> context) {
    final player = _playerOrSnack();
    if (player == null) return;
    unawaited(playSong(widget.sync, player, t, context: context, say: _snack));
  }

  /// [tracks] from the top, those that can play now.
  Future<void> _playAll(List<Track> tracks) async {
    final player = _playerOrSnack();
    if (player == null) return;
    final rows = await playableNow(widget.sync, player, tracks);
    if (rows.length < tracks.length) {
      _snack(leftOut(tracks.length - rows.length));
    }
    if (rows.isNotEmpty) await player.playTrack(rows.first, context: rows);
  }

  /// The genre row's play button: its tracks, newest first, from the top.
  Future<void> _playGenre(GenreRow g) async {
    final player = _playerOrSnack();
    if (player == null) return;
    final tracks = await browse.genreTracks(g.name);
    if (tracks.isEmpty) {
      _snack('No tracks found for ${g.name}');
      return;
    }
    await _playAll(tracks);
  }

  @override
  Widget build(BuildContext context) {
    final screen = _screen();
    if (!_standalone) return screen;
    // Standalone, the screen is the root: back leaves selection mode, then
    // sends the app to the background (AppShell does this in the app).
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (selection.active) {
          selection.exit();
          return;
        }
        _appChannel.invokeMethod('moveTaskToBack').ignore();
      },
      child: screen,
    );
  }

  Widget _screen() {
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([controller, browse]),
        builder: (context, _) {
          final hPad = Tokens.pagePad(context);
          // Tracks alone still has its choice of songs.
          final scopes =
              _hasScopes && browse.views.contains(LibraryView.tracks);
          final showViewBar = browse.views.length >= 2 || scopes;
          final scoped =
              scopes &&
              browse.view == LibraryView.tracks &&
              controller.scope != LibraryScope.all;
          return PageHeader(
            title: 'Library',
            caption: _caption(),
            actions: [
              if (browse.view == LibraryView.playlists && controller.canWrite)
                Builder(
                  builder: (button) => HeaderAction(
                    icon: Icons.add_rounded,
                    tooltip: 'New playlist',
                    accent: true,
                    onPressed: () =>
                        playlists.createMenu(context, anchor: button),
                  ),
                ),
              _sortMenu(),
              if (controller.canScan)
                HeaderAction(
                  icon: controller.cancelScan == null
                      ? Icons.refresh_rounded
                      : Icons.stop_rounded,
                  tooltip: controller.cancelScan == null
                      ? 'Scan library'
                      : 'Cancel library scan',
                  accent: true,
                  onPressed: controller.scanning
                      ? controller.cancelScan
                      : controller.scan,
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
                controller: _search,
                hintText: 'Search artists, albums, tracks…',
                grouped: true,
                margin: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
                onChanged: controller.setQuery,
                onClear: () {
                  _search.clear();
                  controller.setQuery('');
                },
              ),
              if (showViewBar)
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
                  child: ViewBar(
                    views: browse.views,
                    selected: browse.view,
                    onSelect: browse.setView,
                    grouped: true,
                    // The icon says what is listed; on another view it is
                    // the note again.
                    tracksLabel: scoped
                        ? 'Tracks, ${controller.scope.label}'
                        : null,
                    tracksIcon: scoped ? _scopeIcon(controller.scope) : null,
                    onTracksMenu: scopes ? _scopeMenu : null,
                  ),
                ),
              // Always there, folded to nothing between scans: a scan
              // redraws the banner only (PLAN_SCAN_UI.md S1).
              ScanBanner(state: controller.scanState),
            ],
            child: Builder(builder: _body),
          );
        },
      ),
    );
  }

  /// The header caption: how many items the current view shows.
  String? _caption() {
    final c = controller;
    final b = browse;
    if (c.state != LoadState.ready) return null;
    if (b.view == LibraryView.tracks) {
      final filtered = c.rows.length != c.everything;
      return filtered
          ? '${c.rows.length} of ${c.everything} tracks${c.closestMatch ? ' · closest' : ''}'
          : '${c.everything} track${c.everything == 1 ? '' : 's'}';
    }
    if (b.loading && b.rows.isEmpty) return null;
    final unit = b.view.label.toLowerCase();
    final filtered = b.shown != b.total;
    return filtered
        ? '${b.shown} of ${b.total} $unit${b.closestMatch ? ' · closest' : ''}'
        : '${b.total} $unit';
  }

  Widget _body(BuildContext context) {
    final shellBottom = ShellInsets.bottomOf(context);
    final topChromeHeight = HeaderInsets.topOf(context);
    final listBottomPad =
        shellBottom + (_picking ? SelectionBar.tall + 8 : 0.0) + 16.0;

    final content = switch (controller.state) {
      LoadState.loading => const Center(child: CircularProgressIndicator()),
      LoadState.error => _ErrorView(message: controller.error ?? ''),
      LoadState.ready => Stack(
        fit: StackFit.expand,
        children: [
          if (controller.everything == 0 && !controller.scanning)
            _emptyRoom(
              context,
              EdgeInsets.only(top: topChromeHeight, bottom: shellBottom),
              _EmptyLibrary(
                sync: widget.sync,
                onPair: widget.onOpenSettings == null || widget.sync == null
                    ? null
                    : () => widget.onOpenSettings!(SettingsPage.companion),
                onFolder: widget.onOpenSettings == null
                    ? null
                    : () => widget.onOpenSettings!(SettingsPage.storage),
              ),
            )
          else
            FadeOnChange(
              of: browse.view,
              child: _sweeps(
                top: topChromeHeight,
                bottom: listBottomPad,
                child: browse.view == LibraryView.tracks
                    ? _tracksList(
                        topPadding: topChromeHeight,
                        bottomPadding: listBottomPad,
                      )
                    : BrowseList(
                        controller: browse,
                        player: widget.player,
                        onPlayTrack: _playInContext,
                        onTrackMenu: _trackMenu,
                        onAlbumMenu: _albumMenu,
                        onArtistMenu: _artistMenu,
                        coming: widget.sync?.coming,
                        onComing: _comingTap,
                        onDownload: _albumDownload,
                        onPlayGenre: _playGenre,
                        selection: selection,
                        playlists: playlists,
                        topPadding: topChromeHeight,
                        bottomPadding: listBottomPad,
                      ),
              ),
            ),
        ],
      ),
    };

    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        // It rises from behind the bars at the bottom, and goes back there.
        Positioned(
          left: 0,
          right: 0,
          bottom: shellBottom,
          child: ListenableBuilder(
            listenable: selection,
            builder: (context, _) => Reveal(
              child: !selection.active
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _SelectionBar(
                        selection: selection,
                        onPlay: () => _selectionPlay(replace: true),
                        onQueue: () => _selectionPlay(replace: false),
                        onAddToPlaylist: () =>
                            _addToPlaylist(selection.all, fromSelection: true),
                        canWritePlaylists: controller.canWrite,
                        sendTarget: _keepTarget,
                        onSend: () => _send(selection.tracks),
                        onConvert: _canConvert
                            ? () => _convert(selection.all)
                            : null,
                        keptAs: _keptAs,
                        listed: [for (final (_, t) in _listed()) t],
                        onAll: _selectAll,
                        onKeep: () {
                          final songs = selection.grey;
                          selection.exit();
                          unawaited(_keepGrey(songs));
                        },
                      ),
                    ),
            ),
          ),
        ),
        if (_standalone)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ValueListenableBuilder(
              valueListenable: widget.player,
              builder: (context, player, _) => player == null
                  ? const SizedBox.shrink()
                  : SafeArea(top: false, child: MiniPlayer(player: player)),
            ),
          ),
      ],
    );
  }

  /// The songs listed now, from the top, each with what its row is known by:
  /// in a view that opens in place, those of the rows that are open.
  List<(Object, Track)> _listed() => browse.view == LibraryView.tracks
      ? [for (final t in controller.rows) (SelectionController.keyOf(t), t)]
      : [
          for (final n in browse.rows)
            if (n is TrackNode) (n.key, n.track),
        ];

  /// Holding a song in [child] and moving on picks the songs passed over.
  Widget _sweeps({
    required double top,
    required double bottom,
    required Widget child,
  }) => SweepSelect<Track>(
    rows: _listed,
    picking: () => selection.active,
    onStart: selection.startSweep,
    onSweep: selection.sweep,
    onEnd: selection.endSweep,
    onHeld: () => widget.haptics.trigger('long_press'),
    onStep: () => widget.haptics.trigger('select'),
    insets: EdgeInsets.only(top: top, bottom: bottom),
    child: child,
  );

  /// Ticks every song listed, or none of them when all are.
  void _selectAll() {
    final songs = [for (final (_, t) in _listed()) t];
    widget.haptics.trigger('select');
    selection.setAll(songs, on: !selection.hasAll(songs));
  }

  /// The quality this phone keeps the songs that come to it in.
  FormatProfile get _keptAs =>
      widget.sync?.keepHere.format ?? FormatProfile.original;

  /// [empty] in the middle of the page, clear of the [chrome] over it. An
  /// iPhone on its side, or with its largest text, has no room for it all:
  /// there it scrolls under the header and the dock, as the lists do.
  Widget _emptyRoom(BuildContext context, EdgeInsets chrome, Widget empty) {
    if (Theme.of(context).platform != TargetPlatform.iOS) {
      return Padding(padding: chrome, child: empty);
    }
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: chrome,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0, box.maxHeight - chrome.vertical),
          ),
          child: empty,
        ),
      ),
    );
  }

  Widget _tracksList({
    required double topPadding,
    required double bottomPadding,
  }) => CustomScrollView(
    key: PageStorageKey('library-tracks-${browse.listing}'),
    slivers: [
      SliverPadding(
        padding: EdgeInsets.only(top: topPadding),
        sliver: SliverToBoxAdapter(child: Builder(builder: _listHeader)),
      ),
      SliverPadding(
        padding: EdgeInsets.only(bottom: bottomPadding),
        sliver: SliverFadeOnChange(
          of: controller.scope,
          // A fixed extent lets Flutter lay out only the visible rows and
          // jump-scroll without measuring the rest.
          sliver: SliverFixedExtentList.builder(
            itemExtent: TrackRow.heightOf(context),
            itemCount: controller.rows.length,
            itemBuilder: (context, i) {
              final t = controller.rows[i];
              return LiveTrackRow(
                track: t,
                player: widget.player,
                selection: selection,
                onPlay: () => _play(t),
                onMenu: () => _trackMenu(t),
                coming: widget.sync?.coming,
                onComing: _comingTap,
                offers: controller.scope == LibraryScope.away,
              );
            },
          ),
        ),
      ),
    ],
  );

  VoidCallback? _comingTap(Track t) =>
      comingTap(widget.sync, t, say: _snack, ask: context);

  /// An album's own download button.
  Widget? _albumDownload(List<Track> grey, int here) => switch (widget.sync) {
    final sync? when grey.isNotEmpty => ComingAll(
      sync: sync,
      songs: grey,
      total: here + grey.length,
      say: _snack,
    ),
    _ => null,
  };

  /// A new phone: nothing is here to tell apart, and the one thing to do is
  /// to download.
  bool get _bare => controller.everything == controller.greyCount;

  /// Whether there is a choice of which songs Tracks lists: some are not on
  /// this phone.
  bool get _hasScopes =>
      controller.greyCount > 0 &&
      !(_bare && controller.scope == LibraryScope.all);

  static IconData _scopeIcon(LibraryScope s) => switch (s) {
    LibraryScope.all => CategoryIcons.track,
    LibraryScope.here => Icons.smartphone_rounded,
    LibraryScope.away => Icons.cloud_outlined,
  };

  /// All, On this phone or Not on this phone, from the Tracks icon at
  /// [anchor]: held, or tapped while Tracks is shown.
  Future<void> _scopeMenu(BuildContext anchor) async {
    widget.haptics.trigger('long_press');
    browse.setView(LibraryView.tracks);
    final picked = await showAnchoredMenu<LibraryScope>(
      anchor,
      selected: controller.scope,
      items: [
        for (final s in LibraryScope.values)
          AnchoredMenuItem(
            value: s,
            label: s.label,
            leading: Icon(_scopeIcon(s), size: 20, color: context.tones.dim),
          ),
      ],
    );
    if (!mounted || picked == null || picked == controller.scope) return;
    widget.haptics.trigger('select');
    controller.setScope(picked);
  }

  /// Over the songs, and scrolling away with them: for those this phone
  /// lacks, what is coming and a button for the rest.
  Widget _listHeader(BuildContext context) {
    final hPad = Tokens.pagePad(context), sync = widget.sync;
    if (controller.greyCount == 0 || sync == null) {
      return const SizedBox.shrink();
    }
    final bare = _bare && controller.isGeneralView;
    final away = controller.scope == LibraryScope.away;
    return ComingCard(
      sync: sync,
      // The search leaves its mark on the offer alone.
      songs: !away
          ? controller.grey
          : controller.closestMatch
          ? const []
          : controller.rows,
      found: away && !controller.isGeneralView,
      offer: away || bare,
      title: bare ? 'Download your library' : null,
      say: _snack,
      onOpen: widget.onOpenDownloads,
      margin: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
    );
  }

  /// library.py `_open_sort_menu`: the options depend on the view. Tracks
  /// and Albums share one sort, as in Flet.
  Widget _sortMenu() {
    Widget menu<T extends Object>(
      List<T> values,
      T current,
      String Function(T) label,
      ValueChanged<T> onSelected,
    ) => Builder(
      // The menu grows out of the button, so it needs the button's context.
      builder: (anchor) => HeaderAction(
        icon: Icons.sort_rounded,
        tooltip: 'Sort',
        onPressed: () async {
          final picked = await showAnchoredMenu<T>(
            anchor,
            selected: current,
            items: [
              for (final v in values)
                AnchoredMenuItem<T>(value: v, label: label(v)),
            ],
          );
          if (mounted && picked != null) onSelected(picked);
        },
      ),
    );
    return switch (browse.view) {
      LibraryView.tracks => menu(
        LibrarySort.values,
        controller.sort,
        (s) => s.label,
        controller.pickSort,
      ),
      LibraryView.albums => menu(
        LibrarySort.values,
        controller.sort,
        (s) => s.label,
        controller.pickSort,
      ),
      LibraryView.artists => menu(
        ArtistSort.values,
        browse.artistSort,
        (s) => s.label,
        browse.setArtistSort,
      ),
      LibraryView.genres => menu(
        GenreSort.values,
        browse.genreSort,
        (s) => s.label,
        browse.setGenreSort,
      ),
      LibraryView.playlists => menu(
        PlaylistSort.values,
        browse.playlistSort,
        (s) => s.label,
        browse.setPlaylistSort,
      ),
    };
  }

  /// Send to (computer) (5.3 H4): offered unless the computer keeps every
  /// song already.
  CompanionTarget? get _keepTarget => switch (widget.sync) {
    final s? when !s.computerKeepsAll => companionTarget(s),
    _ => null,
  };

  /// library.py `_open_album_context_menu`: Play Album, Add Album to
  /// Queue, Keep Album on the computer.
  void _albumMenu(AlbumRow a) {
    widget.haptics.trigger('long_press');
    final player = widget.player.value;
    final sync = widget.sync;
    final target = _keepTarget;
    final grey = controller.greyOfAlbum(a);
    showFrostedSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                a.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                '${a.displayArtist}  ·  ${(a.trackCount ?? 0) + grey.length} tracks'
                '${grey.isEmpty ? '' : '  ·  ${grey.length} not on this phone'}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: sheet.tones.dim, fontSize: 12),
              ),
            ),
            Divider(height: 1, color: sheet.tones.borderSubtle),
            ListTile(
              leading: const Icon(Icons.play_arrow_rounded),
              title: const Text('Play Album'),
              enabled: player != null,
              onTap: () async {
                Navigator.pop(sheet);
                await _playAll(await browse.albumSongs(a));
              },
            ),
            if (grey.any((t) => t.canGet))
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: Text(
                  'Download ${songsLabel([for (final t in grey)
                    if (t.canGet) t], _keptAs)}',
                ),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(_keepGrey(grey));
                },
              ),
            ListTile(
              leading: const Icon(Icons.playlist_add_rounded),
              title: const Text('Add Album to Queue'),
              enabled: player != null,
              onTap: () async {
                Navigator.pop(sheet);
                final n = await queueSongs(
                  widget.sync,
                  player!,
                  await browse.albumSongs(a),
                  say: _snack,
                );
                if (n == 0) return;
                widget.haptics.trigger('swipe_queue');
                _snack('Added $n tracks to queue.');
              },
            ),
            if (target != null)
              ListTile(
                leading: Icon(target.icon, color: sheet.success),
                title: Text('Send Album to ${target.name}'),
                onTap: () async {
                  Navigator.pop(sheet);
                  final tracks = await browse.albumTracks(a);
                  if (tracks.isEmpty) {
                    _snack('No tracks found for this album.');
                  } else {
                    await keepOnComputer(sync!, tracks);
                  }
                },
              ),
            if (_canConvert)
              ListTile(
                leading: const Icon(Icons.autorenew_rounded),
                title: const Text('Convert…'),
                onTap: () async {
                  Navigator.pop(sheet);
                  final tracks = await browse.albumTracks(a);
                  if (mounted) _convert([...tracks, ...grey]);
                },
              ),
            if (controller.canWrite)
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: const Text('Edit'),
                onTap: () async {
                  Navigator.pop(sheet);
                  final like =
                      (await browse.albumTracks(a)).firstOrNull ??
                      grey.firstOrNull;
                  if (!mounted) return;
                  await _edit(EditKind.album, id: a.id, like: like);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// An artist: Edit, and Download for the songs it lacks.
  void _artistMenu(ArtistRow a) {
    widget.haptics.trigger('long_press');
    final grey = controller.greyOfArtist(a.id);
    showGreyGroupSheet(
      context,
      title: a.displayName,
      songs: grey,
      keep: () => _keepGrey(grey),
      convert: _canConvert
          ? () => _convert([...controller.localOfArtist(a.id), ...grey])
          : null,
      edit: controller.canWrite && a.name != null
          ? () => _edit(EditKind.artist, id: a.id)
          : null,
    );
  }

  /// "Always keep on this phone" for a song that is here (5.0 D.3): marks
  /// it, or unmarks it. Free up space leaves a marked song alone.
  VoidCallback? _keepAction(Track t) {
    final sync = widget.sync, uid = t.songUid;
    if (sync == null || uid == null) return null;
    final on = !sync.keepHere.isKept(uid);
    return () async {
      await sync.keepHere.mark([uid], on: on);
      _snack(
        on
            ? 'Always kept: Clean up leaves it alone'
            : 'Clean up may remove it now',
      );
      if (on) unawaited(sync.fillKeep());
    };
  }

  /// The Edit of a row, which looks like the song [like] where the library
  /// itself has no picture of it.
  Future<void> _edit(EditKind kind, {int? id, String? uid, Track? like}) =>
      editItem(
        context,
        controller,
        kind,
        id: id,
        uid: uid,
        cover: like == null
            ? null
            : (size) => SongCover(
                path: like.playPath,
                artist: like.artist,
                album: like.album,
                size: size,
              ),
        say: _snack,
      );

  Future<void> _editSong(Track t) async {
    final uid = t.songUid ?? await controller.repository?.songUidAt(t.path);
    if (uid != null && mounted) await _edit(EditKind.song, uid: uid, like: t);
  }

  /// Delete from library for a song this phone has no file of.
  Future<void> _deleteGrey(Track t) async {
    final nowhere = (t.place ?? 'Nowhere') == 'Nowhere';
    final ok = await confirmDelete(
      context,
      title: 'Delete from library?',
      message:
          "'${t.title}' is deleted from your library on every device you "
          'have linked, with its play history and its place in playlists.'
          '${nowhere ? '' : '\n\nFiles of it on other devices stay on disk, '
                    'but those devices stop listing them, so the song does '
                    'not come back.'}',
    );
    if (!ok || !mounted) return;
    widget.player.value?.removePath(t.playPath);
    _snack(await controller.deleteGreyFromLibrary(t.songUid!));
  }

  Future<void> _keepGrey(List<Track> songs, [FormatProfile? as]) => keepGrey(
    widget.sync,
    songs,
    say: _snack,
    quiet: true,
    ask: context,
    as: as,
  );

  /// The menu of a song, here or streamed.
  void _trackMenu(Track t) {
    final player = widget.player.value, sync = widget.sync, uid = t.songUid;
    final writable = controller.canWrite, here = t.onPhone;
    void queue({required bool next}) => unawaited(
      queueSongs(sync, player!, [t], next: next, say: _snack).then((n) {
        if (n > 0) widget.haptics.trigger('swipe_queue');
      }),
    );
    showTrackMenu(
      context,
      t,
      (
        select: () => selection.enable(t),
        playNext: player == null ? null : () => queue(next: true),
        addToQueue: player == null ? null : () => queue(next: false),
        startRadio: player?.autoplay == null
            ? null
            : () {
                player!.autoplay!.startRadio(t);
                widget.haptics.trigger('swipe_queue');
              },
        addToPlaylist: writable ? () => _addToPlaylist([t]) : null,
        removeFromDevice: writable && here ? () => _removeTrack(t) : null,
        deleteFromLibrary: !writable
            ? null
            : here
            ? () => _deleteTrack(t)
            : uid == null
            ? null
            : () => _deleteGrey(t),
      ),
      bring: bringHere(sync, t, download: ([as]) => _keepGrey([t], as)),
      redownload: !here || widget.onRedownloadTrack == null
          ? null
          : () => widget.onRedownloadTrack!(t),
      sendLabel: _keepTarget?.label,
      send: !here || _keepTarget == null ? null : () => _send([t]),
      kept: here && (sync?.keepHere.isKept(uid) ?? false),
      keep: here ? _keepAction(t) : null,
      convert: here && _canConvert ? () => _convert([t]) : null,
      edit: writable ? () => _editSong(t) : null,
      sendToFriend: switch (sync?.friends) {
        final f? when cardFriends(f).isNotEmpty => () => sendToFriend(
          context,
          f,
          path: t.path,
          songUid: uid,
          what: '“${t.title}”',
        ),
        _ => null,
      },
      addToShared: switch (sync?.friends) {
        final f? when canAddShared(f) => () => addToShared(
          context,
          f,
          path: t.path,
          songUid: uid,
          what: '“${t.title}”',
        ),
        _ => null,
      },
    );
  }

  /// Send to (computer) (5.3 H4): no dialog, the result is a snackbar; a
  /// selection ends.
  void _send(List<Track> tracks) {
    final sync = widget.sync;
    if (sync == null) return;
    // The button is off with nothing selected.
    if (tracks.isEmpty) return;
    unawaited(keepOnComputer(sync, tracks));
    if (selection.active) selection.exit();
  }

  /// library.py `_selection_play`: the selection, in the order it was
  /// picked, played now or added to the queue; selection mode ends.
  Future<void> _selectionPlay({required bool replace}) async {
    final player = _playerOrSnack();
    if (player == null) return;
    final picked = selection.all;
    selection.exit();
    final rows = await playableNow(widget.sync, player, picked);
    final n = player.playBlock(rows, replace: replace);
    if (n > 0) widget.haptics.trigger('swipe_queue');
    if (n < picked.length) _snack(leftOut(picked.length - n));
  }

  /// The Add to Playlist sheet, for one track (the track menu) or the
  /// selection (which then ends).
  Future<void> _addToPlaylist(
    List<Track> tracks, {
    bool fromSelection = false,
  }) => playlists.addPaths(context, [
    for (final t in tracks)
      if (t.playPath.isNotEmpty) t.playPath,
  ], onDone: fromSelection ? selection.exit : null);

  /// Remove from this device: the file goes, the song stays. Under the
  /// last-copy rule (5.0 D.4) only when another device holds the very same
  /// file; otherwise it says why, and offers Delete from library instead.
  Future<void> _removeTrack(Track t) async {
    final c = await controller.lastCopy(t.path);
    if (!mounted) return;
    final back = switch (t.songUid) {
      final uid? => widget.sync?.comesByItself(uid),
      _ => null,
    };
    if (c == null) {
      _snack(
        'Couldn’t check whether another device holds this file, so it '
        'stays.',
      );
      return;
    }
    if (!c.safe) {
      final del = await confirmDelete(
        context,
        title: 'It can’t be removed from this phone',
        message:
            "${LibraryController.whyKept(c)}\n\nRemoving '${t.title}' here "
            'would lose it. To be rid of it, delete it from your library.',
        confirmLabel: 'Delete from library…',
        cancelLabel: 'Keep',
      );
      if (del && mounted) await _deleteTrack(t);
      return;
    }
    final ok = await confirmDelete(
      context,
      title: 'Remove from this device?',
      message:
          "The file of '${t.title}' is deleted from this phone to free "
          'space; ${c.same.join(' and ')} '
          '${c.same.length == 1 ? 'holds' : 'hold'} the very same file. The '
          'song stays in your library'
          '${back == null ? ', and you can download it again.' : '.\n\nIt will come back: $back. Settings → Devices & Sync → '
                    'This device changes that.'}',
      confirmLabel: 'Remove',
    );
    if (!ok || !mounted) return;
    widget.player.value?.removePath(t.path);
    _snack(await controller.removeFromDevice(t.path));
  }

  /// Delete from library: the song goes on every linked device, the file on
  /// this phone with it.
  Future<void> _deleteTrack(Track t) async {
    final elsewhere = await controller.otherCopies(t.path);
    if (!mounted) return;
    final ok = await confirmDelete(
      context,
      title: 'Delete from library?',
      message:
          "'${t.title}' is deleted from your library on every device you "
          'have linked, with its play history and its place in playlists. '
          'The file on this phone is deleted too.'
          '${elsewhere.isEmpty ? '' : '\n\nThe files on ${elsewhere.join(' and ')} '
                    'stay on disk, but those devices stop listing them, so '
                    'the song does not come back.'}',
    );
    if (!ok || !mounted) return;
    widget.player.value?.removePath(t.path);
    _snack(await controller.deleteFromLibrary(t.path));
  }
}

/// library.py `_selection_bar`: cancel, the count, Select all, and what can be
/// done with the ticked songs, each with its name. Send to the computer (when
/// [sendTarget] is set) is for songs here; with nothing ticked but songs this
/// phone streams, Download is the large button, and says what it will take.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.selection,
    required this.listed,
    required this.onAll,
    required this.keptAs,
    required this.onPlay,
    required this.onQueue,
    required this.onAddToPlaylist,
    required this.canWritePlaylists,
    required this.onSend,
    required this.onKeep,
    this.onConvert,
    this.sendTarget,
  });

  final SelectionController selection;

  /// The songs Select all ticks.
  final List<Track> listed;
  final VoidCallback onAll;

  /// The quality a download is kept in, for its size.
  final FormatProfile keptAs;
  final VoidCallback onPlay;
  final VoidCallback onQueue;
  final VoidCallback onAddToPlaylist;
  final bool canWritePlaylists;
  final VoidCallback onSend;
  final VoidCallback onKeep;
  final VoidCallback? onConvert;
  final CompanionTarget? sendTarget;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final here = selection.tracks.length, grey = selection.grey;
    final some = here > 0;
    final coming = [
      for (final t in grey)
        if (t.canGet) t,
    ];
    final bytes = bytesHere(coming, keptAs);
    final size = bytes > 0 ? sizeLabel(bytes) : null;
    final only = grey.isNotEmpty && !some;
    final all = selection.hasAll(listed);
    final Widget below = only
        ? Row(
            key: const ValueKey('download'),
            children: [
              for (final (icon, tip, run) in [
                (Icons.play_arrow_rounded, 'Play', onPlay),
                (Icons.playlist_add_check_rounded, 'Add to Queue', onQueue),
                if (canWritePlaylists)
                  (
                    Icons.playlist_add_rounded,
                    'Add to Playlist',
                    onAddToPlaylist,
                  ),
              ])
                IconButton(
                  icon: Icon(icon),
                  color: accent,
                  tooltip: tip,
                  visualDensity: VisualDensity.compact,
                  onPressed: run,
                ),
              const SizedBox(width: 4),
              Expanded(
                child: Tooltip(
                  message: 'Download ${grey.length} here',
                  child: FilledButton.icon(
                    onPressed: onKeep,
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Tokens.onAccent(accent),
                      minimumSize: const Size.fromHeight(46),
                    ),
                    icon: const Icon(Icons.download_rounded, size: 20),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        ['Download ${coming.length}', ?size].join('  ·  '),
                      ),
                    ),
                  ),
                ),
              ),
              if (onConvert != null)
                IconButton(
                  icon: const Icon(Icons.autorenew_rounded),
                  color: context.tones.dim,
                  tooltip: 'Convert…',
                  visualDensity: VisualDensity.compact,
                  onPressed: onConvert,
                ),
            ],
          )
        : Row(
            key: const ValueKey('here'),
            children: [
              SelectionAction(
                icon: Icons.play_arrow_rounded,
                label: 'Play',
                onPressed: some ? onPlay : null,
              ),
              SelectionAction(
                icon: Icons.playlist_add_check_rounded,
                label: 'Queue',
                tooltip: 'Add to Queue',
                onPressed: some ? onQueue : null,
              ),
              SelectionAction(
                icon: Icons.playlist_add_rounded,
                label: 'Playlist',
                tooltip: 'Add to Playlist',
                color: CategoryPalette.of(context).playlist,
                onPressed: some && canWritePlaylists ? onAddToPlaylist : null,
              ),
              if (sendTarget case final target?)
                SelectionAction(
                  icon: target.icon,
                  label: 'Send',
                  tooltip: target.label,
                  color: context.success,
                  onPressed: some ? onSend : null,
                ),
              if (grey.isNotEmpty)
                SelectionAction(
                  icon: Icons.download_rounded,
                  label: 'Download',
                  tooltip: 'Download ${grey.length} here',
                  onPressed: onKeep,
                ),
              if (onConvert != null)
                SelectionAction(
                  icon: Icons.autorenew_rounded,
                  label: 'Convert',
                  tooltip: 'Convert…',
                  onPressed: selection.count > 0 ? onConvert : null,
                ),
            ],
          );
    return SelectionBar(
      count: selection.count,
      onExit: selection.exit,
      detail: grey.isEmpty
          ? null
          : some
          ? ['${grey.length} not on this phone', ?size].join(' · ')
          : coming.length < grey.length
          ? '${grey.length - coming.length} can not come now'
          : 'Not on this phone',
      actions: [
        TextButton(
          onPressed: listed.isEmpty ? null : onAll,
          child: Text(all ? 'Select none' : 'Select all'),
        ),
      ],
      below: SizedBox(
        height: 58,
        child: AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : Tokens.motionBase,
          switchInCurve: Tokens.curveIn,
          switchOutCurve: Tokens.curveOut,
          child: below,
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Could not open the library.\n\n$message\n\n'
          'Android: run tool/push_db.sh from the computer, then restart.\n'
          'Desktop: --dart-define=LIBRARY_DB=/path/to/library.db',
          textAlign: TextAlign.center,
          style: TextStyle(color: context.tones.dim),
        ),
      ),
    );
  }
}

/// Nothing in the library yet: it is on its way from the computer, or there
/// are two ways to begin, a computer to pair with and a folder of this phone.
class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary({this.sync, this.onPair, this.onFolder});

  final CompanionSyncManager? sync;
  final VoidCallback? onPair, onFolder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([sync, sync?.librarySync?.step]),
    builder: (context, _) {
      final accent = Theme.of(context).colorScheme.primary;
      final sync = this.sync;
      final paired = sync != null && (sync.isPaired || sync.isConnected);
      final link = sync?.librarySync;
      final getting =
          paired && link != null && (link.running || link.step.value != null);
      final name = sync?.macName('your computer') ?? 'your computer';
      final (title, line) = getting
          ? (
              'Getting your library',
              'From $name. Your songs appear here in a moment.',
            )
          : paired
          ? (
              "It's empty in here.",
              sync.isConnected
                  ? 'There is no music on $name or in this phone’s folder yet.'
                  : 'Your library comes when $name is in reach.',
            )
          : (
              "It's empty in here.",
              onPair == null
                  ? 'Choose the folder with your music to start listening.'
                  : 'Pair with your computer to bring its library here, or '
                        'choose a folder of this phone.',
            );
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: FadeOnChange(
            of: getting,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox.square(
                  dimension: 88,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      if (getting)
                        SizedBox.square(
                          dimension: 84,
                          child: CircularProgressIndicator(
                            strokeWidth: 3,
                            color: accent,
                          ),
                        ),
                      Icon(
                        Icons.library_music_outlined,
                        color: accent.withValues(alpha: getting ? .8 : .3),
                        size: getting ? 40 : 80,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  line,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.tones.dim, fontSize: 14),
                ),
                if (!getting && !paired && onPair != null) ...[
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Tokens.onAccent(accent),
                    ),
                    icon: const Icon(Icons.devices_rounded, size: 18),
                    label: const Text('Pair with your computer'),
                    onPressed: onPair,
                  ),
                ],
                if (!getting && onFolder != null) ...[
                  const SizedBox(height: 8),
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: accent),
                    icon: const Icon(Icons.folder_open_rounded, size: 18),
                    label: const Text('Choose folder'),
                    onPressed: onFolder,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
