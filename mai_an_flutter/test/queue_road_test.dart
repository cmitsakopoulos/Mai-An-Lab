import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/song_cover.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/song_routes.dart';
import 'package:mai_an_lab/player/ui/player_transport.dart';
import 'package:mai_an_lab/player/ui/queue_road.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

QueueEntry _row(int i, {double seconds = 200}) => QueueEntry.fromTrack(
  Track(
    id: i,
    path: '/q/$i.mp3',
    title: 'Song $i',
    artist: 'Artist $i',
    album: 'Album',
    duration: seconds,
    format: 'mp3',
  ),
);

void main() {
  late PlayerController p;
  late FakeBackend backend;
  late SongRoutes routes;
  late List<String> tapped;
  late List<int> turned;

  final arrow = find.byKey(const ValueKey('road arrow'));

  Future<void> open(
    WidgetTester tester, {
    int songs = 5,
    int ways = 2,
    double scale = 1,
    Size size = const Size(400, 640),
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    SongCovers.reset();
    SongCovers.resolver = (_) async => null;
    final dir = Directory.systemTemp.createTempSync('queue_road');
    tapped = [];
    turned = [];
    await tester.runAsync(() async {
      p = PlayerController(
        backend: backend = FakeBackend(),
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      p.setQueueEntries([for (var i = 0; i < songs; i++) _row(i)]);
      await p.settled;
    });
    routes = SongRoutes()
      ..show([
        for (var w = 0; w < ways; w++)
          SongRoute(
            label: ['Jazz', 'Calmer'][w],
            songs: [for (var i = 0; i < 5; i++) _row(100 * (w + 1) + i)],
          ),
      ]);
    addTearDown(() {
      p.dispose();
      routes.dispose();
      dir.deleteSync(recursive: true);
      SongCovers.resolver = null;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Column(
            children: [
              RoadCard(player: p, routes: routes),
              Expanded(
                child: QueueRoad(
                  player: p,
                  routes: routes,
                  onSong: (row, {required first}) => tapped.add(row.title),
                  onTurn: turned.add,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(p.flush);
  }

  /// The song's time, as the player reports it.
  Future<void> at(WidgetTester tester, int seconds) async {
    backend
      ..position = Duration(seconds: seconds)
      ..emit();
    await tester.pump();
  }

  double arrowY(WidgetTester tester) => tester.getCenter(arrow).dy;

  Future<void> onward(WidgetTester tester, [int times = 1]) =>
      tester.runAsync(() async {
        for (var i = 0; i < times; i++) {
          p.next();
        }
        await p.settled;
      });

  testWidgets('the arrow is where the song is, and slides to a new place', (
    tester,
  ) async {
    await open(tester);
    final start = arrowY(tester);
    await at(tester, 50);
    await tester.pumpAndSettle();
    final quarter = start - arrowY(tester);
    expect(quarter, greaterThan(20));
    await at(tester, 100);
    await tester.pump(const Duration(milliseconds: 60));
    expect(start - arrowY(tester), inExclusiveRange(quarter, quarter * 2));
    await tester.pumpAndSettle();
    expect(start - arrowY(tester), closeTo(quarter * 2, .5));
    await close(tester);
  });

  testWidgets('the next song becomes the playing one, its stop the start', (
    tester,
  ) async {
    await open(tester);
    await at(tester, 180);
    await tester.pumpAndSettle();
    final start = arrowY(tester);
    expect(find.text('Song 1'), findsOneWidget, reason: 'on the card');
    await onward(tester);
    await tester.pump();
    // True at once, whatever is still moving.
    expect(find.text('Song 2'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 170));
    expect(arrowY(tester), lessThan(start), reason: 'up to the stop first');
    await tester.pumpAndSettle();
    expect(arrowY(tester), greaterThan(start), reason: 'then to the start');
    await close(tester);
  });

  testWidgets('Next twice in a row lands on the right song', (tester) async {
    await open(tester);
    await onward(tester);
    await tester.pump(const Duration(milliseconds: 120));
    await onward(tester);
    await tester.pumpAndSettle();
    expect(p.queue.current?.title, 'Song 2');
    // On the card: the song after it.
    expect(find.text('Song 3'), findsOneWidget);
    await tester.runAsync(() async {
      p.previous();
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(find.text('Song 2'), findsOneWidget);
    await close(tester);
  });

  testWidgets('dragging the arrow seeks on release, never past the end', (
    tester,
  ) async {
    await open(tester);
    await at(tester, 20);
    await tester.pumpAndSettle();
    final was = backend.position;
    final g = await tester.startGesture(tester.getCenter(arrow));
    for (var i = 0; i < 4; i++) {
      await g.moveBy(const Offset(0, -15));
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(backend.position, was, reason: 'not while it is held');
    expect(find.textContaining(RegExp(r'^\d:\d\d$')), findsOneWidget);
    // The song goes on meanwhile and doesn't pull the arrow away.
    final y = arrowY(tester);
    await at(tester, 21);
    await tester.pump(const Duration(milliseconds: 300));
    expect(arrowY(tester), y);
    for (var i = 0; i < 40; i++) {
      await g.moveBy(const Offset(0, -20));
    }
    await tester.runAsync(() async {
      await g.up();
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(backend.position, const Duration(milliseconds: 198500));
    expect(p.queue.current?.title, 'Song 0');
    await close(tester);
  });

  testWidgets('looking at a route changes nothing; a tap beside it drops it', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('Another way: Jazz')));
    await tester.pumpAndSettle();
    expect(routes.picked, 0);
    expect(find.text('Jazz · after this song'), findsOneWidget);
    expect(find.text('Song 101'), findsOneWidget, reason: 'its songs');
    expect(p.queue.length, 5);
    await tester.tap(find.bySemanticsLabel(RegExp('Another way: Calmer')));
    await tester.pumpAndSettle();
    expect(routes.picked, 1);
    await tester.tapAt(const Offset(30, 600));
    await tester.pumpAndSettle();
    expect(routes.picked, isNull);
    expect(find.text('Song 1'), findsOneWidget);
    expect(tapped, isEmpty);
    await tester.tap(find.bySemanticsLabel('Next: Song 1 by Artist 1'));
    expect(tapped, ['Song 1']);
    await close(tester);
  });

  testWidgets('look ahead by dragging, and Recentre', (tester) async {
    await open(tester, songs: 14);
    await tester.drag(find.byType(QueueRoad), const Offset(0, 420));
    await tester.pumpAndSettle();
    expect(find.text('Song 6').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Recentre'));
    await tester.pumpAndSettle();
    expect(find.text('Recentre'), findsNothing);
    expect(find.text('Song 0').hitTestable(), findsOneWidget);
    await close(tester);
  });

  testWidgets('repeat and the end of the queue', (tester) async {
    await open(tester, songs: 3, ways: 0);
    Future<void> repeat() => tester.runAsync(() async {
      p.cycleRepeat();
      await p.settled;
    });
    await repeat();
    await tester.pumpAndSettle();
    expect(find.text('This song again'), findsOneWidget);
    await repeat();
    await tester.pumpAndSettle();
    expect(RoadScene.of(PlayerTransport(p)).ahead.map((r) => r.title), [
      'Song 1',
      'Song 2',
      'Song 0',
    ]);
    await repeat();
    await onward(tester, 2);
    await tester.pumpAndSettle();
    expect(find.text('The road ends here'), findsOneWidget);
    await close(tester);
  });

  testWidgets('no animation runs between updates, playing or paused', (
    tester,
  ) async {
    await open(tester);
    await at(tester, 60);
    await tester.pumpAndSettle();
    expect(p.playing, isTrue);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.runAsync(() async {
      p.toggle();
      await p.settled;
    });
    await tester.pumpAndSettle();
    expect(p.playing, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await close(tester);
  });

  for (final (size, scale) in [
    (const Size(320, 480), 1.0),
    (const Size(360, 420), 1.3),
    (const Size(390, 760), 2.4),
    (const Size(320, 568), 3.1),
  ]) {
    testWidgets('fits $size at $scale×', (tester) async {
      await open(tester, size: size, scale: scale);
      routes.pick(1);
      await tester.pumpAndSettle();
      await close(tester);
    });
  }

  testWidgets('the arrow, the way ahead and the signs stand out with any '
      'accent', (tester) async {
    double against(Color a, Color b) {
      final x = a.computeLuminance() + .05, y = b.computeLuminance() + .05;
      return x > y ? x / y : y / x;
    }

    for (final light in [false, true]) {
      for (final accent in const [
        Color(0xFFFFD60A), // yellow
        Color(0xFFC0C0C0), // silver
        Color(0xFFD8C3A5), // sand
        Color(0xFF14213D), // nearly black
        Color(0xFFF5F5F5), // nearly white
      ]) {
        await tester.pumpWidget(
          Theme(
            data: Tokens.theme(
              brightness: light ? Brightness.light : Brightness.dark,
              accentColor: accent,
            ),
            child: Builder(
              builder: (context) {
                final c = RoadColors.of(context);
                final why = '$accent, ${light ? 'light' : 'dark'}';
                expect(
                  against(c.accent, c.ground),
                  greaterThan(3),
                  reason: why,
                );
                expect(
                  against(c.onAccent, c.accent),
                  greaterThan(3),
                  reason: why,
                );
                expect(against(c.text, c.badge), greaterThan(4.5), reason: why);
                expect(against(c.dim, c.ground), greaterThan(4.5), reason: why);
                return const SizedBox();
              },
            ),
          ),
        );
        expect(tester.takeException(), isNull);
      }
    }
  });
}
