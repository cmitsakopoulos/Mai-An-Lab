/// One format table shared by download tiers, host conversion profiles,
/// transfers, labels and per-device format rules (5.2 C6).
///
/// Replaces scattered label maps (`_qualityLabels`, `qLabel`), download tier
/// subtitles (`kQualityTiers`) and per-caller ffmpeg encoder tables with one
/// pure-Dart source of truth.
library;

import 'search_result.dart';

/// The file types a quality is chosen by (5.3): first the type, then, where
/// there are several, the bitrate.
enum FormatFamily {
  original('Original'),
  cd('CD'),
  opus('Opus'),
  aac('AAC'),
  mp3('MP3');

  const FormatFamily(this.label);
  final String label;
}

/// Every audio format profile Mai-An names across download tiers, host
/// conversions, transfers and per-device storage rules.
enum FormatProfile {
  /// Keep the source file unchanged.
  original(
    wire: 'original',
    label: 'Original',
    shortLabel: 'Original',
    tierLabel: 'Original',
    transferLabel: 'Original',
    subtitle: 'Keep the original file',
    isLossy: false,
    transcodes: false,
  ),

  /// Best available lossless copy, never upsampled or re-encoded.
  hiRes(
    wire: 'hires',
    tierKey: 'hires',
    label: 'Hi-Res',
    shortLabel: 'Hi-Res',
    tierLabel: 'Hi-Res',
    transferLabel: 'Hi-Res',
    subtitle: '24-bit FLAC',
    isLossy: false,
    transcodes: false,
    bitDepth: 24,
  ),

  /// Red Book CD quality: 16-bit / 44.1 kHz FLAC.
  cd(
    wire: 'flac_16',
    tierKey: 'cd',
    label: 'CD (16-bit FLAC)',
    shortLabel: 'CD',
    tierLabel: 'CD Quality',
    transferLabel: 'FLAC 16-bit',
    subtitle: '16-bit FLAC',
    extension: 'flac',
    mimeType: 'audio/flac',
    isLossy: false,
    transcodes: true,
    bitDepth: 16,
    sampleRate: 44100,
    maxSampleRate: 44100,
  ),

  /// High lossy tier: 320 kbps MP3, or AAC 320 when
  /// converting from lossless.
  high(
    wire: 'aac_320k',
    tierKey: 'mp3',
    label: 'High (AAC 320)',
    shortLabel: 'High',
    tierLabel: 'High',
    transferLabel: 'AAC 320',
    subtitle: 'MP3 / AAC 320 kbps',
    extension: 'm4a',
    mimeType: 'audio/mp4',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 320,
    maxSampleRate: 48000,
  ),

  /// AAC 256 kbps in M4A.
  aac256(
    wire: 'aac_256k',
    label: 'AAC 256',
    shortLabel: 'AAC 256',
    tierLabel: 'AAC 256',
    transferLabel: 'AAC 256',
    subtitle: 'AAC 256 kbps',
    extension: 'm4a',
    mimeType: 'audio/mp4',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 256,
    maxSampleRate: 48000,
  ),

  /// Opus 256 kbps in an MP4, at a constant bitrate ([OpusMp4]).
  opus256(
    wire: 'opus_256k',
    label: 'Opus 256',
    shortLabel: 'Opus 256',
    tierLabel: 'Opus 256',
    transferLabel: 'Opus 256',
    subtitle: 'Opus 256 kbps',
    extension: 'm4a',
    mimeType: 'audio/mp4',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 256,
    sampleRate: 48000,
    maxSampleRate: 48000,
  ),

  /// Opus 192 kbps: what a smaller copy is unless another is chosen, and
  /// The default for a smaller copy (5.3). Hard to tell from the original.
  opus192(
    wire: 'opus_192k',
    label: 'Opus 192',
    shortLabel: 'Opus 192',
    tierLabel: 'Opus 192',
    transferLabel: 'Opus 192',
    subtitle: 'Opus 192 kbps',
    extension: 'm4a',
    mimeType: 'audio/mp4',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 192,
    sampleRate: 48000,
    maxSampleRate: 48000,
  ),

  /// Opus 160 kbps, the smallest offered.
  opus160(
    wire: 'opus_160k',
    label: 'Opus 160',
    shortLabel: 'Opus 160',
    tierLabel: 'Opus 160',
    transferLabel: 'Opus 160',
    subtitle: 'Opus 160 kbps',
    extension: 'm4a',
    mimeType: 'audio/mp4',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 160,
    sampleRate: 48000,
    maxSampleRate: 48000,
  ),

  /// AAC 192 kbps in M4A.
  aac192(
    wire: 'aac_192k',
    label: 'AAC 192',
    shortLabel: 'AAC 192',
    tierLabel: 'AAC 192',
    transferLabel: 'AAC 192',
    subtitle: 'AAC 192 kbps',
    extension: 'm4a',
    mimeType: 'audio/mp4',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 192,
    maxSampleRate: 48000,
  ),

  /// MP3 320 kbps: what plays everywhere, for the same sound at more bytes.
  mp3At320(
    wire: 'mp3_320k',
    label: 'MP3 320',
    shortLabel: 'MP3 320',
    tierLabel: 'MP3 320',
    transferLabel: 'MP3 320',
    subtitle: 'MP3 320 kbps',
    extension: 'mp3',
    mimeType: 'audio/mpeg',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 320,
    maxSampleRate: 48000,
  ),

  /// MP3 256 kbps: what plays everywhere, for the same sound at more bytes.
  mp3At256(
    wire: 'mp3_256k',
    label: 'MP3 256',
    shortLabel: 'MP3 256',
    tierLabel: 'MP3 256',
    transferLabel: 'MP3 256',
    subtitle: 'MP3 256 kbps',
    extension: 'mp3',
    mimeType: 'audio/mpeg',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 256,
    maxSampleRate: 48000,
  ),

  /// MP3 192 kbps: what plays everywhere, for the same sound at more bytes.
  mp3At192(
    wire: 'mp3_192k',
    label: 'MP3 192',
    shortLabel: 'MP3 192',
    tierLabel: 'MP3 192',
    transferLabel: 'MP3 192',
    subtitle: 'MP3 192 kbps',
    extension: 'mp3',
    mimeType: 'audio/mpeg',
    isLossy: true,
    transcodes: true,
    bitrateKbps: 192,
    maxSampleRate: 48000,
  ),

  /// Highest-quality VBR AAC in M4A (CoreAudio `aac_at` VBR mode on macOS,
  /// 320 kbps fallback with ffmpeg's built-in AAC encoder).
  aacVbr(
    wire: 'aac_vbr_max',
    label: 'AAC VBR',
    shortLabel: 'AAC VBR',
    tierLabel: 'AAC VBR',
    transferLabel: 'AAC VBR',
    subtitle: 'AAC VBR (highest)',
    extension: 'm4a',
    mimeType: 'audio/mp4',
    isLossy: true,
    transcodes: true,
    vbr: true,
    maxSampleRate: 48000,
  );

  const FormatProfile({
    required this.wire,
    this.tierKey,
    required this.label,
    required this.shortLabel,
    required this.tierLabel,
    required this.transferLabel,
    required this.subtitle,
    this.extension,
    this.mimeType,
    required this.isLossy,
    required this.transcodes,
    this.bitDepth,
    this.sampleRate,
    this.maxSampleRate,
    this.bitrateKbps,
    this.vbr = false,
  });

  /// Canonical wire identifier used in transfers, jobs, host conversion and
  /// per-device format settings.
  final String wire;

  /// Download tier key persisted in `general.default_quality` and used by
  /// download queues (`'mp3'`, `'cd'`, `'hires'`), or `null` if this profile
  /// is not a download tier.
  final String? tierKey;

  /// Descriptive display label (`CD (16-bit FLAC)`, `High (AAC 320)`…).
  final String label;

  /// Compact choice label for pickers and per-device settings (`Original`,
  /// `CD`, `High`, `AAC 256`, `AAC 192`, `AAC VBR`, `Hi-Res`).
  final String shortLabel;

  /// Download tier title (`High`, `CD Quality`, `Hi-Res`).
  final String tierLabel;

  /// Short format badge/notification label (`AAC 320`, `FLAC 16-bit`, …).
  final String transferLabel;

  /// Default explanatory subtitle (`16-bit FLAC`, `MP3 / AAC 320 kbps`…).
  final String subtitle;

  /// Output file extension without dot when [transcodes] is true (`flac`,
  /// `m4a` or `mp3`), or `null` when the source file is kept as-is.
  final String? extension;

  /// Output MIME type when [transcodes] is true, or `null` when source-bound.
  final String? mimeType;

  /// True for lossy profiles (AAC). Under 5.2 C7, a lossy copy never counts
  /// as a copy of a lossless file for the last-copy rule.
  final bool isLossy;

  /// True when a host can transcode audio into this profile via ffmpeg.
  final bool transcodes;

  /// Target bit depth in bits, when lossless-scoped (`16` for CD, `24` for
  /// Hi-Res).
  final int? bitDepth;

  /// Fixed output sample rate in Hz (`44100` for CD), or `null` when
  /// source-dependent.
  final int? sampleRate;

  /// Maximum output sample rate in Hz (`44100` for CD, `48000` for AAC), or
  /// `null` when unconstrained.
  final int? maxSampleRate;

  /// Target CBR bitrate in kbps (`320`, `256`, `192`), or `null` for lossless
  /// or VBR profiles.
  final int? bitrateKbps;

  /// True for variable-bitrate profiles ([aacVbr]).
  final bool vbr;

  /// Whether this profile preserves lossless audio (never converts lossless
  /// to lossy).
  bool get preservesLossless => !isLossy;

  /// Opus, which an iPhone doesn't play from an MP4 and a phone's own
  /// converter doesn't make.
  bool get isOpus => switch (this) {
    opus256 || opus192 || opus160 => true,
    _ => false,
  };

  /// MP3, which a phone's own converter doesn't make.
  bool get isMp3 => switch (this) {
    mp3At320 || mp3At256 || mp3At192 => true,
    _ => false,
  };

  /// Only a computer makes it: a phone has no encoder for it.
  bool get byComputer => isOpus || isMp3;

  /// The file type it is chosen by.
  FormatFamily get family => isOpus
      ? FormatFamily.opus
      : isMp3
      ? FormatFamily.mp3
      : this == cd
      ? FormatFamily.cd
      : isLossy
      ? FormatFamily.aac
      : FormatFamily.original;

  /// The codec of the files it makes, as the catalogue names it; null for
  /// one that makes none.
  String? get codec => switch (family) {
    FormatFamily.original => null,
    FormatFamily.cd => 'FLAC',
    FormatFamily.opus => 'OPUS',
    FormatFamily.aac => 'AAC',
    FormatFamily.mp3 => 'MP3',
  };

  /// What a smaller copy can be, by type and then bitrate: what the
  /// household's default is one of ([smaller]).
  static const List<FormatProfile> smallerFormats = [
    opus160,
    opus192,
    opus256,
    aac192,
    aac256,
    high,
    mp3At192,
    mp3At256,
    mp3At320,
  ];

  /// The household's default for a smaller copy from what is stored of it:
  /// [suggested] while nobody chose. An iPhone plays no Opus, and takes the
  /// AAC that sounds about the same.
  static FormatProfile smaller(Object? stored, {bool iphone = false}) {
    final f = tryParse(stored);
    if (f == null || !smallerFormats.contains(f)) {
      return suggested(iphone: iphone);
    }
    if (!iphone) return f;
    return switch (f) {
      opus160 => aac192,
      opus192 => aac256,
      opus256 => high,
      _ => f,
    };
  }

  /// What choosing type [to] gives when this one was chosen: [usual] when it
  /// is of that type, else the nearest bitrate there is.
  FormatProfile inFamily(
    FormatFamily to, {
    FormatProfile? usual,
    Iterable<FormatProfile> among = smallerFormats,
  }) {
    if (to == FormatFamily.original) return original;
    if (to == FormatFamily.cd) return cd;
    if (usual != null && usual.family == to && among.contains(usual)) {
      return usual;
    }
    final near = bitrateKbps ?? 256;
    return among
        .where((f) => f.family == to)
        .reduce(
          (a, b) =>
              (b.bitrateKbps! - near).abs() < (a.bitrateKbps! - near).abs()
              ? b
              : a,
        );
  }

  /// Whether this profile is one of the three download tiers.
  bool get isDownloadTier => tierKey != null;

  /// Default transfer profile (preserves existing Companion `'aac_vbr_max'`).
  static const FormatProfile defaultTransfer = FormatProfile.aacVbr;

  /// Default per-device storage format (5.2 C7).
  static const FormatProfile defaultDevice = FormatProfile.original;

  /// Default explicit conversion target.
  static const FormatProfile defaultConversion = FormatProfile.high;

  /// Default `general.default_quality` setting value (`""` = ask every time).
  static const String defaultDownloadTierSetting = '';

  /// Download tiers in sheet order: High, CD Quality, Hi-Res.
  static const List<FormatProfile> downloadTiers = [high, cd, hiRes];

  /// Valid `general.default_quality` / tier keys (`'mp3'`, `'cd'`, `'hires'`).
  static const Set<String> downloadTierKeys = {'mp3', 'cd', 'hires'};

  /// The qualities a device can keep its songs in (5.2 C7), the only list
  /// of them: every screen, the command line and the settings read it.
  static const List<FormatProfile> deviceFormats = [
    original,
    cd,
    opus256,
    opus192,
    opus160,
    high,
    aac256,
    aac192,
    mp3At320,
    mp3At256,
    mp3At192,
  ];

  /// [deviceFormats] for a device; an iPhone plays no Opus.
  static List<FormatProfile> keepable({bool iphone = false}) => [
    for (final f in deviceFormats)
      if (!iphone || !f.isOpus) f,
  ];

  /// The one suggested when songs should take less room.
  static FormatProfile suggested({bool iphone = false}) =>
      iphone ? aac256 : opus192;

  /// Profiles selectable for host transfers.
  static const List<FormatProfile> transferProfiles = [
    original,
    cd,
    high,
    aac256,
    aac192,
    aacVbr,
  ];

  /// Profiles that perform ffmpeg transcoding.
  static const List<FormatProfile> conversionProfiles = [
    cd,
    high,
    aac256,
    aac192,
    aacVbr,
  ];

  /// Whether files a device holds can be made into [f]: what Convert copies
  /// offers, and every quality a drive can keep its songs in (5.3).
  static bool convertsHere(FormatProfile f) =>
      f.transcodes &&
      (conversionProfiles.contains(f) || deviceFormats.contains(f));

  static final Set<String> conversionWires = {
    for (final f in [...conversionProfiles, ...deviceFormats])
      if (f.transcodes) f.wire,
  };

  /// Wire-key to transfer-badge label map for all transcoding profiles
  /// (direct replacement for `_qualityLabels` in `sync_manager.dart`).
  static const Map<String, String> qualityLabels = {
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
  };

  /// Parse a wire key, download tier key, or common alias. Returns `null`
  /// when empty or unrecognised.
  static FormatProfile? tryParse(Object? raw) {
    if (raw is FormatProfile) return raw;
    if (raw is! String) return null;
    final key = raw.trim().toLowerCase();
    if (key.isEmpty) return null;
    return switch (key) {
      'original' => original,
      'hires' || 'hi_res' || 'hi-res' => hiRes,
      'flac_16' || 'cd' || 'flac_16_44' || 'cd_flac' => cd,
      'aac_320k' || 'mp3' || 'high' => high,
      'aac_256k' => aac256,
      'opus_256k' => opus256,
      'opus_192k' => opus192,
      'opus_160k' => opus160,
      'mp3_320k' => mp3At320,
      'mp3_256k' => mp3At256,
      'mp3_192k' => mp3At192,
      'aac_192k' => aac192,
      'aac_vbr_max' || 'aac_vbr' => aacVbr,
      _ => null,
    };
  }

  /// Parse [raw] into a [FormatProfile], returning [fallback] (default
  /// [original]) when null, empty or unrecognised.
  static FormatProfile parse(
    Object? raw, {
    FormatProfile fallback = FormatProfile.original,
  }) => tryParse(raw) ?? fallback;

  /// Strictly parse a download tier key (`'mp3'`, `'cd'`, `'hires'`). Returns
  /// `null` for `""` ("Ask every time") or non-tier values.
  static FormatProfile? tryParseTier(Object? raw) {
    if (raw is FormatProfile) return raw.isDownloadTier ? raw : null;
    if (raw is! String) return null;
    final key = raw.trim().toLowerCase();
    return switch (key) {
      'mp3' => high,
      'cd' => cd,
      'hires' => hiRes,
      _ => null,
    };
  }

  /// Normalise `general.default_quality` into `'mp3'`, `'cd'`, `'hires'`, or
  /// `null` ("Ask every time").
  static String? normalizedDownloadTierKey(String? raw) =>
      tryParseTier(raw)?.tierKey;

  /// Human-readable label for a transfer quality key; falls back to the
  /// uppercased [sourceExtension] (or [originalFallback]) for non-transcoding
  /// transfers.
  static String transferLabelFor(
    Object? rawQuality, {
    String? sourceExtension,
    String originalFallback = 'Original',
  }) {
    final p = tryParse(rawQuality);
    if (p != null && p.transcodes) return p.transferLabel;
    final ext = _cleanExtension(sourceExtension);
    if (ext.isNotEmpty) return ext.toUpperCase();
    if (p == hiRes) return hiRes.transferLabel;
    return originalFallback;
  }

  /// Source-aware subtitle for the download quality sheet (5.2 C1 / C6).
  ///
  /// - [hiRes]: Soulseek keeps the best copy as-is.
  /// - [high]: Soulseek converts lossless to AAC 320 when needed.
  /// - All other profiles return [subtitle].
  String subtitleForSources(Iterable<String> sources) {
    final norm = {
      for (final s in sources)
        if (s.trim().isNotEmpty) s.trim().toLowerCase(),
    };
    if (this == hiRes) {
      if (norm.length == 1 && norm.contains('soulseek')) {
        return 'Best available, as it is';
      }
      return subtitle;
    }
    if (this == high) {
      if (norm.contains('soulseek')) {
        return 'MP3 / AAC 320 kbps (converted if needed)';
      }
      return subtitle;
    }
    return subtitle;
  }

  /// Output file extension (without leading dot) for a source whose extension
  /// is [sourceExtension].
  String outputExtensionFor(String sourceExtension) =>
      extension ?? _cleanExtension(sourceExtension);

  /// Whether [source] should be converted to satisfy this profile under 5.2
  /// rule 5 ("converting never makes a file better than its source").
  ///
  /// - [original] and [hiRes] never convert.
  /// - [cd] converts lossless files that are not already <= 16-bit / 44.1 kHz
  ///   FLAC (e.g. 24-bit or > 44.1 kHz FLAC, WAV, ALAC), and never upsamples
  ///   lossy files.
  /// - Lossy profiles convert lossless files only: made from an MP3 or an
  ///   AAC they would lose a second time. Such a file stays as it is, unless
  ///   it is converted by hand ([smallerByHand]).
  bool needsConversion(AudioQuality source) {
    if (!transcodes) return false;
    if (this == cd) {
      if (!source.lossless) return false;
      final alreadyCdFlac =
          source.extension.toLowerCase() == 'flac' &&
          source.bitDepth != null &&
          source.bitDepth! <= 16 &&
          source.sampleRate != null &&
          source.sampleRate! <= 44100;
      return !alreadyCdFlac;
    }
    return source.lossless;
  }

  /// [needsConversion], or a lossy file of a higher bitrate than this one:
  /// only for Convert copies, which says what a second loss means first.
  bool smallerByHand(AudioQuality source) =>
      needsConversion(source) ||
      (!source.lossless &&
          isLossy &&
          (source.bitRate ?? 0) > (bitrateKbps ?? 1 << 30));

  /// Whether storing [source] under this profile yields a lossless copy that
  /// can satisfy the last-copy rule for a lossless song (5.2 C7).
  ///
  /// Strictly `false` whenever [isLossy] is true or [source] is not lossless
  /// (including [AudioQuality.unknown]): a lossy copy never counts as a copy
  /// of a lossless file, and converting a lossy source never makes it lossless.
  bool countsAsLosslessCopyOf(AudioQuality source) =>
      source.lossless && !isLossy;

  /// Audio codec/rate/bitrate arguments for ffmpeg (excluding input/output
  /// paths, stream mapping and container flags).
  ///
  /// Returns an empty list when [transcodes] is false.
  List<String> ffmpegEncoderArgs({
    bool hasAacAt = false,
    int? sourceSampleRate,
  }) {
    if (!transcodes) return const [];
    if (this == cd) {
      return const ['-c:a', 'flac', '-sample_fmt', 's16', '-ar', '44100'];
    }
    if (isOpus) {
      // [OpusMp4] counts on every packet being the same size.
      return [
        ...['-c:a', 'libopus', '-b:a', '${bitrateKbps}k', '-vbr', 'off'],
        ...const ['-frame_duration', '20', '-ar', '48000', '-ac', '2'],
      ];
    }
    final cap = maxSampleRate;
    if (isMp3) {
      return [
        ...['-c:a', 'libmp3lame', '-b:a', '${bitrateKbps}k', '-ac', '2'],
        if (cap != null && (sourceSampleRate ?? 0) > cap) ...['-ar', '$cap'],
      ];
    }
    final encoder = hasAacAt ? 'aac_at' : 'aac';
    return [
      '-c:a',
      encoder,
      if (cap != null && (sourceSampleRate ?? 0) > cap) ...['-ar', '$cap'],
      ...switch ((hasAacAt, this)) {
        (true, aacVbr) => const [
          '-aac_at_mode',
          '3',
          '-q:a',
          '0',
          '-aac_at_quality',
          '0',
        ],
        (false, aacVbr) || (_, high) => const ['-b:a', '320k'],
        (_, aac256) => const ['-b:a', '256k'],
        (_, aac192) => const ['-b:a', '192k'],
        _ => const <String>[],
      },
    ];
  }

  /// Muxer/container flags for ffmpeg (MP4 `+faststart` for M4A, the tag
  /// version for MP3; empty for FLAC or non-transcoding profiles).
  List<String> ffmpegContainerArgs() => extension == 'm4a'
      ? [
          // By its name ffmpeg makes an M4A for iPods, which takes no Opus.
          if (isOpus) ...const ['-f', 'mp4'],
          ...const ['-movflags', '+faststart'],
        ]
      // The tags older players and car stereos read.
      : isMp3
      ? const ['-id3v2_version', '3']
      : const [];

  /// Complete ffmpeg argument list to convert [src] into [out].
  ///
  /// Throws [StateError] when [transcodes] is false ([original], [hiRes]).
  List<String> ffmpegArgs(
    String src,
    String out, {
    bool hasAacAt = false,
    int? sourceSampleRate,
    bool includeArt = true,
  }) {
    if (!transcodes) {
      throw StateError('FormatProfile.$name does not transcode');
    }
    return [
      '-y',
      '-hide_banner',
      '-loglevel',
      'error',
      '-i',
      src,
      ...ffmpegEncoderArgs(
        hasAacAt: hasAacAt,
        sourceSampleRate: sourceSampleRate,
      ),
      '-map',
      '0:a:0',
      if (includeArt) ...const [
        '-map',
        '0:v:0?',
        '-c:v',
        'copy',
        '-disposition:v:0',
        'attached_pic',
      ],
      '-map_metadata',
      '0',
      ...ffmpegContainerArgs(),
      out,
    ];
  }

  /// JSON representation for RPC responses and Companion UI consumption.
  Map<String, Object?> toJson() => {
    'wire': wire,
    'tier_key': ?tierKey,
    'label': label,
    'short_label': shortLabel,
    'tier_label': tierLabel,
    'transfer_label': transferLabel,
    'subtitle': subtitle,
    'extension': ?extension,
    'mime_type': ?mimeType,
    'lossy': isLossy,
    'transcodes': transcodes,
    'bit_depth': ?bitDepth,
    'sample_rate': ?sampleRate,
    'max_sample_rate': ?maxSampleRate,
    'bitrate_kbps': ?bitrateKbps,
    if (vbr) 'vbr': true,
  };
}

String _cleanExtension(String? ext) {
  if (ext == null) return '';
  var s = ext.trim();
  while (s.startsWith('.')) {
    s = s.substring(1);
  }
  return s.toLowerCase();
}

/// Normalise a per-device "Keep files here as" choice to
/// [FormatProfile.deviceFormats], defaulting to [FormatProfile.original] for
/// null, empty or unsupported values (5.2 C7).
FormatProfile parseDeviceKeepFormat(Object? raw) {
  final p = FormatProfile.tryParse(raw);
  return (p != null && FormatProfile.deviceFormats.contains(p))
      ? p
      : FormatProfile.defaultDevice;
}

/// Where conversion for a transfer or download runs (5.2 C7).
enum ConversionSite {
  /// No conversion needed (source already satisfies target format or rule 5).
  none,

  /// Sender host converts before transmitting (sender has ffmpeg).
  sender,

  /// Receiving device converts after receiving (e.g. phone via MediaCodec when
  /// sender has no ffmpeg).
  receiver,

  /// Local device converts after downloading into its library.
  local,
}

/// Resolved conversion decision for one file under 5.2 D1, rule 5, C3 and C7.
class ConversionPlan {
  const ConversionPlan({required this.target, required this.site, this.reason});

  /// Effective format target ([FormatProfile.original] when kept as-is under
  /// rule 5, or the requested target when [site] is [ConversionSite.none] due
  /// to a platform capability limit such as no FLAC resampler on Android).
  final FormatProfile target;

  /// Where conversion runs ([ConversionSite.none] when no conversion runs).
  final ConversionSite site;

  /// Plain-language explanation when conversion is skipped for a capability
  /// reason (e.g. phone keeping 24-bit FLAC because it has no resampler).
  final String? reason;

  bool get shouldConvert => site != ConversionSite.none;
  bool get convertOnSender => site == ConversionSite.sender;
  bool get convertOnReceiver => site == ConversionSite.receiver;
  bool get convertLocally => site == ConversionSite.local;

  @override
  bool operator ==(Object other) =>
      other is ConversionPlan &&
      other.target == target &&
      other.site == site &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(target, site, reason);

  @override
  String toString() =>
      'ConversionPlan(target: ${target.wire}, site: ${site.name}'
      '${reason != null ? ', reason: $reason' : ''})';
}

const _phoneMakesNoneReason =
    'Kept as it is: a computer makes the smaller copy';

const _phoneNoFlacResamplerReason =
    'Kept lossless as-is: this phone has no FLAC resampler';

int _formatCeilingRank(FormatProfile p) => switch (p) {
  FormatProfile.original => 100,
  FormatProfile.hiRes => 90,
  FormatProfile.cd => 80,
  FormatProfile.aacVbr => 75,
  FormatProfile.high => 70,
  FormatProfile.mp3At320 => 68,
  FormatProfile.opus256 => 65,
  FormatProfile.aac256 => 60,
  FormatProfile.opus192 => 58,
  FormatProfile.mp3At256 => 56,
  FormatProfile.aac192 => 50,
  FormatProfile.opus160 => 48,
  FormatProfile.mp3At192 => 46,
};

/// Resolve the effective download target from a device's "Keep files here as"
/// rule ([deviceFormat]) and an optional [requestedTier] (5.2 D1 / C7 / rule 5).
///
/// - [FormatProfile.original] means no limit.
/// - When both are constrained, returns the lower of the two (e.g. Hi-Res tier
///   on a device keeping High yields High; High tier on a device keeping
///   Original yields High).
/// - When [source] is provided, never returns anything better than [source]:
///   if [source] would not be converted under the combined target (e.g. a
///   256 kbps MP3 under High, or a 16-bit/44.1 kHz FLAC under CD), returns
///   [FormatProfile.original].
FormatProfile effectiveDownloadFormat({
  required FormatProfile deviceFormat,
  FormatProfile? requestedTier,
  AudioQuality? source,
}) {
  final FormatProfile combined;
  if (requestedTier == null || requestedTier == FormatProfile.original) {
    combined = deviceFormat;
  } else if (deviceFormat == FormatProfile.original) {
    combined = requestedTier;
  } else {
    combined =
        _formatCeilingRank(deviceFormat) <= _formatCeilingRank(requestedTier)
        ? deviceFormat
        : requestedTier;
  }
  if (source == null) return combined;
  if (combined == FormatProfile.hiRes && !source.lossless) {
    return FormatProfile.original;
  }
  if (combined.transcodes && !combined.needsConversion(source)) {
    return FormatProfile.original;
  }
  return combined;
}

/// Resolve C7's conversion policy for a copy sent from one device to another:
/// converted by the sender when it has ffmpeg, else by the receiving device
/// (receiving phone via MediaCodec for AAC; keeping 24-bit FLAC as-is when no
/// FLAC resampler is available).
ConversionPlan planTransferConversion({
  required AudioQuality source,
  required FormatProfile targetFormat,
  required bool senderHasFfmpeg,
  bool receiverIsPhone = true,
  bool receiverHasFfmpeg = false,
}) {
  if (!targetFormat.needsConversion(source)) {
    return const ConversionPlan(
      target: FormatProfile.original,
      site: ConversionSite.none,
    );
  }
  if (senderHasFfmpeg) {
    return ConversionPlan(target: targetFormat, site: ConversionSite.sender);
  }
  if (receiverHasFfmpeg) {
    return ConversionPlan(target: targetFormat, site: ConversionSite.receiver);
  }
  if (receiverIsPhone) {
    if (targetFormat.byComputer) {
      return ConversionPlan(
        target: targetFormat,
        site: ConversionSite.none,
        reason: _phoneMakesNoneReason,
      );
    }
    if (targetFormat.isLossy) {
      return ConversionPlan(
        target: targetFormat,
        site: ConversionSite.receiver,
      );
    }
    if (targetFormat == FormatProfile.cd) {
      return const ConversionPlan(
        target: FormatProfile.cd,
        site: ConversionSite.none,
        reason: _phoneNoFlacResamplerReason,
      );
    }
  }
  return ConversionPlan(
    target: targetFormat,
    site: ConversionSite.none,
    reason: 'No converter available on sender or receiver',
  );
}

/// Resolve C7's conversion policy for a download made directly on a device.
///
/// Combines [deviceFormat] and [requestedTier] via [effectiveDownloadFormat].
/// On a phone (`isPhone == true`, without ffmpeg), AAC targets run locally via
/// MediaCodec (C3) while 16-bit FLAC stays unconverted with an explanation
/// because Android has no FLAC resampler.
ConversionPlan planLocalDownloadConversion({
  required AudioQuality source,
  required FormatProfile deviceFormat,
  FormatProfile? requestedTier,
  required bool hasFfmpeg,
  bool isPhone = false,
  bool byHand = false,
}) {
  final target = effectiveDownloadFormat(
    deviceFormat: deviceFormat,
    requestedTier: requestedTier,
    source: byHand ? null : source,
  );
  if (!(byHand
      ? target.smallerByHand(source)
      : target.needsConversion(source))) {
    return const ConversionPlan(
      target: FormatProfile.original,
      site: ConversionSite.none,
    );
  }
  if (hasFfmpeg) {
    return ConversionPlan(target: target, site: ConversionSite.local);
  }
  if (isPhone) {
    // It waits for a computer to hold it, which then makes the copy.
    if (target.byComputer) {
      return ConversionPlan(
        target: target,
        site: ConversionSite.none,
        reason: _phoneMakesNoneReason,
      );
    }
    if (target.isLossy) {
      return ConversionPlan(target: target, site: ConversionSite.local);
    }
    if (target == FormatProfile.cd) {
      return const ConversionPlan(
        target: FormatProfile.cd,
        site: ConversionSite.none,
        reason: _phoneNoFlacResamplerReason,
      );
    }
  }
  return ConversionPlan(
    target: target,
    site: ConversionSite.none,
    reason: 'No converter available on this device',
  );
}
