import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/playback_backend.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/player/ui/player_controls.dart';
import 'package:mai_an_lab/player/ui/queue_lever.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

const count = 30;

Future<PlayerController> open(WidgetTester tester, {int at = 5}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(400, 800);
  addTearDown(tester.view.reset);
  final dir = Directory.systemTemp.createTempSync('lever');
  late PlayerController p;
  final songs = [
    for (var i = 0; i < count; i++)
      Track(
        id: i + 1,
        path: '/m/$i.mp3',
        title: 'Song $i',
        artist: 'Artist $i',
        album: 'A',
        duration: 300,
        format: 'mp3',
      ),
  ];
  await tester.runAsync(() async {
    p = PlayerController(
      backend: FakeBackend(),
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
    );
    await p.init();
    await p.playTrack(songs[at], context: songs);
    await p.settled;
  });
  addTearDown(() async {
    await p.flush();
    p.dispose();
    dir.deleteSync(recursive: true);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: Tokens.theme(brightness: Brightness.dark),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: MiniPlayer(player: p),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return p;
}

final button = find.byType(LeverButton);

Future<void> letGo(
  WidgetTester tester,
  PlayerController p,
  TestGesture g,
) async {
  await tester.runAsync(() async {
    await g.up();
    await p.settled;
  });
  await tester.pumpAndSettle();
}

Future<TestGesture> hold(WidgetTester tester) async {
  final g = await tester.startGesture(tester.getCenter(button));
  await tester.pump(const Duration(milliseconds: 230));
  return g;
}

void _repeat(PlayerController p, Repeat to) {
  while (p.repeat != to) {
    p.cycleRepeat();
  }
}

void main() {
  testWidgets('a tap still pauses, a slow one too', (tester) async {
    final p = await open(tester);
    expect(find.byTooltip('Next'), findsNothing);
    expect(p.playing, isTrue);
    await tester.runAsync(() async {
      await tester.tap(button);
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(p.playing, isFalse);
    await letGo(tester, p, await hold(tester));
    expect(p.playing, isTrue);
    expect(p.queue.currentIndex, 5);
  });

  testWidgets('hold and push: one song each way, played on letting go', (
    tester,
  ) async {
    final p = await open(tester);
    var g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Song 6'), findsOneWidget);
    expect(find.text('1 ahead · Artist 6'), findsOneWidget);
    expect(p.queue.currentIndex, 5, reason: 'nothing plays before letting go');
    await letGo(tester, p, g);
    expect(p.queue.currentIndex, 6);
    expect(p.playing, isTrue);
    expect(find.text('Artist 6'), findsOneWidget);

    // Back goes to the song before, even well into this one.
    p.position.value = const Duration(seconds: 90);
    g = await hold(tester);
    await g.moveBy(const Offset(-30, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('1 back · Artist 5'), findsOneWidget);
    await letGo(tester, p, g);
    expect(p.queue.currentIndex, 5);
  });

  testWidgets('kept there it runs on, quicker, and stops at the end', (
    tester,
  ) async {
    final p = await open(tester);
    final g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    Future<int> after(int ms) async {
      for (var i = 0; i < ms; i += 10) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      final t = tester.widget<Text>(find.textContaining(' ahead · ')).data!;
      return int.parse(t.split(' ').first);
    }

    final one = await after(400), two = await after(1000);
    final three = await after(1000);
    expect(one, 1);
    expect(two, greaterThan(one + 1));
    expect(three - two, greaterThan(two - one));
    expect(await after(5000), count - 1 - 5);
    // Resting in the middle, then the other way.
    await g.moveBy(const Offset(-30, 0));
    expect(await after(1000), count - 1 - 5);
    await g.moveBy(const Offset(-30, 0));
    expect(await after(100), count - 2 - 5);
    await letGo(tester, p, g);
    expect(p.queue.currentIndex, count - 2);
  });

  testWidgets('a flick on the button works without waiting', (tester) async {
    final p = await open(tester);
    await tester.runAsync(() async {
      await tester.fling(button, const Offset(40, 0), 900);
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(p.queue.currentIndex, 6);
    expect(p.playing, isTrue);
  });

  testWidgets('back in place, or up and away, changes nothing', (tester) async {
    final p = await open(tester);
    var g = await hold(tester);
    expect(find.text('Slide to go through the queue'), findsOneWidget);
    await g.moveBy(const Offset(30, 0));
    await g.moveBy(const Offset(-30, 0));
    await g.moveBy(const Offset(-30, 0));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Song 5'), findsOneWidget);
    await letGo(tester, p, g);
    expect(p.queue.currentIndex, 5);
    expect(p.playing, isTrue);

    g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    await tester.pump(const Duration(milliseconds: 600));
    await g.moveBy(const Offset(0, -70));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Let go to stay on this song'), findsOneWidget);
    await letGo(tester, p, g);
    expect(p.queue.currentIndex, 5);
    expect(p.playing, isTrue);

    // A call or the system taking the finger away changes nothing either.
    g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    await g.cancel();
    await tester.pumpAndSettle();
    expect(p.queue.currentIndex, 5);
    expect(find.text('Artist 5'), findsOneWidget);
  });

  testWidgets('the song may end, or the queue change, while it is held', (
    tester,
  ) async {
    final p = await open(tester);
    var g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    await tester.runAsync(() async {
      p.queueNext(
        const Track(
          id: 99,
          path: '/m/new.mp3',
          title: 'New',
          artist: 'New',
          album: 'A',
          duration: 300,
          format: 'mp3',
        ),
      );
      await p.settled;
    });
    await tester.pump();
    expect(find.text('Song 6'), findsOneWidget);
    await letGo(tester, p, g);
    expect(p.nowPlaying!.title, 'Song 6', reason: 'the song on show plays');

    // The pill goes away under the finger: no timer is left behind.
    g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    await tester.pumpWidget(const SizedBox());
    await g.up();
  });

  testWidgets('shuffled, it follows the order the songs play in', (
    tester,
  ) async {
    final p = await open(tester);
    final order = [for (var i = count - 1; i >= 0; i--) i];
    p.queue.shuffle = true;
    (p.backend as FakeBackend)
      ..shuffleOn = true
      ..order = order
      ..emit();
    await tester.pump();
    final g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(p.shuffleIndices, order);
    expect(find.text('Song 4'), findsOneWidget);
    await letGo(tester, p, g);
    expect(p.queue.currentIndex, 4);
  });

  testWidgets('repeating the queue goes round; repeating a song lets go', (
    tester,
  ) async {
    final p = await open(tester, at: count - 1);
    await tester.runAsync(() async {
      _repeat(p, Repeat.all);
      await p.settled;
    });
    var g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(find.text('Song 0'), findsOneWidget);
    await letGo(tester, p, g);
    expect(p.queue.currentIndex, 0);
    await tester.runAsync(() async {
      _repeat(p, Repeat.one);
      await p.settled;
    });
    g = await hold(tester);
    await g.moveBy(const Offset(30, 0));
    await letGo(tester, p, g);
    expect(p.queue.currentIndex, 1);
  });

  testWidgets('Previous and Next show while touched; readers have both', (
    tester,
  ) async {
    await open(tester);
    double seen(IconData i) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byIcon(i),
            matching: find.descendant(
              of: button,
              matching: find.byType(AnimatedOpacity),
            ),
          ),
        )
        .opacity;
    expect(seen(Icons.skip_next_rounded), 0);
    final g = await hold(tester);
    expect(seen(Icons.skip_next_rounded), 1);
    expect(seen(Icons.skip_previous_rounded), 1);
    await g.cancel();
    await tester.pumpAndSettle();
    expect(seen(Icons.skip_next_rounded), 0);
    expect(find.byType(PlayPauseIcon), findsOneWidget);
    final node = tester.getSemantics(find.bySemanticsLabel(RegExp('^Song 5,')));
    expect([
      for (final id in node.getSemanticsData().customSemanticsActionIds!)
        CustomSemanticsAction.getAction(id)?.label,
    ], containsAll(['Previous song', 'Next song']));
  });
}
