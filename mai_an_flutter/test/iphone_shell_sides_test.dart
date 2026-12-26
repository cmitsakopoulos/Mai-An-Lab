// An iPhone on its side: the notch or Dynamic Island and the rounded
// corners take about 60 pt on each side. The tab bar kept clear of them,
// but the pages (the Hub, Library, Search) and the rest of the dock ran
// under them. Synthetic library and player only.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/track_row.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/ui/art_hero.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/player/ui/queue_lever.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'now_playing_layout_test.dart' show rig;

const _setup = [
  "INSERT INTO artists (id, name) VALUES (1, 'Invented Artist')",
  "INSERT INTO albums (id, artist_id, title, genre) VALUES "
      "(1, 1, 'Invented Album', 'Ambient')",
  "INSERT INTO tracks (album_id, title, track_num, path, added_date, duration) "
      "VALUES (1, 'First Invented Song', 1, '/m/1.flac', 100, 200), "
      "(1, 'Second Invented Song', 2, '/m/2.flac', 200, 200)",
];

/// iPhone 17 on its side, in points.
const _side = Size(874, 402);
const _insets = FakeViewPadding(left: 62, right: 62, bottom: 20);

Future<void> _shell(
  WidgetTester tester,
  Size size,
  FakeViewPadding pad, {
  int extraTracks = 0,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = pad;
  tester.view.viewPadding = pad;
  addTearDown(tester.view.reset);
  final dir = Directory.systemTemp.createTempSync('mai_an_sides');
  final path = '${dir.path}/library.db';
  await tester.runAsync(() async {
    final repo = await LibraryRepository.open(
      path,
      writable: true,
      fletSeed: [
        for (final s in _setup) (s, const []),
        for (var i = 3; i <= extraTracks + 2; i++)
          (
            'INSERT INTO tracks (album_id, title, track_num, path, added_date, duration) '
                "VALUES (1, 'Song $i', $i, '/m/$i.flac', $i, 200)",
            const [],
          ),
      ],
    );
    await repo.close();
  });
  final lib = LibraryController(() => LibraryRepository.open(path));
  final browse = BrowseController(
    lib,
    views: LibraryView.fromConfig(const LibraryTabs().visible),
  );
  final landing = LandingController(lib);
  final player = ValueNotifier<PlayerController?>(await rig(tester));
  await tester.runAsync(lib.load);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    landing.dispose();
    browse.dispose();
    lib.dispose();
    // Let the database close before the temp folder goes.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    dir.deleteSync(recursive: true);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: Tokens.theme(brightness: Brightness.dark),
      home: AppShell(
        library: lib,
        browse: browse,
        landing: landing,
        player: player,
        haptics: Haptics(const HapticsConfig(enabled: false)),
        startTab: AppTab.library,
      ),
    ),
  );
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pumpAndSettle();
}

/// The mini player's cover, which fills its left end.
final _cover = find.descendant(
  of: find.byType(MiniPlayer),
  matching: find.byType(ArtHero),
);

/// The page's title: the highest text that says [title].
Rect _title(WidgetTester tester, String title) {
  final rects = [
    for (final e in find.text(title).evaluate())
      tester.getRect(find.byWidget(e.widget).first),
  ]..sort((a, b) => a.top.compareTo(b.top));
  return rects.first;
}

void main() {
  for (final scale in [1.0, 2.0, 3.12]) {
    testWidgets(
      'with the mini player and selection, the last track takes a tap at the end at $scale',
      (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await _shell(tester, _side, _insets, extraTracks: 46);
        final shell = tester.state<AppShellState>(find.byType(AppShell));
        final tracks = shell.widget.library.rows;
        expect(tracks, hasLength(48));
        expect(find.byType(MiniPlayer), findsOneWidget);
        shell.selection.enable(tracks.first);
        await tester.pumpAndSettle();
        final scroll = Scrollable.of(
          tester.element(find.byType(TrackRow).first),
        ).position;
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(scroll.pixels, scroll.maxScrollExtent);
        final last = find.text(tracks.last.title);
        expect(last.hitTestable(), findsOneWidget);
        await tester.tap(last);
        await tester.pumpAndSettle();
        expect(shell.selection.tracks, [tracks.first, tracks.last]);
        expect(scroll.pixels, scroll.maxScrollExtent);

        final row = find.byType(TrackRow).last;
        expect(row.hitTestable(), findsOneWidget);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(shell.selection.tracks, [tracks.first]);
        expect(scroll.pixels, scroll.maxScrollExtent);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  }

  testWidgets(
    'on its side, pages and dock keep clear of the island',
    (tester) async {
      await _shell(tester, _side, _insets);
      final left = _insets.left, right = _side.width - _insets.right;
      // The mini player: the cover on the left, play/pause on the right.
      expect(tester.getRect(_cover).left, greaterThan(left));
      expect(tester.getRect(find.byType(LeverButton)).right, lessThan(right));
      expect(_title(tester, 'Library').left, greaterThan(left));
      // The tab bar stays where it was: inside the insets, once.
      final tabs = tester.getRect(find.text('Hub').last);
      expect(tabs.left, greaterThan(left));
      expect(tabs.left, lessThan(_side.width / 3));

      await tester.tap(find.text('Hub').last);
      await tester.pumpAndSettle();
      expect(_title(tester, 'Hub').left, greaterThan(left));
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'upright, nothing moves',
    (tester) async {
      await _shell(
        tester,
        const Size(402, 874),
        const FakeViewPadding(top: 62, bottom: 34),
      );
      expect(
        tester.getRect(_cover).left,
        Tokens.dockPad(tester.element(_cover)),
      );
      expect(_title(tester, 'Library').left, lessThan(30));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'Android on its side is left as it was',
    (tester) async {
      await _shell(tester, _side, _insets);
      expect(tester.getRect(_cover).left, lessThan(_insets.left));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
