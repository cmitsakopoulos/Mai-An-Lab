import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/autoplay.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/song_routes.dart';
import 'package:mai_an_lab/player/ui/cover_flight.dart';
import 'package:mai_an_lab/player/ui/queue_road.dart';
import 'package:mai_an_lab/player/ui/queue_sheet.dart';
import 'package:mai_an_lab/stations/alternatives.dart';
import 'package:mai_an_lab/stations/station.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

Track _song(int i) => Track(
  id: i,
  path: '/q/$i.mp3',
  title: 'Song $i',
  artist: 'Artist $i',
  album: 'Album',
  duration: 200,
  format: 'mp3',
);

/// A station that has nothing more to offer and notes what it is told.
class _Station implements StationHandle {
  final rejected = <String>{};
  @override
  String? get flavour => 'Rock';
  @override
  List<String> take(int n) => const [];
  @override
  void exclude(Iterable<String> paths) {}
  @override
  void accept(String path) {}
  @override
  void reject(Iterable<String> paths) => rejected.addAll(paths);
  @override
  void forgive(Iterable<String> paths) => rejected.removeAll(paths);
}

class _Library extends ChangeNotifier implements AutoPlayLibrary {
  _Library([this.ways = const []]);
  final List<Alternative> ways;
  @override
  bool get stationsAvailable => true;
  @override
  Future<bool> hasCurrentFeatures(String path) async => true;
  @override
  Future<List<Alternative>> alternatives(
    String seed, {
    required Set<String> avoid,
  }) async => ways;
  @override
  Future<List<String>> recentPaths(int limit) async => const [];
  @override
  Future<Map<String, Track>> tracksBrief(List<String> paths) async => {
    for (final p in paths) p: _song(int.parse(p.split(RegExp('[/.]'))[2])),
  };
  @override
  Future<StationHandle?> openStation(
    String seed, {
    required Set<String> avoid,
    required bool focused,
    required int maxPerArtist,
    required int maxPerAlbum,
    required int window,
  }) async => _Station();
}

void main() {
  late PlayerController p;
  late AutoPlay ap;

  /// Song 0 plays; [picks] are the listener's own and [found] Auto-Play's.
  Future<void> open(
    WidgetTester tester, {
    int picks = 3,
    int found = 0,
    int context = 0,
    double scale = 1,
    List<Alternative> ways = const [],
    Size size = const Size(400, 860),
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('queue_sheet');
    await tester.runAsync(() async {
      p = PlayerController(
        backend: FakeBackend(),
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      p.setQueueEntries([
        for (var i = 0; i <= context; i++) QueueEntry.fromTrack(_song(i)),
        for (var i = 1; i <= picks; i++)
          QueueEntry.fromTrack(_song(i)).asQueued(),
        for (var i = 1; i <= found; i++)
          QueueEntry({
            ...QueueEntry.fromTrack(_song(100 + i)).data,
            kAutoplay: true,
          }),
      ]);
      await p.settled;
      ap = p.autoplay = AutoPlay(player: p, library: _Library(ways));
      if (found > 0) {
        ap
          ..enabled = true
          ..anchor = '/q/0.mp3'
          ..station = _Station();
      }
    });
    addTearDown(() async {
      p.dispose();
      dir.deleteSync(recursive: true);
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
        home: Scaffold(body: QueueSheet(player: p)),
      ),
    );
    await tester.pumpAndSettle();
  }

  List<String> titles() => [for (final r in p.queue.entries) r.title];

  Future<void> act(WidgetTester tester, Future<void> Function() what) async {
    await tester.runAsync(() async {
      await what();
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await p.settled;
    });
    await tester.pump();
  }

  Future<void> swipeAway(WidgetTester tester, String title) => act(
    tester,
    () => tester.fling(find.text(title), const Offset(-260, 0), 1500),
  );

  /// Holds [title] and drags it [rows] rows down.
  Future<void> move(WidgetTester tester, String title, double rows) async {
    // Outside [act]: the hold is timed by the test's clock.
    final g = await tester.startGesture(
      tester.getCenter(find.text(title)) + const Offset(0, 6),
    );
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(Offset(0, rows * 58 / 10));
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pump(const Duration(milliseconds: 300));
    await act(tester, g.up);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(p.flush);
  }

  Future<void> road(WidgetTester tester) async {
    SongRoutes.settle = Duration.zero;
    addTearDown(() => SongRoutes.settle = const Duration(milliseconds: 700));
    await act(tester, () async {
      await tester.tap(find.text('Roadmap'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
  }

  final ways = [
    (label: 'Jazz', paths: [for (var i = 200; i < 205; i++) '/q/$i.mp3']),
    (label: 'Calmer', paths: [for (var i = 300; i < 305; i++) '/q/$i.mp3']),
  ];

  /// Taps without letting any time pass on the screen.
  Future<void> tapNow(WidgetTester tester, Finder what) async {
    await tester.runAsync(() async {
      await tester.tap(what);
      await p.settled;
    });
    await tester.pump();
  }

  Finder jazz() => find.bySemanticsLabel(RegExp('^Another way: Jazz'));
  Finder calmer() => find.bySemanticsLabel(RegExp('^Another way: Calmer'));
  Finder home() => find.bySemanticsLabel('Back to my queue');
  final take = find.text('Take this route');
  Offset stop(WidgetTester tester, String title) =>
      tester.getCenter(find.bySemanticsLabel(RegExp('^(Next: )?$title by')));

  testWidgets('the road: look, cancel, take, and back', (tester) async {
    await open(tester, ways: ways);
    final before = p.queue.entries.toList();
    await road(tester);
    expect(find.text('Song 1'), findsWidgets);
    await act(tester, () => tester.tap(jazz()));
    expect(find.text('Song 200'), findsWidgets);
    await act(tester, () => tester.tap(find.text('Cancel')));
    expect(find.text('Take this route'), findsNothing);
    expect(p.queue.entries, before);

    await act(tester, () => tester.tap(jazz()));
    await act(tester, () => tester.tap(find.text('Take this route')));
    expect(titles().take(3), ['Song 0', 'Song 200', 'Song 201']);
    expect(find.text('Jazz after this song. Auto-Play is on.'), findsOneWidget);
    await act(
      tester,
      () => tester.tap(find.bySemanticsLabel('Back to my queue')),
    );
    expect(p.queue.entries, before);
    expect(ap.enabled, isFalse);
    expect(find.bySemanticsLabel('Back to my queue'), findsNothing);
    expect(jazz(), findsNothing);

    // The route is still there, one tap away, and so is what it turns into.
    await act(tester, () => tester.tap(find.bySemanticsLabel('Back to Jazz')));
    expect(titles().take(3), ['Song 0', 'Song 200', 'Song 201']);
    expect(find.byKey(const ValueKey('on route')), findsOneWidget);
    expect(find.bySemanticsLabel('Back to my queue'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('the road turns with a turn: nothing jumps, and it can be '
      'turned round halfway', (tester) async {
    await open(tester, ways: ways);
    await tester.runAsync(() async {
      p.prefs.set(SongRoutes.hintPref, true);
      await p.prefs.flush();
    });
    await road(tester);
    final ahead = stop(tester, 'Song 1');
    await act(tester, () => tester.tap(jazz()));
    final sign = tester.getCenter(jazz());
    await tapNow(tester, take);
    // True at once; drawn where it was.
    expect(titles().take(2), ['Song 0', 'Song 200']);
    expect((stop(tester, 'Song 200') - sign).distance, lessThan(1));
    expect((tester.getCenter(home()) - ahead).distance, lessThan(1));

    // Halfway, home again: all of it turns round where it is.
    await tester.pump(const Duration(milliseconds: 200));
    final to = stop(tester, 'Song 200'), aside = tester.getCenter(home());
    expect(to.dx, inExclusiveRange(sign.dx, ahead.dx));
    expect(aside.dx, greaterThan(ahead.dx));
    await tapNow(tester, home());
    expect(titles().take(2), ['Song 0', 'Song 1']);
    final left = find.bySemanticsLabel('Back to Jazz');
    expect((stop(tester, 'Song 1') - aside).distance, lessThan(1));
    expect((tester.getCenter(left) - to).distance, lessThan(1));

    await tester.pumpAndSettle();
    expect((stop(tester, 'Song 1') - ahead).distance, lessThan(1));
    expect((tester.getCenter(left) - sign).distance, lessThan(1));
    expect(tester.binding.transientCallbackCount, 0, reason: 'at rest');
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a message opening under the road does not lift the turn', (
    tester,
  ) async {
    await open(tester, ways: ways);
    await tester.runAsync(() async {
      p.prefs.set(SongRoutes.hintPref, true);
      await p.prefs.flush();
    });
    await road(tester);
    await act(tester, () => tester.tap(jazz()));
    final fork = tester.getCenter(calmer()).dy;
    // It turns Auto-Play on, which is said.
    await tapNow(tester, take);
    expect(find.textContaining('Auto-Play is on.'), findsOneWidget);
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.getCenter(home()).dy, closeTo(fork, 9), reason: '$i');
      expect(stop(tester, 'Song 200').dy, closeTo(fork, 9), reason: '$i');
    }
    await tester.pumpAndSettle();
    await close(tester);
  });

  testWidgets('Next while the road turns lands on the route', (tester) async {
    await open(tester, ways: ways);
    await road(tester);
    await act(tester, () => tester.tap(calmer()));
    await tapNow(tester, take);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.runAsync(() async {
      p.next();
      await p.settled;
    });
    await tester.pump();
    expect(p.queue.current?.title, 'Song 300');
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Next: Song 301 by Artist 301'), findsOne);
    expect(find.byKey(const ValueKey('on route')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('without animations a turn is there at once', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await open(tester, ways: ways);
    await tester.runAsync(() async {
      p.prefs.set(SongRoutes.hintPref, true);
      await p.prefs.flush();
    });
    await road(tester);
    final ahead = stop(tester, 'Song 1');
    await act(tester, () => tester.tap(jazz()));
    final sign = tester.getCenter(jazz());
    await tapNow(tester, take);
    expect((stop(tester, 'Song 200') - ahead).distance, lessThan(1));
    expect(
      tester.getCenter(home()).dx - ahead.dx,
      closeTo(ahead.dx - sign.dx, 1),
    );
    await close(tester);
  });

  testWidgets('a turn taken on a computer turns this road too', (tester) async {
    await open(tester, ways: ways);
    await road(tester);
    // Even while the other way is being looked at.
    await act(tester, () => tester.tap(calmer()));
    await tester.runAsync(() async {
      SongRoutes.goOn(
        p,
        SongRoute(
          label: 'Jazz',
          songs: [
            for (var i = 200; i < 205; i++) QueueEntry.fromTrack(_song(i)),
          ],
        ),
      );
      await p.settled;
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(take, findsNothing);
    expect(jazz(), findsNothing);
    expect(calmer(), findsOneWidget);
    expect(home(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  for (final (size, scale) in [
    (const Size(300, 640), 1.0),
    (const Size(390, 760), 1.6),
    (const Size(360, 700), 1.3),
  ]) {
    testWidgets('turning fits $size at $scale×', (tester) async {
      await open(tester, ways: ways, size: size, scale: scale);
      await road(tester);
      for (final way in [
        calmer(),
        home(),
        find.bySemanticsLabel('Back to Calmer'),
        jazz(),
      ]) {
        await act(tester, () => tester.tap(way));
        if (take.evaluate().isNotEmpty) await tapNow(tester, take);
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 45));
          expect(tester.takeException(), isNull);
        }
        await tester.pumpAndSettle();
      }
      expect(find.bySemanticsLabel('Back to Calmer'), findsOneWidget);
      expect(home(), findsOneWidget);
      await close(tester);
    });
  }

  /// Where the cover of [title] is painted, which on its way is not where it
  /// is laid out.
  Rect painted(WidgetTester tester, String title) {
    final cover = find
        .byWidgetPredicate((w) => w is FlyingCover && w.row.title == title)
        .first;
    Matrix4? way;
    expect(
      cover,
      paints..everything((method, arguments) {
        if (method == #transform && way == null) {
          way = Matrix4.fromFloat64List(arguments.first as Float64List);
        }
        return true;
      }),
    );
    final rest = tester.getRect(cover);
    return way == null
        ? rest
        : MatrixUtils.transformRect(
            way!,
            Offset.zero & rest.size,
          ).shift(rest.topLeft);
  }

  testWidgets('the covers go from their rows to their stops and back', (
    tester,
  ) async {
    Matcher near(Rect r) => isA<Rect>()
        .having((x) => (x.center - r.center).distance, 'off', lessThan(2))
        .having((x) => x.width, 'width', closeTo(r.width, 2));
    await open(tester, picks: 6);
    Future<void> look(String view) => tester.runAsync(() async {
      await tester.tap(find.text(view));
      await p.prefs.flush();
    });
    final row = painted(tester, 'Song 1');
    await look('Roadmap');
    await tester.pump();
    expect(painted(tester, 'Song 1'), near(row), reason: 'still in its row');
    await tester.pump(const Duration(milliseconds: 150));
    final between = painted(tester, 'Song 1');
    await tester.pumpAndSettle();
    final stop = painted(tester, 'Song 1');
    expect((stop.center - row.center).distance, greaterThan(100));
    expect(between.center.dx, inExclusiveRange(row.center.dx, stop.center.dx));
    expect(tester.hasRunningAnimations, isFalse);

    await look('List');
    await tester.pump();
    expect(painted(tester, 'Song 1'), near(stop), reason: 'still at its stop');
    // Changing one's mind halfway is fine too.
    await tester.pump(const Duration(milliseconds: 200));
    final halfway = painted(tester, 'Song 1');
    await look('Roadmap');
    await tester.pump();
    expect(painted(tester, 'Song 1'), near(halfway), reason: 'turns round');
    await tester.pump(const Duration(milliseconds: 100));
    await look('List');
    await tester.pumpAndSettle();
    expect(painted(tester, 'Song 1'), row);
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('without animations the covers are there at once', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await open(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text('Roadmap'));
      await p.prefs.flush();
    });
    await tester.pump();
    final first = painted(tester, 'Song 1');
    await tester.pumpAndSettle();
    expect(painted(tester, 'Song 1'), first);
    await close(tester);
  });

  testWidgets('it opens on the side last used', (tester) async {
    await open(tester);
    expect(find.byType(QueueRoad), findsNothing);
    await road(tester);
    await tester.runAsync(p.prefs.flush);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(body: QueueSheet(player: p)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QueueRoad), findsOneWidget);
    await close(tester);
  });

  testWidgets('the list leads back from a route too', (tester) async {
    await open(tester, ways: ways);
    final before = p.queue.entries.toList();
    await act(
      tester,
      () async => ap.takeRoute([
        for (var i = 200; i < 205; i++) QueueEntry.fromTrack(_song(i)),
      ]),
    );
    await tester.scrollUntilVisible(find.text('Back to my queue'), 100);
    await act(tester, () => tester.tap(find.text('Back to my queue')));
    expect(p.queue.entries, before);
    await close(tester);
  });

  testWidgets('the road read aloud: next, the other ways, then the rest', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await open(tester, ways: ways);
    await road(tester);
    final read = [
      for (final n in tester.semantics.simulatedAccessibilityTraversal())
        n.label,
    ];
    final order = [
      for (final what in [
        'Next: Song 1',
        'Another way: Jazz',
        'Another way: Calmer',
        'Song 2 by',
        'Song 3 by',
      ])
        read.indexWhere((l) => l.startsWith(what)),
    ];
    expect(order, isNot(contains(-1)), reason: '$read');
    expect(order, [...order]..sort(), reason: '$read');
    handle.dispose();
    await close(tester);
  });

  testWidgets('nothing playing: the road says so', (tester) async {
    await open(tester);
    await act(tester, () async => p.clearQueue());
    await road(tester);
    expect(find.textContaining('Play something'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('swiped songs come back together, in their places', (
    tester,
  ) async {
    await open(tester, picks: 5);
    final before = titles();
    await swipeAway(tester, 'Song 2');
    expect(find.text('Removed “Song 2”'), findsOneWidget);
    await swipeAway(tester, 'Song 3');
    expect(find.text('Removed 2 songs'), findsOneWidget);
    expect(titles(), ['Song 0', 'Song 1', 'Song 4', 'Song 5']);
    await act(tester, () => tester.tap(find.text('Undo')));
    expect(titles(), before);
    expect(find.text('Undo'), findsNothing);
    expect(p.queue.current?.title, 'Song 0');
    await close(tester);
  });

  testWidgets('Undo also takes back the "not this" to Auto-Play', (
    tester,
  ) async {
    await open(tester, picks: 1, found: 4);
    expect(find.textContaining('from Song 0 — Artist 0'), findsOneWidget);
    expect(find.textContaining('1 song · 3 min'), findsOneWidget);
    await swipeAway(tester, 'Song 102');
    final station = ap.station! as _Station;
    expect(ap.removed, {'/q/102.mp3'});
    expect(station.rejected, {'/q/102.mp3'});
    await act(tester, () => tester.tap(find.text('Undo')));
    expect(ap.removed, isEmpty);
    expect(station.rejected, isEmpty);
    expect(titles()[3], 'Song 102');
    await close(tester);
  });

  testWidgets('a pick stays before Auto-Play; a found song moved up becomes a '
      'pick', (tester) async {
    await open(tester, picks: 2, found: 3);
    await move(tester, 'Song 1', 4);
    expect(titles(), [
      'Song 0',
      'Song 2',
      'Song 1',
      'Song 101',
      'Song 102',
      'Song 103',
    ]);
    await move(tester, 'Song 102', -4);
    expect(titles().take(3), contains('Song 102'));
    final moved = p.queue.entries.firstWhere((r) => r.title == 'Song 102');
    expect(moved.queued, isTrue);
    expect(moved.autoplay, isFalse);
    await close(tester);
  });

  testWidgets('holding a song offers the same without gestures', (
    tester,
  ) async {
    await open(tester, picks: 4);
    await tester.longPress(find.text('Song 3'));
    await tester.pumpAndSettle();
    await act(tester, () => tester.tap(find.text('Play next')));
    expect(titles(), ['Song 0', 'Song 3', 'Song 1', 'Song 2', 'Song 4']);
    await tester.longPress(find.text('Song 1'));
    await tester.pumpAndSettle();
    await act(tester, () => tester.tap(find.text('Remove from queue')));
    expect(titles(), ['Song 0', 'Song 3', 'Song 2', 'Song 4']);
    // The playing song can go too; the next one takes over.
    await tester.longPress(find.text('Song 0'));
    await tester.pumpAndSettle();
    expect(find.text('Play now'), findsNothing);
    await act(tester, () => tester.tap(find.text('Remove from queue')));
    expect(p.queue.current?.title, 'Song 3');
    await close(tester);
  });

  testWidgets('a held song that was moved shows no menu, even back where it '
      'was; let go in place, it does', (tester) async {
    await open(tester, picks: 4);
    final before = titles();
    await move(tester, 'Song 1', 2);
    await tester.pumpAndSettle();
    expect(titles(), isNot(before));
    expect(find.text('Remove from queue'), findsNothing);

    final now = titles();
    final g = await tester.startGesture(tester.getCenter(find.text('Song 3')));
    await tester.pump(const Duration(milliseconds: 600));
    await g.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 300));
    await g.moveBy(const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 300));
    await g.up();
    await tester.pumpAndSettle();
    expect(titles(), now);
    expect(find.text('Remove from queue'), findsNothing);

    final still = await tester.startGesture(
      tester.getCenter(find.text('Song 3')),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await still.moveBy(const Offset(2, 5));
    await still.up();
    await tester.pumpAndSettle();
    expect(titles(), now);
    expect(find.text('Remove from queue'), findsOneWidget);
    await close(tester);
  });

  testWidgets('shuffled, a held song still shows its menu', (tester) async {
    await open(tester, picks: 4);
    await act(tester, () async => p.setShuffleOrder(true));
    await tester.longPress(
      find.textContaining(RegExp(r'^Song \d+$')).hitTestable().last,
    );
    await tester.pumpAndSettle();
    expect(find.text('Remove from queue'), findsOneWidget);
    expect(find.text('Play next'), findsNothing);
    await close(tester);
  });

  testWidgets('screen readers can remove a song', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester);
    final node = tester.getSemantics(find.text('Song 2'));
    final id = CustomSemanticsAction.getIdentifier(
      const CustomSemanticsAction(label: 'Remove from queue'),
    );
    expect(node.getSemanticsData().customSemanticsActionIds, contains(id));
    await act(tester, () async {
      tester.binding.performSemanticsAction(
        SemanticsActionEvent(
          type: SemanticsAction.customAction,
          viewId: tester.view.viewId,
          nodeId: node.id,
          arguments: id,
        ),
      );
    });
    expect(titles(), isNot(contains('Song 2')));
    await close(tester);
    handle.dispose();
  });

  testWidgets('what the player says is shown here, not behind the sheet', (
    tester,
  ) async {
    await open(tester);
    await act(tester, () async => p.say('Something happened.'));
    expect(find.text('Something happened.').hitTestable(), findsOneWidget);
    await close(tester);
  });

  testWidgets('10,000 songs: only the rows on screen exist', (tester) async {
    await open(tester, picks: 0, context: 10000);
    int rows() => find.byType(Dismissible).evaluate().length;
    expect(rows(), lessThan(25));
    expect(find.textContaining('10000 songs'), findsOneWidget);
    final clock = Stopwatch()..start();
    for (var i = 0; i < 10; i++) {
      await tester.fling(
        find.byType(ReorderableListView),
        const Offset(0, -400),
        8000,
      );
      await tester.pumpAndSettle();
    }
    expect(rows(), lessThan(25));
    // Far below this on any computer; it catches building the whole queue.
    expect(clock.elapsed, lessThan(const Duration(seconds: 8)));
    await swipeAway(
      tester,
      (find.textContaining('Song ').hitTestable().evaluate().elementAt(3).widget
              as Text)
          .data!,
    );
    expect(p.queue.length, 10000);
    await close(tester);
  });
}
