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

  test('no page has a stock popup menu', () {
    final stock = RegExp(
      r'\b(PopupMenuButton|DropdownButton|showMenu)\b *[<(]',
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
