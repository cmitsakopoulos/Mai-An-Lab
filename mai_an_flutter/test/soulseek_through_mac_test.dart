import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/soulseek.dart';
import 'package:mai_an_core/sources/source_config.dart' show SoulseekConfig;
import 'package:mai_an_lab/soulseek/soulseek_through_mac.dart';

import 'support/fake_soulseek_platform.dart';
import 'support/simulated_soulseek_engine.dart';

Map<String, Object?> answer(String user) => {
  'username': user,
  'hasFreeUploadSlot': true,
  'uploadSpeed': 10,
  'queueLength': 0,
  'files': [
    {'filename': '@@m\\A\\01 - $user.flac', 'size': 100, 'length': 200},
  ],
};

void main() {
  group('the check before this phone logs in (5.2 F10, D22)', () {
    late SimulatedSoulseekEngine engine;
    late SoulseekSession session;
    late bool macOnline;
    late List<(String, Map<String, Object?>)> calls;
    late SoulseekThroughMac mac;

    setUp(() {
      engine = SimulatedSoulseekEngine(speed: 0.01);
      macOnline = true;
      calls = [];
      session = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(
          enabled: true,
          username: 'me',
          password: 'pw',
          listenPort: 50300,
        ),
        engineFor: (_) => engine,
        reconnectFloor: const Duration(milliseconds: 10),
      );
      mac = SoulseekThroughMac(
        name: 'Studio',
        askFor: const Duration(milliseconds: 50),
        call: (method, params) async {
          calls.add((method, params));
          if (method == 'release') macOnline = false;
          if (method == 'state') return {'connected': macOnline};
          return {};
        },
      );
      session.beforeLogin = () => mac.checkBeforeLogin(session, by: 'Pixel');
    });
    tearDown(() => session.dispose());

    test('the computer online: refused, nothing logs in', () async {
      await expectLater(
        session.goOnline(resume: true),
        throwsA(
          isA<SoulseekBlockedException>()
              .having((e) => e.block, 'block', SoulseekBlock.inUseElsewhere)
              .having((e) => e.message, 'message', contains('Studio')),
        ),
      );
      expect(engine.boundNetworkId, isNull);
      expect(calls.map((c) => c.$1), ['state']);
    });

    test('take over: the computer logs out, then this phone logs in',
        () async {
      await session.goOnline(resume: true, takeOver: true);
      expect(session.isConnected, isTrue);
      expect(calls.map((c) => c.$1), ['state', 'release']);
      expect(calls.last.$2['by'], 'Pixel');
    });

    test('the computer offline or silent: log in', () async {
      macOnline = false;
      await session.goOnline(resume: true);
      expect(session.isConnected, isTrue);
      await session.goOffline(OfflineReason.user);

      final silent = SoulseekThroughMac(
        name: 'Studio',
        askFor: const Duration(milliseconds: 30),
        call: (_, _) => Completer<Map<String, Object?>>().future,
      );
      session.beforeLogin = () => silent.checkBeforeLogin(session, by: 'P');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await session.goOnline(resume: true);
      expect(session.isConnected, isTrue);
    });
  });

  test('a search through the computer pages its answers until done '
      '(5.2 F9, D23)', () async {
    final calls = <(String, Map<String, Object?>)>[];
    var polls = 0;
    final mac = SoulseekThroughMac(
      name: 'Studio',
      pollEvery: Duration.zero,
      call: (method, params) async {
        calls.add((method, params));
        return switch (method) {
          'state' => {'connected': true},
          'search' => {'searchId': 'p1'},
          'poll' => switch (++polls) {
            1 => {
              'responses': [answer('a')],
              'next': 1,
              'done': false,
            },
            _ => {
              'responses': [answer('b')],
              'next': 2,
              'done': true,
            },
          },
          'download' => {'queued': (params['files'] as List).length},
          _ => {},
        };
      },
    );
    expect(await mac.online(), isTrue);
    final (id, stream) = await mac.search('x');
    expect(id, 'p1');
    final got = await stream.toList();
    expect(got.map((r) => r.username), ['a', 'b']);
    expect(got.first.files.single.lengthSeconds, 200);
    final froms = [
      for (final (m, p) in calls)
        if (m == 'poll') p['from'],
    ];
    expect(froms, [0, 1]);

    final n = await mac.download('a', got.first.files, searchId: id);
    expect(n, 1);
    final sent = calls.last.$2;
    expect(sent['username'], 'a');
    expect(sent['searchId'], 'p1');
  });

  test('stopping the search stops it on the computer', () async {
    final stopped = Completer<String>();
    final mac = SoulseekThroughMac(
      name: 'Studio',
      pollEvery: const Duration(milliseconds: 5),
      call: (method, params) async => switch (method) {
        'search' => {'searchId': 'p2'},
        'poll' => {'responses': [], 'next': 0, 'done': false},
        'stop' => () {
          stopped.complete('${params['searchId']}');
          return <String, Object?>{};
        }(),
        _ => {},
      },
    );
    final (_, stream) = await mac.search('x');
    final sub = stream.listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await sub.cancel();
    expect(await stopped.future, 'p2');
  });

  test('no answer from the computer means it is not online', () async {
    final mac = SoulseekThroughMac(
      name: 'Studio',
      askFor: const Duration(milliseconds: 20),
      call: (_, _) => Completer<Map<String, Object?>>().future,
    );
    expect(await mac.online(), isFalse);
    final offline = SoulseekThroughMac(
      name: 'Studio',
      call: (_, _) async => {'connected': false},
    );
    expect(await offline.online(), isFalse);
  });

  test('the banner says which computer the search runs through', () {
    expect(
      soulseekSearchMessage(
        running: true,
        people: 0,
        files: 0,
        through: 'Studio',
      ).line,
      'Asking Soulseek through Studio…',
    );
    expect(
      soulseekSearchMessage(running: false, people: 2, files: 5).line,
      'Done: 2 people answered',
    );
  });
}
