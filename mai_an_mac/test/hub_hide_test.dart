import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/device_keys.dart';
import '../src/home.dart';
import '../src/server.dart';
import 'helpers/memory_vault.dart';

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
      settings: Settings.load(home)..set('receive_dir', '${dir.path}/recv'),
      deviceName: 'Computer',
      downloadCredentialVault: MemoryVault(),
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
    dir = Directory.systemTemp.createTempSync('hub_hide_');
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
    'songs': 0,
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
      expect(node(id)!['hide_seen'], old.millisecondsSinceEpoch);
      final before = home.sync.vector();
      expect(server.hideHubPhone(request()), isTrue);
      expect(server.hideHubPhone(request()), isFalse);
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
      expect(node(id)!['hide_seen'], isNull);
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
        expect(server.hideHubPhone({...body, ...change}), isFalse);
      }
      announce(old.add(const Duration(hours: 2)));
      expect(server.hideHubPhone(body), isFalse);
      announce(DateTime.now());
      expect(node(phone.deviceUid)!['hide_seen'], isNull);
    },
  );

  test('a phone set up again: its old record hides, songs and all, while the '
      'new one is in use through a QR pairing', () async {
    final cat = home.catalogue, id = phone.deviceUid;
    cat.addFile(
      cat.ensureLocation(uid: 'm', name: 'M', kind: 'phone', device: id),
      'one.flac',
      tags: {'title': 'One'},
      facts: const FileFacts(codec: 'flac', bitrate: 900, duration: 90),
    );
    // Named alike, seen now; the QR pairing knows only the name.
    final fresh = cat.newUid();
    sayWhoIAm(
      cat,
      uid: fresh,
      name: 'Phone',
      kind: 'phone',
      role: DeviceRole.phone,
    );
    server.keys.issue(name: 'Phone');
    server.clients['pair:x'] = ClientInfo('pair:x', 'Phone', 'lan');
    expect(node(fresh)!['state'], 'up');
    expect(node(fresh)!['hide_seen'], isNull);
    expect(node(id)!['state'], 'away');
    expect(node(id)!['songs'], 1);
    // The count shown must be the count now.
    expect(server.hideHubPhone(request()), isFalse);
    expect(server.hideHubPhone({...request(), 'songs': 1}), isTrue);
    expect(node(id), isNull);
    expect(node(fresh), isNotNull);
    // The household list drops it too, and keeps the phone in use.
    final state = await server.snapshot();
    expect(state['receive_dir'], '${dir.path}/recv');
    final household = state['household'] as Map;
    final list = (household['devices'] as List).map((d) => (d as Map)['uid']);
    expect(list, contains(fresh));
    expect(list, isNot(contains(id)));
    expect(cat.db.select('SELECT 1 FROM files'), hasLength(1));
  });

  test('an ambiguous link or a newly active key vetoes a pending action', () {
    final id = phone.deviceUid;
    expect(node(id)!['hide_seen'], isNotNull);
    server.clients['pair:legacy'] = ClientInfo('pair:legacy', 'Phone', 'lan');
    expect(server.hideHubPhone(request()), isFalse);
    server.clients.clear();
    server.keys.issue(name: 'Renamed', uid: id);
    expect(server.hideHubPhone(request()), isFalse);
  });

  test('a file arriving after the offer bypasses the cached music count', () {
    final id = phone.deviceUid;
    expect(node(id)!['hide_seen'], isNotNull);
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
    expect(server.hideHubPhone(request()), isFalse);
    expect(node(id)!['songs'], 1);
  });
}
