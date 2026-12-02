import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import '../src/shared.dart';

/// The remote link end to end: a phone key enrolls over the paired LAN
/// link, then reaches the server through maian_p2p (iroh) on loopback.
///
/// Needs the built library (cargo build --release in maian_p2p) and the
/// internet (n0's discovery and relays), so it runs only with
/// MAIAN_P2P_TEST=1.

final lib =
    '${Directory.current.parent.path}/maian_p2p/target/release/'
    '${P2pLib.macName}';

Future<({int status, Map<String, Object?> json})> call(
  String method,
  String url, {
  String? token,
  Object? body,
}) async {
  final c = HttpClient();
  try {
    final r = await c.openUrl(method, Uri.parse(url));
    if (token != null) r.headers.set('authorization', 'Bearer $token');
    if (body != null) {
      r.headers.contentType = ContentType.json;
      r.write(jsonEncode(body));
    }
    final resp = await r.close().timeout(const Duration(seconds: 30));
    final text = await resp.transform(utf8.decoder).join();
    return (
      status: resp.statusCode,
      json: (text.isEmpty ? {} : jsonDecode(text)) as Map<String, Object?>,
    );
  } finally {
    c.close(force: true);
  }
}

void main() {
  final skip = Platform.environment['MAIAN_P2P_TEST'] != '1'
      ? 'set MAIAN_P2P_TEST=1 (needs the internet)'
      : !File(lib).existsSync()
      ? 'build maian_p2p first'
      : null;

  if (skip != null) {
    test('remote link', () {}, skip: skip);
    return;
  }

  late Directory tmp;
  late CompanionServer srv;
  late P2pLib p2p;
  final tunnels = <P2pTunnel>[];

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_remote_');
    final home = MaiAnHome('${tmp.path}/home');
    srv = CompanionServer(
      home: home,
      settings: Settings.load(home),
      port: 0,
      pin: '1234',
      // As the real server: loopback is trusted, for the USB cable.
      trustLoopback: true,
      beaconUdpPort: 0,
      beaconTargets: const [],
      p2p: true,
      p2pLibraries: [lib],
    );
    srv.notifier = (_, _) {};
    await srv.start();
    for (var i = 0; i < 100 && srv.remote.port == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    p2p = P2pLib.open([lib])!;
  });

  tearDown(() async {
    for (final t in tunnels) {
      await t.stop();
    }
    tunnels.clear();
    await srv.stop();
    tmp.deleteSync(recursive: true);
  });

  Future<P2pTunnel> dial(String secret) async {
    final t = await p2p.start({'secret': secret, 'dial': srv.remote.id});
    tunnels.add(t);
    return t;
  }

  test('nothing listens remotely until a phone enrolls', () async {
    expect(srv.remote.available, isTrue);
    expect(srv.remote.id, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(srv.remote.toJson()['running'], isFalse);
  });

  test('enroll needs the token, and the ping advertises it', () async {
    final base = 'http://127.0.0.1:${srv.port}';
    final phone = p2p.keygen();
    // Loopback is trusted here (the USB path), so ask as an outsider would:
    // with a wrong token.
    final bad = await call(
      'POST',
      '$base/api/v1/p2p/enroll',
      token: 'nope',
      body: {'id': phone['id']},
    );
    expect(bad.status, 401);
    final ping = await call('GET', '$base/api/v1/ping', token: srv.token);
    expect((ping.json['p2p'] as Map)['id'], srv.remote.id);
  });

  test(
    'an enrolled phone reaches the server; the tunnel is never trusted',
    () async {
      final base = 'http://127.0.0.1:${srv.port}';
      final phone = p2p.keygen();
      final r = await call(
        'POST',
        '$base/api/v1/p2p/enroll',
        token: srv.token,
        body: {'id': phone['id']},
      );
      expect(r.status, 200);
      expect(r.json['id'], srv.remote.id);

      final t = await dial(phone['secret'] as String);
      final via = 'http://${t.local}';
      // No token: loopback, but through the tunnel, so not authorized.
      final open = await call('GET', '$via/api/v1/ping');
      expect(open.status, 200);
      expect(open.json['authorized'], isFalse);
      final authed = await call('GET', '$via/api/v1/ping', token: srv.token);
      expect(authed.json['authorized'], isTrue);
      final pending = await call(
        'GET',
        '$via/api/v1/transfers/pending',
        token: srv.token,
      );
      expect(pending.status, 200);
      final noToken = await call('GET', '$via/api/v1/transfers/pending');
      expect(noToken.status, 401);
      expect(srv.clients.values.any((c) => c.ip == 'remote'), isTrue);
      expect(srv.remote.toJson()['connected'], isTrue);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'a key that did not enroll is refused, and unpairing revokes',
    () async {
      final base = 'http://127.0.0.1:${srv.port}';
      final phone = p2p.keygen(), stranger = p2p.keygen();
      await call(
        'POST',
        '$base/api/v1/p2p/enroll',
        token: srv.token,
        body: {'id': phone['id']},
      );
      final s = await dial(stranger['secret'] as String);
      await expectLater(
        call('GET', 'http://${s.local}/api/v1/ping'),
        throwsA(anything),
      );

      srv.resetPairing();
      for (var i = 0; i < 100 && srv.remote.toJson()['running'] == true; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(srv.remote.phone, isNull);
      expect(srv.remote.toJson()['running'], isFalse);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
