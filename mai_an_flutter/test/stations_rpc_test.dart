import 'dart:typed_data';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/stations/station.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/stations_rpc.dart';

Uint8List _vec(List<double> values) {
  final out = Float32List.fromList(values);
  return out.buffer.asUint8List();
}

StationSource _buildTestSource() {
  final rows = [
    StationRow(
      path: '/music/boc/roygbiv.flac',
      coords: _vec([0.9, 0.2, 0.1, 0.0]),
      bpm: 84,
      energy: 0.45,
      title: 'Roygbiv',
      artist: 'Boards of Canada',
      album: 'MHTRTC',
    ),
    StationRow(
      path: '/music/boc/aquarius.flac',
      coords: _vec([0.85, 0.25, 0.12, 0.05]),
      bpm: 88,
      energy: 0.5,
      title: 'Aquarius',
      artist: 'Boards of Canada',
      album: 'MHTRTC',
    ),
    StationRow(
      path: '/music/aphex/xtal.flac',
      coords: _vec([0.82, 0.35, 0.15, 0.02]),
      bpm: 115,
      energy: 0.55,
      title: 'Xtal',
      artist: 'Aphex Twin',
      album: 'SAW 85-92',
    ),
    StationRow(
      path: '/music/tycho/awake.flac',
      coords: _vec([0.75, 0.45, 0.2, 0.1]),
      bpm: 110,
      energy: 0.52,
      title: 'Awake',
      artist: 'Tycho',
      album: 'Awake',
    ),
    StationRow(
      path: '/music/autechre/bike.flac',
      coords: _vec([0.78, 0.15, 0.4, 0.05]),
      bpm: 118,
      energy: 0.62,
      title: 'Bike',
      artist: 'Autechre',
      album: 'Incunabula',
    ),
    StationRow(
      path: '/music/metal/master.flac',
      coords: _vec([-0.8, -0.7, 0.1, 0.5]),
      bpm: 210,
      energy: 0.95,
      title: 'Master',
      artist: 'Metal Band',
      album: 'Loud',
    ),
  ];
  final enrichment = {
    '/music/boc/roygbiv.flac': const ArtistMeta(
      artist: 'Boards of Canada',
      country: 'GB',
      genres: ['idm', 'downtempo', 'ambient'],
    ),
    '/music/boc/aquarius.flac': const ArtistMeta(
      artist: 'Boards of Canada',
      country: 'GB',
      genres: ['idm', 'downtempo', 'ambient'],
    ),
    '/music/aphex/xtal.flac': const ArtistMeta(
      artist: 'Aphex Twin',
      country: 'GB',
      genres: ['idm', 'ambient'],
    ),
    '/music/tycho/awake.flac': const ArtistMeta(
      artist: 'Tycho',
      country: 'US',
      genres: ['downtempo', 'ambient'],
    ),
    '/music/autechre/bike.flac': const ArtistMeta(
      artist: 'Autechre',
      country: 'GB',
      genres: ['idm', 'electronic'],
    ),
    '/music/metal/master.flac': const ArtistMeta(
      artist: 'Metal Band',
      country: 'US',
      genres: ['thrashmetal'],
    ),
  };
  return StationSource.build(StationData(rows: rows, enrichment: enrichment));
}

void main() {
  late StationSource source;
  late RpcRegistry rpc;

  Future<Map<String, Object?>> callRpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final sent = <Map<String, Object?>>[];
    rpc.handleCall({
      't': 'call',
      'id': 'w1',
      'm': method,
      'p': params,
    }, sent.add);
    for (var i = 0; i < 100 && sent.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return sent.single;
  }

  setUp(() {
    source = _buildTestSource();
    rpc = RpcRegistry();
    RemoteStationsService(stations: () async => source).registerRpc(rpc);
  });

  test('takeExplained produces the exact same track sequence as take', () {
    const seed = '/music/boc/roygbiv.flac';
    final plain = source.walk(seed, length: 5, maxPerArtist: 2);
    final explained = source.open(seed, maxPerArtist: 2).takeExplained(5);
    expect([for (final s in explained) source.paths[s.trackIndex]], plain);
    expect(explained, isNotEmpty);
    for (final s in explained) {
      expect(s.why, isNotEmpty);
      expect(s.candidates, isNotEmpty);
      expect(
        s.candidates.any((c) => c.chosen && c.trackIndex == s.trackIndex),
        isTrue,
      );
    }
  });

  test(
    'stations.status and stations.walk return trace, candidates, and 2D graph',
    () async {
      final st = await callRpc('stations.status');
      expect(st['ok'], isTrue);
      final sd = st['data']! as Map;
      expect(sd['ready'], isTrue);
      expect(sd['indexedCount'], 6);
      expect(sd['artistCount'], 5);

      final walk = await callRpc('stations.walk', {
        'seed': '/music/boc/roygbiv.flac',
        'length': 4,
        'focused': true,
      });
      expect(walk['ok'], isTrue);
      final data = walk['data']! as Map;
      final seed = data['seed']! as Map;
      expect(seed['title'], 'Roygbiv');

      final steps = data['steps']! as List;
      expect(steps, isNotEmpty);
      final firstStep = steps.first as Map;
      expect(firstStep['why'], isNotEmpty);
      expect(firstStep['score'], isA<num>());
      expect(firstStep['affinity'], isA<num>());
      expect(firstStep['segue'], isA<num>());
      expect(firstStep['candidates'], isNotEmpty);

      // Focused walk stays away from thrash metal
      expect(
        steps.any((s) => (s as Map)['path'] == '/music/metal/master.flac'),
        isFalse,
      );

      final graph = data['graph']! as Map;
      final nodes = graph['nodes']! as List;
      final edges = graph['edges']! as List;
      expect(nodes.any((n) => (n as Map)['isSeed'] == true), isTrue);
      expect(edges.any((e) => (e as Map)['kind'] == 'walk'), isTrue);
    },
  );

  test(
    'stations.walk supports reject steering and returns not_found for unknown seed',
    () async {
      final missing = await callRpc('stations.walk', {
        'seed': '/music/does_not_exist.flac',
      });
      expect(missing['ok'], isFalse);
      expect((missing['err']! as Map)['code'], RpcException.notFound);

      final steered = await callRpc('stations.walk', {
        'seed': '/music/boc/roygbiv.flac',
        'length': 3,
        'reject': ['/music/aphex/xtal.flac'],
      });
      expect(steered['ok'], isTrue);
      final steps = (steered['data']! as Map)['steps']! as List;
      expect(
        steps.any((s) => (s as Map)['path'] == '/music/aphex/xtal.flac'),
        isFalse,
      );
    },
  );

  test(
    'stations.roadmap delegates to roadmapLoader with clamped distance',
    () async {
      double? seenDist;
      final rpc2 = RpcRegistry();
      RemoteStationsService(
        stations: () async => source,
        roadmapLoader:
            ({
              required double distance,
              required int maxNeighbors,
              required int maxClusters,
            }) async {
              seenDist = distance;
              return {
                'hasPca': true,
                'distance': distance,
                'current': {
                  'path': '/music/boc/roygbiv.flac',
                  'x': 0.0,
                  'y': 0.0,
                },
                'upcoming': const [],
                'neighbors': const [],
                'clusters': const [],
              };
            },
      ).registerRpc(rpc2);

      final c = Completer<Map<String, Object?>>();
      rpc2.handleCall(
        {
          't': 'call',
          'id': 'rm1',
          'm': 'stations.roadmap',
          'p': {'distance': 2.5},
        },
        (f) {
          if (f['t'] == 'result' && !c.isCompleted) c.complete(f);
        },
      );
      final res = await c.future;
      expect(res['ok'], isTrue);
      expect(seenDist, 1.0);
      expect((res['data']! as Map)['hasPca'], isTrue);
    },
  );
}
