import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../src/aoa_mux.dart';
import '../src/home.dart';
import '../src/server.dart';
import 'helpers/memory_vault.dart';

/// The USB link's multiplexer, end to end: a phone-role mux and a Mac-role
/// mux joined by a fake cable that delivers each USB transfer in random
/// pieces, the way bulk reads arrive.
class Cable {
  Cable({int seed = 7}) : _rnd = Random(seed);
  final Random _rnd;
  late AoaMux a, b;
  bool cut = false;
  final batches = <int>[];

  void pump(AoaMux from, AoaMux to) {
    // Asynchronous, like the real pipe; one transfer at a time.
    scheduleMicrotask(() {
      Uint8List? batch;
      while ((batch = from.takeBatch()) != null) {
        batches.add(batch!.length);
        if (cut) continue;
        var o = 0;
        while (o < batch.length) {
          final n = min(batch.length - o, 1 + _rnd.nextInt(5000));
          final piece = Uint8List.sublistView(batch, o, o + n);
          Timer.run(() => to.receive(Uint8List.fromList(piece)));
          o += n;
        }
      }
    });
  }
}

Future<void> until(bool Function() cond, {int ms = 3000}) async {
  for (var i = 0; i < ms ~/ 10 && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(cond(), isTrue);
}

late Cable cable;
late AoaMux phone, mac;
late int phonePort;
int Function() target = () => 0;

Future<void> link({
  Duration deadAfter = const Duration(seconds: 15),
  Duration pingEvery = const Duration(seconds: 5),
}) async {
  cable = Cable();
  phone = AoaMux(
    name: 'Pixel 8',
    onOutbox: () => cable.pump(phone, mac),
    deadAfter: deadAfter,
    pingEvery: pingEvery,
  );
  mac = AoaMux(
    name: 'Mac',
    connect: () => Socket.connect(InternetAddress.loopbackIPv4, target()),
    onOutbox: () => cable.pump(mac, phone),
    deadAfter: deadAfter,
    pingEvery: pingEvery,
  );
  cable
    ..a = phone
    ..b = mac;
  phonePort = await phone.listen();
  phone.linkUp();
  mac.linkUp();
  await until(() => phone.live && mac.live);
}

void main() {
  group('over a plain HTTP server', () {
    late HttpServer http;
    setUp(() async {
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      target = () => http.port;
      http.listen((req) async {
        if (req.uri.path == '/big') {
          final n = int.parse(req.uri.queryParameters['n']!);
          final data = Uint8List(n);
          for (var i = 0; i < n; i++) {
            data[i] = (i * 31 + 7) & 0xff;
          }
          req.response.headers.set('x-sha', sha256.convert(data).toString());
          req.response.add(data);
        } else if (req.uri.path == '/echo-sha') {
          final digest = await sha256.bind(req).first;
          req.response.write(digest.toString());
        } else {
          req.response.write('hello ${req.uri.path}');
        }
        await req.response.close();
      });
      await link();
    });
    tearDown(() async {
      await phone.dispose();
      await mac.dispose();
      await http.close(force: true);
    });

    test('both ends go live and learn each other\'s names', () {
      expect(phone.peer, 'Mac');
      expect(mac.peer, 'Pixel 8');
    });

    test('a request goes through and the stream is cleaned up', () async {
      final c = HttpClient();
      final r = await (await c.getUrl(
        Uri.parse('http://127.0.0.1:$phonePort/x'),
      )).close();
      expect(await utf8.decodeStream(r), 'hello /x');
      c.close(force: true);
      await until(() => phone.streams == 0 && mac.streams == 0);
    });

    test('a large download arrives intact (flow control)', () async {
      final c = HttpClient();
      final r = await (await c.getUrl(
        Uri.parse('http://127.0.0.1:$phonePort/big?n=${6 * 1024 * 1024}'),
      )).close();
      final digest = await sha256.bind(r).first;
      expect(digest.toString(), r.headers.value('x-sha'));
      c.close(force: true);
    });

    test('a large upload arrives intact', () async {
      final data = Uint8List(3 * 1024 * 1024 + 123);
      for (var i = 0; i < data.length; i++) {
        data[i] = (i * 13) & 0xff;
      }
      final c = HttpClient();
      final req = await c.postUrl(
        Uri.parse('http://127.0.0.1:$phonePort/echo-sha'),
      );
      req.contentLength = data.length;
      req.add(data);
      final r = await req.close();
      expect(await utf8.decodeStream(r), sha256.convert(data).toString());
      c.close(force: true);
    });

    test('many connections at once', () async {
      final c = HttpClient()..maxConnectionsPerHost = 16;
      final got = await Future.wait([
        for (var i = 0; i < 24; i++)
          c
              .getUrl(Uri.parse('http://127.0.0.1:$phonePort/n$i'))
              .then((q) => q.close())
              .then(utf8.decodeStream),
      ]);
      expect(got, [for (var i = 0; i < 24; i++) 'hello /n$i']);
      c.close(force: true);
    });

    test('no USB transfer is a multiple of the packet size', () async {
      final c = HttpClient();
      final r = await (await c.getUrl(
        Uri.parse('http://127.0.0.1:$phonePort/big?n=1000000'),
      )).close();
      await r.drain<void>();
      c.close(force: true);
      expect(cable.batches, isNotEmpty);
      expect(cable.batches.where((n) => n % AoaWire.packet == 0), isEmpty);
      expect(cable.batches.every((n) => n <= AoaWire.batch + 1), isTrue);
    });

    test(
      'a restarted Mac resyncs mid-frame and starts a new session',
      () async {
        // The phone holds a half-received frame from the old Mac.
        phone.receive(Uint8List.fromList([3, 0, 0, 0, 9, 0, 0, 0, 200, 1, 2]));
        final fresh = AoaMux(
          name: 'Mac 2',
          connect: () => Socket.connect(InternetAddress.loopbackIPv4, target()),
          onOutbox: () => cable.pump(mac, phone),
          helloEvery: const Duration(milliseconds: 200),
        );
        await mac.dispose();
        mac = fresh;
        // The new Mac's HELLOs first fill the phone's half frame; the bytes
        // after it misparse, the phone drops to scanning and finds a HELLO.
        mac.linkUp();
        await until(() => phone.live && phone.peer == 'Mac 2' && mac.live);
        final c = HttpClient();
        final r = await (await c.getUrl(
          Uri.parse('http://127.0.0.1:$phonePort/again'),
        )).close();
        expect(await utf8.decodeStream(r), 'hello /again');
        c.close(force: true);
      },
    );
  });

  test('a silent peer ends the session', () async {
    target = () => 1;
    await link(
      deadAfter: const Duration(milliseconds: 1200),
      pingEvery: const Duration(milliseconds: 300),
    );
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    expect(phone.live && mac.live, isTrue, reason: 'pings keep it alive');
    cable.cut = true;
    await until(() => !phone.live && !mac.live, ms: 4000);
    await phone.dispose();
    await mac.dispose();
  });

  group('over the Companion server', () {
    late Directory tmp;
    late CompanionServer srv;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('maian_usb_');
      final home = MaiAnHome('${tmp.path}/home');
      final settings = Settings.load(home)
        ..set('receive_dir', '${tmp.path}/recv');
      srv = CompanionServer(
        home: home,
        settings: settings,
        port: 0,
        pin: '4821',
        deviceName: 'Mac',
        beaconUdpPort: 0,
        beaconTargets: const [],
        downloadCredentialVault: MemoryVault(),
      );
      srv.notifier = (_, _) {};
      await srv.start();
      target = () => srv.port;
      await link();
    });
    tearDown(() async {
      await phone.dispose();
      await mac.dispose();
      await srv.stop();
      tmp.deleteSync(recursive: true);
    });

    test('the phone is trusted over the cable without a PIN', () async {
      final c = HttpClient();
      final r = await (await c.getUrl(
        Uri.parse('http://127.0.0.1:$phonePort/api/v1/ping'),
      )).close();
      final j = jsonDecode(await utf8.decodeStream(r)) as Map;
      expect(j['status'], 'ok');
      expect(j['authorized'], isTrue);
      c.close(force: true);
    });

    test('the live WebSocket runs through the tunnel', () async {
      final ws = await WebSocket.connect(
        'ws://127.0.0.1:$phonePort/api/v1/live',
        headers: {'x-device-name': 'Pixel%208', 'x-link-protocol': '3'},
      );
      final first = await ws.first.timeout(const Duration(seconds: 3));
      expect(jsonDecode(first as String), isA<Map>());
      await ws.close();
    });
  });
}
