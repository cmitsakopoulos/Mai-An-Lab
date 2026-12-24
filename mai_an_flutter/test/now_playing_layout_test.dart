import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show SongLyrics;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/autoplay.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/art_hero.dart';
import 'package:mai_an_lab/player/ui/artwork.dart';
import 'package:mai_an_lab/player/ui/lyrics_panel.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/player/ui/outline_progress.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/player/ui/player_controls.dart';
import 'package:mai_an_lab/player/ui/player_menus.dart';
import 'package:mai_an_lab/player/ui/queue_sheet.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

Future<PlayerController> rig(WidgetTester tester) async {
  final dir = Directory.systemTemp.createTempSync('player');
  late PlayerController p;
  await tester.runAsync(() async {
    p = PlayerController(
      backend: FakeBackend(),
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
    );
    await p.init();
    const t = Track(
      id: 1,
      path: '/m/1.mp3',
      title: 'Hyperballad',
      artist: 'Björk',
      album: 'Post',
      duration: 300,
      format: 'mp3',
    );
    const next = Track(
      id: 2,
      path: '/m/2.mp3',
      title: 'Second track',
      artist: 'Another artist',
      album: 'Next',
      duration: 300,
      format: 'mp3',
    );
    await p.playTrack(t, context: const [t, next]);
    await p.settled;
  });
  // Exercise both halves of the mode switch without loading a library.
  final library = LibraryController(() => throw StateError('No database'));
  p.autoplay = AutoPlay(player: p, library: library);
  addTearDown(() async {
    p.autoplay?.dispose();
    library.dispose();
    await p.flush();
    p.dispose();
    dir.deleteSync(recursive: true);
  });
  return p;
}

void viewport(
  WidgetTester tester,
  Size size, [
  FakeViewPadding padding = FakeViewPadding.zero,
]) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewPadding = padding;
  tester.view.padding = padding;
}

Future<PlayerController> openPlayer(
  WidgetTester tester,
  Size size,
  double scale,
  Brightness brightness, {
  FakeViewPadding padding = FakeViewPadding.zero,
}) async {
  viewport(tester, size, padding);
  addTearDown(tester.view.reset);
  final p = await rig(tester);
  await tester.pumpWidget(
    MaterialApp(
      theme: Tokens.theme(brightness: brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayer(player: p),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Hyperballad'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 160));
  await tester.pumpAndSettle();
  expect(find.byType(NowPlaying), findsOneWidget);
  return p;
}

Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
}

const phones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});
final close = find.byKey(const ValueKey('close player'));
final queue = find.text('Queue');
final art = find.byType(ArtHero);
final playing = find.byWidgetPredicate((w) => w is PlayPauseIcon && w.playing);

/// The top of the player's page, which the mini player grows into.
double pageTop(WidgetTester tester) {
  final page = find.byType(NowPlaying);
  final clip = tester.widget<ClipRRect>(
    find.ancestor(of: page, matching: find.byType(ClipRRect)).first,
  );
  return clip.clipBehavior == Clip.none
      ? 0
      : clip.clipper!.getClip(tester.getSize(page)).top;
}

void main() {
  for (final (size, scale) in [
    (const Size(390, 844), 1.0),
    (const Size(320, 568), 2.0),
    (const Size(320, 568), 3.1),
    (const Size(390, 844), 3.1),
    (const Size(844, 390), 1.0),
    (const Size(568, 320), 3.1),
  ]) {
    testWidgets('Player, seek and queue at $size $scale×', (tester) async {
      final p = await openPlayer(tester, size, scale, Brightness.dark);
      expect(art.hitTestable(), findsOneWidget);
      if (size.height == 844 && scale == 1) {
        // The cover takes the page's width, and everything fits.
        expect(tester.getSize(art), const Size.square(338));
        for (final f in [playing, queue, find.byType(Slider)]) {
          expect(f.hitTestable(), findsOneWidget);
        }
      }
      final slider = find.byType(Slider);
      await reveal(tester, slider);
      await tester.runAsync(() async {
        await tester.tap(slider);
        await p.settled;
      });
      await tester.pumpAndSettle();
      expect(p.position.value.inSeconds, closeTo(150, 2));
      for (final f in [
        find.byTooltip('More about this song'),
        find.byType(QualityButton),
        find.byIcon(Icons.skip_previous_rounded),
        playing,
        find.byIcon(Icons.skip_next_rounded),
        find.byIcon(Icons.lyrics_outlined),
        find.byIcon(Icons.speaker_group_outlined),
        find.byIcon(Icons.queue_music_rounded),
      ]) {
        await reveal(tester, f);
      }
      for (final label in ['Lyrics', 'Plays on', 'Hyperballad', 'Queue']) {
        final text = find.text(label);
        final paragraph = tester.renderObject<RenderParagraph>(text);
        expect(paragraph.didExceedMaxLines, isFalse, reason: label);
      }
      await reveal(tester, queue);
      await tester.tap(queue);
      await tester.pumpAndSettle();
      expect(find.byType(QueueSheet), findsOneWidget);
      // Shuffle and repeat live here now.
      expect(find.byIcon(Icons.shuffle_rounded), findsOneWidget);
      await reveal(tester, find.byIcon(Icons.repeat_rounded));
      await tester.runAsync(() async {
        await tester.tap(find.byIcon(Icons.repeat_rounded));
        await p.settled;
      });
      await tester.pumpAndSettle();
      expect(find.text('This song'), findsOneWidget);
      final second = find.text('Second track');
      await tester.dragUntilVisible(
        second,
        find.byType(ReorderableListView),
        const Offset(0, -80),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.fling(second, const Offset(-250, 0), 1500);
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await p.settled;
      });
      await tester.pumpAndSettle();
      expect(p.queue.length, 1);
      expect(p.queue.current?.title, 'Hyperballad');
      expect(find.text('Undo'), findsOneWidget);
      final done = find.bySemanticsLabel('Close the queue');
      await reveal(tester, done);
      await tester.tap(done);
      await tester.pumpAndSettle();
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.byType(NowPlaying), findsNothing);
    }, variant: phones);
  }
  for (final (size, safe) in const [
    (Size(390, 844), FakeViewPadding(top: 47, bottom: 34)),
    (Size(412, 915), FakeViewPadding(top: 50, bottom: 24)),
    (Size(360, 800), FakeViewPadding(top: 24, bottom: 24)),
    (Size(430, 932), FakeViewPadding(top: 59, bottom: 34)),
    (Size(834, 1194), FakeViewPadding(top: 24, bottom: 20)),
    (Size(1194, 834), FakeViewPadding(top: 24, bottom: 20)),
  ]) {
    testWidgets('$size: the cover to the last button is centred on the screen, '
        'and lyrics move no button', (tester) async {
      final p = await openPlayer(
        tester,
        size,
        1,
        Brightness.dark,
        padding: safe,
      );
      final button = find.byType(PlayButton);
      final cover = tester.getRect(find.byType(ArtHero));
      final last = tester.getRect(button);
      if (size.width < size.height) {
        expect(
          (cover.top + last.bottom) / 2,
          moreOrLessEquals(size.height / 2, epsilon: 1),
        );
        expect(cover.top, greaterThanOrEqualTo(safe.top + 44));
        expect(
          tester.getRect(find.text('Hyperballad').last).top - cover.bottom,
          inInclusiveRange(12, 24),
        );
      } else {
        for (final (top, bottom) in [
          (cover.top, cover.bottom),
          (tester.getRect(find.text('Hyperballad').last).top, last.bottom),
        ]) {
          expect(
            (top + bottom) / 2,
            moreOrLessEquals(size.height / 2, epsilon: 9),
          );
        }
      }
      await tester.tap(find.text('Lyrics'));
      await tester.pumpAndSettle();
      expect(tester.getRect(button), last);
      expect(p.queue.currentIndex, 0);
    });
  }

  for (final size in const [Size(393, 852), Size(852, 393)]) {
    testWidgets('$size: one cover goes between its two places', (tester) async {
      await openPlayer(tester, size, 1, Brightness.dark);
      final going = find.byType(CoverInFlight);
      Rect cover() => tester.getRect(find.byType(ArtHero));
      final large = cover();
      expect(going, findsNothing);
      await reveal(tester, find.text('Lyrics').last);
      await tester.tap(find.text('Lyrics').last);
      await tester.pump();
      expect(tester.getRect(going), rectMoreOrLessEquals(large, epsilon: 1));
      await tester.pump(const Duration(milliseconds: 80));
      final part = tester.getRect(going);
      expect(part.width, inExclusiveRange(48, large.width));
      expect(part.width, moreOrLessEquals(part.height, epsilon: .1));
      // Back before it got there: it turns round where it is.
      await tester.tap(find.text('Lyrics').last);
      await tester.pump();
      expect(tester.getRect(going), rectMoreOrLessEquals(part, epsilon: 8));
      await tester.pumpAndSettle();
      expect(going, findsNothing);
      expect(find.byType(LyricsPanel), findsNothing);
      expect(cover(), large);
      await tester.tap(find.text('Lyrics').last);
      await tester.pumpAndSettle();
      expect(going, findsNothing);
      expect(cover().size, const Size(48, 48));
      // At once with Reduce Motion.
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lyrics').last);
      await tester.pump();
      expect(going, findsNothing);
      expect(find.byType(LyricsPanel), findsNothing);
      expect(cover(), large);
    });
  }

  testWidgets('Safe portrait to landscape, lyrics and remote controls', (
    tester,
  ) async {
    final p = await openPlayer(
      tester,
      const Size(393, 852),
      3.1,
      Brightness.light,
      padding: const FakeViewPadding(top: 59, bottom: 34),
    );
    expect(tester.getTopLeft(close).dy, 59);
    p.lyricsOf = (path, {force = false}) async => SongLyrics.fromText(
      List.generate(
        24,
        (i) => '[00:${i.toString().padLeft(2, '0')}.00]Line $i',
      ).join('\n'),
      source: 'lrclib',
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.byIcon(Icons.lyrics_outlined));
    await tester.tap(find.byIcon(Icons.lyrics_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(LyricsPanel), findsOneWidget);
    viewport(
      tester,
      const Size(852, 393),
      const FakeViewPadding(left: 59, right: 59, bottom: 21),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(close).dx, 59);
    expect(tester.getTopRight(queue).dx, lessThan(852 - 59));
    await reveal(tester, find.text('Line 8'));
    await tester.runAsync(() async {
      await tester.tap(find.text('Line 8'));
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(p.position.value.inSeconds, 8);
    await reveal(tester, find.byIcon(Icons.lyrics_rounded));
    final y = tester.getCenter(find.byIcon(Icons.lyrics_rounded)).dy;
    (p.backend as FakeBackend)
      ..position = const Duration(seconds: 16)
      ..emit();
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.byIcon(Icons.lyrics_rounded)).dy, y);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();
    final inner = Scrollable.of(tester.element(find.text('Line 16'))).position;
    final before = inner.pixels;
    (p.backend as FakeBackend)
      ..position = const Duration(seconds: 17)
      ..emit();
    await tester.pump();
    expect(inner.pixels, greaterThan(before));
    expect(inner.isScrollingNotifier.value, isFalse);
    expect(tester.getCenter(find.byIcon(Icons.lyrics_rounded)).dy, y);
    await tester.tap(find.byIcon(Icons.lyrics_rounded));
    await tester.pumpAndSettle();
    final remote = ComputerRemote(p, link: () => null)
      ..on = 'Studio Computer'
      ..now = {
        'title': 'A very long song title',
        'playing': true,
        'dur': 3700000,
      };
    addTearDown(remote.dispose);
    p.computer = remote;
    viewport(
      tester,
      const Size(320, 568),
      const FakeViewPadding(top: 24, bottom: 16),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Playing on Studio Computer'));
    await reveal(tester, find.byIcon(Icons.queue_music_rounded));
    expect(
      tester.getBottomRight(find.byIcon(Icons.queue_music_rounded)).dy,
      lessThan(568 - 16),
    );
    await tester.tap(close);
    await tester.pumpAndSettle();
  }, variant: phones);

  testWidgets('Small landscape keeps the last action above the keyboard', (
    tester,
  ) async {
    await openPlayer(
      tester,
      const Size(568, 320),
      2,
      Brightness.light,
      padding: const FakeViewPadding(left: 32, right: 32),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 120);
    await tester.pumpAndSettle();
    final last = find.byIcon(Icons.queue_music_rounded);
    await tester.dragUntilVisible(
      last.hitTestable(),
      find.byType(SingleChildScrollView).first,
      const Offset(0, -75),
      maxIteration: 40,
    );
    await tester.pumpAndSettle();
    await reveal(tester, last);
    expect(tester.getBottomRight(last).dy, lessThan(200));
    expect(queue.hitTestable(), findsOneWidget);
    expect(close.hitTestable(), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
  }, variant: phones);

  testWidgets(
    'Standard portrait keeps artwork gestures and visible transport',
    (tester) async {
      final p = await openPlayer(
        tester,
        const Size(412, 915),
        1,
        Brightness.light,
        padding: const FakeViewPadding(top: 32, bottom: 24),
      );
      expect(playing.hitTestable(), findsOneWidget);
      // One tap does nothing; two on a side go ten seconds that way.
      Future<void> twice(Offset at) async {
        await tester.runAsync(() async {
          await tester.tapAt(at);
          await Future<void>.delayed(const Duration(milliseconds: 60));
          await tester.tapAt(at);
          await p.settled;
        });
        await tester.pumpAndSettle();
      }

      await tester.runAsync(() async {
        await tester.tap(art);
        await Future<void>.delayed(const Duration(milliseconds: 400));
      });
      expect(p.playing, isTrue);
      (p.backend as FakeBackend)
        ..position = const Duration(seconds: 60)
        ..emit();
      final cover = tester.getRect(art);
      await twice(cover.centerRight - const Offset(60, 0));
      expect(p.livePosition.inSeconds, 70);
      await twice(cover.centerLeft + const Offset(60, 0));
      expect(p.livePosition.inSeconds, 60);
      await tester.fling(art, const Offset(0, 200), 1000);
      await tester.pumpAndSettle();
      expect(find.byType(NowPlaying), findsNothing);
    },
    variant: phones,
  );

  testWidgets('a long title leaves the transport on screen', (tester) async {
    final p = await openPlayer(
      tester,
      const Size(360, 640),
      1,
      Brightness.dark,
      padding: const FakeViewPadding(top: 24, bottom: 16),
    );
    final long = Track(
      id: 9,
      path: '/m/9.mp3',
      title: 'Concerto No. 1 in E major, Op. 8 ' * 4,
      artist: 'Academy of Ancient Music, ' * 4,
      album: 'The Four Seasons',
      duration: 300,
      format: 'mp3',
    );
    await tester.runAsync(() async {
      await p.playTrack(long, context: [long]);
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(playing).dy, lessThan(640 - 16));
    await tester.tap(close);
    await tester.pumpAndSettle();
  }, variant: phones);

  testWidgets('dragging down closes a page long enough to scroll', (
    tester,
  ) async {
    await openPlayer(tester, const Size(320, 568), 2, Brightness.dark);
    final page = find.byType(SingleChildScrollView).first;
    final scroll = Scrollable.of(tester.element(find.byType(Slider))).position;
    expect(scroll.maxScrollExtent, greaterThan(100));

    // Scrolling back up in one long drag is not a wish to close.
    await tester.drag(page, const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(scroll.pixels, greaterThan(0));
    await tester.drag(page, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsOneWidget);
    expect(scroll.pixels, 0);

    await tester.drag(page, const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
  }, variant: phones);

  for (final (name, turned) in [('Back', false), ('a turned phone', true)]) {
    testWidgets('$name while a finger pulls the player down: the app still '
        'takes taps', (tester) async {
      final p = await openPlayer(
        tester,
        const Size(400, 800),
        1,
        Brightness.dark,
      );
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      final g = await tester.startGesture(const Offset(200, 200));
      for (var i = 0; i < 4; i++) {
        await g.moveBy(const Offset(0, 30));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(nav.userGestureInProgress, isTrue);
      if (turned) {
        await tester.binding.setSurfaceSize(const Size(800, 400));
      } else {
        nav.pop();
      }
      await tester.pump(const Duration(milliseconds: 40));
      // The finger goes on for a while.
      for (var i = 0; i < 4; i++) {
        await g.moveBy(const Offset(0, 5));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await tester.pumpAndSettle();
      expect(nav.userGestureInProgress, isFalse);
      if (turned) await tester.binding.setSurfaceSize(const Size(400, 800));
      await tester.pumpAndSettle();
      if (!turned) {
        expect(find.byType(NowPlaying), findsNothing);
        await tester.tap(find.text(p.nowPlaying!.title));
        await tester.pumpAndSettle();
      }
      expect(find.byType(NowPlaying), findsOneWidget);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.byType(NowPlaying), findsNothing);
    }, variant: phones);
  }

  testWidgets('the artwork stays square while the player opens', (
    tester,
  ) async {
    await openPlayer(tester, const Size(390, 844), 1, Brightness.dark);
    await tester.tap(close);
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      final flying = find.descendant(
        of: find.byType(Overlay).first,
        matching: find.byWidgetPredicate(
          (w) =>
              w is Artwork &&
              w.cacheWidth == ArtHero.smallDecode &&
              // The mini player has its own, with a note while there is none.
              w.placeholder == Icons.album_rounded &&
              w.radius == 0,
        ),
      );
      final size = tester.getSize(flying);
      expect(size.width, closeTo(size.height, .5));
      expect(size.width, inExclusiveRange(63, 334));
    }
    await tester.pumpAndSettle();
  }, variant: phones);

  testWidgets('the queue shows every song, and Clear can be undone', (
    tester,
  ) async {
    final p = await openPlayer(
      tester,
      const Size(390, 844),
      1,
      Brightness.dark,
    );
    final songs = [
      for (var i = 1; i <= 60; i++)
        Track(
          id: i,
          path: '/q/$i.mp3',
          title: 'Song $i',
          artist: 'Artist',
          album: 'Album',
          duration: 200,
          format: 'mp3',
        ),
    ];
    await tester.runAsync(() async {
      await p.playTrack(songs.first, context: songs);
      await p.settled;
    });
    await tester.pumpAndSettle();
    await tester.tap(queue);
    await tester.pumpAndSettle();
    expect(find.textContaining('59 songs · 3 h 17 min'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Song 60'),
      600,
      scrollable: find
          .descendant(
            of: find.byType(ReorderableListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );

    await tester.runAsync(() async {
      await tester.tap(find.text('Clear'));
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(find.byType(QueueSheet), findsOneWidget);
    expect(p.playing, isTrue);
    expect(p.queue.length, 1);
    expect(find.text('Clear'), findsNothing);
    await tester.runAsync(() async {
      await tester.tap(find.text('Undo').hitTestable());
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(p.queue.length, 60);
    expect(find.text('Undo'), findsNothing);

    QueueSheet.undoFor = const Duration(milliseconds: 20);
    addTearDown(() => QueueSheet.undoFor = const Duration(seconds: 8));
    await tester.runAsync(() async {
      await tester.tap(find.text('Clear'));
      await p.settled;
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
    expect(p.queue.length, 1);
  }, variant: phones);

  testWidgets('the page follows the finger down, and back up', (tester) async {
    await openPlayer(tester, const Size(400, 800), 1, Brightness.dark);
    final g = await tester.startGesture(tester.getCenter(art));
    await g.moveBy(const Offset(0, 40));
    await tester.pump();
    final from = pageTop(tester);
    await g.moveBy(const Offset(0, 80));
    await tester.pump();
    expect(pageTop(tester) - from, closeTo(80, .1));
    // Not far enough, and let go slowly: it goes back up.
    await tester.pump(const Duration(milliseconds: 300));
    await g.up();
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsOneWidget);
    expect(pageTop(tester), 0);

    // The handle takes it down too, and a tap on it closes.
    await tester.drag(close, const Offset(0, 420));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
  }, variant: phones);

  testWidgets('the mini player gives a little, then opens', (tester) async {
    await openPlayer(tester, const Size(400, 800), 1, Brightness.dark);
    await tester.tap(close);
    await tester.pumpAndSettle();
    final mini = find.text('Hyperballad');
    final y = tester.getTopLeft(mini).dy;
    var g = await tester.startGesture(tester.getCenter(mini));
    await g.moveBy(const Offset(0, -20));
    await g.moveBy(const Offset(0, -16));
    await tester.pump();
    expect(tester.getTopLeft(mini).dy, lessThan(y - 4));
    await tester.pump(const Duration(milliseconds: 400));
    await g.up();
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
    expect(tester.getTopLeft(mini).dy, y);

    g = await tester.startGesture(tester.getCenter(mini));
    await g.moveBy(const Offset(0, -20));
    await g.moveBy(const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsOneWidget);
    await g.up();
    await tester.tap(close);
    await tester.pumpAndSettle();
    await tester.fling(mini, const Offset(0, -44), 1200);
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
  }, variant: phones);

  testWidgets('the mini player: a swipe does nothing, and screen readers '
      'can still change the song', (tester) async {
    final p = await openPlayer(
      tester,
      const Size(400, 800),
      1,
      Brightness.dark,
    );
    await tester.tap(close);
    await tester.pumpAndSettle();
    final mini = find.text('Hyperballad');
    final x = tester.getTopLeft(mini).dx;
    final g = await tester.startGesture(tester.getCenter(mini));
    await g.moveBy(const Offset(-20, 0));
    await g.moveBy(const Offset(-150, 0));
    await tester.pump();
    expect(tester.getTopLeft(mini).dx, x);
    await g.up();
    await tester.pumpAndSettle();
    expect(p.queue.currentIndex, 0);
    expect(find.byType(NowPlaying), findsNothing);

    // The cover fills the left end, and the progress is the pill's outline.
    final pill = tester.getRect(
      find
          .descendant(
            of: find.byType(GlassSurface),
            matching: find.byType(ClipRRect),
          )
          .first,
    );
    final cover = tester.getRect(
      find.descendant(of: find.byType(MiniPlayer), matching: art),
    );
    expect(cover.topLeft, pill.topLeft);
    expect(cover.bottom, pill.bottom);
    expect(cover.width, cover.height);
    expect(tester.getRect(find.byType(OutlineProgress)), pill);

    final node = tester.getSemantics(
      find.bySemanticsLabel(RegExp('^Hyperballad, ')),
    );
    expect([
      for (final id in node.getSemanticsData().customSemanticsActionIds!)
        CustomSemanticsAction.getAction(id)?.label,
    ], contains('Previous song'));
  }, variant: phones);

  testWidgets('swiping the cover changes the song; a short pull does not', (
    tester,
  ) async {
    final p = await openPlayer(
      tester,
      const Size(400, 800),
      1,
      Brightness.dark,
    );
    await tester.drag(art, const Offset(-60, 0));
    await tester.pumpAndSettle();
    expect(p.queue.currentIndex, 0);
    await tester.runAsync(() async {
      final g = await tester.startGesture(tester.getCenter(art));
      for (var i = 0; i < 8; i++) {
        await g.moveBy(const Offset(-30, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(p.queue.currentIndex, 1);
    expect(find.text('Second track'), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
  }, variant: phones);

  testWidgets('the seek bar thickens and says the time under a finger', (
    tester,
  ) async {
    final p = await openPlayer(
      tester,
      const Size(400, 800),
      1,
      Brightness.dark,
    );
    final bar = find.byType(Slider);
    double thick() => SliderTheme.of(tester.element(bar)).trackHeight!;
    expect(thick(), 4);
    final before = p.position.value;
    late TestGesture g;
    await tester.runAsync(() async {
      g = await tester.startGesture(tester.getCenter(bar));
      await g.moveBy(const Offset(40, 0));
    });
    await tester.pumpAndSettle();
    expect(thick(), 8);
    final slider = tester.widget<Slider>(bar);
    expect(slider.label, fmtTime(p.duration * slider.value));
    expect(slider.value, greaterThan(.5));
    expect(p.position.value, before);
    await tester.runAsync(() async {
      await g.up();
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(thick(), 4);
    expect(p.position.value, greaterThan(p.duration ~/ 2));
    await tester.tap(close);
    await tester.pumpAndSettle();
  });

  testWidgets('⋮ has the whole title', (tester) async {
    await openPlayer(tester, const Size(400, 800), 1, Brightness.dark);
    await tester.tap(find.byTooltip('More about this song'));
    await tester.pumpAndSettle();
    expect(find.text('Hyperballad'), findsNWidgets(2));
    Navigator.of(tester.element(find.text('Hyperballad').last)).pop();
    await tester.pumpAndSettle();
    await tester.tap(close);
    await tester.pumpAndSettle();
  }, variant: phones);
}
