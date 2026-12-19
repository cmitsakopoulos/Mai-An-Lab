import 'dart:io';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:mai_an_lab/core/finite_job.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/metadata/metadata_ai.dart';
import 'package:mai_an_lab/metadata/metadata_service.dart';
import 'package:mai_an_lab/metadata/workbench_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/sources/metadata_objects.dart';
import 'package:mai_an_lab/sync/metadata_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

void main() {
  late Directory tmp;
  late LibraryRepository repo;
  late MetadataService metadataService;
  late WorkbenchController workbench;
  late RemoteMetadataService service;
  late RpcRegistry rpc;
  late List<(String, TrackMetadata, String?)> tagWrites;
  late Map<String, List<int>> blobs;
  late int reloadCalls;
  late List<String> removedCovers;
  late List<List<String>> coversChangedCalls;
  late Set<String> folderCovers;

  Future<Map<String, Object?>> callRpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final sent = <Map<String, Object?>>[];
    rpc.handleCall({
      't': 'call',
      'id': 'm1',
      'm': method,
      'p': params,
    }, sent.add);
    for (var i = 0; i < 200; i++) {
      final results = sent.where((f) => f['t'] == 'result').toList();
      if (results.isNotEmpty) return results.first;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    throw StateError('RPC $method timed out');
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_meta_rpc_');
    repo = await LibraryRepository.open(
      '${tmp.path}/library.db',
      writable: true,
    );
    final trackA = File('${tmp.path}/a.flac')..writeAsBytesSync([0, 1, 2, 3]);
    final trackB = File('${tmp.path}/b.flac')..writeAsBytesSync([0, 1, 2, 3]);
    await repo.insertTracksBatch([
      ScannedTrack(
        title: 'First Light',
        artist: 'Boards of Canada',
        album: 'Geogaddi',
        year: '2002',
        genre: 'Electronic',
        duration: 210,
        path: trackA.path,
        format: 'FLAC',
        addedDate: 1000,
        trackNum: 1,
      ),
      ScannedTrack(
        title: 'Music Is Math',
        artist: 'Boards of Canada',
        album: 'Geogaddi',
        year: '2002',
        genre: 'Electronic',
        duration: 320,
        path: trackB.path,
        format: 'FLAC',
        addedDate: 1000,
        trackNum: 2,
      ),
    ], const {});

    reloadCalls = 0;
    tagWrites = [];
    removedCovers = [];
    coversChangedCalls = [];
    folderCovers = {};
    blobs = {
      'h_cover_1': [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3],
    };

    final prefs = Prefs(tmp.path);
    await prefs.load();

    metadataService = MetadataService(
      repository: () => repo,
      reloadLibrary: () async => reloadCalls++,
      autoEnrichEnabled: () => false,
      preferredProvider: () => 'musicbrainz',
      refreshDebounce: const Duration(milliseconds: 20),
    );
    workbench = WorkbenchController(
      repository: () => repo,
      service: metadataService,
      researcher: (r) => MetadataResearcher(
        repo: r,
        loadConfig: () => const AssistantConfig(),
      ),
      prefs: prefs,
    );
    rpc = RpcRegistry();
    service = RemoteMetadataService(
      repository: () => repo,
      metadata: metadataService,
      workbench: workbench,
      reloadLibrary: () async => reloadCalls++,
      downloadBlob: (handle) async => blobs[handle] ?? const [],
      folderCover: (path) async =>
          folderCovers.contains(path) ? '$path.jpg' : null,
      coversChanged: coversChangedCalls.add,
      coverOptions: ({required album, artist = '', limit = 8}) async {
        if (album == 'Offline') return null;
        return [
          {
            'source': 'musicbrainz',
            'id': 'rg1',
            'title': album,
            'artist': artist,
          },
        ];
      },
      writeTag: (path, meta, [coverPath, removeCover = false]) async {
        if (removeCover) removedCovers.add(path);
        // Verify cover temp file exists while writeTag runs if provided.
        if (coverPath != null) {
          expect(File(coverPath).existsSync(), isTrue);
          expect(File(coverPath).readAsBytesSync(), blobs['h_cover_1']);
        }
        tagWrites.add((path, meta, coverPath));
      },
    )..registerRpc(rpc);
  });

  tearDown(() async {
    rpc.cancelAll();
    service.dispose();
    workbench.dispose();
    metadataService.dispose();
    await repo.close();
    tmp.deleteSync(recursive: true);
  });

  test(
    'local artist Sync and Research stop before provider work when iPhone files are locked',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final kinds = <String>[], outcomes = <bool>[];
      messenger.setMockMethodCallHandler(FiniteJob.channel, (call) async {
        if (call.method == 'begin') {
          kinds.add(call.arguments['kind'] as String);
          return 'Unlock the iPhone to continue.';
        }
        if (call.method == 'end') {
          outcomes.add(call.arguments['success'] as bool);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(FiniteJob.channel, null);
        debugDefaultTargetPlatformOverride = null;
      });
      await workbench.startSync();
      await workbench.startResearch(['Boards of Canada']);
      expect(kinds, ['metadata', 'research']);
      expect(outcomes, [false, false]);
      expect(workbench.syncing || workbench.researching, isFalse);
      expect(workbench.sCur + workbench.rCur, 0);
    },
  );

  test(
    'meta.track_tags reads library metadata and meta.apply writes tags, cover blob, and DB',
    () async {
      final pathA = '${tmp.path}/a.flac';
      final loaded = await callRpc('meta.track_tags', {
        'paths': [pathA],
      });
      expect(loaded['ok'], isTrue);
      final data = loaded['data']! as Map;
      final baseRev = data['rev']! as int;
      final tracks = data['tracks']! as List;
      expect(tracks, hasLength(1));
      expect((tracks.first as Map)['title'], 'First Light');

      final applied = await callRpc('meta.apply', {
        'baseRev': baseRev,
        'edits': [
          {
            'path': pathA,
            'set': {
              'title': 'Ready Lets Go',
              'genre': 'IDM, Ambient',
              'year': '2003',
              'coverBlob': 'h_cover_1',
            },
            'expected': {'title': 'First Light', 'artist': 'Boards of Canada'},
          },
        ],
      });
      expect(applied['ok'], isTrue);
      final res = applied['data']! as Map;
      expect(res['applied'], [pathA]);
      expect(res['conflicts'], isEmpty);
      expect(res['rev'], greaterThan(baseRev));

      // Verify tag writer received updated metadata and cover path (and temp file was cleaned up)
      expect(tagWrites, hasLength(1));
      expect(tagWrites.first.$2.title, 'Ready Lets Go');
      expect(tagWrites.first.$2.album.year, '2003');
      expect(tagWrites.first.$2.album.getGenres(), 'IDM, Ambient');
      expect(tagWrites.first.$3, isNotNull);
      expect(File(tagWrites.first.$3!).existsSync(), isFalse);

      // Verify library.db updated in place
      final after = await repo.trackMetadataByPaths([pathA]);
      expect(after[pathA]!['title'], 'Ready Lets Go');
      expect(after[pathA]!['year'], '2003');
      expect(after[pathA]!['genre'], 'IDM, Ambient');
      expect(reloadCalls, greaterThan(0));
    },
  );

  test(
    'meta.apply reports baseRev and per-track expected conflicts without overwriting',
    () async {
      final pathA = '${tmp.path}/a.flac';
      final pathB = '${tmp.path}/b.flac';

      // Stale baseRev rejected outright with conflict
      final stale = await callRpc('meta.apply', {
        'baseRev': 999,
        'edits': [
          {
            'path': pathA,
            'set': {'title': 'Should Not Apply'},
          },
        ],
      });
      expect(stale['ok'], isFalse);
      expect((stale['err']! as Map)['code'], RpcException.conflict);
      expect(tagWrites, isEmpty);

      // Expected field mismatch skips conflicted track, applies non-conflicted track
      final mixed = await callRpc('meta.apply', {
        'baseRev': service.rev,
        'edits': [
          {
            'path': pathA,
            'set': {'title': 'Overwritten'},
            'expected': {'title': 'Stale Title'},
          },
          {
            'path': pathB,
            'set': {'title': 'Music Is Math (Remaster)'},
            'expected': {'title': 'Music Is Math'},
          },
        ],
      });
      expect(mixed['ok'], isTrue);
      final data = mixed['data']! as Map;
      expect(data['applied'], [pathB]);
      final conflicts = data['conflicts']! as List;
      expect(conflicts, hasLength(1));
      expect((conflicts.first as Map)['path'], pathA);

      final after = await repo.trackMetadataByPaths([pathA, pathB]);
      expect(after[pathA]!['title'], 'First Light'); // untouched!
      expect(after[pathB]!['title'], 'Music Is Math (Remaster)');
    },
  );

  test(
    'meta.workbench and meta.artist_action support artist editing and batch genres',
    () async {
      final wbRes = await callRpc('meta.workbench', {'filter': 'all'});
      expect(wbRes['ok'], isTrue);
      final wb = wbRes['data']! as Map;
      final artists = wb['artists']! as List;
      expect(artists, hasLength(1));
      expect((artists.first as Map)['artist_name'], 'Boards of Canada');

      // Save single artist genres + country
      final saveRes = await callRpc('meta.artist_action', {
        'action': 'save_artist',
        'artist': 'Boards of Canada',
        'genres': ['idm', 'downtempo'],
        'country': 'GB',
      });
      expect(saveRes['ok'], isTrue);

      // Batch add genre
      final batchRes = await callRpc('meta.artist_action', {
        'action': 'save_genres',
        'artists': ['Boards of Canada'],
        'genres': ['ambient'],
        'replace': false,
      });
      expect(batchRes['ok'], isTrue);

      // Verify persisted in workbench reload
      final wbAfter = await callRpc('meta.workbench', {
        'filter': 'all',
        'refresh': true,
      });
      final row = ((wbAfter['data']! as Map)['artists']! as List).first as Map;
      expect(row['country'], 'GB');
      expect(row['genres'], containsAll(['idm', 'downtempo', 'ambient']));

      // Provider switch
      final provRes = await callRpc('meta.artist_action', {
        'action': 'set_provider',
        'provider': 'qobuz',
      });
      expect(provRes['ok'], isTrue);
      expect(workbench.syncProvider, 'qobuz');
    },
  );

  test(
    'meta.apply removes a cover and reports the paths whose cover changed',
    () async {
      final pathA = '${tmp.path}/a.flac';
      final pathB = '${tmp.path}/b.flac';
      folderCovers.add(pathA);
      final loaded = await callRpc('meta.track_tags', {
        'paths': [pathA, pathB],
      });
      final data = loaded['data']! as Map;
      final tracks = (data['tracks']! as List).cast<Map<String, Object?>>();
      expect(tracks.first['folderCover'], isTrue);
      expect(tracks.last['folderCover'], isFalse);

      final applied = await callRpc('meta.apply', {
        'baseRev': data['rev'],
        'edits': [
          {
            'path': pathA,
            'set': {'coverRemove': true},
          },
          {
            'path': pathB,
            'set': {'title': 'Music Is Math (Edit)'},
          },
        ],
      });
      expect(applied['ok'], isTrue);
      final res = applied['data']! as Map;
      expect(res['applied'], unorderedEquals([pathA, pathB]));
      expect(res['covers'], [pathA]);
      expect(removedCovers, [pathA]);
      expect(coversChangedCalls, [
        [pathA],
      ]);
    },
  );

  test('a new cover wins over a remove request in the same edit', () async {
    final pathA = '${tmp.path}/a.flac';
    final loaded = await callRpc('meta.track_tags', {
      'paths': [pathA],
    });
    final applied = await callRpc('meta.apply', {
      'baseRev': (loaded['data']! as Map)['rev'],
      'edits': [
        {
          'path': pathA,
          'set': {'coverBlob': 'h_cover_1', 'coverRemove': true},
        },
      ],
    });
    expect(applied['ok'], isTrue);
    expect(removedCovers, isEmpty);
    expect(tagWrites.single.$3, isNotNull);
    expect((applied['data']! as Map)['covers'], [pathA]);
  });

  test(
    'meta.cover_options lists MusicBrainz choices and reports when it is offline',
    () async {
      final ok = await callRpc('meta.cover_options', {
        'album': 'Geogaddi',
        'artist': 'Boards of Canada',
      });
      expect(ok['ok'], isTrue);
      final options = ((ok['data']! as Map)['options']! as List)
          .cast<Map<String, Object?>>();
      expect(options.single['id'], 'rg1');
      expect(options.single['artist'], 'Boards of Canada');

      final missing = await callRpc('meta.cover_options', {'album': '  '});
      expect((missing['err']! as Map)['code'], RpcException.badArgs);

      final offline = await callRpc('meta.cover_options', {'album': 'Offline'});
      expect((offline['err']! as Map)['code'], RpcException.unavailable);
    },
  );
}
