// Forgetting a device from the phone: its own library says so, the computer
// it is paired with is let go of and told, and the Hub drops it at once.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/network/graph_memory.dart';
import 'package:mai_an_lab/network/household_graph.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  final snacks = <String>[];

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) =>
      snacks.add(text);
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) {}
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) {}
  @override
  TransferQueue? get queue => null;
}

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late _Host host;
  late FakeMac mac, box;
  late CompanionSyncManager m;

  /// Another device's record, as a sync brings it.
  Future<void> device(String uid, String name, String kind) async {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    final cat = Catalogue(db);
    final e = SyncEngine.attach(
      cat,
      deviceUid: uid,
      deviceName: name,
      deviceKind: kind,
    );
    sayWhoIAm(
      cat,
      uid: uid,
      name: name,
      kind: kind,
      role: kind == 'phone' ? DeviceRole.phone : DeviceRole.companion,
    );
    await repo.syncAccept([
      for (final r in e.pull(const {}, limit: 500)) r.toJson(),
    ], null);
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('forget_device');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: const [],
    );
    await repo.syncHello('Pixel');
    await device('u-mac', 'Test Mac', 'mac');
    await device('u-box', 'Box', 'mac');
    await device('u-old', 'Old phone', 'phone');
    mac = FakeMac()..uid = 'u-mac';
    box = FakeMac()
      ..name = 'Box'
      ..host = '192.168.1.8'
      ..token = 'tok2'
      ..uid = 'u-box';
    host = _Host();
    host.prefs.addAll({
      'companion_paired_token': 'tok',
      'companion_paired_host': mac.host,
      'companion_paired_port': mac.port,
      'companion_paired_name': mac.name,
      'companion_known': jsonEncode([
        {'token': 'tok', 'name': 'Test Mac', 'uid': 'u-mac', 'last': 2},
        {
          'token': 'tok2',
          'name': 'Box',
          'uid': 'u-box',
          'host': box.host,
          'last': 1,
        },
      ]),
    });
    m = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) =>
          FakeCompanionClient(h == box.host ? box : mac, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => const [],
      deviceName: () async => 'Pixel',
    );
    m.librarySync = LibrarySyncer(
      repository: () => repo,
      deviceName: () async => 'Pixel',
    );
    await m.refreshHousehold();
  });

  tearDown(() async {
    await m.stop();
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  List<String> names() => [for (final d in m.household) d.name]..sort();

  Future<void> settle(bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  test('another phone leaves the household, the computers stay', () async {
    expect(names(), ['Box', 'Old phone', 'Pixel', 'Test Mac']);
    expect(await m.forgetDevice(m.selfUid!), isFalse, reason: 'not itself');
    expect(await m.forgetDevice('u-old'), isTrue);
    expect(names(), ['Box', 'Pixel', 'Test Mac']);
    expect(m.goneDevices, {'u-old'});
    expect(m.known.all, hasLength(2));
  });

  test('the computer in use is told, and the next one takes over', () async {
    m.graphMemory.remember({
      'graph': {'here': 'u-mac', 'nodes': <Object?>[], 'edges': <Object?>[]},
    });
    await m.handleDiscoveredServer({'ip': mac.host, 'port': mac.port});
    expect(m.isConnected, isTrue);
    expect(await m.forgetDevice('u-mac'), isTrue);
    expect([for (final k in m.known.all) k.name], ['Box']);
    expect(m.graphMemory.net, isNull);
    await settle(() => m.currentComputer?.name == 'Box');
    expect(mac.unpaired, [false], reason: 'the phone still has Box');
    expect(host.snacks, isNot(contains(contains('on another device'))));
  });

  test('unpairing from the only computer leaves the household', () async {
    await m.known.forget('tok2');
    await m.handleDiscoveredServer({'ip': mac.host, 'port': mac.port});
    await m.unpair();
    await settle(() => mac.unpaired.isNotEmpty);
    expect(mac.unpaired, [true]);
    expect(m.isPaired, isFalse);
    expect(host.snacks.last, 'Unpaired from Test Mac.');
  });

  test('forgotten elsewhere: let go of; paired again since: back', () async {
    await repo.setDeviceGone('u-box', gone: true);
    await m.refreshHousehold();
    expect([for (final k in m.known.all) k.name], ['Test Mac']);
    expect(host.snacks, ['Box was forgotten on another device.']);

    await m.known.remember(
      m.known
          .byToken('tok')!
          .copyWith(
            paired: DateTime.now()
                .add(const Duration(minutes: 1))
                .millisecondsSinceEpoch,
          ),
    );
    await repo.setDeviceGone('u-mac', gone: true);
    await m.refreshHousehold();
    expect([for (final k in m.known.all) k.name], ['Test Mac']);
    expect(m.goneDevices, {'u-box'});
    expect(await repo.goneDevices(), hasLength(1));
  });

  test('a graph without the forgotten, but never without its middle', () {
    final graph = {
      'here': 'a',
      'nodes': [
        {'uid': 'a'},
        {'uid': 'b'},
        {'uid': 'c'},
      ],
      'edges': [
        {'a': 'a', 'b': 'b'},
        {'a': 'a', 'b': 'c'},
      ],
    };
    final out = GraphMemory.without(graph, {'a', 'b'});
    expect(
      [for (final n in out['nodes']! as List) (n as Map)['uid']],
      ['a', 'c'],
    );
    expect(out['edges'], hasLength(1));
    expect(GraphMemory.without(graph, {'z'}), same(graph));
  });

  testWidgets('the device sheet forgets, beside its other actions', (
    tester,
  ) async {
    final forgot = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: HouseholdGraph(
              model: HouseholdModel.parse({
                'here': 'mac',
                'nodes': [
                  {'uid': 'mac', 'name': 'Mac', 'here': true},
                  {'uid': 'me', 'name': 'Pixel', 'role': 'phone'},
                  {'uid': 'box', 'name': 'Box'},
                ],
                'edges': [
                  {'a': 'mac', 'b': 'me', 'path': 'lan'},
                  {'a': 'mac', 'b': 'box', 'path': 'none'},
                ],
              })!,
              selfName: 'Pixel',
              selfUid: 'me',
              useComputer: (uid) => () {},
              forget: (n) =>
                  () => forgot.add(n.uid),
            ),
          ),
        ),
      ),
    );
    Future<void> open(String uid) async {
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(ValueKey(uid)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    await open('box');
    expect(find.text('Use this computer'), findsOneWidget);
    await tester.tap(find.text('Forget this device'));
    await tester.pump();
    expect(forgot, ['box']);
    await open('me');
    expect(find.text('Forget this device'), findsNothing);
  });
}
