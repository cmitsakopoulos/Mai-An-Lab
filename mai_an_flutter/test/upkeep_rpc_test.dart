import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/upkeep_rpc.dart';

void main() {
  late Directory tmp;
  late LibraryRepository repo;
  late LibraryController library;
  late RpcRegistry rpc;
  late Set<String> existingFiles;

  Future<Map<String, Object?>> callRpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final sent = <Map<String, Object?>>[];
    rpc.handleCall({
      't': 'call',
      'id': 'u1',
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
    tmp = Directory.systemTemp.createTempSync('maian_upkeep_rpc_');
    final f1 = File('${tmp.path}/01_roygbiv.flac')
      ..writeAsBytesSync([1, 2, 3, 4]);
    final f2 = File('${tmp.path}/01_roygbiv.mp3')..writeAsBytesSync([1, 2]);
    final fMissing = '${tmp.path}/gone.flac';
    existingFiles = {f1.path, f2.path};

    repo = await LibraryRepository.open(
      '${tmp.path}/library.db',
      writable: true,
    );
    await repo.insertTracksBatch([
      ScannedTrack(
        title: 'Roygbiv',
        artist: 'Boards of Canada',
        album: 'MHTRTC',
        duration: 151,
        path: f1.path,
        format: 'FLAC',
        bitrate: 900,
        addedDate: 1000,
      ),
      ScannedTrack(
        title: 'Roygbiv',
        artist: 'Boards of Canada',
        album: 'MHTRTC (MP3)',
        duration: 151,
        path: f2.path,
        format: 'MP3',
        bitrate: 320,
        addedDate: 1001,
      ),
      ScannedTrack(
        title: 'Ghost Track',
        artist: 'Missing Artist',
        album: 'Gone',
        duration: 200,
        path: fMissing,
        format: 'FLAC',
        bitrate: 900,
        addedDate: 1002,
      ),
    ], const {});

    library = LibraryController(
      () async => repo,
      libraryFolder: () async => tmp.path,
    );
    await library.load();

    rpc = RpcRegistry();
    RemoteUpkeepService(
      library: library,
      fileExists: (p) => existingFiles.contains(p),
      fileSize: (p) => File(p).existsSync() ? File(p).lengthSync() : null,
    ).registerRpc(rpc);
  });

  tearDown(() async {
    rpc.cancelAll();
    library.dispose();
    tmp.deleteSync(recursive: true);
  });

  test('library.status returns track counts and DSP coverage', () async {
    final res = await callRpc('library.status');
    expect(res['ok'], isTrue);
    final data = res['data']! as Map;
    expect(data['totalTracks'], 3);
    expect(data['canScan'], isTrue);
    expect(data['canWrite'], isTrue);
    final an = data['analysis']! as Map;
    expect(an['total'], 3);
    expect(an['missing'], 3);
    expect(an['analysed'], 0);
  });

  test(
    'library.missing and library.remove_missing find and purge missing entries',
    () async {
      final miss = await callRpc('library.missing');
      expect(miss['ok'], isTrue);
      final md = miss['data']! as Map;
      expect(md['count'], 1);
      expect(((md['tracks']! as List).first as Map)['title'], 'Ghost Track');

      final removed = await callRpc('library.remove_missing');
      expect(removed['ok'], isTrue);
      expect((removed['data']! as Map)['removed'], 1);
      expect((removed['data']! as Map)['totalTracks'], 2);

      final after = await callRpc('library.missing');
      expect((after['data']! as Map)['count'], 0);
    },
  );

  test(
    'library.duplicates ranks lossless first and library.delete_tracks removes selected duplicate',
    () async {
      final dups = await callRpc('library.duplicates');
      expect(dups['ok'], isTrue);
      final dd = dups['data']! as Map;
      expect(dd['groupCount'], 1);
      expect(dd['duplicateCount'], 1);

      final group = (dd['groups']! as List).first as Map;
      final tracks = group['tracks']! as List;
      expect((tracks[0] as Map)['format'], 'FLAC');
      expect((tracks[0] as Map)['recommendedKeep'], isTrue);
      expect((tracks[1] as Map)['format'], 'MP3');
      expect((tracks[1] as Map)['recommendedKeep'], isFalse);

      final mp3Path = (tracks[1] as Map)['path']! as String;
      // Under the last-copy rule (5.0 D.4) it stays: no other device holds
      // these bytes.
      final kept = await callRpc('library.delete_tracks', {
        'paths': [mp3Path],
      });
      expect((kept['data']! as Map)['deleted'], isEmpty);
      expect(
        (((kept['data']! as Map)['errors']! as List).single as Map)['error'],
        contains('only copy'),
      );
      expect(File(mp3Path).existsSync(), isTrue);

      // The Duplicates tool picked the version to keep: it goes.
      final del = await callRpc('library.delete_tracks', {
        'paths': [mp3Path],
        'duplicates': true,
      });
      expect(del['ok'], isTrue);
      expect((del['data']! as Map)['deleted'], [mp3Path]);
      expect(File(mp3Path).existsSync(), isFalse);

      final dupsAfter = await callRpc('library.duplicates');
      expect((dupsAfter['data']! as Map)['groupCount'], 0);
    },
  );

  test('library.hash hashes the phone\'s files and keeps the hashes', () async {
    final path = library.allTracks
        .firstWhere((t) => File(t.path).existsSync())
        .path;
    final r = await callRpc('library.hash', {
      'paths': [path, '/not/in/the/library.mp3'],
    });
    expect(r['ok'], isTrue);
    final d = r['data']! as Map;
    expect(d['device'], isA<String>());
    final sha = await LibraryController.hashOf(path);
    expect(d['hashes'], {path: sha});
    expect(
      await repo.debugSelect('SELECT sha256 FROM files WHERE path = ?', [path]),
      [
        [sha],
      ],
      reason: 'kept on its file, so it syncs',
    );
  });

  test(
    'library.send_to_mac invokes sendToMac callback and validates paths',
    () async {
      final sent = <String>[];
      final rpc2 = RpcRegistry();
      RemoteUpkeepService(
        library: library,
        sendToMac: (paths) async {
          sent.addAll(paths);
          return paths.length;
        },
      ).registerRpc(rpc2);

      Future<Map<String, Object?>> call2(String m, Map<String, Object?> p) {
        final c = Completer<Map<String, Object?>>();
        rpc2.handleCall({'t': 'call', 'id': m, 'm': m, 'p': p}, (f) {
          if (f['t'] == 'result' && !c.isCompleted) c.complete(f);
        });
        return c.future;
      }

      final bad = await call2('library.send_to_mac', const {});
      expect(bad['ok'], isFalse);

      final ok = await call2('library.send_to_mac', {
        'paths': ['/m/a.flac', '/m/b.flac'],
      });
      expect(ok['ok'], isTrue);
      expect((ok['data']! as Map)['queued'], 2);
      expect(sent, ['/m/a.flac', '/m/b.flac']);
    },
  );
}
