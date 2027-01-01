// sync/manager.py's behaviour on a virtual clock: the probe and heartbeat
// loops, PIN prompts and their snooze, the idle auto-off, transfers
// (auto-accept, the dialog, the background card, acks) and the Send to Mac
// worker. A fake client stands in for the Mac; the protocol itself is
// tested against Flet's server in companion_protocol_test.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        StreamCache,
        CacheEntry,
        SongCopy,
        StreamDevice,
        StreamNotNow,
        StreamQuality,
        planStream;
import 'package:maian_native/maian_native.dart' show NotificationAction;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/library/grey_actions.dart' show allowGreyStream;
import 'package:mai_an_lab/network/wake_channel.dart';
import 'package:mai_an_lab/network/wake_session.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/discovery.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/sync/link_cost.dart';
import 'package:mai_an_lab/sync/mac_copy_hold.dart';
import 'package:mai_an_lab/sync/now_share.dart';
import 'package:mai_an_lab/sync/p2p_link.dart' show p2pPathLabel;
import 'package:mai_an_lab/sync/remote_link.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  final snacks = <String>[];
  final pins = <PinPrompt>[];
  final transferPrompts = <TransferPrompt>[];
  FakeTransferQueue? q = FakeTransferQueue();
  bool background = false;
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool get inBackground => background;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) =>
      snacks.add(red ? 'RED $text' : text);
  @override
  void showPinPrompt(PinPrompt prompt) => pins.add(prompt);
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) => transferPrompts.add(prompt);
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => q;
}

/// A player that plays, and nothing more.
class _Playing extends ChangeNotifier implements RemotePlayer {
  @override
  bool get playing => true;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _WakePlatform implements WakePlatform {
  void Function()? woken;
  int finished = 0;
  final said = <String>[];
  @override
  Future<String?> setup(Map<String, Object?> o) async => 'fcm-token';
  @override
  Future<Map<String, Object?>> state() async => const {};
  @override
  Future<void> status(Map<String, Object?> card) async =>
      said.add('${card['title'] ?? ''} ${card['text'] ?? ''}'.trim());
  final summaries = <String>[];
  @override
  Future<void> done({String summary = ''}) async {
    finished++;
    summaries.add(summary);
  }

  void Function()? disconnect;
  @override
  set onDisconnect(void Function()? f) => disconnect = f;
  int kept = 0;
  @override
  Future<void> keep() async => kept++;
  @override
  set onWoken(void Function()? f) => woken = f;
  @override
  set onToken(void Function(String)? f) {}
}

class _Clock extends Stopwatch {
  _Clock(this.async);
  final FakeAsync async;
  @override
  Duration get elapsed => async.elapsed;
}

class _SlowCache extends StreamCache {
  _SlowCache() : super(Directory('unused'));
  final listed = Completer<List<CacheEntry>>();
  @override
  Future<List<CacheEntry>> entries() => listed.future;
}

/// A cache with nothing in it that never touches the disk (fake time).
class _EmptyCache extends StreamCache {
  _EmptyCache() : super(Directory('unused'));
  @override
  Future<File?> finished(String key) async => null;
}

class _FakeRemote extends RemoteLink {
  _FakeRemote(this._port, {this.startCompleter})
    : super(lib: null, pref: (_) => null, savePref: (_, _) async {});
  final int _port;
  final Completer<void>? startCompleter;
  bool running = false;
  bool starting = false;
  int stops = 0;

  @override
  bool get available => true;
  @override
  bool get enrolled => true;
  @override
  int? get port => running ? _port : null;
  @override
  bool get active => running || starting;
  @override
  bool carries(String host, int port) =>
      running && host == '127.0.0.1' && port == _port;
  @override
  Future<int?> ensureRunning() async {
    starting = true;
    if (startCompleter != null) await startCompleter!.future;
    starting = false;
    running = true;
    return _port;
  }

  /// The tunnel's selected path: "relay", "direct", or null (none yet).
  String? kind;
  int rtt = 10;
  Map<String, Object?> facts = const {};
  @override
  Map<String, Object?> status() => kind == null
      ? const {}
      : {
          'connected': true,
          'path': {
            'selected': {'kind': kind, 'rtt_ms': rtt},
          },
          ...facts,
        };

  @override
  String? get pathLabel => running ? p2pPathLabel(status()) : null;

  @override
  Future<void> stop() async {
    if (!running && !starting) return;
    running = false;
    stops++;
  }
}

Map<String, Object?> _t(
  String id, {
  String q = 'aac_vbr_max',
  bool dsp = false,
}) => {
  'id': id,
  'title': 'Title $id',
  'artist': 'Artist',
  'album': 'Album',
  'quality': q,
  'extension': 'flac',
  'stream_path': '/api/v1/tracks/stream?path=%2F$id&quality=$q',
  'dsp_features': dsp ? {'bpm': 1} : null,
  'size': 3 << 20,
};

/// A remote link with no library behind it: it only counts the dials.
class _Tunnel extends RemoteLink {
  _Tunnel(_Host host)
    : super(lib: null, pref: host.pref, savePref: host.savePref);
  int dials = 0;

  @override
  bool get available => true;

  @override
  Future<int?> ensureRunning() async {
    if (!refused) dials++;
    return null;
  }

  @override
  Future<void> stop() async {}
}

/// A remote link that dials several computers at once and reaches [reaches].
class _Racer extends RemoteLink {
  _Racer(_Host host, this.reaches)
    : super(lib: null, pref: host.pref, savePref: host.savePref);
  String? reaches;
  int starts = 0, stops = 0, atOnce = 0;
  List<String> dialled = const [];
  bool running = false;

  @override
  bool get available => true;
  @override
  int? get port => running ? 45555 : null;
  @override
  bool get active => running;
  @override
  bool carries(String host, int port) =>
      running && host == '127.0.0.1' && port == 45555;
  @override
  Map<String, Object?> status() => running
      ? {'connected': reaches != null, 'peer': reaches, 'dials': atOnce}
      : const {};
  @override
  Future<int?> ensureRunning() async {
    if (refused) return null;
    if (!running) {
      running = true;
      starts++;
      dialled = [macId!, ...?alsoDial?.call()];
      atOnce = dialled.length;
    }
    return 45555;
  }

  @override
  Future<void> stop() async {
    if (running) stops++;
    running = false;
  }
}

void main() {
  late FakeMac mac;
  late _Host host;
  late RecordingBridge bridge;
  late List<String> listenerLog;
  late List<String> sweeps;

  setUp(() {
    mac = FakeMac();
    host = _Host();
    bridge = RecordingBridge();
    NotificationBridge.instance = bridge;
    listenerLog = [];
    sweeps = [];
  });

  CompanionSyncManager make(
    FakeAsync async, {
    List<String>? sweepFinds,
    ValueListenable<int?>? cable,
    FakeMac? other,
    int? usbPort = defaultCompanionPort,
    String? hotspot,
  }) {
    final m = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(
        other != null && other.host == h ? other : mac,
        h,
        p,
        t,
      ),
      listenerFactory: (f) => FakeListener(f, listenerLog),
      localIp: () async => '192.168.1.20',
      hotspotIp: (_) async => hotspot,
      sweep: (ip, port) async {
        sweeps.add('$ip:$port');
        return sweepFinds ?? const [];
      },
      deviceName: () async => 'Pixel',
      clock: _Clock(async),
      cablePort: cable,
      usbPort: usbPort,
    );
    return host.manager = m;
  }

  void pair() {
    host.prefs['companion_paired_token'] = 'tok';
    host.prefs['companion_paired_host'] = mac.host;
    host.prefs['companion_paired_port'] = mac.port;
  }

  group('connection', () {
    test('a saved token connects on the first probe; Wi-Fi address kept', () {
      fakeAsync((async) {
        pair();
        final m = make(async);
        expect(m.enabled, isFalse);
        m.start();
        async.flushMicrotasks();
        expect(host.prefs['companion_sync_enabled'], true);
        expect(m.isConnected, isTrue);
        expect(m.discoveredServer, {
          'name': 'Test Mac',
          'ip': mac.host,
          'port': 8945,
          'features_version': 5,
          'os': 'macOS',
        });
        expect(host.prefs['companion_paired_name'], 'Test Mac');
        // Listening stopped once connected.
        expect(listenerLog, ['start', 'stop']);
        m.stop();
        async.flushTimers();
      });
    });

    test('a phone without an Android USB tunnel ignores saved loopback', () {
      fakeAsync((async) {
        mac.host = '127.0.0.1';
        pair();
        final m = make(async, usbPort: null)..start();
        async.flushMicrotasks();
        expect(m.isConnected, isFalse);
        m.stop();
        async.flushTimers();
      });
    });

    test('the USB tunnel is tried first and is never saved', () {
      fakeAsync((async) {
        mac.host = '127.0.0.1';
        host.prefs['companion_paired_token'] = 'tok';
        final m = make(async)..start();
        async.flushMicrotasks();
        expect(m.isConnected, isTrue);
        expect(host.prefs.containsKey('companion_paired_host'), isFalse);
        m.stop();
        async.flushTimers();
      });
    });

    test('the USB cable (accessory mode): plugged in connects at once, '
        'pulled out drops the session', () {
      fakeAsync((async) {
        final cable = ValueNotifier<int?>(null);
        mac
          ..host = '127.0.0.1'
          ..port = 41234;
        // The fake Mac wants its token; the real one trusts loopback
        // (mai_an_mac/test/aoa_mux_test.dart).
        host.prefs['companion_paired_token'] = 'tok';
        final m = make(async, cable: cable)..start();
        async.flushMicrotasks();
        expect(m.isConnected, isFalse);
        cable.value = 41234;
        async.flushMicrotasks();
        expect(m.isConnected, isTrue);
        expect(m.client!.port, 41234);
        expect(host.prefs.containsKey('companion_paired_host'), isFalse);
        cable.value = null;
        async.flushMicrotasks();
        expect(m.isConnected, isFalse);
        expect(m.lastError, 'USB cable unplugged');
        m.stop();
        async.flushTimers();
      });
    });

    test('plugging the cable in moves a Wi-Fi (or remote) session onto it', () {
      fakeAsync((async) {
        final cable = ValueNotifier<int?>(null);
        pair();
        mac.also.add(('127.0.0.1', 41234));
        final m = make(async, cable: cable)..start();
        async.flushMicrotasks();
        expect((m.client!.host, m.client!.port), (mac.host, 8945));
        cable.value = 41234;
        async.flushMicrotasks();
        expect(m.isConnected, isTrue);
        expect((m.client!.host, m.client!.port), ('127.0.0.1', 41234));
        // The Wi-Fi address stays saved for when the cable is pulled.
        expect(host.prefs['companion_paired_host'], mac.host);
        cable.value = null;
        async.flushMicrotasks();
        expect(m.lastError, 'USB cable unplugged');
        async.elapse(const Duration(seconds: 6));
        expect((m.client?.host, m.client?.port), (mac.host, 8945));
        m.stop();
        async.flushTimers();
      });
    });

    test('cable plugged in while in background takes over on resume', () {
      fakeAsync((async) {
        final cable = ValueNotifier<int?>(null);
        pair();
        mac.also.add(('127.0.0.1', 41234));
        final m = make(async, cable: cable)..start();
        async.flushMicrotasks();
        expect((m.client!.host, m.client!.port), (mac.host, 8945));
        host.background = true;
        m.handleAppBackground();
        cable.value = 41234;
        async.flushMicrotasks();
        // Ignored while out of sight.
        expect((m.client!.host, m.client!.port), (mac.host, 8945));
        host.background = false;
        m.handleAppResume();
        async.flushMicrotasks();
        expect((m.client!.host, m.client!.port), ('127.0.0.1', 41234));
        m.stop();
        async.flushTimers();
      });
    });

    test(
      'a live cable missed on plug-in is picked up on the next heartbeat',
      () {
        fakeAsync((async) {
          final cable = ValueNotifier<int?>(null);
          pair();
          final m = make(async, cable: cable)..start();
          async.flushMicrotasks();
          expect((m.client!.host, m.client!.port), (mac.host, 8945));
          // Plug in before the Mac answers over the cable: initial probe misses.
          cable.value = 41234;
          async.flushMicrotasks();
          expect((m.client!.host, m.client!.port), (mac.host, 8945));
          // Cable starts answering; the next heartbeat switches onto it.
          mac.also.add(('127.0.0.1', 41234));
          async.elapse(const Duration(seconds: 16));
          expect((m.client!.host, m.client!.port), ('127.0.0.1', 41234));
          m.stop();
          async.flushTimers();
        });
      },
    );

    test('a big download first gives a relayed link a moment to turn direct, '
        'and tries the home address', () {
      fakeAsync((async) {
        final remote = _FakeRemote(45555);
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..host = '127.0.0.1'
          ..port = 45555;
        final m = make(async)..remote = remote;
        m.start();
        async.flushMicrotasks();
        expect(m.viaRemote(), isTrue);
        int? wait({bool Function()? stop, void Function()? at2s}) {
          int? took;
          final t0 = async.elapsed;
          m
              .settleDirect(stop ?? () => false)
              .then((_) => took = (async.elapsed - t0).inMilliseconds);
          async.elapse(const Duration(seconds: 2));
          at2s?.call();
          async.elapse(const Duration(seconds: 10));
          return took;
        }

        // Relayed all along: it doesn't wait for ever.
        remote.kind = 'relay';
        expect(wait(), inInclusiveRange(8000, 8600));
        // iroh finds the direct path after 2 s.
        expect(
          wait(at2s: () => remote.kind = 'direct'),
          inInclusiveRange(2000, 2600),
        );
        // Direct already: no wait.
        expect(wait(), 0);
        // Cancelled.
        remote.kind = 'relay';
        expect(wait(stop: () => true), lessThan(600));
        m.stop();
        async.flushTimers();
      });
    });

    test('moving from remote to the cable stops the remote tunnel', () {
      fakeAsync((async) {
        final cable = ValueNotifier<int?>(null);
        final remote = _FakeRemote(45555);
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..host = '127.0.0.1'
          ..port = 45555;
        mac.also.add(('127.0.0.1', 41234));
        final m = make(async, cable: cable)..remote = remote;
        m.start();
        async.flushMicrotasks();
        expect(m.viaRemote(), isTrue);
        expect(remote.running, isTrue);
        cable.value = 41234;
        async.flushMicrotasks();
        expect((m.client!.host, m.client!.port), ('127.0.0.1', 41234));
        expect(m.viaRemote(), isFalse);
        expect(remote.running, isFalse);
        expect(remote.stops, 1);
        m.stop();
        async.flushTimers();
      });
    });

    test(
      'backgrounding mid-probe stops the remote tunnel instead of leaking it',
      () {
        fakeAsync((async) {
          final gate = Completer<void>();
          final remote = _FakeRemote(45555, startCompleter: gate);
          host.prefs['companion_paired_token'] = 'tok';
          mac
            ..host = '127.0.0.1'
            ..port = 45555;
          final m = make(async)..remote = remote;
          m.start();
          async.flushMicrotasks();
          expect(remote.starting, isTrue);
          // App goes to background before remote.ensureRunning finishes.
          host.background = true;
          m.handleAppBackground();
          gate.complete();
          async.flushMicrotasks();
          expect(remote.running, isFalse);
          expect(m.isConnected, isFalse);
          m.stop();
          async.flushTimers();
        });
      },
    );

    test('a download from the computer keeps the remote link with the app '
        'closed; it goes once the download ends', () {
      fakeAsync((async) {
        final remote = _FakeRemote(45555);
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..host = '127.0.0.1'
          ..port = 45555;
        final m = make(async)..remote = remote;
        m.start();
        async.flushMicrotasks();
        expect(m.viaRemote(), isTrue);
        expect(m.downloadTransfers([_t('a')]), 1);
        // Swiped away mid-download.
        host.background = true;
        m.handleAppBackground();
        async.elapse(const Duration(seconds: 30));
        expect(remote.running, isTrue);
        expect(m.isConnected, isTrue);
        m.onTransferFinished('a', ok: true);
        async.flushMicrotasks();
        expect(mac.acked, contains('a'), reason: 'acked before letting go');
        expect(remote.running, isFalse);
        expect(m.isConnected, isFalse);
        m.stop();
        async.flushTimers();
      });
    });

    test('the remote keeps the tunnel on lock until the Mac handover ends', () {
      fakeAsync((async) {
        final remote = _FakeRemote(45555);
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..host = '127.0.0.1'
          ..port = 45555;
        var controlling = true;
        final m = make(async)
          ..remote = remote
          ..isControllingComputer = () => controlling;
        m.start();
        async.flushMicrotasks();
        expect(m.viaRemote(), isTrue);
        host.background = true;
        m.handleAppBackground();
        async.elapse(const Duration(minutes: 2));
        expect(remote.running, isTrue);
        expect(m.isConnected, isTrue);
        controlling = false;
        m.playbackChanged();
        async.flushMicrotasks();
        expect(remote.running, isFalse);
        expect(m.isConnected, isFalse);
        m.stop();
        async.flushTimers();
      });
    });

    test(
      'locked copy keeps one tunnel through slow ranges and a track change',
      () {
        fakeAsync((async) {
          final remote = _FakeRemote(45555);
          host.prefs['companion_paired_token'] = 'tok';
          mac
            ..host = '127.0.0.1'
            ..port = 45555;
          final m = make(async)..remote = remote;
          final hold = MacCopyHold(
            computer: () => 'Mac',
            onChange: m.playbackChanged,
          );
          m.isMacCopying = () => hold.active;
          m.start();
          async.flushMicrotasks();
          final original = m.client;
          expect(original, isNotNull);
          hold.prepare('/a');
          host.background = true;
          m.handleAppBackground();
          for (var i = 0; i < 6; i++) {
            final path = i < 3 ? '/a' : '/b';
            final finish = hold.beginRange(path);
            async.elapse(const Duration(seconds: 21));
            expect(remote.running, isTrue);
            expect(m.client, same(original));
            expect(finish(), isTrue);
            hold.served({'i': i ~/ 3, 'n': 2}, path, (i % 3) * 10, 10, 30);
          }
          async.flushMicrotasks();
          expect(hold.active, isFalse);
          expect(remote.running, isFalse);
          m.stop();
          async.flushTimers();
        });
      },
    );

    test('the Mac copying the queue\'s phone-only songs keeps the tunnel '
        'on lock until they are there', () {
      fakeAsync((async) {
        final remote = _FakeRemote(45555);
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..host = '127.0.0.1'
          ..port = 45555;
        var copying = true;
        // Build 30: not the remote (it played from the Mac's page), only
        // the source of what plays there.
        final m = make(async)
          ..remote = remote
          ..isControllingComputer = (() => false)
          ..isMacCopying = (() => copying);
        m.start();
        async.flushMicrotasks();
        host.background = true;
        m.handleAppBackground();
        async.elapse(const Duration(seconds: 30));
        expect(remote.running, isTrue);
        expect(m.isConnected, isTrue);
        copying = false;
        m.playbackChanged();
        async.flushMicrotasks();
        expect(remote.running, isFalse);
        expect(m.isConnected, isFalse);
        m.stop();
        async.flushTimers();
      });
    });

    test(
      'unlock rechecks a dead Mac route and starts discovery immediately',
      () {
        fakeAsync((async) {
          pair();
          final m = make(async)..isControllingComputer = () => true;
          m.start();
          async.flushMicrotasks();
          expect(m.isConnected, isTrue);
          host.background = true;
          m.handleAppBackground();
          // The radio changed while the phone was suspended.
          mac.up = false;
          host.background = false;
          m.handleAppResume();
          async.flushMicrotasks();
          expect(m.isConnected, isFalse);
          mac.up = true;
          async.elapse(const Duration(seconds: 5));
          expect(m.isConnected, isTrue);
          m.stop();
          async.flushTimers();
        });
      },
    );

    test('a send to the computer keeps the link with the app closed', () {
      fakeAsync((async) {
        final remote = _FakeRemote(45555);
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..host = '127.0.0.1'
          ..port = 45555;
        final m = make(async)..remote = remote;
        m.start();
        async.flushMicrotasks();
        final gate = Completer<void>();
        unawaited(m.activity(() => gate.future));
        host.background = true;
        m.handleAppBackground();
        async.elapse(const Duration(seconds: 30));
        expect(remote.running, isTrue);
        gate.complete();
        async.flushMicrotasks();
        expect(remote.running, isFalse);
        m.stop();
        async.flushTimers();
      });
    });

    test('plugging the cable in wakes a sync gone idle', () {
      fakeAsync((async) {
        final cable = ValueNotifier<int?>(null);
        mac
          ..host = '127.0.0.1'
          ..port = 41234;
        // The fake Mac wants its token; the real one trusts loopback
        // (mai_an_mac/test/aoa_mux_test.dart).
        host.prefs['companion_paired_token'] = 'tok';
        final m = make(async, cable: cable)..start();
        host.background = true;
        async.elapse(const Duration(minutes: 16));
        expect(m.isAsleep, isTrue);
        cable.value = 41234;
        async.flushMicrotasks();
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        m.stop();
        async.flushTimers();
      });
    });

    test('no token: the PIN is asked for once, then only when looking', () {
      fakeAsync((async) {
        host.prefs['companion_paired_host'] = mac.host;
        final m = make(async)..start();
        async.flushMicrotasks();
        expect(host.pins, hasLength(1));
        final p = host.pins.single;
        expect((p.name, p.host, p.via), ('Test Mac', mac.host, mac.host));
        // Open: the probe doesn't ask again.
        async.elapse(const Duration(seconds: 9));
        expect(host.pins, hasLength(1));
        // "Not now" is an answer: it doesn't come back by itself.
        host.dismissPinPrompt(p);
        async.elapse(const Duration(minutes: 10));
        expect(host.pins, hasLength(1));
        // The user looks for a computer: asked again.
        m.findMac();
        async.elapse(const Duration(seconds: 5));
        expect(host.pins, hasLength(2));
        m.stop();
        async.flushTimers();
      });
    });

    test("someone else's computer never asks a phone that has its own", () {
      fakeAsync((async) {
        pair();
        final other = FakeMac()
          ..name = 'Stranger'
          ..host = '192.168.1.77'
          ..token = 'theirs';
        final m = make(async, other: other)..start();
        async.flushMicrotasks();
        expect(m.isConnected, isTrue);
        mac.up = false;
        async.elapse(const Duration(seconds: 40));
        expect(m.isConnected, isFalse);
        m.handleDiscoveredServer({'ip': other.host, 'port': 8945});
        async.elapse(const Duration(seconds: 2));
        expect(host.pins, isEmpty);
        // Typed by the user, it does.
        m.connectManual(other.host, 8945);
        async.elapse(const Duration(seconds: 2));
        expect(host.pins.single.name, 'Stranger');
        m.stop();
        async.flushTimers();
      });
    });

    test('away, a computer that no longer knows the phone: three knocks, '
        'said once, then the other computer', () {
      fakeAsync((async) {
        pair();
        mac.up = false;
        host.prefs['companion_p2p_mac'] = 'a' * 64;
        host.prefs['companion_known'] = jsonEncode([
          {'token': 'tok', 'name': 'Test Mac', 'p2p_mac': 'a' * 64, 'last': 2},
          {'token': 'tok2', 'name': 'Box', 'p2p_mac': 'b' * 64, 'last': 1},
        ]);
        final m = make(async);
        final remote = _Tunnel(host);
        m.remote = remote;
        m.start();
        async.flushMicrotasks();
        const no = {
          'kind': 'conn.down',
          'why': 'closed by peer: not paired (code 1)',
        };
        m.tunnelEvent(no);
        m.tunnelEvent({'kind': 'conn.down', 'why': 'timed out'});
        m.tunnelEvent(no);
        expect(remote.refused, isFalse);
        expect(host.snacks, isEmpty);
        m.tunnelEvent(no);
        expect(remote.refusedBy('a' * 64), isTrue);
        expect(host.snacks.single, startsWith('Test Mac no longer knows'));
        async.elapse(const Duration(seconds: 10));
        expect(remote.macId, 'b' * 64);

        // That one too: nothing is dialled any more, and the page says why.
        for (var i = 0; i < 3; i++) {
          m.tunnelEvent(no);
        }
        expect(remote.refused, isTrue);
        async.elapse(const Duration(seconds: 5));
        final dials = remote.dials;
        async.elapse(const Duration(minutes: 5));
        expect(remote.dials, dials);
        expect(m.remoteTrouble, RemoteLink.notKnown);
        expect(host.snacks, hasLength(2));
        // The user looks: both are tried again.
        m.findMac();
        async.flushMicrotasks();
        expect(remote.refusedBy('a' * 64), isFalse);
        m.stop();
        async.flushTimers();
      });
    });

    test('a computer that goes to sleep: said so, and barely looked for', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        expect(m.isConnected, isTrue);
        m.goodbye('sleep');
        expect(m.isConnected, isFalse);
        expect(m.computerSlept, isNotNull);
        expect(m.isSearching, isFalse);
        expect(m.lastError, 'Test Mac went to sleep');
        expect(m.remoteTrouble, isNull);
        // Still falling asleep: it would answer, and isn't asked.
        final pings = mac.pings;
        async.elapse(const Duration(seconds: 14));
        expect(mac.pings, pings);
        expect(m.isConnected, isFalse);
        mac.up = false;
        async.elapse(const Duration(minutes: 20));
        // A look every two minutes, at its two addresses.
        expect(mac.pings - pings, lessThanOrEqualTo(22));
        expect(m.computerSlept, isNotNull);
        // Awake again: found without the user, and nothing of it is left.
        mac.up = true;
        async.elapse(const Duration(minutes: 2));
        expect(m.isConnected, isTrue);
        expect(m.computerSlept, isNull);
        mac.up = false;
        async.elapse(const Duration(seconds: 40));
        expect(m.isSearching, isTrue, reason: 'lost, not asleep');
        m.stop();
        async.flushTimers();
      });
    });

    test('asleep: opening the app or asking for it looks at once', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        m.goodbye('sleep');
        async.elapse(const Duration(seconds: 40));
        m.goodbye('sleep'); // Connected again after the settle: it says so.
        async.elapse(const Duration(seconds: 5));
        expect(m.isConnected, isFalse);
        m.findMac();
        async.elapse(const Duration(seconds: 20));
        expect(m.isConnected, isTrue);
        // Closed, not asleep: looked for as usual.
        m.goodbye('quit');
        expect(m.lastError, 'Mai An Companion was closed on Test Mac');
        expect(m.isSearching, isTrue);
        async.elapse(const Duration(seconds: 5));
        expect(m.isConnected, isTrue);
        m.stop();
        async.flushTimers();
      });
    });

    test('one of two asleep: the other is still looked for', () {
      fakeAsync((async) {
        pair();
        host.prefs['companion_known'] = jsonEncode([
          {'token': 'tok', 'name': 'Test Mac', 'last': 2},
          {'token': 'tok2', 'name': 'Box', 'last': 1},
        ]);
        final m = make(async)..start();
        async.flushMicrotasks();
        m.goodbye('sleep');
        mac.up = false;
        expect(m.isSearching, isTrue);
        final pings = mac.pings;
        async.elapse(const Duration(minutes: 1));
        expect(mac.pings - pings, greaterThan(5));
        m.stop();
        async.flushTimers();
      });
    });

    test('stuck on the relay: what to do, after a moment; the journal keeps '
        'the path, not each round trip', () {
      fakeAsync((async) {
        final paths = <Object?>[];
        final remote = _FakeRemote(45555)
          ..kind = 'relay'
          ..facts = const {
            'net': {'udp_v4': true, 'global_v4': '203.0.113.5:48945'},
            'peer_addrs': ['203.0.113.5:61022'],
          };
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..host = '127.0.0.1'
          ..port = 45555;
        final m = make(async)
          ..remote = remote
          ..onLinkEvent = (kind, data) {
            if (kind == 'path') paths.add(data['label']);
          };
        m.start();
        async.flushMicrotasks();
        expect(m.viaRemote(), isTrue);
        expect(m.relayTip, isNull, reason: 'direct may still come');
        for (var i = 0; i < 6; i++) {
          remote.rtt += 7;
          async.elapse(const Duration(seconds: 15));
        }
        expect(m.relayTip!.title, 'This Wi-Fi keeps your devices apart');
        expect(paths, hasLength(1));
        remote.kind = 'direct';
        async.elapse(const Duration(seconds: 15));
        expect(m.relayTip, isNull);
        expect(paths, hasLength(2));
        m.stop();
        async.flushTimers();
      });
    });

    test('pairing: bad input, a wrong PIN, the right one', () {
      fakeAsync((async) {
        host.prefs['companion_paired_host'] = mac.host;
        final m = make(async)..start();
        async.flushMicrotasks();
        final p = host.pins.single;
        String? err;
        p.submit('12a4').then((e) => err = e);
        async.flushMicrotasks();
        expect(err, 'Please enter the 4-digit PIN.');
        p.submit('1111').then((e) => err = e);
        async.flushMicrotasks();
        expect(
          err,
          startsWith('Incorrect PIN. Check the code on your computer'),
        );
        p.submit(' 4321 ').then((e) => err = e);
        async.flushMicrotasks();
        expect(err, isNull);
        expect(m.isConnected, isTrue);
        expect(m.pinPromptOpen, isFalse);
        expect(host.prefs['companion_paired_token'], 'tok');
        expect(host.snacks, contains('Connected to Test Mac'));
        m.stop();
        async.flushTimers();
      });
    });

    test('the heartbeat keeps going while the phone indexes its cache', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        expect(m.isConnected, isTrue);
        final cache = _SlowCache();
        m.streamer = SongStreamer(
          cache: cache,
          copies: (_) async => [],
          devices: ({fill = false}) => [],
          metered: () async => false,
          pref: (_) => null,
          savePref: (_, _) async {},
        );
        final before = mac.pings;
        async.elapse(const Duration(seconds: 30));
        expect(mac.pings, greaterThanOrEqualTo(before + 2));
        cache.listed.complete([]);
        async.elapse(const Duration(seconds: 15));
        expect(m.client!.headers()['X-Stream-Cache'], '0');
        m.stop();
        async.flushTimers();
      });
    });

    test('heartbeat: two misses drop the link; a revoked token too', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        mac.up = false;
        async.elapse(const Duration(seconds: 15));
        expect(m.isConnected, isTrue); // one miss is Wi-Fi power save
        async.elapse(const Duration(seconds: 15));
        expect(m.isConnected, isFalse);
        expect(m.lastError, 'The computer stopped responding');
        expect(m.isSearching, isTrue);

        mac.up = true;
        async.elapse(const Duration(seconds: 4)); // the probe reconnects
        expect(m.isConnected, isTrue);
        mac.token = 'rotated';
        async.elapse(const Duration(seconds: 15));
        expect(m.isConnected, isFalse);
        expect(m.lastError, 'Pairing was revoked on the computer');
        expect(host.prefs['companion_paired_token'], '');
        m.stop();
        async.flushTimers();
      });
    });

    test('while the live socket is up, a waking radio\'s misses keep it', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        m.debugLive = true;
        mac.up = false;
        // 5.1 N1: with the socket up, REST pings once a minute.
        async.elapse(const Duration(seconds: 180));
        expect(m.isConnected, isTrue, reason: 'three misses, socket up');
        async.elapse(const Duration(seconds: 60));
        expect(m.isConnected, isFalse);
        expect(m.lastError, 'The computer stopped responding');
        m.stop();
        async.flushTimers();
      });
    });

    test('looking says what each path said; not in the background', () {
      fakeAsync((async) {
        pair();
        mac.up = false;
        final m = make(async)..start();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 2));
        expect(m.isConnected, isFalse);
        expect(m.isSearching, isTrue);
        expect(m.searchDetail, 'No answer at 192.168.1.7');
        expect(m.reachInfo['title'], "Can't reach your computer");
        expect(m.reachInfo['text'], 'No answer at 192.168.1.7');
        expect(m.reachInfo['retry'], true);
        host.background = true;
        m.handleAppBackground();
        expect(m.isSearching, isFalse, reason: 'nothing probes back there');
        host.background = false;
        mac.up = true;
        m.handleAppResume();
        async.flushMicrotasks();
        expect(m.isConnected, isTrue);
        expect(m.searchDetail, isNull);
        m.stop();
        async.flushTimers();
      });
    });

    test('over the remote link, back home: moves to the LAN', () {
      fakeAsync((async) {
        final remote = _FakeRemote(45555);
        // QR-paired away from home: no saved LAN address yet.
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..host = '127.0.0.1'
          ..port = 45555
          ..lan = ['10.9.9.9', '192.168.1.7'];
        final m = make(async)..remote = remote;
        m.start();
        async.flushMicrotasks();
        expect(m.viaRemote(), isTrue);
        // Home: the Mac answers on the Wi-Fi this phone is on.
        mac.also.add(('192.168.1.7', 8945));
        async.elapse(const Duration(seconds: 15));
        async.flushMicrotasks();
        expect((m.client!.host, m.client!.port), ('192.168.1.7', 8945));
        expect(m.viaRemote(), isFalse);
        expect(remote.running, isFalse);
        expect(host.prefs['companion_paired_host'], '192.168.1.7');
        expect(host.pins, isEmpty);
        m.stop();
        async.flushTimers();
      });
    });

    test('5.1 N1: Wi-Fi lost is checked at once, not two heartbeats on', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        // On the phone's hotspot the computer still answers: kept.
        m.networkChanged({'transport': 'cell'});
        async.elapse(const Duration(seconds: 1));
        expect(m.isConnected, isTrue);
        // Gone with the Wi-Fi: dropped within a second, and looked for.
        mac.up = false;
        m.networkChanged({'transport': 'none'});
        async.elapse(const Duration(seconds: 1));
        expect(m.isConnected, isFalse);
        expect(m.lastError, contains('network: none'));
        mac.up = true;
        m.networkChanged({'transport': 'wifi', 'iface': 'wlan0'});
        async.elapse(const Duration(seconds: 1));
        expect(m.isConnected, isTrue, reason: 'Wi-Fi back: looked at once');
        m.stop();
        async.flushTimers();
      });
    });

    test('P0: a network change reaches the friend endpoint, settled', () {
      fakeAsync((async) {
        pair();
        final friends = _NetFriends();
        final m = make(async)..friends = friends;
        m.start();
        async.flushMicrotasks();
        // A burst (Wi-Fi lost, then mobile data) is told once, settled.
        m.networkChanged({'transport': 'none'});
        m.networkChanged({'transport': 'cell'});
        async.elapse(const Duration(seconds: 1));
        expect(friends.calls, [true]);
        // The same network again: nothing new to tell.
        m.networkChanged({'transport': 'cell'});
        async.elapse(const Duration(seconds: 1));
        expect(friends.calls, [true]);
        // Offline: told, so nothing is tried while there is no network.
        m.networkChanged({'transport': 'none'});
        async.elapse(const Duration(seconds: 1));
        expect(friends.calls, [true, false]);
        m.stop();
        async.flushTimers();
      });
    });

    test('5.1 N1: looking backs off; the app opening looks quickly again', () {
      fakeAsync((async) {
        pair();
        mac.up = false;
        // One path to try (no adb tunnel): one ping per round.
        final m = make(async, usbPort: null)..start();
        async.flushMicrotasks();
        int pingsIn(Duration d) {
          final before = mac.pings;
          async.elapse(d);
          return mac.pings - before;
        }

        expect(pingsIn(const Duration(seconds: 60)), greaterThanOrEqualTo(14));
        expect(pingsIn(const Duration(seconds: 60)), lessThanOrEqualTo(5));
        async.elapse(const Duration(minutes: 5));
        expect(pingsIn(const Duration(minutes: 3)), lessThanOrEqualTo(4));
        m.handleAppResume();
        expect(pingsIn(const Duration(seconds: 20)), greaterThanOrEqualTo(5));
        m.stop();
        async.flushTimers();
      });
    });

    test('5.1 N1: while the live socket is up, REST pings once a minute', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        var before = mac.pings;
        async.elapse(const Duration(minutes: 2));
        expect(
          mac.pings - before,
          greaterThanOrEqualTo(8),
          reason: 'no socket',
        );
        m.debugLive = true;
        before = mac.pings;
        async.elapse(const Duration(minutes: 2));
        expect(mac.pings - before, lessThanOrEqualTo(2));
        m.stop();
        async.flushTimers();
      });
    });

    test('5.1 N1: away, Wi-Fi joined or a direct LAN path: home at once', () {
      for (final how in ['wifi', 'path']) {
        fakeAsync((async) {
          final remote = _FakeRemote(45555);
          host.prefs['companion_paired_token'] = 'tok';
          mac
            ..host = '127.0.0.1'
            ..port = 45555
            ..lan = ['10.9.9.9', '192.168.1.7']
            ..also.clear();
          final m = make(async)..remote = remote;
          m.networkChanged({'transport': 'cell'});
          m.start();
          async.elapse(const Duration(seconds: 1));
          expect(m.viaRemote(), isTrue);
          mac.also.add(('192.168.1.7', 8945));
          if (how == 'wifi') {
            m.networkChanged({'transport': 'wifi', 'iface': 'wlan0'});
          } else {
            m.tunnelEvent({
              'kind': 'path.selected',
              'path': 'direct',
              'addr': '192.168.1.7:51820',
              'rtt_ms': 4.0,
            });
          }
          async.elapse(const Duration(seconds: 1));
          expect(m.viaRemote(), isFalse, reason: how);
          expect((m.client!.host, m.client!.port), ('192.168.1.7', 8945));
          m.stop();
          async.flushTimers();
        });
      }
    });

    test('on screen the link stays; 15 idle minutes in the background: '
        'asleep, loops stopped; opening the app brings it back (5.3 C1)', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 30));
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        // The idle minutes count from leaving the app.
        host.background = true;
        m.handleAppBackground();
        async.elapse(const Duration(minutes: 14));
        expect(m.isAsleep, isFalse);
        async.elapse(const Duration(minutes: 1, seconds: 15));
        expect(m.isAsleep, isTrue);
        expect(m.isConnected, isFalse);
        expect(m.enabled, isTrue);
        final pings = mac.pings;
        async.elapse(const Duration(minutes: 5));
        expect(mac.pings, pings);
        host.background = false;
        m.handleAppResume();
        async.flushMicrotasks();
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        m.stop();
        async.flushTimers();
      });
    });

    group('a stream rides the link (5.3 C2)', () {
      const copy = SongCopy(
        fileId: 1,
        songId: 1,
        device: 'mac-1',
        deviceName: 'Test Mac',
        path: '/m/a.flac',
        location: 'Music',
        locationKind: 'folder',
        sha: 'abc',
        codec: 'flac',
      );
      late Duration wait;
      setUp(() => wait = CompanionSyncManager.streamLinkWait);
      tearDown(() => CompanionSyncManager.streamLinkWait = wait);

      test('the cable pulled mid-song: the next part comes over Wi-Fi', () {
        fakeAsync((async) {
          pair();
          mac
            ..uid = 'mac-1'
            ..also.add(('127.0.0.1', 41234));
          final cable = ValueNotifier<int?>(41234);
          final m = make(async, cable: cable)..start();
          async.flushMicrotasks();
          expect(m.client!.host, '127.0.0.1');
          final dev = m.streamDevices().single;
          expect(dev.connected, isTrue);
          dev.fetch(copy, 0, 10);
          async.flushMicrotasks();
          // The cable stops carrying anything; the stream's next part
          // fails on it.
          mac.also.clear();
          Object? failed;
          dev.fetch(copy, 10, 10).catchError((Object e) {
            failed = e;
            return (bytes: Uint8List(0), total: 0);
          });
          async.flushMicrotasks();
          expect(failed, isA<SocketException>());
          // Its retry asks the computer at once and waits for the link,
          // which comes back over Wi-Fi.
          ({Uint8List bytes, int total})? got;
          dev.fetch(copy, 10, 10).then((v) => got = v);
          async.elapse(const Duration(seconds: 10));
          expect(got?.total, 1000);
          expect(m.client!.host, mac.host);
          expect(mac.ranges, ['127.0.0.1:0', '${mac.host}:10']);
          m.stop();
          async.flushTimers();
        });
      });

      test('the stream quality setting reaches the computer as `as` '
          '(5.3 stream quality)', () {
        fakeAsync((async) {
          pair();
          mac.uid = 'mac-1';
          final m = make(async)..start();
          async.flushMicrotasks();
          final prefs = <String, Object?>{};
          m.streamer = SongStreamer(
            cache: _EmptyCache(),
            copies: (_) async => const [copy],
            devices: m.streamDevices,
            metered: () async => false,
            pref: (k) => prefs[k],
            savePref: (k, v) async => prefs[k] = v,
          );
          String? asked(LinkCost? cost) {
            m.debugLinkCost = cost;
            mac.ranges.clear();
            final p = planStream(const [copy], devices: m.streamDevices());
            p.sources.first.fetch(0, 10);
            async.flushMicrotasks();
            final r = mac.ranges.single.split(':');
            return r.length > 2 ? r.last : null;
          }

          const wifi = LinkCost(relayed: false, metered: false);
          const data = LinkCost(relayed: false, metered: true);
          const relay = LinkCost(relayed: true, metered: false);
          // Home, an unmetered direct path: the original.
          expect(asked(null), isNull);
          expect(asked(wifi), isNull);
          // Metered, or only the relay: a smaller copy.
          expect(asked(data), 'opus_192k');
          expect(asked(relay), 'opus_192k');
          prefs[StreamQuality.originalsPref] = 'true';
          expect(asked(data), isNull);
          expect(asked(relay), 'opus_192k');
          // The player's pick, wherever the phone is.
          prefs[StreamQuality.pickPref] = 'aac_192k';
          expect(asked(null), 'aac_192k');
          // The household's default, as the setting for data follows it.
          prefs
            ..remove(StreamQuality.pickPref)
            ..remove(StreamQuality.originalsPref)
            ..[StreamQuality.smallerPref] = 'mp3_256k';
          expect(asked(data), 'mp3_256k');
          expect(asked(wifi), isNull);
          m.stop();
          async.flushTimers();
        });
      });

      test('no link back in time: the device is given up', () {
        fakeAsync((async) {
          CompanionSyncManager.streamLinkWait = const Duration(seconds: 5);
          pair();
          mac.uid = 'mac-1';
          final m = make(async)..start();
          async.flushMicrotasks();
          final dev = m.streamDevices().single;
          mac.up = false;
          Object? failed;
          dev.fetch(copy, 0, 10).catchError((Object e) {
            failed = e;
            return (bytes: Uint8List(0), total: 0);
          });
          async.flushMicrotasks();
          expect(failed, isA<SocketException>());
          dev.fetch(copy, 0, 10).catchError((Object e) {
            failed = e;
            return (bytes: Uint8List(0), total: 0);
          });
          async.elapse(const Duration(seconds: 6));
          expect(failed, isA<StreamNotNow>());
          m.stop();
          async.flushTimers();
        });
      });
    });

    test('a song that waits for the link wakes a paused one (5.3 C3)', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        host.background = true;
        m.handleAppBackground();
        async.elapse(const Duration(minutes: 16));
        expect(m.isAsleep, isTrue);
        bool? up;
        m.whenConnected(const Duration(seconds: 8)).then((v) => up = v);
        async.elapse(const Duration(seconds: 1));
        expect(up, isTrue);
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        // Paused again, and the computer off: given up after its wait,
        // and the background stops looking again.
        async.elapse(const Duration(minutes: 16));
        expect(m.isAsleep, isTrue);
        mac.up = false;
        m.whenConnected(const Duration(seconds: 3)).then((v) => up = v);
        async.elapse(const Duration(seconds: 4));
        expect(up, isFalse);
        final pings = mac.pings;
        async.elapse(const Duration(minutes: 2));
        expect(mac.pings, pings);
        m.stop();
        async.flushTimers();
      });
    });

    test('playing never goes idle; the computer as remote control', () {
      fakeAsync((async) {
        pair();
        var playing = true;
        final m = make(async)..isPlaying = () => playing;
        m.start();
        async.flushMicrotasks();
        host.background = true;
        async.elapse(const Duration(minutes: 40));
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        // Stopped: idle again from the last use.
        playing = false;
        m.playbackChanged();
        async.elapse(const Duration(minutes: 16));
        expect(m.isAsleep, isTrue);
        // Playback starts again: awake and connected.
        playing = true;
        m.playbackChanged();
        async.flushMicrotasks();
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        m.stop();
        async.flushTimers();
      });
    });

    test(
      'playing in the background: a computer that restarts is found again',
      () {
        fakeAsync((async) {
          pair();
          var playing = true;
          final m = make(async)..isPlaying = () => playing;
          m.start();
          async.flushMicrotasks();
          host.background = true;
          mac.up = false;
          async.elapse(const Duration(minutes: 1));
          expect(m.isConnected, isFalse, reason: 'missed heartbeats drop it');
          mac.up = true;
          async.elapse(const Duration(seconds: 10));
          expect(m.isConnected, isTrue);
          // Not playing: the background stays quiet, as before.
          playing = false;
          mac.up = false;
          async.elapse(const Duration(minutes: 3));
          mac.up = true;
          final pings = mac.pings;
          async.elapse(const Duration(seconds: 30));
          expect(mac.pings, pings);
          m.stop();
          async.flushTimers();
        });
      },
    );

    test('songs coming here keep the link with the screen off, until the '
        'last one', () {
      fakeAsync((async) {
        pair();
        final m = make(async);
        m.start();
        async.flushMicrotasks();
        m.coming.begin('a', done: 0, total: 900);
        host.background = true;
        m.handleAppBackground();
        async.elapse(const Duration(minutes: 40));
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        m.coming.rest();
        async.elapse(const Duration(minutes: 40));
        expect(m.isAsleep, isTrue);
        m.stop();
        async.flushTimers();
      });
    });

    test('stay reachable: the background keeps the link, never idles', () {
      fakeAsync((async) {
        pair();
        var reachable = true;
        final m = make(async)..isReachable = () => reachable;
        m.start();
        async.flushMicrotasks();
        host.background = true;
        m.handleAppBackground();
        async.elapse(const Duration(minutes: 40));
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        // A Mac that restarts is found again, as when playing.
        mac.up = false;
        async.elapse(const Duration(minutes: 1));
        expect(m.isConnected, isFalse);
        mac.up = true;
        async.elapse(const Duration(seconds: 10));
        expect(m.isConnected, isTrue);
        expect(m.reachInfo['title'], startsWith('Connected to '));
        expect(m.reachInfo['text'], 'Home Wi-Fi');
        expect(m.reachInfo['since'], isNot(0));
        // Off (the tile, or auto-off): idle again, and asleep in time.
        reachable = false;
        m.reachableChanged();
        async.elapse(const Duration(minutes: 16));
        expect(m.isAsleep, isTrue);
        // On again from the tile: awake and connected with no screen.
        reachable = true;
        m.reachableChanged();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 4));
        expect(m.isAsleep, isFalse);
        expect(m.isConnected, isTrue);
        m.stop();
        async.flushTimers();
      });
    });

    group('music out of sight, over the internet', () {
      late _FakeRemote remote;
      CompanionSyncManager away(FakeAsync async, {bool streaming = false}) {
        host.prefs['companion_paired_token'] = 'tok';
        mac
          ..uid = 'mac-uid'
          ..host = '127.0.0.1'
          ..port = 45555;
        final m = make(async)
          ..remote = remote = _FakeRemote(45555)
          ..isPlaying = (() => true)
          ..isStreaming = (() => streaming)
          ..start();
        async.flushMicrotasks();
        expect(m.viaRemote(), isTrue);
        async.elapse(const Duration(minutes: 5));
        host.background = true;
        m.handleAppBackground();
        return m;
      }

      test('a song on the phone lets the link go after a minute; nothing is '
          'sent until the app opens or a computer wakes it', () {
        fakeAsync((async) {
          final m = away(async);
          async.elapse(const Duration(seconds: 50));
          expect(remote.running, isTrue, reason: 'back in a moment: kept');
          async.elapse(const Duration(seconds: 30));
          expect(remote.running, isFalse);
          expect(m.isConnected, isFalse);
          expect(m.friendsStandIn, 'mac-uid', reason: 'friends rest too');
          final pings = mac.pings;
          for (var i = 0; i < 10; i++) {
            async.elapse(const Duration(minutes: 4));
            m.playbackChanged(); // the next song
          }
          expect(remote.running, isFalse);
          expect(mac.pings, pings);
          // The Companion is opened: the phone is woken.
          var woken = true;
          m
            ..isReachable = (() => woken)
            ..woken();
          async.elapse(const Duration(seconds: 5));
          expect(m.isConnected, isTrue);
          woken = false;
          m.wakeEnded();
          async.elapse(const Duration(seconds: 90));
          expect(remote.running, isFalse);
          // So is the app.
          host.background = false;
          m.handleAppResume();
          async.elapse(const Duration(seconds: 5));
          expect(m.isConnected, isTrue);
          expect(m.friendsStandIn, isNull);
          m.stop();
          async.flushTimers();
        });
      });

      test('a song streamed from the computer keeps it', () {
        fakeAsync((async) {
          final m = away(async, streaming: true);
          async.elapse(const Duration(minutes: 40));
          expect(remote.running, isTrue);
          expect(m.isConnected, isTrue);
          m.stop();
          async.flushTimers();
        });
      });

      test('streamed songs that are here let it rest at once; the next one '
          'brings it back', () {
        fakeAsync((async) {
          final m = away(async);
          var missing = true;
          var told = 0;
          m
            ..isStreaming = (() => missing)
            ..inBursts = (() => true)
            ..onOutOfSight = (() => told++);
          async.elapse(const Duration(minutes: 3));
          expect(remote.running, isTrue, reason: 'songs are still to come');
          expect(told, greaterThan(5));
          missing = false;
          m.songsHere();
          async.elapse(const Duration(seconds: 12));
          expect(remote.running, isFalse);
          // The song changes: another one is needed.
          missing = true;
          m.playbackChanged();
          bool? up;
          unawaited(
            m.whenConnected(const Duration(seconds: 30)).then((v) => up = v),
          );
          async.elapse(const Duration(seconds: 5));
          expect(up, isTrue);
          async.elapse(const Duration(minutes: 1));
          expect(remote.running, isTrue);
          missing = false;
          m.songsHere();
          async.elapse(const Duration(seconds: 12));
          expect(remote.running, isFalse);
          m.stop();
          async.flushTimers();
        });
      });

      test('the computer using the phone keeps it', () {
        fakeAsync((async) {
          final m = away(async);
          for (var i = 0; i < 20; i++) {
            m.touch();
            async.elapse(const Duration(seconds: 40));
          }
          expect(remote.running, isTrue);
          async.elapse(const Duration(seconds: 40));
          expect(remote.running, isFalse);
          m.stop();
          async.flushTimers();
        });
      });

      test('a Companion page left open keeps it ten minutes', () {
        fakeAsync((async) {
          final m = away(async)..nowShare = NowShare(_Playing());
          expect(m.macWatching, isTrue);
          async.elapse(const Duration(minutes: 9));
          expect(remote.running, isTrue);
          async.elapse(const Duration(minutes: 2));
          expect(remote.running, isFalse);
          m.stop();
          async.flushTimers();
        });
      });

      test('home left with music on: not looked for without end', () {
        fakeAsync((async) {
          pair();
          final m = make(async)
            ..isPlaying = (() => true)
            ..start();
          async.flushMicrotasks();
          host.background = true;
          m.handleAppBackground();
          async.elapse(const Duration(minutes: 20));
          expect(m.isConnected, isTrue, reason: 'at home it stays');
          mac.up = false;
          async.elapse(const Duration(minutes: 7));
          final pings = mac.pings;
          async.elapse(const Duration(minutes: 30));
          expect(mac.pings, pings);
          m.stop();
          async.flushTimers();
        });
      });
    });

    test('unpair forgets the computer and does not ask for it again', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        m.unpair();
        async.flushMicrotasks();
        expect(m.isConnected, isFalse);
        expect(host.prefs['companion_paired_token'], '');
        expect(host.prefs['companion_paired_host'], '');
        expect(host.prefs['companion_paired_port'], 8945);
        expect(host.snacks.last, 'Unpaired from Test Mac.');
        m.stop();
        async.flushTimers();
      });
    });
  });

  group('several computers (5.0 C.4)', () {
    test('pair another, fall back to the one reached, pick, forget', () {
      fakeAsync((async) {
        pair();
        final box = FakeMac()
          ..name = 'Box'
          ..host = '192.168.1.8'
          ..token = 'tok2'
          ..pin = '5555';
        final m = make(async, other: box)..start();
        async.flushMicrotasks();
        expect(m.isConnected, isTrue);
        expect([for (final k in m.known.all) k.name], ['Test Mac']);

        // Another computer, by its address and PIN: both are kept.
        m.connectManual(box.host, 8945);
        async.flushMicrotasks();
        String? err = 'x';
        host.pins.single.submit('5555').then((e) => err = e);
        async.flushMicrotasks();
        expect(err, isNull);
        expect(m.client!.host, box.host);
        expect(host.prefs['companion_paired_token'], 'tok2');
        expect(m.currentComputer!.name, 'Box');
        expect([for (final k in m.known.all) k.token]..sort(), ['tok', 'tok2']);

        // Box goes away: the phone moves to the one it reaches, with its
        // own key, and asks for no PIN.
        box.up = false;
        async.elapse(const Duration(seconds: 40));
        expect(m.isConnected, isTrue);
        expect(m.client!.host, mac.host);
        expect(host.prefs['companion_paired_token'], 'tok');
        expect(host.prefs['companion_paired_name'], 'Test Mac');
        expect(host.pins, hasLength(1));

        // Picked from the list: Box again.
        box.up = true;
        final k = m.known.byToken('tok2')!;
        m.useComputer(k);
        async.flushMicrotasks();
        expect(m.client!.host, box.host);
        expect(m.currentComputer!.token, 'tok2');

        // Forget the other: Box stays in use, one is left.
        m.unpairFrom(m.known.byToken('tok')!);
        async.flushMicrotasks();
        expect([for (final k in m.known.all) k.name], ['Box']);
        expect(m.isConnected, isTrue);

        // A key that stopped working goes from the list.
        box.token = 'rotated';
        async.elapse(const Duration(seconds: 15));
        expect(m.isConnected, isFalse);
        expect(m.known.all, isEmpty);
        m.stop();
        async.flushTimers();
      });
    });
  });

  group('finding the right computer (5.0 D2.2)', () {
    test('a server is preferred; a pin overrides it', () {
      fakeAsync((async) {
        pair();
        final box = FakeMac()
          ..name = 'Box'
          ..host = '192.168.1.8'
          ..token = 'tok2'
          ..role = 'server';
        host.prefs['companion_known'] = jsonEncode([
          {'token': 'tok2', 'name': 'Box', 'host': box.host, 'port': 8945},
        ]);
        // The server answers only later: the phone starts on the Companion.
        box.up = false;
        final m = make(async, other: box)..start();
        async.flushMicrotasks();
        expect(m.client!.host, mac.host);
        expect(m.known.byToken('tok')!.role, 'companion');

        // Box was a server when last seen (its record said so).
        m.known.remember(m.known.byToken('tok2')!.copyWith(role: 'server'));
        async.flushMicrotasks();
        box.up = true;
        async.elapse(const Duration(seconds: 90));
        expect(m.client!.host, box.host);
        expect(m.computerRole.name, 'server');
        expect(host.prefs['companion_paired_token'], 'tok2');

        // Pinned: back to the Companion, and it stays there.
        m.pinComputer(m.known.byToken('tok'));
        async.flushMicrotasks();
        expect(m.pinnedToken, 'tok');
        expect(m.client!.host, mac.host);
        async.elapse(const Duration(minutes: 3));
        expect(m.client!.host, mac.host);

        // Unpinned: the server again.
        m.pinComputer(null);
        async.elapse(const Duration(seconds: 90));
        expect(m.client!.host, box.host);

        // Forgetting the pinned computer drops the pin.
        m.pinComputer(m.known.byToken('tok'));
        async.flushMicrotasks();
        m.unpairFrom(m.known.byToken('tok')!);
        async.flushMicrotasks();
        expect(m.pinnedToken, '');
        m.stop();
        async.flushTimers();
      });
    });
  });

  group('looking everywhere at once', () {
    void know(List<Map<String, Object?>> computers) {
      host.prefs['companion_paired_token'] = 'tok';
      host.prefs['companion_known'] = jsonEncode(computers);
    }

    const away = {'transport': 'cell', 'iface': 'rmnet0'};

    test('computers that are off cost no time', () {
      fakeAsync((async) {
        know([
          {'token': 'tok', 'name': 'A', 'host': '192.168.1.30', 'last': 4},
          {'token': 't2', 'name': 'B', 'host': '192.168.1.31', 'last': 3},
          {'token': 't3', 'name': 'C', 'host': '192.168.1.32', 'last': 2},
          {'token': 't4', 'name': 'D', 'host': '192.168.1.7', 'last': 1},
        ]);
        mac
          ..token = 't4'
          ..silent.addAll(['192.168.1.30', '192.168.1.31', '192.168.1.32']);
        final m = make(async)..start();
        async.elapse(const Duration(milliseconds: 250));
        expect(m.isConnected, isTrue);
        expect(m.client!.host, '192.168.1.7');
        expect(host.prefs['companion_paired_token'], 't4');
        m.stop();
        async.flushTimers();
      });
    });

    test('the preferred one, when it answers a moment later', () {
      fakeAsync((async) {
        know([
          {'token': 'tok', 'name': 'Desk', 'host': '192.168.1.7', 'last': 9},
          {
            'token': 'box',
            'name': 'Box',
            'host': '192.168.1.40',
            'last': 1,
            'role': 'server',
          },
        ]);
        final box = FakeMac()
          ..name = 'Box'
          ..token = 'box'
          ..host = '192.168.1.40'
          ..slow['192.168.1.40'] = const Duration(milliseconds: 120);
        final m = make(async, other: box)..start();
        async.elapse(const Duration(milliseconds: 150));
        expect(m.client?.host, '192.168.1.40');
        m.stop();
        async.flushTimers();
      });
    });

    test('a computer heard during a round is used at once', () {
      fakeAsync((async) {
        know([
          {'token': 'tok', 'name': 'A', 'host': '192.168.1.30', 'last': 4},
        ]);
        mac.silent.add('192.168.1.30');
        final m = make(async, usbPort: null)..start();
        async.elapse(const Duration(milliseconds: 100));
        expect(m.isConnected, isFalse);
        // It has a new address, which its beacon says.
        m.listener!.onDeviceFound!({'ip': '192.168.1.7', 'port': 8945});
        async.elapse(const Duration(milliseconds: 10));
        expect(m.client?.host, '192.168.1.7');
        // The round ending changes nothing, nor does a second beacon.
        async.elapse(const Duration(seconds: 3));
        expect(m.client?.host, '192.168.1.7');
        m.stop();
        async.flushTimers();
      });
    });

    test('two heard at once: the second waits its turn', () {
      fakeAsync((async) {
        know([
          {'token': 'tok', 'name': 'A', 'last': 4},
        ]);
        mac.silent.add('192.168.1.30');
        final m = make(async, usbPort: null)..start();
        async.elapse(const Duration(milliseconds: 100));
        final heard = m.listener!.onDeviceFound!;
        heard({'ip': '192.168.1.30', 'port': 8945});
        heard({'ip': '192.168.1.7', 'port': 8945});
        async.elapse(const Duration(milliseconds: 1600));
        expect(m.client?.host, '192.168.1.7');
        m.stop();
        async.flushTimers();
      });
    });

    test('mobile data: home addresses are left alone, but for a hotspot', () {
      for (final hotspot in [null, '192.168.43.1']) {
        fakeAsync((async) {
          mac.pinged.clear();
          know([
            {'token': 'tok', 'name': 'A', 'host': '192.168.1.7', 'last': 4},
          ]);
          final m = make(async, usbPort: null, hotspot: hotspot);
          m.networkChanged(away);
          m.start();
          async.elapse(const Duration(seconds: 1));
          expect(m.isConnected, hotspot != null);
          expect(mac.pinged.isEmpty, hotspot == null);
          m.stop();
          async.flushTimers();
        });
      }
    });

    test('away: every computer is dialled, the one that answers is used and '
        'its tunnel kept', () {
      fakeAsync((async) {
        know([
          {'token': 'tok', 'name': 'Desk', 'p2p_mac': 'a' * 64, 'last': 9},
          {'token': 't2', 'name': 'Old', 'p2p_mac': 'c' * 64, 'last': 2},
          {
            'token': 'box',
            'name': 'Box',
            'p2p_mac': 'b' * 64,
            'last': 1,
            'role': 'server',
          },
          // On a relay of its own: another tunnel's business.
          {
            'token': 't4',
            'name': 'Far',
            'p2p_mac': 'd' * 64,
            'p2p_relay': 'https://relay.example',
            'last': 1,
          },
        ]);
        host.prefs['companion_p2p_mac'] = 'a' * 64;
        mac.up = false;
        final old = FakeMac()
          ..name = 'Old'
          ..token = 't2'
          ..host = '127.0.0.1'
          ..port = 45555;
        final m = make(async, other: old, usbPort: null);
        final r = _Racer(host, 'c' * 64);
        m
          ..remote = r
          ..networkChanged(away)
          ..start();
        async.elapse(const Duration(seconds: 1));
        expect(r.dialled, ['b' * 64, 'a' * 64, 'c' * 64]);
        expect(m.viaRemote(), isTrue);
        expect(host.prefs['companion_paired_token'], 't2');
        expect(r.macId, 'c' * 64);
        expect((r.starts, r.stops), (1, 0));

        // That one goes: the tunnel only dials it, so all are again.
        old.up = false;
        r
          ..atOnce = 1
          ..reaches = null;
        async.elapse(const Duration(minutes: 1));
        expect(m.isConnected, isFalse);
        expect(r.starts, 2);
        expect(r.dialled, hasLength(3));
        m.stop();
        async.flushTimers();
      });
    });

    test('away: the computer picked by hand comes first', () {
      fakeAsync((async) {
        know([
          {'token': 'tok', 'name': 'Desk', 'p2p_mac': 'a' * 64, 'last': 9},
          {
            'token': 'box',
            'name': 'Box',
            'p2p_mac': 'b' * 64,
            'last': 1,
            'role': 'server',
          },
        ]);
        host.prefs['companion_p2p_mac'] = 'b' * 64;
        mac.up = false;
        final m = make(async, usbPort: null);
        final r = _Racer(host, null);
        m
          ..remote = r
          ..networkChanged(away)
          ..start();
        async.elapse(const Duration(seconds: 1));
        expect(r.dialled.first, 'b' * 64);
        m.useComputer(m.known.all.firstWhere((k) => k.token == 'tok'));
        async.elapse(const Duration(seconds: 1));
        expect(r.dialled, ['a' * 64, 'b' * 64]);
        m.stop();
        async.flushTimers();
      });
    });

    test('the computer stands in for friends only out of sight', () {
      fakeAsync((async) {
        pair();
        mac.uid = 'mac-uid';
        final m = make(async)..start();
        async.elapse(const Duration(seconds: 1));
        expect(m.isConnected, isTrue);
        expect(m.friendsStandIn, isNull);
        host.background = true;
        expect(m.friendsStandIn, 'mac-uid');
        mac.up = false;
        host.background = false;
        async.elapse(const Duration(minutes: 1));
        host.background = true;
        expect(m.friendsStandIn, isNull);
        m.stop();
        async.flushTimers();
      });
    });

    test('the friends connection spares mobile data, not Wi-Fi', () {
      fakeAsync((async) {
        var reachable = false;
        final m = make(async)..isReachable = () => reachable;
        bool on(String transport, {String? under}) {
          m.networkChanged({'transport': transport, 'under': ?under});
          return m.friendsSpare;
        }

        expect(on('cell'), isFalse, reason: 'on screen');
        host.background = true;
        expect(on('cell'), isTrue);
        expect(on('vpn', under: 'cell'), isTrue);
        expect(on('wifi'), isFalse);
        expect(on('vpn', under: 'wifi'), isFalse);
        reachable = true;
        expect(on('cell'), isFalse, reason: 'Stay reachable');
        m.stop();
        async.flushTimers();
      });
    });
  });

  group('Find computer and manual connect', () {
    test('connected: the round trip', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        String? out;
        m.findMac().then((s) => out = s);
        async.flushMicrotasks();
        expect(out, 'Connected to Test Mac (${mac.host}) · answered in 0 ms.');
        m.stop();
        async.flushTimers();
      });
    });

    test('sync now: the computer is really asked, and looked for', () {
      fakeAsync((async) {
        String? now(CompanionSyncManager m, [int seconds = 0]) {
          String? out;
          m.syncNow().then((s) => out = s);
          async
            ..flushMicrotasks()
            ..elapse(Duration(seconds: seconds));
          return out;
        }

        final m = make(async);
        expect(now(m), 'No computer linked');
        pair();
        m.start();
        async.flushMicrotasks();
        final before = mac.pings;
        // Twice at once is one.
        m.syncNow();
        expect(now(m), 'Connected to Test Mac');
        expect(mac.pings, before + 1);
        // Gone, and back: it is found again for it.
        mac.up = false;
        expect(now(m, 9), 'Test Mac didn’t answer');
        async.elapse(const Duration(seconds: 40));
        expect(m.isConnected, isFalse);
        expect(now(m, 9), 'Couldn’t reach Test Mac');
        mac.up = true;
        expect(now(m, 9), 'Connected to Test Mac');
        m.stop();
        async.flushMicrotasks();
        expect(now(m), 'Companion sync is off');
        expect(m.enabled, isFalse, reason: 'the switch is the user’s');
        async.flushTimers();
      });
    });

    test('found only by the sweep', () {
      fakeAsync((async) {
        mac.host = '192.168.1.33';
        final m = make(async, sweepFinds: ['192.168.1.33']);
        host.prefs['companion_paired_token'] = 'tok';
        String? out;
        m.findMac().then((s) => out = s);
        async.elapse(const Duration(seconds: 4));
        expect(sweeps, ['192.168.1.20:8945']);
        expect(
          out,
          'Connected to Test Mac (192.168.1.33) by scanning: this network '
          'blocks discovery broadcasts, so the address is saved for next '
          'time.',
        );
        expect(host.prefs['companion_paired_host'], '192.168.1.33');
        m.stop();
        async.flushTimers();
      });
    });

    test('nothing answers', () {
      fakeAsync((async) {
        mac.up = false;
        final m = make(async);
        String? out;
        m.findMac().then((s) => out = s);
        async.elapse(const Duration(seconds: 4));
        expect(
          out,
          startsWith('No computer answered. This phone is 192.168.1.20.'),
        );
        m.stop();
        async.flushTimers();
      });
    });

    test('manual: refused, then a PIN prompt', () {
      fakeAsync((async) {
        final m = make(async);
        String? out;
        m.connectManual('192.168.1.99', 8945).then((s) => out = s);
        async.flushMicrotasks();
        expect(
          out,
          startsWith('192.168.1.99 is reachable, but nothing answers'),
        );
        m.connectManual(mac.host, 8945).then((s) => out = s);
        async.flushMicrotasks();
        expect(
          out,
          'Found Test Mac (${mac.host}). Enter the PIN shown on the computer.',
        );
        m.stop();
        async.flushTimers();
      });
    });
  });

  group('transfers', () {
    test('auto-accepted on connect, acked once on disk', () {
      fakeAsync((async) {
        pair();
        mac.pending = [_t('a'), _t('b', q: 'original')];
        final m = make(async)..start();
        async.flushMicrotasks();
        final items = host.q!.items;
        expect(items.map((i) => i['id']), ['a', 'b']);
        expect(items.first, {
          'source': 'companion',
          'media_type': 'track',
          'id': 'a',
          'companion_transfer_id': 'a',
          'url':
              'http://${mac.host}:8945/api/v1/tracks/stream?path=%2Fa'
              '&quality=aac_vbr_max&token=tok',
          'ui_title': 'Title a',
          'ui_subtitle': 'Artist',
          'title': 'Title a',
          'artist': 'Artist',
          'album': 'Album',
          'dsp_features': null,
          'quality_label': 'AAC VBR',
        });
        expect(items.last['quality_label'], 'FLAC');
        expect(host.snacks, contains('Receiving 2 tracks from Test Mac'));
        // In flight: the next poll doesn't queue them again.
        async.elapse(const Duration(seconds: 15));
        expect(items, hasLength(2));

        m.onTransferFinished('a', ok: true);
        async.flushMicrotasks();
        expect(mac.acked, ['a']);
        m.stop();
        async.flushTimers();
      });
    });

    test('a transfer failing twice falls back to the dialog', () {
      fakeAsync((async) {
        pair();
        mac.pending = [_t('a')];
        final m = make(async)..start();
        async.flushMicrotasks();
        m.onTransferFinished('a', ok: false);
        async.elapse(const Duration(seconds: 15));
        expect(host.q!.items, hasLength(2)); // retried once
        m.onTransferFinished('a', ok: false);
        async.elapse(const Duration(seconds: 15));
        expect(host.q!.items, hasLength(2));
        expect(host.transferPrompts, hasLength(1));
        m.stop();
        async.flushTimers();
      });
    });

    /// The Sync screen's Download on a costly path: the dialog.
    List<Map<String, Object?>> offer(FakeAsync async, CompanionSyncManager m) {
      late List<Map<String, Object?>> ts;
      m.checkPendingTransfers().then((v) => ts = v);
      async.flushMicrotasks();
      m.promptTransfers(ts);
      return ts;
    }

    test('a costly path: they wait, and Download offers them in the dialog '
        '(5.3 C4, C5)', () {
      fakeAsync((async) {
        pair();
        mac.pending = [_t('a', dsp: true), _t('b', q: 'aac_320k')];
        final m = make(async)
          ..debugLinkCost = const LinkCost(relayed: true, metered: false);
        m.start();
        async.flushMicrotasks();
        expect(host.q!.items, isEmpty);
        expect(host.transferPrompts, isEmpty);
        expect(m.heldForHome, 2);
        offer(async, m);
        final p = host.transferPrompts.single;
        expect(p.macName, 'Test Mac');
        expect(p.summary, '2 tracks · AAC 320, AAC VBR · features for 1');
        expect(bridge.calls, contains(equals({'cancel': 'transfers'})));
        host.dismissTransferPrompt(p); // "Later"
        async.elapse(const Duration(seconds: 15));
        expect(host.transferPrompts, hasLength(1)); // not asked again
        offer(async, m);
        host.transferPrompts.last.download();
        expect(host.q!.items.map((i) => i['id']), ['a', 'b']);
        expect(host.snacks.last, 'Queued 2 tracks in Download Dock');
        m.stop();
        async.flushTimers();
      });
    });

    test('the link drops under the dialog: closed, offered again later', () {
      fakeAsync((async) {
        pair();
        mac.pending = [_t('a')];
        final m = make(async)
          ..debugLinkCost = const LinkCost(relayed: false, metered: true);
        m.start();
        async.flushMicrotasks();
        offer(async, m);
        final p = host.transferPrompts.single;
        mac.up = false;
        async.elapse(const Duration(seconds: 30)); // two missed heartbeats
        expect(m.isConnected, isFalse);
        expect(m.transferPromptOpen, isFalse);
        // A Download tapped as it closed queues nothing and says why.
        p.download();
        expect(host.q!.items, isEmpty);
        expect(host.snacks.last, startsWith('Lost the connection to Test Mac'));
        // Back on a free path: they download on their own.
        m.debugLinkCost = null;
        mac.up = true;
        async.elapse(const Duration(seconds: 4)); // the probe reconnects
        expect(m.isConnected, isTrue);
        expect(host.q!.items.map((i) => i['id']), ['a']);
        m.stop();
        async.flushTimers();
      });
    });

    test(
      'pendingFromMac: what waits on the computer, less what is in flight',
      () {
        fakeAsync((async) {
          pair();
          mac.pending = [_t('a'), _t('b')];
          final m = make(async)
            ..debugLinkCost = const LinkCost(relayed: true, metered: false);
          m.start();
          async.flushMicrotasks();
          expect(m.pendingFromMac, 2);
          offer(async, m);
          host.transferPrompts.single.download();
          expect(m.pendingFromMac, 0); // both downloading
          m.onTransferFinished('a', ok: false);
          expect(m.pendingFromMac, 1); // offered again
          m.onTransferFinished('b', ok: true);
          expect(m.pendingFromMac, 1);
          mac.up = false;
          async.elapse(const Duration(seconds: 30));
          expect(m.isConnected, isFalse);
          expect(m.pendingFromMac, 0);
          m.stop();
          async.flushTimers();
        });
      },
    );

    group('away from home (A5)', () {
      const relayed = LinkCost(relayed: true, metered: true);
      const home = LinkCost(relayed: false, metered: false);

      test('Download offers them with what they cost', () {
        fakeAsync((async) {
          pair();
          mac.pending = [_t('a'), _t('b')];
          final m = make(async)..debugLinkCost = relayed;
          m.start();
          async.flushMicrotasks();
          expect(host.q!.items, isEmpty);
          expect(host.transferPrompts, isEmpty);
          offer(async, m);
          final p = host.transferPrompts.single;
          expect(p.cost, 'About 6.0 MB, through a relay, on mobile data.');
          p.download();
          expect(host.q!.items, hasLength(2));
          m.stop();
          async.flushTimers();
        });
      });

      test('held, then fetched once home', () {
        fakeAsync((async) {
          pair();
          mac.pending = [_t('a'), _t('b')];
          final m = make(async)..debugLinkCost = relayed;
          m.start();
          async.flushMicrotasks();
          expect(host.q!.items, isEmpty);
          expect(host.transferPrompts, isEmpty);
          expect(m.heldForHome, 2);
          m.debugLinkCost = home;
          async.elapse(const Duration(seconds: 15));
          expect(host.q!.items.map((i) => i['id']), ['a', 'b']);
          expect(m.heldForHome, 0);
          m.stop();
          async.flushTimers();
        });
      });

      test('a stream follows Stream songs alone: Always streams on mobile '
          'data without the heavy-jobs question (5.3)', () {
        fakeAsync((async) {
          pair();
          final m = make(async)..debugLinkCost = relayed;
          final asked = <String>[];
          m.confirmCost = ({required title, required message, required go}) {
            asked.add(title);
            return Future.value(false);
          };
          final prefs = <String, Object?>{};
          m.streamer = SongStreamer(
            cache: _EmptyCache(),
            copies: (_) async => [
              SongCopy.fromRow({
                'id': 1,
                'song_id': 1,
                'dev': 'mac',
                'device_name': 'Test Mac',
                'path': '/m/a.flac',
                'location': 'Music',
                'kind': 'folder',
                'loc_uid': 'loc-mac',
                'codec': 'flac',
                'size': 2000,
                'duration': 200.0,
              }, here: 'phone'),
            ],
            devices: ({fill = false}) => [
              StreamDevice(
                uid: 'mac',
                name: 'Test Mac',
                connected: true,
                fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
              ),
            ],
            metered: () async => true,
            pref: (k) => prefs[k],
            savePref: (k, v) async => prefs[k] = v,
          );
          final said = <String>[];
          bool? ok;
          // Wi-Fi only (the default) refuses on mobile data, and says how.
          allowGreyStream(
            m,
            'song-1',
            'Isobel',
            say: said.add,
          ).then((v) => ok = v);
          async.flushMicrotasks();
          expect(ok, isFalse);
          expect(said.single, contains('set Stream songs to Always'));
          // Always: it streams, with no second question.
          prefs[StreamMode.pref] = StreamMode.always.wire;
          allowGreyStream(
            m,
            'song-1',
            'Isobel',
            say: said.add,
          ).then((v) => ok = v);
          async.flushMicrotasks();
          expect(ok, isTrue);
          expect(asked, isEmpty);
        });
      });

      test('what you start yourself asks, with the size', () {
        fakeAsync((async) {
          pair();
          final m = make(async)..debugLinkCost = relayed;
          final asked = <String>[];
          m.confirmCost = ({required title, required message, required go}) {
            asked.add('$title | $message | $go');
            return Future.value(false);
          };
          bool? ok;
          m.okToMove('Send 2 tracks?', () => 5 << 20).then((v) => ok = v);
          async.flushMicrotasks();
          expect(ok, isFalse);
          expect(asked.single, startsWith('Send 2 tracks? | About 5.0 MB'));
          m.debugLinkCost = home;
          m.okToMove('Send 2 tracks?', () => 5 << 20).then((v) => ok = v);
          async.flushMicrotasks();
          expect(ok, isTrue);
          expect(asked, hasLength(1));
        });
      });

      test('a job that started at home and came back on a costlier path: '
          'yours asks, an automatic one waits (5.1, 5.3 C5)', () {
        fakeAsync((async) {
          pair();
          final m = make(async)..debugLinkCost = home;
          final asked = <String>[];
          var answer = false;
          m.confirmCost = ({required title, required message, required go}) {
            asked.add('$title | $message');
            return Future.value(answer);
          };
          bool? ok;
          void check(Future<bool> Function() g) {
            ok = null;
            g().then((v) => ok = v);
            async.flushMicrotasks();
          }

          // Ask: a costlier path asks once, and the answer stands.
          final sending = m.pathGuard(automatic: false, what: 'sending');
          final download = m.pathGuard(automatic: true, what: 'this download');
          check(sending);
          expect(ok, isTrue);
          m.debugLinkCost = relayed;
          check(sending);
          expect(ok, isFalse);
          expect(
            asked.single,
            startsWith('Carry on sending? | The link moved'),
          );
          answer = true;
          check(sending);
          expect(ok, isTrue);
          expect(asked, hasLength(2));
          // An automatic job waits for a free path, asking nothing.
          check(download);
          expect(ok, isFalse);
          expect(asked, hasLength(2));
          // A job that started on that path already: nothing to ask.
          final already = m.pathGuard(automatic: true, what: 'x');
          check(already);
          expect(ok, isTrue);
          expect(asked, hasLength(2));
        });
      });
    });

    test('in the background: straight to the queue, no card (5.3 C4)', () {
      fakeAsync((async) {
        pair();
        final m = make(async)..start();
        async.flushMicrotasks();
        host.background = true;
        m.handleAppBackground();
        mac.pending = [_t('a'), _t('b')];
        async.elapse(const Duration(seconds: 15));
        expect(host.q!.items.map((i) => i['id']), ['a', 'b']);
        async.elapse(const Duration(seconds: 120));
        expect(bridge.calls.where((c) => c['alert'] == 'transfers'), isEmpty);
        expect(host.transferPrompts, isEmpty);
        m.stop();
        async.flushTimers();
      });
    });
  });

  group('5.1 N3 wake-ups', () {
    test('woken in the background: reaches the computer, gives the ticket, '
        'ends once quiet', () {
      fakeAsync((async) {
        pair();
        host.background = true;
        final platform = _WakePlatform();
        final wake = FirebaseWake(
          platform,
          pref: host.pref,
          savePref: host.savePref,
          defaultGateway: 'https://wake.example',
          call: (method, url, [body]) async => url.path == '/config'
              ? (200, <String, Object?>{'appId': 'a'})
              : (200, <String, Object?>{'ticket': '1.t'}),
        );
        final m = make(async, usbPort: null)..isReachable = () => wake.woken;
        wake.onWoken = m.woken;
        final session = WakeSession(
          wake,
          m,
          clock: () => DateTime(2026).add(async.elapsed),
        );
        wake.register();
        m.start();
        async.elapse(const Duration(minutes: 3));
        // Asleep in the background: nothing looks.
        expect(m.isConnected, isFalse);
        final pings = mac.pings;
        platform.woken!();
        async.elapse(const Duration(seconds: 10));
        expect(m.isConnected, isTrue);
        expect(mac.pings, greaterThan(pings));
        expect(mac.wakeTickets, [('1.t', 'https://wake.example/')]);
        expect(platform.said.last, contains('Test Mac'));
        expect(platform.finished, 0);
        async.elapse(const Duration(seconds: 40));
        expect(platform.finished, 1);
        expect(
          platform.summaries.single,
          'Test Mac was connected for a moment',
        );
        expect(wake.woken, isFalse);
        session.dispose();
        m.stop();
        async.flushTimers();
      });
    });

    test('the wake card: connected, busy with a send (no card of its own), '
        'Disconnect ends it and opening the app reconnects', () {
      fakeAsync((async) {
        pair();
        host.background = true;
        final platform = _WakePlatform();
        final wake = FirebaseWake(
          platform,
          pref: host.pref,
          savePref: host.savePref,
          defaultGateway: 'https://wake.example',
          call: (method, url, [body]) async => url.path == '/config'
              ? (200, <String, Object?>{'appId': 'a'})
              : (200, <String, Object?>{'ticket': '1.t'}),
        );
        final m = make(async, usbPort: null)..isReachable = () => wake.woken;
        wake.onWoken = m.woken;
        final session = WakeSession(
          wake,
          m,
          clock: () => DateTime(2026).add(async.elapsed),
        );
        wake.register();
        m.start();
        async.elapse(const Duration(minutes: 3));
        platform.woken!();
        async.elapse(const Duration(seconds: 10));
        expect(session.card()['state'], 'connected');
        expect(session.card()['title'], 'Connected to Test Mac');

        final shown = <String>[];
        final bridge = _FoldBridge(shown);
        var cancelled = false;
        final offload = ProgressNotifier(
          'offload',
          'Offloading to Test Mac',
          onCancel: () => cancelled = true,
          bridge: bridge,
        )..update(1, 4, '1 of 4 songs');
        final card = session.card();
        expect(card['state'], 'busy');
        expect(card['job'], 'offload');
        expect(card['title'], 'Offloading to Test Mac');
        expect(shown, isEmpty, reason: 'folded into the wake card');

        platform.disconnect!();
        async.flushMicrotasks();
        expect(cancelled, isTrue);
        expect(platform.finished, 1);
        expect(platform.summaries.single, 'Disconnected from Test Mac');
        expect(m.isAsleep, isTrue);
        expect(m.isConnected, isFalse);
        // The wake is over: a job still running gets its own card back,
        // where it was.
        expect(shown, ['offload 1 of 4 songs']);
        offload.finish('');

        host.background = false;
        m.handleAppResume();
        async.elapse(const Duration(seconds: 10));
        expect(m.isAsleep, isFalse);
        session.dispose();
        m.stop();
        async.flushTimers();
      });
    });

    test('the computer still using the phone holds the wake', () {
      fakeAsync((async) {
        pair();
        host.background = true;
        final platform = _WakePlatform();
        final wake = FirebaseWake(
          platform,
          pref: host.pref,
          savePref: host.savePref,
          defaultGateway: 'https://wake.example',
          call: (method, url, [body]) async => url.path == '/config'
              ? (200, <String, Object?>{'appId': 'a'})
              : (200, <String, Object?>{'ticket': '1.t'}),
        );
        final m = make(async, usbPort: null)..isReachable = () => wake.woken;
        wake.onWoken = m.woken;
        final session = WakeSession(
          wake,
          m,
          clock: () => DateTime(2026).add(async.elapsed),
        );
        wake.register();
        m.start();
        async.elapse(const Duration(minutes: 3));
        platform.woken!();
        async.elapse(const Duration(seconds: 10));
        expect(m.isConnected, isTrue);
        // The computer asks something (a play, a search) now and then.
        for (var i = 0; i < 4; i++) {
          m.touch();
          async.elapse(const Duration(minutes: 2));
        }
        expect(platform.finished, 0);
        expect(platform.kept, greaterThan(20));
        // Then nothing: it ends three minutes and a half after the last
        // request (two of them gone already).
        async.elapse(const Duration(seconds: 50));
        expect(platform.finished, 0);
        async.elapse(const Duration(seconds: 50));
        expect(platform.finished, 1);
        session.dispose();
        m.stop();
        async.flushTimers();
      });
    });

    test('sync turned off: a wake changes nothing', () {
      fakeAsync((async) {
        host.background = true;
        final m = make(async, usbPort: null);
        m.woken();
        async.elapse(const Duration(seconds: 30));
        expect(m.isConnected, isFalse);
        expect(mac.pings, 0);
      });
    });
  });

  group('texts', () {
    test('quality labels', () {
      expect(transferQualityLabel({'quality': 'flac_16'}), 'FLAC 16-bit');
      expect(transferQualityLabel({'quality': 'aac_320k'}), 'AAC 320');
      expect(transferQualityLabel({'quality': 'aac_256k'}), 'AAC 256');
      expect(transferQualityLabel({'quality': 'aac_192k'}), 'AAC 192');
      expect(transferQualityLabel({'quality': 'aac_vbr_max'}), 'AAC VBR');
      expect(
        transferQualityLabel({'quality': 'original', 'extension': 'mp3'}),
        'MP3',
      );
      expect(transferQualityLabel({}), 'ORIGINAL');
      expect(
        transferQualityLabel({'quality': null, 'extension': ''}),
        'ORIGINAL',
      );
    });

    test('connect errors', () {
      expect(
        explainConnectError(TimeoutException('x'), 'h', 1),
        startsWith('No answer from h.'),
      );
      expect(
        explainConnectError(
          const SocketException('x', osError: OSError('', 113)),
          'h',
          1,
        ),
        startsWith('No answer from h.'),
      );
      expect(
        explainConnectError(const CompanionHttpError('HTTP 404'), 'h', 1),
        "Something answered at h:1, but it isn't the Mai-An Companion Server.",
      );
      expect(
        explainConnectError(const FormatException('bad'), 'h', 1),
        'Could not reach h:1 (FormatException: bad).',
      );
    });

    test('is_private as Python', () {
      // ipaddress.ip_address(x).is_private, printed by Python (3.13; the
      // same for these as the APK's 3.12).
      const want = {
        '10.1.2.3': true,
        '172.16.0.1': true,
        '172.32.0.1': false,
        '192.168.1.20': true,
        '100.64.0.1': false,
        '169.254.3.4': true,
        '127.0.0.1': true,
        '8.8.8.8': false,
        '198.18.5.5': true,
        '240.1.1.1': true,
        '192.0.0.9': false,
        'x': false,
      };
      for (final e in want.entries) {
        expect(isPrivateIpv4(e.key), e.value, reason: e.key);
      }
    });
  });
}

/// Records what [SyncPaths.networkChanged] tells the friends runtime.
class _NetFriends extends PhoneFriends {
  _NetFriends()
    : super(
        repository: () => null,
        logins: _NoLogins(),
        pref: (_) => null,
        savePref: (_, _) async {},
        lib: () => null,
      );

  final calls = <bool>[];

  @override
  Future<void> networkChanged({bool online = true}) async => calls.add(online);
}

class _NoLogins implements HouseholdLoginBridge {
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FoldBridge implements NotificationBridge {
  _FoldBridge(this.shown);
  final List<String> shown;

  @override
  Future<void> showProgress({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
    Map<String, Object?> look = const {},
  }) async {
    if (!done) shown.add('$job $content');
  }

  @override
  Future<void> showAlert({
    required String key,
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String icon = '',
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  }) async {}

  @override
  Future<void> cancelAlert(String key) async {}

  @override
  Stream<NotificationAction> get actions => const Stream.empty();
}
