// The Settings ⓘ: explanations live in a sheet, not under the cards.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/settings/settings_kit.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Future<void> _pump(WidgetTester t, Widget child) => t.pumpWidget(
  MaterialApp(
    theme: Tokens.theme(),
    home: Scaffold(body: ListView(children: [child])),
  ),
);

Finder _info(String title) => find.byWidgetPredicate(
  (w) => w is SettingsInfoButton && w.title == title,
);

void main() {
  testWidgets('section ⓘ opens a sheet with each paragraph', (t) async {
    await _pump(
      t,
      const SettingsSection(
        header: 'Storage',
        info: 'First paragraph.\n\nSecond paragraph.',
        children: [SettingsTile(title: 'Row')],
      ),
    );
    final semantics = t.ensureSemantics();
    await t.pump();
    expect(
      t.getSemantics(_info('Storage')),
      isSemantics(label: 'About Storage', isButton: true),
    );
    semantics.dispose();
    expect(find.text('First paragraph.'), findsNothing);
    await t.tap(_info('Storage'));
    await t.pumpAndSettle();
    expect(find.text('First paragraph.'), findsOneWidget);
    expect(find.text('Second paragraph.'), findsOneWidget);
  });

  testWidgets('row ⓘ opens the sheet without toggling the row', (t) async {
    var value = false;
    await _pump(
      t,
      StatefulBuilder(
        builder: (_, set) => SettingsSection(
          children: [
            SettingsTile.toggle(
              title: 'Dynamism',
              info: 'Boosts gain from track energy.',
              value: value,
              onChanged: (v) => set(() => value = v),
            ),
          ],
        ),
      ),
    );
    await t.tap(_info('Dynamism'));
    await t.pumpAndSettle();
    expect(find.text('Boosts gain from track energy.'), findsOneWidget);
    expect(value, isFalse);

    // The rest of the row still toggles.
    Navigator.of(t.element(find.text('Dynamism').first)).pop();
    await t.pumpAndSettle();
    await t.tap(find.text('Dynamism'));
    await t.pump();
    expect(value, isTrue);
  });

  testWidgets('ⓘ keeps the row height', (t) async {
    await _pump(
      t,
      const SettingsSection(
        children: [
          SettingsTile(key: ValueKey('plain'), title: 'A'),
          SettingsTile(key: ValueKey('info'), title: 'B', info: 'x'),
        ],
      ),
    );
    expect(
      t.getSize(find.byKey(const ValueKey('info'))).height,
      t.getSize(find.byKey(const ValueKey('plain'))).height,
    );
  });

  testWidgets('text field ⓘ sits by the label', (t) async {
    final c = TextEditingController();
    addTearDown(c.dispose);
    await _pump(
      t,
      ModernTextField(
        label: 'Deezer ARL',
        controller: c,
        info: 'Copy the arl cookie.',
      ),
    );
    expect(find.text('Copy the arl cookie.'), findsNothing);
    await t.tap(_info('Deezer ARL'));
    await t.pumpAndSettle();
    expect(find.text('Copy the arl cookie.'), findsOneWidget);
  });
}
