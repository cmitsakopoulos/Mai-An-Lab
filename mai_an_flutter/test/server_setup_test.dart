// A server found and set up from the phone (H2): one more computer is looked
// for beside those it has, paired with its PIN, and asked what it keeps.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRole;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/settings/sync_hub.dart';
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/discovery.dart';
import 'package:mai_an_lab/sync/server_setup.dart';
import 'package:mai_an_lab/sync/server_setup_sheet.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

const _tb = 1 << 40;

/// Hears the computers in [on], once.
class _Hears extends BeaconListener {
  _Hears(DeviceFound f, this.on) : super(onDeviceFound: f);
  final List<FakeMac> on;
  @override
  Future<void> start() async {
    for (final m in on) {
      onDeviceFound!({'ip': m.host, 'port': m.port, 'name': m.name});
    }
  }

  @override
  void stop() {}
}

void main() {
  late Directory dir;
  late FakeMac laptop, server;
  late List<String> snacks, keys;
  late AppSyncHost host;
  late CompanionSyncManager m;
  late bool broadcasts;
  final nav = GlobalKey<NavigatorState>();
  final shot = GlobalKey();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('server_setup');
    snacks = [];
    keys = [];
    broadcasts = true;
    NotificationBridge.instance = RecordingBridge();
    laptop = FakeMac()
      ..name = 'Laptop'
      ..uid = 'lap';
    server = FakeMac()
      ..name = 'Server'
      ..host = '192.168.1.40'
      ..token = 'srv'
      ..uid = 'srv-uid'
      ..role = 'server'
      ..setup = const ServerSetup(
        name: 'Server',
        due: true,
        places: [
          ServerPlace(
            path: '/home/me/Music/MaiAn',
            name: 'MaiAn',
            free: 40 << 30,
            total: 100 << 30,
            now: true,
          ),
          ServerPlace(
            path: '/srv/music/MaiAn',
            name: 'music',
            free: 3 * _tb,
            total: 4 * _tb,
          ),
          ServerPlace(
            path: '/mnt/old/MaiAn',
            name: 'old',
            free: _tb,
            writable: false,
          ),
        ],
      );
    host = AppSyncHost(
      prefs: Prefs(dir.path),
      navigator: nav,
      onSnack: (text, {icon, color}) => snacks.add(text),
      library: LibraryController(() => throw UnimplementedError()),
    );
    for (final (k, v) in [
      ('companion_sync_enabled', true),
      ('companion_paired_token', 'tok'),
      ('companion_paired_host', laptop.host),
      ('companion_paired_port', laptop.port),
      ('companion_paired_name', laptop.name),
    ]) {
      await host.savePref(k, v);
    }
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) {
        if (h == server.host && t != null) keys.add(t);
        return FakeCompanionClient(h == server.host ? server : laptop, h, p, t);
      },
      listenerFactory: (f) => _Hears(f, broadcasts ? [laptop, server] : []),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => [laptop.host, server.host],
      deviceName: () async => 'Pixel',
    );
    m.onServerAsks = () => showServerSetupSheet(nav.currentContext!, m);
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

  /// Devices & Sync, on the laptop this phone has.
  Future<void> hub(WidgetTester t, {Size size = const Size(390, 844)}) async {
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
          home: Scaffold(body: SyncHubGroup(manager: m)),
        ),
      ),
    );
    await m.handleDiscoveredServer({'ip': laptop.host, 'port': laptop.port});
    await t.pumpAndSettle();
    expect(m.isConnected, isTrue);
  }

  Future<void> drain(WidgetTester t) async {
    await m.stop();
    await t.pump(const Duration(seconds: 20));
  }

  Future<void> look(WidgetTester t) async {
    await t.scrollUntilVisible(
      find.text('Add a computer'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('Add a computer'));
    await t.pumpAndSettle();
    await t.tap(find.text('Find it nearby'));
    await t.pump();
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
  }

  Future<void> pairServer(WidgetTester t) async {
    await look(t);
    await t.ensureVisible(find.byKey(const ValueKey('nearby-192.168.1.40')));
    await t.tap(find.byKey(const ValueKey('nearby-192.168.1.40')));
    await t.pumpAndSettle();
    expect(find.text('Pair with Server'), findsOneWidget);
    expect(find.textContaining('“maian pin” on the server'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, server.pin);
    await t.tap(find.text('Connect').last);
    await t.pumpAndSettle();
  }

  testWidgets('a new server is found beside the laptop, and set up', (t) async {
    await hub(t);
    await look(t);
    // The laptop is known; the server is new. No key went to it.
    expect(
      find.text('New server · 192.168.1.40\nTap to add it with its PIN'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('nearby-192.168.1.7')), findsNothing);
    expect(keys, isEmpty);
    expect(m.currentComputer?.name, 'Laptop');
    await t.ensureVisible(find.text('Server'));
    await t.pumpAndSettle();
    await save(t, '1-nearby');

    await pairServer(t);
    expect(find.text('Set up Server'), findsWidgets);
    expect(
      find.text('Mai An may not save there yet\n/mnt/old/MaiAn'),
      findsOneWidget,
    );
    expect(
      find.text('3.0 TB free of 4.0 TB\n/srv/music/MaiAn'),
      findsOneWidget,
    );
    await save(t, '2-setup');
    await t.ensureVisible(find.text('The disk “music”'));
    await t.tap(find.text('The disk “music”'));
    await t.pumpAndSettle();
    // Not a disk it can't write to.
    await t.ensureVisible(find.text('The disk “old”'));
    await t.tap(find.text('The disk “old”'));
    await t.pumpAndSettle();
    await save(t, '3-place');
    await t.ensureVisible(find.widgetWithText(FilledButton, 'Set up'));
    await t.tap(find.widgetWithText(FilledButton, 'Set up'));
    await t.pumpAndSettle();
    expect(server.setupAnswers, [
      {'choice': 'mirror', 'format': 'original', 'place': '/srv/music/MaiAn'},
    ]);
    expect(find.byType(ServerSetupSheet), findsNothing);
    expect(snacks.last, 'Server is ready');
    expect(m.serverAsks, isFalse);
    expect(m.computerRole, DeviceRole.server);
    // Both are this phone's now, and the search is done with.
    expect({for (final k in m.known.all) k.name}, {'Laptop', 'Server'});
    expect(find.byKey(const ValueKey('nearby-192.168.1.40')), findsNothing);
    expect(t.takeException(), isNull);
    await drain(t);
  });

  testWidgets('Later: it goes on asking, and says why an answer failed', (
    t,
  ) async {
    await hub(t);
    await pairServer(t);
    await t.ensureVisible(find.text('Later'));
    await t.tap(find.text('Later'));
    await t.pumpAndSettle();
    expect(find.byType(ServerSetupSheet), findsNothing);
    final tile = find.byKey(const ValueKey('server-setup'));
    await t.scrollUntilVisible(
      tile,
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(tile);
    await t.pumpAndSettle();
    server.setupError = const CompanionHttpError(
      'Mai An may not write to /home/me/Music/MaiAn on Server',
      status: 400,
    );
    await t.tap(find.byKey(const ValueKey('keeps-independent')));
    await t.pumpAndSettle();
    final go = find.widgetWithText(FilledButton, 'Set up');
    await t.ensureVisible(go);
    await t.tap(go);
    await t.pumpAndSettle();
    expect(find.textContaining('may not write to'), findsOneWidget);
    expect(m.serverAsks, isTrue);
    // Set up on its page meanwhile: that counts, and the sheet goes.
    server.setupError = const CompanionHttpError(
      'This server is set up already. Its Settings change it.',
      status: 409,
    );
    await t.ensureVisible(go);
    await t.tap(go);
    await t.pumpAndSettle();
    expect(find.byType(ServerSetupSheet), findsNothing);
    expect(m.serverAsks, isFalse);
    expect(tile, findsNothing);
    await drain(t);
  });

  testWidgets('a network that drops broadcasts: every address is tried', (
    t,
  ) async {
    broadcasts = false;
    await hub(t);
    await look(t);
    expect(find.byKey(const ValueKey('nearby-192.168.1.40')), findsOneWidget);
    await drain(t);
  });

  testWidgets('nobody else there', (t) async {
    server.up = false;
    await hub(t);
    await look(t);
    expect(find.textContaining('No other computer answered'), findsOneWidget);
    expect(m.isConnected, isTrue);
    await drain(t);
  });

  testWidgets('a library too big for its folder: the biggest disk', (t) async {
    m.sizeOfLibrary = () async => 60 << 30;
    await hub(t);
    await pairServer(t);
    expect(
      find.textContaining('The files as they are: 60.0 GB now.'),
      findsOneWidget,
    );
    expect(find.textContaining('not all of it fits'), findsNothing);
    await t.ensureVisible(find.text('The folder it uses now'));
    await t.tap(find.text('The folder it uses now'));
    await t.pumpAndSettle();
    expect(find.textContaining('not all of it fits'), findsOneWidget);
    await save(t, '4-too-small');
    await drain(t);
  });

  testWidgets('a small screen with big text', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await hub(t, size: const Size(320, 568));
    await pairServer(t);
    expect(find.byType(ServerSetupSheet), findsOneWidget);
    await t.ensureVisible(find.widgetWithText(FilledButton, 'Set up'));
    expect(t.takeException(), isNull);
    await drain(t);
  });
}
