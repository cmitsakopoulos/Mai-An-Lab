// Devices & Sync as one page: a card for each device, the music on this
// phone, and the rest. With SHOT and FONTS set it leaves pictures.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show DeviceRecord, DeviceRole, FormatProfile, KeepLook, StreamCache;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/settings/device_card.dart';
import 'package:mai_an_lab/settings/sync_hub.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/companion_client.dart' show FeatureRow;
import 'package:mai_an_lab/sync/keep_here.dart' show SyncChoice;
import 'package:mai_an_lab/sync/known_computers.dart';
import 'package:mai_an_lab/sync/offload_library.dart';
import 'package:mai_an_lab/sync/reachability.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'reachability_test.dart' show FakePlatform;
import 'sync_fakes.dart';

class _Analysed implements OffloadLibrary {
  @override
  Future<List<String>?> tracksMissingFeatures() async => const [];
  @override
  Future<void> storeFeatureRows(List<FeatureRow> rows) async {}
  @override
  Future<void> rebuildSimilarityGraph() async {}
}

void main() {
  late Directory dir;
  late FakeMac server;
  late AppSyncHost host;
  late CompanionSyncManager m;
  final nav = GlobalKey<NavigatorState>(), shot = GlobalKey();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('devices_page');
    NotificationBridge.instance = RecordingBridge();
    server = FakeMac()
      ..name = 'OptiPlex'
      ..uid = 'srv'
      ..role = 'server';
    host = AppSyncHost(
      prefs: Prefs(dir.path),
      navigator: nav,
      onSnack: (text, {icon, color}) {},
      library: LibraryController(() => throw UnimplementedError()),
    );
    for (final (k, v) in [
      ('companion_sync_enabled', true),
      ('companion_paired_token', 'tok'),
      ('companion_paired_host', server.host),
      ('companion_paired_port', server.port),
      ('companion_paired_name', server.name),
    ]) {
      await host.savePref(k, v);
    }
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(server, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => const [],
      deviceName: () async => 'Pixel 8',
    );
    await m.known.remember(
      KnownComputer(
        token: 'air',
        name: 'MacBook Air',
        uid: 'air',
        host: '10.0.0.4',
        role: 'companion',
        last: DateTime.now()
            .subtract(const Duration(days: 5, hours: 1))
            .millisecondsSinceEpoch,
      ),
    );
    m.household = [
      DeviceRecord(
        uid: 'old',
        name: 'Old phone',
        kind: 'phone',
        role: DeviceRole.phone,
        seen: DateTime.now().subtract(const Duration(days: 9, hours: 1)),
      ),
    ];
    m.keepLook = const KeepLook(
      songs: 412,
      bytes: 3650722201,
      done: 386,
      stays: 5,
      coming: 21,
      swap: [],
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
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> save(WidgetTester t, String name) async {
    final out = Platform.environment['SHOT'];
    if (out == null) return;
    await t.runAsync(() async {
      final o = shot.currentContext!.findRenderObject()!;
      final img = await (o as RenderRepaintBoundary).toImage(pixelRatio: 2);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> fonts() async {
    final at = Platform.environment['FONTS'];
    if (at == null) return;
    for (final (family, files) in [
      (
        'Roboto',
        ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf'],
      ),
      ('MaterialIcons', ['MaterialIcons-Regular.otf']),
    ]) {
      final l = FontLoader(family);
      for (final f in files) {
        final b = File('$at/$f').readAsBytesSync();
        l.addFont(Future.value(ByteData.sublistView(b)));
      }
      await l.load();
    }
  }

  Future<void> page(
    WidgetTester t, {
    Size size = const Size(412, 915),
    double text = 1,
    bool connect = true,
  }) async {
    await t.runAsync(fonts);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      RepaintBoundary(
        key: shot,
        child: MaterialApp(
          navigatorKey: nav,
          debugShowCheckedModeBanner: false,
          theme: Tokens.theme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(text)),
            child: child!,
          ),
          home: Scaffold(
            appBar: AppBar(title: const Text('Devices & Sync')),
            body: SyncHubGroup(manager: m, library: _Analysed()),
          ),
        ),
      ),
    );
    if (connect) {
      await m.handleDiscoveredServer({'ip': server.host, 'port': server.port});
    }
    await t.pumpAndSettle();
  }

  Future<void> drain(WidgetTester t) async {
    await m.stop();
    await t.pump(const Duration(seconds: 20));
  }

  DeviceLink linkOf(WidgetTester t, String name) => t
      .widget<DeviceCard>(
        find.ancestor(of: find.text(name), matching: find.byType(DeviceCard)),
      )
      .link;

  testWidgets('each device says how it is reached; the lost one is red', (
    t,
  ) async {
    await page(t);
    expect(linkOf(t, 'OptiPlex'), DeviceLink.on);
    // A laptop may be shut: grey, not red.
    expect(linkOf(t, 'MacBook Air'), DeviceLink.away);
    // Never this phone's to reach: no card of its own.
    expect(find.text('Old phone'), findsOneWidget);
    expect(find.text('Other devices'), findsOneWidget);
    expect(find.text('Not connected · last used 5 days ago'), findsOneWidget);
    // The one in use comes first, with the only switch.
    expect(
      t.widget<DeviceCard>(find.byType(DeviceCard).first).name,
      'OptiPlex',
    );
    expect(find.byKey(const ValueKey('sync-switch')), findsOneWidget);
    await save(t, 'page');

    // Its options open inside it, under the switch.
    expect(find.text('Sync now'), findsNothing);
    await t.tap(find.text('OptiPlex'));
    await t.pumpAndSettle();
    expect(find.text('Sync now'), findsOneWidget);
    // The server is the one used: nothing to choose.
    expect(find.text('Always use this one'), findsNothing);
    expect(
      t.getTopLeft(find.text('Sync now')).dy,
      greaterThan(
        t.getBottomLeft(find.byKey(const ValueKey('sync-switch'))).dy,
      ),
    );
    await save(t, 'options');
    await t.tap(find.text('OptiPlex'));
    await t.pumpAndSettle();
    expect(find.text('Sync now'), findsNothing);

    // Another computer's: use it instead.
    await t.tap(find.text('MacBook Air'));
    await t.pumpAndSettle();
    expect(find.text('Use this computer'), findsOneWidget);
    await t.tap(find.text('MacBook Air'));
    await t.pumpAndSettle();

    // The link goes: the same card turns red.
    m.goodbye('sleep');
    await t.pumpAndSettle();
    expect(linkOf(t, 'OptiPlex'), DeviceLink.lost);
    expect(find.byIcon(Icons.close_rounded), findsNWidgets(2));
    await save(t, 'lost');
    // Switched off by hand nothing is lost.
    await m.stop();
    await t.pumpAndSettle();
    expect(linkOf(t, 'OptiPlex'), DeviceLink.idle);
    expect(linkOf(t, 'MacBook Air'), DeviceLink.idle);
    await save(t, 'off');
    await drain(t);
  });

  testWidgets('what it keeps and streaming open where they stand', (t) async {
    await page(t);
    Future<void> tap(String label) async {
      await t.ensureVisible(find.text(label).last);
      await t.pumpAndSettle();
      await t.tap(find.text(label).last);
      await t.pumpAndSettle();
      // A quality stands a moment before it counts.
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    await tap('What it keeps');
    expect(find.text('Songs I choose'), findsOneWidget);
    expect(find.text('Auto'), findsOneWidget);
    expect(find.text('Shrink songs already here'), findsNothing);
    await save(t, 'keeps');
    // The quality is a pick like any other.
    await tap('Quality');
    await save(t, 'quality');
    await tap('Original');
    expect(m.keepHere.choice, SyncChoice.independent);
    expect(m.keepHere.format, FormatProfile.original);
    // Named, the one Automatic takes is a pick too.
    await tap('Auto');
    expect(m.keepHere.automatic, isTrue);
    await tap('Opus');
    expect(m.keepHere.automatic, isFalse);
    expect(m.keepHere.format, FormatProfile.opus192);
    await tap('Every song');
    expect(m.keepHere.choice, SyncChoice.mirror);
    expect(m.keepHere.format, FormatProfile.opus192);
    await save(t, 'keeps_every');
    await tap('What it keeps');
    await tap('Streaming');
    // Only once songs stream over mobile data at all.
    expect(find.text('On Wi-Fi'), findsOneWidget);
    expect(find.text('On mobile data'), findsNothing);
    await m.streamer!.setMode(StreamMode.always);
    await t.pumpAndSettle();
    await tap('On mobile data');
    await save(t, 'streaming_data');
    await tap('AAC');
    expect(m.streamer!.quality.onMetered, FormatProfile.aac192);
    expect(m.streamer!.quality.unmetered, FormatProfile.original);
    // Off until asked for; the phone's own files play as ever.
    expect(m.streamer!.playOriginals, isFalse);
    await tap('Play the original when connected');
    expect(m.streamer!.playOriginals, isTrue);
    await save(t, 'streaming');
    expect(t.takeException(), isNull);
    await drain(t);
  });

  testWidgets('without a server any computer will do, and one can be pinned', (
    t,
  ) async {
    server
      ..role = 'companion'
      ..name = 'Desktop';
    await host.savePref('companion_paired_name', 'Desktop');
    await page(t);
    expect(linkOf(t, 'Desktop'), DeviceLink.on);
    await t.tap(find.text('Desktop'));
    await t.pumpAndSettle();
    await t.tap(find.text('Always use this one'));
    await t.pumpAndSettle();
    expect(m.pinnedToken, 'tok');
    await drain(t);
  });

  testWidgets('a phone on its own misses nothing', (t) async {
    host = AppSyncHost(
      prefs: Prefs('${dir.path}/new'),
      navigator: nav,
      onSnack: (text, {icon, color}) {},
      library: LibraryController(() => throw UnimplementedError()),
    );
    final st = m.streamer;
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(server, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => const [],
      deviceName: () async => 'Pixel 8',
    )..streamer = st;
    m.household = [];
    m.keepLook = const KeepLook(
      songs: 412,
      bytes: 3650722201,
      done: 412,
      stays: 0,
      coming: 0,
      swap: [],
    );
    await page(t, connect: false);
    expect(linkOf(t, 'Just this phone'), DeviceLink.idle);
    expect(
      find.textContaining('Mai An works fully on its own'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    // Only about sharing, so not here yet; nothing else goes.
    expect(find.text('What it keeps'), findsNothing);
    expect(find.text('Analysis on the computer'), findsNothing);
    expect(find.text('Add a computer'), findsOneWidget);
    expect(find.text('Other devices'), findsNothing);
    await save(t, 'alone');
    expect(t.takeException(), isNull);
    await drain(t);
  });

  testWidgets('More: the limits of Stay reachable only while it is on', (
    t,
  ) async {
    final reach = m.reachability = Reachability(FakePlatform());
    await page(t);
    await t.scrollUntilVisible(
      find.text('Analysis on the computer'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    expect(find.text('MORE'), findsOneWidget);
    expect(find.text('Every song is analysed'), findsOneWidget);
    expect(find.text('When it turns off'), findsNothing);
    reach
      ..on = true
      ..notifyListeners();
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Analysis on the computer'));
    await t.pumpAndSettle();
    expect(find.text('When it turns off'), findsOneWidget);
    await save(t, 'more');
    expect(t.takeException(), isNull);
    await drain(t);
  });

  for (final (size, text) in [
    (const Size(320, 568), 1.6),
    (const Size(915, 412), 1.0),
  ]) {
    testWidgets('fits $size at text $text', (t) async {
      await page(t, size: size, text: text);
      for (final name in ['OptiPlex', 'What it keeps', 'Streaming']) {
        final f = find.text(name);
        await t.scrollUntilVisible(
          f,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: name);
      }
      await drain(t);
    });
  }
}
