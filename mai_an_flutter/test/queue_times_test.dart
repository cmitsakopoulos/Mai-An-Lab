import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/playback_backend.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/queue_sheet.dart';
import 'package:mai_an_lab/player/ui/queue_times.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

Track _song(int i, {double duration = 200}) => Track(
  id: i,
  path: '/q/$i.mp3',
  title: 'Song $i',
  artist: 'Artist $i',
  album: 'Album',
  duration: duration,
  format: 'mp3',
);

void main() {
  test('each song starts when the ones before it are over', () {
    expect(QueueTimes.starts([200, 60.5, 10]), [
      Duration.zero,
      const Duration(seconds: 200),
      const Duration(milliseconds: 260500),
    ]);
    expect(QueueTimes.starts([]), isEmpty);
  });

  test('no time is given where nobody can know it', () {
    // The song of unknown length still has a start; those after it don't.
    expect(QueueTimes.starts([200, 0, 100, 100]), [
      Duration.zero,
      const Duration(seconds: 200),
      null,
      null,
    ]);
    expect(QueueTimes.starts([200, 200], repeatsOne: true), [null, null]);
    // "21:40" tomorrow would read as today.
    expect(QueueTimes.starts([23 * 3600, 60, 60]), [
      Duration.zero,
      const Duration(hours: 23),
      null,
    ]);
  });

  late FakeBackend backend;
  late PlayerController p;
  late Directory dir;

  Future<void> start(WidgetTester tester, {bool playing = true}) async {
    dir = Directory.systemTemp.createTempSync('queue_times');
    backend = FakeBackend();
    await tester.runAsync(() async {
      p = PlayerController(
        backend: backend,
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      p.setQueueEntries([
        for (var i = 0; i < 4; i++) QueueEntry.fromTrack(_song(i)),
      ]);
      await p.settled;
      backend
        ..playing = playing
        ..processing = Processing.ready
        ..duration = const Duration(seconds: 200)
        ..position = const Duration(seconds: 50)
        ..emit();
      await p.settled;
    });
    addTearDown(() {
      p.dispose();
      dir.deleteSync(recursive: true);
    });
  }

  /// Something happened in the player.
  Future<void> event(WidgetTester tester, void Function() change) =>
      tester.runAsync(() async {
        change();
        backend.emit();
        await p.settled;
      });

  testWidgets('the end stands still while playing, moves with a seek', (
    tester,
  ) async {
    await start(tester);
    var now = DateTime(2026, 5, 1, 21, 30, 20);
    final times = QueueTimes(p, clock: () => now);
    addTearDown(times.dispose);
    expect(times.value, isNull, reason: 'nobody looks');
    times.active = true;
    final end = DateTime(2026, 5, 1, 21, 32, 50);
    expect(times.value, end);
    var told = 0;
    times.addListener(() => told++);

    // Ten seconds on, a hair off: no news. No timer runs either, or the
    // test would end with one pending.
    now = now.add(const Duration(seconds: 10));
    await event(tester, () => backend.position = const Duration(seconds: 61));
    expect((times.value, told), (end, 0));

    await event(tester, () => backend.position = const Duration(seconds: 161));
    expect(times.value, now.add(const Duration(seconds: 39)));
    expect(told, 1);
  });

  testWidgets('paused, the starts move on with each minute, if seen', (
    tester,
  ) async {
    await start(tester, playing: false);
    var now = DateTime(2026, 5, 1, 21, 30, 20);
    final times = QueueTimes(p, clock: () => now);
    times.active = true;
    expect(times.value, DateTime(2026, 5, 1, 21, 32, 50));
    now = DateTime(2026, 5, 1, 21, 31);
    await tester.pump(const Duration(seconds: 39));
    expect(times.value, DateTime(2026, 5, 1, 21, 32, 50));
    await tester.pump(const Duration(seconds: 2));
    expect(times.value, DateTime(2026, 5, 1, 21, 33, 30));
    // Out of sight: nothing is waiting, or the test would fail at the end.
    times.active = false;
    now = DateTime(2026, 5, 1, 21, 50);
    await tester.pump(const Duration(minutes: 5));
    expect(times.value, DateTime(2026, 5, 1, 21, 33, 30));
    times
      ..active = true
      ..dispose();
  });

  testWidgets('the rows show and say when their song starts', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 860);
    addTearDown(tester.view.reset);
    final handle = tester.ensureSemantics();
    await start(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(body: QueueSheet(player: p)),
      ),
    );
    await tester.pumpAndSettle();
    final shown = tester
        .widgetList<StartTime>(find.byType(StartTime))
        .map((w) => w.after.inSeconds);
    expect(shown, [0, 200, 400]);
    final context = tester.element(find.text('Song 1'));
    final about = [
      for (var s = 145; s <= 155; s += 5)
        TimeOfDay.fromDateTime(
          DateTime.now().add(Duration(seconds: s)),
        ).format(context),
    ];
    final text = tester.widget<Text>(
      find.descendant(
        of: find.byType(StartTime).first,
        matching: find.byType(Text),
      ),
    );
    expect(about, contains(text.data));
    expect(
      tester.getSemantics(find.text('Song 1')).label,
      contains('starts at ${text.data}'),
    );
    expect(tester.hasRunningAnimations, isFalse);

    // A song that repeats never gives way.
    await tester.runAsync(() async {
      while (p.repeat != Repeat.one) {
        p.cycleRepeat();
        await p.settled;
      }
      await p.prefs.flush();
    });
    await tester.pumpAndSettle();
    expect(find.byType(StartTime), findsNothing);
    await tester.pumpWidget(const SizedBox());
    handle.dispose();
  });

  testWidgets('a line joins the covers and ends at the last one', (
    tester,
  ) async {
    await start(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(body: QueueSheet(player: p)),
      ),
    );
    await tester.pumpAndSettle();
    Finder row(int i) => find.ancestor(
      of: find.text('Song $i'),
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && '${w.painter.runtimeType}' == '_Thread',
      ),
    );
    void line(int i, double Function(double height) to) => expect(
      row(i),
      paints..rect(
        rect: Rect.fromLTRB(41, 0, 43, to(tester.getSize(row(i)).height)),
      ),
    );
    line(1, (h) => h);
    line(2, (h) => h);
    line(3, (h) => h / 2);
    // One in the hand is off the line.
    final hand = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.drag_handle_rounded).at(1)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await hand.moveBy(const Offset(0, 20));
    await tester.pump(const Duration(milliseconds: 300));
    expect(row(2), findsNothing);
    expect(row(1), findsOneWidget);
    await hand.moveBy(const Offset(0, -20));
    await hand.up();
    await tester.pumpAndSettle();
    expect(row(2), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
