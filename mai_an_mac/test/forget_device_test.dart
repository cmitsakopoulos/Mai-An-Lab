// Forgetting a device: from any computer or phone, everywhere, and only for
// as long as it isn't paired again.
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import 'helpers/memory_vault.dart';

typedef Reply = ({int status, Map<String, Object?> json});

/// A phone: its catalogue, and the key a computer gave it.
class Phone {
  Phone(this.name) {
    final cat = Catalogue(sqlite3.openInMemory());
    engine = SyncEngine.attach(cat, deviceName: name);
    final loc = cat.ensureLocation(
      uid: 'music-$uid',
      kind: 'phone',
      name: name,
      device: uid,
    );
    cat.addFile(
      loc,
      '/sdcard/$name.flac',
      tags: {'title': 'Song of $name', 'artist': 'Björk'},
      facts: const FileFacts(codec: 'flac', duration: 200),
    );
  }

  final String name;
  late final SyncEngine engine;
  String get uid => engine.deviceUid;
  String? key;

  Future<Reply> call(
    CompanionServer s,
    String method,
    String path, [
    Object? body,
  ]) async {
    final c = HttpClient();
    try {
      final r = await c.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${s.port}$path'),
      );
      r.headers
        ..set('x-link-protocol', '$linkProtocol')
        ..set('x-device-name', Uri.encodeComponent(name));
      if (key != null) r.headers.set('authorization', 'Bearer $key');
      if (body != null) {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(body));
      }
      final resp = await r.close();
      return (
        status: resp.statusCode,
        json: (jsonDecode(await utf8.decodeStream(resp)) as Map)
            .cast<String, Object?>(),
      );
    } finally {
      c.close(force: true);
    }
  }

  Future<void> pair(CompanionServer s, {bool saysWho = true}) async {
    key = null;
    final r = await call(s, 'POST', '/api/v1/pair', {
      'pin': s.pin,
      'device_name': name,
      if (saysWho) 'device': uid,
    });
    expect(r.status, 200);
    key = r.json['token']! as String;
  }

  Future<SyncReport> sync(CompanionServer s) => syncWith(
    EngineStore(engine, name: name, kind: 'phone'),
    RemoteStore((op, body) async {
      final r = await call(s, 'POST', '/api/v1/sync/$op', body);
      if (r.status != 200) throw HttpException('${r.status}');
      return r.json;
    }, device: uid),
  );

  Future<bool> works(CompanionServer s) async =>
      (await call(s, 'GET', '/api/v1/transfers/pending')).status == 200;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('forget'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<CompanionServer> computer(String name) async {
    final home = MaiAnHome('${tmp.path}/$name');
    final s = CompanionServer(
      home: home,
      settings: Settings.load(home)..set('receive_dir', '${tmp.path}/$name-in'),
      port: 0,
      deviceName: name,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      downloadCredentialVault: MemoryVault(),
    )..notifier = (_, _) {};
    await s.start();
    addTearDown(s.stop);
    return s;
  }

  Phone phone(String name) {
    final p = Phone(name);
    addTearDown(p.engine.db.close);
    return p;
  }

  List<String> inHub(CompanionServer s) => [
    for (final n in s.networkGraph()!['nodes'] as List)
      (n as Map)['name'] as String,
  ];
  int filesOf(CompanionServer s, Phone p) => s.home.catalogue.db.select(
    'SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
    'WHERE l.device = ?',
    [p.uid],
  ).length;

  test('forgotten on a computer: off the Hub, key dead, songs kept', () async {
    final mac = await computer('mac');
    final pixel = phone('Pixel'), tab = phone('Tablet');
    for (final p in [pixel, tab]) {
      await p.pair(mac);
      await p.sync(mac);
    }
    expect(inHub(mac), containsAll(['mac', 'Pixel', 'Tablet']));
    expect(filesOf(mac, pixel), 1);

    expect(await mac.forgetDevice(uid: mac.home.sync.deviceUid), isFalse);
    expect(await mac.forgetDevice(uid: 'nobody'), isFalse);
    expect(await mac.forgetDevice(uid: pixel.uid), isTrue);
    expect(inHub(mac), unorderedEquals(['mac', 'Tablet']));
    expect(filesOf(mac, pixel), 0);
    expect(mac.home.catalogue.db.select('SELECT 1 FROM songs'), hasLength(2));
    expect(await pixel.works(mac), isFalse);
    expect(await tab.works(mac), isTrue);
    // The other phone hears of it with its next sync.
    await tab.sync(mac);
    expect(
      householdDevices(tab.engine.cat).map((d) => d.name),
      isNot(contains('Pixel')),
    );

    // Paired again: back, with its music.
    await pixel.pair(mac);
    await pixel.sync(mac);
    expect(inHub(mac), contains('Pixel'));
    expect(filesOf(mac, pixel), 1);
  });

  test('forgotten from a phone: every computer ends its keys', () async {
    final mac = await computer('mac'), box = await computer('box');
    final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    while (p.running || p.lastSync == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final lost = phone('Lost'), pixel = phone('Pixel');
    await lost.pair(box);
    await lost.sync(box);
    await pixel.pair(mac);
    await mac.peers.syncOne(p);
    await pixel.sync(mac);
    expect(inHub(mac), containsAll(['box', 'Lost', 'Pixel']));

    // On the phone, with nothing connected; then it syncs with one computer.
    expect(pixel.engine.setDeviceGone(lost.uid, gone: true), isTrue);
    await pixel.sync(mac);
    expect(inHub(mac), isNot(contains('Lost')));
    await mac.peers.syncOne(p);
    expect(await lost.works(box), isFalse);
    expect(inHub(box), isNot(contains('Lost')));

    // A computer goes the same way.
    expect(
      pixel.engine.setDeviceGone(box.home.sync.deviceUid, gone: true),
      isTrue,
    );
    await pixel.sync(mac);
    expect(mac.peers.all, isEmpty);
    expect(inHub(mac), unorderedEquals(['mac', 'Pixel']));
    // Pairing the two again takes it back.
    await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    expect(inHub(mac), contains('box'));
  });

  test('a key that names nobody (an old QR pairing) ends too', () async {
    final mac = await computer('mac');
    final old = phone('Pixel');
    await old.pair(mac, saysWho: false);
    await old.sync(mac);
    expect(mac.keys.list().single['uid'], isNull);
    await mac.forgetDevice(keyId: mac.keys.list().single['id'] as String);
    expect(inHub(mac), ['mac']);
    expect(await old.works(mac), isFalse);

    // Another phone with its name: forgetting the first leaves that one's
    // key, and the first is refused when it says who it is.
    await old.pair(mac, saysWho: false);
    await old.sync(mac);
    final twin = phone('Pixel');
    await twin.pair(mac);
    await twin.sync(mac);
    await mac.forgetDevice(uid: old.uid);
    expect(await twin.works(mac), isTrue);
    await expectLater(old.sync(mac), throwsA(isA<HttpException>()));
    expect(await old.works(mac), isFalse);
    expect(await twin.works(mac), isTrue);
  });

  test('a phone that unpairs itself is let go', () async {
    final mac = await computer('mac');
    final pixel = phone('Pixel');
    await pixel.pair(mac);
    await pixel.sync(mac);
    // It has another computer: only its key here ends.
    expect((await pixel.call(mac, 'POST', '/api/v1/unpair', {})).status, 200);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(await pixel.works(mac), isFalse);
    expect(inHub(mac), contains('Pixel'));
    expect(mac.knownElsewhere().single['name'], 'Pixel');
    // This was its only one: it leaves the household.
    await pixel.pair(mac);
    expect(mac.knownElsewhere(), isEmpty);
    await pixel.call(mac, 'POST', '/api/v1/unpair', {'leave': true});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(inHub(mac), ['mac']);
    expect(mac.keys.list(), isEmpty);
    expect(mac.knownElsewhere(), isEmpty);
  });
}
