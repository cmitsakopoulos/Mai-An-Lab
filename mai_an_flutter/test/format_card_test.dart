import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_lab/ui/format_card.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  const offers = [FormatProfile.original, ...FormatProfile.smallerFormats];

  Future<List<FormatProfile?>> card(
    WidgetTester t, {
    FormatProfile? value = FormatProfile.original,
    FormatProfile usual = FormatProfile.opus192,
    ({String label, String? says})? auto,
    Duration wait = Duration.zero,
    double scale = 1,
  }) async {
    final picked = <FormatProfile?>[];
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: FormatCard(
                  value: value,
                  offers: offers,
                  usual: usual,
                  auto: auto,
                  wait: wait,
                  says: (f) =>
                      f == FormatProfile.original ? 'FLAC 16/44.1' : null,
                  onPick: picked.add,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return picked;
  }

  Future<void> tap(WidgetTester t, String label) async {
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  testWidgets('the original says what the file is; a type starts at the '
      'default, which is marked', (t) async {
    final picked = await card(t, usual: FormatProfile.mp3At256);
    expect(find.text('FLAC 16/44.1'), findsOneWidget);
    expect(find.text('kbps'), findsNothing);
    await tap(t, 'MP3');
    expect(find.text('Default'), findsOneWidget);
    expect(
      t
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data)
          .where((d) => int.tryParse(d ?? '') != null),
      ['192', '256', '320'],
    );
    await tap(t, '320');
    expect(find.text('Default'), findsNothing);
    // Another type: the nearest bitrate it has.
    await tap(t, 'Opus');
    expect(picked, [
      FormatProfile.mp3At256,
      FormatProfile.mp3At320,
      FormatProfile.opus256,
    ]);
  });

  testWidgets('a type and then its bitrate is one choice, also when the card '
      'is put away before it was told', (t) async {
    const wait = Duration(milliseconds: 600);
    final picked = await card(
      t,
      value: null,
      auto: (label: 'Auto', says: 'Opus 192, to save space'),
      wait: wait,
    );
    expect(find.text('Opus 192, to save space'), findsOneWidget);
    await t.tap(find.text('AAC'));
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('320'));
    await t.pump(const Duration(milliseconds: 300));
    expect(picked, isEmpty);
    await t.pump(wait);
    expect(picked, [FormatProfile.high]);
    await t.tap(find.text('Original'));
    await t.pump();
    await t.pumpWidget(const SizedBox());
    await t.pump();
    expect(picked, [FormatProfile.high, FormatProfile.original]);
  });

  testWidgets('in big type every choice is in view', (t) async {
    await card(
      t,
      value: FormatProfile.opus192,
      auto: (label: 'Auto', says: null),
      scale: 1.7,
    );
    expect(t.takeException(), isNull);
    final box = t.getRect(find.byType(FormatCard));
    for (final l in ['Auto', 'Original', 'Opus', 'AAC', 'MP3', '160', '256']) {
      expect(t.getRect(find.text(l)).right, lessThanOrEqualTo(box.right));
    }
  });
}
