// Computers in one household (5.0 C.2–C.3): two `maian serve`s pair with
// each other's PIN and keep one catalogue between them.
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/peers.dart';
import '../src/server.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('peers'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<CompanionServer> computer(String name) async {
    final home = MaiAnHome('${tmp.path}/$name');
    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/$name-in');
    final s = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      pin: name == 'mac' ? '1111' : '2222',
      deviceName: name,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..notifier = (_, _) {};
    await s.start();
    addTearDown(s.stop);
    return s;
  }

  void addSong(CompanionServer s, String title) {
    final cat = s.home.catalogue;
    final loc = cat.ensureLocation(
      uid: '${s.deviceName}-music',
      kind: 'folder',
      name: 'Music',
    );
    cat.addFile(
      loc,
      '/music/${s.deviceName}/$title.flac',
      tags: {'title': title, 'artist': 'Björk'},
      facts: const FileFacts(codec: 'flac', duration: 200),
    );
  }

  /// A phone's key, issued as pairing would.
  String phoneKey(CompanionServer s) => s.keys.issue(name: 'Pixel');

  Future<Map<String, Object?>> http(
    CompanionServer s,
    String method,
    String path, {
    String? token,
  }) async {
    final c = HttpClient();
    try {
      final req = await c.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${s.port}$path'),
      );
      req.headers.set('x-link-protocol', '$linkProtocol');
      if (token != null) req.headers.set('authorization', 'Bearer $token');
      final resp = await req.close();
      return (jsonDecode(await utf8.decodeStream(resp)) as Map)
          .cast<String, Object?>();
    } finally {
      c.close(force: true);
    }
  }

  List<String> titles(CompanionServer s) => [
    for (final r in s.home.catalogue.db.select(
      'SELECT title FROM songs ORDER BY title',
    ))
      r['title'] as String,
  ];

  test('addresses', () {
    expect(parseAddress('192.168.1.5'), ('192.168.1.5', 8945));
    expect(parseAddress(' http://nas.local:9000/ '), ('nas.local', 9000));
    expect(parseAddress('[fe80::1]:8945'), ('fe80::1', 8945));
    expect(() => parseAddress('box:port'), throwsA(isA<PeerError>()));
    expect(() => parseAddress(''), throwsA(isA<PeerError>()));
  });

  test('pair with a PIN, both ways; one catalogue; remove', () async {
    final mac = await computer('mac');
    final box = await computer('box');
    addSong(mac, 'Hyperballad');
    addSong(box, 'Jóga');

    await expectLater(
      mac.peers.add('127.0.0.1:${box.port}', '0000'),
      throwsA(
        isA<PeerError>().having((e) => e.message, 'message', 'Wrong PIN'),
      ),
    );
    final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    expect(p.uid, box.home.sync.deviceUid);
    expect(p.name, 'box');

    // Each knows the other, with a key of its own.
    final back = box.peers.byUid(mac.home.sync.deviceUid)!;
    expect(back.name, 'mac');
    expect(back.port, mac.port);
    expect(
      box.keys.list().single,
      allOf(containsPair('kind', 'computer'), containsPair('name', 'mac')),
    );
    expect(mac.keys.list().single['uid'], box.home.sync.deviceUid);

    // The round pairing starts: both songs on both.
    while (p.running || p.lastSync == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(p.lastError, isNull);
    // Its ping, timed (5.0 C2.1): how much music, how much room.
    expect(p.rtt, isNotNull);
    expect(p.songs, 1); // pinged before the round
    expect(p.free, isNotNull);
    expect(p.toPage(), isNot(contains('key')));
    expect(titles(mac), ['Hyperballad', 'Jóga']);
    expect(titles(box), ['Hyperballad', 'Jóga']);

    // The household a phone of mac's sees (5.0 C2.3): box, online.
    final net = await http(mac, 'GET', '/api/v1/network', token: phoneKey(mac));
    expect((net['me'] as Map)['name'], 'mac');
    final other = (net['computers'] as List).single as Map;
    expect(other['name'], 'box');
    expect(other['online'], isTrue);
    expect(other['songs'], 1);

    // A change on the other side, started from there.
    addSong(box, 'Isobel');
    final r = await box.peers.syncOne(back);
    expect(r!.pushed, greaterThan(0));
    expect(titles(mac), contains('Isobel'));
    // A computer is not a phone on the page.
    expect(mac.clients, isEmpty);
    expect(box.clients, isEmpty);

    // Removed on one: its key ends there, and the other's rounds say so.
    expect(box.peers.remove(mac.home.sync.deviceUid), isTrue);
    expect(box.keys.list(), isEmpty);
    expect(await mac.peers.syncOne(p), isNull);
    expect(p.lastError, 'Not paired any more: pair again');
  });

  test('a computer key cannot add itself as a peer of another', () async {
    final mac = await computer('mac');
    final box = await computer('box');
    await expectLater(
      mac.peers.add('127.0.0.1:${box.port}', box.pin),
      completes,
    );
    // A phone's key may not pose as a computer.
    final c = HttpClient();
    addTearDown(() => c.close(force: true));
    final pairReq = await c.postUrl(
      Uri.parse('http://127.0.0.1:${box.port}/api/v1/pair'),
    );
    pairReq.headers
      ..contentType = ContentType.json
      ..set('x-link-protocol', '$linkProtocol');
    pairReq.write('{"pin":"${box.pin}","device_name":"Pixel"}');
    final pairResp = await pairReq.close();
    final token = RegExp(r'"token":"([^"]+)"')
        .firstMatch(
          await pairResp.transform(const SystemEncoding().decoder).join(),
        )!
        .group(1)!;
    final add = await c.postUrl(
      Uri.parse('http://127.0.0.1:${box.port}/api/v1/peer/add'),
    );
    add.headers
      ..contentType = ContentType.json
      ..set('authorization', 'Bearer $token')
      ..set('x-link-protocol', '$linkProtocol');
    add.write('{"key":"x","device":"y","port":1}');
    expect((await add.close()).statusCode, 403);
    expect(box.peers.all, hasLength(1));
  });
}
