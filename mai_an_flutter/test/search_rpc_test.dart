import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_platform.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/downloadable.dart';
import 'package:mai_an_lab/sources/source_client.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/search_rpc.dart';

class _FakeSourceClient implements SourceClient {
  @override
  String get source => 'qobuz';

  @override
  int get maxQuality => 4;

  @override
  bool get loggedIn => true;

  @override
  bool get isClosed => false;

  @override
  Future<void> login() async {}

  @override
  Future<void> close() async {}

  @override
  Future<List<Map<String, Object?>>> search(
    String mediaType,
    String query, {
    int limit = 500,
    int offset = 0,
    ProgressStageCallback? progressCallback,
  }) async {
    progressCallback?.call('Searching', 'Qobuz');
    if (mediaType != 'track') return const [];
    return [
      {
        'tracks': {
          'items': [
            {
              'id': 42,
              'title': 'Roygbiv',
              'duration': 151,
              'performer': {'name': 'Boards of Canada'},
              'album': {
                'id': 'alb1',
                'title': 'Music Has the Right to Children',
                'artist': {'name': 'Boards of Canada'},
              },
            },
          ],
        },
      },
    ];
  }

  @override
  Future<Map<String, Object?>> getMetadata(
    String itemId,
    String mediaType, {
    int limit = 500,
    int offset = 0,
  }) async => {
    'id': itemId,
    'title': 'Music Has the Right to Children',
    'tracks': {
      'items': [
        {
          'id': 42,
          'title': 'Roygbiv',
          'duration': 151,
          'performer': {'name': 'Boards of Canada'},
        },
      ],
    },
  };

  @override
  Future<Downloadable> getDownloadable(String itemId, int quality) =>
      throw UnimplementedError();

  @override
  Future<List<int>?> fetchBytes(String url) async => null;
}

class _FakeDownloadHost implements DownloadHost {
  @override
  void snack(String text) {}
  @override
  Future<String> downloadDir() async => '/tmp';
  @override
  Future<List<String>> download(
    DownloadJob job,
    String dir, {
    required DownloadProgress progress,
    required bool Function() isCancelled,
  }) async => const [];
  @override
  Future<void> Function(String path, Map<String, Object?> dsp)?
  get persistFeatures => null;
  @override
  void downloadSucceeded() {}
  @override
  void quietScan() {}
  @override
  void transferFinished(String transferId, {required bool ok}) {}
}

class _FakeSlskPlatform implements SoulseekPlatform {
  bool vpnUp = true;
  final _net = StreamController<NetworkStatus>.broadcast();
  final _acts = StreamController<String>.broadcast();

  @override
  Future<NetworkStatus> networkStatus() async => NetworkStatus(
    known: true,
    vpn: vpnUp,
    internet: vpnUp,
    validated: vpnUp,
    networkId: vpnUp ? 'vpn-1' : '',
  );

  @override
  Stream<NetworkStatus> get networkChanges => _net.stream;

  @override
  Future<void> watchNetwork(bool on) async {}

  @override
  Future<NotificationHealth> notificationHealth() async =>
      const NotificationHealth(
        enabled: true,
        statusChannelOk: true,
        alertsChannelOk: true,
      );

  @override
  Future<void> openNotificationSettings() async {}

  @override
  Future<EngineIdentity> engineIdentity() async =>
      const EngineIdentity(installed: true, trusted: true);

  @override
  Future<void> showStatus({
    required String title,
    required String content,
    bool goOfflineAction = true,
  }) async {}

  @override
  Future<void> clearStatus() async {}

  @override
  Future<void> alert({required String title, required String content}) async {}

  @override
  Stream<String> get actions => _acts.stream;

  Future<void> dispose() async {
    await _net.close();
    await _acts.close();
  }
}

class _FakeSlskEngine implements SoulseekEngine {
  final _ended = StreamController<EngineEnd>.broadcast();
  final _events = StreamController<EngineEvent>.broadcast();
  StreamController<SoulseekResponse>? lastSearch;

  @override
  Stream<EngineEnd> get ended => _ended.stream;

  @override
  Stream<EngineEvent> get events => _events.stream;

  @override
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  }) async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> setDraining(bool on) async {}

  @override
  Stream<SoulseekResponse> search(String query) {
    final c = lastSearch = StreamController<SoulseekResponse>();
    Future<void>.delayed(const Duration(milliseconds: 10), () {
      if (!c.isClosed) {
        c.add(
          const SoulseekResponse(
            username: 'peer_alice',
            hasFreeUploadSlot: true,
            uploadSpeed: 500000,
            queueLength: 0,
            files: [
              SoulseekFile(
                filename: r'@@music\Boards\01 - Roygbiv.flac',
                size: 18000000,
                bitDepth: 16,
                sampleRate: 44100,
                lengthSeconds: 151,
              ),
            ],
          ),
        );
      }
    });
    return c.stream;
  }

  @override
  Stream<TransferUpdate> download(String username, SoulseekFile file) =>
      Stream.value(
        const TransferUpdate(TransferState.queuedRemotely, queuePosition: 2),
      );

  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => const {};

  Future<void> dispose() async {
    await lastSearch?.close();
    await _ended.close();
    await _events.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late ConfigController config;
  late StreamripSearcher searcher;
  late DownloadQueue downloads;
  late _FakeSlskPlatform platform;
  late _FakeSlskEngine engine;
  late SoulseekSession soulseek;
  late RpcRegistry rpc;

  Future<Map<String, Object?>> callRpc(
    String method, [
    Map<String, Object?> params = const {},
    List<Map<String, Object?>>? frames,
    String id = 's1',
  ]) async {
    final sent = frames ?? <Map<String, Object?>>[];
    final start = sent.length;
    rpc.handleCall({'t': 'call', 'id': id, 'm': method, 'p': params}, sent.add);
    for (var i = 0; i < 200; i++) {
      final results = sent
          .skip(start)
          .where((f) => f['t'] == 'result' && f['id'] == id)
          .toList();
      if (results.isNotEmpty) return results.first;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    throw StateError('RPC $method timed out');
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_search_rpc_');
    final cfgFile = File(AppConfig.pathFor(tmp.path))
      ..parent.createSync(recursive: true);
    cfgFile.writeAsStringSync('''
[general]
default_quality = "cd"

[qobuz]
email_or_userid = "user"
password_or_token = "tok"
app_id = "123"

[soulseek]
enabled = true
username = "tester"
password = "secret"
listen_port = 50300
''');
    config = await ConfigController.load(ConfigStore(tmp.path));
    searcher = StreamripSearcher(
      readConfig: () async => config.config.sources,
      clientFactory: (_, _) => _FakeSourceClient(),
    );
    downloads = DownloadQueue(_FakeDownloadHost())..holdWorker = true;
    platform = _FakeSlskPlatform();
    engine = _FakeSlskEngine();
    soulseek = SoulseekSession(
      platform: platform,
      config: () => config.config.sources.soulseek,
      engineFor: (_) => engine,
      reconnectFloor: Duration.zero,
    );
    rpc = RpcRegistry();
    RemoteSearchService(
      searcher: searcher,
      downloads: downloads,
      config: config,
      soulseek: soulseek,
      soulseekSearchTimeout: const Duration(milliseconds: 250),
    ).registerRpc(rpc);
  });

  tearDown(() async {
    rpc.cancelAll();
    await soulseek.goOffline(OfflineReason.user);
    soulseek.dispose();
    await engine.dispose();
    await platform.dispose();
    await searcher.closeAll();
    tmp.deleteSync(recursive: true);
  });

  test('search.online streams items and downloads.enqueue adds to phone queue', () async {
    final frames = <Map<String, Object?>>[];
    final res = await callRpc(
      'search.online',
      {
        'query': 'Roygbiv',
        'source': 'qobuz',
        'mediaTypes': ['track'],
      },
      frames,
      'q1',
    );
    expect(res['ok'], isTrue);
    final items = (res['data']! as Map)['items']! as List;
    expect(items, hasLength(1));
    expect((items.first as Map)['ui_title'], 'Roygbiv');

    // Enqueue returned item into phone DownloadQueue
    final enq = await callRpc('downloads.enqueue', {
      'items': items,
      'qualityTier': 'hires',
    });
    expect(enq['ok'], isTrue);
    expect((enq['data']! as Map)['queued'], 1);
    expect(downloads.activeCount, 1);

    // Check downloads.state and remove
    final st = await callRpc('downloads.state');
    final jobs = (st['data']! as Map)['jobs']! as List;
    expect(jobs, hasLength(1));
    final jobId = (jobs.first as Map)['id']! as String;

    final rem = await callRpc('downloads.action', {
      'action': 'remove',
      'id': jobId,
    });
    expect(rem['ok'], isTrue);
    expect(downloads.activeCount, 0);
  });

  test('soulseek enforces VPN gate and streams cancellable peer search events', () async {
    // VPN off → phone denies going online
    platform.vpnUp = false;
    final blocked = await callRpc('soulseek.connect');
    expect(blocked['ok'], isFalse);
    expect((blocked['err']! as Map)['code'], RpcException.denied);
    expect(((blocked['err']! as Map)['details']! as Map)['block'], 'noVpn');

    // VPN on → goes online and streams peer search responses
    platform.vpnUp = true;
    final frames = <Map<String, Object?>>[];
    rpc.handleCall(
      {'t': 'call', 'id': 'sl1', 'm': 'soulseek.search', 'p': {'query': 'Roygbiv'}},
      frames.add,
    );

    // Wait for first peer event to arrive
    for (var i = 0; i < 100; i++) {
      if (frames.any((f) => f['t'] == 'event' && f['sub'] == 'sl1')) break;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final peerEvents = frames
        .where((f) => f['t'] == 'event' && f['sub'] == 'sl1')
        .toList();
    expect(peerEvents, isNotEmpty);
    final peer = (peerEvents.first['data']! as Map)['response']! as Map;
    expect(peer['username'], 'peer_alice');

    // Cancel active search cleanly
    rpc.handleCancel({'t': 'cancel', 'id': 'sl1'}, frames.add);
    expect(
      frames.any(
        (f) =>
            f['t'] == 'result' &&
            f['id'] == 'sl1' &&
            f['ok'] == false &&
            (f['err']! as Map)['code'] == RpcException.cancelled,
      ),
      isTrue,
    );

    // Queue a Soulseek download
    final dl = await callRpc('soulseek.download', {
      'username': 'peer_alice',
      'files': [
        {
          'filename': r'@@music\Boards\01 - Roygbiv.flac',
          'size': 18000000,
        },
      ],
    });
    expect(dl['ok'], isTrue);
    expect((dl['data']! as Map)['queued'], 1);
    expect(soulseek.transfers, hasLength(1));

    // Disconnect
    final off = await callRpc('soulseek.disconnect');
    expect(off['ok'], isTrue);
    expect((off['data']! as Map)['phase'], 'offline');
  });

  test('downloads.subscribe pushes live state updates until cancelled', () async {
    final frames = <Map<String, Object?>>[];
    final subRes = await callRpc('downloads.subscribe', {}, frames, 'sub1');
    expect(subRes['ok'], isTrue);
    final subId = (subRes['data']! as Map)['sub']! as String;

    // Enqueue triggers an event push
    downloads.enqueue({
      'source': 'qobuz',
      'media_type': 'track',
      'id': '99',
      'ui_title': 'Aquarius',
    });
    await Future<void>.delayed(const Duration(milliseconds: 180));
    final evs = frames
        .where((f) => f['t'] == 'event' && f['sub'] == subId)
        .toList();
    expect(evs, isNotEmpty);
    final lastJobs = (evs.last['data']! as Map)['jobs']! as List;
    expect(lastJobs, hasLength(1));

    rpc.handleCancel({'t': 'cancel', 'id': subId}, frames.add);
    expect(rpc.subscriptionCount, 0);
  });
}
