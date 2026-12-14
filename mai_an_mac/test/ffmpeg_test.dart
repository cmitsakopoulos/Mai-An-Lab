import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/ffmpeg.dart';

void main() {
  group('Quality and FormatProfile mapping', () {
    test('preserves all existing Quality wire keys and adds flac16', () {
      expect(Quality.original.wire, 'original');
      expect(Quality.flac16.wire, 'flac_16');
      expect(Quality.aacVbrMax.wire, 'aac_vbr_max');
      expect(Quality.aac320.wire, 'aac_320k');
      expect(Quality.aac256.wire, 'aac_256k');
      expect(Quality.aac192.wire, 'aac_192k');

      expect(Quality.original.extension, isNull);
      expect(Quality.flac16.extension, 'flac');
      expect(Quality.aac320.extension, 'm4a');
      expect(Quality.aac256.extension, 'm4a');
      expect(Quality.aac192.extension, 'm4a');
      expect(Quality.aacVbrMax.extension, 'm4a');
    });

    test(
      'parse accepts wire keys, download tier keys and unknown fallback',
      () {
        expect(Quality.parse('original'), Quality.original);
        expect(Quality.parse('flac_16'), Quality.flac16);
        expect(Quality.parse('cd'), Quality.flac16);
        expect(Quality.parse('aac_320k'), Quality.aac320);
        expect(Quality.parse('mp3'), Quality.aac320);
        expect(Quality.parse('high'), Quality.aac320);
        expect(Quality.parse('aac_256k'), Quality.aac256);
        expect(Quality.parse('aac_192k'), Quality.aac192);
        expect(Quality.parse('aac_vbr_max'), Quality.aacVbrMax);
        expect(Quality.parse('hires'), Quality.original);
        expect(Quality.parse(null), Quality.original);
        expect(Quality.parse(''), Quality.original);
        expect(Quality.parse('not_a_profile'), Quality.original);
      },
    );

    test('fromProfile maps every FormatProfile cleanly', () {
      expect(Quality.fromProfile(FormatProfile.original), Quality.original);
      expect(Quality.fromProfile(FormatProfile.hiRes), Quality.original);
      expect(Quality.fromProfile(FormatProfile.cd), Quality.flac16);
      expect(Quality.fromProfile(FormatProfile.high), Quality.aac320);
      expect(Quality.fromProfile(FormatProfile.aac256), Quality.aac256);
      expect(Quality.fromProfile(FormatProfile.aac192), Quality.aac192);
      expect(Quality.fromProfile(FormatProfile.aacVbr), Quality.aacVbrMax);
    });
  });

  group('host conversion with real ffmpeg', () {
    Ffmpeg? ff;
    late Directory tmp;
    late String hiResFlac;
    const sourceDurationSeconds = 3.0;

    setUpAll(() async {
      ff = await Ffmpeg.find();
      tmp = Directory.systemTemp.createTempSync('maian_ffmpeg_c4_');
      if (ff == null) return;

      // Generated nonpersonal cover art + 24-bit/96kHz stereo pink-noise FLAC.
      final cover = '${tmp.path}/cover.jpg';
      final art = await Process.run(ff!.path, [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=c=navy:s=160x160',
        '-frames:v',
        '1',
        cover,
      ]);
      expect(art.exitCode, 0, reason: '${art.stderr}');

      hiResFlac = '${tmp.path}/synthetic_hi_res.flac';
      final gen = await Process.run(ff!.path, [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'anoisesrc=d=$sourceDurationSeconds:c=pink:r=96000:a=0.25:s=52[a];'
            'anoisesrc=d=$sourceDurationSeconds:c=pink:r=96000:a=0.25:s=53[b];'
            '[a][b]amerge=inputs=2',
        '-i',
        cover,
        '-map',
        '0:a:0',
        '-map',
        '1:v:0',
        '-ac',
        '2',
        '-c:a',
        'flac',
        '-sample_fmt',
        's32',
        '-bits_per_raw_sample',
        '24',
        '-c:v',
        'copy',
        '-disposition:v:0',
        'attached_pic',
        '-metadata',
        'title=Synthetic Tone',
        '-metadata',
        'artist=Test Generator',
        hiResFlac,
      ]);
      expect(gen.exitCode, 0, reason: '${gen.stderr}');
    });

    tearDownAll(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Future<bool> hasAttachedPic(String filePath) async {
      final r = await Process.run(ff!.probe!, [
        '-v',
        'error',
        '-select_streams',
        'v:0',
        '-show_entries',
        'stream=codec_type',
        '-of',
        'csv=p=0',
        filePath,
      ]);
      return r.exitCode == 0 && '${r.stdout}'.trim() == 'video';
    }

    test('probes generated 24-bit 96 kHz source accurately', () async {
      if (ff == null || ff!.probe == null) return markTestSkipped('no ffmpeg');
      final p = await ff!.probeAudio(hiResFlac);
      expect(p, isNotNull);
      expect(p!.codec, 'flac');
      expect(p.bitDepth, 24);
      expect(p.sampleRate, 96000);
      expect(p.channels, 2);
      expect(p.durationSeconds, closeTo(sourceDurationSeconds, 0.05));

      final q = p.toAudioQuality(hiResFlac);
      expect(q.lossless, isTrue);
      expect(q.hiRes, isTrue);
      expect(q.label, 'FLAC 24/96');
    });

    test(
      'CD profile converts 24/96 FLAC to verified 16-bit 44.1 kHz FLAC',
      () async {
        if (ff == null || ff!.probe == null)
          return markTestSkipped('no ffmpeg');
        final cache = Directory('${tmp.path}/cache_cd')..createSync();
        final out = await ff!.transcode(
          hiResFlac,
          Quality.flac16,
          cache,
          'cdtest01',
        );
        expect(out, endsWith('.transcode_flac_16.flac'));
        expect(File(out).existsSync(), isTrue);

        final p = await ff!.probeAudio(out);
        expect(p, isNotNull);
        expect(p!.codec, 'flac');
        expect(p.bitDepth, 16);
        expect(p.sampleRate, 44100);
        expect(p.channels, 2);
        expect(p.durationSeconds, closeTo(sourceDurationSeconds, 0.5));

        final q = p.toAudioQuality(out);
        expect(q.lossless, isTrue);
        expect(q.hiRes, isFalse);
        expect(q.label, 'FLAC 16/44.1');

        final tags = await ff!.tags(out);
        expect(tags['title'], 'Synthetic Tone');
        expect(tags['artist'], 'Test Generator');
        expect(await hasAttachedPic(out), isTrue);

        // Cache hit reuses existing file without re-encoding.
        final firstMtime = File(out).lastModifiedSync();
        final second = await ff!.transcode(
          hiResFlac,
          Quality.flac16,
          cache,
          'cdtest01',
        );
        expect(second, out);
        expect(File(second).lastModifiedSync(), firstMtime);

        // No leftover temporary .part files in cache.
        final leftovers = cache
            .listSync()
            .where((e) => e.path.contains('.part.'))
            .toList();
        expect(leftovers, isEmpty);
      },
    );

    test(
      'AAC profiles produce valid M4A with expected bitrate, rate and duration',
      () async {
        if (ff == null || ff!.probe == null)
          return markTestSkipped('no ffmpeg');
        final cache = Directory('${tmp.path}/cache_aac')..createSync();

        Future<AudioProbe> runAndCheck(Quality q) async {
          final out = await ff!.transcode(hiResFlac, q, cache, 'aactest1');
          expect(out, endsWith('.transcode_${q.wire}.m4a'));
          final bytes = File(out).readAsBytesSync();
          expect(utf8.decode(bytes.sublist(4, 8)), 'ftyp');

          final p = await ff!.probeAudio(out);
          expect(p, isNotNull, reason: q.wire);
          expect(p!.codec, 'aac', reason: q.wire);
          expect(p.sampleRate, 48000, reason: '96 kHz capped to 48 kHz');
          expect(
            p.durationSeconds,
            closeTo(sourceDurationSeconds, 0.5),
            reason: q.wire,
          );
          expect(p.bitRateKbps, isNotNull, reason: q.wire);
          return p;
        }

        final p320 = await runAndCheck(Quality.aac320);
        final p256 = await runAndCheck(Quality.aac256);
        final p192 = await runAndCheck(Quality.aac192);
        final pVbr = await runAndCheck(Quality.aacVbrMax);

        expect(p320.bitRateKbps, inInclusiveRange(270, 370));
        expect(p256.bitRateKbps, inInclusiveRange(215, 295));
        expect(p192.bitRateKbps, inInclusiveRange(155, 230));
        expect(p320.bitRateKbps!, greaterThan(p256.bitRateKbps!));
        expect(p256.bitRateKbps!, greaterThan(p192.bitRateKbps!));
        expect(pVbr.bitRateKbps!, greaterThan(120));

        final leftovers = cache
            .listSync()
            .where((e) => e.path.contains('.part.'))
            .toList();
        expect(leftovers, isEmpty);
      },
    );

    test(
      'native aac encoder fallback path works for High and AAC VBR',
      () async {
        if (ff == null || ff!.probe == null)
          return markTestSkipped('no ffmpeg');
        final nativeFfmpeg = Ffmpeg.forExecutable(
          ff!.path,
          probe: ff!.probe,
          hasAacAt: false,
        );
        final outVbr = '${tmp.path}/native_vbr.m4a';
        await nativeFfmpeg.convert(hiResFlac, FormatProfile.aacVbr, outVbr);
        final p = await nativeFfmpeg.probeAudio(outVbr);
        expect(p, isNotNull);
        expect(p!.codec, 'aac');
        expect(p.sampleRate, 48000);
        expect(p.durationSeconds, closeTo(sourceDurationSeconds, 0.5));
        expect(p.bitRateKbps, inInclusiveRange(260, 370));
      },
    );

    test(
      'original and hiRes return source unchanged without writing output',
      () async {
        if (ff == null) return markTestSkipped('no ffmpeg');
        final outDir = Directory('${tmp.path}/noop')..createSync();
        expect(
          await ff!.transcode(hiResFlac, Quality.original, outDir, 'noop'),
          hiResFlac,
        );
        expect(
          await ff!.convert(
            hiResFlac,
            FormatProfile.original,
            '${outDir.path}/should_not_exist.flac',
          ),
          hiResFlac,
        );
        expect(
          await ff!.convert(
            hiResFlac,
            FormatProfile.hiRes,
            '${outDir.path}/should_not_exist_hires.flac',
          ),
          hiResFlac,
        );
        expect(outDir.listSync(), isEmpty);
      },
    );

    test(
      'corrupt or missing input fails loudly and leaves no output behind',
      () async {
        if (ff == null) return markTestSkipped('no ffmpeg');
        final badSrc = File('${tmp.path}/corrupt.flac')
          ..writeAsStringSync('not valid audio data');
        final outDir = Directory('${tmp.path}/fail_clean')..createSync();

        final cdOut = '${outDir.path}/bad.flac';
        await expectLater(
          ff!.convert(badSrc.path, FormatProfile.cd, cdOut),
          throwsStateError,
        );
        expect(File(cdOut).existsSync(), isFalse);
        expect(outDir.listSync(), isEmpty);

        final aacOut = '${outDir.path}/bad.m4a';
        await expectLater(
          ff!.convert(badSrc.path, FormatProfile.high, aacOut),
          throwsStateError,
        );
        expect(File(aacOut).existsSync(), isFalse);
        expect(outDir.listSync(), isEmpty);

        // Missing source also fails cleanly without touching destination.
        await expectLater(
          ff!.convert(
            '${tmp.path}/does_not_exist.flac',
            FormatProfile.cd,
            cdOut,
          ),
          throwsStateError,
        );
        expect(outDir.listSync(), isEmpty);

        // An existing valid output at destination is preserved on failure.
        final existing = File('${outDir.path}/existing.flac')
          ..writeAsStringSync('valid-sentinel');
        await expectLater(
          ff!.convert(badSrc.path, FormatProfile.cd, existing.path),
          throwsStateError,
        );
        expect(existing.readAsStringSync(), 'valid-sentinel');
        expect(
          outDir.listSync().where((e) => e.path.contains('.part.')),
          isEmpty,
        );
      },
    );

    test(
      'output failing duration verification is rejected and cleaned up',
      () async {
        if (ff == null || ff!.probe == null)
          return markTestSkipped('no ffmpeg');
        // A wrapper script that truncates output to 0.5 s (drift = 2.5 s > 0.5 s).
        final script = File('${tmp.path}/trunc_ffmpeg.sh')
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'exec "${ff!.path}" -t 0.5 "\$@"\n',
          );
        await Process.run('chmod', ['+x', script.path]);

        final truncating = Ffmpeg.forExecutable(
          script.path,
          probe: ff!.probe,
          hasAacAt: ff!.hasAacAt,
        );
        final outDir = Directory('${tmp.path}/fail_verify')..createSync();
        final outPath = '${outDir.path}/truncated.flac';

        await expectLater(
          truncating.convert(hiResFlac, FormatProfile.cd, outPath),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('duration mismatch'),
            ),
          ),
        );
        expect(File(outPath).existsSync(), isFalse);
        expect(outDir.listSync(), isEmpty);
      },
    );

    test(
      'output failing quality verification is rejected and cleaned up',
      () async {
        if (ff == null || ff!.probe == null)
          return markTestSkipped('no ffmpeg');
        // A wrapper script that writes a 48 kHz / 24-bit FLAC to the last arg
        // instead of the requested 16-bit / 44.1 kHz FLAC.
        final script = File('${tmp.path}/wrong_quality_ffmpeg.sh')
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'for last; do true; done\n'
            'exec "${ff!.path}" -hide_banner -loglevel error -y '
            '-i "$hiResFlac" -c:a flac -sample_fmt s32 -bits_per_raw_sample 24 '
            '-ar 48000 "\$last"\n',
          );
        await Process.run('chmod', ['+x', script.path]);

        final wrongQuality = Ffmpeg.forExecutable(
          script.path,
          probe: ff!.probe,
          hasAacAt: ff!.hasAacAt,
        );
        final outDir = Directory('${tmp.path}/fail_quality')..createSync();
        final outPath = '${outDir.path}/wrong.flac';

        await expectLater(
          wrongQuality.convert(hiResFlac, FormatProfile.cd, outPath),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('expected 16-bit/44.1kHz FLAC'),
            ),
          ),
        );
        expect(File(outPath).existsSync(), isFalse);
        expect(outDir.listSync(), isEmpty);
      },
    );
  });
}
