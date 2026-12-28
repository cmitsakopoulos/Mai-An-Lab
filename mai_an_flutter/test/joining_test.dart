// Pair once (5.3 H2): a phone paired with one computer asks the others of the
// household to let it in through the library, and uses them once they have.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/sync/joining.dart';
import 'package:mai_an_lab/sync/known_computers.dart';
import 'package:sqlite3/sqlite3.dart';

import 'sync_fakes.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late Map<String, Object?> prefs;
  late KnownComputers known;
  late FakeMac server;
  late Duration now;

  /// Another device's record, as a sync brings it.
  Future<void> device(
    String uid,
    String name, {
    bool joins = true,
    List<String> addrs = const [],
  }) async {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    final cat = Catalogue(db);
    final e = SyncEngine.attach(
      cat,
      deviceUid: uid,
      deviceName: name,
      deviceKind: 'mac',
    );
    sayWhoIAm(
      cat,
      uid: uid,
      name: name,
      kind: 'mac',
      role: DeviceRole.server,
      addrs: addrs,
      can: {...canFor(DeviceRole.server), if (joins) DeviceCan.joins},
    );
    await repo.syncAccept([
      for (final r in e.pull(const {}, limit: 500)) r.toJson(),
    ], null);
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('joining');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: const [],
    );
    await repo.syncHello('Pixel');
    await device('u-lap', 'Laptop');
    await device('u-srv', 'Server', addrs: ['192.168.1.8:8945']);
    await device('u-old', 'Old PC', joins: false);
    prefs = {
      KnownComputers.pref: jsonEncode([
        {'token': 'tok', 'name': 'Laptop', 'uid': 'u-lap', 'last': 2},
      ]),
    };
    known = KnownComputers(
      () => prefs[KnownComputers.pref],
      (v) async => prefs[KnownComputers.pref] = v,
    );
    server = FakeMac()
      ..name = 'Server'
      ..host = '192.168.1.8'
      ..token = 'other'
      ..role = 'server'
      ..uid = 'u-srv';
    now = Duration.zero;
  });

  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  /// As the app starts: only what was saved is known.
  PhoneJoining app() => PhoneJoining(
    known: known,
    read: (k) => prefs[k],
    write: (k, v) async => prefs[k] = v,
    client: (h, p, key) async => FakeCompanionClient(server, h, p, key),
    now: () => now,
  );

  Future<List<DeviceRecord>> household() async => [
    for (final j in await repo.householdDevices()) DeviceRecord.fromJson(j),
  ];
  late String self;
  Future<void> meet(PhoneJoining j) async {
    self = (await repo.syncHello('Pixel'))['device']! as String;
    await j.meet(repo, await household(), self);
  }

  Future<void> ask(PhoneJoining j) async => j.ask(
    await household(),
    joined: (c, info, k) async => k.copyWith(p2pMac: 'node'),
  );

  /// What the phone asks for in its library: computer → hash.
  Future<Map<String, String?>> asks() async => {
    for (final r in (await repo.syncPull({}, 1000))['rows']! as List)
      if ((r as Map)['f'] case final String f when f.startsWith('knock:'))
        f.substring(6): r['v'] as String?,
  };
  Map<String, Object?> keys() =>
      jsonDecode(prefs[PhoneJoining.keysPref]! as String)
          as Map<String, Object?>;

  test(
    'asks each it has no key for, and uses one once it lets it in',
    () async {
      var j = app();
      await meet(j);
      expect((await asks()).keys, ['u-srv'], reason: 'not one too old to know');
      final key = keys()['u-srv']! as String;
      expect(jsonDecode((await asks())['u-srv']!), deviceKeyHash(key));
      expect(j.waitsFor('u-srv'), isTrue);

      // Not yet: the server hasn't heard. Then less and less often.
      expect(j.due, isFalse);
      now += const Duration(seconds: 4);
      expect(j.due, isTrue);
      await ask(j);
      expect(known.all, hasLength(1));
      expect(j.due, isFalse);

      // The app was closed meanwhile: the same key.
      j = app();
      await meet(j);
      expect(keys()['u-srv'], key);
      server.letIn.add(key);
      await ask(j);
      final k = known.all.singleWhere((k) => k.uid == 'u-srv');
      expect(
        (k.token, k.name, k.host, k.isServer, k.p2pMac),
        (key, 'Server', '192.168.1.8', true, 'node'),
      );
      expect(k.paired, greaterThan(0));
      expect(j.waitsFor('u-srv'), isFalse);
      expect(j.due, isFalse);
    },
  );

  test('another computer at its address is not taken for it', () async {
    final j = app();
    await meet(j);
    server
      ..uid = 'u-else'
      ..letIn.add(keys()['u-srv']! as String);
    await ask(j);
    expect(known.all, hasLength(1));
  });

  test('unpaired here by hand: not asked again until its PIN', () async {
    final j = app();
    await j.unpaired('u-srv');
    await meet(j);
    expect(await asks(), isEmpty);
    expect(j.waitsFor('u-srv'), isFalse);
    await meet(app());
    expect(await asks(), isEmpty);

    await j.paired('u-srv', repo);
    await meet(j);
    expect((await asks()).keys, ['u-srv']);
    // Paired by its PIN while it waited: what it asked is taken back.
    await j.paired('u-srv', repo);
    expect(await asks(), {'u-srv': null});
    expect(j.waitsFor('u-srv'), isFalse);
  });

  test('a phone paired with nothing asks nobody', () async {
    prefs.remove(KnownComputers.pref);
    await meet(app());
    expect(await asks(), isEmpty);
  });

  test('a computer paired with this phone is news to the others', () async {
    await known.remember(
      KnownComputer(token: 'srv', name: 'Server', uid: 'u-srv'),
    );
    await known.remember(KnownComputer(token: 'd', name: 'Desk', uid: 'u-d'));
    PhoneNews make() => PhoneNews(
      read: (k) => prefs[k],
      write: (k, v) async => prefs[k] = v,
      now: () => now,
    );
    var news = make();
    expect(news.due, isFalse);
    await news.paired('u-srv', known.all);
    expect(news.owed, {'u-lap', 'u-d'});
    expect(news.due, isFalse, reason: 'the first sync comes first');
    now += const Duration(seconds: 4);
    // Kept over a restart. The desk is off: only the laptop hears it, twice.
    news = make();
    final went = <String>[];
    Future<bool> visit(KnownComputer k) async {
      went.add(k.name);
      return k.name != 'Desk';
    }

    await news.tell(known.all, visit);
    expect(news.due, isFalse);
    now += const Duration(seconds: 4);
    await news.tell(known.all, visit);
    expect(went.toSet(), {'Laptop', 'Desk'});
    expect(news.owed, {'u-d'});
    // Asked less and less often, and no more once this phone lets it go.
    now += const Duration(seconds: 4);
    await news.tell(known.all, visit);
    now += const Duration(seconds: 7);
    expect(news.due, isFalse);
    await known.forget('d');
    now += const Duration(seconds: 1);
    expect(news.due, isTrue);
    went.clear();
    await news.tell(known.all, visit);
    expect(went, isEmpty);
    expect(news.owed, isEmpty);
    expect(news.due, isFalse);
  });
}
