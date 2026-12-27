import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/ui/anchored_menu.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  final glass = find.byKey(const ValueKey('anchored-menu-glass'));

  Future<void> open(
    WidgetTester tester,
    List<String> picked, {
    bool enabled = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: AnchoredMenuButton<String>(
              tooltip: 'More',
              enabled: enabled,
              onSelected: picked.add,
              items: () => const [
                AnchoredMenuItem(value: 'on', label: 'Can'),
                AnchoredMenuItem(value: 'off', label: 'Can’t', enabled: false),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
  }

  testWidgets('a pick closes the menu and is told once', (tester) async {
    final picked = <String>[];
    await open(tester, picked);
    expect(glass, findsOneWidget);
    await tester.tap(find.text('Can'));
    await tester.pumpAndSettle();
    expect(glass, findsNothing);
    expect(picked, ['on']);
  });

  testWidgets('a greyed row does nothing, and a tap outside picks nothing', (
    tester,
  ) async {
    final picked = <String>[];
    await open(tester, picked);
    await tester.tap(find.text('Can’t'));
    await tester.pumpAndSettle();
    expect(glass, findsOneWidget);
    await tester.tapAt(const Offset(10, 500));
    await tester.pumpAndSettle();
    expect(glass, findsNothing);
    expect(picked, isEmpty);
  });

  testWidgets('switched off, it does not open', (tester) async {
    await open(tester, [], enabled: false);
    expect(glass, findsNothing);
  });

  Future<List<String?>> openLong(WidgetTester tester, int count) async {
    final picked = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Builder(
              builder: (at) => TextButton(
                onPressed: () async => picked.add(
                  await showAnchoredMenu<String>(
                    at,
                    filterHint: 'Find one',
                    items: [
                      const AnchoredMenuItem(
                        value: 'e',
                        label: 'Electr\u00f3nica',
                      ),
                      for (var i = 1; i < count; i++)
                        AnchoredMenuItem(value: '$i', label: 'Genre $i'),
                    ],
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return picked;
  }

  testWidgets('a long list is narrowed down by typing', (tester) async {
    final picked = await openLong(tester, 300);
    // Only what shows is built.
    expect(find.textContaining('Genre').evaluate().length, lessThan(30));
    final height = tester.getSize(glass).height;
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('Nothing matches'), findsOneWidget);
    // The field doesn't move as the list gets shorter.
    expect(tester.getSize(glass).height, height);
    await tester.enterText(find.byType(TextField), 'electron');
    await tester.pumpAndSettle();
    expect(find.textContaining('Genre'), findsNothing);
    // Done takes the only one left, whatever its accents.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(picked, ['e']);
  });

  testWidgets('the keyboard never covers the menu', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    await openLong(tester, 300);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    final menu = tester.getRect(glass);
    expect(menu.bottom, lessThanOrEqualTo(800 - 320));
    expect(menu.top, greaterThanOrEqualTo(0));
    expect(menu.height, greaterThan(200));
  });

  testWidgets('a short list has no field', (tester) async {
    await openLong(tester, 5);
    expect(glass, findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  test('no page has a stock popup menu', () {
    final stock = RegExp(
      r'\b(PopupMenuButton|Dropdown(Button|Menu)|showMenu)\b *[<(]',
    );
    expect([
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            stock.hasMatch(f.readAsStringSync()))
          f.path,
    ], isEmpty);
  });
}
