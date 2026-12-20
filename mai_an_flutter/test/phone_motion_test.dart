import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/main.dart' show MaiAnApp;
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/ui/page_header.dart';
import 'package:mai_an_lab/ui/sliding_segmented.dart';

import 'fake_backend.dart';

final _phones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

Future<void> _app(WidgetTester tester, {PlayerController? playback}) async {
  tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final dir = Directory.systemTemp.createTempSync('mai_an_motion');
  addTearDown(() => dir.deleteSync(recursive: true));
  final config = ConfigController(ConfigStore(dir.path));
  final library = LibraryController(() async => throw UnimplementedError());
  final landing = LandingController(library);
  final browse = BrowseController(library, views: LibraryView.values);
  final player = ValueNotifier<PlayerController?>(playback);
  final haptics = Haptics(const HapticsConfig(enabled: false));
  addTearDown(() {
    config.dispose();
    landing.dispose();
    browse.dispose();
    library.dispose();
    player.dispose();
  });
  final deps = SettingsDeps(
    dataDir: dir.path,
    config: config,
    library: library,
    player: player,
    haptics: haptics,
  );
  await tester.pumpWidget(
    MaiAnApp(
      library: library,
      browse: browse,
      landing: landing,
      player: player,
      config: config,
      haptics: haptics,
      settings: deps,
    ),
  );

  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets(
    'Library to Search moves the pill, fades tabs and brings the title in',
    (t) async {
      await _app(t);
      final pill = find
          .descendant(
            of: find.byType(SlidingSegmented<AppTab>),
            matching: find.byType(FractionallySizedBox),
          )
          .first;
      final start = t.getCenter(pill).dx;
      double alpha(Type screen) => t
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.byType(screen),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      await t.tap(find.text('Search'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      expect(
        alpha(LibraryScreen),
        closeTo(1 - Curves.easeInCubic.transform(.5), .001),
      );
      expect(
        alpha(SearchScreen),
        closeTo(Curves.easeOutCubic.transform(80 / 220), .001),
      );
      final mid = t.getCenter(pill).dx;
      final title = find.descendant(
        of: find.byType(SearchScreen),
        matching: find.byKey(PageHeader.largeTitleKey),
      );
      final x = t.getTopLeft(title).dx;
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byType(LibraryScreen), findsNothing);
      expect(alpha(SearchScreen), lessThan(1));
      await t.pump(const Duration(milliseconds: 140));
      expect(alpha(SearchScreen), 1);
      expect(mid, inExclusiveRange(t.getCenter(pill).dx, start));
      expect(
        x - t.getTopLeft(title).dx,
        closeTo(12 * (1 - Curves.easeOutCubic.transform(.25)), .01),
      );
      await t.pumpWidget(const SizedBox());
    },
    variant: _phones,
  );

  testWidgets(
    'Pushed lists clamp like Pixel while the iPhone keeps edge back',
    (t) async {
      await _app(t);
      final ios = defaultTargetPlatform == TargetPlatform.iOS;
      final nav = Navigator.of(t.element(find.byType(AppShell)));
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: PageHeader(
              title: 'Details',
              child: ListView(children: const [SizedBox(height: 2000)]),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final list = find.byType(ListView);
      final position = t
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)),
          )
          .position;
      final pull = await t.startGesture(t.getCenter(list));
      await pull.moveBy(const Offset(0, 40));
      await t.pump();
      await pull.moveBy(const Offset(0, 90));
      await t.pump();
      expect(position.pixels, 0);
      expect(find.byType(StretchingOverscrollIndicator), findsOneWidget);
      await pull.up();
      await t.pumpAndSettle();

      position.jumpTo(24);
      await t.pumpAndSettle();
      final title = find.byKey(PageHeader.largeTitleKey);
      final scale = t.widget<Transform>(
        find.descendant(of: title, matching: find.byType(Transform)).first,
      );
      expect(scale.transform.entry(0, 0), closeTo(27 / 34, .001));
      position.jumpTo(position.maxScrollExtent);
      await t.pumpAndSettle();
      expect(title, findsNothing);
      if (ios) {
        t.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        await t.pump();
        expect(position.pixels, position.maxScrollExtent);
        final indicator = OverscrollIndicatorNotification(leading: true);
        indicator.dispatch(t.element(list));
        expect(indicator.accepted, isFalse);
      }
      await t.tap(find.text('Details'));
      if (ios) {
        expect(position.pixels, 0);
        t.platformDispatcher.clearAccessibilityFeaturesTestValue();
      }
      await t.pumpAndSettle();
      expect(position.pixels, 0);
      if (ios) {
        // Short swipe cancels, long swipe completes.
        for (final dx in [75.0, 300.0]) {
          final swipe = await t.startGesture(const Offset(1, 360));
          await swipe.moveBy(const Offset(25, 0));
          await swipe.moveBy(Offset(dx, 0));
          await t.pump();
          expect(t.getTopLeft(list).dx, greaterThan(0));
          await swipe.up();
          await t.pump();
          await t.pump(const Duration(milliseconds: 500));
          expect(nav.canPop(), dx < 390 / 2);
        }
      } else {
        nav.pop();
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
      }
      await t.pumpWidget(const SizedBox());
    },
    variant: _phones,
  );

  testWidgets(
    'Mini-player tap and fling use the same rise and reverse fade',
    (t) async {
      final dir = Directory.systemTemp.createTempSync('motion_queue');
      addTearDown(() => dir.deleteSync(recursive: true));
      late PlayerController player;
      await t.runAsync(() async {
        player = PlayerController(
          backend: FakeBackend(),
          store: QueueStore(dir.path),
          prefs: Prefs(dir.path),
          libraryTracks: () async => const [],
        );

        await player.init();
        const song = Track(
          id: 1,
          title: 'First',
          artist: 'River',
          album: 'Test',
          path: '/m/first.mp3',
          duration: 300,
          format: 'mp3',
        );
        await player.playTrack(song, context: const [song]);
        await player.settled;
      });
      addTearDown(player.dispose);
      await _app(t, playback: player);
      final full = find.byType(NowPlaying);
      void frame(double progress) {
        final fade = t.widget<FadeTransition>(
          find.ancestor(of: full, matching: find.byType(FadeTransition)).first,
        );
        expect(fade.opacity.value, closeTo(progress, .001));
        expect(t.getTopLeft(full).dy, closeTo(844 * .08 * (1 - progress), .01));
      }

      for (final fling in [false, true]) {
        if (fling) {
          await t.fling(find.text('First'), const Offset(0, -180), 900);
        } else {
          await t.tap(find.text('First'));
        }
        await t.pump();
        await t.pump(const Duration(milliseconds: 160));
        frame(Curves.easeOutCubic.transform(.5));
        await t.pump(const Duration(milliseconds: 160));
        await t.pump();
        frame(1);
        if (fling) {
          await t.flingFrom(const Offset(190, 180), const Offset(0, 250), 900);
        } else {
          await t.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
        }
        await t.pump();
        await t.pump(const Duration(milliseconds: 110));
        frame(Curves.easeInCubic.transform(.5));
        // Advance just beyond the 220 ms reverse boundary to remove the route.
        await t.pump(const Duration(milliseconds: 111));
        await t.pump();
        expect(full, findsNothing);
      }
      await t.pumpWidget(const SizedBox());
      await t.runAsync(player.flush);
    },
    variant: _phones,
  );
}
