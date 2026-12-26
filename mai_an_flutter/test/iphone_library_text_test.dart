import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/ui/media_row.dart';
import 'package:mai_an_lab/ui/tokens.dart';

/// IK7: a Library song row was 64 high whatever the text. An iPhone's text
/// goes to 3.1x: from 1.8x the title and the artist ran into the next row.
void main() {
  Future<void> pump(WidgetTester t, double text) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 667);
    t.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ListView.builder(
              itemExtent: MediaRow.heightFor(context),
              itemCount: 40,
              itemBuilder: (_, i) => MediaRow(
                badge: 'FLAC',
                title: 'Song $i',
                subtitle: 'Artist $i',
              ),
            ),
          ),
        ),
      ),
    );
  }

  for (final text in [1.0, 1.35, 1.8, 2.0, 3.12]) {
    testWidgets(
      'text $text: each row holds its two lines',
      (t) async {
        await pump(t, text);
        expect(t.takeException(), isNull);
        final row = t.getRect(find.byType(MediaRow).at(1));
        final title = t.getRect(find.text('Song 1'));
        final artist = t.getRect(find.text('Artist 1'));
        expect(title.top, greaterThanOrEqualTo(row.top));
        expect(artist.top, greaterThanOrEqualTo(title.bottom));
        expect(artist.bottom, lessThanOrEqualTo(row.bottom));
        if (text <= 1.35) expect(row.height, MediaRow.height);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  }

  testWidgets(
    'Android keeps its rows',
    (t) async {
      await pump(t, 1.3);
      expect(t.getSize(find.byType(MediaRow).first).height, MediaRow.height);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
