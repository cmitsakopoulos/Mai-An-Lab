// Pack 4: phone maintenance started from the Mac (backup, DSP offload,
// database and cache jobs, the raw config.toml editor).
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/maintenance_jobs.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/dsp_offload.dart';
import 'package:mai_an_lab/sync/link_cost.dart';
import 'package:mai_an_lab/sync/maintenance_rpc.dart';
import 'package:mai_an_lab/sync/offload_library.dart';
import 'package:mai_an_lab/sync/remote_confirms.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/state_bundles.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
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
  @override
  Future<Map<String, Object?>?> storedFeatures(String path) async => null;
}

class _Lib implements OffloadLibrary {
  _Lib(this.missing);
  List<String> missing;

  @override
  Future<List<String>?> tracksMissingFeatures() async => List.of(missing);

  @override
  Future<void> storeFeatureRows(List<FeatureRow> rows) async {
    final done = {for (final r in rows) r.path};
    missing = [
      for (final p in missing)
        if (!done.contains(p)) p,
    ];
  }

  @override
  Future<void> rebuildSimilarityGraph() async {}
}

void main() {
  late Directory tmp;
  late FakeMac mac;
  late _Host host;
  late CompanionSyncManager m;
  late _Lib offLib;
  late DspOffload offload;
  late LibraryRepository repo;
  late LibraryController library;
  late ConfigController config;
  late RpcRegistry rpc;

  Future<(Map<String, Object?>, List<Map<String, Object?>>)> call(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final sent = <Map<String, Object?>>[];
    rpc.handleCall({
      't': 'call',
      'id': 'c1',
      'm': method,
      'p': params,
    }, sent.add);
    for (var i = 0; i < 400; i++) {
      final r = sent.where((f) => f['t'] == 'result').toList();
      if (r.isNotEmpty) {
        return (
          r.first,
          [
            for (final f in sent)
              if (f['t'] == 'event') f['data']! as Map<String, Object?>,
          ],
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw StateError('$method timed out');
  }

  Future<Map<String, Object?>> ok(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final (r, _) = await call(method, params);
    expect(r['ok'], isTrue, reason: '$method: ${r['err']}');
    return (r['data'] ?? const <String, Object?>{}) as Map<String, Object?>;
  }

  Future<String> errCode(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final (r, _) = await call(method, params);
    expect(r['ok'], isFalse);
    return '${(r['err']! as Map)['code']}';
  }

  setUp(() async {
    NotificationBridge.instance = RecordingBridge();
    tmp = Directory.systemTemp.createTempSync('maian_maint_rpc_');
    mac = FakeMac()
      ..host = '127.0.0.1'
      ..offloadDelay = Duration.zero;
    host = _Host()
      ..prefs['companion_sync_enabled'] = true
      ..prefs['companion_paired_token'] = 'tok';
    m = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      usbPort: mac.port,
    );
    offLib = _Lib(['/m/1.flac', '/m/2.flac']);
    offload = m.offload = DspOffload(
      manager: m,
      library: offLib,
      linkUp: () => true,
    );
    await m.start();
    for (var i = 0; i < 100 && !m.isConnected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(m.isConnected, isTrue);

    final dbPath = '${tmp.path}/library.db';
    repo = await LibraryRepository.open(dbPath, writable: true);
    await repo.insertTracksBatch([
      ScannedTrack(
        title: 'Roygbiv',
        artist: 'Boards of Canada',
        album: 'MHTRTC',
        duration: 151,
        path: '${tmp.path}/a.flac',
        format: 'FLAC',
        bitrate: 900,
        addedDate: 1000,
      ),
    ], const {});
    library = LibraryController(
      () async => repo,
      libraryFolder: () async => tmp.path,
    );
    await library.load();
    config = await ConfigController.load(
      ConfigStore(
        tmp.path,
        template: () async => '[general]\nstartup_page = "Library"\n',
      ),
    );
    rpc = RpcRegistry();
    RemoteMaintenanceService(
      sync: m,
      library: library,
      config: config,
      bundles: StateBundles(
        dataDir: tmp.path,
        dbPath: dbPath,
        library: library,
        config: config,
        bundleDir: () => '${tmp.path}/bundles',
      ),
      jobs: MaintenanceJobs(
        dataDir: tmp.path,
        library: library,
        player: ValueNotifier<PlayerController?>(null),
        tempDir: () async => tmp.path,
      ),
    ).registerRpc(rpc);
  });

  test('iPhone keeps the raw account configuration out of paired Settings', () {
    final restricted = RpcRegistry();
    RemoteMaintenanceService(
      sync: m,
      library: library,
      config: config,
      allowRawConfig: false,
    ).registerRpc(restricted);
    expect(restricted.can, isNot(contains('config.raw_read')));
    expect(restricted.can, isNot(contains('config.raw_save')));
    expect(restricted.can, contains('phone.maintenance_state'));
  });

  tearDown(() async {
    rpc.cancelAll();
    await m.stop();
    m.dispose();
    library.dispose();
    tmp.deleteSync(recursive: true);
  });

  test(
    'state, auto toggle, and starting the offload from the computer',
    () async {
      final s = await ok('phone.maintenance_state');
      final o = s['offload']! as Map;
      expect(o['available'], isTrue);
      expect(o['running'], isFalse);
      expect(o['autoEnabled'], isFalse);
      expect(o['missing'], 2);
      expect((s['backup']! as Map)['available'], isTrue);
      expect((s['database']! as Map)['writable'], isTrue);

      expect(await errCode('phone.offload_auto', {'on': 'yes'}), 'bad_args');
      expect(
        (await ok('phone.offload_auto', {'on': true}))['autoEnabled'],
        true,
      );
      expect(host.prefs[DspOffload.autoPref], isTrue);
      // setAuto looks at once; not charging, so nothing ran.
      await ok('phone.offload_auto', {'on': false});

      expect((await ok('phone.offload_cancel'))['cancelled'], isFalse);

      final started = await ok('phone.offload_start');
      expect(started['started'], isTrue);
      expect(started['total'], 2);
      for (var i = 0; i < 100 && offload.running; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(mac.offloaded, ['/m/1.flac', '/m/2.flac']);

      final again = await ok('phone.offload_start');
      expect(again['started'], isFalse);
      expect(again['message'], 'All tracks already analysed!');
    },
  );

  test('away on a relay: the cost question goes to the computer', () async {
    m.debugLinkCost = const LinkCost(relayed: true, metered: false);
    final ask = await ok('phone.offload_start');
    expect(ask['started'], isFalse);
    expect(ask['needsConfirm'], isTrue);
    expect(ask['title'], 'Analyse 2 tracks on the computer?');
    expect(ask['message'], isA<String>());
    expect(mac.offloaded, isEmpty);

    final go = await ok('phone.offload_start', {'confirmed': true});
    expect(go['started'], isTrue);
    for (var i = 0; i < 100 && offload.running; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(mac.offloaded, hasLength(2));
  });

  test('backup goes to the computer with its stages streamed', () async {
    final (r, events) = await call('phone.backup_to_mac');
    expect(r['ok'], isTrue, reason: '${r['err']}');
    expect(mac.uploads, hasLength(1));
    expect((r['data']! as Map)['saved'], endsWith('.zip'));
    expect(events.map((e) => e['stage']), [
      'Creating snapshot bundle...',
      'Transmitting bundle to the computer...',
    ]);
    // Sent, then deleted here.
    expect(File(mac.uploads.single).existsSync(), isFalse);

    mac.uploadError = StateError('disk full');
    expect(await errCode('phone.backup_to_mac'), 'internal');
  });

  test(
    'database and cache jobs, with the phone confirmations shared',
    () async {
      for (final k in MaintenanceJobs.databaseKinds) {
        expect(kRemoteConfirms['maintenance.$k'], isNotNull);
      }
      expect(await errCode('maintenance.run', {'kind': 'rm -rf'}), 'bad_args');

      final previews = Directory('${tmp.path}/previews')..createSync();
      File('${previews.path}/x.mp3').writeAsBytesSync([1]);
      final p = await ok('maintenance.run', {'kind': 'preview_cache'});
      expect(p['message'], 'Preview cache cleared.');
      expect(previews.existsSync(), isFalse);

      final temp = Directory('${tmp.path}/temp')..createSync();
      File('${temp.path}/.nomedia').writeAsStringSync('');
      File('${temp.path}/art.jpg').writeAsBytesSync([1]);
      await ok('maintenance.run', {'kind': 'artwork_cache'});
      expect(File('${temp.path}/art.jpg').existsSync(), isFalse);
      expect(File('${temp.path}/.nomedia').existsSync(), isTrue);

      final d = await ok('maintenance.run', {'kind': 'dsp_features'});
      expect(d['message'], 'Acoustic DSP features cleared successfully.');
      expect(library.total, 1);

      final i = await ok('maintenance.run', {'kind': 'library_index'});
      expect(i['message'], 'Library index cleared successfully.');
      expect(i['totalTracks'], 0);
    },
  );

  test(
    'raw config.toml: read, save as typed, warn when it does not parse',
    () async {
      final r = await ok('config.raw_read');
      expect(r['text'], contains('startup_page'));

      final good = await ok('config.raw_save', {
        'text': '[general]\nstartup_page = "Search"\n',
      });
      expect(good['saved'], isTrue);
      expect(good.containsKey('warning'), isFalse);
      expect(config.config.startupPage, 'Search');

      final bad = await ok('config.raw_save', {'text': '[general\nbroken'});
      expect(bad['saved'], isTrue);
      expect(bad['warning'], contains('not valid TOML'));
      expect(await config.readText(), '[general\nbroken');
      // The phone keeps what it had.
      expect(config.config.startupPage, 'Search');

      expect(await errCode('config.raw_save', {}), 'bad_args');
    },
  );
}
