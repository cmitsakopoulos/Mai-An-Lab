// 5.2 P: one lazy list of results, no pages.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
}
