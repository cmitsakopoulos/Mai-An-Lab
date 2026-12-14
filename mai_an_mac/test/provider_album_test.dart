import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:mai_an_core/sources.dart';
import 'package:mai_an_core/src/host_vpn.dart' show testHostVpnGuard;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/addressed_download_runner.dart';
import '../src/ffmpeg.dart';
import '../src/provider_download_runner.dart';

class AlbumFixture implements SourceClient {
  AlbumFixture(this.audio);

  final Map<String, List<int>> audio;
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
  Future<List<int>?> fetchBytes(String url) async => null;
  @override
  Future<List<Map<String, Object?>>> search(
    String mediaType,
    String query, {
    int limit = 500,
    int offset = 0,
    ProgressStageCallback? progressCallback,
  }) async => const [];

  @override
  Future<Map<String, Object?>> getMetadata(
    String itemId,
    String mediaType, {
    int limit = 500,
    int offset = 0,
  }) async => {
    'id': 'release',
    'title': 'Two discs',
    'artist': {'name': 'Fixture'},
    'media_count': 2,
    'tracks_count': 2,
    'tracks': {
      'items': [
        for (var disc = 1; disc <= 2; disc++)
          {
            'id': '$disc',
            'title': 'Same title',
            'track_number': 1,
            'media_number': disc,
            'performer': {'name': 'Fixture'},
          },
      ],
    },
  };

  @override
  Future<Downloadable> getDownloadable(String itemId, int quality) async =>
      _FixtureFile(audio[itemId]!);
}

class _FixtureFile extends Downloadable {
  _FixtureFile(this.bytes)
    : super(
        http: IoSourceHttpClient(),
        url: '',
        extension: 'flac',
        initialSize: bytes.length,
      );
  final List<int> bytes;

  @override
  Future<void> download(
    String path,
    void Function(int) callback, {
    bool Function()? isCancelled,
  }) async {
    final file = File(path);
    final first = bytes.length ~/ 2;
    await file.writeAsBytes(bytes.sublist(0, first));
    await Future<void>.delayed(const Duration(milliseconds: 140));
    callback(first);
    await Future<void>.delayed(const Duration(milliseconds: 140));
    await file.writeAsBytes(bytes.sublist(first), mode: FileMode.append);
    callback(bytes.length - first);
  }
}

void main() {
  test(
    'a delegated two-disc release publishes both tracks with real byte progress',
    skip: Ffmpeg.which('ffprobe') == null || Ffmpeg.which('ffmpeg') == null,
    () async {
      final encoder = (await Ffmpeg.find())!;
      final dir = Directory.systemTemp.createTempSync('maian-provider-album-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final audio = <String, List<int>>{};
      for (var disc = 1; disc <= 2; disc++) {
        final path = '${dir.path}/$disc.flac';
        final gen = await Process.run(encoder.path, [
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=${440 * disc}:duration=$disc',
          path,
        ]);
        expect(gen.exitCode, 0, reason: '${gen.stderr}');
        audio['$disc'] = File(path).readAsBytesSync();
      }
      final home = Catalogue(sqlite3.openInMemory());
      addTearDown(home.db.close);
      SyncEngine.attach(home, deviceUid: 'host');
      final jobs = DownloadJobs(home);
      final job = jobs.enqueue(
        targetDevice: 'host',
        source: 'qobuz',
        tier: 'hires',
        items: const [
          SearchResult(source: 'qobuz', kind: SearchKind.album, id: 'release'),
        ],
      );
      final saved = <String>[];
      final worker = ProviderDownloadRunner(
        credentials: (_, {requester}) => const {},
        deviceName: 'Host',
        vpn: () => testHostVpnGuard(
          () async =>
              (name: 'lo', index: 1, address: '127.0.0.1', dns: '127.0.0.1'),
          helper: '/usr/bin/true',
          startMonitor: () =>
              Process.start('/bin/sh', ['-c', 'echo READY; read keep']),
        ),
        clientFactory: (_, _) => AlbumFixture(audio),
        completion: HostDownloadCompletion(
          root: () => '${dir.path}/Music',
          encoder: encoder,
          deviceFormat: () => FormatProfile.original,
          catalogue: saved.add,
        ),
      );
      final snapshots = <DownloadItemProgress>[];
      final finished = Completer<DownloadJob>();
      final runner = AddressedDownloadRunner(
        jobs: jobs,
        device: 'host',
        workers: {'qobuz': worker.run},
        onChange: (done) {
          snapshots.add(jobs.get(job.uid)!.progress.items.single);
          if (done?.phase.terminal == true) finished.complete(done!);
        },
      );
      addTearDown(runner.close);
      runner.tick();
      final done = await finished.future;
      expect(done.phase, DownloadJobPhase.done, reason: done.progress.message);
      expect(saved, hasLength(2));
      final tracks = saved.toList()..sort();
      expect(tracks.first, endsWith('1-01. Same title.flac'));
      expect(tracks.last, endsWith('2-01. Same title.flac'));
      expect(
        (await encoder.probeAudio(tracks.first))?.durationSeconds,
        closeTo(1, .05),
      );
      expect(
        (await encoder.probeAudio(tracks.last))?.durationSeconds,
        closeTo(2, .05),
      );
      final total = audio.values.fold(
        0,
        (count, bytes) => count + bytes.length,
      );
      expect(
        snapshots.any(
          (s) =>
              s.bytesReceived > 0 &&
              s.bytesReceived < total &&
              s.bytesTotal == total,
        ),
        isTrue,
      );
      final received = snapshots.map((s) => s.bytesReceived).toList();
      expect(received, received.toList()..sort());
      expect(done.progress.items.single.bytesReceived, total);
    },
  );
}
