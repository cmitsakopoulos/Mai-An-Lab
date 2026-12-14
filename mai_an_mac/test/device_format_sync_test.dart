import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import '../src/ui_server.dart';

/// 5.2 C7: per-device "Keep files here as" persistence, UI HTTP round-trips,
/// independent household sync across computers, and Network payload exposure.
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maian_c7_sync_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<(CompanionServer, UiServer)> startComputer(
    String name, {
    DeviceRole role = DeviceRole.companion,
  }) async {
    final home = MaiAnHome('${tmp.path}/$name-home');
    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/$name-in')
      ..set('role', role.name);
    final srv = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      pin: '4821',
      deviceName: name,
      trustLoopback: true,
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..notifier = (_, _) {};
    await srv.start();
    addTearDown(srv.stop);
    await srv.sayRecord(force: true);
    final ui = UiServer(srv, port: 0);
    await ui.start();
    addTearDown(ui.stop);
    return (srv, ui);
  }

  Future<(int, Map<String, Object?>)> postUi(
    int port,
    String path,
    Map<String, Object?> body,
  ) async {
    final c = HttpClient();
    try {
      final req = await c.postUrl(Uri.parse('http://127.0.0.1:$port$path'));
      req.headers
        ..contentType = ContentType.json
        ..set('x-maian', '1');
      req.write(jsonEncode(body));
      final resp = await req.close();
      final text = await utf8.decodeStream(resp);
      return (resp.statusCode, jsonDecode(text) as Map<String, Object?>);
    } finally {
      c.close(force: true);
    }
  }

  Future<Map<String, Object?>> getJson(int port, String path) async {
    final c = HttpClient();
    try {
      final req = await c.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
      req.headers.set('x-link-protocol', '$linkProtocol');
      final resp = await req.close();
      final text = await utf8.decodeStream(resp);
      expect(resp.statusCode, 200, reason: text);
      return jsonDecode(text) as Map<String, Object?>;
    } finally {
      c.close(force: true);
    }
  }

  test(
    'defaults to original, updates via /api/layout/format and syncs independently',
    () async {
      final (mac, macUi) = await startComputer('Studio Mac');
      final (server, serverUi) = await startComputer(
        'Home Server',
        role: DeviceRole.server,
      );

      // Defaults preserved for existing installations.
      expect(mac.layout.format, FormatProfile.original);
      expect(server.layout.format, FormatProfile.original);
      expect(
        keepFormatFor(mac.home.catalogue, mac.home.sync.deviceUid),
        FormatProfile.original,
      );
      expect(mac.layout.toPage()['format'], 'original');

      // Invalid format rejected loudly.
      final (badCode, _) = await postUi(macUi.port, '/api/layout/format', {
        'format': 'aac_vbr_max',
      });
      expect(badCode, 400);
      expect(mac.layout.format, FormatProfile.original);

      // Pair the two computers and choose different per-device formats from UI.
      await mac.peers.add('127.0.0.1:${server.port}', server.pin);

      final (c1, r1) = await postUi(macUi.port, '/api/layout/format', {
        'format': 'aac_256k',
      });
      expect(c1, 200);
      expect(r1['format'], 'aac_256k');
      expect(r1['format_label'], 'AAC 256');
      expect(mac.layout.format, FormatProfile.aac256);

      final (c2, r2) = await postUi(serverUi.port, '/api/layout/format', {
        'format': 'flac_16',
      });
      expect(c2, 200);
      expect(r2['format'], 'flac_16');
      expect(r2['format_label'], 'CD');
      expect(server.layout.format, FormatProfile.cd);

      // Sync both ways: each device learns the other's choice independently.
      await mac.peers.syncAll();
      await server.peers.syncAll();
      await mac.peers.syncAll();

      final macUid = mac.home.sync.deviceUid;
      final srvUid = server.home.sync.deviceUid;
      expect(keepFormatFor(mac.home.catalogue, macUid), FormatProfile.aac256);
      expect(keepFormatFor(mac.home.catalogue, srvUid), FormatProfile.cd);
      expect(
        keepFormatFor(server.home.catalogue, macUid),
        FormatProfile.aac256,
      );
      expect(keepFormatFor(server.home.catalogue, srvUid), FormatProfile.cd);

      // Network endpoint and NetworkGraph expose keep_format for every device.
      final net = await getJson(mac.port, '/api/v1/network');
      expect((net['me'] as Map)['keep_format'], 'aac_256k');
      final computers = net['computers'] as List;
      expect((computers.single as Map)['keep_format'], 'flac_16');
      final graph = net['graph'] as Map;
      final nodes = {
        for (final n in (graph['nodes'] as List))
          (n as Map)['uid'] as String: n,
      };
      expect(nodes[macUid]!['keep_format'], 'aac_256k');
      expect(nodes[srvUid]!['keep_format'], 'flac_16');

      // Changing Mac back to original syncs cleanly without disturbing Server.
      final (c3, _) = await postUi(macUi.port, '/api/layout/format', {
        'format': 'original',
      });
      expect(c3, 200);
      await mac.peers.syncAll();
      await server.peers.syncAll();

      expect(keepFormatFor(mac.home.catalogue, macUid), FormatProfile.original);
      expect(
        keepFormatFor(server.home.catalogue, macUid),
        FormatProfile.original,
      );
      expect(keepFormatFor(server.home.catalogue, srvUid), FormatProfile.cd);
    },
  );
}
