import 'package:mai_an_lab/downloads/download_destinations.dart';
import 'package:mai_an_core/catalogue.dart' as cat;
import 'package:mai_an_core/download_jobs.dart' as jobs;
import 'package:sqlite3/sqlite3.dart' as sql;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_history.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_platform.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_shares.dart';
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
  late SearchHistoryStore history;
  late ShareLibrary shares;
  var landingRefreshes = 0;
  var vpn = true;
  var fetched = <Uri>[];
  var releaseRefreshes = 0;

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
    history = SearchHistoryStore(tmp.path);
    shares = ShareLibrary(
      folder: () => '/music/share',
      scan: (_) async => const [
        ShareEntry(
          virtualPath: r'@@maian\share\a.flac',
          path: '/music/share/a.flac',
          size: 10,
        ),
      ],
    );
    landingRefreshes = 0;
    releaseRefreshes = 0;
    vpn = true;
    fetched = [];
    RemoteSearchService(
      searcher: searcher,
      downloads: downloads,
      config: config,
      soulseek: soulseek,
      shares: shares,
      history: history,
      landing: ({required bool refresh}) async {
        if (refresh) landingRefreshes++;
        return {
          'newReleases': [
            {'title': 'Tomorrow', 'artist': 'BoC', 'dateLabel': 'Today'},
          ],
          'mostPlayed': const [],
        };
      },
      refreshReleases: () => releaseRefreshes++,
      ownership: (item) async => OwnershipInfo(
        mediaType: '${item['media_type']}',
        isInLibrary: item['ui_title'] == 'Roygbiv',
      ),
      deezerPreview: (id) async =>
          id == '7' ? 'https://cdns-preview.dzcdn.net/7.mp3' : null,
      network: () async =>
          NetworkStatus(known: true, vpn: vpn, internet: true, networkId: 'n1'),
      fetchBytes: (url, {required maxBytes, required allow}) async {
        fetched.add(url);
        if (!allow(url)) return null;
        final image = url.path.endsWith('.jpg') || url.path.contains('front');
        if (url.path.contains('huge')) {
          return FetchedBytes(List.filled(maxBytes, 1), 'image/jpeg');
        }
        return FetchedBytes([1, 2, 3], image ? 'image/jpeg' : 'audio/mpeg');
      },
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

  test(
    'search.online streams items and downloads.enqueue adds to phone queue',
    () async {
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
      expect(((jobs.single as Map)['say']! as Map)['line'], 'Waiting to start');
      final jobId = (jobs.first as Map)['id']! as String;

      final rem = await callRpc('downloads.action', {
        'action': 'remove',
        'id': jobId,
      });
      expect(rem['ok'], isTrue);
      expect(downloads.activeCount, 0);
    },
  );

  test(
    'soulseek enforces VPN gate and streams cancellable peer search events',
    () async {
      // VPN off → phone denies going online
      platform.vpnUp = false;
      final blocked = await callRpc('soulseek.connect');
      expect(blocked['ok'], isFalse);
      expect((blocked['err']! as Map)['code'], RpcException.denied);
      expect(((blocked['err']! as Map)['details']! as Map)['block'], 'noVpn');

      // VPN on → goes online and streams peer search responses
      platform.vpnUp = true;
      final frames = <Map<String, Object?>>[];
      rpc.handleCall({
        't': 'call',
        'id': 'sl1',
        'm': 'soulseek.search',
        'p': {'query': 'Roygbiv'},
      }, frames.add);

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
          {'filename': r'@@music\Boards\01 - Roygbiv.flac', 'size': 18000000},
        ],
      });
      expect(dl['ok'], isTrue);
      expect((dl['data']! as Map)['queued'], 1);
      expect(soulseek.transfers, hasLength(1));
      // The phone's words for the row go with it (M4).
      final st = await callRpc('soulseek.state');
      final row = ((st['data']! as Map)['transfers']! as List).single as Map;
      expect((row['say']! as Map)['line'], "In peer_alice's queue, position 2");

      // Disconnect
      final off = await callRpc('soulseek.disconnect');
      expect(off['ok'], isTrue);
      expect((off['data']! as Map)['phase'], 'offline');
    },
  );

  test(
    'downloads.subscribe pushes live state updates until cancelled',
    () async {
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
    },
  );

  test(
    'Companion retry uses a grouped peer only after an explicit RPC',
    () async {
      final search = callRpc(
        'soulseek.search',
        {'query': 'Roygbiv', 'rows': true},
        null,
        'grouped',
      );
      for (var i = 0; i < 100 && engine.lastSearch == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      engine.lastSearch!.add(
        const SoulseekResponse(
          username: 'peer_bob',
          hasFreeUploadSlot: false,
          uploadSpeed: 250000,
          queueLength: 2,
          files: [
            SoulseekFile(
              filename: r'@@other\Boards\01 - Roygbiv.flac',
              size: 18000000,
              bitDepth: 16,
              sampleRate: 44100,
              lengthSeconds: 151,
            ),
          ],
        ),
      );
      expect((await search)['ok'], isTrue);
      final queued = await callRpc('soulseek.download', {
        'searchId': 'grouped',
        'groupId': 'result-group',
        'username': 'peer_alice',
        'qualityTier': 'mp3',
        'files': [
          {'filename': r'@@music\Boards\01 - Roygbiv.flac', 'size': 18000000},
        ],
      });
      expect(queued['ok'], isTrue);
      final first = soulseek.transfers.single;
      expect(first.username, 'peer_alice');
      first.state = TransferState.failed;
      expect(soulseek.transfers, hasLength(1));

      final retry = await callRpc('soulseek.try_else', {
        'transferId': first.id,
      });
      expect(retry['ok'], isTrue);
      expect(retry['data'], containsPair('from', 'peer_bob'));
      final second = soulseek.transfers.first;
      expect(second.file.filename, r'@@other\Boards\01 - Roygbiv.flac');
      expect(second.requestedTier?.tierKey, 'mp3');
      expect(second.groupId, 'result-group');
      second.state = TransferState.failed;
      expect(
        (await callRpc('soulseek.try_else', {'transferId': second.id}))['ok'],
        isFalse,
      );
      expect(soulseek.transfers, hasLength(2));
    },
  );

  test(
    'delegated RPC returns the uid carried to a second catalogue without local enqueue',
    () async {
      final a = cat.Catalogue(sql.sqlite3.openInMemory());
      final b = cat.Catalogue(sql.sqlite3.openInMemory());
      addTearDown(a.db.close);
      addTearDown(b.db.close);
      final phone = cat.SyncEngine.attach(a, deviceUid: 'phone');
      final host = cat.SyncEngine.attach(b, deviceUid: 'host');
      final remote = RemoteSearchService(
        searcher: searcher,
        downloads: downloads,
        config: config,
        soulseek: soulseek,
        destinations: DownloadDestinations(
          targets: () async => const [
            DownloadDestination(
              uid: 'host',
              name: 'Server',
              kind: 'mac',
              sources: {'qobuz', 'soulseek'},
              reachable: true,
            ),
          ],
          defaults: () async => {'qobuz': 'host'},
          enqueue:
              ({
                required target,
                required source,
                required items,
                required tier,
              }) async => jobs.DownloadJobs(a)
                  .enqueue(
                    targetDevice: target,
                    source: source,
                    items: items,
                    tier: tier,
                  )
                  .uid,
        ),
      );
      expect((await remote.downloadTargets())['defaults'], {'qobuz': 'host'});
      final q = await remote.enqueueDownloads({
        'on': 'host',
        'qualityTier': 'cd',
        'items': [
          {'source': 'qobuz', 'media_type': 'track', 'id': '1'},
        ],
      });
      final s = await remote.soulseekDownload({
        'on': 'host',
        'username': 'peer',
        'qualityTier': 'mp3',
        'files': [
          {'filename': r'Music.flac', 'size': 523},
        ],
      });
      host.apply(phone.pull({}));
      final received = jobs.DownloadJobs(b);
      expect(received.get(q['jobId']! as String)!.source, 'qobuz');
      final peer = received.get(s['jobId']! as String)!;
      expect(peer.tier, 'mp3');
      expect(peer.items.single.filename, r'Music.flac');
      expect(downloads.jobs, isEmpty);
    },
  );

  test(
    'handover waits for logout and prevents a competing phone login',
    () async {
      await soulseek.goOnline();
      await soulseek.handOver(() async {
        expect(soulseek.isConnected, isFalse);
        await expectLater(
          soulseek.goOnline(),
          throwsA(isA<SoulseekBlockedException>()),
        );
      });
      var released = false;
      soulseek.beforeLogin = () async {
        released = true;
      };
      await soulseek.goOnline();
      expect(released, isTrue);
    },
  );

  test('Companion gets the same source roles as the phone', () async {
    Future<Map<Object?, Object?>> colors() async {
      final reply = await callRpc('search.palette');
      return (reply['data']! as Map)['sources']! as Map<Object?, Object?>;
    }

    final palette = CategoryPalette.resolve(
      accent: Tokens.legibleAccent(config.config.accent ?? Tokens.accent),
      style: config.config.libraryTabs.categoryStyle,
    );
    final harmonised = await colors();
    for (final source in ['qobuz', 'deezer', 'soulseek']) {
      expect(
        harmonised[source],
        '#${palette.source(source).toARGB32().toRadixString(16).substring(2)}',
      );
    }
    await config.update({
      'appearance': {'pill_style': 'category'},
    });
    expect(await colors(), {
      'qobuz': '#f3b675',
      'deezer': '#d6a9ef',
      'soulseek': '#9ddabb',
    });
  });

  test(
    'search.rows ranks and filters a Mac search on the phone (R3)',
    () async {
      final res = await callRpc(
        'search.online',
        {
          'query': 'Roygbiv',
          'source': 'qobuz',
          'mediaTypes': ['track'],
        },
        null,
        'q-rows',
      );
      expect((res['data']! as Map)['searchId'], 'q-rows');

      Future<Map<String, Object?>> rows(Map<String, Object?> refine) async {
        final r = await callRpc('search.rows', {
          'searchId': 'q-rows',
          'source': 'qobuz',
          'view': 'track',
          'refine': refine,
        });
        expect(r['ok'], isTrue);
        return (r['data']! as Map).cast<String, Object?>();
      }

      final all = await rows({'sort': 'title'});
      expect(all['total'], 1);
      expect(((all['rows']! as List).single as Map)['ui_title'], 'Roygbiv');
      final hidden = await rows({'hide_owned': true});
      expect(hidden['shown'], 0, reason: 'Roygbiv is owned');
      expect(hidden['total'], 1);
      final text = await rows({'text': 'zzz'});
      expect(text['shown'], 0);

      // The next page joins the same search (5.2 P5).
      final more = await callRpc('search.online', {
        'query': 'Roygbiv',
        'source': 'qobuz',
        'mediaTypes': ['track'],
        'offset': 100,
        'record': false,
        'appendTo': 'q-rows',
      });
      expect((more['data']! as Map)['searchId'], 'q-rows');
      expect(
        (more['data']! as Map)['added'],
        0,
        reason: 'the same track again',
      );

      final gone = await callRpc('search.rows', {'searchId': 'nope'});
      expect(gone['ok'], isFalse);
      expect((gone['err']! as Map)['code'], RpcException.notFound);
    },
  );

  test(
    'soulseek.search with rows: ranked folder rows, no raw answers',
    () async {
      platform.vpnUp = true;
      final frames = <Map<String, Object?>>[];
      final res = await callRpc(
        'soulseek.search',
        {
          'query': 'Roygbiv',
          'rows': true,
          'view': 'folders',
          'refine': {'lossless_only': true},
        },
        frames,
        'sl-rows',
      );
      expect(res['ok'], isTrue, reason: '$res');
      expect((res['data']! as Map)['searchId'], 'sl-rows');
      final events = [
        for (final f in frames)
          if (f['t'] == 'event' && f['sub'] == 'sl-rows')
            (f['data']! as Map).cast<String, Object?>(),
      ];
      expect(events.where((e) => e['kind'] == 'peer'), isEmpty);
      final last = events.lastWhere((e) => e['kind'] == 'rows');
      expect(last['view'], 'folders');
      expect(last['responses'], 1);
      final folder = (last['rows']! as List).single as Map;
      expect(folder['ui_title'], 'Boards');
      final file = (folder['files']! as List).single as Map;
      expect(
        (file['file']! as Map)['filename'],
        r'@@music\Boards\01 - Roygbiv.flac',
      );
      expect(file.containsKey('slsk_file'), isFalse);
      expect(() => jsonEncode(last), returnsNormally);

      // After the search, another view and sort from the same answers.
      final files = await callRpc('search.rows', {
        'searchId': 'sl-rows',
        'source': 'soulseek',
        'view': 'files',
        'refine': {
          'sort': 'quality',
          'formats': ['mp3'],
        },
      });
      final data = files['data']! as Map;
      expect(data['total'], 1);
      expect(data['shown'], 0, reason: 'the only file is FLAC');
    },
  );

  test('search.online records history and marks owned results', () async {
    final res = await callRpc('search.online', {
      'query': 'Roygbiv',
      'source': 'qobuz',
      'mediaTypes': ['track'],
    });
    final item = ((res['data']! as Map)['items']! as List).first as Map;
    expect(item['is_in_library'], isTrue);
    expect(item['owned_badge'], 'IN LIBRARY');

    await Future<void>.delayed(const Duration(milliseconds: 20));
    final h = await callRpc('search.history');
    expect((h['data']! as Map)['recent'], ['Roygbiv']);

    // record:false keeps the history untouched.
    await callRpc('search.online', {
      'query': 'Aquarius',
      'source': 'qobuz',
      'mediaTypes': ['track'],
      'record': false,
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final h2 = await callRpc('search.history');
    expect((h2['data']! as Map)['recent'], ['Roygbiv']);
  });

  test('search.landing, refresh_releases and preview', () async {
    final l = await callRpc('search.landing', {'refresh': true});
    expect(l['ok'], isTrue);
    final data = l['data']! as Map;
    expect(
      (data['newReleases']! as List).single,
      containsPair('title', 'Tomorrow'),
    );
    expect(data['recent'], isEmpty);
    expect(landingRefreshes, 1);

    final r = await callRpc('search.refresh_releases');
    expect(r['ok'], isTrue);
    expect(releaseRefreshes, 1);

    final p = await callRpc('search.preview_audio', {
      'source': 'deezer',
      'id': '7',
    });
    expect((p['data']! as Map)['data'], base64Encode([1, 2, 3]));
    expect((p['data']! as Map)['type'], 'audio/mpeg');
    expect(fetched.single.toString(), 'https://cdns-preview.dzcdn.net/7.mp3');
    final miss = await callRpc('search.preview_audio', {
      'source': 'deezer',
      'id': '8',
    });
    expect((miss['err']! as Map)['code'], RpcException.notFound);
    final bad = await callRpc('search.preview_audio', {
      'source': 'soulseek',
      'id': '8',
    });
    expect((bad['err']! as Map)['code'], RpcException.badArgs);
  });

  test('Qobuz and Deezer answer the Mac only behind the VPN', () async {
    vpn = false;
    Future<String?> code(String m, [Map<String, Object?> p = const {}]) async =>
        ((await callRpc(m, p))['err'] as Map?)?['code'] as String?;
    expect(
      await code('search.online', {'query': 'x', 'source': 'qobuz'}),
      RpcException.denied,
    );
    expect(
      await code('search.album_tracks', {'albumId': '1'}),
      RpcException.denied,
    );
    expect(
      await code('search.artist_albums', {'artistId': '1'}),
      RpcException.denied,
    );
    expect(
      await code('search.preview_audio', {'source': 'deezer', 'id': '7'}),
      RpcException.denied,
    );
    expect(
      await code('downloads.enqueue', {
        'items': [
          {'source': 'qobuz', 'id': '1', 'media_type': 'track'},
        ],
      }),
      RpcException.denied,
    );
    expect(
      await code('downloads.action', {'action': 'retry', 'id': 'j'}),
      RpcException.denied,
    );
    expect(fetched, isEmpty);
    final st = await callRpc('search.vpn');
    expect(st['data'], {'known': true, 'vpnUp': false});

    // New releases are exempt: their covers come without a VPN.
    final c = await callRpc('search.image', {
      'url': 'https://e-cdns-images.dzcdn.net/images/cover/1/250x250.jpg',
    });
    expect((c['data']! as Map)['type'], 'image/jpeg');
    expect(
      await code('search.image', {'url': 'https://evil.example/a.jpg'}),
      RpcException.denied,
    );
    // Qobuz covers are Qobuz requests: VPN only.
    expect(
      await code('search.image', {
        'url': 'https://static.qobuz.com/images/covers/ab/cd/1_600.jpg',
      }),
      RpcException.denied,
    );
    expect(
      await code('search.image', {
        'url': 'http://e-cdns-images.dzcdn.net/a.jpg',
      }),
      RpcException.denied,
    );
    expect((await callRpc('search.landing'))['ok'], isTrue);
  });

  test(
    'search.image fetches Qobuz covers with the VPN and refuses cut-off images',
    () async {
      vpn = true;
      Future<String?> code(
        String m, [
        Map<String, Object?> p = const {},
      ]) async => ((await callRpc(m, p))['err'] as Map?)?['code'] as String?;
      final q = await callRpc('search.image', {
        'url': 'https://static.qobuz.com/images/covers/ab/cd/1_600.jpg',
      });
      expect((q['data']! as Map)['type'], 'image/jpeg');
      expect(
        await code('search.image', {
          'url': 'https://coverartarchive.org/release-group/huge/front-1200',
        }),
        RpcException.unavailable,
      );
    },
  );

  test(
    'paired computer searches only an iPhone route started on the phone',
    () async {
      final phone = SoulseekSession(
        platform: platform,
        config: () => config.config.sources.soulseek,
        engineFor: (_) => null,
        iphoneCompanion: IPhoneCompanionRoute(
          open: () async {},
          close: () async {},
        ),
        initialIPhoneMode: IPhoneSoulseekMode.companion,
      );
      addTearDown(phone.dispose);
      rpc = RpcRegistry();
      RemoteSearchService(
        searcher: searcher,
        downloads: downloads,
        config: config,
        soulseek: phone,
        soulseekSearchTimeout: const Duration(milliseconds: 250),
      ).registerRpc(rpc);
      expect(rpc.can.keys.where((n) => n.startsWith('soulseek.')).toSet(), {
        'soulseek.state',
        'soulseek.search',
        'soulseek.disconnect',
        // 5.2.1 D22: the computer may take over; the phone only logs out.
        'soulseek.release',
      });
      final offline = await callRpc('soulseek.search', {'query': 'test'});
      expect((offline['err'] as Map)['code'], RpcException.denied);
      expect((await callRpc('soulseek.connect'))['ok'], isFalse);
      await phone.startCompanion(engine, publicNetwork: true);
      final state = (await callRpc('soulseek.state'))['data'] as Map;
      expect(state['route'], 'companion');
      expect(state['canSearch'], isTrue);
      expect(state['platform'], 'iphone');
      final frames = <Map<String, Object?>>[];
      await callRpc('soulseek.search', {'query': 'test'}, frames);
      expect(frames.any((f) => f['t'] == 'event'), isTrue);
      await callRpc('soulseek.disconnect');
      expect(phone.isConnected, isFalse);
    },
  );

  test('without network facts the gate stays shut', () async {
    final r = RpcRegistry();
    RemoteSearchService(
      searcher: searcher,
      downloads: downloads,
      config: config,
    ).registerRpc(r);
    expect(r.can.keys.where((name) => name.startsWith('soulseek.')), isEmpty);
    final sent = <Map<String, Object?>>[];
    r.handleCall({
      't': 'call',
      'id': 'c1',
      'm': 'search.online',
      'p': {'query': 'x'},
    }, sent.add);
    for (var i = 0; i < 200 && sent.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect((sent.single['err']! as Map)['code'], RpcException.denied);
  });

  test(
    'soulseek stay online, wishlist, share rescan and upload actions',
    () async {
      // Stay online needs a live session.
      final early = await callRpc('soulseek.stay_online', {'on': true});
      expect((early['err']! as Map)['code'], RpcException.unavailable);

      expect((await callRpc('soulseek.connect'))['ok'], isTrue);
      final on = await callRpc('soulseek.stay_online', {'on': true});
      expect((on['data']! as Map)['stayOnline'], isTrue);
      final off = await callRpc('soulseek.stay_online', {'on': false});
      expect((off['data']! as Map)['stayOnline'], isFalse);

      final add = await callRpc('soulseek.wishlist_add', {'term': 'Geogaddi'});
      expect(add['ok'], isTrue);
      expect(
        ((add['data']! as Map)['terms']! as List).single,
        containsPair('term', 'Geogaddi'),
      );
      final dup = await callRpc('soulseek.wishlist_add', {'term': 'geogaddi'});
      expect((dup['err']! as Map)['code'], RpcException.badArgs);
      final hits = await callRpc('soulseek.wishlist_hits', {
        'term': 'Geogaddi',
      });
      expect((hits['data']! as Map)['responses'], isEmpty);
      final rm = await callRpc('soulseek.wishlist_remove', {
        'term': 'Geogaddi',
      });
      expect((rm['data']! as Map)['terms'], isEmpty);

      final scan = await callRpc('soulseek.share_rescan');
      expect((scan['data']! as Map)['files'], 1);
      expect(((scan['data']! as Map)['soulseek']! as Map)['shareFiles'], 1);

      final unknown = await callRpc('soulseek.transfer_action', {
        'action': 'cancel_upload',
        'id': 99,
      });
      expect((unknown['err']! as Map)['code'], RpcException.notFound);
      final clear = await callRpc('soulseek.transfer_action', {
        'action': 'clear_finished_uploads',
      });
      expect(clear['ok'], isTrue);
    },
  );
}
