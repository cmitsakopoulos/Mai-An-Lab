import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/convert/convert.dart';
import 'package:mai_an_lab/scan/tinytag.dart';
import 'package:mai_an_lab/sources/metadata_objects.dart';
import 'package:mai_an_lab/sources/tagger.dart';

String? _findTool(String name) {
  final dirs = [
    ...(Platform.environment['PATH'] ?? '').split(':'),
    '/opt/homebrew/bin',
    '/usr/local/bin',
  ];
  for (final d in dirs) {
    if (d.isEmpty) continue;
    final f = File('$d/$name');
    if (f.existsSync()) return f.path;
  }
  return null;
}

class _ProbeInfo {
  const _ProbeInfo({
    required this.codecName,
    required this.profile,
    required this.sampleRate,
    required this.channels,
    required this.durationMs,
  });

  final String codecName;
  final String profile;
  final int sampleRate;
  final int channels;
  final int durationMs;
}

Future<_ProbeInfo?> _probeAudio(String ffprobe, String path) async {
  final r = await Process.run(ffprobe, [
    '-v',
    'error',
    '-select_streams',
    'a:0',
    '-show_entries',
    'stream=codec_name,profile,sample_rate,channels,duration:format=duration',
    '-of',
    'json',
    path,
  ]);
  if (r.exitCode != 0) return null;
  final j = jsonDecode('${r.stdout}') as Map<String, Object?>;
  final streams = (j['streams'] as List?) ?? const [];
  if (streams.isEmpty) return null;
  final s = (streams.first as Map).cast<String, Object?>();
  final fmt = (j['format'] as Map?)?.cast<String, Object?>() ?? const {};
  final rawDur = s['duration'] ?? fmt['duration'];
  final durSec = double.tryParse('$rawDur') ?? 0;
  return _ProbeInfo(
    codecName: '${s['codec_name'] ?? ''}',
    profile: '${s['profile'] ?? ''}',
    sampleRate: int.tryParse('${s['sample_rate'] ?? ''}') ?? 0,
    channels: int.tryParse('${s['channels'] ?? ''}') ?? 0,
    durationMs: (durSec * 1000).round(),
  );
}

Future<bool> _decodesCleanly(String ffmpeg, String path) async {
  final r = await Process.run(ffmpeg, [
    '-v',
    'error',
    '-i',
    path,
    '-f',
    'null',
    '-',
  ]);
  return r.exitCode == 0 && '${r.stderr}'.trim().isEmpty;
}

/// Host fixture validation for Search 5.2 C3.
///
/// Uses real decodable FLAC/WAV audio fixtures encoded to AAC-LC (.m4a) via
/// host `ffmpeg` + `ffprobe` (and `mai_an_core`'s `TinyTag` / `tagFile`) to
/// exercise the full `Transcoder` staging, duration-tolerance (0.5 s),
/// decodability, tagging compatibility, and input-survival contract on host.
///
/// NOTE: Real Android `MediaCodec`/`MediaMuxer` execution and live
/// `BatteryManager` broadcasts require an Android emulator or Pixel hardware
/// and cannot run in macOS `flutter test`.
void main() {
  final ffmpeg = _findTool('ffmpeg');
  final ffprobe = _findTool('ffprobe');
  final skipReason = (ffmpeg == null || ffprobe == null)
      ? 'ffmpeg/ffprobe not installed on host'
      : null;

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('maian_convert_fixtures_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Future<File> makeFixture({
    required String name,
    required double seconds,
    int sampleRate = 44100,
    int channels = 2,
    String? sampleFmt,
  }) async {
    final path = '${tempDir.path}/$name';
    final layout = channels == 1 ? 'mono' : 'stereo';
    final r = await Process.run(ffmpeg!, [
      '-y',
      '-hide_banner',
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=$sampleRate:duration=$seconds',
      '-ac',
      '$channels',
      '-channel_layout',
      layout,
      if (sampleFmt != null) ...['-sample_fmt', sampleFmt],
      path,
    ]);
    if (r.exitCode != 0) {
      throw StateError('Failed to generate fixture $name: ${r.stderr}');
    }
    return File(path);
  }

  FakeTranscodeBackend makeHostFfmpegBackend({double? truncateOutputSeconds}) {
    return FakeTranscodeBackend(
      encoder:
          ({
            required jobId,
            required inputPath,
            required stagedPath,
            required kbps,
            required isCancelled,
            required emitProgress,
          }) async {
            emitProgress(0.05);
            final inProbe = await _probeAudio(ffprobe!, inputPath);
            if (inProbe == null || inProbe.durationMs <= 0) {
              return const FakeEncodedFile(
                inputDurationMs: 0,
                outputDurationMs: 0,
                decodable: false,
                failureCode: TranscodeErrorCode.codecError,
                failureReason: 'Input fixture is not decodable audio.',
              );
            }
            if (isCancelled()) {
              return FakeEncodedFile(
                inputDurationMs: inProbe.durationMs,
                outputDurationMs: 0,
                decodable: false,
              );
            }
            final targetRate = inProbe.sampleRate > 48000
                ? (inProbe.sampleRate % 44100 == 0 ? 44100 : 48000)
                : inProbe.sampleRate;
            final r = await Process.run(ffmpeg!, [
              '-y',
              '-hide_banner',
              '-loglevel',
              'error',
              '-i',
              inputPath,
              if (truncateOutputSeconds != null) ...[
                '-t',
                '$truncateOutputSeconds',
              ],
              '-vn',
              '-c:a',
              'aac',
              '-profile:a',
              'aac_low',
              '-b:a',
              '${kbps}k',
              '-ar',
              '$targetRate',
              '-ac',
              '${inProbe.channels.clamp(1, 2)}',
              '-f',
              'ipod',
              stagedPath,
            ]);
            emitProgress(0.95);
            if (r.exitCode != 0) {
              return FakeEncodedFile(
                inputDurationMs: inProbe.durationMs,
                outputDurationMs: 0,
                decodable: false,
                failureCode: TranscodeErrorCode.codecError,
                failureReason: 'ffmpeg encode failed: ${r.stderr}',
              );
            }
            final outProbe = await _probeAudio(ffprobe, stagedPath);
            return FakeEncodedFile(
              inputDurationMs: inProbe.durationMs,
              outputDurationMs: outProbe?.durationMs ?? 0,
              decodable: outProbe != null,
            );
          },
      verifier: (stagedPath) async {
        final okDecode = await _decodesCleanly(ffmpeg!, stagedPath);
        final probe = await _probeAudio(ffprobe!, stagedPath);
        if (!okDecode || probe == null || probe.codecName != 'aac') {
          return (
            decodable: false,
            durationMs: probe?.durationMs,
            reason: 'Staged file failed real AAC decode verification.',
          );
        }
        return (decodable: true, durationMs: probe.durationMs, reason: null);
      },
    );
  }

  test(
    'real 16-bit 44.1 kHz FLAC -> AAC-LC at 320/256/192 kbps decodes, matches duration <= 0.5 s, tags cleanly, and keeps input',
    () async {
      final flac = await makeFixture(
        name: 'cd_stereo.flac',
        seconds: 2.0,
        sampleRate: 44100,
        channels: 2,
      );
      final originalBytes = flac.readAsBytesSync();
      final transcoder = Transcoder(backend: makeHostFfmpegBackend());

      for (final kbps in [320, 256, 192]) {
        final outPath = '${tempDir.path}/cd_$kbps.m4a';
        final outcome = await transcoder.toAac(flac.path, outPath, kbps: kbps);

        expect(outcome.ok, isTrue, reason: 'kbps=$kbps failed: $outcome');
        expect(outcome.outputPath, outPath);
        expect(outcome.inputDurationMs, closeTo(2000, 50));
        expect(
          (outcome.durationMs! - outcome.inputDurationMs!).abs(),
          lessThanOrEqualTo(kTranscodeDurationToleranceMs),
        );

        final probe = await _probeAudio(ffprobe!, outPath);
        expect(probe, isNotNull);
        expect(probe!.codecName, 'aac');
        expect(probe.profile, contains('LC'));
        expect(probe.sampleRate, 44100);
        expect(probe.channels, 2);
        expect(await _decodesCleanly(ffmpeg!, outPath), isTrue);

        // Pure-Dart TinyTag + tagFile compatibility (C2 next stage).
        final beforeTag = TinyTag.get(outPath);
        final beforeDur = beforeTag.fields['duration'] as num?;
        expect(beforeDur, isNotNull);
        expect((beforeDur!.toDouble() * 1000).round(), closeTo(2000, 500));

        await tagFile(
          outPath,
          TrackMetadata(
            id: 'fixture-1',
            title: 'Fixture Tone',
            artist: 'Mai An Test',
            album: const AlbumMetadata(
              id: 'album-1',
              album: 'C3 Codec Verification',
              artist: 'Mai An Test',
              year: '2026',
              tracktotal: 1,
              disctotal: 1,
            ),
            tracknumber: 1,
            discnumber: 1,
          ),
        );
        final afterTag = TinyTag.get(outPath);
        expect(afterTag.fields['title'], 'Fixture Tone');
        expect(afterTag.fields['artist'], 'Mai An Test');
        expect(await _decodesCleanly(ffmpeg, outPath), isTrue);
      }

      // C3 must never delete or alter input.
      expect(flac.existsSync(), isTrue);
      expect(flac.readAsBytesSync(), orderedEquals(originalBytes));
    },
    skip: skipReason,
  );

  test(
    'real 24-bit 96 kHz Hi-Res FLAC and mono WAV transcode within 0.5 s tolerance',
    () async {
      final hiRes = await makeFixture(
        name: 'hires_96k.flac',
        seconds: 2.0,
        sampleRate: 96000,
        channels: 2,
        sampleFmt: 's32',
      );
      final mono = await makeFixture(
        name: 'mono_44k.wav',
        seconds: 1.5,
        sampleRate: 44100,
        channels: 1,
      );
      final transcoder = Transcoder(backend: makeHostFfmpegBackend());

      final hiOut = '${tempDir.path}/hires_out.m4a';
      final rHi = await transcoder.toAac(hiRes.path, hiOut, kbps: 320);
      expect(rHi.ok, isTrue, reason: '$rHi');
      final hiProbe = await _probeAudio(ffprobe!, hiOut);
      expect(hiProbe?.codecName, 'aac');
      expect(hiProbe?.sampleRate, 48000);
      expect(
        (rHi.durationMs! - rHi.inputDurationMs!).abs(),
        lessThanOrEqualTo(kTranscodeDurationToleranceMs),
      );

      final monoOut = '${tempDir.path}/mono_out.m4a';
      final rMono = await transcoder.toAac(mono.path, monoOut, kbps: 192);
      expect(rMono.ok, isTrue, reason: '$rMono');
      final monoProbe = await _probeAudio(ffprobe, monoOut);
      expect(monoProbe?.codecName, 'aac');
      expect(monoProbe?.channels, 1);
      expect(
        (rMono.durationMs! - rMono.inputDurationMs!).abs(),
        lessThanOrEqualTo(kTranscodeDurationToleranceMs),
      );
    },
    skip: skipReason,
  );

  test(
    'rejects truncated output (> 0.5 s drift) and corrupt input while preserving source files',
    () async {
      final flac = await makeFixture(name: 'full_3s.flac', seconds: 3.0);
      final flacBytes = flac.readAsBytesSync();

      // Truncated 1.0 s output vs 3.0 s input -> must fail duration check.
      final truncTranscoder = Transcoder(
        backend: makeHostFfmpegBackend(truncateOutputSeconds: 1.0),
      );
      final truncOut = '${tempDir.path}/trunc_out.m4a';
      final rTrunc = await truncTranscoder.toAac(flac.path, truncOut);
      expect(rTrunc.ok, isFalse);
      expect(rTrunc.code, TranscodeErrorCode.durationMismatch);
      expect(File(truncOut).existsSync(), isFalse);
      expect(flac.readAsBytesSync(), orderedEquals(flacBytes));

      // Corrupt non-audio input -> fails codec_error and survives untouched.
      final corrupt = File('${tempDir.path}/not_audio.flac')
        ..writeAsBytesSync(List<int>.generate(256, (i) => i ^ 0x5A), flush: true);
      final corruptBytes = corrupt.readAsBytesSync();
      final normalTranscoder = Transcoder(backend: makeHostFfmpegBackend());
      final corruptOut = '${tempDir.path}/corrupt_out.m4a';
      final rCorrupt = await normalTranscoder.toAac(corrupt.path, corruptOut);
      expect(rCorrupt.ok, isFalse);
      expect(rCorrupt.code, TranscodeErrorCode.codecError);
      expect(File(corruptOut).existsSync(), isFalse);
      expect(corrupt.readAsBytesSync(), orderedEquals(corruptBytes));
    },
    skip: skipReason,
  );
}
