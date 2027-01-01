import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show CopyChoice, SongCopy;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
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
    final player = p;
    addTearDown(() {
      player.dispose();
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

  group('the number of another moment', () {
    const iPhone = TargetPlatformVariant({TargetPlatform.iOS});
    const android = TargetPlatformVariant({TargetPlatform.android});
    late Future<int?> Function() answer;

    /// Shows 912 for the first of two songs.
    Future<LiveRate> shown(WidgetTester tester, int n) async {
      await start(tester, n, [874000, 912000]);
      answer = p.liveBitrate!;
      p.liveBitrate = () => answer();
      final rate = LiveRate(p)..active = true;
      await tester.pump();
      await tester.pump(LiveRate.every);
      expect(rate.value, 912);
      return rate;
    }

    Future<void> seek(WidgetTester tester, Duration to) =>
        tester.runAsync(() async {
          p.seek(to);
          await p.settled;
        });

    testWidgets('goes at a seek, forth and back, and comes back with the '
        'next answer', (tester) async {
      final rate = await shown(tester, 10);
      answer = () async => 640000;
      final seen = <int?>[];
      rate.addListener(() => seen.add(rate.value));
      for (final to in const [90, 20]) {
        seen.clear();
        await seek(tester, Duration(seconds: to));
        await tester.pump(LiveRate.every);
        expect(seen, [null, 640], reason: 'to $to s');
      }
      // The clock's own second is no seek.
      seen.clear();
      p.position.value += const Duration(seconds: 1);
      expect(seen, isEmpty);
      rate.dispose();
    }, variant: iPhone);

    testWidgets('goes at a seek of under two seconds too: the player is '
        'asked at once', (tester) async {
      final rate = await shown(tester, 11);
      answer = () async => 0; // nothing heard yet from there
      await seek(tester, const Duration(seconds: 1));
      await tester.pump();
      expect(rate.value, isNull);
      rate.dispose();
    }, variant: iPhone);

    testWidgets('does not come back with an answer from before the seek', (
      tester,
    ) async {
      final rate = await shown(tester, 12);
      final late = Completer<int?>();
      answer = () => late.future;
      await tester.pump(LiveRate.every);
      p.position.value = const Duration(seconds: 90);
      expect(rate.value, isNull);
      late.complete(700000);
      await tester.pump();
      expect(rate.value, isNull);
      rate.dispose();
    }, variant: iPhone);

    testWidgets('goes when the player does not know', (tester) async {
      final rate = await shown(tester, 13);
      for (final unknown in const [0, null]) {
        answer = () async => unknown;
        await tester.pump(LiveRate.every);
        expect(rate.value, isNull, reason: '$unknown');
        answer = () async => 640000;
        await tester.pump(LiveRate.every);
        expect(rate.value, 640);
      }
      rate.dispose();
    }, variant: iPhone);

    testWidgets('goes with the song, also into one streamed for the first '
        'time, which has none', (tester) async {
      final rate = await shown(tester, 15);
      final late = Completer<int?>();
      answer = () => late.future;
      await tester.pump(LiveRate.every);
      answer = () async => 0;
      await tester.runAsync(() async {
        backend.advance();
        await p.settled;
      });
      expect(p.currentPath, '/r/15/1.mp3');
      expect(rate.value, isNull);
      late.complete(700000); // of the song before
      for (var i = 0; i < 4; i++) {
        await tester.pump(LiveRate.every);
        expect(rate.value, isNull);
      }
      rate.dispose();
    }, variant: iPhone);

    testWidgets('goes while a computer plays', (tester) async {
      await start(tester, 16, [874000, 912000]);
      final mac = ComputerRemote(p, link: () => null);
      p.computer = mac;
      final rate = LiveRate(p)..active = true;
      await tester.pump();
      await tester.pump(LiveRate.every);
      expect(rate.value, 912);
      mac
        ..on = 'Mac'
        ..notifyListeners();
      final before = asked;
      await tester.pump(LiveRate.every * 2);
      expect((asked, rate.value), (before, null));
      rate.dispose();
      p.computer = null;
      mac.dispose();
    }, variant: iPhone);

    testWidgets('stays when the player corrects its time a little, as it does '
        'while a song loads, and goes at a seek from outside', (tester) async {
      final rate = await shown(tester, 18);
      final seen = <int?>[];
      rate.addListener(() => seen.add(rate.value));
      Future<void> at(int ms) => tester.runAsync(() async {
        backend
          ..position = Duration(milliseconds: ms)
          ..emit();
        await p.settled;
      });
      await at(1000);
      for (final ms in const [1400, 1380, 1900, 1200, 2100]) {
        await at(ms);
        expect(p.position.value.inMilliseconds, ms);
      }
      expect(seen, isEmpty);
      for (final ms in const [90000, 20000]) {
        await at(ms);
        expect(rate.value, isNull, reason: 'to $ms ms');
        await tester.pump(LiveRate.every);
        expect(rate.value, isNotNull);
      }
      rate.dispose();
    }, variant: iPhone);

    /// Asks again as a timer of the test's own time would: one made while
    /// waiting for the player runs in real time.
    Future<void> askAgain(WidgetTester tester, LiveRate rate) async {
      rate.active = false;
      await tester.pump();
      rate.active = true;
      await tester.pump();
      await tester.pump(LiveRate.every);
    }

    /// [shown], heard up to 0:10.
    Future<LiveRate> shownAt10(WidgetTester tester, int n) async {
      final rate = await shown(tester, n);
      await tester.runAsync(() async {
        for (var ms = 0; ms <= 10000; ms += 1000) {
          backend
            ..position = Duration(milliseconds: ms)
            ..emit();
        }
        await p.settled;
      });
      expect((p.position.value.inSeconds, rate.value), (10, 912));
      return rate;
    }

    testWidgets('goes at a seek however short, and an answer from before it '
        'does not come', (tester) async {
      var n = 20;
      for (final by in const [-1, -500, -999, -1000, -1001, 1, 1999, 2000]) {
        final rate = await shownAt10(tester, n++);
        final late = Completer<int?>();
        answer = () => late.future;
        await tester.pump(LiveRate.every);
        answer = () async => 0; // nothing heard yet from there
        final seen = <int?>[];
        rate.addListener(() => seen.add(rate.value));
        await tester.runAsync(() async {
          p.seekBy(Duration(milliseconds: by));
          expect(rate.value, isNull, reason: '$by ms');
          late.complete(700000);
          await p.settled;
        });
        await tester.pump();
        expect(seen, [null], reason: '$by ms');
        answer = () async => 640000;
        await askAgain(tester, rate);
        expect(rate.value, 640, reason: '$by ms');
        rate.dispose();
      }
    }, variant: iPhone);

    testWidgets('paused, goes at the first of many short seeks back, and '
        'nothing comes until it plays on', (tester) async {
      final rate = await shownAt10(tester, 30);
      final late = Completer<int?>();
      answer = () => late.future;
      await tester.pump(LiveRate.every);
      var asks = 0;
      answer = () async {
        asks++;
        return 640000;
      };
      await tester.runAsync(() async {
        p.pause();
        await p.settled;
      });
      expect(rate.value, 912, reason: 'a pause is no seek');
      for (var i = 1; i <= 5; i++) {
        await seek(tester, Duration(milliseconds: 10000 - 900 * i));
        expect(rate.value, isNull, reason: 'seek $i');
        if (i == 2) late.complete(700000);
        await tester.pump(LiveRate.every);
        expect(rate.value, isNull, reason: 'seek $i');
      }
      expect((asks, p.position.value.inMilliseconds), (0, 5500));

      var heard = 0;
      answer = () async => heard;
      await tester.runAsync(() async {
        p.play();
        await p.settled;
      });
      await tester.pump();
      expect(rate.value, isNull);
      heard = 640000;
      await askAgain(tester, rate);
      expect(rate.value, 640);
      rate.dispose();
    }, variant: iPhone);

    testWidgets('while a seek waits for the player, nobody asks about where '
        'it still is', (tester) async {
      final rate = await shownAt10(tester, 31);
      var asks = 0;
      answer = () async {
        asks++;
        return 640000;
      };
      final busy = Completer<void>();
      backend.busy = busy.future;
      await tester.runAsync(
        () async => p.seekBy(const Duration(milliseconds: -900)),
      );
      await tester.pump(LiveRate.every * 3);
      expect((asks, rate.value), (0, null));
      await tester.runAsync(() async {
        busy.complete();
        await p.settled;
      });
      await tester.pump(LiveRate.every);
      expect(rate.value, 640);
      rate.dispose();
    }, variant: iPhone);

    testWidgets(
      'goes when the same song starts over within its first second',
      (tester) async {
        var n = 32;
        for (final again in [() => p.playTrackAt(0), () => p.next()]) {
          final rate = await shown(tester, n++);
          answer = () async => 912000;
          await tester.runAsync(() async {
            while (p.repeat != Repeat.one) {
              p.cycleRepeat();
            }
            await p.settled;
            backend
              ..position = const Duration(milliseconds: 900)
              ..emit();
            await p.settled;
          });
          expect(rate.value, 912);
          final late = Completer<int?>();
          answer = () => late.future;
          await tester.pump(LiveRate.every);
          answer = () async => 0;
          await tester.runAsync(() async {
            again();
            expect(rate.value, isNull);
            late.complete(700000);
            await p.settled;
          });
          await tester.pump();
          expect(rate.value, isNull);
          rate.dispose();
        }
      },
      variant: iPhone,
    );

    testWidgets('paused, goes when the song is to play from another copy, and '
        'comes back with the new one', (tester) async {
      final rate = await shownAt10(tester, 36);
      final late = Completer<int?>();
      answer = () => late.future;
      await tester.pump(LiveRate.every);
      await tester.runAsync(() async {
        p.pause();
        await p.settled;
      });
      expect(rate.value, 912);
      var asks = 0, heard = 0;
      answer = () async {
        asks++;
        return heard;
      };
      final paths = [for (final x in p.queue.entries) x.path];
      backend.ops.clear();
      await tester.runAsync(() async {
        p.playCurrentFrom('mp3');
        expect(rate.value, isNull);
        late.complete(700000); // of the old copy
        await p.settled;
      });
      await tester.pump(LiveRate.every * 3);
      expect((asks, rate.value), (0, null));
      expect(backend.ops, ['swap_source']);
      expect((p.playing, backend.playing), (false, false));
      expect(p.position.value, const Duration(seconds: 10));
      expect(backend.position, const Duration(seconds: 10));
      expect([for (final x in p.queue.entries) x.path], paths);
      expect((p.queue.currentIndex, backend.currentIndex), (0, 0));
      expect(backend.rows[0].playFrom, 'mp3');

      await tester.runAsync(() async {
        p.play();
        await p.settled;
      });
      await tester.pump();
      expect(rate.value, isNull, reason: 'nothing heard of it yet');
      // A constant bitrate has no number of its own.
      heard = 256000;
      await askAgain(tester, rate);
      expect(rate.value, isNull);
      heard = 320000;
      await askAgain(tester, rate);
      expect(rate.value, 320);
      // Its own file again.
      await tester.runAsync(() async {
        p
          ..pause()
          ..playCurrentFrom(null);
        await p.settled;
      });
      expect(rate.value, isNull);
      rate.dispose();
    }, variant: iPhone);

    testWidgets('playing, goes at a change of copy too, and stays away while '
        'the new one loads', (tester) async {
      final rate = await shownAt10(tester, 37);
      final late = Completer<int?>();
      answer = () => late.future;
      await tester.pump(LiveRate.every);
      var asks = 0, heard = 256000;
      answer = () async {
        asks++;
        return heard;
      };
      final busy = Completer<void>();
      backend.busy = busy.future;
      await tester.runAsync(() async => p.playCurrentFrom('mp3'));
      expect(rate.value, isNull);
      late.complete(700000); // of the old copy
      await tester.pump(LiveRate.every * 2);
      expect((asks, rate.value), (0, null), reason: 'the old one plays on');
      await tester.runAsync(() async {
        backend.processing = Processing.buffering;
        busy.complete();
        await p.settled;
        for (final ms in const [10000, 9400, 9900]) {
          backend
            ..position = Duration(milliseconds: ms)
            ..emit();
        }
      });
      await tester.pump(LiveRate.every * 2);
      expect((asks, rate.value), (0, null), reason: 'it loads');
      expect((p.playing, backend.playing), (true, true));
      expect((p.queue.currentIndex, backend.currentIndex), (0, 0));
      await tester.runAsync(() async {
        backend
          ..processing = Processing.ready
          ..emit();
        await p.settled;
      });
      await askAgain(tester, rate);
      heard = 320000;
      await askAgain(tester, rate);
      expect(rate.value, 320);
      rate.dispose();
    }, variant: iPhone);

    testWidgets('stopped, goes at a change of copy as well', (tester) async {
      final rate = await shownAt10(tester, 38);
      await tester.runAsync(() async {
        backend
          ..playing = false
          ..processing = Processing.idle
          ..emit();
        await p.settled;
      });
      final before = rate.value;
      backend.ops.clear();
      await tester.runAsync(() async {
        p.playCurrentFrom('mp3');
        await p.settled;
      });
      expect((before, rate.value), (912, null));
      expect(backend.ops, isEmpty, reason: 'loaded when it plays');
      rate.dispose();
    }, variant: iPhone);

    testWidgets('stays, as does an answer on its way, when the player corrects '
        'its time by just under a second', (tester) async {
      final rate = await shownAt10(tester, 34);
      final late = Completer<int?>();
      answer = () => late.future;
      await tester.pump(LiveRate.every);
      await tester.runAsync(() async {
        for (final ms in const [9001, 9400, 8500, 10300]) {
          backend
            ..position = Duration(milliseconds: ms)
            ..emit();
        }
        await p.settled;
      });
      expect(rate.value, 912);
      late.complete(700000);
      await tester.pump();
      expect(rate.value, 700);
      rate.dispose();
    }, variant: iPhone);

    testWidgets('goes with a change of copy, on Android as well', (
      tester,
    ) async {
      final rate = await shownAt10(tester, 39);
      // The player says nothing of the new one yet.
      answer = () async => 0;
      await tester.runAsync(() async {
        p
          ..pause()
          ..playCurrentFrom('mp3');
        await p.settled;
      });
      await tester.pump(LiveRate.every);
      expect(rate.value, isNull);
      rate.dispose();
    }, variant: android);

    testWidgets('stays on Android through short seeks too', (tester) async {
      final rate = await shownAt10(tester, 35);
      final late = Completer<int?>();
      answer = () => late.future;
      await tester.pump(LiveRate.every);
      answer = () async => 0;
      await seek(tester, const Duration(milliseconds: 9100));
      expect(rate.value, 912);
      late.complete(700000);
      await tester.pump();
      expect(rate.value, 700);
      rate.dispose();
    }, variant: android);

    testWidgets('stays on Android until the next one', (tester) async {
      final rate = await shown(tester, 17);
      final late = Completer<int?>();
      answer = () => late.future;
      await tester.pump(LiveRate.every);
      answer = () async => 0;
      await seek(tester, const Duration(seconds: 90));
      await tester.pump(LiveRate.every * 2);
      expect(rate.value, 912);
      late.complete(700000);
      await tester.pump();
      expect(rate.value, 700);
      rate.dispose();
    }, variant: android);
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
