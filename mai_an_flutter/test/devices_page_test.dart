// Devices & Sync as one page: a card for each device, the music on this
// phone, and the rest. With SHOT and FONTS set it leaves pictures.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        DeviceRecord,
        DeviceRole,
        FormatProfile,
        KeepFrom,
        KeepLook,
        StreamCache;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/settings/device_card.dart';
import 'package:mai_an_lab/settings/sync_hub.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/companion_client.dart' show FeatureRow;
import 'package:mai_an_lab/sync/keep_here.dart' show SyncChoice;
import 'package:mai_an_lab/settings/drive_rows.dart' show DriveTile;
import 'package:mai_an_lab/sync/drive_here.dart';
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

/// Two drives' answers.
Map<String, Object?> _drives(Map<String, Object?> b) => switch (b['do']) {
  'options' => {
    'sources': [
      if (b['key'] == 'own')
        {'of': 'loc:one', 'name': 'One Touch', 'songs': 1256, 'drive': 'one'}
      else
        {
          'of': 'loc:own',
          'name': "This computer's own disk",
          'songs': 1271,
          'drive': 'own',
        },
      {'of': 'dev:pixel', 'name': 'Pixel 8', 'songs': 212},
    ],
    'playlists': [
      {'uid': 'l1', 'name': 'Morning', 'songs': 32, 'on': true},
      {'uid': 'l2', 'name': 'Gym', 'songs': 25},
    ],
    'library': 1271,
    'look': const <String, Object?>{},
    'formats': [for (final f in FormatProfile.deviceFormats) f.wire],
  },
  'rule' => {
    'rule': {'from': b['from'], 'of': b['of'], 'format': b['format']},
    'rule_label': 'Mirror of the whole library',
    'format_label': 'Opus 192',
    'places': const <Object?>[],
  },
  'once' => {
    'songs': 1040,
    'have': 231,
    'bytes': 5600000000,
    'free': 64000000000,
  },
  'fixed' => {'fixed': ?b['accepts'], 'places': const <Object?>[]},
  'look' => {
    'clean': {
      'what': 'clean',
      'running': true,
      'done': 840,
      'total': 1256,
      'rows': [
        for (final (i, t) in [
          ('Sleep Monëy', 'Yeat'),
          ('Blessed Hellride', 'Black Label Society'),
          ('4 My People', 'Missy Elliott'),
          ('Come On Home', 'Franz Ferdinand'),
        ].indexed)
          {
            'title': t.$1,
            'artist': t.$2,
            'marks': [
              {'name': 'Pixel 8', 'ok': i != 1},
              {'name': "This computer's own disk", 'ok': false},
            ],
          },
      ],
    },
  },
  'looked' => {
    'clean': {'what': 'clean', 'result': _gone, 'at': 0},
    'check': {
      'what': 'check',
      'at': DateTime.now().millisecondsSinceEpoch,
      'result': {
        'seen': 1278,
        'damaged': {'n': 2, 'nowhere': 1, 'songs': _some},
        'missing': {'n': 1, 'nowhere': 0, 'songs': _some},
        'doubles': {'n': 3, 'bytes': 94000000, 'songs': _some},
        'lossy': {'n': 6, 'songs': _some},
      },
    },
  },
  _ => const {'files': 212, 'bytes': 6100000000, 'kept': 0},
};

const _some = [
  {'title': 'Gbg', 'artist': 'M24, Stickz'},
  {'title': 'Authentic', 'artist': '36'},
];

const _gone = {
  'files': 212,
  'bytes': 6100000000,
  'where': {'Pixel 8': 212},
  'songs': _some,
};

void main() {
  late Directory dir;
  late FakeMac server;
  late AppSyncHost host;
  late CompanionSyncManager m;
  late DriveHere drive;
  final nav = GlobalKey<NavigatorState>(), shot = GlobalKey();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('devices_page');
    NotificationBridge.instance = RecordingBridge();
    server = FakeMac()
      ..name = 'OptiPlex'
      ..uid = 'srv'
      ..role = 'server'
      ..drives = _drives;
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
    // As its last ping said.
    await host.savePref(
      'companion_places',
      jsonEncode({
        'name': server.name,
        'places': [
          {
            'key': 'own',
            'locs': ['own'],
            'drive': false,
            'here': true,
            'songs': 1271,
            'bytes': 7310000000,
            'types': {'OPUS': 1256, 'FLAC': 9, 'AAC': 4, 'MP3': 2},
            'folders': ['/home/me/Music/MaiAn'],
            'free': 64000000000,
            'total': 124000000000,
            'rule': {'from': 'same', 'of': 'loc:one', 'format': 'opus_192k'},
            'rule_label': 'Mirror of One Touch',
            'format_label': 'Opus 192',
            'accepts': ['quality'],
            'work': {'left': 0},
          },
          {
            'name': 'One Touch',
            'key': 'one',
            'locs': ['one'],
            'into': true,
            'drive': true,
            'here': true,
            'songs': 1256,
            'bytes': 57660000000,
            'types': {'FLAC': 1278},
            'folders': ['/mnt/onetouch/Music'],
            'free': 870000000000,
            'total': 931000000000,
            'rule': {'from': 'chosen', 'format': 'original'},
            'rule_label': 'Independent',
            'format_label': 'Original',
            'accepts': ['lossless', 'quality'],
            'work': {'left': 0},
          },
        ],
      }),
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
            body: SyncHubGroup(
              manager: m,
              library: _Analysed(),
              drive: drive = DriveHere(m, null),
            ),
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

  Finder driveRow(String name) =>
      find.byWidgetPredicate((w) => w is DriveTile && w.title == name);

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

  testWidgets('the disks the music is on, and which one is not plugged in', (
    t,
  ) async {
    await page(t);
    await t.scrollUntilVisible(
      driveRow('One Touch'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    expect(find.textContaining('of music on OptiPlex'), findsOneWidget);
    expect(find.text('Mostly Opus · 1,271 songs'), findsOneWidget);
    expect(find.text('FLAC · 1,256 songs'), findsOneWidget);
    expect(find.text('61 / 931 GB'), findsOneWidget);
    expect(find.text('Not connected'), findsNothing);
    await save(t, 'disks');

    // One opens to the controls its computer's own page has.
    Future<void> tap(String label) async {
      final f = find.text(label).last;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> looked() async {
      await t.pump(const Duration(milliseconds: 700));
      await t.pumpAndSettle();
    }

    // A mirror: what it mirrors, its quality, and how far it is. Nothing of
    // the other mode.
    await tap('OptiPlex’s own disk');
    expect(server.driveAsks.single, {'do': 'options', 'key': 'own'});
    expect(find.text('Mirror of'), findsOneWidget);
    expect(find.text('Up to date'), findsOneWidget);
    expect(find.text('Clean up'), findsNothing);
    await save(t, 'drive');
    // Another one to mirror starts only once Start is pressed.
    await tap('Mirror of');
    await tap('The whole library');
    expect(find.text('1,040 more, 5.6 GB'), findsOneWidget);
    await save(t, 'drive_mirror');
    expect(server.driveAsks.where((b) => b['do'] == 'rule'), isEmpty);
    await tap('Start');
    expect(server.driveAsks.where((b) => b['do'] == 'rule').single, {
      'do': 'rule',
      'key': 'own',
      'from': 'all',
      'format': 'opus_192k',
    });
    await tap('OptiPlex’s own disk');

    // Independent: copying, cleaning up, and Immutable with what it takes.
    await t.ensureVisible(driveRow('One Touch'));
    await t.pumpAndSettle();
    await t.tap(find.text('One Touch').first);
    await t.pumpAndSettle();
    expect(find.text('Mirror of'), findsNothing);
    await tap('Copy songs here');
    await save(t, 'drive_copy');
    await tap('Copy songs here');
    final quiet = server.driveAsks.length;
    await tap('Mirror');
    expect(find.text('Clean up'), findsNothing);
    expect(
      server.driveAsks.skip(quiet).where((b) => b['check'] != true),
      isEmpty,
    );
    await tap('Independent');

    // It looks only when asked, says what it found, and then asks.
    await t.ensureVisible(find.text('Clean up'));
    await t.pumpAndSettle();
    await t.tap(find.text('Clean up'));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('840 of 1,256 songs'), findsOneWidget);
    await save(t, 'drive_looking');
    await looked();
    expect(find.text('212 files, 6.1 GB, also on Pixel 8'), findsOneWidget);
    expect(find.text('3 files double'), findsOneWidget);
    await t.ensureVisible(find.text('Close'));
    await t.pumpAndSettle();
    await save(t, 'drive_clean');
    await tap('Delete 212 files');
    await tap('Cancel');
    expect(server.driveAsks.where((b) => b['do'] == 'clean'), isEmpty);
    await tap('Close');
    await t.ensureVisible(find.text('6 songs without a lossless file'));
    await t.pumpAndSettle();
    await save(t, 'drive_check');
    await tap('Immutable');
    expect(server.driveAsks.last, {
      'do': 'fixed',
      'accepts': 'auto',
      'key': 'one',
    });

    // Away from the computer they are said, and can't be changed.
    m.goodbye('sleep');
    await t.pumpAndSettle();
    expect(find.text('Clean up'), findsNothing);
    expect(
      find.text('Connect to OptiPlex to change this drive.'),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
    await drain(t);
  });

  testWidgets('a drive that is not plugged in says so and is not counted', (
    t,
  ) async {
    final c = jsonDecode('${host.pref('companion_places')}') as Map;
    (c['places'] as List).last
      ..['here'] = false
      ..remove('free')
      ..remove('total');
    await host.savePref('companion_places', jsonEncode(c));
    await page(t);
    await t.scrollUntilVisible(
      driveRow('One Touch'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    expect(find.text('Not connected'), findsOneWidget);
    expect(find.textContaining("One Touch isn't connected"), findsOneWidget);
    await save(t, 'away');
    await drain(t);
  });

  testWidgets('this phone follows a drive of the computer', (t) async {
    await page(t);
    Future<void> tap(String label) async {
      final f = find.text(label).last;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    expect(find.text('Clean up'), findsNothing);
    await tap('Mirror');
    await save(t, 'same');
    // The first drive is suggested; nothing comes before Start.
    await tap('Mirror of');
    await tap('One Touch');
    expect(m.keepHere.sameAs, isNull);
    await tap('Mirror of');
    await tap('The whole library');
    expect(m.keepHere.choice, isNot(SyncChoice.mirror));
    await tap('Mirror of');
    await tap('One Touch');
    await drive.ask({'do': 'rule', 'from': 'same', 'of': 'loc:one'});
    await t.pumpAndSettle();
    expect(m.keepHere.sameAs?.of, 'loc:one');
    expect(m.keepHere.sameAs?.folders, ['one']);
    expect(m.keepHere.rule.from, KeepFrom.same);
    expect(m.keepHere.choice, isNot(SyncChoice.mirror));
    expect(find.text('21 songs left to copy'), findsOneWidget);
    await save(t, 'same_on');
    await tap('Independent');
    expect(m.keepHere.sameAs, isNull);
    await drain(t);
  });

  testWidgets('what it keeps and streaming open where they stand', (t) async {
    await page(t);
    Future<void> tap(String label, {bool first = false}) async {
      final f = first ? find.text(label).first : find.text(label).last;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
      // A quality stands a moment before it counts.
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    Future<void> quality() async {
      final f = find.byKey(const ValueKey('drive-quality')).first;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: f, matching: find.text('Quality')));
      await t.pumpAndSettle();
    }

    // Both are there without opening anything; no Automatic to puzzle over.
    expect(find.text('Independent'), findsOneWidget);
    expect(find.text('Automatic'), findsNothing);
    expect(find.text('Make larger songs smaller'), findsNothing);
    expect(m.keepHere.automatic, isTrue);
    await save(t, 'keeps');
    await quality();
    expect(find.text('Auto'), findsNothing);
    await save(t, 'quality');
    // The other one is what songs stream in.
    await tap('Original', first: true);
    expect(m.keepHere.choice, SyncChoice.independent);
    expect(m.keepHere.format, FormatProfile.original);
    // The household's default is followed again once it is picked.
    await tap('Opus');
    expect(m.keepHere.automatic, isTrue);
    expect(m.keepHere.format, FormatProfile.opus192);
    await drive.ask({'do': 'rule', 'from': 'all'});
    await t.pumpAndSettle();
    expect(m.keepHere.choice, SyncChoice.mirror);
    expect(m.keepHere.format, FormatProfile.opus192);
    await save(t, 'keeps_every');
    await quality();
    // One quality for Wi-Fi alone; two once songs stream on mobile data.
    expect(find.text('Quality'), findsNWidgets(2));
    expect(find.text('On mobile data'), findsNothing);
    await save(t, 'streaming_wifi');
    await tap('Always');
    expect(m.streamer!.mode, StreamMode.always);
    expect(find.text('Quality'), findsOneWidget);
    expect(find.text('On Wi-Fi'), findsOneWidget);
    await tap('On mobile data');
    await save(t, 'streaming_data');
    await tap('AAC');
    expect(m.streamer!.quality.onMetered, FormatProfile.aac192);
    expect(m.streamer!.quality.unmetered, FormatProfile.original);
    await tap('Off');
    expect(find.text('On Wi-Fi'), findsNothing);
    expect(find.text('On mobile data'), findsNothing);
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
    expect(find.text('Songs kept here'), findsNothing);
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
      for (final name in [
        'OptiPlex',
        'Independent',
        'New songs go to',
        'Streamed songs',
      ]) {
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
