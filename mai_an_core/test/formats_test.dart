import 'dart:convert';

import 'package:mai_an_core/formats.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:mai_an_core/shared_settings.dart';
import 'package:test/test.dart';

void main() {
  group('FormatProfile table', () {
    test('exposes every profile with unique wire keys', () {
      expect(FormatProfile.values, [
        FormatProfile.original,
        FormatProfile.hiRes,
        FormatProfile.cd,
        FormatProfile.high,
        FormatProfile.aac256,
        FormatProfile.opus256,
        FormatProfile.opus192,
        FormatProfile.opus160,
        FormatProfile.aac192,
        FormatProfile.mp3At320,
        FormatProfile.mp3At256,
        FormatProfile.mp3At192,
        FormatProfile.aacVbr,
      ]);
      final wires = FormatProfile.values.map((p) => p.wire).toSet();
      expect(wires, hasLength(FormatProfile.values.length));
    });

    test('canonical groups and defaults match 5.2 plan', () {
      expect(FormatProfile.downloadTiers, [
        FormatProfile.high,
        FormatProfile.cd,
        FormatProfile.hiRes,
      ]);
      expect(FormatProfile.downloadTierKeys, {'mp3', 'cd', 'hires'});
      expect(FormatProfile.deviceFormats, [
        FormatProfile.original,
        FormatProfile.cd,
        FormatProfile.opus256,
        FormatProfile.opus192,
        FormatProfile.opus160,
        FormatProfile.high,
        FormatProfile.aac256,
        FormatProfile.aac192,
        FormatProfile.mp3At320,
        FormatProfile.mp3At256,
        FormatProfile.mp3At192,
      ]);
      expect(FormatProfile.conversionProfiles, [
        FormatProfile.cd,
        FormatProfile.high,
        FormatProfile.aac256,
        FormatProfile.aac192,
        FormatProfile.aacVbr,
      ]);
      expect(FormatProfile.transferProfiles, [
        FormatProfile.original,
        FormatProfile.cd,
        FormatProfile.high,
        FormatProfile.aac256,
        FormatProfile.aac192,
        FormatProfile.aacVbr,
      ]);
      expect(FormatProfile.defaultTransfer, FormatProfile.aacVbr);
      expect(FormatProfile.defaultTransfer.wire, 'aac_vbr_max');
      expect(FormatProfile.defaultDevice, FormatProfile.original);
      expect(FormatProfile.defaultConversion, FormatProfile.high);
      expect(FormatProfile.defaultDownloadTierSetting, '');
    });

    test('metadata fields are accurate for each profile', () {
      expect(FormatProfile.original.transcodes, isFalse);
      expect(FormatProfile.original.isLossy, isFalse);
      expect(FormatProfile.original.preservesLossless, isTrue);
      expect(FormatProfile.original.extension, isNull);

      expect(FormatProfile.hiRes.transcodes, isFalse);
      expect(FormatProfile.hiRes.isLossy, isFalse);
      expect(FormatProfile.hiRes.isDownloadTier, isTrue);
      expect(FormatProfile.hiRes.tierKey, 'hires');
      expect(FormatProfile.hiRes.bitDepth, 24);

      expect(FormatProfile.cd.wire, 'flac_16');
      expect(FormatProfile.cd.tierKey, 'cd');
      expect(FormatProfile.cd.transcodes, isTrue);
      expect(FormatProfile.cd.isLossy, isFalse);
      expect(FormatProfile.cd.preservesLossless, isTrue);
      expect(FormatProfile.cd.extension, 'flac');
      expect(FormatProfile.cd.mimeType, 'audio/flac');
      expect(FormatProfile.cd.bitDepth, 16);
      expect(FormatProfile.cd.sampleRate, 44100);

      expect(FormatProfile.high.wire, 'aac_320k');
      expect(FormatProfile.high.tierKey, 'mp3');
      expect(FormatProfile.high.transcodes, isTrue);
      expect(FormatProfile.high.isLossy, isTrue);
      expect(FormatProfile.high.preservesLossless, isFalse);
      expect(FormatProfile.high.extension, 'm4a');
      expect(FormatProfile.high.mimeType, 'audio/mp4');
      expect(FormatProfile.high.bitrateKbps, 320);

      expect(FormatProfile.aac256.bitrateKbps, 256);
      expect(FormatProfile.aac192.bitrateKbps, 192);
      expect(FormatProfile.aacVbr.vbr, isTrue);
      expect(FormatProfile.aacVbr.bitrateKbps, isNull);
    });
  });

  group('parsing and normalization', () {
    test('tryParse accepts wire keys, tier keys, aliases and formatting', () {
      for (final p in FormatProfile.values) {
        expect(FormatProfile.tryParse(p), p);
        expect(FormatProfile.tryParse(p.wire), p);
        expect(FormatProfile.tryParse('  ${p.wire.toUpperCase()}  '), p);
        if (p.tierKey != null) {
          expect(FormatProfile.tryParse(p.tierKey), p);
        }
      }
      expect(FormatProfile.tryParse('high'), FormatProfile.high);
      expect(FormatProfile.tryParse('mp3'), FormatProfile.high);
      expect(FormatProfile.tryParse('cd'), FormatProfile.cd);
      expect(FormatProfile.tryParse('flac_16_44'), FormatProfile.cd);
      expect(FormatProfile.tryParse('cd_flac'), FormatProfile.cd);
      expect(FormatProfile.tryParse('hi-res'), FormatProfile.hiRes);
      expect(FormatProfile.tryParse('hi_res'), FormatProfile.hiRes);
      expect(FormatProfile.tryParse('aac_vbr'), FormatProfile.aacVbr);

      expect(FormatProfile.tryParse(null), isNull);
      expect(FormatProfile.tryParse(''), isNull);
      expect(FormatProfile.tryParse('   '), isNull);
      expect(FormatProfile.tryParse('ogg_128'), isNull);
      expect(FormatProfile.tryParse(42), isNull);
    });

    test('parse falls back to original by default or caller fallback', () {
      expect(FormatProfile.parse(null), FormatProfile.original);
      expect(FormatProfile.parse('unknown'), FormatProfile.original);
      expect(
        FormatProfile.parse('unknown', fallback: FormatProfile.high),
        FormatProfile.high,
      );
      expect(FormatProfile.parse('flac_16'), FormatProfile.cd);
    });

    test('tryParseTier and normalizedDownloadTierKey validate tiers only', () {
      expect(FormatProfile.tryParseTier('mp3'), FormatProfile.high);
      expect(FormatProfile.tryParseTier(' CD '), FormatProfile.cd);
      expect(FormatProfile.tryParseTier('HIRES'), FormatProfile.hiRes);
      expect(FormatProfile.tryParseTier(FormatProfile.cd), FormatProfile.cd);
      expect(FormatProfile.tryParseTier(FormatProfile.aac256), isNull);
      expect(FormatProfile.tryParseTier('aac_320k'), isNull);
      expect(FormatProfile.tryParseTier('original'), isNull);
      expect(FormatProfile.tryParseTier(''), isNull);

      expect(FormatProfile.normalizedDownloadTierKey('mp3'), 'mp3');
      expect(FormatProfile.normalizedDownloadTierKey(' cd '), 'cd');
      expect(FormatProfile.normalizedDownloadTierKey('HiRes'), 'hires');
      expect(FormatProfile.normalizedDownloadTierKey(''), isNull);
      expect(FormatProfile.normalizedDownloadTierKey('invalid'), isNull);
      expect(FormatProfile.normalizedDownloadTierKey(null), isNull);
    });
  });

  group('labels and subtitles', () {
    test('qualityLabels covers every transcoding profile wire key', () {
      expect(FormatProfile.qualityLabels, {
        'flac_16': 'FLAC 16-bit',
        'aac_320k': 'AAC 320',
        'aac_256k': 'AAC 256',
        'aac_192k': 'AAC 192',
        'aac_vbr_max': 'AAC VBR',
        'opus_256k': 'Opus 256',
        'opus_192k': 'Opus 192',
        'opus_160k': 'Opus 160',
        'mp3_320k': 'MP3 320',
        'mp3_256k': 'MP3 256',
        'mp3_192k': 'MP3 192',
      });
      for (final p in FormatProfile.conversionProfiles) {
        expect(FormatProfile.qualityLabels[p.wire], p.transferLabel);
      }
    });

    test('transferLabelFor matches existing sync_manager semantics', () {
      expect(FormatProfile.transferLabelFor('aac_256k'), 'AAC 256');
      expect(FormatProfile.transferLabelFor('aac_320k'), 'AAC 320');
      expect(FormatProfile.transferLabelFor('aac_192k'), 'AAC 192');
      expect(FormatProfile.transferLabelFor('aac_vbr_max'), 'AAC VBR');
      expect(FormatProfile.transferLabelFor('flac_16'), 'FLAC 16-bit');
      expect(FormatProfile.transferLabelFor('cd'), 'FLAC 16-bit');

      expect(
        FormatProfile.transferLabelFor('original', sourceExtension: 'mp3'),
        'MP3',
      );
      expect(
        FormatProfile.transferLabelFor('original', sourceExtension: '.flac'),
        'FLAC',
      );
      expect(FormatProfile.transferLabelFor('original'), 'Original');
      expect(
        FormatProfile.transferLabelFor(null, originalFallback: 'ORIGINAL'),
        'ORIGINAL',
      );
      expect(
        FormatProfile.transferLabelFor(
          null,
          sourceExtension: '',
          originalFallback: 'ORIGINAL',
        ),
        'ORIGINAL',
      );
      expect(FormatProfile.transferLabelFor('hires'), 'Hi-Res');
    });

    test('subtitleForSources reflects the Soulseek rules', () {
      expect(
        FormatProfile.hiRes.subtitleForSources(['library']),
        '24-bit FLAC',
      );
      expect(
        FormatProfile.hiRes.subtitleForSources(['soulseek']),
        'Best available, as it is',
      );

      expect(
        FormatProfile.high.subtitleForSources(['library']),
        'MP3 / AAC 320 kbps',
      );
      expect(
        FormatProfile.high.subtitleForSources(['soulseek']),
        'MP3 / AAC 320 kbps (converted if needed)',
      );
      expect(
        FormatProfile.high.subtitleForSources(['library', 'soulseek']),
        'MP3 / AAC 320 kbps (converted if needed)',
      );

      expect(FormatProfile.cd.subtitleForSources(['soulseek']), '16-bit FLAC');
      expect(
        FormatProfile.aac256.subtitleForSources(['library']),
        'AAC 256 kbps',
      );
    });

    test('outputExtensionFor respects transcode extension or keeps source', () {
      expect(FormatProfile.cd.outputExtensionFor('wav'), 'flac');
      expect(FormatProfile.high.outputExtensionFor('flac'), 'm4a');
      expect(FormatProfile.aacVbr.outputExtensionFor('.flac'), 'm4a');
      expect(FormatProfile.original.outputExtensionFor('.FLAC'), 'flac');
      expect(FormatProfile.hiRes.outputExtensionFor('alac'), 'alac');
    });
  });

  group('conversion and last-copy rules', () {
    final hiResFlac = AudioQuality.fromExtension(
      'flac',
      bitDepth: 24,
      sampleRate: 96000,
    );
    final cdFlac = AudioQuality.fromExtension(
      'flac',
      bitDepth: 16,
      sampleRate: 44100,
    );
    final flac48 = AudioQuality.fromExtension(
      'flac',
      bitDepth: 16,
      sampleRate: 48000,
    );
    final wav16 = AudioQuality.fromExtension(
      'wav',
      bitDepth: 16,
      sampleRate: 44100,
    );
    final mp3_320 = AudioQuality.fromExtension('mp3', bitRate: 320);
    final mp3_256 = AudioQuality.fromExtension('mp3', bitRate: 256);
    final mp3_192 = AudioQuality.fromExtension('mp3', bitRate: 192);
    final mp3Unknown = AudioQuality.fromExtension('mp3');

    test('original and hiRes never convert', () {
      for (final q in [hiResFlac, cdFlac, wav16, mp3_320, mp3_256]) {
        expect(FormatProfile.original.needsConversion(q), isFalse);
        expect(FormatProfile.hiRes.needsConversion(q), isFalse);
      }
    });

    test(
      'cd converts hi-res/48kHz/WAV lossless, skips 16/44.1 FLAC and lossy',
      () {
        expect(FormatProfile.cd.needsConversion(hiResFlac), isTrue);
        expect(FormatProfile.cd.needsConversion(flac48), isTrue);
        expect(FormatProfile.cd.needsConversion(wav16), isTrue);
        expect(FormatProfile.cd.needsConversion(cdFlac), isFalse);
        expect(FormatProfile.cd.needsConversion(mp3_320), isFalse);
        expect(FormatProfile.cd.needsConversion(mp3_256), isFalse);
      },
    );

    test('lossy profiles are made from lossless files only', () {
      expect(FormatProfile.high.needsConversion(hiResFlac), isTrue);
      expect(FormatProfile.high.needsConversion(cdFlac), isTrue);
      expect(FormatProfile.high.needsConversion(mp3_320), isFalse);
      expect(FormatProfile.high.needsConversion(mp3_256), isFalse);
      expect(FormatProfile.high.needsConversion(mp3Unknown), isFalse);

      expect(FormatProfile.aac256.needsConversion(cdFlac), isTrue);
      expect(FormatProfile.aac256.needsConversion(mp3_320), isFalse);
      expect(FormatProfile.aac256.needsConversion(mp3_256), isFalse);
      expect(FormatProfile.aac256.needsConversion(mp3_192), isFalse);

      expect(FormatProfile.aac192.needsConversion(mp3_320), isFalse);
      expect(FormatProfile.opus192.needsConversion(cdFlac), isTrue);
      expect(FormatProfile.opus192.needsConversion(mp3_320), isFalse);

      // By hand a larger one may be made smaller.
      expect(FormatProfile.aac192.smallerByHand(mp3_320), isTrue);
      expect(FormatProfile.aac192.smallerByHand(mp3_192), isFalse);
      expect(FormatProfile.aac192.smallerByHand(mp3Unknown), isFalse);
      expect(FormatProfile.aacVbr.smallerByHand(mp3_320), isFalse);
      expect(FormatProfile.cd.smallerByHand(mp3_320), isFalse);
      expect(FormatProfile.high.smallerByHand(cdFlac), isTrue);

      expect(FormatProfile.aacVbr.needsConversion(cdFlac), isTrue);
      expect(FormatProfile.aacVbr.needsConversion(mp3_320), isFalse);
    });

    test(
      'countsAsLosslessCopyOf strictly enforces C7 lossless last-copy rule',
      () {
        expect(
          FormatProfile.original.countsAsLosslessCopyOf(hiResFlac),
          isTrue,
        );
        expect(FormatProfile.hiRes.countsAsLosslessCopyOf(hiResFlac), isTrue);
        expect(FormatProfile.cd.countsAsLosslessCopyOf(hiResFlac), isTrue);
        expect(FormatProfile.cd.countsAsLosslessCopyOf(cdFlac), isTrue);
        expect(FormatProfile.cd.countsAsLosslessCopyOf(wav16), isTrue);

        // A lossy copy never satisfies the last-copy rule for a lossless file.
        expect(FormatProfile.high.countsAsLosslessCopyOf(hiResFlac), isFalse);
        expect(FormatProfile.aac256.countsAsLosslessCopyOf(cdFlac), isFalse);
        expect(FormatProfile.aac192.countsAsLosslessCopyOf(cdFlac), isFalse);
        expect(FormatProfile.aacVbr.countsAsLosslessCopyOf(cdFlac), isFalse);

        // Lossy or unknown sources are never lossless copies under any profile.
        expect(FormatProfile.original.countsAsLosslessCopyOf(mp3_320), isFalse);
        expect(FormatProfile.cd.countsAsLosslessCopyOf(mp3_320), isFalse);
        expect(FormatProfile.high.countsAsLosslessCopyOf(mp3_320), isFalse);
        expect(
          FormatProfile.original.countsAsLosslessCopyOf(AudioQuality.unknown),
          isFalse,
        );
        expect(
          FormatProfile.cd.countsAsLosslessCopyOf(AudioQuality.unknown),
          isFalse,
        );
      },
    );
  });

  group('ffmpeg arguments', () {
    test('cd produces 16-bit 44.1 kHz FLAC args without MP4 faststart', () {
      expect(FormatProfile.cd.ffmpegEncoderArgs(), [
        '-c:a',
        'flac',
        '-sample_fmt',
        's16',
        '-ar',
        '44100',
      ]);
      expect(FormatProfile.cd.ffmpegContainerArgs(), isEmpty);

      final args = FormatProfile.cd.ffmpegArgs('in.flac', 'out.flac');
      expect(args, containsAllInOrder(['-i', 'in.flac']));
      expect(
        args,
        containsAllInOrder([
          '-c:a',
          'flac',
          '-sample_fmt',
          's16',
          '-ar',
          '44100',
        ]),
      );
      expect(args, containsAllInOrder(['-map', '0:a:0', '-map', '0:v:0?']));
      expect(args, isNot(contains('-movflags')));
      expect(args.last, 'out.flac');

      final audioOnly = FormatProfile.cd.ffmpegArgs(
        'in.flac',
        'out.flac',
        includeArt: false,
      );
      expect(
        audioOnly,
        containsAllInOrder(['-map', '0:a:0', '-map_metadata', '0']),
      );
      expect(audioOnly, isNot(contains('0:v:0?')));
    });

    test('AAC profiles select aac_at vs aac, bitrate/VBR and >48kHz cap', () {
      expect(
        FormatProfile.aacVbr.ffmpegEncoderArgs(
          hasAacAt: true,
          sourceSampleRate: 96000,
        ),
        [
          '-c:a',
          'aac_at',
          '-ar',
          '48000',
          '-aac_at_mode',
          '3',
          '-q:a',
          '0',
          '-aac_at_quality',
          '0',
        ],
      );
      expect(
        FormatProfile.aacVbr.ffmpegEncoderArgs(
          hasAacAt: false,
          sourceSampleRate: 44100,
        ),
        ['-c:a', 'aac', '-b:a', '320k'],
      );
      expect(
        FormatProfile.high.ffmpegEncoderArgs(
          hasAacAt: true,
          sourceSampleRate: 48000,
        ),
        ['-c:a', 'aac_at', '-b:a', '320k'],
      );
      expect(
        FormatProfile.aac256.ffmpegEncoderArgs(
          hasAacAt: false,
          sourceSampleRate: 88200,
        ),
        ['-c:a', 'aac', '-ar', '48000', '-b:a', '256k'],
      );
      expect(FormatProfile.aac192.ffmpegEncoderArgs(hasAacAt: true), [
        '-c:a',
        'aac_at',
        '-b:a',
        '192k',
      ]);

      final m4aArgs = FormatProfile.high.ffmpegArgs(
        'in.flac',
        'out.m4a',
        hasAacAt: true,
        sourceSampleRate: 96000,
      );
      expect(
        m4aArgs,
        containsAllInOrder(['-movflags', '+faststart', 'out.m4a']),
      );
    });

    test(
      'non-transcoding profiles return empty encoder args and reject ffmpegArgs',
      () {
        expect(FormatProfile.original.ffmpegEncoderArgs(), isEmpty);
        expect(FormatProfile.hiRes.ffmpegEncoderArgs(), isEmpty);
        expect(FormatProfile.original.ffmpegContainerArgs(), isEmpty);
        expect(
          () => FormatProfile.original.ffmpegArgs('a', 'b'),
          throwsStateError,
        );
        expect(
          () => FormatProfile.hiRes.ffmpegArgs('a', 'b'),
          throwsStateError,
        );
      },
    );
  });

  test('Opus: packets of one size, in an MP4, with the cover', () {
    for (final f in FormatProfile.values.where((f) => f.isOpus)) {
      final said = f.ffmpegArgs('a.flac', 'b.m4a').join(' ');
      expect(said, contains('-c:a libopus -b:a ${f.bitrateKbps}k -vbr off'));
      expect(said, contains('-f mp4'));
      expect(said, contains('attached_pic'));
    }
  });

  test('an iPhone is offered no Opus', () {
    expect(FormatProfile.keepable(), FormatProfile.deviceFormats);
    expect(FormatProfile.suggested(), FormatProfile.opus192);
    final iphone = FormatProfile.keepable(iphone: true);
    expect(iphone.where((f) => f.isOpus), isEmpty);
    expect(iphone, contains(FormatProfile.suggested(iphone: true)));
  });

  test('MP3: a constant bitrate, with the cover', () {
    for (final f in FormatProfile.values.where((f) => f.isMp3)) {
      final said = f
          .ffmpegArgs('a.flac', 'b.mp3', sourceSampleRate: 96000)
          .join(' ');
      expect(said, contains('-c:a libmp3lame -b:a ${f.bitrateKbps}k'));
      expect(said, contains('-ar 48000'));
      expect(said, contains('attached_pic'));
      expect((f.extension, f.codec, f.byComputer), ('mp3', 'MP3', true));
    }
    // The download tier of that name is still AAC 320.
    expect(FormatProfile.tryParse('mp3'), FormatProfile.high);
  });

  test('the default for a smaller copy, and what an iPhone takes for it', () {
    expect(FormatProfile.smaller(null), FormatProfile.opus192);
    expect(FormatProfile.smaller('flac_16'), FormatProfile.opus192);
    expect(FormatProfile.smaller('mp3_320k'), FormatProfile.mp3At320);
    for (final f in FormatProfile.smallerFormats) {
      final there = FormatProfile.smaller(f.wire, iphone: true);
      expect(there.isOpus, isFalse);
      if (!f.isOpus) expect(there, f);
      expect(SharedSetting.smallerFormat.parse(f.wire), f.wire);
    }
    expect(SharedSetting.smallerFormat.choices, {
      for (final f in FormatProfile.smallerFormats) f.wire,
    });
  });

  test('another type starts at the default, else the nearest bitrate', () {
    const from = FormatProfile.opus160;
    expect(
      from.inFamily(FormatFamily.mp3, usual: FormatProfile.mp3At320),
      FormatProfile.mp3At320,
    );
    expect(from.inFamily(FormatFamily.mp3), FormatProfile.mp3At192);
    expect(
      FormatProfile.high.inFamily(FormatFamily.opus),
      FormatProfile.opus256,
    );
    expect(from.inFamily(FormatFamily.original), FormatProfile.original);
  });

  test('a phone makes no Opus or MP3: the copy waits for a computer', () {
    final p = planLocalDownloadConversion(
      source: const AudioQuality(lossless: true),
      deviceFormat: FormatProfile.opus192,
      hasFfmpeg: false,
      isPhone: true,
    );
    expect(p.site, ConversionSite.none);
    expect(p.reason, contains('a computer makes the smaller copy'));
  });

  test('toJson serializes cleanly for every profile', () {
    for (final p in FormatProfile.values) {
      final map = p.toJson();
      final encoded = jsonEncode(map);
      final decoded = jsonDecode(encoded) as Map<String, Object?>;
      expect(decoded['wire'], p.wire);
      expect(decoded['label'], p.label);
      expect(decoded['short_label'], p.shortLabel);
      expect(decoded['tier_label'], p.tierLabel);
      expect(decoded['transfer_label'], p.transferLabel);
      expect(decoded['subtitle'], p.subtitle);
      expect(decoded['lossy'], p.isLossy);
      expect(decoded['transcodes'], p.transcodes);
    }
  });
}
