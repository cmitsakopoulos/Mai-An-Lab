import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_lab/convert/convert.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/app_download_host.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/downloads/completion_pipeline.dart';
import 'package:mai_an_lab/downloads/download_history.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/scan/tinytag.dart';
import 'package:mai_an_lab/sources/metadata_objects.dart';
import 'package:mai_an_lab/sources/source_client.dart';
import 'package:mai_an_lab/sources/tagger.dart';
import 'package:mai_an_lab/sources/downloadable.dart';

/// Minimal valid FLAC file: `fLaC` + 34-byte STREAMINFO (configurable sample
/// rate and bit depth) + dummy audio bytes, parseable by [TinyTag] and
/// taggable by [tagFile].
Uint8List _minimalFlac({
  int sampleRate = 44100,
  int channels = 2,
  int bitsPerSample = 16,
  int totalSamples = 88200,
}) {
  final out = BytesBuilder();
  out.add(ascii.encode('fLaC'));
  out.add([0x80, 0x00, 0x00, 34]); // last metadata block: STREAMINFO
  final si = Uint8List(34);
  si[0] = 0x10;
  si[2] = 0x10;
  final packed =
      (sampleRate << 44) |
      ((channels - 1) << 41) |
      ((bitsPerSample - 1) << 36) |
      (totalSamples & 0xFFFFFFFFF);
  for (var i = 0; i < 8; i++) {
    si[10 + i] = (packed >> (56 - i * 8)) & 0xFF;
  }
  out.add(si);
  out.add([0xFF, 0xF8, 0x69, 0x02, 0x00, 0x00, 0x00, 0x00]);
  return out.toBytes();
}

Uint8List _aacFixture() =>
    File('test/goldens/tags/faststart.m4a').readAsBytesSync();

final _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZsAAAAASUVORK5CYII=',
);

/// FakeTranscodeBackend writing a real parseable/taggable M4A file.
FakeTranscodeBackend _m4aFakeBackend({
  int durationMs = 2000,
  FakeTranscodeEncoder? encoder,
  Completer<void>? Function(FakeTranscodeCall call)? stageGate,
  TranscodeBatteryStatus? battery,
}) {
  return FakeTranscodeBackend(
    defaultInputDurationMs: durationMs,
    defaultOutputDurationMs: durationMs,
    stageGate: stageGate,
    battery:
        battery ??
        const TranscodeBatteryStatus(
          percent: 85,
          plugged: false,
          powerSave: false,
          isLow: false,
        ),
    encoder:
        encoder ??
        ({
          required jobId,
          required inputPath,
          required stagedPath,
          required kbps,
          required isCancelled,
          required emitProgress,
        }) async {
          emitProgress(0.5);
          File(stagedPath).writeAsBytesSync(_aacFixture(), flush: true);
          return FakeEncodedFile(
            inputDurationMs: durationMs,
            outputDurationMs: durationMs,
            decodable: true,
          );
        },
  );
}

class _FakeDownloadable extends Downloadable {
  _FakeDownloadable(this.bytes, {required String ext})
    : super(
        http: IoSourceHttpClient(),
        url: '',
        extension: ext,
        initialSize: bytes.length,
      );

  final Uint8List bytes;
  int acquisitions = 0;
  @override
  Future<void> download(
    String path,
    void Function(int bytes) onChunk, {
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) throw const JobCancelled();
    acquisitions++;
    await File(path).writeAsBytes(bytes, flush: true);
    onChunk(bytes.length);
  }
}

class _FakeProviderClient implements SourceClient {
  _FakeProviderClient(this.downloadable, {this.source = 'qobuz'});
  final _FakeDownloadable downloadable;

  @override
  final String source;

  @override
  int get maxQuality => 4;
  @override
  bool get loggedIn => true;
  @override
  bool get isClosed => false;
  @override
  Future<void> login() async {}

  @override
  Future<List<Map<String, Object?>>> search(
    String mediaType,
    String query, {
    int limit = 50,
    int offset = 0,
    ProgressStageCallback? progressCallback,
  }) async => const [];

  @override
  Future<Map<String, Object?>> getMetadata(
    String id,
    String mediaType, {
    int limit = 500,
    int offset = 0,
  }) async => {
    'id': id,
    'title': 'Weird Fishes',
    'track_number': 4,
    'track_position': 4,
    'artist': {'name': 'Radiohead'},
    'media_number': 1,
    'performer': {'name': 'Radiohead'},
    'album': {
      'id': 'alb-1',
      'title': 'In Rainbows',
      'cover_xl': 'https://example.invalid/cover.png',
      'artist': {'name': 'Radiohead'},
      'release_date_original': '2007-10-10',
      'tracks_count': 10,
      'media_count': 1,
      'genre': {'name': 'Alternative'},
    },
  };

  @override
  Future<Downloadable> getDownloadable(String trackId, int quality) async =>
      downloadable;

  @override
  Future<Uint8List?> fetchBytes(String url) async => _tinyPng;

  @override
  Future<void> close() async {}
}

void main() {
  late Directory tempDir;
  late Directory libraryDir;
  late LibraryRepository repo;
  late LibraryController library;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('maian_c2_test_');
    libraryDir = Directory('${tempDir.path}/Music')
      ..createSync(recursive: true);
    final dbPath = '${tempDir.path}/library.db';
    repo = await LibraryRepository.open(dbPath, writable: true);
    library = LibraryController(
      () async => repo,
      libraryFolder: () async => libraryDir.path,
    );
    await library.load();
  });

  tearDown(() async {
    await repo.close();
    library.dispose();
    await tempDir.delete(recursive: true);
  });

  List<String> residualTempFiles(Directory dir) => dir
      .listSync(recursive: true)
      .whereType<File>()
      .where(
        (f) =>
            f.path.endsWith('.part.m4a') ||
            f.path.contains('.maian-completion-'),
      )
      .map((f) => f.path)
      .toList();

  test(
    'library conversion needs consent to replace the only lossless copy',
    () async {
      final original = File('${libraryDir.path}/Test.flac');
      original.writeAsBytesSync(_minimalFlac());
      final pipeline = DownloadCompletionPipeline(
        transcoder: Transcoder(backend: _m4aFakeBackend()),
        catalogueInsert: library.catalogueTracks,
      );
      await pipeline.complete(
        DownloadCompletionRequest(
          sourcePath: original.path,
          source: 'companion',
          targetDir: libraryDir.path,
          alreadyPresent: true,
        ),
      );
      final uid = (await repo.songUidAt(original.path))!;
      DownloadCompletionRequest convert(bool allowLast) =>
          DownloadCompletionRequest(
            sourcePath: original.path,
            source: 'library',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.high,
            replaceCopy: (output, input) => repo.replaceConverted(
              uid,
              original.path,
              output,
              losslessToLossy: input.lossless,
              allowLast: allowLast,
            ),
          );

      await expectLater(pipeline.complete(convert(false)), throwsStateError);
      expect(original.existsSync(), isTrue);
      expect(await repo.songUidAt(original.path), uid);
      expect(libraryDir.listSync().map((file) => file.path), [original.path]);

      final result = await pipeline.complete(convert(true));
      expect(result.converted, isTrue);
      expect(result.sourceRemoved, isTrue);
      expect(original.existsSync(), isFalse);
      expect(await repo.songUidAt(result.finalPath), uid);
      expect(await repo.songUidAt(original.path), isNull);
      expect((await repo.allTracks()).single.path, result.finalPath);
    },
  );

  group('Soulseek completion pipeline (C2 / U12 / D1 / D2)', () {
    test(
      'converts raw untagged Soulseek FLAC under High tier, applies folder fallback tags + sidecar cover, names cleanly, inserts into catalogue and removes raw original',
      () async {
        final peerDir = Directory(
          '${tempDir.path}/Soulseek/Radiohead - In Rainbows (2007)',
        )..createSync(recursive: true);
        final rawFlac = File('${peerDir.path}/01 - 15 Step.flac')
          ..writeAsBytesSync(_minimalFlac(), flush: true);
        File(
          '${peerDir.path}/cover.jpg',
        ).writeAsBytesSync(_tinyPng, flush: true);

        final scanned = <String>[];
        final backend = _m4aFakeBackend();
        final pipeline = DownloadCompletionPipeline(
          transcoder: Transcoder(backend: backend),
          catalogueInsert: library.catalogueTracks,
          mediaScan: (p) async => scanned.add(p),
        );

        final result = await pipeline.complete(
          DownloadCompletionRequest(
            sourcePath: rawFlac.path,
            source: 'soulseek',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.high,
            fallbackHintPath:
                r'@@music\Radiohead\In Rainbows (2007)\01 - 15 Step.flac',
          ),
        );
        expect(result.converted, isTrue);
        expect(result.appliedFormat, FormatProfile.high);
        expect(result.catalogued, isTrue);
        expect(result.sourceRemoved, isTrue);
        expect(backend.calls.single.kbps, 320);

        final expectedPath = '${libraryDir.path}/01. 15 Step.m4a';
        expect(result.finalPath, expectedPath);
        expect(File(expectedPath).existsSync(), isTrue);
        expect(
          rawFlac.existsSync(),
          isFalse,
          reason: 'D2 removes raw FLAC after ok',
        );
        expect(scanned, [expectedPath]);
        expect(residualTempFiles(tempDir), isEmpty);

        // Verify fallback tags + embedded sidecar cover in the M4A output.
        final outTag = TinyTag.get(expectedPath);
        expect(outTag.title, '15 Step');
        expect(outTag.artist, 'Radiohead');
        expect(outTag.album, 'In Rainbows');
        expect(outTag.year, '2007');
        expect(outTag.track, 1);
        final outBytes = File(expectedPath).readAsBytesSync();
        expect(latin1.decode(outBytes, allowInvalid: true), contains('covr'));

        // Directly present in the SQLite catalogue without a 3 s quiet scan.
        final rows = await library.repository!.trackMetadataByPaths([
          expectedPath,
        ]);
        expect(rows[expectedPath]?['title'], '15 Step');
        expect(rows[expectedPath]?['artist'], 'Radiohead');
        expect(rows[expectedPath]?['album'], 'In Rainbows');
        expect(rows[expectedPath]?['format'], 'M4A');
      },
    );

    test(
      'preserves embedded FLAC PICTURE artwork when converting to M4A',
      () async {
        final rawFlac = File('${tempDir.path}/incoming/02. Bodysnatchers.flac')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(_minimalFlac(), flush: true);
        final coverFile = File('${tempDir.path}/src_art.png')
          ..writeAsBytesSync(_tinyPng, flush: true);
        await tagFile(
          rawFlac.path,
          const TrackMetadata(
            id: 't2',
            title: 'Bodysnatchers',
            artist: 'Radiohead',
            album: AlbumMetadata(
              id: 'a1',
              album: 'In Rainbows',
              artist: 'Radiohead',
              year: '2007',
              tracktotal: 10,
              disctotal: 1,
            ),
            tracknumber: 2,
            discnumber: 1,
          ),
          coverFile.path,
        );
        // Remove external cover so only the embedded FLAC PICTURE exists.
        coverFile.deleteSync();

        final pipeline = DownloadCompletionPipeline(
          transcoder: Transcoder(backend: _m4aFakeBackend()),
          catalogueInsert: library.catalogueTracks,
        );
        final res = await pipeline.complete(
          DownloadCompletionRequest(
            sourcePath: rawFlac.path,
            source: 'soulseek',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.high,
          ),
        );

        expect(res.converted, isTrue);
        expect(File(res.finalPath).existsSync(), isTrue);
        final outBytes = File(res.finalPath).readAsBytesSync();
        expect(latin1.decode(outBytes, allowInvalid: true), contains('covr'));
        final outTag = TinyTag.get(res.finalPath);
        expect(outTag.title, 'Bodysnatchers');
        expect(outTag.artist, 'Radiohead');
        expect(residualTempFiles(tempDir), isEmpty);
      },
    );
  });

  group('C6 tiers & C7 per-device format policy (Rule 5)', () {
    test(
      'respects lower of tier and deviceFormat (256/192), never upgrades lossy MP3, and keeps 24-bit FLAC under CD tier on phone with note',
      () async {
        final backend = _m4aFakeBackend();
        final pipeline = DownloadCompletionPipeline(
          transcoder: Transcoder(backend: backend),
          catalogueInsert: library.catalogueTracks,
        );

        // 1. Hi-Res tier + deviceFormat=AAC 256 -> converts at 256 kbps.
        final flac256 = File('${tempDir.path}/in/01 - Track A.flac')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(_minimalFlac(), flush: true);
        final r256 = await pipeline.complete(
          DownloadCompletionRequest(
            sourcePath: flac256.path,
            source: 'soulseek',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.hiRes,
            deviceFormat: FormatProfile.aac256,
          ),
        );
        expect(r256.converted, isTrue);
        expect(r256.appliedFormat, FormatProfile.aac256);
        expect(backend.calls.last.kbps, 256);

        // 2. High tier + 32 kbps MP3 -> never converted (Rule 5).
        final mp3 = File('${tempDir.path}/in/02 - Lossy Track.mp3')
          ..writeAsBytesSync(
            File('test/goldens/tags/plain_cbr.mp3').readAsBytesSync(),
            flush: true,
          );
        final callsBefore = backend.calls.length;
        final rMp3 = await pipeline.complete(
          DownloadCompletionRequest(
            sourcePath: mp3.path,
            source: 'soulseek',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.high,
            deviceFormat: FormatProfile.high,
          ),
        );
        expect(rMp3.converted, isFalse);
        expect(backend.calls.length, callsBefore);
        expect(rMp3.finalPath, endsWith('.mp3'));
        expect(File(rMp3.finalPath).existsSync(), isTrue);

        // 3. CD tier + 24-bit 96 kHz FLAC on phone -> kept as-is with C7 note.
        final hiResFlac = File('${tempDir.path}/in/03 - HiRes Track.flac')
          ..writeAsBytesSync(
            _minimalFlac(
              sampleRate: 96000,
              bitsPerSample: 24,
              totalSamples: 192000,
            ),
            flush: true,
          );
        final rCd = await pipeline.complete(
          DownloadCompletionRequest(
            sourcePath: hiResFlac.path,
            source: 'soulseek',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.cd,
            deviceFormat: FormatProfile.original,
          ),
        );
        expect(rCd.converted, isFalse);
        expect(rCd.conversionNote, contains('no FLAC resampler'));
        expect(rCd.finalPath, endsWith('.flac'));
        expect(File(rCd.finalPath).existsSync(), isTrue);
        expect(rCd.catalogued, isTrue);
      },
    );
  });

  test(
    'Deezer tags a real FLAC with its cover and protects an existing file',
    () async {
      final existing = File('${libraryDir.path}/04. Weird Fishes.flac')
        ..writeAsStringSync('existing');
      final provider = _FakeProviderClient(
        _FakeDownloadable(
          File('test/goldens/tags/untagged.flac').readAsBytesSync(),
          ext: 'flac',
        ),
        source: 'deezer',
      );
      final host = AppDownloadHost(
        dataDir: tempDir.path,
        library: library,
        haptics: Haptics(const HapticsConfig(enabled: false)),
        onSnack: (_, {icon, color}) {},
        clientFactory: (_, _) => provider,
        downloadDirOverride: () async => libraryDir.path,
        isAppPrivateOverride: (_) => false,
      );
      final queue = DownloadQueue(host, retryDelay: (_) => Duration.zero);
      final job = queue.enqueue({
        'source': 'deezer',
        'media_type': 'track',
        'id': '42',
      }, qualityTier: 'cd');
      await queue.worker;
      expect(job.state, JobState.done, reason: job.detail);
      expect(existing.readAsStringSync(), 'existing');
      final path = '${libraryDir.path}/04. Weird Fishes (2).flac';
      expect(TinyTag.get(path).artist, 'Radiohead');
      expect(extractFlacPictureBytes(path), orderedEquals(_tinyPng));
      expect(
        (await repo.trackMetadataByPaths([path]))[path]?['title'],
        'Weird Fishes',
      );
      expect(libraryDir.listSync(), hasLength(2));
    },
  );

  group('Failure, retries, cancellation and original-file retention', () {
    test(
      'catalogue failure restores an in-place original and rolls back a conversion',
      () async {
        final raw = File('${libraryDir.path}/01. Original.flac')
          ..writeAsBytesSync(_minimalFlac());
        final original = raw.readAsBytesSync();
        var writes = 0;
        final pipeline = DownloadCompletionPipeline(
          transcoder: Transcoder(backend: _m4aFakeBackend()),
          catalogueInsert: (tracks) async {
            writes++;
            expect(File(tracks.single.path).existsSync(), isTrue);
            return false;
          },
        );
        for (final tier in [FormatProfile.original, FormatProfile.high]) {
          await expectLater(
            pipeline.complete(
              DownloadCompletionRequest(
                sourcePath: raw.path,
                source: 'soulseek',
                targetDir: libraryDir.path,
                requestedTier: tier,
              ),
            ),
            throwsA(
              isA<DownloadCompletionException>().having(
                (error) => error.code,
                'code',
                'catalogue_failed',
              ),
            ),
          );
          expect(raw.readAsBytesSync(), original);
          expect(libraryDir.listSync().map((f) => f.path), [raw.path]);
        }
        expect(writes, 2);
      },
    );

    test(
      'failed Soulseek conversion retains raw original untouched, cleans staged files and surfaces error',
      () async {
        final rawFlac =
            File('${tempDir.path}/Soulseek/Artist - Album/01 - Keep Me.flac')
              ..parent.createSync(recursive: true)
              ..writeAsBytesSync(_minimalFlac(), flush: true);
        final originalBytes = rawFlac.readAsBytesSync();

        final failingBackend = FakeTranscodeBackend(
          defaultInputDurationMs: 2000,
          defaultOutputDurationMs: 500, // > 500 ms drift -> fails verification
        );
        final pipeline = DownloadCompletionPipeline(
          transcoder: Transcoder(backend: failingBackend),
          catalogueInsert: library.catalogueTracks,
        );

        await expectLater(
          pipeline.complete(
            DownloadCompletionRequest(
              sourcePath: rawFlac.path,
              source: 'soulseek',
              targetDir: libraryDir.path,
              requestedTier: FormatProfile.high,
            ),
          ),
          throwsA(isA<DownloadCompletionException>()),
        );
        expect(rawFlac.existsSync(), isTrue);
        expect(rawFlac.readAsBytesSync(), orderedEquals(originalBytes));
        expect(
          File('${libraryDir.path}/01. Keep Me.m4a').existsSync(),
          isFalse,
        );
        expect(residualTempFiles(tempDir), isEmpty);
      },
    );

    test(
      'DownloadQueue retries transient conversion failure and replaces original only after success; persistent failure keeps original',
      () async {
        // Case A: conversion fails on attempt 1, succeeds on attempt 2.
        var encodeAttempts = 0;
        final flakyBackend = _m4aFakeBackend(
          encoder:
              ({
                required jobId,
                required inputPath,
                required stagedPath,
                required kbps,
                required isCancelled,
                required emitProgress,
              }) async {
                encodeAttempts++;
                if (encodeAttempts == 1) {
                  return const FakeEncodedFile(
                    inputDurationMs: 2000,
                    outputDurationMs: 0,
                    decodable: false,
                    failureCode: TranscodeErrorCode.codecError,
                    failureReason: 'Transient MediaCodec busy',
                  );
                }
                File(stagedPath).writeAsBytesSync(_aacFixture(), flush: true);
                return const FakeEncodedFile(
                  inputDurationMs: 2000,
                  outputDurationMs: 2000,
                  decodable: true,
                );
              },
        );
        final scanned = <String>[];
        final pipeline = DownloadCompletionPipeline(
          transcoder: Transcoder(backend: flakyBackend),
          catalogueInsert: library.catalogueTracks,
          mediaScan: (p) async => scanned.add(p),
        );
        final history = DownloadHistoryStore(tempDir.path);
        final dl = _FakeDownloadable(_minimalFlac(), ext: 'flac');
        final host = AppDownloadHost(
          dataDir: tempDir.path,
          library: library,
          haptics: Haptics(const HapticsConfig(enabled: false)),
          onSnack: (text, {icon, color}) {},
          history: history,
          clientFactory: (_, _) => _FakeProviderClient(dl),
          downloadDirOverride: () async => libraryDir.path,
          isAppPrivateOverride: (_) => false,
          completion: pipeline,
          deviceFormat: () => FormatProfile.high,
        );
        final queue = DownloadQueue(host, retryDelay: (_) => Duration.zero);

        final job = queue.enqueue({
          'source': 'qobuz',
          'media_type': 'track',
          'id': '42',
          'url': 'https://www.qobuz.com/track/42',
          'ui_title': 'Weird Fishes',
          'ui_subtitle': 'Radiohead',
        }, qualityTier: 'hires');
        await queue.worker;

        expect(job.state, JobState.failed);
        expect(encodeAttempts, 1);
        final manual = queue.retry(job.id)!;
        await queue.worker;
        expect(manual.state, JobState.done, reason: manual.detail);
        expect(encodeAttempts, 2);
        expect(dl.acquisitions, 1);
        final finalM4a = '${libraryDir.path}/04. Weird Fishes.m4a';
        final rawFlac = '${libraryDir.path}/04. Weird Fishes.flac';
        expect(File(finalM4a).existsSync(), isTrue);
        expect(File(rawFlac).existsSync(), isFalse);
        expect(scanned, [finalM4a]);
        final rows = await library.repository!.trackMetadataByPaths([finalM4a]);
        expect(rows[finalM4a]?['format'], 'M4A');

        // Case B: persistent conversion failure with no automatic retry retains raw FLAC.
        final alwaysFail = _m4aFakeBackend(
          encoder:
              ({
                required jobId,
                required inputPath,
                required stagedPath,
                required kbps,
                required isCancelled,
                required emitProgress,
              }) async => const FakeEncodedFile(
                inputDurationMs: 2000,
                outputDurationMs: 0,
                decodable: false,
                failureCode: TranscodeErrorCode.codecError,
                failureReason: 'Codec unavailable',
              ),
        );
        final failHost = AppDownloadHost(
          dataDir: tempDir.path,
          library: library,
          haptics: Haptics(const HapticsConfig(enabled: false)),
          onSnack: (text, {icon, color}) {},
          clientFactory: (_, _) => _FakeProviderClient(
            _FakeDownloadable(_minimalFlac(), ext: 'flac'),
          ),
          downloadDirOverride: () async => '${libraryDir.path}/fail_case',
          isAppPrivateOverride: (_) => false,
          completion: DownloadCompletionPipeline(
            transcoder: Transcoder(backend: alwaysFail),
            catalogueInsert: library.catalogueTracks,
          ),
          deviceFormat: () => FormatProfile.high,
        );
        final failQueue = DownloadQueue(
          failHost,
          retryDelay: (_) => Duration.zero,
        );
        final failedJob = failQueue.enqueue({
          'source': 'qobuz',
          'media_type': 'track',
          'id': '43',
          'url': 'https://www.qobuz.com/track/43',
          'ui_title': 'Weird Fishes',
        }, qualityTier: 'hires');
        await failQueue.worker;

        expect(failedJob.state, JobState.failed);
        expect(alwaysFail.calls, hasLength(1));
        expect(failedJob.detail, contains('Codec unavailable'));
        expect(
          File(
            '${libraryDir.path}/fail_case/04. Weird Fishes.flac',
          ).existsSync(),
          isTrue,
          reason: 'Original FLAC must survive failed conversion',
        );
        expect(
          File(
            '${libraryDir.path}/fail_case/04. Weird Fishes.m4a',
          ).existsSync(),
          isFalse,
        );
        expect(residualTempFiles(tempDir), isEmpty);
      },
    );

    test(
      'mid-conversion cancellation via DownloadQueue aborts without retrying, cleans staged files and preserves original',
      () async {
        final gate = Completer<void>();
        final started = Completer<void>();
        final backend = _m4aFakeBackend(
          stageGate: (_) {
            if (!started.isCompleted) started.complete();
            return gate;
          },
        );
        final cancelDir = Directory('${libraryDir.path}/cancel_case')
          ..createSync(recursive: true);
        final host = AppDownloadHost(
          dataDir: tempDir.path,
          library: library,
          haptics: Haptics(const HapticsConfig(enabled: false)),
          onSnack: (text, {icon, color}) {},
          clientFactory: (_, _) => _FakeProviderClient(
            _FakeDownloadable(_minimalFlac(), ext: 'flac'),
          ),
          downloadDirOverride: () async => cancelDir.path,
          isAppPrivateOverride: (_) => false,
          completion: DownloadCompletionPipeline(
            transcoder: Transcoder(backend: backend),
            catalogueInsert: library.catalogueTracks,
          ),
          deviceFormat: () => FormatProfile.high,
        );
        final queue = DownloadQueue(host, retryDelay: (_) => Duration.zero);

        final job = queue.enqueue({
          'source': 'qobuz',
          'media_type': 'track',
          'id': '44',
          'url': 'https://www.qobuz.com/track/44',
          'ui_title': 'Weird Fishes',
        }, qualityTier: 'hires');

        await started.future;
        queue.cancelCurrent();
        await queue.worker;

        expect(job.state, JobState.cancelled);
        expect(backend.calls.length, 1, reason: 'Cancelled job must not retry');
        expect(
          File('${cancelDir.path}/04. Weird Fishes.flac').existsSync(),
          isTrue,
          reason: 'Original FLAC must survive cancellation',
        );
        expect(
          File('${cancelDir.path}/04. Weird Fishes.m4a').existsSync(),
          isFalse,
        );
        expect(residualTempFiles(cancelDir), isEmpty);
      },
    );

    test(
      'surfaces "Paused (low battery)" during conversion and completes once plugged in',
      () async {
        final backend = _m4aFakeBackend(
          battery: const TranscodeBatteryStatus(
            percent: 12,
            plugged: false,
            powerSave: false,
            isLow: true,
          ),
        );
        final pausedSeen = Completer<void>();
        final statuses = <(String, String)>[];

        final pipeline = DownloadCompletionPipeline(
          transcoder: Transcoder(backend: backend),
          catalogueInsert: library.catalogueTracks,
        );
        final rawFlac = File('${tempDir.path}/batt/01 - Charge Me.flac')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(_minimalFlac(), flush: true);

        final pending = pipeline.complete(
          DownloadCompletionRequest(
            sourcePath: rawFlac.path,
            source: 'soulseek',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.high,
            onProgress: (status, _, message) {
              statuses.add((status, message));
              if (message == 'Paused (low battery)' &&
                  !pausedSeen.isCompleted) {
                pausedSeen.complete();
              }
            },
          ),
        );

        await pausedSeen.future;
        backend.setBattery(
          const TranscodeBatteryStatus(
            percent: 12,
            plugged: true,
            powerSave: false,
            isLow: false,
          ),
        );

        final res = await pending;
        expect(res.converted, isTrue);
        expect(
          statuses.any(
            (s) => s.$1 == 'Paused' && s.$2 == 'Paused (low battery)',
          ),
          isTrue,
        );
        expect(File(res.finalPath).existsSync(), isTrue);
      },
    );
  });

  group(
    'Companion transfers, O6 completeTrack adapter, corrupt input and collisions',
    () {
      test(
        'Companion transfer keeps already-AAC file as-is and converts lossless on phone under C7 device rule',
        () async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final m4aBytes = _aacFixture();
          final flacBytes = _minimalFlac();
          server.listen((req) async {
            final isFlac =
                req.uri.queryParameters['path']?.endsWith('.flac') ?? false;
            final body = isFlac ? flacBytes : m4aBytes;
            req.response.headers.set('etag', '"test-etag"');
            if (isFlac) {
              req.response.headers.contentType = ContentType('audio', 'flac');
              req.response.headers.set(
                'content-disposition',
                "attachment; filename*=UTF-8''FromHost.flac",
              );
            }
            req.response.contentLength = body.length;
            req.response.add(body);
            await req.response.close();
          });

          try {
            final backend = _m4aFakeBackend();
            final pipeline = DownloadCompletionPipeline(
              transcoder: Transcoder(backend: backend),
              catalogueInsert: library.catalogueTracks,
            );
            final host = AppDownloadHost(
              dataDir: tempDir.path,
              library: library,
              haptics: Haptics(const HapticsConfig(enabled: false)),
              onSnack: (text, {icon, color}) {},
              downloadDirOverride: () async => libraryDir.path,
              isAppPrivateOverride: (_) => false,
              completion: pipeline,
              deviceFormat: () => FormatProfile.aac256,
            );
            final queue = DownloadQueue(host, retryDelay: (_) => Duration.zero);

            // 1. Already-AAC Companion transfer: no re-encode, catalogued directly.
            final aacJob = queue.enqueue({
              'source': 'companion',
              'media_type': 'track',
              'id': 'c1',
              'url':
                  'http://127.0.0.1:${server.port}/api/v1/tracks/stream?path=AlreadyAac.m4a&quality=aac_256k',
              'ui_title': 'AlreadyAac',
            });
            await queue.worker;
            expect(aacJob.state, JobState.done, reason: aacJob.detail);
            expect(backend.calls, isEmpty);
            expect(
              File('${libraryDir.path}/AlreadyAac.m4a').existsSync(),
              isTrue,
            );

            // 2. Lossless Companion transfer under deviceFormat=AAC 256: phone converts.
            final flacJob = queue.enqueue({
              'source': 'companion',
              'media_type': 'track',
              'id': 'c2',
              'url':
                  'http://127.0.0.1:${server.port}/api/v1/tracks/stream?path=FromHost.flac&quality=aac_256k',
              'ui_title': 'FromHost',
            });
            await queue.worker;
            expect(flacJob.state, JobState.done);
            expect(backend.calls.single.kbps, 256);
            expect(
              File('${libraryDir.path}/FromHost.m4a').existsSync(),
              isTrue,
            );
            expect(
              File('${libraryDir.path}/FromHost.flac').existsSync(),
              isFalse,
            );
            // A Companion resend can match a previously saved local file.
            final existing = File('${libraryDir.path}/FromHost.flac')
              ..writeAsBytesSync(flacBytes);
            final resend = queue.retry(flacJob.id)!;
            await queue.worker;
            expect(resend.state, JobState.done, reason: resend.detail);
            expect(existing.readAsBytesSync(), flacBytes);
            expect(backend.calls, hasLength(1));
          } finally {
            await server.close(force: true);
          }
        },
      );

      test(
        'O6 completeTrack adapter converts, tags, files, catalogues, handles collisions, and rejects corrupt audio without deleting source',
        () async {
          final pipeline = DownloadCompletionPipeline(
            transcoder: Transcoder(backend: _m4aFakeBackend()),
            catalogueInsert: library.catalogueTracks,
          );
          final raw1 = File('${tempDir.path}/raw/first.flac')
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(_minimalFlac(), flush: true);
          final raw2 = File('${tempDir.path}/raw/second.flac')
            ..writeAsBytesSync(_minimalFlac(), flush: true);
          final cover = File('${tempDir.path}/raw/o6_cover.png')
            ..writeAsBytesSync(_tinyPng, flush: true);

          const meta = TrackMetadata(
            id: 'o6-1',
            title: 'Reckoner',
            artist: 'Radiohead',
            album: AlbumMetadata(
              id: 'a1',
              album: 'In Rainbows',
              artist: 'Radiohead',
              year: '2007',
              tracktotal: 10,
              disctotal: 1,
            ),
            tracknumber: 7,
            discnumber: 1,
          );

          final published1 = await pipeline.completeTrack(
            raw1.path,
            meta,
            cover.path,
            source: 'qobuz',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.high,
          );
          expect(published1, '${libraryDir.path}/07. Reckoner.m4a');
          expect(File(published1).existsSync(), isTrue);
          expect(raw1.existsSync(), isFalse);

          // Second track with same name must not overwrite first.
          final published2 = await pipeline.completeTrack(
            raw2.path,
            meta,
            null,
            source: 'qobuz',
            targetDir: libraryDir.path,
            requestedTier: FormatProfile.high,
          );
          expect(published2, '${libraryDir.path}/07. Reckoner (2).m4a');
          expect(File(published1).existsSync(), isTrue);
          expect(File(published2).existsSync(), isTrue);

          // Corrupt audio rejected in Stage 1, original retained.
          final corrupt = File('${tempDir.path}/raw/garbage.flac')
            ..writeAsBytesSync(List<int>.filled(64, 0x13), flush: true);
          await expectLater(
            pipeline.complete(
              DownloadCompletionRequest(
                sourcePath: corrupt.path,
                source: 'soulseek',
                targetDir: libraryDir.path,
                requestedTier: FormatProfile.high,
              ),
            ),
            throwsA(
              isA<DownloadCompletionException>().having(
                (e) => e.code,
                'code',
                'unreadable_audio',
              ),
            ),
          );
          expect(corrupt.existsSync(), isTrue);
        },
      );
    },
  );
}
