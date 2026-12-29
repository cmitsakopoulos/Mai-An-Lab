import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/live_link.dart';
import '../src/os/power_watch.dart';
import '../src/phone_away.dart';
import '../src/server.dart';
import '../src/ui_server.dart';
import 'seed_library.dart';

/// Companion v3: the live link. The phone opens one WebSocket; the Mac pokes
/// it the moment a transfer, a playlist edit or an update is waiting.

late Directory tmp;
late CompanionServer srv;
late String base;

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

/// A phone's socket, with its frames collected. `watch` frames (is a page
/// open?) are kept apart, in [watches], so tests of the rest skip them.
class Phone {
  Phone._(this.ws) {
    ws.listen((d) {
      final f = jsonDecode(d as String) as Map<String, Object?>;
      if (f['t'] == 'watch') {
        watches.add(f['on'] == true);
      } else {
        _frames.add(f);
      }
    }, onDone: () => closed.complete(ws.closeCode));
  }
  final WebSocket ws;
  final watches = <bool>[];
  final _frames = StreamController<Map<String, Object?>>();
  late final frames = StreamIterator(_frames.stream);
  final closed = Completer<int?>();

  static Future<Phone> connect(String token, {String name = 'Pixel%208'}) =>
      WebSocket.connect(
        '${base.replaceFirst('http', 'ws')}/api/v1/live',
        headers: {
          'authorization': 'Bearer $token',
          'x-device-name': name,
          'x-link-protocol': '3',
        },
      ).then(Phone._);

  Future<Map<String, Object?>> next() async {
    final ok = await frames.moveNext().timeout(const Duration(seconds: 2));
    expect(ok, isTrue);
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
    tmp = Directory.systemTemp.createTempSync('maian_live_');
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
    );
    srv.notifier = (_, _) {};
    await srv.start();
    base = 'http://127.0.0.1:${srv.port}';
  });

  tearDown(() async {
    await srv.stop();
    tmp.deleteSync(recursive: true);
  });

  test('ping offers the link only to a paired phone', () async {
    final token = await pair();
    Future<Map> ping([String? t]) async {
      final c = HttpClient();
      try {
        final r = await c.getUrl(Uri.parse('$base/api/v1/ping'));
        if (t != null) r.headers.set('authorization', 'Bearer $t');
        return jsonDecode(await utf8.decodeStream(await r.close())) as Map;
      } finally {
        c.close(force: true);
      }
    }

    expect((await ping(token))['live'], LiveLink.version);
    expect((await ping()).containsKey('live'), isFalse);
  });

  test('no token, no socket; a plain GET is refused', () async {
    await expectLater(
      WebSocket.connect('${base.replaceFirst('http', 'ws')}/api/v1/live'),
      throwsA(isA<WebSocketException>()),
    );
    await expectLater(
      WebSocket.connect(
        '${base.replaceFirst('http', 'ws')}/api/v1/live',
        headers: {'authorization': 'Bearer nope'},
      ),
      throwsA(isA<WebSocketException>()),
    );
    final token = await pair();
    final c = HttpClient();
    try {
      final r = await c.getUrl(Uri.parse('$base/api/v1/live'));
      r.headers.set('authorization', 'Bearer $token');
      r.headers.set('x-link-protocol', '3');
      final resp = await r.close();
      await resp.drain<void>();
      expect(resp.statusCode, 400);
    } finally {
      c.close(force: true);
    }
    expect(srv.live.up, isFalse);
  });

  test('hello, then the page sees the link up', () async {
    final token = await pair();
    final p = await Phone.connect(token);
    expect(await p.next(), {'t': 'hello', 'v': LiveLink.version});
    final live = (await srv.snapshot())['live'] as Map;
    expect(live['up'], isTrue);
    expect(live['devices'], ['Pixel 8']);
    expect(live['since'], isA<int>());
    p.send({'t': 'ping'});
    expect(await p.next(), {'t': 'pong'});
    await p.ws.close();
    await until(() => !srv.live.up);
    expect(((await srv.snapshot())['live'] as Map)['up'], isFalse);
  });

  test(
    'a phone just back is waited for until it says what it can do',
    () async {
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next(); // hello
      expect(srv.live.up, isTrue);
      expect(srv.live.ready, isFalse);
      // Over mobile data the phone's hello comes well after its socket.
      var back = false;
      final wait = srv.phoneBack('a song').then((name) {
        back = true;
        return name;
      });
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(back, isFalse);
      p.send({
        't': 'hello',
        'v': 2,
        'can': {'file.range': 2},
      });
      expect(await wait, 'Pixel 8');
      expect(srv.live.capabilitiesOf('Pixel 8'), {'file.range': 2});
      // From then on, at once; also over a socket that takes the place of it.
      final sw = Stopwatch()..start();
      expect(await srv.phoneBack('another'), 'Pixel 8');
      final q = await Phone.connect(token);
      await q.next();
      expect(srv.live.ready, isTrue);
      expect(await srv.phoneBack('another'), 'Pixel 8');
      expect(sw.elapsedMilliseconds, lessThan(1000));
      await p.ws.close();
      await q.ws.close();
    },
  );

  test('a song skipped while the phone converts it is called off', () async {
    final token = await pair();
    seedPhone(srv.home, {
      'rev': 'r',
      'epoch': 'e',
      'seq': 1,
      'loc': 'pixel',
      'playlists': const <Object>[],
      'tracks': [
        {'p': '/sdcard/Isobel.flac', 't': 'Isobel', 'f': 'flac', 'u': 's1'},
      ],
      'songs': [
        {'u': 's1', 'rev': 1, 'd': 200, 'title': 'Isobel', 'artist': 'Björk'},
      ],
    });
    final p = await Phone.connect(token);
    await p.next();
    p.send({
      't': 'hello',
      'v': 2,
      'metered': true,
      'can': {'file.range': 2},
    });
    await until(() => srv.live.ready);
    const ref = '/sdcard/Isobel.flac';
    final waiting = srv.playback.prepare(ref, can: {'flac', 'aac'});
    final asked = await p.next();
    expect(asked['m'], 'file.range');
    srv.playback.drop([ref]);
    expect(await p.next(), {'t': 'cancel', 'id': asked['id']});
    expect(
      await waiting.timeout(const Duration(seconds: 2)),
      containsPair('dropped', true),
    );
    await p.ws.close();
  });

  test('a phone whose hello stays out is not waited for long', () async {
    final token = await pair();
    final p = await Phone.connect(token);
    await p.next();
    final wait = srv.phoneBack(
      'a song',
      greeting: const Duration(milliseconds: 200),
    );
    expect(await wait.timeout(const Duration(seconds: 2)), 'Pixel 8');
    // Gone before its hello, and nothing to wake it with.
    final gone = srv.phoneBack('a song', max: const Duration(seconds: 1));
    await p.ws.close();
    expect(await gone.timeout(const Duration(seconds: 3)), isNull);
  });

  test('queued tracks and playlist edits poke the phone', () async {
    final token = await pair();
    final p = await Phone.connect(token);
    await p.next(); // hello
    final f = File('${tmp.path}/song.flac')..writeAsBytesSync([1, 2, 3]);
    final sw = Stopwatch()..start();
    await srv.queueTracks(
      [
        {'path': f.path, 'title': 'Song'},
      ],
      quality: 'original',
      precomputeDsp: false,
    );
    expect(await p.next(), {'t': 'poke', 'what': 'transfers'});
    expect(sw.elapsedMilliseconds, lessThan(1000));

    seedPhone(srv.home, {
      'playlists': [
        {'id': 1, 'name': 'Road trip', 'paths': <String>[]},
      ],
      'tracks': [
        {'p': '/m/a.flac', 't': 'Alpha'},
      ],
    });
    srv.library.enqueue({
      'op': 'add',
      'playlist': 1,
      'paths': ['/m/a.flac'],
    });
    expect(await p.next(), {'t': 'poke', 'what': 'library'});
    await p.ws.close();
  });

  test('a second socket from the same phone replaces the first', () async {
    srv.live.handoff = const Duration(milliseconds: 200);
    final token = await pair();
    final a = await Phone.connect(token);
    await a.next();
    final b = await Phone.connect(token);
    await b.next();
    // The old one closes once the handoff is over.
    expect(await a.closed.future.timeout(const Duration(seconds: 2)), 4000);
    expect(srv.live.peers.length, 1);
    // The replaced socket closing doesn't take the new one down.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(srv.live.up, isTrue);
    srv.live.poke('library');
    expect(await b.next(), {'t': 'poke', 'what': 'library'});
    await b.ws.close();
  });

  test('an iPhone says it sleeps when locked; an Android phone does not '
      '(5.3)', () async {
    final token = await pair();
    final a = await Phone.connect(token);
    await a.next();
    a.send({
      't': 'hello',
      'v': 2,
      'can': {'file.range': 1},
    });
    await until(() => srv.live.supports('Pixel 8', 'file.range'));
    expect(srv.live.peers.single.sleeps, isFalse);
    a.send({
      't': 'hello',
      'v': 2,
      'can': {'file.range': 1},
      'sleeps': true,
    });
    await until(() => srv.live.peers.single.sleeps);
    // A new socket carries it over until its own hello says.
    final b = await Phone.connect(token);
    await b.next();
    expect(srv.live.peers.single.sleeps, isTrue);
    await a.ws.close();
    await b.ws.close();
  });

  test('a phone says its network is metered: in its hello and in net '
      'frames, carried to a new socket (5.3)', () async {
    final token = await pair();
    final a = await Phone.connect(token);
    await a.next();
    a.send({
      't': 'hello',
      'v': 2,
      'metered': true,
      'reach': {'v4': true, 'strict': true},
    });
    await until(() => srv.live.peers.single.metered);
    expect(srv.phoneNet.metered, isTrue);
    expect(srv.live.peers.single.reach, {'v4': true, 'strict': true});
    a.send({
      't': 'net',
      'metered': false,
      'reach': {'v4': true, 'v6': true},
    });
    await until(() => !srv.live.peers.single.metered);
    expect(srv.live.peers.single.reach, {'v4': true, 'v6': true});
    a.send({'t': 'net', 'metered': true});
    await until(() => srv.live.peers.single.metered);
    final b = await Phone.connect(token);
    await b.next();
    expect(srv.live.peers.single.metered, isTrue);
    expect(srv.live.peers.single.reach, isNotNull);
    await a.ws.close();
    await b.ws.close();
  });

  test('a phone moving to another path: a call asked over the old socket '
      'is still answered there, and the page never sees it leave', () async {
    final token = await pair();
    final a = await Phone.connect(token);
    await a.next();
    a.send({
      't': 'hello',
      'v': 2,
      'can': {'x.y': 1},
    });
    await until(() => srv.live.supports('Pixel 8', 'x.y'));
    final call = srv.live.call(
      'Pixel 8',
      'x.y',
      const {},
      const Duration(seconds: 10),
    );
    final asked = await a.next();
    expect(asked['t'], 'call');
    final b = await Phone.connect(token);
    await b.next();
    // What the phone offers carries over before the new hello.
    expect(srv.live.supports('Pixel 8', 'x.y'), isTrue);
    a.send({'t': 'result', 'id': asked['id'], 'ok': true, 'data': 7});
    final r = await call.timeout(const Duration(seconds: 1));
    expect(r.ok, isTrue);
    expect(r.data, 7);
    // The phone closes the old one itself: nobody is told it left.
    await a.ws.close(1000, 'moving');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(srv.live.up, isTrue);
    expect(srv.away.last, isNull);
    await b.ws.close();
  });

  test('a call left on a replaced socket fails when it closes', () async {
    srv.live.handoff = const Duration(milliseconds: 200);
    final token = await pair();
    final a = await Phone.connect(token);
    await a.next();
    final call = srv.live.call(
      'Pixel 8',
      'x.y',
      const {},
      const Duration(seconds: 10),
    );
    expect((await a.next())['t'], 'call');
    final b = await Phone.connect(token);
    await b.next();
    final r = await call.timeout(const Duration(seconds: 2));
    expect(r.ok, isFalse);
    expect(r.code, 'offline');
    await b.ws.close();
  });

  test('a pairing reset drops the socket', () async {
    final token = await pair();
    final p = await Phone.connect(token);
    await p.next();
    srv.resetPairing();
    await p.closed.future.timeout(const Duration(seconds: 2));
    expect(srv.live.up, isFalse);
  });

  test('going to sleep tells the phone, locking the screen does not', () async {
    final power = StreamController<PowerEvent>();
    addTearDown(power.close);
    await srv.stop();
    srv = CompanionServer(
      home: srv.home,
      settings: srv.settings,
      port: 0,
      pin: '4821',
      deviceName: 'Mac',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..powerEvents = () => power.stream;
    srv.notifier = (_, _) {};
    await srv.start();
    base = 'http://127.0.0.1:${srv.port}';
    final p = await Phone.connect(await pair());
    await p.next();
    power.add(PowerEvent.lock);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(srv.live.up, isTrue);
    power.add(PowerEvent.sleep);
    expect(await p.closed.future.timeout(const Duration(seconds: 2)), 1000);
    expect(p.ws.closeReason, 'sleep');
    // It didn't sleep after all, or woke: the phone is welcome.
    final again = await Phone.connect(await pair());
    await again.next();
    expect(srv.live.up, isTrue);
    await again.ws.close();
  });

  test('quitting says so', () async {
    final p = await Phone.connect(await pair());
    await p.next();
    await srv.stop();
    await p.closed.future.timeout(const Duration(seconds: 2));
    expect(p.ws.closeReason, 'quit');
  });

  test('logind: about to sleep, not waking up', () {
    const at =
        '/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep';
    expect(PowerWatch.parseLogind('$at (true,)'), PowerEvent.sleep);
    expect(PowerWatch.parseLogind('$at (false,)'), isNull);
    expect(PowerWatch.parseLogind('The name org.freedesktop.login1'), isNull);
  });

  test('an open socket keeps the phone connected', () async {
    final token = await pair();
    final p = await Phone.connect(token);
    await p.next();
    final c = srv.clients.values.single;
    c.lastSeen = DateTime.now().subtract(const Duration(minutes: 5));
    // The 5 s tick refreshes it while the socket is open.
    await Future<void>.delayed(const Duration(milliseconds: 5200));
    expect(DateTime.now().difference(c.lastSeen).inSeconds, lessThan(6));
    await p.ws.close();
  });

  group('why the phone left (A7)', () {
    test('a goodbye with a reason is kept, and cleared on return', () async {
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next();
      await p.ws.close(1000, 'reachable-off:battery');
      await until(() => srv.away.last != null);
      expect(srv.away.last!['why'], 'reachable-off:battery');
      expect(srv.away.last!['device'], 'Pixel 8');
      expect(srv.away.last!['via'], '127.0.0.1');
      final s = await srv.snapshot();
      final a = s['away']! as Map;
      expect(a['code'], 'off');
      expect(a['title'], 'Stay reachable turned itself off');
      expect('${a['detail']}', contains('battery ran low'));
      // It survives a restart of the Mac.
      expect(PhoneAway(srv.settings).last!['why'], 'reachable-off:battery');
      final back = await Phone.connect(token);
      await back.next();
      expect(srv.away.last, isNull);
      expect((await srv.snapshot())['away'], isNull);
      await back.ws.close();
    });

    test('a link that drops without a goodbye was lost', () async {
      final token = await pair();
      // A WebSocket by hand, so it can vanish with no close frame.
      final sock = await Socket.connect('127.0.0.1', srv.port);
      sock.write(
        'GET /api/v1/live HTTP/1.1\r\n'
        'Host: 127.0.0.1\r\n'
        'Upgrade: websocket\r\nConnection: Upgrade\r\n'
        'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
        'Sec-WebSocket-Version: 13\r\n'
        'Authorization: Bearer $token\r\n'
        'X-Device-Name: Pixel%208\r\nX-Link-Protocol: 3\r\n\r\n',
      );
      final got = StringBuffer();
      final sub = sock.listen((d) => got.write(latin1.decode(d)));
      await until(() => got.toString().contains('\r\n\r\n'));
      expect(got.toString(), startsWith('HTTP/1.1 101'));
      await until(() => srv.live.up);
      await sub.cancel();
      sock.destroy();
      await until(() => srv.away.last != null);
      expect(srv.away.last!['why'], 'lost');
      expect(srv.away.explain()!['code'], 'lost');
    });

    test('the words for each reason', () {
      expect(
        PhoneAway.describe('background').$2,
        'Mai An is closed on the phone',
      );
      expect(PhoneAway.describe('idle').$1, 'off');
      expect(PhoneAway.describe('resting').$1, 'off');
      expect(PhoneAway.describe('resting').$2, contains('battery'));
      expect(
        PhoneAway.describe('sync-off').$2,
        contains('Companion Sync is off'),
      );
      expect(PhoneAway.describe('unpaired').$1, 'unpaired');
      expect(
        PhoneAway.describe('reachable-off:timer').$3,
        contains('timer ran out'),
      );
      expect(
        PhoneAway.describe('reachable-off:you').$2,
        'Stay reachable was turned off on the phone',
      );
      expect(PhoneAway.describe('Bye').$1, 'closed');
    });

    test('a pairing reset forgets it', () async {
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next();
      await p.ws.close(1000, 'background');
      await until(() => srv.away.last != null);
      srv.resetPairing();
      expect(srv.away.last, isNull);
    });
  });

  group('now playing', () {
    late UiServer ui;
    late String ubase;
    setUp(() async {
      ui = UiServer(srv, port: 0);
      await ui.start();
      ubase = 'http://127.0.0.1:${ui.port}';
    });
    tearDown(() => ui.stop());

    Future<(int, Map)> page(String path, Map body) async {
      final c = HttpClient();
      try {
        final r = await c.postUrl(Uri.parse('$ubase$path'));
        r.headers.set('x-maian', '1');
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(body));
        final resp = await r.close();
        final t = await utf8.decodeStream(resp);
        return (resp.statusCode, t.startsWith('{') ? jsonDecode(t) as Map : {});
      } finally {
        c.close(force: true);
      }
    }

    Map<String, Object?> frame({bool playing = true, String? art}) => {
      't': 'now',
      'path': '/m/a.flac',
      'title': 'Teardrop',
      'artist': 'Massive Attack',
      'album': 'Mezzanine',
      'dur': 330000,
      'pos': 84000,
      'playing': playing,
      'shuffle': false,
      'repeat': 'all',
      'art': art,
      'at': 0,
    };

    test('the phone hears whether a page is open', () async {
      srv.unwatchDelay = const Duration(milliseconds: 100);
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next(); // hello
      await until(() => p.watches.isNotEmpty);
      expect(p.watches, [false], reason: 'no page open yet');
      final c = HttpClient();
      final req = await c.getUrl(Uri.parse('$ubase/api/events'));
      final resp = await req.close();
      final sub = resp.listen((_) {});
      await until(() => p.watches.length == 2);
      expect(p.watches.last, isTrue);
      expect(srv.live.watched, isTrue);
      // The page goes: told after the delay, not at once.
      await sub.cancel();
      c.close(force: true);
      await until(() => p.watches.length == 3);
      expect(p.watches.last, isFalse);
      await p.ws.close();
    });

    test('the frame shows on the page; gone with the link', () async {
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next();
      p.send(frame());
      await until(() => srv.nowPlaying != null);
      final now = (await srv.snapshot())['now'] as Map;
      expect(now['title'], 'Teardrop');
      expect(now['device'], 'Pixel 8');
      expect(now['repeat'], 'all');
      expect(now['playing'], isTrue);
      expect(now['age'], isA<int>());
      expect(now.containsKey('stream'), isFalse);
      // How a streamed song does comes along (5.3), and nothing unknown.
      p.send({
        ...frame(),
        'optimised': true,
        'label': 'Opus 256',
        'loading': true,
        'stream': {
          'stage': 'converting',
          'words': 'Making…',
          'file': 'FLAC 24/96',
          'odd': 1,
        },
      });
      await until(() => srv.nowPlaying?['stream'] != null);
      final streamed = (await srv.snapshot())['now'] as Map;
      expect(streamed['stream'], {
        'stage': 'converting',
        'words': 'Making…',
        'file': 'FLAC 24/96',
      });
      expect(streamed['label'], 'Opus 256');
      expect((streamed['optimised'], streamed['loading']), (true, true));
      p.send({
        ...frame(),
        'stream': {'stage': 'unheard of'},
      });
      await until(() => srv.nowPlaying?['optimised'] == null);
      expect(srv.nowPlaying!.containsKey('stream'), isFalse);
      // Nothing loaded: no bar.
      p.send({'t': 'now', 'path': null});
      await until(() => srv.nowPlaying == null);
      p.send(frame());
      await until(() => srv.nowPlaying != null);
      await p.ws.close();
      await until(() => srv.nowPlaying == null);
    });

    test('a command from the page reaches the phone and is acked', () async {
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next();
      p.send(frame());
      await until(() => srv.nowPlaying != null);
      final reply = page('/api/now/cmd', {'op': 'seek', 'ms': 12000});
      final cmd = await p.next();
      expect(cmd['t'], 'cmd');
      expect(cmd['op'], 'seek');
      expect(cmd['ms'], 12000);
      p.send({'t': 'ack', 'id': cmd['id'], 'ok': true});
      expect((await reply).$1, 200);

      final refused = page('/api/now/cmd', {'op': 'next'});
      final c2 = await p.next();
      p.send({'t': 'ack', 'id': c2['id'], 'ok': false, 'error': 'Nope'});
      final (s2, j2) = await refused;
      expect(s2, 409);
      expect(j2['error'], 'Nope');

      final (s3, _) = await page('/api/now/cmd', {'op': 'format_disk'});
      expect(s3, 400);
      await p.ws.close();
    });

    test('no answer, or no phone: an error, never queued', () async {
      var (s, j) = await page('/api/now/cmd', {'op': 'toggle'});
      expect(s, 409);
      expect(j['error'], 'The phone is not live');
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next();
      final r = await srv.live.command('Pixel 8', {
        'op': 'toggle',
      }, timeout: const Duration(milliseconds: 200));
      expect(r, {'ok': false, 'error': 'The phone did not answer'});
      await p.ws.close();
    });

    test('the cover: token needed, an image only, served by key', () async {
      final token = await pair();
      Future<int> upload(
        List<int> bytes, {
        String key = 'abcdef0123',
        String? t,
      }) async {
        final c = HttpClient();
        try {
          final r = await c.postUrl(Uri.parse('$base/api/v1/now/art?key=$key'));
          if (t != null) r.headers.set('authorization', 'Bearer $t');
          r.headers.set('x-link-protocol', '3');
          r.add(bytes);
          final resp = await r.close();
          await resp.drain<void>();
          return resp.statusCode;
        } finally {
          c.close(force: true);
        }
      }

      // A 1x1 JPEG.
      final jpeg = base64.decode(
        '/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP////////////////////////////////'
        '//////////////////////////////////////////////////////wgALCAABAAEB'
        'AREA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABPxA=',
      );
      expect(await upload(jpeg), 401);
      expect(await upload(utf8.encode('<svg/>'), t: token), 415);
      expect(await upload(jpeg, key: '../etc', t: token), 400);
      expect(await upload(jpeg, t: token), 200);
      final c = HttpClient();
      try {
        final r = await c.getUrl(
          Uri.parse('$ubase/api/now/art?key=abcdef0123'),
        );
        final resp = await r.close();
        await resp.drain<void>();
        expect(resp.statusCode, 200);
        expect(resp.headers.contentType?.mimeType, 'image/jpeg');
        final r2 = await c.getUrl(Uri.parse('$ubase/api/now/art?key=../x'));
        final resp2 = await r2.close();
        await resp2.drain<void>();
        expect(resp2.statusCode, 404);
      } finally {
        c.close(force: true);
      }
      // A frame naming a bad key carries none.
      final p = await Phone.connect(token);
      await p.next();
      p.send(frame(art: '../../x'));
      await until(() => srv.nowPlaying != null);
      expect(srv.nowPlaying!['art'], isNull);
      await p.ws.close();
    });

    Future<Map> pageGet(String path) async {
      final c = HttpClient();
      try {
        final r = await c.getUrl(Uri.parse('$ubase$path'));
        final resp = await r.close();
        return jsonDecode(await utf8.decodeStream(resp)) as Map;
      } finally {
        c.close(force: true);
      }
    }

    Map<String, Object?> queue({int rev = 7}) => {
      't': 'queue',
      'rev': rev,
      'current': 3,
      'shuffle': false,
      'turns': 2,
      'total': 3,
      'rows': [
        {'i': 3, 'path': '/m/a.flac', 'title': 'Teardrop', 'dur': 330000},
        {'i': 4, 'path': '/m/b.flac', 'title': 'Angel', 'q': true},
        {'i': 5, 'path': '/m/c.flac', 'title': 'x' * 900, 'ap': true},
        {'path': 'no index'},
      ],
    };

    test('the queue: a summary in the state, rows on request', () async {
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next();
      p.send(queue());
      await until(() => srv.nowQueue != null);
      final s = await srv.snapshot();
      expect(s['queue'], {
        'device': 'Pixel 8',
        'rev': 7,
        'current': 3,
        'shuffle': false,
        'total': 3,
        'count': 3,
      });
      final q = await pageGet('/api/now/queue');
      // The road's turn, with the songs it brought.
      expect(q['turns'], 2);
      final rows = (q['rows'] as List).cast<Map>();
      expect(rows.map((r) => r['i']), [3, 4, 5]);
      expect(rows[1]['q'], true);
      expect(rows[2]['ap'], true);
      expect((rows[2]['title'] as String).length, 300);
      expect(rows[1]['dur'], 0);
      // A phone from before the turns sends none, and none is made up.
      p.send({...queue(rev: 8)}..remove('turns'));
      await until(() => srv.nowQueue?['rev'] == 8);
      expect(await pageGet('/api/now/queue'), isNot(contains('turns')));
      await p.ws.close();
      await until(() => srv.nowQueue == null);
      expect((await pageGet('/api/now/queue'))['rows'], isEmpty);
    });

    test('queue commands carry what the phone needs, checked here', () async {
      final token = await pair();
      final p = await Phone.connect(token);
      await p.next();
      p.send(queue());
      await until(() => srv.nowQueue != null);
      Future<Map<String, Object?>> relay(Map body) async {
        final reply = page('/api/now/cmd', body);
        final cmd = await p.next();
        p.send({'t': 'ack', 'id': cmd['id'], 'ok': true});
        expect((await reply).$1, 200);
        return cmd..remove('id');
      }

      expect(await relay({'op': 'move', 'from': 5, 'to': 4, 'rev': 7}), {
        'op': 'move',
        'from': 5,
        'to': 4,
        'rev': 7,
        't': 'cmd',
      });
      expect(await relay({'op': 'play_at', 'index': 4, 'rev': 7}), {
        'op': 'play_at',
        'index': 4,
        'rev': 7,
        't': 'cmd',
      });
      expect(
        (await relay({
          'op': 'queue_next',
          'paths': ['/m/a.flac', 3, ''],
        }))['paths'],
        ['/m/a.flac'],
      );
      expect(await relay({'op': 'clear_upcoming'}), {
        'op': 'clear_upcoming',
        't': 'cmd',
      });
      for (final bad in [
        {'op': 'move', 'from': 5, 'to': 4},
        {'op': 'remove', 'rev': 7},
        {'op': 'remove', 'index': -1, 'rev': 7},
        {'op': 'queue_last', 'paths': <String>[]},
        {'op': 'queue_last', 'paths': List.filled(501, '/m/a.flac')},
      ]) {
        expect((await page('/api/now/cmd', bad)).$1, 400, reason: '$bad');
      }
      await p.ws.close();
    });

    test(
      'shuffle, repeat and play_paths: offered by the phone, checked here',
      () async {
        final token = await pair();
        final p = await Phone.connect(token);
        await p.next();
        p.send({
          ...frame(),
          'can': ['shuffle', 'repeat', 'play_paths', 'wipe'],
        });
        await until(() => srv.nowCan.isNotEmpty);
        expect(srv.nowCan, ['shuffle', 'repeat', 'play_paths']);
        expect((await srv.snapshot())['can'], srv.nowCan);
        Future<Map<String, Object?>> relay(Map body) async {
          final reply = page('/api/now/cmd', body);
          final cmd = await p.next();
          p.send({'t': 'ack', 'id': cmd['id'], 'ok': true});
          expect((await reply).$1, 200);
          return cmd..remove('id');
        }

        expect(await relay({'op': 'shuffle', 'on': true}), {
          'op': 'shuffle',
          'on': true,
          't': 'cmd',
        });
        expect(await relay({'op': 'repeat', 'mode': 'one'}), {
          'op': 'repeat',
          'mode': 'one',
          't': 'cmd',
        });
        expect(
          await relay({
            'op': 'play_paths',
            'paths': ['/m/a.flac', '/m/b.flac'],
            'start': 1,
          }),
          {
            'op': 'play_paths',
            'paths': ['/m/a.flac', '/m/b.flac'],
            'start': 1,
            't': 'cmd',
          },
        );
        for (final bad in [
          {'op': 'repeat', 'mode': 'twice'},
          {'op': 'play_paths', 'paths': <String>[]},
        ]) {
          expect((await page('/api/now/cmd', bad)).$1, 400, reason: '$bad');
        }
        // Nothing loaded still says what the phone can do.
        p.send({
          't': 'now',
          'path': null,
          'can': ['play_paths'],
        });
        await until(() => srv.nowPlaying == null);
        expect(srv.nowCan, ['play_paths']);
        await p.ws.close();
        await until(() => srv.nowCan.isEmpty);
      },
    );

    test('Play next: only tracks the phone shared', () async {
      final token = await pair();
      seedPhone(srv.home, {
        'tracks': [
          {'p': '/m/a.flac', 't': 'Alpha'},
        ],
      });
      final p = await Phone.connect(token);
      await p.next();
      final (s, j) = await page('/api/now/cmd', {
        'op': 'queue_last',
        'paths': ['/m/zz.flac'],
      });
      expect(s, 400);
      expect(j['error'], 'Those tracks are not on the phone');
      await p.ws.close();
    });
  });
}
