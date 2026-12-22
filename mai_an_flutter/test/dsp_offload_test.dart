// Companion v3 step 2: the DSP offload starts on its own while the phone
// charges and the live link is up, and doesn't hammer the Mac with tracks
// it can't analyse.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/dsp_offload.dart';
import 'package:mai_an_lab/sync/offload_library.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  final snacks = <String>[];
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) =>
      snacks.add(text);
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) {}
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) {}
  @override
  TransferQueue? get queue => null;
}

class _Lib implements OffloadLibrary {
  _Lib(this.missing);
  List<String> missing;
  int asked = 0, rebuilds = 0;

  @override
  Future<List<String>?> tracksMissingFeatures() async {
    asked++;
    return List.of(missing);
  }

  @override
  Future<void> storeFeatureRows(List<FeatureRow> rows) async {
    final done = {for (final r in rows) r.path};
    missing = [
      for (final p in missing)
        if (!done.contains(p)) p,
    ];
  }

  @override
  Future<void> rebuildSimilarityGraph() async => rebuilds++;
}

void main() {
  late FakeMac mac;
  late _Host host;
  late CompanionSyncManager m;
  late _Lib lib;
  late DspOffload o;
  var charging = true, live = true;
  var now = Duration.zero;

  setUp(() async {
    NotificationBridge.instance = RecordingBridge();
    mac = FakeMac()
      ..host = '127.0.0.1'
      ..offloadDelay = Duration.zero;
    host = _Host()
      ..prefs['companion_sync_enabled'] = true
      ..prefs['companion_paired_token'] = 'tok';
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      usbPort: mac.port,
    );
    charging = true;
    live = true;
    now = Duration.zero;
    lib = _Lib(['/m/1.flac', '/m/2.flac', '/m/3.flac']);
    o = m.offload = DspOffload(
      manager: m,
      library: lib,
      charging: () async => charging,
      clock: () => now,
      linkUp: () => live,
      backoff: const [Duration.zero, Duration.zero, Duration.zero],
    );
    await m.start();
    for (var i = 0; i < 100 && !m.isConnected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(m.isConnected, isTrue);
  });

  tearDown(() async {
    await m.stop();
    m.dispose();
  });

  test('off by default: never on its own', () async {
    expect(o.autoEnabled, isFalse);
    expect(await o.maybeAuto(force: true), isFalse);
    expect(mac.offloaded, isEmpty);
  });

  test('on, charging, live: analyses, rebuilds, says so', () async {
    await o.setAuto(true);
    await pumpEventQueue();
    // setAuto looked at once.
    expect(mac.offloaded, ['/m/1.flac', '/m/2.flac', '/m/3.flac']);
    expect(lib.missing, isEmpty);
    expect(lib.rebuilds, 1);
    expect(host.snacks.last, '3 songs analysed on Test Mac.');
    expect(host.prefs[DspOffload.autoPref], isTrue);
  });

  test('not charging, or no live link: waits', () async {
    host.prefs[DspOffload.autoPref] = true;
    charging = false;
    expect(await o.maybeAuto(force: true), isFalse);
    charging = true;
    live = false;
    expect(await o.maybeAuto(force: true), isFalse);
    expect(mac.offloaded, isEmpty);
    live = true;
    expect(await o.maybeAuto(force: true), isTrue);
    expect(mac.offloaded, hasLength(3));
  });

  test('looks at most every two minutes unless forced', () async {
    host.prefs[DspOffload.autoPref] = true;
    charging = false;
    expect(await o.maybeAuto(), isFalse);
    charging = true;
    now += const Duration(minutes: 1);
    expect(await o.maybeAuto(), isFalse, reason: 'too soon');
    expect(mac.offloaded, isEmpty);
    now += const Duration(minutes: 1);
    expect(await o.maybeAuto(), isTrue);
  });

  test('a track the Mac fails is not sent again on its own', () async {
    host.prefs[DspOffload.autoPref] = true;
    mac.offloadFails.add('/m/2.flac');
    expect(await o.maybeAuto(force: true), isTrue);
    expect(lib.missing, ['/m/2.flac']);
    expect(host.snacks.last, '2 songs analysed on Test Mac · 1 failed.');
    mac.offloaded.clear();
    lib.missing.add('/m/4.flac'); // a new track arrives
    expect(await o.maybeAuto(force: true), isTrue);
    expect(mac.offloaded, ['/m/4.flac']);
    // By hand, it is tried again.
    final r = await o.run();
    expect(r.end, OffloadEnd.done);
    expect(r.failed, 1);
  });

  test('5.1 N2: a dropped link carries on in the same run', () async {
    host.prefs[DspOffload.autoPref] = true;
    // A network error at the second track; the computer still answers.
    mac
      ..offloadError = const SocketException('Lost connection to Mac')
      ..offloadErrorAt = 1;
    expect(await o.maybeAuto(force: true), isTrue);
    expect(lib.missing, isEmpty);
    expect(host.snacks.where((s) => s.contains('lost connection')), isEmpty);
    expect(lib.rebuilds, 1);
  });

  test('5.1 N2: failing again and again with nothing stored: stops, keeps '
      'what was done', () async {
    host.prefs[DspOffload.autoPref] = true;
    mac
      ..offloadError = const SocketException('Lost connection to Mac')
      ..offloadErrorAt = 0;
    expect(await o.maybeAuto(force: true), isTrue);
    expect(lib.missing, hasLength(3));
    expect(host.snacks.last, contains('lost the connection'));
    mac.offloadError = null;
    expect(await o.maybeAuto(force: true), isTrue);
    expect(lib.missing, isEmpty);
  });

  test('analysis off on the Mac: quiet for an hour', () async {
    host.prefs[DspOffload.autoPref] = true;
    mac
      ..offloadError = const CompanionHttpError('off', status: 503)
      ..offloadErrorAt = 0;
    expect(await o.maybeAuto(force: true), isTrue);
    mac.offloadError = null;
    expect(await o.maybeAuto(force: true), isFalse);
    now += const Duration(minutes: 61);
    expect(await o.maybeAuto(force: true), isTrue);
    expect(lib.missing, isEmpty);
  });

  test('low power on the computer: nothing is sent until it is off', () async {
    host.prefs[DspOffload.autoPref] = true;
    m.discoveredServer = {...?m.discoveredServer, 'low_power': true};
    expect(await o.maybeAuto(force: true), isFalse);
    m.discoveredServer = {...?m.discoveredServer, 'low_power': false};
    expect(await o.maybeAuto(force: true), isTrue);
    expect(lib.missing, isEmpty);
  });

  test('a card listening gets the outcome instead of a snackbar', () async {
    host.prefs[DspOffload.autoPref] = true;
    final ends = <OffloadEnd>[];
    final sub = o.finished.listen((r) => ends.add(r.end));
    await o.maybeAuto(force: true);
    expect(ends, [OffloadEnd.done]);
    expect(host.snacks, isNot(contains(startsWith('Offload'))));
    await sub.cancel();
  });
}
