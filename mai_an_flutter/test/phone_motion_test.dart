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
import 'package:mai_an_lab/player/ui/art_hero.dart';
import 'package:mai_an_lab/player/ui/artwork.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/ui/page_header.dart';
import 'package:mai_an_lab/ui/slide_track.dart';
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
            matching: find.byKey(SlideTrack.pillKey),
          )
          .first;
      final start = t.getCenter(pill).dx;
      // The tab fade (_FadeTab) is the nearest Opacity above each screen.
      double alpha(Type screen) => t
          .widget<Opacity>(
            find
                .ancestor(
                  of: find.byType(screen),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity;
      await t.tap(find.text('Search'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      // The old tab fades out in 90 ms; the new one waits for it.
      expect(alpha(LibraryScreen), closeTo(1 - 80 / 90, .001));
      expect(alpha(SearchScreen), 0);
      final mid = t.getCenter(pill).dx;
      final title = find.descendant(
        of: find.byType(SearchScreen),
        matching: find.byKey(PageHeader.largeTitleKey),
      );
      final x = t.getTopLeft(title).dx;
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byType(LibraryScreen), findsNothing);
      expect(alpha(SearchScreen), inExclusiveRange(0, 1));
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

  testWidgets('The dock gives the keyboard its place and comes back', (
    t,
  ) async {
    await _app(t);
    final bar = find.byType(SlidingSegmented<AppTab>);
    final at = t.getRect(bar);
    double page() => t.getSize(find.byType(LibraryScreen)).height;
    final height = page();
    // As it begins to rise the bar fades where it is.
    t.view.viewInsets = const FakeViewPadding(bottom: 28);
    await t.pump();
    expect(t.getRect(bar), at);
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    await t.pump();
    expect(bar, findsNothing);
    expect(page(), lessThan(height));
    t.view.viewInsets = FakeViewPadding.zero;
    await t.pump();
    expect(t.getRect(bar), at);
    expect(page(), height);
  });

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

  testWidgets('The player rises from the mini-player and goes back down', (
    t,
  ) async {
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
    // The page stays put; the pill grows over it, and its top says how far.
    final pill = t.getRect(
      find
          .descendant(
            of: find.byType(MiniPlayer),
            matching: find.byType(ClipRRect),
          )
          .first,
    );
    Rect pane() {
      final clip = find.ancestor(of: full, matching: find.byType(ClipRRect));
      final w = t.widget<ClipRRect>(clip.first);
      return w.clipBehavior == Clip.none
          ? t.getRect(full)
          : w.clipper!.getClip(t.getSize(full)).outerRect;
    }

    double gone() => pane().top / pill.top;
    // The cover in flight never leaves the page.
    void coverInside() {
      final cover = find.byWidgetPredicate(
        (w) => w is Artwork && w.cacheWidth == ArtHero.smallDecode,
      );
      for (final e in cover.evaluate()) {
        final r = t.getRect(find.byWidget(e.widget));
        expect(pane().inflate(1).expandToInclude(r), pane().inflate(1));
      }
    }

    for (final fling in [false, true]) {
      if (fling) {
        await t.fling(find.text('First'), const Offset(0, -180), 900);
      } else {
        await t.tap(find.text('First'));
      }
      await t.pump();
      await t.pump(const Duration(milliseconds: 180));
      // Pulled up, it opened before the finger left the glass.
      final half = 1 - Curves.easeOutCubic.transform(.5);
      expect(gone(), fling ? inExclusiveRange(0, half) : closeTo(half, .01));
      coverInside();
      await t.pump(const Duration(milliseconds: 181));
      await t.pump();
      expect(gone(), 0);
      if (fling) {
        await t.flingFrom(const Offset(190, 180), const Offset(0, 250), 900);
        await t.pump();
        // It carries on from where the finger let go.
        expect(gone(), greaterThan(.1));
      } else {
        await t.tap(find.byKey(const ValueKey('close player')));
        await t.pump();
        await t.pump(const Duration(milliseconds: 140));
        expect(gone(), closeTo(1 - Curves.easeInCubic.transform(.5), .01));
        coverInside();
        // It goes back to the pill, not past it.
        expect(pane().bottom, greaterThan(pill.bottom));
      }
      await t.pump(const Duration(milliseconds: 321));
      await t.pump();
      expect(full, findsNothing);
    }
    await t.pumpWidget(const SizedBox());
    await t.runAsync(player.flush);
  }, variant: _phones);
}
