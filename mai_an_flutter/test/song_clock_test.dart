import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/playback_backend.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/song_clock.dart';

import 'fake_backend.dart';

/// Events arrive in [zone], whoever listens: the player starts listening
/// outside the test's clock, and its timers have to run on it.
class _InZone<T> extends StreamView<T> {
  const _InZone(super.stream, this.zone);
  final Zone zone;

  @override
  StreamSubscription<T> listen(
    void Function(T)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => super.listen(
    onData == null ? null : (v) => zone.run(() => onData(v)),
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}

/// A player whose time runs with the test's clock, like just_audio's.
class RunningBackend extends FakeBackend {
  RunningBackend(this.now);
  final DateTime Function() now;
  final _zone = Zone.current;
  @override
  Stream<void> get changes => _InZone(super.changes, _zone);

  Duration _from = Duration.zero;
  late DateTime _since = now();

  bool get _runs => playing && processing == Processing.ready;

  @override
  Duration get position => _runs ? _from + now().difference(_since) : _from;
  @override
  set position(Duration v) {
    _from = v;
    _since = now();
  }

  void set({bool? on, Processing? state}) {
    position = position;
    if (on != null) playing = on;
    if (state != null) processing = state;
    _since = now();
    emit();
  }
}

void main() {
  late Directory dir;
  late RunningBackend backend;
  late PlayerController p;
  late SongClock clock;
  final heard = <int>[];

  Future<void> start(WidgetTester tester, List<int> moments) async {
    heard.clear();
    dir = Directory.systemTemp.createTempSync('clock');
    backend = RunningBackend(tester.binding.clock.now);
    await tester.runAsync(() async {
      p = PlayerController(
        backend: backend,
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      const t = Track(
        id: 1,
        path: '/m/1.mp3',
        title: 'One',
        artist: 'A',
        album: 'B',
        duration: 60,
        format: 'mp3',
      );
      await p.playTrack(t, context: const [t]);
      await p.settled;
    });
    // Real timers made above never fire here; start them on the test's clock.
    backend.set(on: false);
    backend.position = Duration.zero;
    backend.set(on: true);
    clock = SongClock(
      p,
      next: (now) {
        for (final m in moments) {
          if (m > now.inMilliseconds) return Duration(milliseconds: m);
        }
        return null;
      },
      onTime: (now) => heard.add(now.inMilliseconds),
    );
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    clock.dispose();
    backend.set(on: false);
    await tester.runAsync(() async {
      await p.flush();
      p.dispose();
      dir.deleteSync(recursive: true);
    });
  }

  bool near(int ms) => heard.any((h) => h >= ms && h <= ms + 20);

  testWidgets('wakes at the moment, not at the next second', (tester) async {
    await start(tester, [1340, 2710]);
    await tester.pump(const Duration(milliseconds: 1339));
    expect(near(1340), isFalse);
    await tester.pump(const Duration(milliseconds: 5));
    expect(near(1340), isTrue);
    await tester.pump(const Duration(milliseconds: 1370));
    expect(near(2710), isTrue);
    await finish(tester);
  });

  testWidgets('waits through pause and buffering, and follows a seek', (
    tester,
  ) async {
    await start(tester, [1500, 30500]);
    await tester.pump(const Duration(milliseconds: 600));
    backend.set(on: false);
    await tester.pump(const Duration(seconds: 20));
    expect(heard.last, lessThan(1500));
    backend.set(on: true, state: Processing.buffering);
    await tester.pump(const Duration(seconds: 20));
    expect(heard.last, lessThan(1500));
    backend.set(state: Processing.ready);
    await tester.pump(const Duration(milliseconds: 905));
    expect(near(1500), isTrue);

    backend.position = const Duration(seconds: 30);
    backend.emit();
    await tester.pump(const Duration(milliseconds: 505));
    expect(near(30500), isTrue);
    await finish(tester);
  });

  testWidgets('does nothing while hidden or switched off', (tester) async {
    await start(tester, [for (var i = 1; i < 600; i++) i * 100]);
    clock.active = false;
    heard.clear();
    await tester.pump(const Duration(seconds: 2));
    expect(heard, isEmpty);
    clock.active = true;
    await tester.pump();
    expect(heard, hasLength(1));
    Future<void> show(bool on) => tester.runAsync(() async {
      p.setForeground(on);
      await p.flush();
    });
    await show(false);
    heard.clear();
    await tester.pump(const Duration(seconds: 2));
    expect(heard, isEmpty);
    await show(true);
    // Its timer above was a real one: plan again on the test's clock.
    clock.replan();
    await tester.pump(const Duration(milliseconds: 250));
    expect(heard.length, greaterThan(2));
    await finish(tester);
  });

  testWidgets('the shown time turns with the song’s own seconds', (
    tester,
  ) async {
    await start(tester, const []);
    backend.position = const Duration(milliseconds: 700);
    backend.set(on: false);
    backend.set(on: true);
    final seen = <int>[];
    p.position.addListener(() => seen.add(p.position.value.inMilliseconds));
    for (var i = 0; i < 350; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(seen, hasLength(4), reason: '$seen');
    for (final ms in seen) {
      expect(ms % 1000, lessThan(30));
    }
    await finish(tester);
  });

  testWidgets('estimates the computer’s time between its reports', (
    tester,
  ) async {
    await start(tester, [41500]);
    final mac = ComputerRemote(
      p,
      link: () => null,
      clock: tester.binding.clock.now,
    )..on = 'Mac';
    p.computer = mac;
    clock.dispose();
    heard.clear();
    mac.now = {'i': 0, 'title': 'One', 'pos': 41000, 'playing': true};
    clock = SongClock(
      p,
      next: (now) => now.inMilliseconds < 41500
          ? const Duration(milliseconds: 41500)
          : null,
      onTime: (now) => heard.add(now.inMilliseconds),
    );
    await tester.pump(const Duration(milliseconds: 505));
    expect(near(41500), isTrue);

    // A report slightly behind the guess never steps the time back.
    final before = mac.livePosition;
    mac.now = {'i': 0, 'title': 'One', 'pos': 41400, 'playing': true};
    expect((mac.livePosition - before).inMilliseconds.abs(), lessThan(40));
    // A seek on the computer is taken as it is.
    mac.now = {'i': 0, 'title': 'One', 'pos': 9000, 'playing': true};
    expect(mac.livePosition, const Duration(seconds: 9));
    // Without news it stops guessing.
    await tester.pump(const Duration(seconds: 30));
    expect(mac.livePosition, const Duration(seconds: 13));
    mac.now = {'i': 0, 'title': 'One', 'pos': 9000, 'playing': false};
    await tester.pump(const Duration(seconds: 3));
    expect(mac.livePosition, const Duration(seconds: 9));
    clock.dispose();
    p.computer = null;
    mac.dispose();
    await finish(tester);
  });
}
