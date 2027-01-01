import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/remote_link.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/together/sync_pill.dart';

import 'sync_fakes.dart';

class _FakeRemote extends RemoteLink {
  _FakeRemote({required this.fakeStatus})
    : super(lib: null, pref: (_) => null, savePref: (_, _) async {});

  Map<String, Object?> fakeStatus;
  final int fakePort = 43210;

  @override
  bool get available => true;
  @override
  bool get enrolled => true;
  @override
  bool get active => true;
  @override
  int? get port => fakePort;
  @override
  bool carries(String host, int port) =>
      host == '127.0.0.1' && port == fakePort;
  @override
  Map<String, Object?> status() => fakeStatus;
  @override
  Future<int?> ensureRunning() async => fakePort;
}

CompanionSyncManager _manager(Directory dir, {RemoteLink? remote}) {
  final mac = FakeMac();
  final host = AppSyncHost(
    prefs: Prefs(dir.path),
    navigator: GlobalKey<NavigatorState>(),
    onSnack: (_, {icon, color}) {},
    library: LibraryController(() => throw UnimplementedError()),
    queue: FakeTransferQueue(),
  );
  host
    ..savePref('companion_sync_enabled', true)
    ..savePref('companion_paired_token', 'tok')
    ..savePref('companion_paired_name', 'MacBook');
  final m = host.manager = CompanionSyncManager(
    host,
    clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
    listenerFactory: (f) => FakeListener(f, <String>[]),
  );
  if (remote != null) m.remote = remote;
  return m;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('sync_pill_test_'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('shortenSyncMessage keeps Sync pill labels concise', () {
    expect(shortenSyncMessage(''), 'Sync');
    expect(shortenSyncMessage('Everything is up to date'), 'Up to date');
    expect(shortenSyncMessage('Asking MacBook…'), 'Syncing…');
    expect(shortenSyncMessage('Reaching MacBook…'), 'Syncing…');
    expect(shortenSyncMessage('Couldn’t sync with MacBook'), 'Failed');
    expect(shortenSyncMessage('Not connected'), 'Offline');
    expect(shortenSyncMessage('Synced 4 songs'), 'Synced');
  });

  test(
    'describeHubNetwork classifies private, public, mobile, VPN, and captive',
    () {
      final m = _manager(dir);
      expect(describeHubNetwork(m).label, 'Offline');

      // Connected on private Wi-Fi
      m.isConnected = true;
      m.client = CompanionClient('192.168.1.7', port: 8945, authToken: 'tok');
      expect(describeHubNetwork(m).label, 'Private Wi-Fi');
      expect(describeHubNetwork(m).encrypted, isFalse);

      // Connected on USB cable
      m.client = CompanionClient('127.0.0.1', port: 8945, authToken: 'tok');
      expect(describeHubNetwork(m).label, 'USB cable');

      // Connected over PQ-mTLS direct on an unknown/public Wi-Fi
      final remote = _FakeRemote(
        fakeStatus: {
          'connected': true,
          'pq': true,
          'path': {
            'selected': {'kind': 'direct', 'addr': 'Ip(10.0.0.5:48945)'},
          },
        },
      );
      final mPub = _manager(dir, remote: remote);
      mPub.isConnected = true;
      mPub.client = CompanionClient('127.0.0.1', port: 43210, authToken: 'tok');
      final pub = describeHubNetwork(mPub);
      expect(pub.label, 'Public Wi-Fi · Direct');
      expect(pub.encrypted, isTrue);
      expect(pub.detail, contains('Post-quantum mTLS'));

      // Mobile relayed
      remote.fakeStatus = {
        'connected': true,
        'pq': true,
        'path': {
          'selected': {'kind': 'relay', 'addr': 'Relay(https://n0.iroh.link)'},
        },
      };
      mPub.networkChanged({'transport': 'cell', 'validated': true});
      expect(describeHubNetwork(mPub).label, 'Mobile · Relay');

      // Captive portal
      mPub.networkChanged({
        'transport': 'wifi',
        'validated': false,
        'captive_portal': true,
      });
      final cap = describeHubNetwork(mPub);
      expect(cap.label, 'Wi-Fi sign-in');
      expect(cap.warn, isTrue);
    },
  );

  testWidgets(
    'SyncPill shows two equal-height pills cleanly on a 340dp width',
    (tester) async {
      final remote = _FakeRemote(
        fakeStatus: {
          'connected': true,
          'pq': true,
          'path': {
            'selected': {'kind': 'direct', 'addr': 'Ip(10.0.0.5:48945)'},
          },
        },
      );
      final m = _manager(dir, remote: remote);
      m.isConnected = true;
      m.client = CompanionClient('127.0.0.1', port: 43210, authToken: 'tok');

      await tester.binding.setSurfaceSize(const Size(340, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SyncPill(manager: m),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Public Wi-Fi · Direct'), findsOneWidget);
      expect(find.text('Sync'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Both pills sit at the exact same height (no added vertical space).
      final pills = find.byType(Material).evaluate().where((e) {
        final w = e.widget as Material;
        return w.shape is StadiumBorder;
      }).toList();
      expect(pills, hasLength(2));
      final h0 = (pills[0].renderObject! as RenderBox).size.height;
      final h1 = (pills[1].renderObject! as RenderBox).size.height;
      expect(h0, closeTo(h1, 0.5));

      // Tapping the network pill opens the frosted details sheet.
      await tester.tap(find.text('Public Wi-Fi · Direct'));
      await tester.pumpAndSettle();
      expect(find.text('Post-quantum mTLS · direct'), findsOneWidget);
    },
  );
}
