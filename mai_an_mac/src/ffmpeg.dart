import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show OpusMp4;
import 'package:mai_an_core/formats.dart';
import 'package:mai_an_core/search_result.dart';

import 'shared.dart';

export 'package:mai_an_core/formats.dart' show FormatProfile;

/// Quality profiles, by the names the phone and hosts send (5.2 C4/C6).
enum Quality {
  original(FormatProfile.original),
  flac16(FormatProfile.cd),
  aacVbrMax(FormatProfile.aacVbr),
  aac320(FormatProfile.high),
  aac256(FormatProfile.aac256),
  opus256(FormatProfile.opus256),
  opus192(FormatProfile.opus192),
  opus160(FormatProfile.opus160),
  aac192(FormatProfile.aac192),
  mp3At320(FormatProfile.mp3At320),
  mp3At256(FormatProfile.mp3At256),
  mp3At192(FormatProfile.mp3At192);

  const Quality(this.profile);

  /// Backing shared format definition from `mai_an_core`.
  final FormatProfile profile;

  /// Canonical wire key (`original`, `flac_16`, `aac_vbr_max`, `aac_320k`…).
  String get wire => profile.wire;

  /// Output file extension when transcoding (`flac`, `m4a` or `mp3`), or `null` for
  /// [original].
  String? get extension => profile.extension;

  /// Map a shared [FormatProfile] to a host [Quality] profile.
  static Quality fromProfile(FormatProfile p) => switch (p) {
    FormatProfile.original || FormatProfile.hiRes => original,
    FormatProfile.cd => flac16,
    FormatProfile.high => aac320,
    FormatProfile.aac256 => aac256,
    FormatProfile.opus256 => opus256,
    FormatProfile.opus192 => opus192,
    FormatProfile.opus160 => opus160,
    FormatProfile.aac192 => aac192,
    FormatProfile.mp3At320 => mp3At320,
    FormatProfile.mp3At256 => mp3At256,
    FormatProfile.mp3At192 => mp3At192,
    FormatProfile.aacVbr => aacVbrMax,
  };

  /// Parse a wire key or download tier key (`cd`, `mp3`, `hires`, `flac_16`,
  /// `aac_320k`…), falling back to [original].
  static Quality parse(String? s) {
    final p = FormatProfile.tryParse(s);
    return p == null ? original : fromProfile(p);
  }
}

/// Audio stream facts reported by `ffprobe`.
class AudioProbe {
  const AudioProbe({
    required this.codec,
    this.sampleRate,
    this.bitDepth,
    this.bitRate,
    this.channels,
    this.durationSeconds,
    this.sampleFormat,
  });

  /// Codec name in lowercase (`flac`, `aac`, `mp3`, `pcm_s16le`…).
  final String codec;

  /// Sample rate in Hz (`44100`, `48000`, `96000`…).
  final int? sampleRate;

  /// Sample bit depth (`16`, `24`…), when applicable.
  final int? bitDepth;

  /// Audio bitrate in bits per second.
  final int? bitRate;

  /// Channel count (`1`, `2`…).
  final int? channels;

  /// Duration in seconds.
  final double? durationSeconds;

  /// Raw ffmpeg sample format (`s16`, `s32`, `fltp`…).
  final String? sampleFormat;

  /// Rounded bitrate in kbps.
  int? get bitRateKbps => bitRate == null ? null : (bitRate! / 1000).round();

  /// Convert probed audio facts into `mai_an_core`'s [AudioQuality].
  AudioQuality toAudioQuality(String path) {
    final base = path.split('/').last;
    final dot = base.lastIndexOf('.');
    final ext = dot >= 0 && dot < base.length - 1
        ? base.substring(dot + 1).toLowerCase()
        : codec;
    final actual = switch (codec) {
      'alac' || 'flac' || 'mp3' || 'opus' => codec,
      'aac' => 'm4a',
      _ => ext,
    };
    return AudioQuality.fromExtension(
      actual,
      bitDepth: bitDepth,
      sampleRate: sampleRate,
      bitRate: bitRateKbps,
    );
  }
}

/// The one external program the Mac side needs. Everything else is Dart.
class Ffmpeg {
  Ffmpeg._(
    this.path,
    this.probe,
    this.hasAacAt, {
    this.nice,
    this.hasOpus = true,
    this.hasMp3 = true,
  });

  /// Construct an [Ffmpeg] bound to explicit executable paths and capabilities
  /// (useful for tests exercising both `aac_at` and fallback `aac`).
  Ffmpeg.forExecutable(
    this.path, {
    this.probe,
    this.hasAacAt = false,
    this.hasOpus = true,
    this.hasMp3 = true,
  }) : nice = null;

  final String path;
  final String? probe;
  final bool hasAacAt;

  /// It makes Opus (`libopus`): nearly every build does.
  final bool hasOpus;

  /// It makes MP3 (`libmp3lame`), as nearly every build does too.
  final bool hasMp3;

  /// Whether this ffmpeg can make [f].
  bool makes(FormatProfile f) => f.isOpus ? hasOpus : !f.isMp3 || hasMp3;

  /// The `nice` this runs under (see [background]), or null.
  final String? nice;

  /// The same ffmpeg at low priority, for work nobody waits for: the
  /// computer gives it only what songs and the page leave over.
  late final Ffmpeg background = nice != null
      ? this
      : switch (which('nice')) {
          final n? => Ffmpeg._(
            path,
            probe,
            hasAacAt,
            nice: n,
            hasOpus: hasOpus,
            hasMp3: hasMp3,
          ),
          null => this,
        };

  Future<ProcessResult> _run(List<String> args) => switch (nice) {
    final n? => Process.run(n, ['-n', '10', path, ...args]),
    null => Process.run(path, args),
  };

  /// Converts [src] to Opus as [m] lays it out, its packets coming on
  /// `stdout` one after another as they are made. The song is made exactly
  /// as long as [m] says: a file whose own length is a little off ends in
  /// silence or loses its last instant.
  Future<Process> opusPackets(String src, OpusMp4 m) {
    final args = [
      ...['-hide_banner', '-loglevel', 'error', '-nostdin', '-i', src],
      ...['-map', '0:a:0', '-af'],
      'aresample=${OpusMp4.rate},apad,atrim=end_sample=${m.samples}',
      ...FormatProfile.values
          .firstWhere((f) => f.isOpus && f.bitrateKbps == m.kbps)
          .ffmpegEncoderArgs(),
      ...['-f', 'data', 'pipe:1'],
    ];
    return switch (nice) {
      final n? => Process.start(n, ['-n', '10', path, ...args]),
      null => Process.start(path, args),
    };
  }

  static int _tempSeq = 0;

  /// `find_tool`: PATH, then Homebrew's prefixes.
  static String? which(String name) {
    final dirs = [
      ...(Platform.environment['PATH'] ?? '').split(':'),
      '/opt/homebrew/bin',
      '/usr/local/bin',
      '/opt/local/bin',
    ];
    for (final d in dirs) {
      if (d.isEmpty) continue;
      final f = File('$d/$name');
      if (f.existsSync()) return f.path;
    }
    return null;
  }

  static Future<Ffmpeg?> find() async {
    final p = which('ffmpeg');
    if (p == null) return null;
    var aacAt = false, opus = false, mp3 = false;
    try {
      final r = await Process.run(p, ['-hide_banner', '-encoders']);
      aacAt = '${r.stdout}'.contains('aac_at');
      opus = '${r.stdout}'.contains('libopus');
      mp3 = '${r.stdout}'.contains('libmp3lame');
    } catch (_) {}
    return Ffmpeg._(p, which('ffprobe'), aacAt, hasOpus: opus, hasMp3: mp3);
  }

  /// dsp.py's decode: mono s16le at [kDspSampleRate], skipping 15 s and
  /// reading [kDspMaxSeconds], the same window as the phone and the Flet
  /// server. A very short track is read from the start instead.
  Future<void> decodePcm(String src, String outPcm) async {
    Future<ProcessResult> run(bool seek) => _run([
      '-hide_banner',
      '-loglevel',
      'error',
      if (seek) ...['-ss', '15'],
      '-t',
      '$kDspMaxSeconds',
      '-i',
      src,
      '-f',
      's16le',
      '-acodec',
      'pcm_s16le',
      '-ac',
      '1',
      '-ar',
      '$kDspSampleRate',
      '-y',
      outPcm,
    ]);
    bool ok() => File(outPcm).existsSync() && File(outPcm).lengthSync() > 0;
    var r = await run(true);
    if (r.exitCode != 0 || !ok()) {
      r = await run(false);
      if (r.exitCode != 0 || !ok()) {
        throw StateError('ffmpeg decode failed: ${'${r.stderr}'.trim()}');
      }
    }
  }

  /// Artist / album / title tags, when ffprobe is around.
  Future<Map<String, String>> tags(String src) async {
    final fp = probe;
    if (fp == null) return const {};
    try {
      final r = await Process.run(fp, [
        '-v',
        'error',
        '-show_entries',
        'format_tags',
        '-of',
        'json',
        src,
      ]);
      final j = jsonDecode('${r.stdout}') as Map;
      final t = ((j['format'] as Map?)?['tags'] as Map?) ?? const {};
      return {
        for (final e in t.entries) '${e.key}'.toLowerCase(): '${e.value}',
      };
    } catch (_) {
      return const {};
    }
  }

  /// Probe the primary audio stream of [src] using `ffprobe`. Returns `null`
  /// when `ffprobe` is missing or [src] has no readable audio stream.
  Future<AudioProbe?> probeAudio(String src) async {
    final fp = probe;
    if (fp == null) return null;
    try {
      final r = await Process.run(fp, [
        '-v',
        'error',
        '-select_streams',
        'a:0',
        '-show_entries',
        'stream=codec_name,sample_fmt,sample_rate,bits_per_raw_sample,'
            'bits_per_sample,channels,duration,bit_rate',
        '-show_entries',
        'format=duration,bit_rate',
        '-of',
        'json',
        src,
      ]);
      if (r.exitCode != 0) return null;
      final j = jsonDecode('${r.stdout}') as Map;
      final streams = j['streams'];
      if (streams is! List || streams.isEmpty || streams.first is! Map) {
        return null;
      }
      final stream = streams.first as Map;
      final format = (j['format'] as Map?) ?? const {};
      final codec = '${stream['codec_name'] ?? ''}'.trim().toLowerCase();
      if (codec.isEmpty) return null;
      final sampleFmt = stream['sample_fmt'] is String
          ? (stream['sample_fmt'] as String).trim().toLowerCase()
          : null;
      final bitDepth =
          _posInt(stream['bits_per_raw_sample']) ??
          _posInt(stream['bits_per_sample']) ??
          _bitDepthFromSampleFmt(sampleFmt);
      final bitRate =
          _posInt(stream['bit_rate']) ?? _posInt(format['bit_rate']);
      final duration =
          _posDouble(stream['duration']) ?? _posDouble(format['duration']);
      return AudioProbe(
        codec: codec,
        sampleRate: _posInt(stream['sample_rate']),
        bitDepth: bitDepth,
        bitRate: bitRate,
        channels: _posInt(stream['channels']),
        durationSeconds: duration,
        sampleFormat: sampleFmt,
      );
    } catch (_) {
      return null;
    }
  }

  /// A JPEG of the image [src] at most [max] px on its longer side (never
  /// enlarged), written to [out]. False when ffmpeg can't read it.
  Future<bool> coverJpeg(
    String src,
    String out, {
    int max = 320,
    int quality = 3,
  }) async {
    try {
      final r = await _run(coverJpegArgs(src, out, max: max, quality: quality));
      final f = File(out);
      if (r.exitCode == 0 && f.existsSync() && f.lengthSync() > 0) return true;
    } catch (_) {}
    try {
      File(out).deleteSync();
    } catch (_) {}
    return false;
  }

  /// The width and height of the picture in [src] (an image, or the cover in
  /// an audio file), or null.
  Future<({int width, int height})?> pictureSize(String src) async {
    try {
      final r = await _run(['-hide_banner', '-i', src]);
      final m = RegExp(
        r'Video: .*?[ ,](\d{2,5})x(\d{2,5})',
      ).firstMatch('${r.stderr}');
      return m == null
          ? null
          : (width: int.parse(m[1]!), height: int.parse(m[2]!));
    } catch (_) {
      return null;
    }
  }

  /// Convert [src] to [profile] at [outPath] via an atomic sibling temp file.
  ///
  /// When [profile] does not transcode (`original`, `hiRes`), returns [src]
  /// unchanged. When [verify] is true and `ffprobe` is available, checks that
  /// the output decodes, matches the source duration within
  /// [durationTolerance], and satisfies the target profile's codec/rate/depth
  /// before committing [outPath]. On any failure, deletes the temporary output
  /// and leaves [outPath] untouched.
  Future<String> convert(
    String src,
    FormatProfile profile,
    String outPath, {
    bool verify = true,
    Duration durationTolerance = const Duration(milliseconds: 500),
  }) async {
    if (!profile.transcodes) return src;
    if (!File(src).existsSync()) {
      throw StateError('ffmpeg source not found: $src');
    }
    if (!makes(profile)) {
      throw StateError(
        "This computer's ffmpeg doesn't make ${profile.family.label}",
      );
    }
    final srcProbe = await probeAudio(src);
    final ext = profile.extension ?? 'm4a';
    // Written under a unique temp name and renamed: a second request or a
    // failed run must never leave a half-written output file at [outPath].
    final tmp = '$outPath.$pid.${_tempSeq++}.part.$ext';

    Future<ProcessResult> run(bool includeArt) => _run(
      profile.ffmpegArgs(
        src,
        tmp,
        hasAacAt: hasAacAt,
        sourceSampleRate: srcProbe?.sampleRate,
        includeArt: includeArt,
      ),
    );
    bool ok(ProcessResult r) =>
        r.exitCode == 0 && File(tmp).existsSync() && File(tmp).lengthSync() > 0;
    void deleteTmp() {
      try {
        final f = File(tmp);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }

    try {
      var r = await run(true);
      if (!ok(r)) {
        // Some art streams won't mux cleanly; the audio matters more.
        deleteTmp();
        r = await run(false);
        if (!ok(r)) {
          throw StateError('ffmpeg transcode failed: ${'${r.stderr}'.trim()}');
        }
      }
      if (verify && probe != null) {
        final outProbe = await probeAudio(tmp);
        _verifyOutput(
          profile: profile,
          srcProbe: srcProbe,
          outProbe: outProbe,
          durationTolerance: durationTolerance,
        );
        final decoded = await _run([
          '-v',
          'error',
          '-xerror',
          '-i',
          tmp,
          '-map',
          '0:a:0',
          '-f',
          'null',
          '-',
        ]);
        if (decoded.exitCode != 0) {
          throw StateError('The converted audio could not be decoded.');
        }
      }
      File(tmp).renameSync(outPath);
      return outPath;
    } finally {
      deleteTmp();
    }
  }

  /// Writes [out] with the very sound of [sound], not encoded again, and the
  /// tags and cover of [song].
  Future<void> tagged(
    String sound,
    String song,
    String out,
    FormatProfile as,
  ) async {
    Future<ProcessResult> run(bool art) => _run([
      ...['-y', '-hide_banner', '-loglevel', 'error'],
      ...['-i', sound, '-i', song, '-map', '0:a:0', '-c', 'copy'],
      if (art) ...['-map', '1:v:0?', '-disposition:v:0', 'attached_pic'],
      ...['-map_metadata', '1'],
      ...as.ffmpegContainerArgs(),
      out,
    ]);
    var r = await run(true);
    if (r.exitCode != 0) r = await run(false);
    if (r.exitCode != 0) {
      throw StateError('ffmpeg could not tag it: ${'${r.stderr}'.trim()}');
    }
  }

  /// transcoder.py `transcode_audio`: convert [src] into [cacheDir] for [q],
  /// reused while newer than the source. Cover art rides along when it can.
  Future<String> transcode(
    String src,
    Quality q,
    Directory cacheDir,
    String digest, {
    bool verify = true,
  }) async {
    if (q == Quality.original || !q.profile.transcodes) return src;
    final stem = src.split('/').last.replaceFirst(RegExp(r'\.[^.]*$'), '');
    final short = stem.length > 60 ? stem.substring(0, 60) : stem;
    final ext = q.profile.extension ?? 'm4a';
    final out = '${cacheDir.path}/$short.$digest.transcode_${q.wire}.$ext';
    final outFile = File(out);
    final srcFile = File(src);
    if (outFile.existsSync() &&
        outFile.lengthSync() > 0 &&
        srcFile.existsSync() &&
        !outFile.lastModifiedSync().isBefore(srcFile.lastModifiedSync())) {
      return out;
    }
    return convert(src, q.profile, out, verify: verify);
  }
}

void _verifyOutput({
  required FormatProfile profile,
  required AudioProbe? srcProbe,
  required AudioProbe? outProbe,
  required Duration durationTolerance,
}) {
  if (outProbe == null || outProbe.codec.isEmpty) {
    throw StateError('ffmpeg output verification failed: unreadable audio');
  }
  final srcDur = srcProbe?.durationSeconds;
  final outDur = outProbe.durationSeconds;
  if (srcDur != null && srcDur > 0) {
    final maxDrift = durationTolerance.inMilliseconds / 1000.0;
    if (outDur == null || outDur <= 0 || (outDur - srcDur).abs() > maxDrift) {
      throw StateError(
        'ffmpeg output verification failed: duration mismatch '
        '(source=${srcDur.toStringAsFixed(3)}s, '
        'output=${outDur?.toStringAsFixed(3) ?? 'null'}s)',
      );
    }
  }
  if (profile == FormatProfile.cd) {
    if (outProbe.codec != 'flac' ||
        outProbe.sampleRate != 44100 ||
        outProbe.bitDepth != 16) {
      throw StateError(
        'ffmpeg output verification failed: expected 16-bit/44.1kHz FLAC, '
        'got ${outProbe.codec} ${outProbe.bitDepth ?? '?'}-bit/'
        '${outProbe.sampleRate ?? '?'}Hz',
      );
    }
  } else if (profile.isLossy) {
    final codec = profile.codec!.toLowerCase();
    if (outProbe.codec != codec) {
      throw StateError(
        'ffmpeg output verification failed: expected $codec, '
        'got ${outProbe.codec}',
      );
    }
    final cap = profile.maxSampleRate;
    if (cap != null &&
        outProbe.sampleRate != null &&
        outProbe.sampleRate! > cap) {
      throw StateError(
        'ffmpeg output verification failed: sample rate '
        '${outProbe.sampleRate}Hz exceeds ${cap}Hz cap',
      );
    }
  }
}

int? _posInt(Object? v) {
  final n = switch (v) {
    int i => i,
    num d => d.round(),
    String s => int.tryParse(s.trim()),
    _ => null,
  };
  return (n != null && n > 0) ? n : null;
}

double? _posDouble(Object? v) {
  final n = switch (v) {
    num d => d.toDouble(),
    String s => double.tryParse(s.trim()),
    _ => null,
  };
  return (n != null && n.isFinite && n > 0) ? n : null;
}

int? _bitDepthFromSampleFmt(String? fmt) => switch (fmt) {
  'u8' || 'u8p' => 8,
  's16' || 's16p' => 16,
  's32' || 's32p' => 32,
  _ => null,
};

/// ffmpeg's arguments for [Ffmpeg.coverJpeg]: fit inside [max]×[max]
/// keeping the aspect, never larger than the original, one frame, a good
/// JPEG (`-q:v 3`); a PNG's transparency goes on black, as `sips` did.
List<String> coverJpegArgs(
  String src,
  String out, {
  int max = 320,
  int quality = 3,
}) => [
  '-hide_banner',
  '-loglevel',
  'error',
  '-y',
  '-i',
  src,
  '-vf',
  "scale='min($max,iw)':'min($max,ih)':force_original_aspect_ratio=decrease,"
      'format=yuvj420p',
  '-frames:v',
  '1',
  '-q:v',
  '$quality',
  '-f',
  'mjpeg',
  out,
];
