// 5.2 P: one lazy list of results, no pages.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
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
}
