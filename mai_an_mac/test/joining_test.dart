// Pair once (5.3 H2): several `maian serve`s, each paired with one other, end
// up knowing each other, and a phone paired with one is known to all.
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('joining'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final said = <String>[];
  setUp(said.clear);

  /// Its record, as it says it every minute; at the loopback address, which
  /// is there on a PC with no network too.
  void sayHere(CompanionServer s, {bool old = false}) => sayWhoIAm(
    s.home.catalogue,
    uid: s.home.sync.deviceUid,
    name: s.deviceName,
    kind: 'mac',
    role: s.role,
    can: {...canFor(s.role), if (!old) DeviceCan.joins},
    addrs: ['127.0.0.1:${s.port}'],
  );

  Future<CompanionServer> computer(
    String name, {
    int port = 0,
    bool old = false,
  }) async {
    final home = MaiAnHome('${tmp.path}/$name');
    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/$name-in');
    final s = CompanionServer(
      home: home,
      settings: settings,
      port: port,
      pin: '1111',
      deviceName: name,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..notifier = (title, text) => said.add('$name: $title: $text');
    await s.start();
    addTearDown(s.stop);
    await s.sayRecord(force: true);
    sayHere(s, old: old);
    return s;
  }

  String uidOf(CompanionServer s) => s.home.sync.deviceUid;
  List<String> peersOf(CompanionServer s) =>
      [for (final p in s.peers.all) p.name]..sort();

  Future<void> pair(CompanionServer a, CompanionServer b) =>
      a.peers.add('127.0.0.1:${b.port}', b.pin);

  /// What the timers do, now: rounds, then asking to be let in.
  Future<void> settle(List<CompanionServer> all, {int rounds = 4}) async {
    for (var i = 0; i < rounds; i++) {
      for (final s in all) {
        await s.peers.syncAll();
        await s.joining.ask();
      }
    }
  }

  Future<bool> takes(CompanionServer s, String key) async =>
      (await s.peers.ask('127.0.0.1', s.port, key))['authorized'] == true;

  test('a new computer is paired with one and known to all', () async {
    final laptop = await computer('laptop');
    final desk = await computer('desk');
    final server = await computer('server');
    await pair(laptop, desk);
    await pair(server, laptop); // the newcomer
    await settle([laptop, desk, server]);
    expect(peersOf(laptop), ['desk', 'server']);
    expect(peersOf(desk), ['laptop', 'server']);
    expect(peersOf(server), ['desk', 'laptop']);
    // Each pair has a key of its own, both ways.
    final all = [
      for (final s in [laptop, desk, server])
        for (final p in s.peers.all) p.key,
    ];
    expect(all.toSet(), hasLength(6));
    expect(server.knownElsewhere(), isEmpty);
    expect(said, contains(contains('server was paired with another')));
    // No key is in any catalogue.
    for (final s in [laptop, desk, server]) {
      for (final k in all) {
        expect(
          s.home.catalogue.db.select(
            'SELECT 1 FROM sync_log WHERE instr(value, ?) > 0',
            [k],
          ),
          isEmpty,
        );
      }
    }
    // They do without the one that introduced them.
    await laptop.stop();
    expect(
      await server.peers.syncOne(server.peers.byUid(uidOf(desk))!),
      isNotNull,
    );
  });

  test('a computer that was off hears of it when it is back', () async {
    final laptop = await computer('laptop');
    var desk = await computer('desk');
    await pair(laptop, desk);
    await settle([laptop, desk]);
    final port = desk.port;
    await desk.stop();
    final server = await computer('server');
    await pair(server, laptop);
    await settle([laptop, server]);
    expect(peersOf(server), ['laptop']);
    expect(
      server.knownElsewhere().single,
      allOf(containsPair('name', 'desk'), containsPair('joining', true)),
    );
    desk = await computer('desk', port: port);
    await settle([laptop, server, desk]);
    expect(peersOf(server), ['desk', 'laptop']);
    expect(peersOf(desk), ['laptop', 'server']);
  });

  /// A phone's half of a sync round with [s], under [key].
  Future<void> sync(CompanionServer s, SyncEngine phone, String key) =>
      syncWith(
        EngineStore(phone, name: 'Pixel', kind: 'phone'),
        RemoteStore((op, body) async {
          final c = HttpClient();
          try {
            final req = await c.postUrl(
              Uri.parse('http://127.0.0.1:${s.port}/api/v1/sync/$op'),
            );
            req.headers
              ..set('x-link-protocol', '$linkProtocol')
              ..set('x-device-name', 'Pixel')
              ..set('authorization', 'Bearer $key')
              ..contentType = ContentType.json;
            req.write(jsonEncode(body));
            final resp = await req.close();
            final text = await utf8.decodeStream(resp);
            if (resp.statusCode != 200) throw StateError(text);
            return (jsonDecode(text) as Map).cast<String, Object?>();
          } finally {
            c.close(force: true);
          }
        }),
      );

  SyncEngine phoneDb() {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    final cat = Catalogue(db);
    final e = SyncEngine.attach(cat, deviceName: 'Pixel', deviceKind: 'phone');
    sayWhoIAm(
      cat,
      uid: e.deviceUid,
      name: 'Pixel',
      kind: 'phone',
      role: DeviceRole.phone,
    );
    return e;
  }

  test('a phone paired with one is let in by the other; forgotten, by none; '
      'and two computers meet through a phone alone', () async {
    final laptop = await computer('laptop');
    final server = await computer('server');
    final phone = phoneDb();
    // Paired with both by hand: the computers don't know each other.
    final one = laptop.keys.issue(name: 'Pixel', uid: phone.deviceUid);
    final two = server.keys.issue(name: 'Pixel', uid: phone.deviceUid);
    for (var i = 0; i < 3; i++) {
      await sync(laptop, phone, one);
      await sync(server, phone, two);
      await laptop.joining.ask();
      await server.joining.ask();
    }
    expect(peersOf(laptop), ['server']);
    expect(peersOf(server), ['laptop']);

    // A second phone, paired with the laptop only.
    final next = phoneDb();
    final key = laptop.keys.issue(name: 'Pixel', uid: next.deviceUid);
    await sync(laptop, next, key);
    final own = newDeviceKey();
    next.knock(uidOf(server), deviceKeyHash(own));
    await sync(laptop, next, key);
    expect(await takes(server, own), isFalse);
    await settle([laptop, server], rounds: 2);
    expect(await takes(server, own), isTrue);
    await sync(server, next, own);
    expect(
      server.keys.list().where((k) => k['uid'] == next.deviceUid),
      hasLength(1),
    );

    // Forgotten on the server: neither takes it, whatever it still says.
    await server.forgetDevice(uid: next.deviceUid);
    await settle([laptop, server], rounds: 2);
    expect(await takes(server, own), isFalse);
    expect(await takes(laptop, key), isFalse);
    next.knock(uidOf(server), deviceKeyHash('another'));
    await expectLater(sync(laptop, next, key), throwsStateError);
    await settle([laptop, server], rounds: 2);
    expect(await takes(server, 'another'), isFalse);
    expect(await takes(server, own), isFalse);
  });

  test('reset: the old keys stay dead; one PIN brings the rest back', () async {
    final laptop = await computer('laptop');
    final desk = await computer('desk');
    final server = await computer('server');
    await pair(laptop, desk);
    await pair(server, laptop);
    await settle([laptop, desk, server]);
    final old = [
      for (final s in [laptop, desk]) s.peers.byUid(uidOf(server))!.key,
    ];
    server.resetPairing();
    server.joining.meet();
    for (final k in old) {
      expect(await takes(server, k), isFalse);
    }
    await settle([laptop, desk, server]);
    expect(peersOf(server), isEmpty);
    await pair(laptop, server);
    await settle([laptop, desk, server]);
    expect(peersOf(server), ['desk', 'laptop']);
    expect(desk.peers.byUid(uidOf(server))!.lastError, isNull);
    for (final k in old) {
      expect(await takes(server, k), isFalse);
    }
  });

  test('an older version is left as it is: its PIN pairs it', () async {
    final laptop = await computer('laptop');
    final old = await computer('old', old: true);
    final server = await computer('server');
    await pair(laptop, old);
    await pair(server, laptop);
    await settle([laptop, old, server], rounds: 2);
    expect(peersOf(server), ['laptop']);
    expect(server.knownElsewhere().single, isNot(contains('joining')));
    await pair(server, old);
    await settle([laptop, old, server], rounds: 2);
    expect(peersOf(server), ['laptop', 'old']);
    expect(server.keys.list(), hasLength(2));
  });
}
