import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/sync_dialogs.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _Pin implements PinPrompt {
  @override
  bool get server => false;
  final sent = <String>[];
  @override
  String get name => 'Studio Mac';
  @override
  String get via => '192.0.2.7';
  @override
  Future<String?> submit(String pin) async {
    sent.add(pin);
    return 'Wrong PIN. Try again.';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Transfers implements TransferPrompt {
  var downloads = 0;
  @override
  String get macName => 'Studio Mac';
  @override
  List<Map<String, Object?>> get transfers => [
    for (var i = 0; i < 6; i++) {'title': 'Song $i', 'artist': 'Artist $i'},
  ];
  @override
  String get summary => '6 tracks · AAC VBR · acoustic features included';
  @override
  String? get cost => 'This is mobile data.';
  @override
  void download() => downloads++;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// IK6: pairing and the transfers offer with an iPhone's larger text, its
/// keyboard up, small, large and on its side: everything can be read, and
/// the buttons stay on screen.
void main() {
  // The test font's letters are twice as wide as a real one's, which at 3x
  // leaves no room for anything. Flutter's own Roboto is about as wide as
  // the iPhone's.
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

  const phones = {
    'small': (Size(375, 667), FakeViewPadding(top: 20), 260.0),
    'large': (Size(440, 956), FakeViewPadding(top: 62, bottom: 34), 336.0),
    'on its side': (
      Size(874, 402),
      FakeViewPadding(left: 62, right: 62, bottom: 20),
      200.0,
    ),
  };
  final iphone = TargetPlatformVariant.only(TargetPlatform.iOS);

  Future<void> open(
    WidgetTester t,
    (Size, FakeViewPadding, double) phone,
    double text,
    Widget dialog,
  ) async {
    final (size, inset, _) = phone;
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
            onPressed: () =>
                showDialog<void>(context: context, builder: (_) => dialog),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  /// The keyboard comes up over 24 frames, as iOS does, once the PIN's
  /// field has asked for it.
  Future<void> keyboardUp(
    WidgetTester t,
    (Size, FakeViewPadding, double) phone,
  ) async {
    final (_, inset, keys) = phone;
    expect(t.testTextInput.isVisible, isTrue);
    for (var i = 1; i <= 24; i++) {
      final up = keys * i / 24;
      t.view
        ..viewInsets = FakeViewPadding(bottom: up)
        ..padding = FakeViewPadding(
          left: inset.left,
          top: inset.top,
          right: inset.right,
          bottom: (inset.bottom - up).clamp(0, inset.bottom),
        );
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.pumpAndSettle();
  }

  for (final MapEntry(key: where, value: phone) in phones.entries) {
    for (final text in [1.0, 1.35, 2.0, 3.12]) {
      // Typed and tapped as a person would: nothing scrolls it for them.
      testWidgets('PIN, $where iPhone, text $text', (t) async {
        final prompt = _Pin();
        await open(t, phone, text, PinDialog(prompt: prompt));
        await keyboardUp(t, phone);
        final digits = find.byType(EditableText).hitTestable();
        expect(digits, findsOneWidget);
        // Too short: said where it can be read, and nothing is sent.
        t.testTextInput.enterText('12');
        await t.pumpAndSettle();
        await t.tap(find.text('Connect'));
        await t.pumpAndSettle();
        expect(prompt.sent, isEmpty);
        expect(
          find.text('Please enter the 4-digit PIN.').hitTestable(),
          findsOneWidget,
        );
        // Typing again brings the digits back.
        t.testTextInput.enterText('1234');
        await t.pumpAndSettle();
        expect(digits, findsOneWidget);
        await t.tap(find.text('Connect'));
        await t.pumpAndSettle();
        expect(prompt.sent, ['1234']);
        expect(
          find.text('Wrong PIN. Try again.').hitTestable(),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
      }, variant: iphone);

      if (text > 2) continue;
      testWidgets('transfers, $where iPhone, text $text', (t) async {
        final prompt = _Transfers();
        await open(t, phone, text, TransferDialog(prompt: prompt));
        expect(t.takeException(), isNull);
        await t.dragUntilVisible(
          find.text('Song 0'),
          find.byType(CustomScrollView),
          const Offset(0, -40),
        );
        await t.pumpAndSettle();
        expect(find.text('Song 0').hitTestable(), findsOneWidget);
        await t.tap(find.text('Download (6)'));
        expect(prompt.downloads, 1);
        expect(t.takeException(), isNull);
      }, variant: iphone);
    }
  }
}
