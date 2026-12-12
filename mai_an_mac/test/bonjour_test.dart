// The Bonjour advert iPhones browse for (src/bonjour.dart), and the beacon
// that runs it.
import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../src/beacon.dart';
import '../src/bonjour.dart';

class _Proc implements Process {
  _Proc(this.args);
  final List<String> args;
  final _exit = Completer<int>();
  bool killed = false;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_exit.isCompleted) _exit.complete(-15);
    return true;
  }

  void exit(int code) => _exit.complete(code);

  @override
  Future<int> get exitCode => _exit.future;
  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  IOSink get stdin => throw UnimplementedError();
  @override
  int get pid => 1;
}

void main() {
  test('dns-sd on macOS, Avahi on Linux, nothing elsewhere', () {
    final txt = {
      'service': 'mai_an_sync',
      'name': 'Raúl’s Mac',
      'port': '8945',
    };
    expect(BonjourAdvert.command('macos', 'Raúl’s Mac', 8945, txt), [
      'dns-sd',
      '-R',
      'Raúl’s Mac',
      '_maian._tcp',
      'local',
      '8945',
      'service=mai_an_sync',
      'name=Raúl’s Mac',
      'port=8945',
    ]);
    expect(BonjourAdvert.command('linux', 'box', 8945, txt)!.take(4), [
      'avahi-publish-service',
      'box',
      '_maian._tcp',
      '8945',
    ]);
    expect(BonjourAdvert.command('windows', 'pc', 8945, txt), isNull);
  });

  test(
    're-registers only when the address or role changes, and stops',
    () async {
      final spawned = <_Proc>[];
      final a = BonjourAdvert(
        name: 'Mac',
        port: 8945,
        os: 'macos',
        parent: 4242,
        spawn: (exe, args) async {
          expect(exe, '/bin/sh');
          return _Proc(args)..let(spawned.add);
        },
      );
      await a.update({'ip': '192.168.1.60', 'role': 'companion'});
      await a.update({'ip': '192.168.1.60', 'role': 'companion'});
      expect(spawned, hasLength(1));
      expect(spawned.first.args.sublist(2, 4), ['sh', '4242']);
      expect(spawned.first.args.skip(4), contains('ip=192.168.1.60'));

      await a.update({'ip': '10.0.0.2', 'role': 'companion'});
      expect(spawned, hasLength(2));
      expect(spawned.first.killed, isTrue);
      expect(a.txt!['ip'], '10.0.0.2');

      a.stop();
      expect(spawned.last.killed, isTrue);
      await a.update({'ip': '10.0.0.3'});
      expect(spawned, hasLength(2));
    },
  );

  test('a missing tool is not retried', () async {
    var n = 0;
    late _Proc p;
    final a = BonjourAdvert(
      name: 'box',
      port: 1,
      os: 'linux',
      spawn: (_, args) async {
        n++;
        return p = _Proc(args);
      },
    );
    await a.update({'ip': '1'});
    p.exit(127);
    await Future<void>.delayed(Duration.zero);
    expect(a.running, isFalse);
    await a.update({'ip': '1'});
    expect(n, 1);
  });

  test('the advert ends when the Companion process is gone', () async {
    final parent = await Process.start('sleep', ['1']);
    final sw = Stopwatch()..start();
    final sh = await Process.start(
      '/bin/sh',
      BonjourAdvert.guarded(parent.pid, ['sleep', '60']),
    );
    expect(await sh.exitCode.timeout(const Duration(seconds: 10)), isNotNull);
    expect(sw.elapsed, lessThan(const Duration(seconds: 6)));
  });

  test('stopping the wrapper stops the tool', () async {
    final sh = await Process.start(
      '/bin/sh',
      BonjourAdvert.guarded(pid, ['sleep', '60']),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    sh.kill();
    await sh.exitCode.timeout(const Duration(seconds: 5));
    final left = Process.runSync('pgrep', ['-P', '${sh.pid}']);
    expect('${left.stdout}'.trim(), isEmpty);
  });

  test('the beacon advertises its own fields over Bonjour', () async {
    final spawned = <_Proc>[];
    final b = Beacon(
      name: 'Studio Mac',
      port: 8945,
      udp: 0,
      targets: const [],
      role: () => 'server',
      bonjour: true,
      spawn: (_, args) async => _Proc(args)..let(spawned.add),
    );
    await b.start();
    for (var i = 0; i < 50 && spawned.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final record = spawned.single.args.skip(4).toList();
    expect(record.take(6), [
      'dns-sd',
      '-R',
      'Studio Mac',
      '_maian._tcp',
      'local',
      '8945',
    ]);
    expect(
      record,
      containsAll([
        'service=mai_an_sync',
        'name=Studio Mac',
        'port=8945',
        'role=server',
      ]),
    );
    b.stop();
    expect(spawned.single.killed, isTrue);
  }, testOn: 'mac-os');

  test('tests and fixed targets never advertise on the real network', () {
    expect(Beacon(name: 'x', port: 1, targets: const []).bonjour, isFalse);
    expect(Beacon(name: 'x', port: 1).bonjour, isTrue);
  });
}

extension<T> on T {
  T let(void Function(T) f) {
    f(this);
    return this;
  }
}
