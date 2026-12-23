import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/settings/settings_page.dart' show SettingsPage;
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/together/together_screen.dart';
import 'package:mai_an_lab/ui/frost.dart' show ShellInsets;
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

class _Friends extends ChangeNotifier implements PhoneFriends {
  @override
  Map<String, Object?> state = {
    'name': 'Lab',
    'available': true,
    'friends': [
      for (var i = 0; i < 40; i++)
        {'identity': 'f$i', 'name': 'Friend $i', 'state': 'friend'},
    ],
  };
  @override
  Future<void> tick() async {}
  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async => {'chats': <Object?>[]};
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Map<String, Object?> _net({bool streaming = true}) => {
  'me': {'name': 'Studio Mac', 'role': 'companion'},
  'streams': [
    if (streaming)
      {
        'id': 's1',
        'song': 'Isobel',
        'from': 'Studio Mac',
        'to': 'Pixel',
        'format': 'FLAC',
        'rate': 8192,
      },
  ],
  'graph': {
    'v': 2,
    'here': 'mac',
    'nodes': [
      {
        'uid': 'mac',
        'name': 'Studio Mac',
        'role': 'companion',
        'here': true,
        'state': 'here',
      },
      {'uid': 'pix', 'name': 'Pixel', 'role': 'phone', 'state': 'up'},
    ],
    'edges': [
      {'a': 'mac', 'b': 'pix', 'path': 'lan'},
    ],
  },
};

void main() {
  late FakeMac mac;
  late CompanionSyncManager m;
  final opened = <SettingsPage>[];

  Future<void> page(WidgetTester t, Size size, {double text = 1}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    t.view.padding = const FakeViewPadding(top: 32, bottom: 24);
    addTearDown(t.view.reset);
    NotificationBridge.instance = RecordingBridge();
    opened.clear();
    final dir = Directory.systemTemp.createTempSync('hub');
    addTearDown(() => dir.deleteSync(recursive: true));
    mac = FakeMac()..networkInfo = _net();
    final nav = GlobalKey<NavigatorState>();
    final host =
        AppSyncHost(
            prefs: Prefs(dir.path),
            navigator: nav,
            onSnack: (_, {icon, color}) {},
            library: LibraryController(() => throw UnimplementedError()),
            queue: FakeTransferQueue(),
          )
          ..savePref('companion_sync_enabled', true)
          ..savePref('companion_paired_token', 'tok')
          ..savePref('companion_paired_host', mac.host)
          ..savePref('companion_paired_port', mac.port)
          ..savePref('companion_paired_name', mac.name);
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, tk, n) => FakeCompanionClient(mac, h, p, tk),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.168.1.20',
      sweep: (a, b) async => const [],
      deviceName: () async => 'Pixel',
    );
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: Tokens.theme(),
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)),
          child: child!,
        ),
        home: Scaffold(
          body: ShellInsets(
            bottom: 152,
            child: TogetherScreen(
              friends: _Friends(),
              sync: m,
              onOpenSettings: ([_]) {},
              onOpenPage: opened.add,
            ),
          ),
        ),
      ),
    );
    await m.handleDiscoveredServer({'ip': mac.host, 'port': mac.port});
    await _settle(t);
  }

  Future<void> end(WidgetTester t) async {
    await m.stop();
    await t.pump(const Duration(seconds: 20));
    await t.pumpWidget(const SizedBox());
  }

  testWidgets('devices and friends share the page, one at a time', (t) async {
    await page(t, const Size(412, 915));
    expect(find.text('This phone'), findsOneWidget);
    expect(find.text('Studio Mac'), findsOneWidget);
    expect(find.text('Friend 0'), findsNothing);
    final middle = t.getCenter(find.byKey(const ValueKey('pix')));

    await t.tap(find.text('Friends'));
    await _settle(t);
    expect(find.text('You'), findsOneWidget);
    expect(find.text('Friend 0'), findsOneWidget);
    expect(find.text('This phone'), findsNothing);
    // The middle stays where it is.
    final you = t.getCenter(find.byKey(const ValueKey('+me')));
    expect((you - middle).distance, lessThan(12));
    expect(m.graphMemory.lens, 'friends', reason: 'it opens here next time');
    await t.tap(find.text('All friends').last);
    expect(opened, [SettingsPage.friends]);

    await t.tap(find.text('Devices'));
    await _settle(t);
    expect(find.text('This phone'), findsOneWidget);
    await t.tap(find.text('Devices & Sync'));
    expect(opened.last, SettingsPage.companion);
    await end(t);
  });

  testWidgets('a stream that ends leaves the card on the friends view too', (
    t,
  ) async {
    await page(t, const Size(412, 915));
    expect(find.textContaining('Isobel'), findsOneWidget);
    await t.tap(find.text('Friends'));
    await _settle(t);
    expect(find.textContaining('Isobel'), findsOneWidget);
    mac.networkInfo = _net(streaming: false);
    await t.pump(const Duration(seconds: 5));
    await _settle(t);
    expect(find.textContaining('Isobel'), findsNothing);
    await end(t);
  });

  for (final (size, text) in const [
    (Size(320, 568), 1.0),
    (Size(360, 640), 1.0),
    (Size(390, 844), 1.6),
    (Size(844, 390), 1.0),
    (Size(834, 1194), 1.0),
    (Size(1194, 834), 1.0),
  ]) {
    testWidgets('fits $size at text $text', (t) async {
      await page(t, size, text: text);
      expect(t.takeException(), isNull);
      expect(find.text('This phone'), findsOneWidget);
      await t.tap(find.text('Friends'));
      await _settle(t);
      expect(t.takeException(), isNull);
      expect(find.text('You'), findsOneWidget);
      await end(t);
    });
  }
}

/// The page polls, so it never settles: long enough for any move.
Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 150));
  }
}
