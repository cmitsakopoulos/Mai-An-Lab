import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, KeepMode;
import 'package:mai_an_lab/convert/convert.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/companion_download.dart' show JobCancelled;
import 'package:mai_an_lab/downloads/completion_pipeline.dart';
import 'package:mai_an_lab/downloads/format_completion_adapter.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/scan/tinytag.dart';
import 'package:mai_an_lab/sources/metadata_objects.dart';
import 'package:mai_an_lab/sources/tagger.dart';
import 'package:mai_an_lab/sync/keep_here.dart';

/// Writes a real RFC 9639-compliant verbatim FLAC file (decodable by Apple
/// Core Audio, ffmpeg, and TinyTag) with optional Vorbis Comments and embedded
/// METADATA_BLOCK_PICTURE PNG artwork.
Uint8List buildSyntheticRealFlac({
  int sampleRate = 44100,
  int channels = 2,
  int bitsPerSample = 16,
  int blocks = 12,
  List<String> vorbisComments = const [],
  Uint8List? embeddedPng,
}) {
  const blockSize = 4096;
  final totalSamples = blocks * blockSize;
  final out = BytesBuilder(copy: false);
  out.add(ascii.encode('fLaC'));

  final extraBlocks = <(int type, Uint8List body)>[];
  if (vorbisComments.isNotEmpty) {
    final vc = BytesBuilder(copy: false);
    final vendor = utf8.encode('MaiAnTest');
    _addUint32LE(vc, vendor.length);
    vc.add(vendor);
    _addUint32LE(vc, vorbisComments.length);
    for (final comment in vorbisComments) {
      final bytes = utf8.encode(comment);
      _addUint32LE(vc, bytes.length);
      vc.add(bytes);
    }
    extraBlocks.add((4, vc.toBytes()));
  }
  if (embeddedPng != null) {
    final pic = BytesBuilder(copy: false);
    _addUint32BE(pic, 3); // Cover (front)
    final mime = ascii.encode('image/png');
    _addUint32BE(pic, mime.length);
    pic.add(mime);
    _addUint32BE(pic, 0); // description
    _addUint32BE(pic, 1); // width
    _addUint32BE(pic, 1); // height
    _addUint32BE(pic, 24); // depth
    _addUint32BE(pic, 0); // colors
    _addUint32BE(pic, embeddedPng.length);
    pic.add(embeddedPng);
    extraBlocks.add((6, pic.toBytes()));
  }

  // STREAMINFO block (type 0, 34 bytes)
  out.add([extraBlocks.isEmpty ? 0x80 : 0x00, 0x00, 0x00, 34]);
  final si = Uint8List(34);
  si[0] = (blockSize >> 8) & 0xFF;
  si[1] = blockSize & 0xFF;
  si[2] = (blockSize >> 8) & 0xFF;
  si[3] = blockSize & 0xFF;
  final packed =
      (sampleRate << 44) |
      ((channels - 1) << 41) |
      ((bitsPerSample - 1) << 36) |
      (totalSamples & 0xFFFFFFFFF);
  for (var i = 0; i < 8; i++) {
    si[10 + i] = (packed >> (56 - i * 8)) & 0xFF;
  }
  out.add(si);

  for (var i = 0; i < extraBlocks.length; i++) {
    final (type, body) = extraBlocks[i];
    final isLast = i == extraBlocks.length - 1;
    out.add([
      (isLast ? 0x80 : 0x00) | (type & 0x7F),
      (body.length >> 16) & 0xFF,
      (body.length >> 8) & 0xFF,
      body.length & 0xFF,
    ]);
    out.add(body);
  }

  final rateCode = switch (sampleRate) {
    44100 => 0x9,
    48000 => 0xA,
    88200 => 0x1,
    96000 => 0xB,
    _ => 0x9,
  };
  final bpsCode = bitsPerSample == 24 ? 0x6 : 0x4;
  final chCode = channels - 1;
  final scale = bitsPerSample == 24 ? 3500000.0 : 12000.0;
  final bytesPerSample = bitsPerSample ~/ 8;

  for (var b = 0; b < blocks; b++) {
    final frame = BytesBuilder(copy: false);
    frame.addByte(0xFF);
    frame.addByte(0xF8);
    frame.addByte((0xC << 4) | rateCode);
    frame.addByte((chCode << 4) | (bpsCode << 1));
    _addFlacUtf8Number(frame, b);
    final headerBytes = frame.toBytes();
    final full = BytesBuilder(copy: false)
      ..add(headerBytes)
      ..addByte(_flacCrc8(headerBytes));

    for (var ch = 0; ch < channels; ch++) {
      full.addByte(0x02); // verbatim subframe
      final freq = ch == 0 ? 440.0 : 554.37;
      for (var i = 0; i < blockSize; i++) {
        final idx = b * blockSize + i;
        final v = (math.sin(2.0 * math.pi * freq * idx / sampleRate) * scale)
            .round();
        if (bytesPerSample == 3) {
          full.addByte((v >> 16) & 0xFF);
          full.addByte((v >> 8) & 0xFF);
          full.addByte(v & 0xFF);
        } else {
          full.addByte((v >> 8) & 0xFF);
          full.addByte(v & 0xFF);
        }
      }
    }
    final frameNoCrc = full.toBytes();
    final crc16 = _flacCrc16(frameNoCrc);
    out.add(frameNoCrc);
    out.addByte((crc16 >> 8) & 0xFF);
    out.addByte(crc16 & 0xFF);
  }
  return out.toBytes();
}

/// Minimal valid MPEG-1 Layer 3 MP3 frames at a chosen constant bitrate (e.g.
/// 192, 256, 320 kbps) so TinyTag detects exact bitrate and duration.
Uint8List buildSyntheticMp3({int bitrateKbps = 256, int frames = 40}) {
  const bitrateIdxTable = {192: 0xB, 256: 0xD, 320: 0xE};
  final brIdx = bitrateIdxTable[bitrateKbps] ?? 0xD;
  // MPEG1 Layer 3, 44.1kHz (index 0), no padding: frameSize = 144 * br * 1000 / 44100
  final frameSize = (144 * bitrateKbps * 1000) ~/ 44100;
  final frame = Uint8List(frameSize);
  frame[0] = 0xFF;
  frame[1] = 0xFB; // MPEG1, Layer 3, no CRC
  frame[2] = (brIdx << 4) | 0x00; // bitrate index + 44.1kHz + no padding
  frame[3] = 0x00; // stereo
  final out = BytesBuilder(copy: false);
  for (var i = 0; i < frames; i++) {
    out.add(frame);
  }
  return out.toBytes();
}

void _addUint32LE(BytesBuilder b, int v) {
  b.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
}

void _addUint32BE(BytesBuilder b, int v) {
  b.add([(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF]);
}

void _addFlacUtf8Number(BytesBuilder b, int v) {
  if (v < 0x80) {
    b.addByte(v);
  } else if (v < 0x800) {
    b.addByte(0xC0 | (v >> 6));
    b.addByte(0x80 | (v & 0x3F));
  } else {
    b.addByte(0xE0 | (v >> 12));
    b.addByte(0x80 | ((v >> 6) & 0x3F));
    b.addByte(0x80 | (v & 0x3F));
  }
}

int _flacCrc8(Uint8List data) {
  var crc = 0;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 0x80) != 0 ? (((crc << 1) ^ 0x07) & 0xFF) : ((crc << 1) & 0xFF);
    }
  }
  return crc;
}

int _flacCrc16(Uint8List data) {
  var crc = 0;
  for (final byte in data) {
    crc ^= byte << 8;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 0x8000) != 0
          ? (((crc << 1) ^ 0x8005) & 0xFFFF)
          : ((crc << 1) & 0xFFFF);
    }
  }
  return crc;
}

final _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZsAAAAASUVORK5CYII=',
);

bool _hasAfconvert() => Platform.isMacOS && File('/usr/bin/afconvert').existsSync();

/// Builds a [FakeTranscodeBackend] that uses macOS Core Audio (`afconvert`)
/// when available so Dart tests exercise real Apple AAC-LC encoding, size
/// reduction, `TinyTag` parsing, and `tagFile` tagging/artwork embedding!
FakeTranscodeBackend _realCoreAudioOrFixtureBackend({
  Completer<void>? Function(FakeTranscodeCall call)? stageGate,
}) {
  final useAfconvert = _hasAfconvert();
  final fallbackFixture = File('test/goldens/tags/faststart.m4a').readAsBytesSync();
  return FakeTranscodeBackend(
    capabilitiesOverride: TranscodeCapabilities.forPlatform(
      isAndroid: false,
      isIOS: true,
    ),
    stageGate: stageGate,
    encoder: ({
      required jobId,
      required inputPath,
      required stagedPath,
      required kbps,
      required isCancelled,
      required emitProgress,
    }) async {
      emitProgress(0.25);
      final inTag = TinyTag.get(inputPath);
      final inMs = ((inTag.duration ?? 1.0) * 1000).round();
      if (isCancelled()) {
        return FakeEncodedFile(
          inputDurationMs: inMs,
          outputDurationMs: 0,
          decodable: false,
        );
      }
      if (useAfconvert) {
        final sr = inTag.samplerate ?? 44100;
        final targetSr = sr > 48000 ? (sr % 44100 == 0 ? 44100 : 48000) : sr;
        final proc = await Process.run('/usr/bin/afconvert', [
          '-f',
          'm4af',
          '-d',
          'aac@$targetSr',
          '-b',
          '${kbps * 1000}',
          inputPath,
          stagedPath,
        ]);
        if (proc.exitCode != 0) {
          return FakeEncodedFile(
            inputDurationMs: inMs,
            outputDurationMs: 0,
            decodable: false,
            failureCode: TranscodeErrorCode.codecError,
            failureReason: 'afconvert failed: ${proc.stderr}',
          );
        }
        emitProgress(0.95);
        final outTag = TinyTag.get(stagedPath);
        final outMs = ((outTag.duration ?? 0) * 1000).round();
        return FakeEncodedFile(
          inputDurationMs: inMs,
          outputDurationMs: outMs,
          decodable: outMs > 0,
        );
      }
      emitProgress(0.95);
      File(stagedPath).writeAsBytesSync(fallbackFixture, flush: true);
      return FakeEncodedFile(
        inputDurationMs: inMs,
        outputDurationMs: inMs,
        decodable: true,
      );
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory libraryDir;
  late LibraryRepository repo;
  late LibraryController library;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('maian_ios_fmt_test_');
    libraryDir = Directory('${tempDir.path}/Music')..createSync(recursive: true);
    repo = await LibraryRepository.open(
      '${tempDir.path}/library.db',
      writable: true,
    );
    library = LibraryController(
      () async => repo,
      libraryFolder: () async => libraryDir.path,
    );
    await library.load();
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      for (final e in tempDir.listSync(recursive: true)) {
        if (e is Directory) {
          await Process.run('chmod', ['755', e.path]);
        }
      }
    }
    await repo.close();
    library.dispose();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('iOS truthful format capabilities and MethodChannel contract', () {
    test('reports truthful iOS capabilities for Original, AAC bitrates and lossless choices', () {
      final ios = TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true);
      expect(ios.platform, 'ios');
      expect(ios.supportsAacLc, isTrue);
      expect(ios.aacBitratesKbps, {192, 256, 320});
      expect(ios.supportsFlacDecode, isTrue);
      expect(ios.supportsFlacEncode, isFalse);
      expect(ios.supportsAacVbr, isFalse);

      // Original and Hi-Res pass through with no constraint label.
      expect(ios.canEncodeLocally(FormatProfile.original), isFalse);
      expect(ios.canEncodeLocally(FormatProfile.hiRes), isFalse);
      expect(ios.localConstraintLabel(FormatProfile.original), isNull);
      expect(ios.localConstraintLabel(FormatProfile.hiRes), isNull);

      // Supported AAC bitrates encode locally with no constraint.
      for (final p in [FormatProfile.high, FormatProfile.aac256, FormatProfile.aac192]) {
        expect(ios.canEncodeLocally(p), isTrue);
        expect(ios.localConstraintLabel(p), isNull);
        expect(ios.libraryConversionWhy(p, hasHost: false), isNull);
        expect(ios.deviceOptionSubtitle(p), p.subtitle);
      }

      // CD (16-bit FLAC) is selectable for Companion sync, never silently relabeled locally.
      expect(ios.supportsDeviceFormat(FormatProfile.cd), isTrue);
      expect(ios.canEncodeLocally(FormatProfile.cd), isFalse);
      expect(ios.localConstraintLabel(FormatProfile.cd), contains('iPhone'));
      expect(ios.deviceOptionSubtitle(FormatProfile.cd), contains('Companion'));
      expect(
        ios.libraryConversionWhy(FormatProfile.cd, hasHost: false),
        contains('Companion'),
      );
      expect(ios.libraryConversionWhy(FormatProfile.cd, hasHost: true), isNull);
      expect(ios.localSkipNote(FormatProfile.cd), contains('Companion'));

      // AAC VBR stays computer-only.
      expect(ios.canEncodeLocally(FormatProfile.aacVbr), isFalse);
      expect(ios.localConstraintLabel(FormatProfile.aacVbr), 'Available on a computer');
    });

    test('queries runtime capabilities over mai_an/transcode channel', () async {
      const channel = MethodChannel(kTranscodeChannelName);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'capabilities') {
              return {
                'platform': 'ios',
                'supportsAacLc': true,
                'aacBitratesKbps': [192, 256, 320],
                'supportsAacVbr': false,
                'supportsFlacDecode': true,
                'supportsFlacEncode': false,
                'supportsAlacEncode': true,
                'maxAacSampleRate': 48000,
                'flacEncodeConstraint':
                    'iOS AudioToolbox decodes FLAC natively but does not provide a FLAC encoder.',
              };
            }
            return null;
          });

      final transcoder = Transcoder(
        backend: MethodChannelTranscodeBackend(
          channel: channel,
          isSupportedOverride: true,
        ),
      );
      final caps = await transcoder.capabilities();
      expect(caps.platform, 'ios');
      expect(caps.supportsAacLc, isTrue);
      expect(caps.aacBitratesKbps, {192, 256, 320});
      expect(caps.supportsFlacDecode, isTrue);
      expect(caps.supportsFlacEncode, isFalse);
      expect(caps.supportsAlacEncode, isTrue);
      expect(caps.flacEncodeConstraint, contains('AudioToolbox'));
    });
  });

  group('FormatCompletionAdapter: synthetic real FLACs, tags, artwork, size & identity', () {
    test('Soulseek track conversion across AAC 320/256/192 reduces stored bytes, preserves tags/artwork and confirmed identity', () async {
      final prefs = <String, Object?>{};
      final keepHere = KeepHere(
        (k) => prefs[k],
        (k, v) async => prefs[k] = v,
      );
      final backend = _realCoreAudioOrFixtureBackend();
      final adapter = FormatCompletionAdapter(
        transcoder: Transcoder(backend: backend),
        deviceFormat: () => keepHere.format,
        catalogueInsert: library.catalogueTracks,
        isPhone: true,
        capabilities: TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true),
      );

      final sizesByFormat = <FormatProfile, int>{};

      // Mirror at lower res (5.3 H2): the only choice that converts.
      await keepHere.setMode(KeepMode.all);
      for (final format in [FormatProfile.high, FormatProfile.aac256, FormatProfile.aac192]) {
        await keepHere.setFormat(format);
        final srcDir = Directory('${tempDir.path}/slsk_${format.wire}')
          ..createSync(recursive: true);
        final flacPath = '${srcDir.path}/01 - 15 Step.flac';
        File(flacPath).writeAsBytesSync(
          buildSyntheticRealFlac(
            sampleRate: 44100,
            channels: 2,
            bitsPerSample: 16,
            blocks: 16,
            vorbisComments: const [
              'TITLE=15 Step',
              'ARTIST=Radiohead',
              'ALBUM=In Rainbows',
              'TRACKNUMBER=01',
              'DATE=2007',
            ],
            embeddedPng: _tinyPng,
          ),
          flush: true,
        );
        final flacBytes = File(flacPath).lengthSync();

        final identity = ConfirmedSourceIdentity(
          source: 'soulseek',
          peer: 'tone_archive',
          remotePath: r'@@music\Radiohead\In Rainbows (2007)\01 - 15 Step.flac',
          expectedSizeBytes: flacBytes,
        );

        final outDir = Directory('${libraryDir.path}/${format.wire}')
          ..createSync(recursive: true);
        final outcome = await adapter.completeSoulseekTrack(
          sourcePath: flacPath,
          targetDir: outDir.path,
          identity: identity,
        );

        expect(outcome.converted, isTrue);
        expect(outcome.appliedFormat, format);
        expect(outcome.catalogued, isTrue);
        expect(outcome.sourceRemoved, isTrue);
        expect(outcome.sourceIdentity, identity);
        expect(outcome.inputBytes, flacBytes);
        expect(outcome.outputBytes, greaterThan(0));
        expect(outcome.outputBytes, lessThan(outcome.inputBytes));
        expect(outcome.bytesSaved, greaterThan(0));
        expect(File(flacPath).existsSync(), isFalse);
        expect(File(outcome.finalPath).existsSync(), isTrue);
        expect(outcome.finalPath.endsWith('.m4a'), isTrue);

        // Verify tags + embedded artwork round-trip via TinyTag & MP4 covr atom.
        final tag = TinyTag.get(outcome.finalPath);
        expect(tag.title, '15 Step');
        expect(tag.artist, 'Radiohead');
        expect(tag.album, 'In Rainbows');
        expect(tag.year, '2007');
        expect(tag.track, 1);
        expect((tag.duration ?? 0), greaterThan(_hasAfconvert() ? 1.0 : 0));
        expect(
          latin1.decode(File(outcome.finalPath).readAsBytesSync(), allowInvalid: true),
          contains('covr'),
        );
        sizesByFormat[format] = outcome.outputBytes;
      }

      if (_hasAfconvert()) {
        expect(sizesByFormat[FormatProfile.high]!, greaterThan(sizesByFormat[FormatProfile.aac256]!));
        expect(sizesByFormat[FormatProfile.aac256]!, greaterThan(sizesByFormat[FormatProfile.aac192]!));
      }
    });

    test('Original, Hi-Res and CD choices never upscale or silently relabel 24-bit FLAC on iOS', () async {
      final notes = <String>[];
      final backend = _realCoreAudioOrFixtureBackend();
      final adapter = FormatCompletionAdapter(
        transcoder: Transcoder(backend: backend),
        catalogueInsert: library.catalogueTracks,
        isPhone: true,
        capabilities: TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true),
        onConversionNote: notes.add,
      );

      // 1. 24-bit 96 kHz FLAC under CD on iOS -> kept lossless as-is with truthful iPhone note.
      final hiResFlac = File('${tempDir.path}/hires_cd.flac')
        ..writeAsBytesSync(
          buildSyntheticRealFlac(
            sampleRate: 96000,
            channels: 2,
            bitsPerSample: 24,
            blocks: 12,
            vorbisComments: const ['TITLE=HiRes Track', 'ARTIST=Artist', 'ALBUM=HiRes'],
          ),
          flush: true,
        );
      final hiResSize = hiResFlac.lengthSync();
      final cdOutcome = await adapter.completeSoulseekTrack(
        sourcePath: hiResFlac.path,
        targetDir: '${libraryDir.path}/cd_out',
        identity: ConfirmedSourceIdentity(
          source: 'soulseek',
          peer: 'hires_peer',
          remotePath: r'@@music\Artist\HiRes\01 - HiRes Track.flac',
          expectedSizeBytes: hiResSize,
        ),
        deviceFormat: FormatProfile.cd,
      );
      expect(cdOutcome.converted, isFalse);
      expect(cdOutcome.appliedFormat, FormatProfile.original);
      expect(cdOutcome.finalPath.endsWith('.flac'), isTrue);
      expect(cdOutcome.conversionNote, contains('Companion'));
      expect(notes.last, contains('Companion'));
      expect(backend.calls, isEmpty);

      // Verify bytes are genuinely still 24-bit / 96 kHz FLAC, never relabeled.
      final keptTag = TinyTag.get(cdOutcome.finalPath);
      expect(keptTag.bitdepth, 24);
      expect(keptTag.samplerate, 96000);
      expect(keptTag.isLossless, isTrue);

      // 2. 16-bit 44.1 kHz FLAC under CD -> kept as-is with no error note.
      final cdFlac = File('${tempDir.path}/already_cd.flac')
        ..writeAsBytesSync(
          buildSyntheticRealFlac(
            sampleRate: 44100,
            channels: 2,
            bitsPerSample: 16,
            blocks: 12,
            vorbisComments: const ['TITLE=CD Track', 'ARTIST=Artist', 'ALBUM=CD'],
          ),
          flush: true,
        );
      final alreadyCd = await adapter.completeSoulseekTrack(
        sourcePath: cdFlac.path,
        targetDir: '${libraryDir.path}/cd_exact',
        identity: const ConfirmedSourceIdentity(
          source: 'soulseek',
          peer: 'cd_peer',
          remotePath: r'@@music\Artist\CD\01 - CD Track.flac',
        ),
        deviceFormat: FormatProfile.cd,
      );
      expect(alreadyCd.converted, isFalse);
      expect(alreadyCd.conversionNote, isNull);
      expect(alreadyCd.finalPath.endsWith('.flac'), isTrue);

      // 3. Smaller lossy original (256 kbps MP3) under High (AAC 320) -> NOT upscaled or re-encoded!
      final mp3256 = File('${tempDir.path}/small_256.mp3')
        ..writeAsBytesSync(buildSyntheticMp3(bitrateKbps: 256), flush: true);
      final mp3Outcome = await adapter.completeSoulseekTrack(
        sourcePath: mp3256.path,
        targetDir: '${libraryDir.path}/mp3_keep',
        identity: const ConfirmedSourceIdentity(
          source: 'soulseek',
          peer: 'mp3_peer',
          remotePath: r'@@music\Artist\Single\01 - Lossy.mp3',
        ),
        deviceFormat: FormatProfile.high,
      );
      expect(mp3Outcome.converted, isFalse);
      expect(mp3Outcome.appliedFormat, FormatProfile.original);
      expect(mp3Outcome.finalPath.endsWith('.mp3'), isTrue);
      expect(backend.calls, isEmpty);
    });

    test('Album completion reduces aggregate size, preserves per-track identity and passes non-audio through', () async {
      final backend = _realCoreAudioOrFixtureBackend();
      final adapter = FormatCompletionAdapter(
        transcoder: Transcoder(backend: backend),
        deviceFormat: () => FormatProfile.aac256,
        catalogueInsert: library.catalogueTracks,
        isPhone: true,
        capabilities: TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true),
      );

      final albumSrcDir = Directory('${tempDir.path}/album_src')..createSync();
      File('${albumSrcDir.path}/cover.png').writeAsBytesSync(_tinyPng, flush: true);
      final inputs = <AlbumTrackCompletionInput>[];
      for (var i = 1; i <= 3; i++) {
        final p = '${albumSrcDir.path}/0$i - Track $i.flac';
        File(p).writeAsBytesSync(
          buildSyntheticRealFlac(
            sampleRate: 44100,
            channels: 2,
            bitsPerSample: 16,
            blocks: 12,
            vorbisComments: [
              'TITLE=Track $i',
              'ARTIST=Test Band',
              'ALBUM=Test Album',
              'TRACKNUMBER=0$i',
            ],
          ),
          flush: true,
        );
        inputs.add(
          AlbumTrackCompletionInput(
            sourcePath: p,
            identity: ConfirmedSourceIdentity(
              source: 'soulseek',
              peer: 'album_peer',
              remotePath: '@@music\\Test Band\\Test Album\\0$i - Track $i.flac',
              expectedSizeBytes: File(p).lengthSync(),
            ),
          ),
        );
      }

      final albumResult = await adapter.completeSoulseekAlbum(
        tracks: inputs,
        targetDir: '${libraryDir.path}/Test Album',
      );
      expect(albumResult.tracks, hasLength(3));
      expect(albumResult.convertedCount, 3);
      expect(albumResult.totalOutputBytes, lessThan(albumResult.totalInputBytes));
      expect(albumResult.totalBytesSaved, greaterThan(0));
      for (var i = 0; i < 3; i++) {
        expect(albumResult.tracks[i].sourceIdentity, inputs[i].identity);
        expect(albumResult.tracks[i].appliedFormat, FormatProfile.aac256);
        expect(albumResult.tracks[i].catalogued, isTrue);
      }

      // Non-audio Soulseek file passes through untouched.
      final booklet = File('${albumSrcDir.path}/booklet.pdf')
        ..writeAsStringSync('%PDF-1.4 sample', flush: true);
      final passThrough = await adapter.completeSoulseekTrack(
        sourcePath: booklet.path,
        targetDir: '${libraryDir.path}/Test Album',
        identity: const ConfirmedSourceIdentity(
          source: 'soulseek',
          peer: 'album_peer',
          remotePath: r'@@music\Test Band\Test Album\booklet.pdf',
        ),
      );
      expect(passThrough.nonAudioPassThrough, isTrue);
      expect(passThrough.converted, isFalse);
      expect(passThrough.finalPath, booklet.path);
      expect(booklet.readAsStringSync(), '%PDF-1.4 sample');
    });

    test('Companion conversion reduces transferred bytes and avoids redundant iPhone re-encode', () async {
      final backend = _realCoreAudioOrFixtureBackend();
      final adapter = FormatCompletionAdapter(
        transcoder: Transcoder(backend: backend),
        deviceFormat: () => FormatProfile.aac256,
        catalogueInsert: library.catalogueTracks,
        isPhone: true,
        capabilities: TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true),
      );

      final macFlac = File('${tempDir.path}/mac_original.flac')
        ..writeAsBytesSync(
          buildSyntheticRealFlac(
            sampleRate: 44100,
            channels: 2,
            bitsPerSample: 16,
            blocks: 16,
            vorbisComments: const ['TITLE=Synced Song', 'ARTIST=Mac', 'ALBUM=Sync'],
          ),
          flush: true,
        );
      final originalFlacBytes = macFlac.lengthSync();

      // Simulate Companion pre-converting to AAC 256 before HTTP transfer.
      final transferredM4a = File('${tempDir.path}/received_from_mac.m4a');
      if (_hasAfconvert()) {
        final proc = await Process.run('/usr/bin/afconvert', [
          '-f',
          'm4af',
          '-d',
          'aac@44100',
          '-b',
          '256000',
          macFlac.path,
          transferredM4a.path,
        ]);
        expect(proc.exitCode, 0);
      } else {
        transferredM4a.writeAsBytesSync(
          File('test/goldens/tags/faststart.m4a').readAsBytesSync(),
          flush: true,
        );
      }
      await tagFile(
        transferredM4a.path,
        const TrackMetadata(
          id: 'c1',
          title: 'Synced Song',
          artist: 'Mac',
          album: AlbumMetadata(
            id: 'a1',
            album: 'Sync',
            artist: 'Mac',
            year: '2026',
            tracktotal: 1,
            disctotal: 1,
          ),
          tracknumber: 1,
          discnumber: 1,
        ),
      );
      final transferredBytes = transferredM4a.lengthSync();
      expect(
        transferredBytes,
        lessThan(originalFlacBytes),
        reason: 'Companion conversion must reduce bytes transferred to the iPhone',
      );

      final outcome = await adapter.completeCompanionTransfer(
        sourcePath: transferredM4a.path,
        targetDir: '${libraryDir.path}/Companion',
        identity: const ConfirmedSourceIdentity(
          source: 'companion',
          songUid: 'song-uid-companion-1',
        ),
        requestedFormat: FormatProfile.aac256,
        senderFormat: FormatProfile.aac256,
      );
      expect(outcome.converted, isFalse, reason: 'Already converted by Companion; no double encode');
      expect(outcome.catalogued, isTrue);
      expect(backend.calls, isEmpty);
    });

    test('preserves original on cancellation, disk failure, catalogue failure and C7 last-lossless-copy refusal', () async {
      final rawFlac = File('${tempDir.path}/keep_safe.flac')
        ..writeAsBytesSync(
          buildSyntheticRealFlac(
            sampleRate: 44100,
            channels: 2,
            bitsPerSample: 16,
            blocks: 12,
            vorbisComments: const ['TITLE=Safe Track', 'ARTIST=Artist', 'ALBUM=Alb'],
          ),
          flush: true,
        );
      final rawBytes = rawFlac.readAsBytesSync();

      // 1. Mid-flight cancellation preserves original.
      final gate = Completer<void>();
      final cancelBackend = _realCoreAudioOrFixtureBackend(stageGate: (_) => gate);
      final cancelAdapter = FormatCompletionAdapter(
        transcoder: Transcoder(backend: cancelBackend),
        deviceFormat: () => FormatProfile.high,
        catalogueInsert: library.catalogueTracks,
        isPhone: true,
        capabilities: TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true),
      );
      final token = TranscodeCancel();
      final pending = cancelAdapter.completeSoulseekTrack(
        sourcePath: rawFlac.path,
        targetDir: '${libraryDir.path}/cancel_target',
        identity: const ConfirmedSourceIdentity(source: 'soulseek', peer: 'p1'),
        cancel: token,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      token.cancel();
      await expectLater(pending, throwsA(isA<JobCancelled>()));
      expect(rawFlac.existsSync(), isTrue);
      expect(rawFlac.readAsBytesSync(), rawBytes);

      // 2. Catalogue failure rolls back published file and preserves original.
      final catFailAdapter = FormatCompletionAdapter(
        transcoder: Transcoder(backend: _realCoreAudioOrFixtureBackend()),
        deviceFormat: () => FormatProfile.high,
        catalogueInsert: (_) async => false,
        isPhone: true,
        capabilities: TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true),
      );
      final catOutDir = Directory('${libraryDir.path}/cat_fail')..createSync();
      await expectLater(
        catFailAdapter.completeSoulseekTrack(
          sourcePath: rawFlac.path,
          targetDir: catOutDir.path,
          identity: const ConfirmedSourceIdentity(source: 'soulseek', peer: 'p1'),
        ),
        throwsA(
          isA<DownloadCompletionException>().having(
            (e) => e.code,
            'code',
            'catalogue_failed',
          ),
        ),
      );
      expect(rawFlac.existsSync(), isTrue);
      expect(rawFlac.readAsBytesSync(), rawBytes);
      expect(catOutDir.listSync(), isEmpty);

      // 3. Disk failure (read-only target dir) preserves original.
      final roDir = Directory('${libraryDir.path}/readonly_target')..createSync();
      await Process.run('chmod', ['555', roDir.path]);
      final diskAdapter = FormatCompletionAdapter(
        transcoder: Transcoder(backend: _realCoreAudioOrFixtureBackend()),
        deviceFormat: () => FormatProfile.high,
        catalogueInsert: library.catalogueTracks,
        isPhone: true,
        capabilities: TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true),
      );
      await expectLater(
        diskAdapter.completeSoulseekTrack(
          sourcePath: rawFlac.path,
          targetDir: roDir.path,
          identity: const ConfirmedSourceIdentity(source: 'soulseek', peer: 'p1'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      await Process.run('chmod', ['755', roDir.path]);
      expect(rawFlac.existsSync(), isTrue);
      expect(rawFlac.readAsBytesSync(), rawBytes);

      // 4. Library conversion enforces C7 last-lossless-copy rule.
      final libFlac = File('${libraryDir.path}/OnlyLossless.flac')
        ..writeAsBytesSync(rawBytes, flush: true);
      final okAdapter = FormatCompletionAdapter(
        transcoder: Transcoder(backend: _realCoreAudioOrFixtureBackend()),
        catalogueInsert: library.catalogueTracks,
        isPhone: true,
        capabilities: TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true),
      );
      await okAdapter.completeCompanionTransfer(
        sourcePath: libFlac.path,
        targetDir: libraryDir.path,
        identity: const ConfirmedSourceIdentity(source: 'companion'),
        alreadyPresent: true,
      );
      final songUid = (await repo.songUidAt(libFlac.path))!;

      await expectLater(
        okAdapter.convertLibraryCopy(
          sourcePath: libFlac.path,
          targetFormat: FormatProfile.aac256,
          identity: ConfirmedSourceIdentity(source: 'library', songUid: songUid),
          replaceCopy: (output, input) => repo.replaceConverted(
            songUid,
            libFlac.path,
            output,
            losslessToLossy: input.lossless,
            allowLast: false,
          ),
        ),
        throwsStateError,
      );
      expect(libFlac.existsSync(), isTrue);
      expect(libFlac.readAsBytesSync(), rawBytes);
      expect(await repo.songUidAt(libFlac.path), songUid);

      final replaced = await okAdapter.convertLibraryCopy(
        sourcePath: libFlac.path,
        targetFormat: FormatProfile.aac256,
        identity: ConfirmedSourceIdentity(source: 'library', songUid: songUid),
        replaceCopy: (output, input) => repo.replaceConverted(
          songUid,
          libFlac.path,
          output,
          losslessToLossy: input.lossless,
          allowLast: true,
        ),
      );
      expect(replaced.converted, isTrue);
      expect(replaced.appliedFormat, FormatProfile.aac256);
      expect(replaced.bytesSaved, greaterThan(0));
      expect(libFlac.existsSync(), isFalse);
      expect(await repo.songUidAt(replaced.finalPath), songUid);
    });
  });
}
