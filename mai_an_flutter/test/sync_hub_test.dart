// Phase 4e: Settings → Companion & Sync (sync_hub.py's Android view), the
// manager's PIN and transfer dialogs through the app's host, and Send to
// Mac (send.py) from the track menu. The manager runs on a fake Mac
// (sync_fakes.dart) and the test binding's clock.
import 'dart:io';

import 'notice_log.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show DeviceRole, FormatProfile, KeepMode, StreamCache;
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/core/notification_router.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/track_menu.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/groups.dart' show AdvancedGroup;
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/settings/settings_kit.dart';
import 'package:mai_an_lab/library/free_up.dart';
import 'package:mai_an_lab/network/hub_network.dart';
import 'package:mai_an_lab/settings/device_card.dart';
import 'package:mai_an_lab/settings/sync_hub.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/companion_client.dart'
    show CompanionAuthError, CompanionHttpError, FeatureRow;
import 'package:mai_an_lab/sync/keep_here.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/offload_library.dart';
import 'package:mai_an_lab/sync/remote_link.dart';
import 'package:mai_an_lab/sync/send.dart';
import 'package:mai_an_lab/sync/state_bundles.dart';
import 'package:mai_an_lab/sync/link_cost.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

/// A tunnel stuck on the relay: both ends behind one public address.
class _Relayed extends RemoteLink {
  _Relayed() : super(lib: null, pref: (_) => null, savePref: (_, _) async {});
  bool running = false;
  @override
  bool get available => true;
  @override
  bool get enrolled => true;
  @override
  bool get active => running;
  @override
  bool carries(String host, int port) => running && port == 45555;
  @override
  Future<int?> ensureRunning() async {
    running = true;
    return 45555;
  }

  @override
  Future<void> stop() async => running = false;
  @override
  String? get pathLabel => 'relayed · 80 ms';
  @override
  Map<String, Object?> status() => const {
    'connected': true,
    'path': {
      'selected': {'kind': 'relay', 'rtt_ms': 80},
    },
    'net': {'udp_v4': true, 'global_v4': '203.0.113.5:48945'},
    'peer_addrs': ['203.0.113.5:61022'],
  };
}

class _NetworkCache extends StreamCache {
  _NetworkCache(super.dir);
  bool readable = true;
  @override
  Future<int> usage() async {
    if (!readable) throw const FileSystemException('Cache unavailable');
    return 345;
  }
}

/// The manager's clock: the test binding's fake time.
class _BindingClock extends Stopwatch {
  _BindingClock(this.binding) : _t0 = binding.clock.now();
  final TestWidgetsFlutterBinding binding;
  final DateTime _t0;
  @override
  Duration get elapsed => binding.clock.now().difference(_t0);
}

Map<String, Object?> _t(String id, {bool dsp = false}) => {
  'id': id,
  'title': 'Title $id',
  'artist': 'Artist $id',
  'album': 'Album',
  'quality': 'aac_vbr_max',
  'extension': 'flac',
  'stream_path': '/api/v1/tracks/stream?path=%2F$id&quality=aac_vbr_max',
  'dsp_features': dsp ? {'bpm': 1} : null,
};

const _track = Track(
  id: 1,
  path: '/music/a.flac',
  title: 'A Song',
  artist: 'An Artist',
  album: 'An Album',
  duration: 200,
  format: 'flac',
);

/// export_state without the isolate: a file in [dir], as the real one
/// leaves in Downloads.
class _Bundles extends StateBundles {
  _Bundles(String dir)
    : super(
        dataDir: dir,
        dbPath: '$dir/library.db',
        library: LibraryController(() => throw UnimplementedError()),
        config: ConfigController(ConfigStore(dir)),
      );

  final exported = <String>[];

  @override
  Future<String> export({String? outDir}) async {
    final f = File('$dataDir/mai_an_lab_state_${exported.length}.zip')
      ..writeAsStringSync('zip');
    exported.add(f.path);
    return f.path;
  }
}

/// The library as the offload card sees it.
class _OffloadLib implements OffloadLibrary {
  _OffloadLib(this.missing);
  List<String> missing;
  final stored = <List<String>>[];
  int rebuilds = 0;

  @override
  Future<List<String>?> tracksMissingFeatures() async => List.of(missing);

  @override
  Future<void> storeFeatureRows(List<FeatureRow> rows) async {
    final paths = [for (final r in rows) r.path];
    stored.add(paths);
    missing = [
      for (final p in missing)
        if (!paths.contains(p)) p,
    ];
  }

  @override
  Future<void> rebuildSimilarityGraph() async => rebuilds++;
}

void main() {
  late NoticeLog notices;
  setUp(() => notices = NoticeLog.start());

  late Directory dir;
  late FakeMac mac;
  late FakeTransferQueue queue;
  late List<String> snacks;
  late List<String> listenerLog;
  late AppSyncHost host;
  late CompanionSyncManager m;
  final nav = GlobalKey<NavigatorState>();

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sync_hub_test');
    mac = FakeMac();
    queue = FakeTransferQueue();
    snacks = [];
    listenerLog = [];
    NotificationBridge.instance = RecordingBridge();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  /// [enabled]: the switch was left on (the manager reads it when built;
  /// its loops don't run until start).
  void make(WidgetTester tester, {bool enabled = false}) {
    host = AppSyncHost(
      prefs: Prefs(dir.path),
      navigator: nav,
      // Red is the theme's danger colour (harmonised with the accent).
      onSnack: (text, {icon, color}) => snacks.add(
        color != null &&
                color == (nav.currentContext?.danger ?? Tokens.accentRed)
            ? 'RED $text'
            : text,
      ),
      library: LibraryController(() => throw UnimplementedError()),
      queue: queue,
    );
    if (enabled) host.savePref('companion_sync_enabled', true);
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
      listenerFactory: (f) => FakeListener(f, listenerLog),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => const [],
      deviceName: () async => 'Pixel',
      clock: _BindingClock(tester.binding),
    );
  }

  void pair() {
    host
      ..savePref('companion_paired_token', 'tok')
      ..savePref('companion_paired_host', mac.host)
      ..savePref('companion_paired_port', mac.port)
      ..savePref('companion_paired_name', mac.name);
  }

  Future<void> pumpHub(
    WidgetTester tester, {
    StateBundles? bundles,
    OffloadLibrary? library,
    FreeUpLibrary? freeUp,
    bool network = false,
  }) async {
    final hub = SyncHubGroup(
      manager: m,
      bundles: bundles,
      library: library,
      freeUp: freeUp,
    );
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: Tokens.theme(),
        // The Hub's network (5.3) above Devices & Sync, as the
        // phone shows them one tap apart.
        home: Scaffold(
          body: network
              ? Column(
                  children: [
                    SizedBox(height: 420, child: HubNetwork(manager: m)),
                    Expanded(child: hub),
                  ],
                )
              : hub,
        ),
      ),
    );
  }

  /// Ends the probe and heartbeat loops (their timers must not outlive
  /// the test).
  Future<void> drain(WidgetTester tester) async {
    await m.stop();
    await tester.pump(const Duration(seconds: 20));
  }

  Future<void> connect(WidgetTester tester) async {
    await m.handleDiscoveredServer({'ip': mac.host, 'port': mac.port});
    await tester.pumpAndSettle();
  }

  DeviceLink link(WidgetTester tester) =>
      tester.widget<DeviceBadge>(find.byType(DeviceBadge).first).link;

  testWidgets('the switch: searching, then off', (tester) async {
    make(tester);
    await pumpHub(tester);
    expect(
      find.textContaining('Mai An works fully on its own'),
      findsOneWidget,
    );
    expect(find.text('Just this phone'), findsOneWidget);
    expect(find.text('Add a computer'), findsOneWidget);
    expect(find.text('Unpair from this phone'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('sync-switch')));
    await tester.pump();
    await tester.pump();
    expect(m.enabled, isTrue);
    expect(host.prefs['companion_sync_enabled'], isTrue);
    expect(find.text('Looking for your computer…'), findsOneWidget);
    // The status line says it; no notification echoes the switch.
    expect(snacks, isEmpty);
    expect(listenerLog, ['start']);

    await tester.tap(find.byKey(const ValueKey('sync-switch')));
    await tester.pump();
    expect(m.enabled, isFalse);
    expect(host.prefs['companion_sync_enabled'], isFalse);
    expect(
      find.textContaining('Mai An works fully on its own'),
      findsOneWidget,
    );
    expect(snacks, isEmpty);
    await drain(tester);
  });

  testWidgets('a computer that went to sleep: when, and no searching', (
    tester,
  ) async {
    make(tester, enabled: true);
    pair();
    await pumpHub(tester, network: true);
    await connect(tester);
    m.goodbye('sleep');
    await tester.pump();
    expect(
      find.textContaining(RegExp(r'^Asleep since .+ · connects when it wakes')),
      findsOneWidget,
    );
    expect(find.textContaining('Looking for'), findsNothing);
    // Its icon says so too: red, with a cross.
    expect(link(tester), DeviceLink.lost);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(DeviceBadge),
        matching: find.byIcon(Icons.close_rounded),
      ),
      findsOneWidget,
    );
    // Switched off, it isn't lost.
    await m.stop();
    await tester.pumpAndSettle();
    expect(link(tester), DeviceLink.idle);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('a Wi-Fi that keeps the devices apart: the card says what to '
      'do, and why on ⓘ', (tester) async {
    make(tester, enabled: true);
    host.savePref('companion_paired_token', 'tok');
    mac
      ..host = '127.0.0.1'
      ..port = 45555;
    m.remote = _Relayed();
    await pumpHub(tester);
    await m.probeOnce();
    await tester.pump();
    expect(m.viaRemote(), isTrue);
    expect(find.byKey(const ValueKey('relay-tip')), findsNothing);
    await m.start();
    await tester.pump(const Duration(seconds: 16));
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(find.text('This Wi-Fi keeps your devices apart'), findsOneWidget);
    expect(find.text('Connected\nThrough the relay · 80 ms'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('relay-tip')),
        matching: find.byType(SettingsInfoButton),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('Right now: Through the relay'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('connected: status, pending count, the dialog, Download', (
    tester,
  ) async {
    make(tester, enabled: true);
    pair();
    // A costly path (5.3 C5): the tracks wait, and Download asks.
    m.debugLinkCost = const LinkCost(relayed: true, metered: false);
    mac.pending = [_t('1', dsp: true), _t('2', dsp: true)];
    await pumpHub(tester);
    await connect(tester);

    expect(find.text('Connected on this network'), findsOneWidget);
    expect(find.text('Test Mac'), findsOneWidget, reason: 'one card');
    expect(link(tester), DeviceLink.on);
    expect(find.text('Unpair from this phone'), findsNothing);
    expect(queue.items, isEmpty);
    expect(
      find.text(
        'Waiting for a free connection: home, the cable, or a direct '
        'path on Wi-Fi',
      ),
      findsOneWidget,
    );

    // Download on a costly path: the transfer dialog, with what it moves.
    await tester.tap(find.text('Download 2 songs'));
    await tester.pumpAndSettle();
    expect(find.text('Transfers from Test Mac'), findsOneWidget);
    expect(
      find.text('2 tracks · AAC VBR · acoustic features included'),
      findsOneWidget,
    );
    expect(find.text('Title 1'), findsOneWidget);
    expect(find.text('Artist 2'), findsOneWidget);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(find.text('Transfers from Test Mac'), findsNothing);
    expect(m.transferPromptOpen, isFalse);
    // Unpair sits in the computer's own card.
    await tester.ensureVisible(find.byKey(const ValueKey('device-tok')));
    await tester.tap(find.text('Test Mac'));
    await tester.pumpAndSettle();
    expect(find.text('Unpair from this phone'), findsOneWidget);
    expect(find.text('Computer · macOS · 192.168.1.7'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget);
    expect(find.text('Open its page'), findsOneWidget);
    expect(find.text('Use this computer'), findsNothing);
    await tester.tap(find.text('Test Mac'));
    await tester.pumpAndSettle();
    expect(find.text('Unpair from this phone'), findsNothing);

    // Home again: Download fetches them at once.
    m.debugLinkCost = null;
    await tester.tap(find.text('Download 2 songs'));
    await tester.pumpAndSettle();
    expect([for (final i in queue.items) i['id']], ['1', '2']);
    expect(snacks.last, 'Queued 2 tracks in Download Dock');
    // The queue change re-polls (as in Flet): in flight, so none left.
    expect(find.textContaining('Download 2'), findsNothing);
  });

  testWidgets('Network shows active streams, cache use and refreshes', (
    tester,
  ) async {
    make(tester, enabled: true);
    pair();
    final cache = _NetworkCache(dir);
    final streamer = SongStreamer(
      cache: cache,
      copies: (_) async => [],
      devices: ({fill = false}) => [],
      metered: () async => false,
      pref: (_) => null,
      savePref: (_, _) async {},
    );
    m.streamer = streamer;
    streamer.activity.record(
      id: 'hash:Pixel',
      song: 'Isobel',
      from: 'Studio Mac',
      to: 'Pixel',
      format: 'FLAC',
      bytes: 8192,
      durationMs: 1000,
    );
    mac.networkInfo = {
      'me': {'name': 'Studio Mac', 'cache': 2 << 20},
      'phones': [
        {'name': 'Pixel', 'online': true, 'self': true, 'cache': 500},
        {'name': 'Pixel', 'online': true, 'self': false, 'cache': 777},
      ],
      'streams': [
        {
          'id': 'hash:Pixel',
          'song': 'Isobel',
          'artist': 'Björk',
          'from': 'Studio Mac',
          'to': 'Pixel',
          'format': 'FLAC',
          'rate': 8192,
        },
      ],
    };
    await pumpHub(tester, network: true);
    await connect(tester);
    expect(find.textContaining('2.0 MB cached'), findsOneWidget);
    expect(find.textContaining('345 B cached'), findsOneWidget);
    expect(find.textContaining('777 B cached'), findsOneWidget);
    expect(find.text('Pixel (this phone)'), findsOneWidget);
    expect(m.client!.headers()['X-Stream-Cache'], '345');
    expect(find.text('Isobel'), findsOneWidget);
    expect(find.textContaining('Studio Mac → Pixel · FLAC · '), findsOneWidget);
    cache.readable = false;
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.textContaining('500 B cached'), findsNothing);
    expect(m.client!.headers(), isNot(contains('X-Stream-Cache')));
    expect(find.text('Isobel'), findsOneWidget);
    final scroll = find
        .descendant(
          of: find.byType(Expanded),
          matching: find.byType(Scrollable),
        )
        .last;
    await tester.scrollUntilVisible(
      find.text('Streaming'),
      200,
      scrollable: scroll,
    );
    await tester.ensureVisible(find.text('Streaming'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Streaming'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Clear streamed songs'),
      200,
      scrollable: scroll,
    );
    await tester.pumpAndSettle();
    expect(find.text('Usage unavailable'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Isobel'),
      -200,
      scrollable: scroll,
    );
    mac.networkInfo!['streams'] = [];
    m.streamer = null;
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text('Isobel'), findsNothing);
    await drain(tester);
  });

  testWidgets('a server says so; nothing plays on it (5.0 D2.1)', (
    tester,
  ) async {
    make(tester, enabled: true);
    pair();
    mac.role = 'server';
    await pumpHub(tester);
    await connect(tester);
    expect(find.byIcon(Icons.dns_rounded), findsOneWidget);
    expect(m.computerRole, DeviceRole.server);
    expect(m.computerPlays, isFalse);
    await drain(tester);
  });

  testWidgets('the dialog\'s Download hands the set to the queue', (
    tester,
  ) async {
    make(tester, enabled: true);
    pair();
    m.debugLinkCost = const LinkCost(relayed: false, metered: true);
    mac.pending = [_t('7')];
    await pumpHub(tester);
    await connect(tester);
    await tester.tap(find.text('Download 1 song'));
    await tester.pumpAndSettle();
    expect(find.text('1 track · AAC VBR'), findsOneWidget);
    await tester.tap(find.text('Download (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Transfers from Test Mac'), findsNothing);
    expect([for (final i in queue.items) i['id']], ['7']);
    expect(snacks.last, 'Queued 1 track in Download Dock');
  });

  testWidgets('tracks the computer sends download on their own (5.3 C4)', (
    tester,
  ) async {
    make(tester, enabled: true);
    pair();
    mac.pending = [_t('1')];
    await pumpHub(tester);
    await connect(tester);
    expect(find.text('Transfers from Test Mac'), findsNothing);
    expect([for (final i in queue.items) i['id']], ['1']);
    expect(snacks, contains('Receiving 1 track from Test Mac'));
    expect(find.text('Download 1 song'), findsNothing);

    // The setting that asked first is gone, on the phone and the Mac.
    expect(find.byKey(const ValueKey('ask-switch')), findsNothing);
    expect(find.text('Heavy jobs away from home'), findsNothing);
  });

  testWidgets('what this phone keeps, and in which quality (5.3)', (
    tester,
  ) async {
    make(tester, enabled: true);
    pair();
    // Stream songs: Always, which no sync choice may change (5.3).
    final streamPrefs = <String, Object?>{
      StreamMode.pref: StreamMode.always.wire,
    };
    m.streamer = SongStreamer(
      cache: _NetworkCache(dir),
      copies: (_) async => [],
      devices: ({fill = false}) => [],
      metered: () async => false,
      pref: (k) => streamPrefs[k],
      savePref: (k, v) async => streamPrefs[k] = v,
    );
    final free = _FreeUp();
    await pumpHub(tester, freeUp: free);
    await connect(tester);
    await tester.scrollUntilVisible(
      find.text('What it keeps'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    // The connection's snackbar leaves first (it may cover the section).
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('MUSIC ON THIS PHONE'), findsOneWidget);
    // Automatic by default, said without opening it.
    expect(m.keepHere.choice, SyncChoice.automatic);
    expect(find.text('Automatic: the songs you download'), findsOneWidget);
    expect(find.text('Every song'), findsNothing);
    await tester.ensureVisible(find.text('What it keeps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('What it keeps'));
    await tester.pumpAndSettle();
    // Automatic is the quality until another is picked.
    expect(find.text('Auto'), findsOneWidget);
    // None of the old words are left.
    for (final old in [
      'Local',
      'Hybrid',
      'Streamed',
      'Custom',
      'Keeps on this phone',
      'Keep files here as',
      'HOW YOUR LIBRARY WORKS',
      'Mirror at lower res',
      'Mirror',
      'Independent',
    ]) {
      expect(find.text(old), findsNothing, reason: old);
    }
    await m.keepHere.mark(['u1', 'u2'], on: true);

    Future<void> choose(String label) async {
      final f = find.text(label).last;
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
      // A quality stands a moment before it counts.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }

    await choose('Every song');
    expect(m.keepHere.choice, SyncChoice.mirror);
    expect(host.prefs[KeepHere.modePref], 'all');
    // A choice is only what's held: Stream songs stays Always.
    expect(streamPrefs[StreamMode.pref], 'always');
    // What went would come back.
    expect(find.text('Free up space'), findsNothing);

    // Every quality, one suggested; the one in use stays.
    expect(m.keepHere.format, FormatProfile.opus192);
    await choose('Quality');
    await choose('Original');
    expect(m.keepHere.format, FormatProfile.original);
    expect(find.text('Shrink songs already here'), findsNothing);
    for (final t in ['Original', 'CD', 'Opus', 'AAC', 'MP3']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    expect(find.text('Default'), findsNothing);
    // A type starts at the default when that is of it.
    await choose('Opus');
    expect(find.text('Default'), findsOneWidget);
    await choose('256');
    expect(m.keepHere.format, FormatProfile.opus256);
    await choose('MP3');
    expect(m.keepHere.format, FormatProfile.mp3At256);
    await choose('Opus');
    expect(m.keepHere.format, FormatProfile.opus192);
    expect(host.prefs[KeepHere.qualityPref], 'opus_192k');
    expect(streamPrefs[StreamMode.pref], 'always');

    // The files here are left alone until it is asked for.
    expect(m.keepHere.swap, isFalse);
    await choose('Shrink songs already here');
    expect(m.keepHere.swap, isTrue);
    await choose('Shrink songs already here');
    expect(m.keepHere.swap, isFalse);

    // The quality is its own: Independent keeps it.
    await choose('Songs I choose');
    expect(m.keepHere.choice, SyncChoice.independent);
    expect(m.keepHere.mode, KeepMode.picked);
    expect(m.keepHere.format, FormatProfile.opus192);

    // Back to Automatic, a quality like the others.
    await choose('Auto');
    expect(m.keepHere.choice, SyncChoice.automatic);
    expect(find.text('Shrink songs already here'), findsNothing);

    // Free up space (5.0 D.5): how much, then the run, marks kept.
    final tile = find.text('Free up space');
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('All that can go'), findsOneWidget);
    await tester.tap(find.text('All that can go'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Free up space'));
    await tester.pumpAndSettle();
    expect(free.asked, [3 << 30]);
    expect(free.keep, {'u1', 'u2'});
    expect(notices, noticed('Freed 3.0 GB (2 files)', containing: true));
    await drain(tester);
  });

  testWidgets('PIN: bad input, a wrong PIN, the right one', (tester) async {
    make(tester, enabled: true);
    await pumpHub(tester);
    await connect(tester);
    expect(find.text('Pair with Test Mac'), findsOneWidget);
    expect(
      find.text(
        'Found Test Mac (192.168.1.7). Enter the 4-digit PIN shown in '
        'Settings on your computer (Add a device).',
      ),
      findsOneWidget,
    );

    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, '12');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Please enter the 4-digit PIN.'), findsOneWidget);

    await tester.enterText(field, '1111');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Incorrect PIN. Check the code on your computer (it changes after 5 '
        'wrong tries).',
      ),
      findsOneWidget,
    );

    await tester.enterText(field, '4321');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(m.isConnected, isTrue);
    expect(m.pinPromptOpen, isFalse);
    expect(host.prefs['companion_paired_token'], 'tok');
    expect(snacks, contains('Connected to Test Mac'));
    expect(find.text('Connected on this network'), findsOneWidget);
  });

  testWidgets(
    'Not now is kept until the user looks; stop closes an open prompt',
    (tester) async {
      make(tester);
      await pumpHub(tester);
      await connect(tester);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(m.pinPromptOpen, isFalse);
      await connect(tester);
      expect(find.byType(AlertDialog), findsNothing, reason: 'answered');

      await tester.pump(const Duration(minutes: 3));
      await connect(tester);
      expect(find.byType(AlertDialog), findsNothing);
      await m.connectManual(mac.host, mac.port);
      await tester.pumpAndSettle();
      expect(find.text('Pair with Test Mac'), findsOneWidget);
      await m.stop();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(m.pinPromptOpen, isFalse);
      await tester.pump(const Duration(minutes: 1));
    },
  );

  testWidgets('Add a computer: nothing answers, the diagnosis, an address', (
    tester,
  ) async {
    make(tester);
    mac.up = false;
    await pumpHub(tester);
    expect(find.byKey(const ValueKey('manual-ip')), findsNothing);
    await tester.tap(find.text('Add a computer'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Find it nearby'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Searching…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.textContaining('No computer answered.'), findsOneWidget);
    expect(find.byKey(const ValueKey('manual-ip')), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsTile, 'Connect'));
    await tester.pump();
    // Mistakes show under the field, not as notifications.
    final before = snacks.length;
    expect(find.text('Enter an IP address'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('manual-ip')), '1.2:x');
    await tester.pump();
    expect(find.text('Enter an IP address'), findsNothing);
    await tester.tap(find.widgetWithText(SettingsTile, 'Connect'));
    await tester.pump();
    expect(
      find.text("The part after ':' should be a port number"),
      findsOneWidget,
    );
    expect(snacks.length, before);

    mac.up = true;
    await tester.enterText(
      find.byKey(const ValueKey('manual-ip')),
      '192.168.1.7',
    );
    await tester.tap(find.widgetWithText(SettingsTile, 'Connect'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Found Test Mac (192.168.1.7). Enter the PIN shown on the computer.',
        findRichText: true,
      ),
      findsOneWidget,
    );
    await drain(tester);
  });

  /// A library with [_track] in it, open for the manager (its song has a
  /// uid, as the adoption gives every file).
  Future<LibraryRepository> library(WidgetTester tester) async {
    late LibraryRepository repo;
    await tester.runAsync(() async {
      repo = await LibraryRepository.open(
        '${dir.path}/keep.db',
        writable: true,
        fletSeed: [
          ("INSERT INTO artists (id, name) VALUES (1, 'An Artist')", const []),
          (
            "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'An Album')",
            const [],
          ),
          (
            'INSERT INTO tracks (album_id, title, track_num, path, duration) '
                "VALUES (1, 'A Song', 1, '/music/a.flac', 200)",
            const [],
          ),
        ],
      );
    });
    m.librarySync = LibrarySyncer(
      repository: () => repo,
      deviceName: () async => 'Pixel',
      onChanged: () async {},
    );
    addTearDown(() => tester.runAsync(repo.close));
    return repo;
  }

  // 5.3 H4: Send to the computer marks them there.
  group('Send to the computer', () {
    testWidgets('not paired: says what to do', (tester) async {
      make(tester);
      await pumpHub(tester);
      expect(await keepOnComputer(m, [_track]), isFalse);
      expect(snacks.last, startsWith('RED Not paired with a computer yet.'));
    });

    testWidgets('paired but unreachable: wakes the link, then explains', (
      tester,
    ) async {
      make(tester);
      pair();
      mac.up = false;
      await pumpHub(tester);
      expect(await keepOnComputer(m, [_track]), isFalse);
      expect(snacks, [startsWith("RED Can't reach Test Mac.")]);
      expect(m.enabled, isTrue);
      await drain(tester);
    });

    testWidgets('from the track menu: marks the song, nothing is sent', (
      tester,
    ) async {
      make(tester, enabled: true);
      pair();
      await library(tester);
      await pumpHub(tester);
      await connect(tester);
      final target = companionTarget(m);
      expect(target.label, 'Send to Test Mac');
      expect(target.paired, isTrue);
      expect(m.computerKeepsAll, isFalse);

      final ctx = tester.element(find.byType(SyncHubGroup));
      showTrackMenu(
        ctx,
        _track,
        (
          select: null,
          playNext: null,
          addToQueue: null,
          startRadio: null,
          addToPlaylist: null,
          removeFromDevice: null,
          deleteFromLibrary: null,
        ),
        sendLabel: target.label,
        send: () => keepOnComputer(m, [_track]),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send to Test Mac'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(mac.kept, hasLength(1));
      expect(mac.pushed, isEmpty, reason: 'the computer gets it itself');
      expect(
        snacks.last,
        'Sending 1 song to Test Mac · it gets it over Wi-Fi or the cable',
      );
      // A cable alone carries nothing on an iPhone.
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final iphone = await tester.runAsync(
        () => m.keepOnComputer(['/music/a.flac']),
      );
      debugDefaultTargetPlatformOverride = null;
      expect(iphone, endsWith('it gets it over Wi-Fi or Personal Hotspot'));
      await drain(tester);
    });

    testWidgets('a computer that keeps every song: no button, says so', (
      tester,
    ) async {
      mac.keeps = 'lower';
      make(tester, enabled: true);
      pair();
      await library(tester);
      await pumpHub(tester);
      await connect(tester);
      expect(m.computerKeepsAll, isTrue);
      expect(
        await tester.runAsync(() => m.keepOnComputer(['/music/a.flac'])),
        'Test Mac keeps every song: it comes on its own',
      );
      // A file the shared library doesn't list yet.
      expect(
        await tester.runAsync(() => m.keepOnComputer(['/music/none.flac'])),
        'Not in the shared library yet: try again after the next sync',
      );
      await drain(tester);
    });
  });

  testWidgets('in the app: the sync notification target, Keep in the menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    make(tester, enabled: true);
    pair();
    await library(tester);
    final dbPath = '${dir.path}/library.db';
    late ConfigController config;
    late LibraryController lib;
    await tester.runAsync(() async {
      final repo = await LibraryRepository.open(
        dbPath,
        writable: true,
        fletSeed: [
          ("INSERT INTO artists (id, name) VALUES (1, 'An Artist')", const []),
          (
            "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'An Album')",
            const [],
          ),
          (
            'INSERT INTO tracks (album_id, title, track_num, path, duration) '
                "VALUES (1, 'A Song', 1, '/music/a.flac', 200)",
            const [],
          ),
        ],
      );
      await repo.close();
      config = await ConfigController.load(
        ConfigStore(
          dir.path,
          template: () async =>
              File('assets/config_template.toml').readAsStringSync(),
        ),
      );
      lib = LibraryController(() => LibraryRepository.open(dbPath));
      await lib.load();
    });
    final router = NotificationRouter();
    final player = ValueNotifier<PlayerController?>(null);
    final haptics = Haptics(const HapticsConfig(enabled: false));
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: Tokens.theme(),
        home: AppShell(
          library: lib,
          browse: BrowseController(
            lib,
            views: LibraryView.fromConfig(const LibraryTabs().visible),
          ),
          landing: LandingController(lib),
          player: player,
          haptics: haptics,
          router: router,
          settings: SettingsDeps(
            dataDir: dir.path,
            config: config,
            library: lib,
            player: player,
            haptics: haptics,
            sync: m,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await connect(tester);

    await tester.longPress(find.text('A Song'));
    await tester.pumpAndSettle();
    expect(find.text('Send to Test Mac'), findsOneWidget);
    await tester.tap(find.text('Send to Test Mac'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(mac.kept, hasLength(1));
    expect(mac.pushed, isEmpty);

    // The background card's tap: Companion & Sync, and the tracks come
    // (5.3 C4: no dialog on a free path).
    mac.pending = [_t('9')];
    router.route('sync:transfers');
    await tester.pumpAndSettle();
    expect(find.byType(SyncHubGroup), findsOneWidget);
    expect(find.text('Transfers from Test Mac'), findsNothing);
    expect([for (final i in queue.items) i['id']], contains('9'));
    expect(find.text('Devices & Sync'), findsOneWidget);
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });

  // Moved from Devices & Sync to Advanced → Backup & restore (5.3 W6).
  group('Backup & restore: send to the computer', () {
    Future<void> pumpAdvanced(WidgetTester tester, StateBundles bundles) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          theme: Tokens.theme(),
          home: Scaffold(
            body: AdvancedGroup(
              deps: SettingsDeps(
                dataDir: dir.path,
                config: ConfigController(ConfigStore(dir.path)),
                library: LibraryController(() => throw UnimplementedError()),
                player: ValueNotifier<PlayerController?>(null),
                haptics: Haptics(const HapticsConfig(enabled: false)),
                sync: m,
                bundles: bundles,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> send(WidgetTester tester) async {
      await tester.tap(find.text('Backup & restore'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send a backup to the computer'));
      await tester.pumpAndSettle();
    }

    testWidgets('Devices & Sync no longer has the card', (tester) async {
      make(tester);
      await pumpHub(tester, bundles: _Bundles(dir.path));
      expect(find.text('LIBRARY STATE BACKUP'), findsNothing);
      expect(find.text('Send Backup to computer'), findsNothing);
    });

    testWidgets('off: the menu row is dimmed and does nothing', (tester) async {
      make(tester);
      await pumpAdvanced(tester, _Bundles(dir.path));
      await tester.tap(find.text('Backup & restore'));
      await tester.pumpAndSettle();
      expect(find.text('Connect to the computer first'), findsOneWidget);
      await tester.tap(find.text('Send a backup to the computer'));
      await tester.pumpAndSettle();
      expect(mac.uploads, isEmpty);
    });

    testWidgets(
      'connected: the bundle goes to the computer and is deleted here, '
      'the sync notification says where it went',
      (tester) async {
        make(tester, enabled: true);
        pair();
        final bundles = _Bundles(dir.path);
        final bridge = NotificationBridge.instance as RecordingBridge;
        await pumpAdvanced(tester, bundles);
        await connect(tester);
        await send(tester);
        expect(mac.uploads, bundles.exported);
        expect(File(bundles.exported.single).existsSync(), isFalse);
        // The upload's own notification says where it went; nothing else.
        expect(
          bridge.calls.last['content'],
          'Backup saved on Test Mac: mai_an_lab_state_0.zip',
        );
        expect(notices.posted, isEmpty);
        final sync = [
          for (final c in bridge.calls)
            if (c['job'] == 'backup') '${c['done']} ${c['content']}',
        ];
        expect(sync, [
          'false Packing your library state…',
          'false Uploading to Test Mac…',
          'true Backup saved on Test Mac: mai_an_lab_state_0.zip',
        ]);
        expect(bridge.calls.map((c) => c['title']).toSet(), {
          'Backing up to Test Mac',
        });
        await drain(tester);
      },
    );

    testWidgets('a failed upload says why and keeps the bundle', (
      tester,
    ) async {
      make(tester, enabled: true);
      pair();
      mac.uploadError = const CompanionHttpError('Upload failed: HTTP 500');
      final bundles = _Bundles(dir.path);
      await pumpAdvanced(tester, bundles);
      await connect(tester);
      await send(tester);
      expect(notices.posted, isEmpty);
      expect(File(bundles.exported.single).existsSync(), isTrue);
      final last = (NotificationBridge.instance as RecordingBridge).calls.last;
      expect(last['content'], 'Backup to Test Mac failed: ${mac.uploadError}');
      expect(last['done'], isTrue);
      await drain(tester);
    });
  });

  group('DSP Acoustic Offload', () {
    SettingsTile offloadButton(WidgetTester tester) =>
        tester.widget<SettingsTile>(find.byKey(const ValueKey('offload')));

    Future<void> showCard(WidgetTester tester) async {
      await tester.scrollUntilVisible(
        find.text('Analysis on the computer'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      // The connection's snackbar leaves first (it covers the card).
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Analysis on the computer'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Analyse now'));
      await tester.pumpAndSettle();
    }

    List<String> syncNotes() => [
      for (final c in (NotificationBridge.instance as RecordingBridge).calls)
        if (c['job'] == 'offload') '${c['done']} ${c['content']}',
    ];

    testWidgets('off: no count yet, the button disabled', (tester) async {
      make(tester);
      pair();
      await pumpHub(tester, library: _OffloadLib(['/m/a.flac']));
      await showCard(tester);
      expect(find.text('Checking your songs…'), findsOneWidget);
      expect(offloadButton(tester).onTap, isNull);
    });

    testWidgets('no library: no card', (tester) async {
      make(tester);
      await pumpHub(tester);
      expect(find.text('Analysis on the computer'), findsNothing);
    });

    testWidgets('connected: the count, the offload, the rebuild, the '
        'notification', (tester) async {
      make(tester, enabled: true);
      pair();
      final lib = _OffloadLib(['/m/1.flac', '/m/2.flac', '/m/3.flac']);
      await pumpHub(tester, library: lib);
      await connect(tester);
      await showCard(tester);
      expect(find.text('3 songs to analyse'), findsOneWidget);
      expect(offloadButton(tester).onTap, isNotNull);

      await tester.tap(find.text('Analyse now'));
      await tester.pump();
      expect(find.text('Starting…'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.byKey(const ValueKey('offload')), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.text('Processed 1/3 (1.2 tracks/s) • 1.flac'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(mac.offloaded, ['/m/1.flac', '/m/2.flac', '/m/3.flac']);
      expect(lib.stored, [
        ['/m/1.flac', '/m/2.flac', '/m/3.flac'],
      ]);
      expect(lib.rebuilds, 1);
      expect(syncNotes(), contains('true 3 songs analysed on Test Mac.'));
      expect(find.text('Every song is analysed'), findsOneWidget);
      expect(find.text('Cancel'), findsNothing);
      expect(offloadButton(tester).onTap, isNull);
      // About one update a second (the notifier's own clock): the first
      // track lands right after the stage line, the last always shows.
      expect(syncNotes(), [
        'false Sending 3 songs to Test Mac…',
        'false 3 of 3 songs · 3.flac',
        'false Updating mixes and suggestions…',
        'true 3 songs analysed on Test Mac.',
      ]);
      await drain(tester);
    });

    testWidgets('one song: "1 song"', (tester) async {
      make(tester, enabled: true);
      pair();
      await pumpHub(tester, library: _OffloadLib(['/m/1.flac']));
      await connect(tester);
      await showCard(tester);
      expect(find.text('1 song to analyse'), findsOneWidget);
      await drain(tester);
    });

    testWidgets('Cancel stops between tracks; what was done is kept and the '
        'graph rebuilt', (tester) async {
      make(tester, enabled: true);
      pair();
      final lib = _OffloadLib(['/m/1.flac', '/m/2.flac', '/m/3.flac']);
      await pumpHub(tester, library: lib);
      await connect(tester);
      await showCard(tester);
      await tester.tap(find.text('Analyse now'));
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(mac.offloaded, ['/m/1.flac', '/m/2.flac']);
      expect(lib.rebuilds, 1);
      expect(
        syncNotes(),
        contains('true Analysis on Test Mac stopped: 2 of 3 songs done.'),
      );
      expect(find.text('1 song to analyse'), findsOneWidget);
      expect(offloadButton(tester).onTap, isNotNull);
      await drain(tester);
    });

    testWidgets('the computer refuses the token: unpaired, said so', (
      tester,
    ) async {
      make(tester, enabled: true);
      pair();
      mac.offloadError = const CompanionAuthError('Offload: not paired');
      final lib = _OffloadLib(['/m/1.flac']);
      await pumpHub(tester, library: lib);
      await connect(tester);
      await showCard(tester);
      await tester.tap(find.text('Analyse now'));
      await tester.pumpAndSettle();
      const text =
          'Analysis stopped: Test Mac no longer accepts this phone. '
          'Pair again.';
      expect(notices.posted, isEmpty);
      expect(host.pref('companion_paired_token'), isEmpty);
      expect(m.isConnected, isFalse);
      expect(lib.rebuilds, 0);
      expect(syncNotes().last, 'true $text');
      await drain(tester);
    });

    testWidgets('5.1 N2: the link drops: it carries on by itself', (
      tester,
    ) async {
      make(tester, enabled: true);
      pair();
      mac
        ..offloadError = const SocketException('Lost connection to computer')
        ..offloadErrorAt = 1;
      final lib = _OffloadLib(['/m/1.flac', '/m/2.flac']);
      await pumpHub(tester, library: lib);
      await connect(tester);
      await showCard(tester);
      await tester.tap(find.text('Analyse now'));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(lib.stored, [
        ['/m/1.flac'],
        ['/m/2.flac'],
      ]);
      expect(lib.rebuilds, 1);
      await drain(tester);
    });

    testWidgets('the link keeps dropping: progress kept, said so', (
      tester,
    ) async {
      make(tester, enabled: true);
      pair();
      mac
        ..offloadError = const SocketException('Lost connection to computer')
        ..offloadErrorAt = 0;
      final lib = _OffloadLib(['/m/1.flac', '/m/2.flac']);
      await pumpHub(tester, library: lib);
      await connect(tester);
      await showCard(tester);
      await tester.tap(find.text('Analyse now'));
      const text =
          'Analysis stopped: lost the connection to Test Mac. What was done '
          'is saved.';
      // Four tries over ~22 s of pauses, then it says so.
      var said = false;
      for (var i = 0; i < 40 && !said; i++) {
        await tester.pump(const Duration(seconds: 1));
        said = syncNotes().contains('true $text');
      }
      expect(said, isTrue);
      expect(lib.stored, isEmpty);
      expect(lib.rebuilds, 0);
      await drain(tester);
    });

    testWidgets('nothing missing: the button stays off', (tester) async {
      make(tester, enabled: true);
      pair();
      await pumpHub(tester, library: _OffloadLib([]));
      await connect(tester);
      await showCard(tester);
      expect(find.text('Every song is analysed'), findsOneWidget);
      expect(offloadButton(tester).onTap, isNull);
      await drain(tester);
    });
  });
}

class _FreeUp implements FreeUpLibrary {
  final asked = <int>[];
  Set<String>? keep;

  @override
  Future<({int here, int files, int could, int couldFiles})?> freeUpCheck(
    Set<String> keep,
  ) async => (here: 10 << 30, files: 100, could: 3 << 30, couldFiles: 30);

  @override
  Future<({int bytes, int files, int kept, String? failed})> freeUp(
    int bytes, {
    Set<String> keep = const {},
    void Function(String path)? release,
  }) async {
    asked.add(bytes);
    this.keep = keep;
    return (bytes: 3 << 30, files: 2, kept: 0, failed: null);
  }
}
