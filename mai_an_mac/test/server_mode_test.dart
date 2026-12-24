// Server mode (5.3): one switch that keeps the computer awake, starts Mai An
// with it and lets songs go first; and how long a desktop app runs.
import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/os/os.dart';
import '../src/os/os_linux.dart';
import '../src/os/os_macos.dart';
import '../src/server.dart';
import '../src/server_mode.dart';
import '../src/songs_first.dart';

class _Os extends OtherOs {
  bool mains = true, login = false, service = false, startable = true;
  bool refuse = false;
  final calls = <String>[];
  final held = <Process>[];

  @override
  bool get onMains => mains;

  @override
  Future<Process?> standAwake() async {
    calls.add('awake');
    if (refuse) return null;
    final p = await Process.start('sleep', ['60']);
    held.add(p);
    return p;
  }

  @override
  bool loginItemEnabled() => login;

  @override
  Future<void> setLoginItem(bool on, {bool server = false}) async {
    calls.add('login ${on ? 'on' : 'off'}${server ? ' server' : ''}');
    login = on;
  }

  @override
  bool get isService => service;

  @override
  Future<bool> canStartService() async => startable;
}

void main() {
  late Directory tmp;
  late _Os os;
  final real = HostOs.current;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('server_mode');
    HostOs.current = os = _Os();
  });
  tearDown(() {
    HostOs.current = real;
    for (final p in os.held) {
      p.kill();
    }
    tmp.deleteSync(recursive: true);
  });

  Future<CompanionServer> computer(String name) async {
    final home = MaiAnHome('${tmp.path}/$name');
    final s = CompanionServer(
      home: home,
      settings: Settings.load(home)..set('receive_dir', '${tmp.path}/$name-in'),
      port: 0,
      deviceName: name,
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..notifier = (_, _) {};
    await s.start();
    addTearDown(s.stop);
    return s;
  }

  Future<Map<String, Object?>> services(CompanionServer s) async =>
      ((await s.snapshot())['services'] as Map).cast<String, Object?>();

  test('a server stays awake on mains power, and only then', () async {
    final s = await computer('box');
    s.standby = true;
    await s.keepStandby();
    expect(os.calls, isEmpty, reason: 'a Companion sleeps as it likes');

    s.settings.set('svc_awake', false);
    s.role = DeviceRole.server;
    await pumpEventQueue();
    await s.keepStandby();
    expect(s.awakeOn, isTrue, reason: 'the one switch turns it on');
    expect((await services(s))['standby'], isTrue);
    expect(os.calls, ['awake']);
    await s.keepStandby();
    expect(os.calls, ['awake'], reason: 'held once');

    os.mains = false;
    await s.keepStandby();
    expect((await services(s))['standby'], isFalse);
    expect(await os.held.single.exitCode, isNot(0));
    os.mains = true;
    await s.keepStandby();
    expect((await services(s))['standby'], isTrue);

    await s.setService('awake', false);
    await s.keepStandby();
    expect((await services(s))['standby'], isFalse);
    await s.setService('awake', true);
    await s.keepStandby();
    s.role = DeviceRole.companion;
    await s.keepStandby();
    expect((await services(s))['standby'], isFalse);
  });

  test('refused, it does not ask again at every tick', () async {
    final s = await computer('box');
    os.refuse = true;
    s
      ..standby = true
      ..role = DeviceRole.server;
    await pumpEventQueue();
    await s.keepStandby();
    await s.keepStandby();
    expect(os.calls, ['awake']);
  });

  group('the switch', () {
    late Settings settings;
    var quits = 0;
    ServerMode mode({bool installed = true}) => ServerMode(
      settings: settings,
      quit: () => quits++,
      installed: installed,
    );
    setUp(() {
      settings = Settings.load(MaiAnHome('${tmp.path}/mode'));
      quits = 0;
    });

    test('starts it with the computer and hands over to the service; off '
        'undoes it', () async {
      final m = mode();
      await m.on();
      expect(os.calls, ['login on server']);
      expect((m.handOver, quits, m.done), (true, 1, true));
      await m.off();
      expect(os.calls.last, 'login off');
      expect(m.done, isFalse);
    });

    test('a service switched on by hand stays when it goes off', () async {
      os
        ..login = true
        ..service = true;
      final m = mode();
      await m.on();
      expect((m.handOver, quits), (false, 0), reason: 'it is the service');
      await m.off();
      expect(os.login, isTrue);
    });

    test('a run with its own options is left alone', () async {
      final m = mode(installed: false);
      await m.on();
      await m.off();
      expect(os.calls, isEmpty);
      expect(quits, 0);
    });

    test('the role tells it, wherever it was picked', () async {
      final s = await computer('box');
      final said = <DeviceRole>[];
      s.onRole = said.add;
      s.role = DeviceRole.server;
      s.role = DeviceRole.companion;
      expect(said, [DeviceRole.server, DeviceRole.companion]);
    });
  });

  test('mains power: plugged in, or no battery of its own', () {
    void supply(String name, Map<String, String> files) {
      final d = Directory('${tmp.path}/ps/$name')..createSync(recursive: true);
      files.forEach((k, v) => File('${d.path}/$k').writeAsStringSync('$v\n'));
    }

    final root = '${tmp.path}/ps';
    expect(mainsPower(root), isTrue, reason: 'none listed');
    supply('mouse', {'type': 'Battery', 'scope': 'Device'});
    expect(mainsPower(root), isTrue);
    supply('BAT1', {'type': 'Battery'});
    supply('AC', {'type': 'Mains', 'online': '0'});
    expect(mainsPower(root), isFalse);
    supply('AC', {'type': 'Mains', 'online': '1'});
    expect(mainsPower(root), isTrue);
  });

  test('the Mac watch opens the app only when it is gone and was not '
      'ended', () async {
    final bin = Directory('${tmp.path}/bin')..createSync();
    final log = File('${tmp.path}/log')..writeAsStringSync('');
    final running = File('${tmp.path}/running');
    final ended = File('${tmp.path}/ended')..writeAsStringSync('');
    void tool(String name, String body) {
      File('${bin.path}/$name').writeAsStringSync('#!/bin/sh\n$body\n');
      Process.runSync('chmod', ['+x', '${bin.path}/$name']);
    }

    tool('pgrep', '[ -e "${running.path}" ]');
    tool('open', 'echo "\$*" >>"${log.path}"');
    // Each round of the loop is a tenth of a second here.
    tool('sleep', '/bin/sleep 0.1');
    final script = MacOs.serverWatch.replaceAll('/usr/bin/open', 'open');
    final p = await Process.start(
      '/bin/sh',
      ['-c', script, 'maian-watch', '/A B.app', ended.path],
      environment: {'PATH': '${bin.path}:/usr/bin:/bin'},
    );
    addTearDown(p.kill);
    int opened() => log.readAsLinesSync().length;
    Future<void> wait() =>
        Future<void>.delayed(const Duration(milliseconds: 500));
    await wait();
    expect(opened(), greaterThan(0), reason: 'at login, whatever came before');
    expect(log.readAsLinesSync().first, '-g -a /A B.app --args --no-open');
    running.writeAsStringSync('');
    await wait();
    final before = opened();
    await wait();
    expect(opened(), before, reason: 'it runs');
    ended.writeAsStringSync('');
    running.deleteSync();
    await wait();
    expect(opened(), before, reason: 'the user ended it');
    ended.deleteSync();
    await wait();
    expect(opened(), greaterThan(before), reason: 'it crashed');
  }, testOn: '!windows');

  group('songs first', () {
    test(
      'background work waits while a song is sent, and a little after',
      () async {
        final f = SongsFirst(lull: const Duration(milliseconds: 100));
        expect(f.busy, isFalse);
        final song = Completer<void>();
        final sent = f.during(() => song.future);
        expect(f.busy, isTrue);
        var turn = false;
        final waiting = f.turn().then((_) => turn = true);
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(turn, isFalse);
        song.complete();
        await sent;
        expect(
          f.busy,
          isTrue,
          reason: 'the next part is about to be asked for',
        );
        await waiting;
        expect(f.busy, isFalse);
      },
    );

    test('music all day does not hold it off for good', () async {
      final f = SongsFirst(
        patience: const Duration(milliseconds: 150),
        lull: const Duration(seconds: 5),
      );
      for (var i = 0; i < 4; i++) {
        await f.during(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
      }
      expect(f.busy, isFalse);
    });

    test('someone waiting for the answer is not kept for long', () async {
      final f = SongsFirst();
      unawaited(f.during(() => Completer<void>().future));
      final sw = Stopwatch()..start();
      await f.turn(atMost: const Duration(milliseconds: 100));
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });

  test('opened from its icon, it ends with its last page; a reload or a second '
      'page keeps it', () async {
    final s = await computer('box');
    var ended = 0;
    s
      ..pagesGrace = const Duration(milliseconds: 80)
      ..firstPageGrace = const Duration(milliseconds: 80);
    Future<void> wait() =>
        Future<void>.delayed(const Duration(milliseconds: 200));
    s.pageOpened();
    s.pageClosed();
    await wait();
    expect(ended, 0, reason: 'a server started any other way stays');

    s.endWithPages(() => ended++);
    s.pageOpened();
    s.pageOpened();
    s.pageClosed();
    await wait();
    expect(ended, 0, reason: 'one page is still open');
    s.pageClosed();
    s.pageOpened();
    await wait();
    expect(ended, 0, reason: 'a reload');
    s.pageClosed();
    await wait();
    expect(ended, 1);

    // The icon again, while the wait runs: a slow browser gets its time.
    s
      ..firstPageGrace = const Duration(milliseconds: 500)
      ..endWithPages(() => ended++)
      ..pageOpened()
      ..pageClosed()
      ..pageExpected();
    await wait();
    expect(ended, 1);
    s
      ..pageOpened()
      ..pageClosed();
    await wait();
    expect(ended, 2);
    s.firstPageGrace = const Duration(milliseconds: 80);

    // No browser came at all.
    s.endWithPages(() => ended++);
    await wait();
    expect(ended, 3);
  });
}
