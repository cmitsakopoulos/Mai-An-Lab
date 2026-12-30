import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart' show SettingsPage;
import 'package:mai_an_lab/ui/frost.dart' show ShellInsets;
import 'package:mai_an_lab/ui/page_header.dart' show HeaderInsets;
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';

/// IK8: with no songs yet, Choose folder was under the dock on an iPhone on its
/// side, and upright with the largest text, and nothing scrolled.
void main() {
  const phones = {
    'small': (Size(375, 667), FakeViewPadding(top: 20)),
    'large': (Size(440, 956), FakeViewPadding(top: 62, bottom: 34)),
    'small, on its side': (Size(667, 375), FakeViewPadding.zero),
    'on its side': (
      Size(874, 402),
      FakeViewPadding(left: 62, right: 62, bottom: 20),
    ),
  };

  /// The room under the page: the tab bar, and the mini player over it.
  double dockOf(FakeViewPadding inset, {required bool playing}) =>
      58 + inset.bottom + (playing ? 74 : 0);

  Future<List<SettingsPage?>> pump(
    WidgetTester t,
    (Size, FakeViewPadding) phone,
    double text, {
    required bool playing,
  }) async {
    final (size, inset) = phone;
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = inset
      ..viewPadding = inset;
    t.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    final dir = Directory.systemTemp.createTempSync('iphone_empty');
    final db = sqlite3.open('${dir.path}/library.db');
    createLibrarySchema(db);
    db.close();
    final lib = LibraryController(
      () => LibraryRepository.open('${dir.path}/library.db'),
    );
    final browse = BrowseController(lib, views: LibraryView.values);
    final player = ValueNotifier<PlayerController?>(null);
    await t.runAsync(lib.load);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      browse.dispose();
      lib.dispose();
      player.dispose();
      // Let the database close before the temp folder goes.
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      dir.deleteSync(recursive: true);
    });
    final opened = <SettingsPage?>[];
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        // As the shell gives it room: clear of the sides, over the dock.
        home: SafeArea(
          top: false,
          bottom: false,
          child: ShellInsets(
            bottom: dockOf(inset, playing: playing),
            child: LibraryScreen(
              controller: lib,
              browse: browse,
              player: player,
              haptics: Haptics(const HapticsConfig(enabled: false)),
              onOpenSettings: ([page]) => opened.add(page),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return opened;
  }

  final button = find.text('Choose folder');

  for (final MapEntry(key: where, value: phone) in phones.entries) {
    for (final text in [1.0, 1.35, 2.0, 3.12]) {
      for (final playing in [false, true]) {
        testWidgets(
          '$where iPhone, text $text, ${playing ? 'mini player' : 'tabs only'}: '
          'a swipe brings Choose folder above the dock',
          (t) async {
            final opened = await pump(t, phone, text, playing: playing);
            expect(t.takeException(), isNull);
            final (size, inset) = phone;
            final dock = size.height - dockOf(inset, playing: playing);
            for (
              var i = 0;
              i < 40 && t.getRect(button).bottom > dock + .5;
              i++
            ) {
              // Just above the dock, in the middle: where a thumb is.
              await t.dragFrom(
                Offset(size.width / 2, dock - 12),
                const Offset(0, -120),
              );
              await t.pumpAndSettle();
            }
            final at = t.getRect(button);
            expect(at.bottom, lessThanOrEqualTo(dock + .5));
            await t.tapAt(at.center);
            expect(opened, [SettingsPage.storage]);
            expect(t.takeException(), isNull);
          },
          variant: TargetPlatformVariant.only(TargetPlatform.iOS),
        );
      }
    }
  }

  testWidgets(
    'where it fits it stays in the middle',
    (t) async {
      await pump(t, phones['large']!, 1, playing: false);
      final icon = find.byIcon(Icons.library_music_outlined);
      final chrome = HeaderInsets.topOf(t.element(icon));
      final dock = 956 - dockOf(phones['large']!.$2, playing: false);
      final all = t.getRect(
        find.ancestor(of: icon, matching: find.byType(Column)).first,
      );
      expect(all.center.dy, closeTo((chrome + dock) / 2, .5));
    },
    variant: TargetPlatformVariant.mobile(),
  );

  testWidgets(
    'Android still has nothing to scroll here',
    (t) async {
      await pump(t, phones['large']!, 1, playing: false);
      expect(
        find.ancestor(of: button, matching: find.byType(Scrollable)),
        findsNothing,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
