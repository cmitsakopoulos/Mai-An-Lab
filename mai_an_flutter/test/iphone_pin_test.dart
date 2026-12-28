import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/sync_dialogs.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _Pin implements PinPrompt {
  @override
  bool get server => false;
  _Pin(this.answer);
  final String answer;
  final sent = <String>[];
  @override
  String get name => 'Studio Mac';
  @override
  String get via => '192.0.2.7';
  @override
  Future<String?> submit(String pin) async {
    sent.add(pin);
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// IK12: on an iPhone with its keyboard up, the PIN's digits show whole
/// while they are typed, and an error is read from its beginning to its end.
/// The keyboards' heights are the numeric one's as known, with some to
/// spare: they are not measured on a phone.
void main() {
  // The test font's letters are twice as wide as a real one's; Flutter's own
  // Roboto is about as wide as the iPhone's.
  setUpAll(() async {
    final fonts =
        '${Platform.environment['FLUTTER_ROOT']}'
        '/bin/cache/artifacts/material_fonts';
    for (final family in ['CupertinoSystemText', 'CupertinoSystemDisplay']) {
      final loader = FontLoader(family);
      for (final weight in ['Regular', 'Medium', 'Bold']) {
        final bytes = File('$fonts/Roboto-$weight.ttf').readAsBytesSync();
        loader.addFont(Future.value(ByteData.sublistView(bytes)));
      }
      await loader.load();
    }
  });

  const none = FakeViewPadding();
  const phones = {
    'SE on its side': (Size(667, 375), none, 200.0),
    'zoomed SE on its side': (Size(568, 320), none, 162.0),
    'iPhone 17 on its side': (
      Size(874, 402),
      FakeViewPadding(left: 62, right: 62, bottom: 20),
      209.0,
    ),
    'SE': (Size(375, 667), FakeViewPadding(top: 20), 260.0),
    'zoomed SE': (Size(320, 568), FakeViewPadding(top: 20), 216.0),
  };
  const wrong =
      'Incorrect PIN. Check the code on your computer '
      '(it changes after 5 wrong tries).';
  final failed =
      'Connection failed: ${List.filled(12, 'an invented reason').join(', ')}';

  /// The dialog, with the keyboard up over 24 frames, as iOS does, once the
  /// PIN's field has asked for it.
  Future<void> open(
    WidgetTester t,
    (Size, FakeViewPadding, double) phone,
    double text,
    _Pin prompt,
  ) async {
    final (size, inset, keys) = phone;
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = inset
      ..viewPadding = inset;
    t.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => PinDialog(prompt: prompt),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(t.testTextInput.isVisible, isTrue);
    for (var i = 1; i <= 24; i++) {
      final up = keys * i / 24;
      t.view
        ..viewInsets = FakeViewPadding(bottom: up)
        ..padding = FakeViewPadding(
          left: inset.left,
          top: inset.top,
          right: inset.right,
          bottom: math.max(0, inset.bottom - up),
        );
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.pumpAndSettle();
  }

  /// What the dialog shows between its top and its buttons.
  Rect shown(WidgetTester t) =>
      t.getRect(find.byType(SingleChildScrollView).first);

  /// The digits themselves, without the room above and below their line.
  void expectDigitsWhole(WidgetTester t, double text) {
    RenderEditable? field;
    void look(RenderObject o) =>
        o is RenderEditable ? field = o : o.visitChildren(look);
    look(t.renderObject(find.byType(EditableText)));
    final style = t.widget<EditableText>(find.byType(EditableText)).style;
    // Never smaller than the person asked for.
    expect(field!.textScaler.scale(10), closeTo(10 * text, 0.01));
    expect(style.fontSize, 20);
    final line = t.getRect(find.byType(EditableText));
    final em = 20 * text;
    final view = shown(t);
    expect(line.center.dy - em / 2, greaterThanOrEqualTo(view.top));
    expect(line.center.dy + em / 2, lessThanOrEqualTo(view.bottom));
    // Side by side too: the text is no wider than its field.
    expect(field!.maxScrollExtent, 0);
  }

  /// A wrong PIN, then another at once, with no finger on the dialog.
  Future<void> retry(
    WidgetTester t,
    (Size, FakeViewPadding, double) phone,
    double text,
  ) async {
    final prompt = _Pin(wrong);
    await open(t, phone, text, prompt);
    t.testTextInput.enterText('1234');
    await t.pumpAndSettle();
    expectDigitsWhole(t, text);
    await t.tap(find.text('Connect'));
    await t.pumpAndSettle();
    final view = shown(t);
    bool titleWhole() {
      final title = t.getRect(find.text('Pair with Studio Mac'));
      return title.top >= view.top && title.bottom <= view.bottom;
    }

    final title = titleWhole();
    for (final typed in ['123', '12', '1', '', '5', '56', '567', '5678']) {
      t.testTextInput.enterText(typed);
      await t.pumpAndSettle();
      expectDigitsWhole(t, text);
      expect(find.text('Connect').hitTestable(), findsOneWidget);
      expect(find.text('Not now').hitTestable(), findsOneWidget);
    }
    // Where the title could be read with the error up, it still can.
    if (title) expect(titleWhole(), isTrue);
    expect(shown(t), view);
    // Wrong again: said from its first line, as the first time.
    await t.tap(find.text('Connect'));
    await t.pumpAndSettle();
    expect(prompt.sent, ['1234', '5678']);
    final said = t.getRect(find.text(wrong));
    expect(said.top, greaterThanOrEqualTo(view.top - 0.5));
    expect(said.top, lessThan(view.bottom));
    expect(t.takeException(), isNull);
  }

  final iphone = TargetPlatformVariant.only(TargetPlatform.iOS);
  for (final MapEntry(key: where, value: phone) in phones.entries) {
    for (final text in [1.0, 2.0, 3.12]) {
      testWidgets('$where, text $text: the digits show whole', (t) async {
        await open(t, phone, text, _Pin(wrong));
        expectDigitsWhole(t, text);
        for (final typed in ['1', '12', '123', '1234']) {
          t.testTextInput.enterText(typed);
          await t.pumpAndSettle();
          expectDigitsWhole(t, text);
        }
        // Shown as digits, they are wider than the dots.
        await t.tap(find.byIcon(Icons.visibility_outlined));
        await t.pumpAndSettle();
        expect(find.text('1234'), findsOneWidget);
        expectDigitsWhole(t, text);
        t.testTextInput.enterText('888');
        await t.pumpAndSettle();
        t.testTextInput.enterText('8888');
        await t.pumpAndSettle();
        expectDigitsWhole(t, text);
        expect(find.text('Connect').hitTestable(), findsOneWidget);
        expect(find.text('Not now').hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      }, variant: iphone);

      for (final (kind, error) in [
        ('wrong PIN', wrong),
        ('long error', failed),
      ]) {
        testWidgets('$where, text $text: a $kind reads from start to end', (
          t,
        ) async {
          final prompt = _Pin(error);
          await open(t, phone, text, prompt);
          t.testTextInput.enterText('1234');
          await t.pumpAndSettle();
          await t.tap(find.text('Connect'));
          await t.pumpAndSettle();
          expect(prompt.sent, ['1234']);
          final said = find.text(error);
          final words = t.renderObject<RenderParagraph>(
            find.descendant(of: said, matching: find.byType(RichText)),
          );
          expect(words.textScaler.scale(10), closeTo(10 * text, 0.01));
          final line = words.getFullHeightForCaret(
            const TextPosition(offset: 0),
          );
          final view = shown(t);
          // Its first line shows whole, without a touch.
          expect(t.getRect(said).top, greaterThanOrEqualTo(view.top - 0.5));
          expect(
            t.getRect(said).top + line,
            lessThanOrEqualTo(view.bottom + 0.5),
          );
          // A finger takes it to its last line, and it stays there. Beside
          // the middle: there the caret takes the finger, as in any field.
          Future<void> swipe(double dy) async {
            final finger = Offset(view.left + 60, view.center.dy);
            final g = await t.startGesture(finger);
            for (var i = 0; i < 10; i++) {
              await g.moveBy(Offset(0, dy / 10));
              await t.pump(const Duration(milliseconds: 16));
            }
            await g.up();
            await t.pumpAndSettle();
          }

          for (
            var i = 0;
            i < 40 && t.getRect(said).bottom > view.bottom + 0.5;
            i++
          ) {
            await swipe(-100);
          }
          expect(t.getRect(said).bottom, lessThanOrEqualTo(view.bottom + 0.5));
          await t.pump(const Duration(seconds: 2));
          expect(t.getRect(said).bottom, lessThanOrEqualTo(view.bottom + 0.5));
          expect(shown(t), view);
          // And back to the top of the dialog.
          final title = find.text('Pair with Studio Mac');
          for (var i = 0; i < 40 && t.getRect(title).top < view.top; i++) {
            await swipe(100);
          }
          expect(t.getRect(title).top, greaterThanOrEqualTo(view.top));
          // Typing brings the digits back.
          t.testTextInput.enterText('123');
          await t.pumpAndSettle();
          expectDigitsWhole(t, text);
          expect(find.text('Connect').hitTestable(), findsOneWidget);
          expect(t.takeException(), isNull);
        }, variant: iphone);
      }

      testWidgets('$where, text $text: typing again after an error', (t) async {
        await retry(t, phone, text);
      }, variant: iphone);
    }
  }

  // The tallest keyboards IK12 names: whole on the first entry, and as whole
  // when typing again.
  for (final (where, keys) in [
    ('SE on its side', 230.0),
    ('zoomed SE on its side', 175.0),
    ('iPhone 17 on its side', 260.0),
  ]) {
    testWidgets('$where, text 3.12, a keyboard of $keys: typing again after '
        'an error', (t) async {
      final (size, inset, _) = phones[where]!;
      await retry(t, (size, inset, keys), 3.12);
    }, variant: iphone);
  }

  testWidgets(
    'Android: typing again after an error moves nothing',
    (t) async {
      await open(t, (const Size(411, 914), none, 300), 1, _Pin(wrong));
      t.testTextInput.enterText('1234');
      await t.pumpAndSettle();
      await t.tap(find.text('Connect'));
      await t.pumpAndSettle();
      List<Rect> places() => [
        for (final f in [
          find.text('Pair with Studio Mac'),
          find.byType(EditableText),
          find.text(wrong),
          find.text('Connect'),
        ])
          t.getRect(f),
      ];
      final before = places();
      t.testTextInput.enterText('123');
      await t.pumpAndSettle();
      expect(places(), before);
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
