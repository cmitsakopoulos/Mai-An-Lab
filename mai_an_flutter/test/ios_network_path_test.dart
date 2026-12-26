// The iPhone's network path (D1/Q2, 5.3) as the shared link and streamer
// see it. The iOS adapter is `MaianPcmPlugin.swift`: an NWPathMonitor sends
// `net` events on `mai_an/link_watch` (`describe`: transport, validated,
// metered = isExpensive || isConstrained, iface; repeats dropped), and
// `activeNetworkMetered` on `mai_an/app` answers the same, with no usable
// path counting as metered, as Android's isActiveNetworkMetered does.
//
// These tests feed that exact shape into the real manager and streamer,
// wired as main.dart wires them, through realistic iPhone transitions:
// Wi-Fi, mobile data, a Personal Hotspot, Low Data Mode, a changed route,
// no network, repeated events and coming back to the foreground.
// Synthetic only: a fake computer, fake time, temp folders.
import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show CacheEntry, FormatProfile, StreamCache;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/network/phone_journal.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/remote_link.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

/// What `MaianPcmPlugin.describe` reports for an NWPath. No usable path
/// is `none`, whatever its flags.
Map<String, Object?> iosNet(
  String transport, {
  bool expensive = false,
  bool constrained = false,
  String iface = '',
}) {
  final up = transport != 'none';
  return {
    'transport': transport,
    'validated': up,
    'metered': expensive || constrained,
    'iface': up ? iface : '',
  };
}

/// The iPhone's current path, as the Swift side reads it.
class _IosPath {
  bool satisfied = true;
  bool expensive = false;
  bool constrained = false;

  /// `activeNetworkMetered` in MaianPcmPlugin.swift.
  bool get activeNetworkMetered => !satisfied || expensive || constrained;

  void wifi({bool lowData = false, bool hotspot = false}) {
    satisfied = true;
    expensive = hotspot;
    constrained = lowData;
  }

  void cell({bool lowData = false}) {
    satisfied = true;
    expensive = true;
    constrained = lowData;
  }

  void none() {
    satisfied = false;
    expensive = false;
    constrained = false;
  }
}

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  bool background = false;
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool get inBackground => background;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => FakeTransferQueue();
}

class _Clock extends Stopwatch {
  _Clock(this.async);
  final FakeAsync async;
  @override
  Duration get elapsed => async.elapsed;
}

/// A stream cache that never touches the disk (fake time).
class _EmptyCache extends StreamCache {
  _EmptyCache() : super(Directory('unused'));
  @override
  Future<File?> finished(String key) async => null;
  @override
  Future<List<CacheEntry>> entries() async => const [];
}

/// The remote tunnel, up on a direct path; counts what iroh is told.
class _DirectTunnel extends RemoteLink {
  _DirectTunnel(this._port)
    : super(lib: null, pref: (_) => null, savePref: (_, _) async {});
  final int _port;
  bool running = false;
  int told = 0;

  @override
  bool get available => true;
  @override
  bool get enrolled => true;
  @override
  int? get port => running ? _port : null;
  @override
  bool get active => running;
  @override
  bool carries(String host, int port) =>
      running && host == '127.0.0.1' && port == _port;
  @override
  Future<int?> ensureRunning() async {
    running = true;
    return _port;
  }

  @override
  Future<void> stop() async => running = false;
  @override
  Map<String, Object?> status() => running
      ? const {
          'connected': true,
          'path': {
            'selected': {'kind': 'direct', 'rtt_ms': 40},
          },
        }
      : const {};
  @override
  Future<void> networkChanged() async => told++;
}

/// A phone away from home, linked to the computer through the tunnel,
/// with the streamer wired as main.dart wires it.
class _Phone {
  _Phone(FakeAsync async) {
    final m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.0.2.2',
      hotspotIp: (_) async => null,
      sweep: (_, _) async => const [],
      deviceName: () async => 'iPhone',
      clock: _Clock(async),
      usbPort: null,
    );
    manager = m..remote = tunnel;
    m.meteredProbe = () async => path.activeNetworkMetered;
    final st = streamer = SongStreamer(
      cache: _EmptyCache(),
      copies: (_) async => const [],
      devices: m.streamDevices,
      myName: () => 'iPhone',
      metered: () async => await m.meteredProbe?.call() ?? false,
      pref: (k) => host.prefs[k],
      savePref: host.savePref,
    );
    // main.dart: what the streamer sees of the path, and its notices.
    st
      ..network = (() => switch (m.linkCost) {
        final c? => (relayed: c.relayed, metered: c.metered),
        null => null,
      })
      ..onPickCleared = told.add;
    m.streamer = st;
  }

  final host = _Host();
  final mac = FakeMac()
    ..host = '127.0.0.1'
    ..port = 45555
    ..uid = 'mac-1';
  final tunnel = _DirectTunnel(45555);
  final path = _IosPath();
  final told = <String>[];
  late final CompanionSyncManager manager;
  late final SongStreamer streamer;

  void start() {
    host.prefs['companion_paired_token'] = 'tok';
    manager.start();
  }

  /// main.dart: `journal.onPlatform` → `sync.networkChanged`.
  void event(Map<String, Object?> net) => manager.networkChanged(net);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    NotificationBridge.instance = RecordingBridge();
  });

  void settle(FakeAsync async) {
    async.elapse(const Duration(seconds: 1));
    async.flushMicrotasks();
  }

  /// Linked, and the first heartbeat has looked at the path (the cost is
  /// unknown before it).
  void linked(FakeAsync async, _Phone p) {
    p.start();
    async.elapse(const Duration(seconds: 16));
    async.flushMicrotasks();
    expect(p.manager.viaRemote(), isTrue);
  }

  test('Wi-Fi to mobile data: a pick made on Wi-Fi ends once, with one '
      'notice; repeats and a new cellular route say nothing more', () {
    fakeAsync((async) {
      final p = _Phone(async)..path.wifi();
      p.event(iosNet('wifi', iface: 'en0'));
      linked(async, p);
      expect(p.manager.linkCost?.metered, isFalse);
      unawaited(p.streamer.pickQuality(FormatProfile.aac192));
      async.flushMicrotasks();
      expect(p.streamer.quality.pick, FormatProfile.aac192);
      final iroh = p.tunnel.told;

      p.path.cell();
      p.event(iosNet('cell', expensive: true, iface: 'pdp_ip0'));
      settle(async);
      expect(p.streamer.quality.pick, isNull);
      expect(p.told, hasLength(1));
      expect(p.told.single, startsWith('Back to your streaming setting'));
      expect(p.told.single, contains('metered network'));
      expect(p.tunnel.told, iroh + 1, reason: 'iroh re-checks its paths');

      // The same network again, then another cellular route: no notice.
      p.event(iosNet('cell', expensive: true, iface: 'pdp_ip0'));
      p.event(iosNet('cell', expensive: true, iface: 'pdp_ip1'));
      settle(async);
      async.elapse(const Duration(minutes: 2));
      expect(p.told, hasLength(1));
      expect(
        p.tunnel.told,
        iroh + 2,
        reason: 'a new route is a network change',
      );
      expect(p.manager.isConnected, isTrue);
      p.manager.stop();
      async.flushTimers();
    });
  });

  test('no network between two Wi-Fi events keeps a Wi-Fi pick', () {
    fakeAsync((async) {
      final p = _Phone(async)..path.wifi();
      p.event(iosNet('wifi', iface: 'en0'));
      linked(async, p);
      unawaited(p.streamer.pickQuality(FormatProfile.cd));
      async.flushMicrotasks();

      // The Wi-Fi drops: the computer stops answering too.
      p.path.none();
      p.mac.up = false;
      p.event(iosNet('none'));
      settle(async);
      expect(p.manager.isConnected, isFalse);
      expect(p.streamer.quality.pick, FormatProfile.cd);

      p.path.wifi();
      p.mac.up = true;
      p.event(iosNet('wifi', iface: 'en0'));
      async.elapse(const Duration(seconds: 20));
      expect(p.manager.isConnected, isTrue);
      expect(p.streamer.quality.pick, FormatProfile.cd);
      expect(p.told, isEmpty);
      p.manager.stop();
      async.flushTimers();
    });
  });

  test('no network on mobile data (a tunnel, a lift) keeps a pick made on '
      'mobile data: no path is not an unmetered one', () {
    fakeAsync((async) {
      final p = _Phone(async)..path.cell();
      p.event(iosNet('cell', expensive: true, iface: 'pdp_ip0'));
      linked(async, p);
      unawaited(p.streamer.pickQuality(FormatProfile.original));
      async.flushMicrotasks();
      expect(p.streamer.quality.pick, FormatProfile.original);

      p.path.none();
      p.mac.up = false;
      p.event(iosNet('none'));
      p.event(iosNet('none'));
      settle(async);
      expect(p.manager.isConnected, isFalse);
      expect(p.streamer.quality.pick, FormatProfile.original);

      p.path.cell();
      p.mac.up = true;
      p.event(iosNet('cell', expensive: true, iface: 'pdp_ip0'));
      async.elapse(const Duration(seconds: 20));
      expect(p.manager.isConnected, isTrue);
      expect(p.streamer.quality.pick, FormatProfile.original);
      expect(p.told, isEmpty);
      p.manager.stop();
      async.flushTimers();
    });
  });

  test('Low Data Mode on the same Wi-Fi counts as metered: the pick ends, '
      'the link stays', () {
    fakeAsync((async) {
      final p = _Phone(async)..path.wifi();
      p.event(iosNet('wifi', iface: 'en0'));
      linked(async, p);
      unawaited(p.streamer.pickQuality(FormatProfile.aac256));
      async.flushMicrotasks();
      final pings = p.mac.pings, iroh = p.tunnel.told;

      p.path.wifi(lowData: true);
      p.event(iosNet('wifi', constrained: true, iface: 'en0'));
      settle(async);
      expect(p.streamer.quality.pick, isNull);
      expect(p.told.single, contains('metered network'));
      expect(p.manager.isConnected, isTrue);
      expect(p.mac.pings, pings, reason: 'same network: nothing re-checked');
      expect(p.tunnel.told, iroh);
      p.manager.stop();
      async.flushTimers();
    });
  });

  test('a Personal Hotspot after mobile data is still metered: a pick '
      'made on mobile data holds', () {
    fakeAsync((async) {
      final p = _Phone(async)..path.cell();
      p.event(iosNet('cell', expensive: true, iface: 'pdp_ip0'));
      linked(async, p);
      expect(p.manager.linkCost?.metered, isTrue);
      unawaited(p.streamer.pickQuality(FormatProfile.original));
      async.flushMicrotasks();
      expect(p.streamer.quality.pick, FormatProfile.original);

      p.path.wifi(hotspot: true);
      p.event(iosNet('wifi', expensive: true, iface: 'en0'));
      settle(async);
      async.elapse(const Duration(minutes: 2));
      expect(p.streamer.quality.pick, FormatProfile.original);
      expect(p.told, isEmpty);
      expect(p.manager.linkCost?.metered, isTrue);
      p.manager.stop();
      async.flushTimers();
    });
  });

  test('back in the foreground on mobile data with no path event (iOS '
      'suspended the app): the first heartbeat ends a Wi-Fi pick', () {
    fakeAsync((async) {
      final p = _Phone(async)..path.wifi();
      p.event(iosNet('wifi', iface: 'en0'));
      linked(async, p);
      unawaited(p.streamer.pickQuality(FormatProfile.aac192));
      async.flushMicrotasks();

      p.host.background = true;
      p.manager.handleAppBackground();
      async.elapse(const Duration(minutes: 1));
      // Suspended: the network changed, Dart heard nothing.
      p.path.cell();
      p.host.background = false;
      p.manager.handleAppResume();
      // Linked again; the path is looked at by the first heartbeat.
      async.elapse(const Duration(seconds: 16));
      async.flushMicrotasks();
      expect(p.manager.isConnected, isTrue);
      expect(p.streamer.quality.pick, isNull);
      expect(p.told.single, contains('metered network'));
      expect(p.manager.linkCost?.metered, isTrue);
      // The late event the monitor delivers after resuming: no second
      // notice.
      p.event(iosNet('cell', expensive: true, iface: 'pdp_ip0'));
      settle(async);
      expect(p.told, hasLength(1));
      p.manager.stop();
      async.flushTimers();
    });
  });

  group('the channel', () {
    const ch = MethodChannel('mai_an/link_watch');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('ios_path');
    });
    tearDown(() async {
      messenger.setMockMethodCallHandler(ch, null);
      await dir.delete(recursive: true);
    });

    Future<void> fromSwift(Map<String, Object?> net) async {
      final call = const StandardMethodCodec().encodeMethodCall(
        MethodCall('event', {
          'kind': 'net',
          'data': net,
          'at': DateTime.now().millisecondsSinceEpoch,
        }),
      );
      await messenger.handlePlatformMessage(ch.name, call, (_) {});
    }

    test('`state` publishes the path first, as MaianPcmPlugin does; each '
        'event reaches the manager with the keys Swift sends', () async {
      final heard = <Map<String, Object?>>[];
      final journal = PhoneJournal.open(dir.path)
        ..onPlatform = (kind, data) {
          if (kind == 'net') heard.add(data);
        };
      final wifi = iosNet('wifi', iface: 'en0');
      messenger.setMockMethodCallHandler(ch, (call) async {
        if (call.method != 'state') return null;
        await fromSwift(wifi);
        return {'net': wifi, 'saver': false};
      });
      await journal.attachPlatform(reason: 'app');
      expect(heard, [wifi]);

      await fromSwift(iosNet('wifi', constrained: true, iface: 'en0'));
      await fromSwift(iosNet('none'));
      expect(heard.skip(1), [
        {
          'transport': 'wifi',
          'validated': true,
          'metered': true,
          'iface': 'en0',
        },
        {
          'transport': 'none',
          'validated': false,
          'metered': false,
          'iface': '',
        },
      ]);
    });
  });
}
