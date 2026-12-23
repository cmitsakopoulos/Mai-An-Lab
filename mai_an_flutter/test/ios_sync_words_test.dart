// iPhone wording in Settings → Devices & Sync (5.3): the Connection ⓘ
// names the controls as they are (Add a computer › Type its address) and says
// how the link reaches the Mac away from home; the Streaming ⓘ says what
// "metered" means in iOS's own words. Android keeps its texts: this host
// isn't iOS, so the sheets here must show them unchanged.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show StreamCache;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/settings/sync_hub.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/app_sync_host.dart';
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
      devices: () => [],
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

    // Add a computer › Type its address, as the iPhone's Connection ⓘ says.
    await tester.ensureVisible(find.text('Add a computer'));
    await tester.tap(find.text('Add a computer'));
    await tester.pumpAndSettle();
    expect(find.text('Type its address'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    // Not iOS here: Android's Connection ⓘ, as before.
    final about = find.bySemanticsLabel('About Connection');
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
