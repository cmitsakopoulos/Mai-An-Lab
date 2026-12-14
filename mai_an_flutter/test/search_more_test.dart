// 5.2 P2: Qobuz/Deezer results load more as the list nears its end.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/ui/progress_banner.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/result_list.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/sources/downloadable.dart';
import 'package:mai_an_lab/sources/source_client.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';

/// Serves [total] tracks, [limit] at a time from [offset]; fails while
/// [failing] is set.
class _PagedClient implements SourceClient {
  _PagedClient(this.total);
  final int total;
  bool failing = false;
  Completer<void>? hold;
  final asked = <(int, int)>[];

  @override
  final source = 'qobuz';
  @override
  int get maxQuality => 4;
  @override
  bool loggedIn = false;
  @override
  bool get isClosed => false;
  @override
  Future<void> login() async => loggedIn = true;

  @override
  Future<List<Map<String, Object?>>> search(
    String mediaType,
    String query, {
    int limit = 500,
    int offset = 0,
    ProgressStageCallback? progressCallback,
  }) async {
    if (failing) throw const SocketException('offline');
    await hold?.future;
    asked.add((offset, limit));
    if (mediaType != 'track') return const [];
    final end = (offset + limit).clamp(0, total);
    return [
      {
        'tracks': {
          'items': [
            for (var i = offset; i < end; i++)
              {
                'id': 't$i',
                'title': 'Tone $i',
                'performer': {'name': 'Sine'},
                'album': {'id': 'a', 'title': 'Tones $i'},
              },
          ],
        },
      },
    ];
  }

  @override
  Future<Map<String, Object?>> getMetadata(
    String itemId,
    String mediaType, {
    int? limit,
    int? offset,
  }) async => const {};
  @override
  Future<Downloadable> getDownloadable(String itemId, int quality) =>
      throw UnimplementedError();
  @override
  Future<List<int>?> fetchBytes(String url) async => null;
  @override
  Future<void> close() async {}
}

class _HeldSearch extends StreamripSearcher {
  _HeldSearch({required super.readConfig});

  final albumReplies = <String, Completer<List<Map<String, Object?>>>>{};
  final artistReplies = <String, Completer<List<Map<String, Object?>>>>{};
  final pages = <Completer<List<Map<String, Object?>>>>[];

  static Map<String, Object?> row(String source, String type, String id) => {
    'source': source,
    'media_type': type,
    'id': id,
    'ui_title': '$source $id',
  };

  @override
  Future<({List<Map<String, Object?>> items, String? error})> search(
    String query, {
    String source = 'qobuz',
    List<String> mediaTypes = const ['track', 'album'],
    int limit = 50,
    int offset = 0,
    ProgressStageCallback? progressCallback,
  }) async {
    if (offset == 0) {
      return (
        items: [
          row(source, 'album', '123'),
          row(source, 'artist', '123'),
          row(source, 'track', 'first'),
        ],
        error: null,
      );
    }
    final page = Completer<List<Map<String, Object?>>>();
    pages.add(page);
    return (items: await page.future, error: null);
  }

  @override
  Future<List<Map<String, Object?>>> getAlbumTracks(
    String id, {
    String source = 'qobuz',
  }) => (albumReplies[source] = Completer()).future;

  @override
  Future<List<Map<String, Object?>>> getArtistAlbums(
    String id, {
    String source = 'qobuz',
    int offset = 0,
    int limit = 30,
  }) => (artistReplies[source] = Completer()).future;
}

void main() {
  late Directory dir;
  late ConfigController config;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('srch_more');
    config = await ConfigController.load(
      ConfigStore(dir.path, template: () async => ''),
    );
    await config.update({
      'qobuz': {'email_or_userid': 'u', 'password_or_token': 't'},
    });
  });
  tearDown(() => dir.delete(recursive: true));

  SearchTabController controller(_PagedClient client) => SearchTabController(
    repository: () => null,
    config: config,
    searcher: StreamripSearcher(
      readConfig: () async => config.config.sources,
      clientFactory: (_, _) => client,
    ),
  );

  test('pages of 100 until a page brings nothing new', () async {
    final client = _PagedClient(230);
    final ctrl = controller(client);
    addTearDown(ctrl.dispose);
    await ctrl.search('tone');
    expect(ctrl.tracks, hasLength(kSearchPageSize));
    expect(ctrl.canLoadMore, isTrue);

    await ctrl.loadMoreResults();
    expect(ctrl.tracks, hasLength(200));
    expect(ctrl.tracks.last['ui_title'], 'Tone 199');
    await ctrl.loadMoreResults();
    expect(ctrl.tracks, hasLength(230));
    await ctrl.loadMoreResults();
    expect(ctrl.canLoadMore, isFalse, reason: 'the last page was empty');
    final asks = client.asked.where((a) => a.$1 > 0).map((a) => a.$1);
    expect(asks, [100, 200, 230]);
  });

  test('a failed page says so and waits for Try again', () async {
    final client = _PagedClient(500);
    final ctrl = controller(client);
    addTearDown(ctrl.dispose);
    await ctrl.search('tone');
    client.failing = true;
    await ctrl.loadMoreResults();
    expect(ctrl.loadMoreError, isNotNull);
    expect(ctrl.tracks, hasLength(100), reason: 'what came stays');
    final before = client.asked.length;
    await ctrl.loadMoreResults();
    expect(client.asked.length, before, reason: 'no retry on its own');
    client.failing = false;
    ctrl.retryLoadMore();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(ctrl.loadMoreError, isNull);
    expect(ctrl.tracks, hasLength(200));
  });

  test('a new search starts over', () async {
    final client = _PagedClient(150);
    final ctrl = controller(client);
    addTearDown(ctrl.dispose);
    await ctrl.search('tone');
    await ctrl.loadMoreResults();
    await ctrl.loadMoreResults();
    expect(ctrl.canLoadMore, isFalse);
    await ctrl.search('tone again');
    expect(ctrl.canLoadMore, isTrue);
  });

  test(
    'old provider album and artist pages cannot touch new lookups with the same ID',
    () async {
      await config.update({
        'deezer': {'arl': 'fixture'},
      });
      final held = _HeldSearch(readConfig: () async => config.config.sources);
      final messages = <String>[];
      final ctrl = SearchTabController(
        repository: () => null,
        config: config,
        searcher: held,
        onSnack: messages.add,
      );
      addTearDown(ctrl.dispose);
      await ctrl.search('tone');
      final oldAlbum = ctrl.albums.single;
      final old = ctrl.toggleNode(oldAlbum);
      Map<String, Object?> sentinel(String source) => {
        ..._HeldSearch.row(source, 'load_more_artist', '123'),
        'offset': 30,
      };
      final previous = sentinel('qobuz');
      ctrl.results.setChildren(ResultList.nodeId(ctrl.artists.single), [
        previous,
      ]);
      final oldPage = ctrl.loadMoreArtistAlbums(previous);
      await ctrl.setSource('deezer');
      final album = ctrl.albums.single;
      final artist = ctrl.artists.single;
      final current = ctrl.toggleNode(album);
      final more = sentinel('deezer');
      ctrl.results.setChildren(ResultList.nodeId(artist), [more]);
      final currentPage = ctrl.loadMoreArtistAlbums(more);
      held.albumReplies['qobuz']!.complete([
        _HeldSearch.row('qobuz', 'track', 'old track'),
      ]);
      held.artistReplies['qobuz']!.completeError(StateError('stale failure'));
      await Future.wait([old, oldPage]);
      expect(ctrl.results.isLoading(album), isTrue);
      expect(ctrl.isLoadingMore(more), isTrue);
      expect(messages, isEmpty);
      expect(ctrl.results.childrenOf(ResultList.nodeId(album)), isNull);
      held.albumReplies['deezer']!.complete([
        _HeldSearch.row('deezer', 'track', 'new track'),
      ]);
      held.artistReplies['deezer']!.complete([
        _HeldSearch.row('deezer', 'album', 'new album'),
      ]);
      await Future.wait([current, currentPage]);
      expect(
        ctrl.results.childrenOf(ResultList.nodeId(album))!.single['id'],
        'new track',
      );
      expect(
        ctrl.results.childrenOf(ResultList.nodeId(artist))!.single['id'],
        'new album',
      );
    },
  );

  test(
    'switching away and back to cached results releases the old pagination marker',
    () async {
      await config.update({
        'deezer': {'arl': 'fixture'},
      });
      final held = _HeldSearch(readConfig: () async => config.config.sources);
      final ctrl = SearchTabController(
        repository: () => null,
        config: config,
        searcher: held,
      );
      addTearDown(ctrl.dispose);
      await ctrl.search('tone');
      final first = ctrl.loadMoreResults();
      await ctrl.setSource('deezer');
      await ctrl.setSource('qobuz');
      expect(ctrl.loadingMoreResults, isFalse);
      final second = ctrl.loadMoreResults();
      expect(held.pages, hasLength(2));
      held.pages.first.complete([_HeldSearch.row('qobuz', 'track', 'stale')]);
      await first;
      expect(ctrl.loadingMoreResults, isTrue);
      held.pages.last.complete([_HeldSearch.row('qobuz', 'track', 'current')]);
      await second;
      expect(ctrl.loadingMoreResults, isFalse);
      expect(ctrl.tracks.map((r) => r['id']), ['first', 'current']);
    },
  );

  testWidgets('scrolling near the end asks for the next page', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 900 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final client = _PagedClient(250);
    final ctrl = controller(client);
    addTearDown(ctrl.dispose);
    await tester.runAsync(() => ctrl.search('tone'));
    final lib = LibraryController(() async => throw UnimplementedError());
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SearchScreen(
            landing: LandingController(lib),
            controller: ctrl,
            onPlayTrack: (_) {},
            onOpenInLibrary: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(ctrl.tracks, hasLength(100));
    await tester.scrollUntilVisible(
      find.text('Tone 95'),
      2000,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pump();
    // The page request finishes on the real event loop.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(ctrl.tracks, hasLength(200));
  });

  testWidgets('a running search is a banner under the bar, not a card '
      'over the results (M2)', (tester) async {
    final client = _PagedClient(10)..hold = Completer<void>();
    final ctrl = controller(client);
    addTearDown(ctrl.dispose);
    final lib = LibraryController(() async => throw UnimplementedError());
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SearchScreen(
            landing: LandingController(lib),
            controller: ctrl,
            onPlayTrack: (_) {},
            onOpenInLibrary: (_, _) {},
          ),
        ),
      ),
    );
    late Future<void> running;
    await tester.runAsync(() async {
      running = ctrl.search('tone');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.byType(ProgressBanner), findsOneWidget);
    expect(ctrl.searchBanner!.line, startsWith('Searching'));
    client.hold!.complete();
    await tester.runAsync(() => running);
    await tester.pump();
    expect(find.byType(ProgressBanner), findsNothing);
    expect(ctrl.tracks, hasLength(10));
    await tester.runAsync(() => ctrl.searcher!.closeAll());
  });
}
