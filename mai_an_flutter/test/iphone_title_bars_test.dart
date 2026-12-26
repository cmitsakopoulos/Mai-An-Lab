import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/companion_lab_page.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_search.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'support/fake_soulseek_platform.dart';

/// IK14: the title bars of Soulseek on this iPhone and Soulseek via
/// Companion keep clear of the island on an iPhone on its side. Their lists
/// already did, and must not move.
void main() {
  const side = Size(874, 402);
  // iOS gives both sides the same inset whichever way the phone is turned;
  // one side alone shows that each is respected.
  const turned = {
    'both sides': FakeViewPadding(left: 62, right: 62, bottom: 20),
    'left': FakeViewPadding(left: 62, bottom: 20),
    'right': FakeViewPadding(right: 62, bottom: 20),
  };
  const pages = {
    'direct': 'Soulseek on this iPhone',
    'companion': 'Soulseek via Companion',
  };

  /// Opens the page over another, as Settings does. Nothing is paired, on
  /// or connected.
  Future<void> open(
    WidgetTester t,
    String page,
    Size size,
    FakeViewPadding inset,
  ) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = inset
      ..viewPadding = inset;
    addTearDown(t.view.reset);
    const channel = MethodChannel('mai_an/app');
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    final session = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(),
      engineFor: (_) => null,
    );
    // An address kept for examples: nothing is there, and nothing dials it.
    final pairing = CompanionLabPairing('192.0.2.7', Uint8List(1));
    final library = LibraryController(() async => throw UnimplementedError());
    addTearDown(session.dispose);
    addTearDown(pairing.dispose);
    addTearDown(library.dispose);
    await t.pumpWidget(
      MaterialApp(theme: Tokens.theme(), home: const Text('underneath')),
    );
    t
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute<void>(
            builder: (_) => page == 'direct'
                ? IPhoneDirectSearch(
                    session: session,
                    library: library,
                    play: (_) {},
                  )
                : CompanionLabPage(
                    music: () async => Directory.systemTemp,
                    session: session,
                    library: library,
                    pairing: pairing,
                    play: (_) async {},
                  ),
          ),
        );
    await t.pumpAndSettle();
  }

  final back = find.ancestor(
    of: find.byIcon(Icons.arrow_back_ios_new_rounded),
    matching: find.byType(IconButton),
  );

  for (final MapEntry(key: page, value: title) in pages.entries) {
    for (final MapEntry(key: where, value: inset) in turned.entries) {
      testWidgets(
        '$title, island $where: the title bar keeps clear of it',
        (t) async {
          await open(t, page, side, inset);
          final button = t.getRect(back);
          expect(button.left, greaterThanOrEqualTo(inset.left));
          expect(button.width, greaterThanOrEqualTo(44));
          expect(button.height, greaterThanOrEqualTo(44));
          final name = t.getRect(find.text(title));
          expect(name.left, greaterThanOrEqualTo(button.right - 1));
          expect(name.right, lessThanOrEqualTo(side.width - inset.right));

          // The list is where it was: inset once, not twice.
          final list = t.getRect(find.byType(ListView));
          final safe = side.width - inset.left - inset.right;
          final width = page == 'direct' || safe < 560 ? safe : 560.0;
          expect(list.width, width);
          expect(list.left, inset.left + (safe - width) / 2);

          // Every corner of the button takes the tap: 1 pt inside each.
          for (final at in [
            button.topLeft + const Offset(1, 1),
            button.topRight + const Offset(-1, 1),
            button.bottomLeft + const Offset(1, -1),
            button.bottomRight + const Offset(-1, -1),
          ]) {
            expect(
              t.hitTestOnBinding(at).path.map((e) => e.target),
              contains(
                t.renderObject(
                  find.descendant(
                    of: back,
                    matching: find.byWidgetPredicate((w) => w is InkResponse),
                  ),
                ),
              ),
              reason: '$at',
            );
          }
          await t.tapAt(button.centerLeft + const Offset(1, 0));
          await t.pumpAndSettle();
          expect(find.text('underneath'), findsOneWidget);
          expect(back, findsNothing);
          expect(t.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }

    testWidgets('$title: nothing moves upright', (t) async {
      await open(
        t,
        page,
        const Size(402, 874),
        const FakeViewPadding(top: 62, bottom: 34),
      );
      expect(t.getRect(back).left, lessThan(10));
      expect(t.getRect(find.byType(ListView)).left, 0);
    }, variant: TargetPlatformVariant.mobile());

    testWidgets(
      '$title: Android is left as it was',
      (t) async {
        await open(t, page, side, turned['both sides']!);
        expect(t.getRect(back).left, lessThan(10));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
