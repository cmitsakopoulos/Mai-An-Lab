import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/device_keys.dart';
import '../src/home.dart';
import '../src/server.dart';

void main() {
  late Directory dir;
  late MaiAnHome home;
  late CompanionServer server;
  late SyncEngine phone;
  final old = DateTime.now().subtract(const Duration(days: 12));

  void open() {
    home = MaiAnHome(dir.path, deviceName: 'Computer');
    server = CompanionServer(
      home: home,
      settings: Settings.load(home),
      deviceName: 'Computer',
    );
  }

  void close() {
    home.catalogue.db.close();
    home.store.close();
  }

  void announce(DateTime when) {
    sayWhoIAm(
      phone.cat,
      uid: phone.deviceUid,
      name: 'Phone',
      kind: 'phone',
      role: DeviceRole.phone,
      now: when,
    );
    home.sync.apply(phone.pull(home.sync.vector()));
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('hub_forget_');
    open();
    phone = SyncEngine.attach(Catalogue(sqlite3.openInMemory()));
    announce(old);
  });
  tearDown(() {
    phone.cat.db.close();
    close();
    dir.deleteSync(recursive: true);
  });

  Map? node(String id) => (server.networkGraph()!['nodes'] as List)
      .whereType<Map>()
      .where((n) => n['uid'] == id)
      .firstOrNull;

  Map<String, Object?> request() => {
    'here': home.sync.deviceUid,
    'uid': phone.deviceUid,
    'name': 'Phone',
    'seen': old.millisecondsSinceEpoch,
  };

  test(
    'one same-named phone stays hidden across polls, sync and restart until it returns',
    () {
      final other = home.catalogue.newUid();
      sayWhoIAm(
        home.catalogue,
        uid: other,
        name: 'Phone',
        kind: 'phone',
        role: DeviceRole.phone,
      );
      server.keys.issue(name: 'Phone', uid: other);
      DeviceKeys(
        server.settings,
        clock: () => old,
      ).issue(name: 'Phone', uid: phone.deviceUid);
      server.clients['uid:$other'] = ClientInfo('uid:$other', 'Phone', 'lan');
      final keys = server.keys.list();
      final id = phone.deviceUid;
      expect(node(other)!['state'], 'up');
      expect(node(id)!['forget_seen'], old.millisecondsSinceEpoch);
      final before = home.sync.vector();
      expect(server.forgetHubPhone(request()), isTrue);
      expect(server.forgetHubPhone(request()), isFalse);
      expect(node(id), isNull);
      expect(node(other), isNotNull);
      expect(
        (server.networkGraph()!['edges'] as List).any((e) => e['b'] == id),
        isFalse,
      );
      expect(home.sync.vector(), before);
      expect(server.keys.list(), keys);
      expect(deviceRecord(home.catalogue, id)!.name, 'Phone');

      close();
      open();
      expect(home.sync.deviceUid, isNot(id));
      expect(node(id), isNull);
      expect(server.keys.list(), keys);
      home.sync.apply(phone.pull({})); // Deliver the old rows again.
      expect(node(id), isNull);
      announce(DateTime.now());
      expect(node(id)!['forget_seen'], isNull);
      expect(node(other), isNotNull);
      expect(server.keys.list(), keys);
    },
  );

  test(
    'rejects a different graph, self, placeholders and stale confirmations',
    () {
      final body = request();
      for (final change in [
        {'here': 'elsewhere'},
        {'uid': home.sync.deviceUid},
        {'uid': 'phone:Phone'},
        {'uid': ''},
        {'name': 'Another'},
        {'seen': 0},
      ]) {
        expect(server.forgetHubPhone({...body, ...change}), isFalse);
      }
      announce(old.add(const Duration(hours: 2)));
      expect(server.forgetHubPhone(body), isFalse);
      announce(DateTime.now());
      expect(node(phone.deviceUid)!['forget_seen'], isNull);
    },
  );

  test('an ambiguous link or a newly active key vetoes a pending action', () {
    final id = phone.deviceUid;
    expect(node(id)!['forget_seen'], isNotNull);
    server.clients['pair:legacy'] = ClientInfo('pair:legacy', 'Phone', 'lan');
    expect(server.forgetHubPhone(request()), isFalse);
    server.clients.clear();
    server.keys.issue(name: 'Renamed', uid: id);
    expect(server.forgetHubPhone(request()), isFalse);
  });

  test('a file arriving after the offer bypasses the cached music count', () {
    final id = phone.deviceUid;
    expect(node(id)!['forget_seen'], isNotNull);
    final cat = home.catalogue;
    final loc = cat.ensureLocation(
      uid: 'music',
      name: 'Music',
      kind: 'phone',
      device: id,
    );
    cat.addFile(
      loc,
      'one.flac',
      tags: {'title': 'One'},
      facts: const FileFacts(codec: 'flac', bitrate: 900, duration: 90),
    );
    expect(server.forgetHubPhone(request()), isFalse);
    expect(node(id)!['songs'], 1);
  });
}
