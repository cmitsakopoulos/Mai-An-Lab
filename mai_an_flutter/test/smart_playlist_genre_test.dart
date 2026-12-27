// Making a smart playlist of a genre: the genre is picked in the app's own
// dropdown.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/playlist_sheets.dart';
import 'package:mai_an_lab/library/smart_playlists.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  testWidgets('a genre is found by typing, and leads on to the details', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showSmartPlaylistSheet(
                context,
                genres: () async => [
                  for (var i = 0; i < 60; i++) 'Genre $i',
                  'Trip hop',
                ],
                pickSeed: (_) async => null,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(SmartKind.genre.label));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose a genre'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('anchored-menu-glass')), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'trip');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trip hop'));
    await tester.pumpAndSettle();
    expect(find.textContaining('songs of Trip hop'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Trip hop'), findsOneWidget);
  });
}
