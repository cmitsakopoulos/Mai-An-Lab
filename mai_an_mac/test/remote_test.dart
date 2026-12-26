import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/household_logins.dart';
import 'package:test/test.dart';

import '../src/download_credentials.dart';
import '../src/home.dart';
import '../src/os/os.dart';
import '../src/p2p_host.dart';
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
    '${HostOs.current.sharedLib('maian_p2p')}';

Future<({int status, Map<String, Object?> json})> call(
  String method,
  String url, {
  String? token,
  Object? body,
}) async {
  final c = HttpClient();
  try {
    final r = await c.openUrl(method, Uri.parse(url));
    r.headers.set('x-link-protocol', '$linkProtocol');
    if (token != null) r.headers.set('authorization', 'Bearer $token');
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      r.headers.contentType = ContentType.json;
      r.contentLength = bytes.length;
      r.add(bytes);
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
      settings: Settings.load(home)..set('receive_dir', '${tmp.path}/recv'),
      port: 0,
      pin: '1234',
      // As the real server: loopback is trusted, for the USB cable.
      trustLoopback: true,
      beaconUdpPort: 0,
      beaconTargets: const [],
      p2p: true,
      p2pLibraries: [lib],
      downloadCredentialVault: OwnerCredentialFiles(
        Directory('${home.root.path}/fixture-vault'),
      ),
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

  test(
    'the household key trades over the tunnel with a current key only',
    () async {
      final phone = p2p.keygen();
      final token = srv.keys.issue(name: 'fixture phone');
      final owner = srv.keys.check(token)!['id'] as String;
      final enroll = await call(
        'POST',
        'http://127.0.0.1:${srv.port}/api/v1/p2p/enroll',
        token: token,
        body: {'id': phone['id']},
      );
      expect(enroll.status, 200);
      final tunnel = await dial(phone['secret'] as String);
      final url = 'http://${tunnel.local}/api/v1/household-key';
      final mine = HouseholdKey.generate();
      final body = {'key': mine.wrapFor(token)};
      for (final key in [null, srv.token, 'never-paired']) {
        expect((await call('POST', url, token: key, body: body)).status, 401);
      }
      final accepted = await call('POST', url, token: token, body: body);
      if (!srv.providersAllowed) {
        expect(accepted.status, 403);
      } else {
        expect(accepted.status, 200);
        expect(
          HouseholdKey.unwrap(accepted.json['key'], token)!.id,
          mine.id,
        );
      }
      srv.keys.remove(owner);
      expect((await call('POST', url, token: token, body: body)).status, 401);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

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
    // 5.3 direct first: where to dial it, for authorised phones only.
    expect((ping.json['p2p'] as Map)['addrs'], isA<List>());
    final stranger = await call('GET', '$base/api/v1/ping', token: 'nope');
    expect(stranger.json['p2p'], isNull);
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
    '5.1: the tunnel reports its paths as they change, then ends',
    () async {
      final base = 'http://127.0.0.1:${srv.port}';
      final phone = p2p.keygen();
      await call(
        'POST',
        '$base/api/v1/p2p/enroll',
        token: srv.token,
        body: {'id': phone['id']},
      );
      final t = await dial(phone['secret'] as String);
      expect(p2p.hasEvents, isTrue);
      final seen = <Map<String, Object?>>[];
      final done = Completer<void>();
      t.events().listen(seen.add, onDone: done.complete);
      // Traffic makes iroh connect; the events follow.
      await call('GET', 'http://${t.local}/api/v1/ping');
      for (var i = 0; i < 100; i++) {
        if (seen.any((e) => e['kind'] == 'conn.up')) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final up = seen.firstWhere((e) => e['kind'] == 'conn.up');
      expect(up['peer'], srv.remote.id);
      expect(up['at'], isA<int>());
      expect(['direct', 'relay'], contains(up['path']));
      await t.networkChanged();
      await t.stop();
      await done.future.timeout(const Duration(seconds: 25));
      expect(seen.any((e) => e['kind'] == 'net.change'), isTrue);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'a key that did not enroll is refused, and unpairing revokes',
    () async {
      final base = 'http://127.0.0.1:${srv.port}';
      final phone = p2p.keygen(), stranger = p2p.keygen();
      final enrolled = await call(
        'POST',
        '$base/api/v1/p2p/enroll',
        token: srv.token,
        body: {'id': phone['id']},
      );
      expect(enrolled.status, 200);
      final s = await dial(stranger['secret'] as String);
      await expectLater(
        call('GET', 'http://${s.local}/api/v1/ping'),
        throwsA(anything),
      );
      expect(srv.remote.toJson()['error'], contains('refused unpaired key'));

      srv.resetPairing();
      for (var i = 0; i < 100 && srv.remote.toJson()['running'] == true; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(srv.remote.phone, isNull);
      expect(srv.remote.toJson()['running'], isFalse);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  group('QR pairing', () {
    Future<(P2pPairCode, P2pTunnel)> scan() async {
      final shown = await srv.remote.openPairing('Studio Mac');
      final code = P2pPairCode.parse(shown['text']! as String)!;
      expect(code.id, srv.remote.id);
      expect(code.name, 'Studio Mac');
      expect(shown['svg'], startsWith('<svg'));
      final t = await dial(p2p.keygen()['secret'] as String);
      return (code, t);
    }

    test(
      'the code pairs a new key from anywhere, once',
      () async {
        final (code, t) = await scan();
        // Before pairing, the key reaches only the pairing socket: no
        // HTTP, so no PIN to guess from the internet.
        await expectLater(
          call('POST', 'http://${t.local}/api/v1/pair', body: {'pin': '1234'}),
          throwsA(anything),
        );
        final r = await p2pPair(
          t.localPort!,
          secret: code.secret,
          deviceName: 'Pixel 8',
        );
        final token = r['token']! as String;
        final paired = srv.keys.check(token);
        expect(paired, containsPair('name', 'Pixel 8'));
        expect(paired, containsPair('kind', 'phone'));
        expect(r['server_name'], srv.deviceName);
        expect(r['id'], srv.remote.id);
        expect(srv.remote.phone, t.id);
        expect(srv.remote.pairing, isNull);
        // The same connection now reaches the server, with the token.
        final ping = await call(
          'GET',
          'http://${t.local}/api/v1/ping',
          token: token,
        );
        expect(ping.json['authorized'], isTrue);
        // Single use: the code is gone.
        await expectLater(
          p2pPair(t.localPort!, secret: code.secret, deviceName: 'again'),
          throwsA(anything),
        );
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );

    test(
      'wrong secrets are refused; five withdraw the code',
      () async {
        final (code, t) = await scan();
        for (var i = 0; i < P2pHost.maxPairingFailures; i++) {
          await expectLater(
            p2pPair(t.localPort!, secret: 'f' * 32, deviceName: 'x'),
            throwsA(isA<P2pError>()),
          );
        }
        expect(srv.remote.pairing, isNull);
        expect(srv.remote.phone, isNull);
        expect(code.secret, hasLength(32));
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );

    test('codes that are not ours are ignored', () {
      expect(P2pPairCode.parse('https://example.com'), isNull);
      expect(
        P2pPairCode.parse('maian://pair?v=2&id=${'a' * 64}&s=${'b' * 32}'),
        isNull,
      );
      expect(
        P2pPairCode.parse('maian://pair?v=1&id=xyz&s=${'b' * 32}'),
        isNull,
      );
      expect(
        P2pPairCode.parse(
          'maian://pair?v=1&id=${'a' * 64}&s=${'b' * 32}',
        )?.name,
        isNull,
      );
    });
  });

  // A6: a self-hosted iroh-relay on loopback. Install iroh-relay 1.5.0
  // with the server feature, or point MAIAN_RELAY_BIN at that binary.
  group('self-hosted relay', () {
    final bin =
        Platform.environment['MAIAN_RELAY_BIN'] ??
        '${Platform.environment['HOME']}/.cargo/bin/iroh-relay';
    late String url;
    Process? relay;

    setUp(() async {
      if (!File(bin).existsSync()) return;
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final address = '127.0.0.1:${socket.port}';
      final config = await File(
        '${tmp.path}/relay.toml',
      ).writeAsString('http_bind_addr = "$address"\nenable_metrics = false\n');
      await socket.close();
      url = 'http://$address';
      relay = await Process.start(bin, ['--dev', '--config-path', config.path]);
      relay!.stdout.drain<void>();
      relay!.stderr.drain<void>();
      for (var i = 0; i < 100; i++) {
        try {
          await P2pHost.probeRelay(url, timeout: const Duration(seconds: 1));
          return;
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      fail('iroh-relay failed to start at $url');
    });

    tearDown(() async {
      relay?.kill();
      await relay?.exitCode;
      relay = null;
    });

    test('a bad or silent relay is refused, and nothing changes', () async {
      await expectLater(
        srv.remote.setRelay('relay.example.com'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        srv.remote.setRelay('http://127.0.0.1:9'),
        throwsA(isA<StateError>()),
      );
      expect(srv.remote.relay, isNull);
    });

    test(
      'the phone finds the Mac through it alone',
      () async {
        await srv.remote.setRelay('$url/');
        expect(srv.remote.relay, url);
        final base = 'http://127.0.0.1:${srv.port}';
        final ping = await call('GET', '$base/api/v1/ping', token: srv.token);
        expect((ping.json['p2p'] as Map)['relay'], url);
        final code = P2pPairCode.parse(
          (await srv.remote.openPairing('Studio Mac'))['text']! as String,
        )!;
        expect(code.relay, url);
        await srv.remote.closePairing();

        final phone = p2p.keygen();
        final r = await call(
          'POST',
          '$base/api/v1/p2p/enroll',
          token: srv.token,
          body: {'id': phone['id']},
        );
        expect(r.json['relay'], url);
        final t = await p2p.start({
          'secret': phone['secret'],
          'dial': srv.remote.id,
          'relay': url,
        });
        tunnels.add(t);
        final authed = await call(
          'GET',
          'http://${t.local}/api/v1/ping',
          token: srv.token,
        );
        expect(authed.json['authorized'], isTrue);
        expect(t.status()['home_relay'], '$url/');
        expect(srv.remote.toJson()['home_relay'], '$url/');

        await srv.remote.setRelay('');
        expect(srv.remote.relay, isNull);
        expect(srv.remote.toJson()['running'], isTrue);
      },
      skip: File(bin).existsSync() ? null : 'needs iroh-relay ($bin)',
      timeout: const Timeout(Duration(seconds: 90)),
    );

    test(
      'a relay that goes down is noticed while the phone is away (A7)',
      () async {
        await srv.remote.setRelay(url);
        final phone = p2p.keygen();
        await srv.remote.enroll(phone['id']! as String);
        Map<String, Object?>? check() =>
            srv.remote.toJson()['relay_check'] as Map<String, Object?>?;
        check();
        for (var i = 0; i < 100 && check() == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(check(), containsPair('ok', true));
        expect(check(), containsPair('url', url));

        relay!.kill();
        await relay!.exitCode;
        relay = null;
        // Not again within the minute; then it finds the relay gone.
        expect(check(), containsPair('ok', true));
        srv.remote.debugAge(P2pHost.relayCheckEvery);
        check();
        for (var i = 0; i < 200 && check()?['ok'] != false; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(check(), containsPair('ok', false));
        expect('${check()!['error']}', contains('No relay answers at $url'));
      },
      skip: File(bin).existsSync() ? null : 'needs iroh-relay ($bin)',
      timeout: const Timeout(Duration(seconds: 60)),
    );
  });
}
