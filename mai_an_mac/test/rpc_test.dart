import 'package:mai_an_core/soulseek.dart'
    show SoulseekBlock, SoulseekBlockedException;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/rpc.dart';
import '../src/server.dart';
import '../src/ui_server.dart';
import 'helpers/memory_vault.dart';

late Directory tmp;
late CompanionServer srv;
late UiServer ui;
late String base;
late String uiBase;

Future<String> pair() async {
  final c = HttpClient();
  try {
    final r = await c.postUrl(Uri.parse('$base/api/v1/pair'));
    r.headers.contentType = ContentType.json;
    r.write(jsonEncode({'pin': srv.pin, 'device_name': 'Pixel 8'}));
    final resp = await r.close();
    final j = jsonDecode(await utf8.decodeStream(resp)) as Map;
    return j['token']! as String;
  } finally {
    c.close(force: true);
  }
}

Future<(int, Map<String, Object?>)> uiPost(
  String path,
  Map<String, Object?> body, {
  bool withHeader = true,
  String? origin,
}) async {
  final c = HttpClient();
  try {
    final r = await c.postUrl(Uri.parse('$uiBase$path'));
    if (withHeader) r.headers.set('x-maian', '1');
    if (origin != null) r.headers.set('origin', origin);
    r.headers.contentType = ContentType.json;
    r.write(jsonEncode(body));
    final resp = await r.close();
    final text = await utf8.decodeStream(resp);
    Map<String, Object?> parsed = const {};
    if (text.isNotEmpty) {
      try {
        final v = jsonDecode(text);
        if (v is Map) parsed = v.cast<String, Object?>();
      } catch (_) {}
    }
    return (resp.statusCode, parsed);
  } finally {
    c.close(force: true);
  }
}

class _PhoneWs {
  _PhoneWs._(this.ws) {
    ws.listen((d) {
      final f = jsonDecode(d as String) as Map<String, Object?>;
      if (f['t'] == 'watch') return;
      _frames.add(f);
    });
  }
  final WebSocket ws;
  final _frames = StreamController<Map<String, Object?>>();
  late final frames = StreamIterator(_frames.stream);

  static Future<_PhoneWs> connect(String token, {String name = 'Pixel%208'}) =>
      WebSocket.connect(
        '${base.replaceFirst('http', 'ws')}/api/v1/live',
        headers: {
          'authorization': 'Bearer $token',
          'x-device-name': name,
          'x-link-protocol': '3',
        },
      ).then(_PhoneWs._);

  Future<Map<String, Object?>> next() async {
    expect(await frames.moveNext().timeout(const Duration(seconds: 2)), isTrue);
    return frames.current;
  }

  void send(Map<String, Object?> f) => ws.add(jsonEncode(f));
}

Future<void> until(bool Function() cond) async {
  for (var i = 0; i < 100 && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(cond(), isTrue);
}

void main() {
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_rpc_');
    final home = MaiAnHome('${tmp.path}/home');
    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/recv');
    srv = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      pin: '4821',
      deviceName: 'Mac',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      downloadCredentialVault: MemoryVault(),
    );
    srv.notifier = (_, _) {};
    await srv.start();
    base = 'http://127.0.0.1:${srv.port}';
    ui = UiServer(srv, port: 0);
    await ui.start();
    uiBase = 'http://localhost:${ui.port}';
  });

  tearDown(() async {
    await ui.stop();
    await srv.stop();
    tmp.deleteSync(recursive: true);
  });

  test(
    'a phone job appears in the browser and Stop syncs to its remote host',
    () async {
      final token = await pair();
      final phone = Catalogue(sqlite3.openInMemory());
      addTearDown(phone.db.close);
      final phoneEngine = SyncEngine.attach(phone, deviceUid: 'phone-fixture');
      final jobs = DownloadJobs(phone);
      final host = Catalogue(sqlite3.openInMemory());
      addTearDown(host.db.close);
      final hostEngine = SyncEngine.attach(host, deviceUid: 'linux-fixture');
      final hostJobs = DownloadJobs(host);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final companion = RemoteStore((op, body) async {
        final request = await client.postUrl(
          Uri.parse('$base/api/v1/sync/$op'),
        );
        request.headers.set('authorization', 'Bearer $token');
        request.headers.set('x-link-protocol', '3');
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
        final response = await request.close();
        expect(response.statusCode, 200);
        return (jsonDecode(await utf8.decodeStream(response)) as Map)
            .cast<String, Object?>();
      });

      final job = jobs.enqueue(
        source: 'soulseek',
        targetDevice: 'linux-fixture',
        tier: 'mp3',
        items: const [
          SearchResult(
            source: 'soulseek',
            kind: SearchKind.track,
            id: 'peer|track',
            title: 'Fixture song',
            filename: 'peer/share/private.flac',
            peer: PeerOffer(username: 'fixture-peer'),
            size: 100,
          ),
        ],
      );
      await syncWith(EngineStore(phoneEngine), companion);

      Future<Map<String, Object?>> pageJob() async {
        final request = await client.getUrl(Uri.parse('$uiBase/api/state'));
        final response = await request.close();
        expect(response.statusCode, 200);
        final state = jsonDecode(await utf8.decodeStream(response)) as Map;
        return (state['download_jobs'] as List)
            .cast<Map<String, Object?>>()
            .singleWhere((j) => j['jobId'] == job.uid);
      }

      final shown = await pageJob();
      expect(shown, containsPair('phase', 'queued'));
      expect(shown, containsPair('title', 'Fixture song'));
      expect(shown['say'], containsPair('actionLabel', 'Stop'));
      expect(jsonEncode(shown), isNot(contains('peer/share/private.flac')));

      final (status, _) = await uiPost('/api/download-jobs/stop', {
        'jobId': job.uid,
      });
      expect(status, 200);
      expect(await pageJob(), containsPair('cancelRequested', true));

      hostEngine.apply(srv.home.sync.pull({}));
      expect(hostJobs.get(job.uid)?.cancelRequested, isTrue);
      expect(hostJobs.tryStart(job.uid), isFalse);
      srv.home.sync.apply(hostEngine.pull(srv.home.sync.vector()));
      await syncWith(EngineStore(phoneEngine), companion);
      expect(jobs.get(job.uid)?.phase, DownloadJobPhase.cancelled);
      expect(await pageJob(), containsPair('phase', 'cancelled'));
    },
  );

  test('before the Mac logs in to Soulseek it asks the phone; take over '
      'has the phone log out first (5.2 F10, D22)', () async {
    // No phone: nothing to ask, log in.
    var waited = 0;
    Future<void> floor() async => waited++;
    await srv.checkPhonesBeforeLogin(takeOver: false, waitFloor: floor);

    final token = await pair();
    final p = await _PhoneWs.connect(token);
    await p.next(); // Mac hello
    p.send({
      't': 'hello',
      'v': 2,
      'device': 'Pixel 8',
      'can': {'soulseek.state': 1, 'soulseek.release': 1},
    });
    await until(() => srv.live.supports('Pixel 8', 'soulseek.release'));
    srv.otherAppAnswer = const Duration(milliseconds: 300);

    // The phone is online: refused, nothing else asked.
    var check = srv.checkPhonesBeforeLogin(takeOver: false, waitFloor: floor);
    var req = await p.next();
    expect(req['m'], 'soulseek.state');
    p.send({
      't': 'result',
      'id': req['id'],
      'ok': true,
      'data': {'connected': true},
    });
    await expectLater(
      check,
      throwsA(
        isA<SoulseekBlockedException>()
            .having((e) => e.block, 'block', SoulseekBlock.inUseElsewhere)
            .having((e) => e.message, 'message', contains('Pixel 8')),
      ),
    );
    expect(waited, 0);

    // Take over: the phone is asked to log out, then the floor is waited.
    check = srv.checkPhonesBeforeLogin(takeOver: true, waitFloor: floor);
    req = await p.next();
    p.send({
      't': 'result',
      'id': req['id'],
      'ok': true,
      'data': {'connected': true},
    });
    req = await p.next();
    expect(req['m'], 'soulseek.release');
    expect(req['p'], {'by': 'Mac'});
    p.send({
      't': 'result',
      'id': req['id'],
      'ok': true,
      'data': {'connected': false},
    });
    await check;
    expect(waited, 1);

    // No answer in time is a no: log in.
    check = srv.checkPhonesBeforeLogin(takeOver: false, waitFloor: floor);
    req = await p.next();
    expect(req['m'], 'soulseek.state');
    await check;
    await p.ws.close();
  });

  test(
    'advertised capabilities appear in snapshot and update via can frame',
    () async {
      final token = await pair();
      final p = await _PhoneWs.connect(token);
      await p.next(); // Mac hello

      p.send({
        't': 'hello',
        'v': 2,
        'device': 'Pixel 8',
        'can': {'rpc.methods': 1, 'player.play': 1},
      });
      await until(() => srv.live.supports('Pixel 8', 'player.play'));
      expect(((await srv.snapshot())['live'] as Map)['can'], {
        'rpc.methods': 1,
        'player.play': 1,
      });

      p.send({
        't': 'can',
        'methods': {'rpc.methods': 1, 'player.play': 1, 'settings.manifest': 2},
      });
      await until(() => srv.live.supports('Pixel 8', 'settings.manifest'));
      expect(srv.live.capabilitiesOf('Pixel 8')['settings.manifest'], 2);
      await p.ws.close();
    },
  );

  test('UI /api/rpc/call dispatches call and maps result and errors', () async {
    final token = await pair();
    final p = await _PhoneWs.connect(token);
    await p.next(); // hello
    p.send({
      't': 'hello',
      'v': 2,
      'device': 'Pixel 8',
      'can': {'demo.echo': 1},
    });
    await until(() => srv.live.supports('Pixel 8', 'demo.echo'));

    // Success
    final callFuture = uiPost('/api/rpc/call', {
      'method': 'demo.echo',
      'params': {'x': 7},
    });
    final req = await p.next();
    expect(req['t'], 'call');
    expect(req['m'], 'demo.echo');
    expect(req['p'], {'x': 7});
    p.send({
      't': 'result',
      'id': req['id'],
      'ok': true,
      'data': {'y': 14},
    });

    final (status, body) = await callFuture;
    expect(status, 200);
    expect(body, {
      'ok': true,
      'data': {'y': 14},
    });

    // Structured conflict error maps to 409
    final conflictFuture = uiPost('/api/rpc/call', {'method': 'settings.set'});
    final req2 = await p.next();
    p.send({
      't': 'result',
      'id': req2['id'],
      'ok': false,
      'err': {
        'code': 'conflict',
        'message': 'Stale rev',
        'details': {'rev': 9},
      },
    });
    final (s2, b2) = await conflictFuture;
    expect(s2, 409);
    expect(b2['code'], 'conflict');
    expect(b2['error'], 'Stale rev');
    expect(b2['details'], {'rev': 9});

    // Cross-origin request is still forbidden.
    final (s3, _) = await uiPost('/api/rpc/call', {
      'method': 'demo.echo',
    }, origin: 'https://evil.example');
    expect(s3, 403);
    await p.ws.close();
  });

  test('timeout sends cancel frame; disconnect fails pending calls', () async {
    final token = await pair();
    final p = await _PhoneWs.connect(token);
    await p.next(); // hello
    p.send({
      't': 'hello',
      'v': 2,
      'device': 'Pixel 8',
      'can': {'slow': 1},
    });
    await until(() => srv.live.supports('Pixel 8', 'slow'));

    final timedOut = srv.rpcCall(
      'slow',
      const {},
      const Duration(milliseconds: 120),
    );
    final callFrame = await p.next();
    final cancelFrame = await p.next();
    expect(cancelFrame, {'t': 'cancel', 'id': callFrame['id']});
    final res = await timedOut;
    expect(res.ok, isFalse);
    expect(res.code, 'timeout');
    expect(res.httpStatus, 504);

    // Peer disconnect fails in-flight call immediately as offline.
    final pending = srv.rpcCall('slow', const {}, const Duration(seconds: 5));
    await p.next();
    await p.ws.close();
    final dropped = await pending;
    expect(dropped.ok, isFalse);
    expect(dropped.code, 'offline');
    expect(dropped.httpStatus, 503);
  });

  test(
    'event frames stream to /api/events SSE and /api/rpc/cancel forwards cancel',
    () async {
      final token = await pair();
      final p = await _PhoneWs.connect(token);
      await p.next(); // hello

      // Open SSE stream on UI server.
      final http = HttpClient();
      final req = await http.getUrl(Uri.parse('$uiBase/api/events'));
      final resp = await req.close();
      final rpcEvents = <Map<String, Object?>>[];
      final gotEvent = Completer<void>();
      var nextIsRpc = false;
      final sub = resp
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (line == 'event: rpc') {
              nextIsRpc = true;
            } else if (nextIsRpc && line.startsWith('data: ')) {
              nextIsRpc = false;
              rpcEvents.add(
                (jsonDecode(line.substring(6)) as Map).cast<String, Object?>(),
              );
              if (!gotEvent.isCompleted) gotEvent.complete();
            } else if (line.isEmpty) {
              nextIsRpc = false;
            }
          });

      await Future<void>.delayed(const Duration(milliseconds: 50));
      p.send({
        't': 'event',
        'sub': 's42',
        'data': {'hit': 'Alpha'},
      });
      await gotEvent.future.timeout(const Duration(seconds: 2));
      expect(rpcEvents.single, {
        'device': 'Pixel 8',
        'sub': 's42',
        'data': {'hit': 'Alpha'},
      });

      final (cs, cb) = await uiPost('/api/rpc/cancel', {'id': 's42'});
      expect(cs, 200);
      expect(cb['sent'], isTrue);
      expect(await p.next(), {'t': 'cancel', 'id': 's42'});

      await sub.cancel();
      http.close(force: true);
      await p.ws.close();
    },
  );

  test(
    'nowCommand uses RPC for protocol 2 phones and cmd/ack for protocol 1',
    () async {
      final token = await pair();

      // Protocol 2 phone advertising player.play
      final p2 = await _PhoneWs.connect(token);
      await p2.next(); // hello
      p2.send({
        't': 'hello',
        'v': 2,
        'device': 'Pixel 8',
        'can': {'player.play': 1},
      });
      await until(() => srv.live.supports('Pixel 8', 'player.play'));

      final f2 = srv.nowCommand({'op': 'play'});
      final frame2 = await p2.next();
      expect(frame2['t'], 'call');
      expect(frame2['m'], 'player.play');
      p2.send({'t': 'result', 'id': frame2['id'], 'ok': true});
      expect((await f2)['ok'], isTrue);
      await p2.ws.close();
      await until(() => !srv.live.up);

      // Protocol 1 phone (no can)
      final p1 = await _PhoneWs.connect(token);
      await p1.next(); // hello
      p1.send({'t': 'hello', 'v': 1, 'device': 'Pixel 8'});
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final f1 = srv.nowCommand({'op': 'play'});
      final frame1 = await p1.next();
      expect(frame1['t'], 'cmd');
      expect(frame1['op'], 'play');
      p1.send({'t': 'ack', 'id': frame1['id'], 'ok': true});
      expect((await f1)['ok'], isTrue);
      await p1.ws.close();
    },
  );

  test(
    'RPC blob store handles both phone↔Mac directions and enforces limits',
    () async {
      final token = await pair();
      final c = HttpClient();
      try {
        // Unauthenticated phone upload is rejected.
        final unauth = await c.postUrl(Uri.parse('$base/api/v1/rpc/blob'));
        unauth.headers.set('x-link-protocol', '3');
        unauth.add([1, 2, 3]);
        final unauthResp = await unauth.close();
        await unauthResp.drain<void>();
        expect(unauthResp.statusCode, 401);

        // Authenticated phone upload -> UI downloads by handle.
        final up = await c.postUrl(Uri.parse('$base/api/v1/rpc/blob'));
        up.headers.set('authorization', 'Bearer $token');
        up.headers.set('x-link-protocol', '3');
        up.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        final payload = utf8.encode('{"graph":[1,2,3]}');
        up.add(payload);
        final upResp = await up.close();
        expect(upResp.statusCode, 200);
        final meta = jsonDecode(await utf8.decodeStream(upResp)) as Map;
        final handle = meta['handle'] as String;
        expect(meta['bytes'], payload.length);

        final dl = await c.getUrl(
          Uri.parse('$uiBase/api/rpc/blob?handle=$handle'),
        );
        final dlResp = await dl.close();
        expect(dlResp.statusCode, 200);
        expect(await utf8.decodeStream(dlResp), '{"graph":[1,2,3]}');

        // UI stages blob -> phone fetches by handle.
        final uiUp = await c.postUrl(Uri.parse('$uiBase/api/rpc/blob'));
        uiUp.headers.set('x-maian', '1');
        uiUp.headers.set(HttpHeaders.contentTypeHeader, 'image/jpeg');
        uiUp.add([0xFF, 0xD8, 0xFF, 0xE0]);
        final uiUpResp = await uiUp.close();
        expect(uiUpResp.statusCode, 200);
        final uiMeta = jsonDecode(await utf8.decodeStream(uiUpResp)) as Map;
        final h2 = uiMeta['handle'] as String;

        final phoneDl = await c.getUrl(
          Uri.parse('$base/api/v1/rpc/blob?handle=$h2'),
        );
        phoneDl.headers.set('authorization', 'Bearer $token');
        phoneDl.headers.set('x-link-protocol', '3');
        final phoneDlResp = await phoneDl.close();
        expect(phoneDlResp.statusCode, 200);
        final got = <int>[];
        await for (final chunk in phoneDlResp) {
          got.addAll(chunk);
        }
        expect(got, [0xFF, 0xD8, 0xFF, 0xE0]);
      } finally {
        c.close(force: true);
      }

      // Unit check: LRU eviction & TTL expiry on RpcBlobStore.
      var clock = DateTime(2026, 12, 2, 12, 0);
      final store = RpcBlobStore(
        maxTotalBytes: 10,
        maxBlobBytes: 6,
        ttl: const Duration(minutes: 5),
        now: () => clock,
      );
      final b1 = store.put(Uint8List.fromList([1, 2, 3, 4, 5, 6]));
      final b2 = store.put(Uint8List.fromList([7, 8, 9, 10, 11]));
      expect(store.get(b1.handle), isNull); // evicted by maxTotalBytes
      expect(store.get(b2.handle), isNotNull);
      clock = clock.add(const Duration(minutes: 6));
      expect(store.get(b2.handle), isNull); // expired by TTL
    },
  );
}
