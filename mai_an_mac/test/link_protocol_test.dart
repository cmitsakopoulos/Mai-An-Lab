import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import 'helpers/memory_vault.dart';

/// The phone ↔ Mac link protocol: a phone below [minPhoneLink] stays
/// paired and can fetch its update, and is refused everything else with a
/// 426 that says what to do.

late Directory tmp;
late CompanionServer srv;
late String base;

Future<(int, Map)> call(
  String method,
  String path, {
  String? token,
  String? link,
}) async {
  final c = HttpClient();
  try {
    final r = await c.openUrl(method, Uri.parse('$base$path'));
    if (token != null) r.headers.set('authorization', 'Bearer $token');
    if (link != null) r.headers.set('x-link-protocol', link);
    if (method == 'POST') {
      r.headers.contentType = ContentType.json;
      r.write(jsonEncode({'pin': srv.pin, 'device_name': 'Pixel 8'}));
    }
    final resp = await r.close();
    final body = await utf8.decodeStream(resp);
    return (resp.statusCode, body.isEmpty ? {} : jsonDecode(body) as Map);
  } finally {
    c.close(force: true);
  }
}

void main() {
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_link_');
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
  });

  tearDown(() async {
    await srv.stop();
    tmp.deleteSync(recursive: true);
  });

  test(
    'ping says which protocol the Mac speaks and the oldest it serves',
    () async {
      final (status, j) = await call('GET', '/api/v1/ping');
      expect(status, 200);
      expect(j['link'], linkProtocol);
      expect(j['min_phone_link'], minPhoneLink);
    },
  );

  test(
    'a phone without the header counts as protocol 1: too old, told so',
    () async {
      final (_, p) = await call('POST', '/api/v1/pair');
      final token = p['token'] as String;
      final (status, j) = await call(
        'GET',
        '/api/v1/transfers/pending',
        token: token,
      );
      expect(status, 426);
      expect(j['min_phone_link'], 3, reason: 'the library sync of 4.5');
    },
  );

  test('a phone that speaks the Mac\'s protocol is served', () async {
    final (_, p) = await call('POST', '/api/v1/pair', link: '$linkProtocol');
    final token = p['token'] as String;
    final (status, _) = await call(
      'GET',
      '/api/v1/transfers/pending',
      token: token,
      link: '$linkProtocol',
    );
    expect(status, 200);
  });

  test('an outdated phone may ping, pair and update, nothing else', () async {
    final old = '${minPhoneLink - 1}';
    final (pairStatus, p) = await call('POST', '/api/v1/pair', link: old);
    expect(pairStatus, 200);
    final token = p['token'] as String;

    final (pingStatus, ping) = await call(
      'GET',
      '/api/v1/ping',
      token: token,
      link: old,
    );
    expect(pingStatus, 200);
    expect(ping['authorized'], isTrue);

    final (status, j) = await call(
      'GET',
      '/api/v1/transfers/pending',
      token: token,
      link: old,
    );
    expect(status, 426);
    expect(j['error'], contains('too old'));
    expect(j['min_phone_link'], minPhoneLink);

    // The page hears about it.
    final snap = await srv.snapshot();
    final clients = (snap['clients'] as List).cast<Map>();
    final client = clients.firstWhere((c) => c['link'] == minPhoneLink - 1);
    expect(client['link_ok'], isFalse);
  });
}
