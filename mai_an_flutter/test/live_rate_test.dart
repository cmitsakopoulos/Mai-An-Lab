import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show CopyChoice, SongCopy;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/playback_backend.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/live_rate.dart';
import 'package:mai_an_lab/player/ui/outline_progress.dart';
import 'package:mai_an_lab/player/ui/player_menus.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

void main() {
  late FakeBackend backend;
  late PlayerController p;
  late int asked;

  /// Songs /r/<n>/0.mp3 and /r/<n>/1.mp3 play at [rates], one per question.
  Future<void> start(WidgetTester tester, int n, List<int?> rates) async {
    final dir = Directory.systemTemp.createTempSync('live_rate');
    backend = FakeBackend();
    asked = 0;
    await tester.runAsync(() async {
      p = PlayerController(
        backend: backend,
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      p.setQueueEntries([
        for (var i = 0; i < 2; i++)
          QueueEntry.fromTrack(
            Track(
              id: i,
              path: '/r/$n/$i.mp3',
              title: 'Song $i',
              artist: 'Artist',
              album: 'Album',
              duration: 200,
              format: 'mp3',
            ),
          ),
      ]);
      await p.settled;
      backend
        ..playing = true
        ..processing = Processing.ready
        ..emit();
      await p.settled;
    });
    p.liveBitrate = () async => rates[asked++ % rates.length];
    addTearDown(() {
      p.dispose();
      dir.deleteSync(recursive: true);
    });
  }

  testWidgets('it names a bitrate that varies, and only while seen and '
      'playing', (tester) async {
    await start(tester, 1, [0, 874000, 912400]);
    final rate = LiveRate(p);
    await tester.pump(const Duration(seconds: 10));
    expect(asked, 0, reason: 'nobody looks');
    rate.active = true;
    await tester.pump();
    expect((asked, rate.value), (1, null));
    await tester.pump(LiveRate.every);
    expect(rate.value, isNull, reason: 'one number says nothing yet');
    await tester.pump(LiveRate.every);
    expect(rate.value, 912);

    // Paused, it stays and nobody asks.
    await tester.runAsync(() async {
      backend
        ..playing = false
        ..emit();
      await p.settled;
    });
    final before = asked;
    await tester.pump(const Duration(seconds: 20));
    expect((asked, rate.value), (before, 912));

    // Another song starts from nothing.
    await tester.runAsync(() async {
      backend.advance();
      await p.settled;
    });
    expect(p.currentPath, '/r/1/1.mp3');
    expect(rate.value, isNull);
    rate.dispose();
  });

  testWidgets('a constant bitrate, or a platform that cannot tell, shows '
      'nothing', (tester) async {
    await start(tester, 2, [320000, 319100, 321200]);
    var rate = LiveRate(p)..active = true;
    for (var i = 0; i < 6; i++) {
      await tester.pump(LiveRate.every);
    }
    expect(asked, greaterThan(4));
    expect(rate.value, isNull);
    rate.dispose();
    p.liveBitrate = () async => null;
    rate = LiveRate(p)..active = true;
    await tester.pump(LiveRate.every * 3);
    expect(rate.value, isNull);
    rate.dispose();
  });

  testWidgets('the quality pill shows it, and is hit from just above', (
    tester,
  ) async {
    await start(tester, 3, [874000, 912000]);
    var opened = 0;
    p.copyChoices = (_) async {
      opened++;
      return const [];
    };
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 100),
                QualityButton(player: p, accent: Colors.amber),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(RollingNumber), findsNothing);
    await tester.pump(LiveRate.every);
    await tester.pumpAndSettle();
    expect(tester.widget<RollingNumber>(find.byType(RollingNumber)).value, 912);
    expect(find.text(' kbps'), findsOneWidget);
    // Between two numbers nothing moves.
    expect(tester.hasRunningAnimations, isFalse);

    final before = opened;
    // The pill itself is lower than what takes the tap.
    final box = tester.getRect(find.byType(QualityButton));
    expect(tester.getRect(find.text(' kbps')).top - box.top, greaterThan(9));
    await tester.tapAt(box.topCenter + const Offset(0, 2));
    await tester.pumpAndSettle();
    expect(opened, greaterThan(before));
    // Its menu covers it: nobody asks until it is gone.
    final then = asked;
    await tester.pump(LiveRate.every * 3);
    expect(asked, then);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a quality not found at first is asked for again', (
    tester,
  ) async {
    await start(tester, 4, [0]);
    var tries = 0;
    p.copyChoices = (_) async {
      if (++tries == 1) return const []; // The library is still opening.
      if (tries == 2) throw StateError('busy');
      final mp3 = SongCopy.fromRow({
        'id': 1,
        'song_id': 1,
        'dev': 'phone',
        'device_name': 'Pixel',
        'path': '/r/4/0.mp3',
        'location': 'Music',
        'kind': 'phone',
        'loc_uid': 'loc',
        'codec': 'mp3',
        'bitrate': 320,
        'size': 1000,
      }, here: 'phone');
      return [CopyChoice(mp3, mp3.label, 'This phone', true, null)];
    };
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: QualityButton(player: p, accent: Colors.amber),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Quality'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Quality'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.text('MP3 320'), findsOneWidget);
    // Found: nobody asks any more.
    await tester.pump(const Duration(minutes: 2));
    expect(tries, 3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('digits that stay do not move', (tester) async {
    Widget number(int n) => MaterialApp(
      home: RollingNumber(n, style: const TextStyle(fontSize: 12)),
    );
    await tester.pumpWidget(number(874));
    await tester.pumpWidget(number(879));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('8'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('4'), findsOneWidget, reason: 'on its way out');
    expect(find.text('9'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('4'), findsNothing);
    await tester.pumpWidget(number(1002));
    await tester.pumpAndSettle();
    expect(find.text('0'), findsNWidgets(2));
  });

  testWidgets('the outline steps while playing and glides on a jump', (
    tester,
  ) async {
    Widget at(double v) => Center(
      child: SizedBox(
        width: 300,
        height: 64,
        child: OutlineProgress(value: v, color: Colors.amber, radius: 20),
      ),
    );
    final line = find.byType(CustomPaint);
    await tester.pumpWidget(at(0));
    expect(line, paintsNothing);
    await tester.pumpWidget(at(.01));
    expect(tester.hasRunningAnimations, isFalse);
    expect(
      line,
      paints
        ..path(color: Colors.amber)
        ..path(color: Colors.amber),
    );
    await tester.pumpWidget(at(.6));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });
}
