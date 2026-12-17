// 5.2 P: one lazy list of results, no pages.
import 'package:flutter/material.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  testWidgets('2,000 results: one list, built lazily, no page bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412 * 2, 900 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final lib = LibraryController(() async => throw UnimplementedError());
    final landing = LandingController(lib);
    final ctrl = SearchTabController(repository: () => null);
    addTearDown(ctrl.dispose);
    ctrl.debugShowResults('tone', {
      'track': [
        for (var i = 0; i < 2000; i++)
          {
            'source': 'qobuz',
            'media_type': 'track',
            'id': '$i',
            'ui_title': 'Tone $i',
            'ui_subtitle': 'Sine Ensemble',
          },
      ],
      'album': [],
      'artist': [],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SearchScreen(
            landing: landing,
            controller: ctrl,
            onPlayTrack: (_) {},
            onOpenInLibrary: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(ctrl.visibleRows(), hasLength(2000));
    final built = find.byType(SearchResultRow).evaluate().length;
    expect(built, greaterThan(5));
    expect(built, lessThan(40), reason: 'only what is on screen (+cache)');
    expect(find.textContaining('Page 1 of'), findsNothing);

    // The last row is reachable by scrolling alone.
    await tester.scrollUntilVisible(
      find.text('Tone 1999'),
      4000,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Tone 1999'), findsOneWidget);
    expect(find.byType(SearchResultRow).evaluate().length, lessThan(40));
    final position = Scrollable.of(
      tester.element(find.text('Tone 1999')),
    ).position;
    await tester.pumpAndSettle();
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final last = find.byType(SearchResultRow).last;
    expect(
      tester.getBottomLeft(last).dy,
      lessThan(tester.getTopLeft(find.byTooltip('Back to the top')).dy),
    );
    expect(
      find
          .descendant(of: last, matching: find.byType(IconButton))
          .hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets('header has no result count or Sort button; filters-hidden line clears', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412 * 2, 900 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final lib = LibraryController(() async => throw UnimplementedError());
    final landing = LandingController(lib);
    final searcher = StreamripSearcher(
      readConfig: () async => throw UnimplementedError(),
      clientFactory: (_, _) => throw UnimplementedError(),
    );
    addTearDown(searcher.closeAll);
    final ctrl = SearchTabController(
      repository: () => null,
      searcher: searcher,
    );
    addTearDown(ctrl.dispose);
    ctrl.debugShowResults('tone', {
      'track': [
        {
          'source': 'qobuz',
          'media_type': 'track',
          'id': '1',
          'ui_title': 'Alpha',
          'ui_subtitle': 'Artist A',
        },
        {
          'source': 'qobuz',
          'media_type': 'track',
          'id': '2',
          'ui_title': 'Beta',
          'ui_subtitle': 'Artist B',
        },
        {
          'source': 'qobuz',
          'media_type': 'track',
          'id': '3',
          'ui_title': 'Gamma',
          'ui_subtitle': 'Artist C',
        },
      ],
      'album': [],
      'artist': [],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SearchScreen(
            landing: landing,
            controller: ctrl,
            onPlayTrack: (_) {},
            onOpenInLibrary: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('results'), findsNothing);
    expect(find.byIcon(Icons.sort_rounded), findsNothing);
    expect(find.byIcon(Icons.tune_rounded), findsOneWidget);
    expect(find.textContaining('Filters hide'), findsNothing);

    ctrl.setRefine(
      const SearchRefine(sort: SearchSort.title, text: 'Alpha'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Filters hide 2'), findsOneWidget);
    expect(find.text('2'), findsOneWidget, reason: 'badge counts sort + text');

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(ctrl.refine.isDefault, isTrue);
    expect(find.textContaining('Filters hide'), findsNothing);
    await searcher.closeAll();
  });

  testWidgets('Search rows scale cleanly at 1.3x text scale without overflow (T2, §3.12)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360 * 2, 780 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final lib = LibraryController(() async => throw UnimplementedError());
    final landing = LandingController(lib);
    final ctrl = SearchTabController(repository: () => null);
    addTearDown(ctrl.dispose);
    ctrl.debugShowResults('tone', {
      'track': [
        {
          'source': 'qobuz',
          'media_type': 'track',
          'id': '1',
          'ui_title': 'A Very Long Track Title That Ellipsizes Cleanly',
          'ui_subtitle': 'Artist Name · Album Name',
        },
      ],
      'album': [],
      'artist': [],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: SearchScreen(
              landing: landing,
              controller: ctrl,
              onPlayTrack: (_) {},
              onOpenInLibrary: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final box = tester.getSize(find.byType(SearchResultRow).first);
    expect(box.height, closeTo(72 * 1.3, 0.5));
  });

  testWidgets('each view keeps its place; a new search starts at the top; '
      'back to the top', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 900 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final lib = LibraryController(() async => throw UnimplementedError());
    final ctrl = SearchTabController(repository: () => null);
    addTearDown(ctrl.dispose);
    Map<String, List<Map<String, Object?>>> answers(String q) => {
      'track': [
        for (var i = 0; i < 300; i++)
          {
            'source': 'qobuz',
            'media_type': 'track',
            'id': 't$i',
            'ui_title': '$q $i',
          },
      ],
      'album': [
        for (var i = 0; i < 300; i++)
          {
            'source': 'qobuz',
            'media_type': 'album',
            'id': 'a$i',
            'ui_title': 'Album $i',
          },
      ],
      'artist': [],
    };
    ctrl.debugShowResults('tone', answers('Tone'));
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
    final scroll = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    ScrollPosition pos() => tester.state<ScrollableState>(scroll).position;

    await tester.drag(scroll, const Offset(0, -3000));
    await tester.pumpAndSettle();
    final tracksAt = pos().pixels;
    expect(tracksAt, greaterThan(2000));
    expect(find.byTooltip('Back to the top'), findsOneWidget);

    ctrl.setViewMode(SearchViewMode.albums);
    await tester.pumpAndSettle();
    expect(pos().pixels, 0, reason: 'Albums was never scrolled');
    await tester.drag(scroll, const Offset(0, -800));
    await tester.pumpAndSettle();
    final albumsAt = pos().pixels;

    ctrl.setViewMode(SearchViewMode.tracks);
    await tester.pumpAndSettle();
    expect(pos().pixels, closeTo(tracksAt, 1));
    ctrl.setViewMode(SearchViewMode.albums);
    await tester.pumpAndSettle();
    expect(pos().pixels, closeTo(albumsAt, 1));

    // Back to the top.
    ctrl.setViewMode(SearchViewMode.tracks);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back to the top'));
    await tester.pumpAndSettle();
    expect(pos().pixels, 0);

    // A new search starts every view at the top.
    await tester.drag(scroll, const Offset(0, -2000));
    await tester.pumpAndSettle();
    ctrl.debugShowResults('drone', answers('Drone'));
    await tester.pumpAndSettle();
    expect(pos().pixels, 0);
  });

  group('one empty state for every cause (M3)', () {
    Future<void> pumpScreen(
      WidgetTester tester,
      SearchTabController ctrl, {
      VoidCallback? onSettings,
    }) async {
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
              onOpenSettings: onSettings == null ? null : ([_]) => onSettings(),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('filtered out: the count and Clear filters', (tester) async {
      final ctrl = SearchTabController(repository: () => null);
      addTearDown(ctrl.dispose);
      ctrl.debugShowResults('tone', {
        'track': [
          for (var i = 0; i < 3; i++)
            {
              'source': 'qobuz',
              'media_type': 'track',
              'id': '$i',
              'ui_title': 'Tone $i',
            },
        ],
        'album': [],
        'artist': [],
      });
      ctrl.setRefine(const SearchRefine(text: 'zzz'));
      await pumpScreen(tester, ctrl);
      expect(find.byType(SearchEmptyState), findsOneWidget);
      expect(find.text('Your filters hide all 3 results'), findsOneWidget);
      await tester.tap(find.text('Clear filters'));
      await tester.pump();
      expect(find.text('Tone 0'), findsOneWidget);
    });

    testWidgets('nothing found: one sentence, no dead end text', (
      tester,
    ) async {
      final ctrl = SearchTabController(repository: () => null);
      addTearDown(ctrl.dispose);
      ctrl.debugShowResults('zzq', {'track': [], 'album': [], 'artist': []});
      await pumpScreen(tester, ctrl);
      expect(find.byType(SearchEmptyState), findsOneWidget);
      expect(
        find.text('Nothing in your library matches “zzq”.'),
        findsOneWidget,
      );
    });

    testWidgets('a source with no account: Open Settings', (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('m3'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      final config = (await tester.runAsync(
        () => ConfigController.load(
          ConfigStore(dir.path, template: () async => ''),
        ),
      ))!;
      final ctrl = SearchTabController(
        repository: () => null,
        config: config,
        searcher: StreamripSearcher(
          readConfig: () async => config.config.sources,
          clientFactory: (_, _) => throw UnimplementedError(),
        ),
      );
      addTearDown(ctrl.dispose);
      var opened = 0;
      await pumpScreen(tester, ctrl, onSettings: () => opened++);
      await tester.runAsync(() => ctrl.search('tone'));
      await tester.pump();
      expect(ctrl.missingCredentials, isTrue);
      final state = tester.widget<SearchEmptyState>(
        find.byType(SearchEmptyState),
      );
      expect(state.problem, isTrue);
      expect(state.message, startsWith("Couldn't search Qobuz:"));
      await tester.tap(find.text('Open Settings'));
      expect(opened, 1);
    });
  });
}
