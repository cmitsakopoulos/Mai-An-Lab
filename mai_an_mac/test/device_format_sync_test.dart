import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/layout_here.dart' show LibraryLayout;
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

  test('what this computer keeps, and in which quality (5.3 H2)', () async {
    final (mac, macUi) = await startComputer('Studio Mac');
    final uid = mac.home.sync.deviceUid;
    // Independent by default; the old Only what I add folds into it.
    expect(mac.layout.toPage()['choice'], 'independent');
    mac.settings.set('layout', 'own');
    expect(mac.layout.mode, KeepMode.picked);
    expect(mac.layout.choice, 'independent');

    // Mirror: every song, the files as they are at first.
    var (code, r) = await postUi(macUi.port, '/api/layout', {
      'choice': 'mirror',
    });
    expect(code, 200);
    expect(
      (r['choice'], r['mode'], r['format']),
      ('mirror', 'all', 'original'),
    );

    // The quality apart; the record says it, so the other devices send it
    // converted.
    (code, r) = await postUi(macUi.port, '/api/layout', {
      'format': 'opus_192k',
    });
    expect(code, 200);
    expect((r['choice'], r['format']), ('mirror', 'opus_192k'));
    expect(keepFormatFor(mac.home.catalogue, uid), FormatProfile.opus192);
    expect(
      [for (final f in r['formats']! as List) (f as Map)['wire']],
      [for (final f in FormatProfile.deviceFormats) f.wire],
    );
    expect(
      [
        for (final f in r['formats']! as List)
          if ((f as Map)['suggested'] == true) f['wire'],
      ],
      ['opus_192k'],
    );

    // It holds whatever is kept, and both can be said at once.
    (code, r) = await postUi(macUi.port, '/api/layout', {
      'choice': 'independent',
    });
    expect((r['mode'], r['format']), ('picked', 'opus_192k'));
    (code, r) = await postUi(macUi.port, '/api/layout', {
      'choice': 'mirror',
      'format': 'flac_16',
    });
    expect((r['choice'], r['format']), ('mirror', 'flac_16'));
    for (final bad in [
      {'choice': 'lower'},
      {'format': 'aac_vbr_max'},
      <String, Object?>{},
    ]) {
      (code, _) = await postUi(macUi.port, '/api/layout', bad);
      expect(code, 400, reason: '$bad');
    }
  });

  test('the command line answers it before the server starts (5.3 H2)', () {
    final home = MaiAnHome(
      Directory.systemTemp.createTempSync('sync_store_').path,
    );
    final settings = Settings.load(home);
    expect(LibraryLayout.chosenIn(settings), isFalse);
    LibraryLayout.store(settings, 'mirror', quality: FormatProfile.aac192);
    expect(LibraryLayout.chosenIn(settings), isTrue);
    expect(settings.get('layout'), 'all');
    expect(LibraryLayout.formatIn(settings), FormatProfile.aac192);
    LibraryLayout.store(settings, 'independent');
    expect(LibraryLayout.formatIn(settings), FormatProfile.aac192);
    expect(() => LibraryLayout.store(settings, 'lower'), throwsArgumentError);
    home.root.deleteSync(recursive: true);
  });

  test('a choice made while the quality was part of it stays (5.3)', () {
    final home = MaiAnHome(
      Directory.systemTemp.createTempSync('sync_store_').path,
    );
    final settings = Settings.load(home)
      ..set('layout', 'all')
      ..set('keep_format', 'aac_256k');
    expect(LibraryLayout.formatIn(settings), FormatProfile.aac256);
    // Independent kept originals, whatever a mirror had been before.
    settings.set('layout', 'picked');
    expect(LibraryLayout.formatIn(settings), FormatProfile.original);
    home.root.deleteSync(recursive: true);
  });

  test(
    'defaults to original, updates via /api/layout and syncs independently',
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
      final (badCode, _) = await postUi(macUi.port, '/api/layout', {
        'format': 'aac_vbr_max',
      });
      expect(badCode, 400);
      expect(mac.layout.format, FormatProfile.original);

      // Pair the two computers and choose different per-device formats from UI.
      await mac.peers.add('127.0.0.1:${server.port}', server.pin);

      final (c1, r1) = await postUi(macUi.port, '/api/layout', {
        'format': 'aac_256k',
      });
      expect(c1, 200);
      expect(r1['format'], 'aac_256k');
      expect(r1['format_label'], 'AAC 256');
      expect(mac.layout.format, FormatProfile.aac256);

      final (c2, r2) = await postUi(serverUi.port, '/api/layout', {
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
      final (c3, _) = await postUi(macUi.port, '/api/layout', {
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

  test('a restart does not forget when a device last synced (5.3)', () async {
    final (server, _) = await startComputer('Server', role: DeviceRole.server);
    final (mac, _) = await startComputer('Mac');
    final uid = mac.home.sync.deviceUid;
    await mac.peers.add('127.0.0.1:${server.port}', server.pin);
    await mac.peers.syncAll();
    Map node(CompanionServer s) => (s.networkGraph()!['nodes'] as List)
        .cast<Map>()
        .firstWhere((n) => n['uid'] == uid);
    final at = node(server)['synced_at'];
    expect(at, isNotNull);
    await server.stop();
    final (again, _) = await startComputer('Server', role: DeviceRole.server);
    expect(node(again)['synced_at'], isNotNull);
    expect(node(again)['behind'], isNotNull);
  });

  test('Stream from first and stream quality (5.3 R10, Q2.2)', () async {
    final (mac, macUi) = await startComputer('Studio Mac');
    final (server, _) = await startComputer(
      'Home Server',
      role: DeviceRole.server,
    );
    expect(mac.streamFirst, 'server');
    final q0 = mac.streamQuality;
    expect(q0.onMetered, isNull);
    expect(mac.streamPreferred, isNull, reason: 'no server paired yet');
    await mac.peers.add('127.0.0.1:${server.port}', server.pin);
    await mac.peers.syncAll();
    await server.peers.syncAll();
    await mac.peers.syncAll();
    expect(mac.streamPreferred, server.home.sync.deviceUid);

    for (final body in [
      const <String, Object?>{},
      {'originals_metered': 'yes'},
    ]) {
      final (bad, _) = await postUi(macUi.port, '/api/stream-prefs', body);
      expect(bad, 400, reason: '$body');
    }
    mac.settings.set(StreamQuality.pickPref, 'original');
    final (ok, r) = await postUi(macUi.port, '/api/stream-prefs', {
      'first': 'best',
      'originals_metered': true,
    });
    expect(
      (ok, r['first'], r['originals_metered'], r['pick']),
      (200, 'best', true, null),
    );
    expect(mac.streamPreferred, isNull);
    final q = mac.streamQuality;
    expect((q.onMetered, q.pick), (FormatProfile.original, null));

    // The page player's pick (5.3): kept, said in its list; the setting's
    // own quality, or null, goes back to it.
    final (p1, m1) = await postUi(macUi.port, '/api/play/quality', {
      'quality': 'aac_256k',
    });
    expect((p1, m1['yours']), (200, true));
    expect(mac.streamQuality.pick, FormatProfile.aac256);
    final ticked = [
      for (final e in m1['picks'] as List)
        if ((e as Map)['chosen'] == true) e['title'],
    ];
    // What a phone makes, as far as is known.
    expect(ticked, ['Opus 192']);
    final (p2, m2) = await postUi(macUi.port, '/api/play/quality', {
      'quality': 'original',
    });
    // Also what the setting gives here: it was picked.
    expect((p2, m2['yours'], m2['auto']), (200, true, 'Original'));
    final (p5, _) = await postUi(macUi.port, '/api/play/quality', {
      'quality': 'flac_16',
    });
    expect((p5, mac.streamQuality.pick), (400, FormatProfile.original));
    final (p3, _) = await postUi(macUi.port, '/api/play/quality', {
      'quality': null,
    });
    expect((p3, mac.streamQuality.pick), (200, null));
    final (p4, _) = await postUi(macUi.port, '/api/play/quality', {
      'quality': 'opus_96k',
    });
    expect(p4, 400);
  });
}
