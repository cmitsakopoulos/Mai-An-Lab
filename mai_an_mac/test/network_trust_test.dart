import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/net.dart';
import '../src/os/os.dart';
import '../src/server.dart';

class _FakeNetOs extends OtherOs {
  String? gw = '192.168.1.1';
  String? mac = 'aa:bb:cc:11:22:33';

  @override
  Future<({String? iface, String? gateway})> defaultRoute() async =>
      (iface: 'wlan0', gateway: gw);

  @override
  Future<String?> gatewayMac(String gateway) async =>
      gateway == gw ? mac : null;
}

void main() {
  late Directory tmp;
  late HostOs savedOs;
  late _FakeNetOs fakeOs;
  late CompanionServer srv;

  Future<({int status, Map<String, Object?> json})> call(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
  }) async {
    final c = HttpClient();
    try {
      final req = await c.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${srv.port}$path'),
      );
      req.headers.set('x-link-protocol', '3');
      if (token != null) req.headers.set('authorization', 'Bearer $token');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final text = await utf8.decodeStream(res);
      return (
        status: res.statusCode,
        json: text.isEmpty
            ? const <String, Object?>{}
            : jsonDecode(text) as Map<String, Object?>,
      );
    } finally {
      c.close(force: true);
    }
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_trust_');
    savedOs = HostOs.current;
    fakeOs = _FakeNetOs();
    HostOs.current = fakeOs;
    await gatewayMac(fresh: true);
    final home = MaiAnHome(tmp.path, deviceName: 'Test Mac');
    srv = CompanionServer(
      home: home,
      settings: Settings.load(home),
      port: 0,
      p2p: false,
      usb: false,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
    );
    await srv.start();
  });

  tearDown(() async {
    await srv.stop();
    HostOs.current = savedOs;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test(
    'unknown gateway hides beacon and strips unauthenticated ping',
    () async {
      // Pair on home router first -> home router MAC is trusted.
      final pair = await call(
        'POST',
        '/api/v1/pair',
        body: {'pin': srv.pin, 'device_name': 'Pixel'},
      );
      expect(pair.status, 200);
      final token = pair.json['token'] as String;
      expect(srv.lanTrusted, isTrue);
      expect(srv.beaconPort, isNonZero);

      final authedHome = await call('GET', '/api/v1/ping', token: token);
      expect(authedHome.json['lan_trusted'], isTrue);
      expect(authedHome.json['lan_can_trust'], isTrue);

      // Explicitly untrust this router (simulates switching to public Wi-Fi).
      final untrust = await call(
        'POST',
        '/api/v1/network/trust',
        token: token,
        body: {'trusted': false},
      );
      expect(untrust.status, 200);
      expect(untrust.json['lan_trusted'], isFalse);
      expect(srv.lanTrusted, isFalse);
      expect(srv.beaconPort, 0);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Unauthenticated ping does not reveal hostname or OS when hidden.
      final anon = await call('GET', '/api/v1/ping');
      expect(anon.status, 200);
      expect(anon.json['authorized'], isFalse);
      expect(anon.json['name'], isNull);
      expect(anon.json['device'], isNull);

      // Re-trusting restores fast LAN mode and beacon.
      final retrusted = await call(
        'POST',
        '/api/v1/network/trust',
        token: token,
        body: {'trusted': true},
      );
      expect(retrusted.status, 200);
      expect(retrusted.json['lan_trusted'], isTrue);
      expect(srv.lanTrusted, isTrue);
      expect(srv.beaconPort, isNonZero);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    },
  );

  test('companion.db and home folder are restricted to owner only', () {
    if (Platform.isWindows) return;
    final dirMode = FileStat.statSync(tmp.path).mode & 0x1ff;
    final dbMode = FileStat.statSync('${tmp.path}/companion.db').mode & 0x1ff;
    expect(dirMode, 0x1c0); // 0700
    expect(dbMode, 0x180); // 0600
  });
}
