// iPhone wording in Settings → Devices & Sync (5.3): the Devices ⓘ
// names the controls as they are (Add a computer › Type its address) and says
// how the link reaches the Mac away from home; the Streaming ⓘ says what
// "metered" means in iOS's own words. Android keeps its texts: this host
// isn't iOS, so the sheets here must show them unchanged.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show StreamCache;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/settings/keep_sections.dart' show iosMeteredWords;
import 'package:mai_an_lab/settings/sync_hub.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/p2p_link.dart' show p2pRelayTip, p2pWhyRelayed;
import 'package:mai_an_lab/sync/remote_link.dart' show RemoteLink;
import 'package:mai_an_lab/sync/sync_dialogs.dart' show TransferDialog;
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

class _Clock extends Stopwatch {
  _Clock(this.binding) : _t0 = binding.clock.now();
  final TestWidgetsFlutterBinding binding;
  final DateTime _t0;
  @override
  Duration get elapsed => binding.clock.now().difference(_t0);
}

/// The remote link is there, and knows no computer yet.
class _NotYet extends RemoteLink {
  _NotYet() : super(lib: null, pref: (_) => null, savePref: (_, _) async {});
  @override
  bool get available => true;
  @override
  bool get enrolled => false;
}

/// Both on one Wi-Fi that keeps devices apart.
const _apart = <String, Object?>{
  'connected': true,
  'path': {
    'selected': {'kind': 'relay'},
  },
  'net': {'udp_v4': true, 'global_v4': '203.0.113.5:48945'},
  'peer_addrs': ['203.0.113.5:61022'],
};

/// The link to the computer goes through the relay on that Wi-Fi.
class _Relayed extends _NotYet {
  @override
  bool carries(String host, int port) => true;
  @override
  Map<String, Object?> status() => _apart;
}

class _Costly implements TransferPrompt {
  @override
  String get macName => 'Studio Mac';
  @override
  List<Map<String, Object?>> get transfers => [
    {'title': 'Song', 'artist': 'Artist'},
  ];
  @override
  String get summary => '1 track · FLAC';
  @override
  String? get cost => 'About 120 MB, through a relay.';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('the iPhone texts name what is there', () {
    expect(iosConnectionInfo, contains('Add a computer › Type its address'));
    expect(iosConnectionInfo, contains('paired by QR code'));
    expect(iosConnectionInfo, contains('through the relay'));
    expect(iosConnectionInfo, isNot(contains('Remote')));
    expect(
      iosMeteredWords,
      'A metered network is mobile data, a Personal Hotspot, or a Wi-Fi in '
      'Low Data Mode.',
    );
  });

  test('stuck on the relay: an iPhone is not told to plug in a cable', () {
    String tip(Map<String, Object?> net, {required bool iphone}) => p2pRelayTip(
      {
        'connected': true,
        'path': {
          'selected': {'kind': 'relay'},
        },
        'net': net,
        'peer_addrs': ['203.0.113.5:61022'],
      },
      name: 'Studio Mac',
      iphone: iphone,
    )!.detail;
    // A cable alone carries nothing on an iPhone: it takes Personal Hotspot.
    for (final net in const [
      {'udp_v4': true, 'global_v4': '203.0.113.5:48945'},
      {'udp_v4': false},
    ]) {
      expect(tip(net, iphone: true), contains('Personal Hotspot'));
      expect(tip(net, iphone: true), isNot(contains('cable')));
      expect(tip(net, iphone: false), contains('USB cable'));
    }
  });

  // The Companion shows this one too, for a phone of either kind.
  test('devices kept apart: said as before unless the phone asks', () {
    expect(
      p2pWhyRelayed(_apart),
      'This network keeps devices apart (client isolation), so they meet '
      'through the relay. A USB cable, or a hotspot one of them joins, is '
      'much faster',
    );
  });

  testWidgets(
    'Sync names no cable on an iPhone: waiting songs, what this phone '
    'keeps, and why the relay',
    (tester) async {
      final iphone = defaultTargetPlatform == TargetPlatform.iOS;
      final dir = Directory.systemTemp.createTempSync('ios_sync_cable');
      addTearDown(() => dir.deleteSync(recursive: true));
      NotificationBridge.instance = RecordingBridge();
      final mac = FakeMac();
      final host =
          AppSyncHost(
              prefs: Prefs(dir.path),
              navigator: GlobalKey<NavigatorState>(),
              onSnack: (text, {icon, color}) {},
              library: LibraryController(() => throw UnimplementedError()),
              queue: FakeTransferQueue(),
            )
            ..savePref('companion_sync_enabled', true)
            ..savePref('companion_paired_token', 'tok')
            ..savePref('companion_paired_host', mac.host)
            ..savePref('companion_paired_port', mac.port)
            ..savePref('companion_paired_name', mac.name);
      final m = host.manager = CompanionSyncManager(
        host,
        clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
        listenerFactory: (f) => FakeListener(f, []),
        localIp: () async => '192.168.1.20',
        sweep: (ip, port) async => const [],
        deviceName: () async => 'Phone',
        clock: _Clock(tester.binding),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Scaffold(body: SyncHubGroup(manager: m)),
        ),
      );
      await m.handleDiscoveredServer({'ip': mac.host, 'port': mac.port});
      await tester.pumpAndSettle();
      m
        ..heldForHome = 2
        ..notifyListeners();
      await tester.pumpAndSettle();
      expect(
        find.text(
          iphone
              ? 'Waiting for a free connection: home, the computer on your '
                    'Personal Hotspot, or a direct path on Wi-Fi'
              : 'Waiting for a free connection: home, the cable, or a direct '
                    'path on Wi-Fi',
        ),
        findsOneWidget,
      );

      final about = find.bySemanticsLabel('About What it keeps');
      await tester.scrollUntilVisible(
        about,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(about);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          iphone
              ? 'Songs come on Wi-Fi or with the computer on your Personal '
                    'Hotspot only, never over mobile data.'
              : 'Songs come on Wi-Fi or the cable only, never over mobile '
                    'data.',
        ),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      m.remote = _Relayed();
      expect(
        m.dialLine,
        startsWith(
          iphone
              ? 'Through the relay: this network keeps devices apart (client '
                    'isolation), so they meet through the relay. The computer '
                    "on this phone's Personal Hotspot is much faster"
              : 'Through the relay: this network keeps devices apart (client '
                    'isolation), so they meet through the relay. A USB cable, '
                    'or a hotspot one of them joins, is much faster',
        ),
      );
      await m.stop();
      await tester.pump(const Duration(seconds: 20));
    },
    variant: TargetPlatformVariant.mobile(),
  );

  testWidgets(
    'no answer from a typed address: what helps on this phone',
    (tester) async {
      final said = explainConnectError(TimeoutException('x'), '10.0.0.4', 1);
      final iphone = defaultTargetPlatform == TargetPlatform.iOS;
      expect(
        said,
        endsWith(
          iphone
              ? "Then only your phone's Personal Hotspot will work."
              : "Then only your phone's hotspot or a USB cable will work.",
        ),
      );
    },
    variant: TargetPlatformVariant.mobile(),
  );

  testWidgets(
    'songs that wait: what counts as a free connection',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: TransferDialog(prompt: _Costly()),
        ),
      );
      final iphone = defaultTargetPlatform == TargetPlatform.iOS;
      expect(
        find.text(
          'About 120 MB, through a relay. Left alone they wait for a free '
          'connection (home, '
          '${iphone ? 'the computer on your Personal Hotspot' : 'the cable'}, '
          'or a direct path on Wi-Fi); Download fetches them now.',
        ),
        findsOneWidget,
      );
    },
    variant: TargetPlatformVariant.mobile(),
  );

  testWidgets(
    'away from home before the first link: how to get it',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('ios_sync_away');
      addTearDown(() => dir.deleteSync(recursive: true));
      final mac = FakeMac()..up = false;
      final host =
          AppSyncHost(
              prefs: Prefs(dir.path),
              navigator: GlobalKey<NavigatorState>(),
              onSnack: (text, {icon, color}) {},
              library: LibraryController(() => throw UnimplementedError()),
              queue: FakeTransferQueue(),
            )
            ..savePref('companion_sync_enabled', true)
            ..savePref('companion_paired_token', 'tok');
      final m = host.manager = CompanionSyncManager(
        host,
        clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
        listenerFactory: (f) => FakeListener(f, []),
        localIp: () async => '10.0.0.20',
        sweep: (ip, port) async => const [],
        deviceName: () async => 'Phone',
        clock: _Clock(tester.binding),
      )..remote = _NotYet();
      final iphone = defaultTargetPlatform == TargetPlatform.iOS;
      expect(
        m.remoteTrouble,
        'Away from home this phone reaches the computer once it has '
        'connected at home or over '
        '${iphone ? 'Personal Hotspot' : 'the cable'}, '
        'or scanned its QR code.',
      );
      await m.stop();
      await tester.pump(const Duration(seconds: 20));
    },
    variant: TargetPlatformVariant.mobile(),
  );

  testWidgets(
    'an iPhone looks on its network, and says so',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('ios_sync_find');
      addTearDown(() => dir.deleteSync(recursive: true));
      NotificationBridge.instance = RecordingBridge();
      final mac = FakeMac()..up = false;
      final nav = GlobalKey<NavigatorState>();
      final host = AppSyncHost(
        prefs: Prefs(dir.path),
        navigator: nav,
        onSnack: (text, {icon, color}) {},
        library: LibraryController(() => throw UnimplementedError()),
        queue: FakeTransferQueue(),
      )..savePref('companion_sync_enabled', true);
      var ip = '192.168.1.20';
      final m = host.manager = CompanionSyncManager(
        host,
        clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
        listenerFactory: (f) => FakeListener(f, []),
        localIp: () async => ip,
        sweep: (ip, port) async => const [],
        deviceName: () async => 'iPhone',
        clock: _Clock(tester.binding),
      );
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          theme: Tokens.theme(),
          home: Scaffold(body: SyncHubGroup(manager: m)),
        ),
      );
      await tester.pump();
      await tester.ensureVisible(find.text('Add a computer'));
      await tester.tap(find.text('Add a computer'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Find it nearby'), findsOneWidget);
      expect(find.text('On this network'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await tester.pump(const Duration(milliseconds: 600));

      for (final at in ['192.168.1.20', '100.64.0.9']) {
        ip = at;
        String? said;
        unawaited(m.findMac().then((s) => said = s));
        for (var i = 0; i < 60 && said == null; i++) {
          await tester.pump(const Duration(milliseconds: 250));
        }
        expect(said, contains('Personal Hotspot'), reason: at);
        expect(said, isNot(contains('cable')), reason: at);
      }
      await m.stop();
      await tester.pump(const Duration(seconds: 20));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('the menu still has the row the iPhone text names; Android '
      'texts unchanged here', (tester) async {
    final dir = Directory.systemTemp.createTempSync('ios_sync_words');
    addTearDown(() => dir.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    NotificationBridge.instance = RecordingBridge();
    final mac = FakeMac();
    final nav = GlobalKey<NavigatorState>();
    final host = AppSyncHost(
      prefs: Prefs(dir.path),
      navigator: nav,
      onSnack: (text, {icon, color}) {},
      library: LibraryController(() => throw UnimplementedError()),
      queue: FakeTransferQueue(),
    );
    host
      ..savePref('companion_sync_enabled', true)
      ..savePref('companion_paired_token', 'tok')
      ..savePref('companion_paired_host', mac.host)
      ..savePref('companion_paired_port', mac.port)
      ..savePref('companion_paired_name', mac.name);
    final m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => const [],
      deviceName: () async => 'iPhone',
      clock: _Clock(tester.binding),
    );
    final prefs = <String, Object?>{};
    m.streamer = SongStreamer(
      cache: StreamCache(dir),
      copies: (_) async => [],
      devices: ({fill = false}) => [],
      metered: () async => false,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: Tokens.theme(),
        home: Scaffold(body: SyncHubGroup(manager: m)),
      ),
    );
    await m.handleDiscoveredServer({'ip': mac.host, 'port': mac.port});
    await tester.pumpAndSettle();

    // Add a computer › Type its address, as the iPhone's Devices ⓘ says.
    await tester.ensureVisible(find.text('Add a computer'));
    await tester.tap(find.text('Add a computer'));
    await tester.pumpAndSettle();
    expect(find.text('Type its address'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    // Not iOS here: Android's Devices ⓘ, as before.
    final about = find.bySemanticsLabel('About Devices');
    await tester.scrollUntilVisible(
      about,
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(about);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Finds your computer by itself: over USB, Wi-Fi'),
      findsOneWidget,
    );
    expect(find.textContaining('Personal Hotspot'), findsNothing);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    // And Android's Streaming ⓘ, as before.
    final info = find.bySemanticsLabel('About Streaming');
    await tester.scrollUntilVisible(
      info,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(info);
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        'A metered network is mobile data, or a Wi-Fi the phone marks '
        'as metered (a hotspot, a capped plan). On other networks songs '
        'stream as the original.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Low Data Mode'), findsNothing);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    await m.stop();
    await tester.pump(const Duration(seconds: 20));
  });
}
