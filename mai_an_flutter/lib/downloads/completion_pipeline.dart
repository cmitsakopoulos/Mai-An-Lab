import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:maian_native/maian_native.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        ConversionPlan,
        ConversionSite,
        FormatProfile,
        effectiveDownloadFormat,
        fileFactsOf,
        planLocalDownloadConversion,
        planTransferConversion,
        songTagsOf,
        songUidOf;
import 'package:mai_an_core/search_result.dart' show AudioQuality;

import '../convert/convert.dart';
import '../data/scan_writes.dart' show ScannedTrack;
import '../scan/library_scanner.dart' show formatOf, kScanExtensions;
import '../scan/tinytag.dart';
import '../sources/metadata_objects.dart';
import '../sources/tagger.dart';
import '../sources/streamrip_api.dart' show TrackTagWriter;
import 'companion_download.dart' show DownloadProgress, JobCancelled;
import 'file_names.dart';

/// Error raised by [DownloadCompletionPipeline] when verification, conversion,
/// tagging, or filing fails. The original raw downloaded file is always
/// preserved untouched on failure.
class DownloadCompletionException implements Exception {
  const DownloadCompletionException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// Inputs for a single track passing through the C2 after-download pipeline.
class DownloadCompletionRequest {
  const DownloadCompletionRequest({
    required this.sourcePath,
    required this.source,
    required this.targetDir,
    this.requestedTier,
    this.deviceFormat = FormatProfile.original,
    this.metadata,
    this.coverPath,
    this.coverBytes,
    this.alreadyPresent = false,
    this.fallbackHintPath,
    this.onProgress,
    this.onPauseChanged,
    this.cancel,
    this.isCancelled,
    this.replaceCopy,
    this.songUid,
    this.senderFormat,
  });

  /// Raw downloaded file on disk (e.g. `Music/Soulseek/...` or downloaded
  /// provider file). Never deleted unless completion succeeds and the final
  /// path differs from [sourcePath].
  final String sourcePath;

  /// `'qobuz'`, `'deezer'`, `'soulseek'`, `'companion'`, or `'library'`.
  final String source;

  /// Target library / download directory where the finished file lands.
  final String targetDir;

  /// User-selected download tier (D1 / C1 / C6), or null for no tier cap.
  final FormatProfile? requestedTier;

  /// Per-device storage format rule (C7 `KeepHere.format`).
  final FormatProfile deviceFormat;

  /// Explicit provider tags if already known (Qobuz / Deezer / O6).
  final TrackMetadata? metadata;

  /// Explicit cover image file if already fetched by the acquisition step.
  final String? coverPath;
  final Uint8List? coverBytes;

  /// A Companion resend matched an existing library copy.
  final bool alreadyPresent;

  /// Optional hint path (such as a Soulseek peer virtual path) used alongside
  /// [sourcePath] when deriving fallback tags from folder and file names.
  final String? fallbackHintPath;

  final DownloadProgress? onProgress;
  final void Function(bool paused, String? reason)? onPauseChanged;
  final TranscodeCancel? cancel;
  final bool Function()? isCancelled;
  final Future<void> Function(ScannedTrack, AudioQuality)? replaceCopy;
  final String? songUid;
  final FormatProfile? senderFormat;
}

/// Verified outcome of [DownloadCompletionPipeline.complete].
class DownloadCompletionResult {
  const DownloadCompletionResult({
    required this.finalPath,
    required this.converted,
    required this.appliedFormat,
    required this.sourceQuality,
    required this.catalogued,
    required this.sourceRemoved,
    this.conversionNote,
    this.durationMs,
    this.inputDurationMs,
  });

  final String finalPath;
  final bool converted;
  final FormatProfile appliedFormat;
  final AudioQuality sourceQuality;
  final bool catalogued;
  final bool sourceRemoved;

  /// Plain-language note when conversion was skipped for a platform capability
  /// reason (e.g. 24-bit FLAC kept as-is under CD tier on Android).
  final String? conversionNote;

  final int? durationMs;
  final int? inputDurationMs;
}

typedef CatalogueTracksInserter = Future<bool> Function(List<ScannedTrack>);
typedef MediaFileScanner = Future<void> Function(String path);

/// Unified after-download completion pipeline for every phone download source
/// (PLAN_5.2_SEARCH.md stage C2 / U12):
///
///   1. Verify the downloaded audio file (exists, non-empty, readable).
///   2. Plan & optionally convert to the effective tier/device format
///      (`planLocalDownloadConversion` + C3 [Transcoder]).
///   3. Resolve & write tags and cover art (`tagFile`; source tags with
///      folder/filename fallback, preserving embedded FLAC or sidecar covers).
///   4. Name cleanly with `file_names.dart` and move atomically into the
///      library/download directory.
///   5. Insert directly into the catalogue, remove the original after the
///      write commits, then run Android media scan on the final path.
class DownloadCompletionPipeline {
  DownloadCompletionPipeline({
    Transcoder? transcoder,
    this.tagWriter = tagFile,
    this.catalogueInsert,
    this.mediaScan,
    this.isAppPrivate,
    this.onBeforeFile,
    this.isPhone = true,
  }) : _transcoder = transcoder ?? Transcoder();

  final Transcoder _transcoder;
  final TrackTagWriter tagWriter;
  final CatalogueTracksInserter? catalogueInsert;
  final MediaFileScanner? mediaScan;
  final bool Function(String path)? isAppPrivate;
  final Future<void> Function(String path)? onBeforeFile;
  final bool isPhone;

  /// Encodes a cache hit without consuming the cache's verified original.
  Future<void> keepCachedCopy(
    File file,
    String uid,
    String destination,
    FormatProfile format,
  ) async {
    final target = File(destination);
    final scratch = await target.parent.createTemp('.maian-kept-');
    try {
      final staged = await file.copy(
        '${scratch.path}/${target.uri.pathSegments.last}',
      );
      final result = await complete(
        DownloadCompletionRequest(
          sourcePath: staged.path,
          source: 'companion',
          targetDir: target.parent.path,
          deviceFormat: format,
          songUid: uid,
        ),
      );
      if (!result.catalogued) throw StateError('The library is unavailable.');
    } finally {
      await scratch.delete(recursive: true);
    }
  }

  /// Adapter matching O6's `downloadFromSource(..., completeTrack: ...)`
  /// closure signature (`Future<String> Function(String, TrackMetadata, String?)`).
  Future<String> completeTrack(
    String rawPath,
    TrackMetadata metadata,
    String? coverPath, {
    required String source,
    required String targetDir,
    FormatProfile? requestedTier,
    FormatProfile deviceFormat = FormatProfile.original,
    DownloadProgress? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
    TranscodeCancel? cancel,
    bool Function()? isCancelled,
  }) async {
    final result = await complete(
      DownloadCompletionRequest(
        sourcePath: rawPath,
        source: source,
        targetDir: targetDir,
        requestedTier: requestedTier,
        deviceFormat: deviceFormat,
        metadata: metadata,
        coverPath: coverPath,
        onProgress: onProgress,
        onPauseChanged: onPauseChanged,
        cancel: cancel,
        isCancelled: isCancelled,
      ),
    );
    return result.finalPath;
  }

  /// Runs the full 5-stage C2 completion pipeline for [request].
  Future<DownloadCompletionResult> complete(
    DownloadCompletionRequest request,
  ) async {
    bool cancelled() =>
        (request.cancel?.isCancelled ?? false) ||
        (request.isCancelled?.call() ?? false);

    void checkCancelled() {
      if (cancelled()) throw const JobCancelled();
    }

    checkCancelled();

    if (isAppPrivate?.call(request.targetDir) ?? false) {
      throw DownloadCompletionException(
        'app_private_target',
        'Refusing to file download into app-private storage: ${request.targetDir}',
      );
    }

    final srcFile = File(request.sourcePath);
    if (!srcFile.existsSync() || srcFile.lengthSync() <= 0) {
      throw DownloadCompletionException(
        'missing_source',
        'Downloaded source file is missing or empty: ${request.sourcePath}',
      );
    }
    final originalStat = request.replaceCopy == null
        ? null
        : srcFile.statSync();

    final srcExt = _extOf(request.sourcePath);
    if (srcExt.isEmpty || !kScanExtensions.contains('.$srcExt')) {
      throw DownloadCompletionException(
        'unreadable_audio',
        'Unsupported audio extension for ${request.sourcePath}',
      );
    }

    // ── Stage 1: Verify source audio & read tags/cover ─────────────────────
    request.onProgress?.call('Verifying', null, 'Checking downloaded file…');
    final TinyTag sourceTag;
    try {
      sourceTag = TinyTag.get(request.sourcePath);
    } catch (e) {
      throw DownloadCompletionException(
        'unreadable_audio',
        'Downloaded file could not be verified as valid audio: $e',
      );
    }

    checkCancelled();

    if ((sourceTag.duration ?? 0) <= 0) {
      throw const DownloadCompletionException(
        'unreadable_audio',
        'Downloaded file did not contain usable audio metadata.',
      );
    }
    final sourceQuality = AudioQuality(
      extension: srcExt,
      bitRate: sourceTag.bitrate?.round(),
      bitDepth: sourceTag.bitdepth,
      sampleRate: sourceTag.samplerate,
      lossless:
          sourceTag.isLossless ??
          AudioQuality.losslessExtensions.contains(srcExt),
    );

    final resolvedMeta = resolveTrackMetadata(
      explicit: request.metadata,
      tag: sourceTag,
      sourcePath: request.sourcePath,
      fallbackHintPath: request.fallbackHintPath,
    );

    if (request.alreadyPresent) {
      final track = _buildScannedTrack(
        srcFile.path,
        resolvedMeta,
        srcFile.path,
        songUid: request.songUid,
      );
      final indexed = await _catalogue(track);
      return DownloadCompletionResult(
        finalPath: srcFile.path,
        converted: false,
        appliedFormat: FormatProfile.original,
        sourceQuality: sourceQuality,
        catalogued: indexed,
        sourceRemoved: false,
      );
    }

    final targetDir = await Directory(
      request.targetDir,
    ).create(recursive: true);
    final scratch = await targetDir.createTemp('.maian-completion-');
    String? backupPath;
    String? publishedPath;
    var committed = false;

    try {
      // ── Stage 2: Plan & optionally convert (C6 + C7 + C3) ────────────────
      final ConversionPlan plan = request.source == 'companion'
          ? _receivedCopyPlan(request, sourceQuality)
          : planLocalDownloadConversion(
              source: sourceQuality,
              deviceFormat: request.deviceFormat,
              requestedTier: request.requestedTier,
              hasFfmpeg: false,
              isPhone: isPhone,
            );
      final shouldConvert = plan.convertLocally || plan.convertOnReceiver;

      if (request.source == 'library' && !plan.convertLocally) {
        throw DownloadCompletionException(
          'unchanged',
          plan.reason ?? 'The original already meets this format.',
        );
      }
      checkCancelled();
      final effectiveCoverPath = await _resolveCover(
        explicitCoverPath: request.coverPath,
        coverBytes: request.coverBytes,
        sourcePath: request.sourcePath,
        sourceExt: srcExt,
        scratchDir: scratch.path,
        converting: shouldConvert,
        peerFolder: request.source == 'soulseek',
      );
      checkCancelled();

      var converted = false;
      var appliedFormat = FormatProfile.original;
      int? durationMs;
      int? inputDurationMs;
      var currentPath = request.sourcePath;
      var currentExt = srcExt;

      if (shouldConvert && plan.target.isLossy) {
        final kbps = plan.target.bitrateKbps ?? kTranscodeDefaultKbps;
        final stagedConv = '${scratch.path}/converted.m4a';

        final linkedCancel = TranscodeCancel();
        void onExternalCancel() => linkedCancel.cancel();
        request.cancel?.addListener(onExternalCancel);
        Timer? cancelPoll;
        if (request.isCancelled != null) {
          cancelPoll = Timer.periodic(const Duration(milliseconds: 50), (_) {
            if (request.isCancelled!()) linkedCancel.cancel();
          });
        }
        if (cancelled()) linkedCancel.cancel();

        try {
          request.onProgress?.call(
            'Converting',
            0,
            'Converting to ${plan.target.shortLabel}…',
          );
          final outcome = await _transcoder.toAac(
            request.sourcePath,
            stagedConv,
            kbps: kbps,
            cancel: linkedCancel,
            onProgress: (frac) {
              final pct = (frac.clamp(0.0, 1.0) * 100).round();
              request.onProgress?.call(
                'Converting',
                pct,
                'Converting to ${plan.target.shortLabel} ($pct%)',
              );
            },
            onPauseChanged: (paused, reason) {
              request.onPauseChanged?.call(paused, reason);
              if (paused) {
                request.onProgress?.call(
                  'Paused',
                  null,
                  'Paused (low battery)',
                );
              } else {
                request.onProgress?.call(
                  'Converting',
                  null,
                  'Resuming ${plan.target.shortLabel} conversion…',
                );
              }
            },
          );

          if (outcome.cancelled || cancelled()) {
            throw const JobCancelled();
          }
          if (!outcome.ok || outcome.outputPath == null) {
            throw DownloadCompletionException(
              'conversion_failed',
              outcome.reason ??
                  'Conversion to ${plan.target.shortLabel} failed.',
            );
          }

          converted = true;
          appliedFormat = plan.target;
          durationMs = outcome.durationMs;
          inputDurationMs = outcome.inputDurationMs;
          currentPath = outcome.outputPath!;
          currentExt = 'm4a';
        } finally {
          cancelPoll?.cancel();
          request.cancel?.removeListener(onExternalCancel);
        }
      }

      checkCancelled();

      // ── Stage 3: Tag & embed cover ───────────────────────────────────────
      final needsTagging =
          converted ||
          request.metadata != null ||
          effectiveCoverPath != null ||
          !_hasBasicTags(sourceTag);

      final isTaggable = containerForPath(currentPath) != null;
      if (!converted) {
        currentPath = '${scratch.path}/audio.$currentExt';
        await srcFile.copy(currentPath);
      }

      if (needsTagging && isTaggable) {
        checkCancelled();
        request.onProgress?.call('Tagging', null, 'Writing tags and cover…');
        try {
          await tagWriter(currentPath, resolvedMeta, effectiveCoverPath);
        } catch (error) {
          throw DownloadCompletionException(
            'tagging_failed',
            'Failed to write tags to ${request.sourcePath}: $error',
          );
        }
      }

      checkCancelled();

      // Choose and claim the name without yielding to other completions.
      final finalPath = _chooseFinalPath(
        request: request,
        meta: resolvedMeta,
        finalExt: currentExt,
        converted: converted,
      );
      final verified = _buildScannedTrack(
        currentPath,
        resolvedMeta,
        finalPath,
        songUid: request.songUid,
      );
      if (originalStat != null) {
        final currentStat = srcFile.statSync();
        if (currentStat.type != FileSystemEntityType.file ||
            currentStat.size != originalStat.size ||
            currentStat.modified != originalStat.modified ||
            FileSystemEntity.isLinkSync(srcFile.path)) {
          throw const DownloadCompletionException(
            'changed',
            'The original file changed during conversion.',
          );
        }
      }
      if (onBeforeFile != null) await onBeforeFile!(finalPath);
      if (_canonicalPath(finalPath) == _canonicalPath(srcFile.path)) {
        backupPath = srcFile
            .renameSync('${scratch.path}/original.$srcExt')
            .path;
      }
      File(currentPath).renameSync(finalPath);
      publishedPath = finalPath;

      final replaceCopy = request.replaceCopy;
      final bool catalogued;
      if (replaceCopy != null) {
        await replaceCopy(verified, sourceQuality);
        catalogued = true;
      } else {
        catalogued = await _catalogue(verified);
      }
      committed = true;

      // Preserve the source until the verified output is filed and catalogued.
      var sourceRemoved = false;
      if (backupPath == null) {
        sourceRemoved = _deleteQuietly(srcFile.path);
      }

      if (mediaScan != null) {
        try {
          await mediaScan!(finalPath);
        } catch (e) {
          debugPrint('C2: media scan failed for $finalPath: $e');
        }
      }

      final summaryDetail = converted
          ? 'Saved · ${appliedFormat.shortLabel}'
          : (plan.reason ?? 'Download complete');
      request.onProgress?.call('Finished', 100, summaryDetail);

      return DownloadCompletionResult(
        finalPath: finalPath,
        converted: converted,
        appliedFormat: appliedFormat,
        sourceQuality: sourceQuality,
        conversionNote: plan.reason,
        catalogued: catalogued,
        sourceRemoved: sourceRemoved,
        durationMs: durationMs,
        inputDurationMs: inputDurationMs,
      );
    } finally {
      if (!committed) {
        if (publishedPath != null) _deleteQuietly(publishedPath);
        if (backupPath != null) {
          File(backupPath).renameSync(srcFile.path);
        }
      }
      try {
        scratch.deleteSync(recursive: true);
      } on FileSystemException catch (error) {
        debugPrint('Download staging cleanup failed: $error');
      }
    }
  }

  Future<bool> _catalogue(ScannedTrack track) async {
    final insert = catalogueInsert;
    if (insert == null) return false;
    if (!await insert([track])) {
      throw const DownloadCompletionException(
        'catalogue_failed',
        'The library is unavailable. The downloaded file was kept.',
      );
    }
    return true;
  }

  ConversionPlan _receivedCopyPlan(
    DownloadCompletionRequest request,
    AudioQuality source,
  ) {
    var target = effectiveDownloadFormat(
      deviceFormat: request.deviceFormat,
      requestedTier: request.requestedTier,
    );
    if (request.senderFormat == target && target.transcodes) {
      return const ConversionPlan(
        target: FormatProfile.original,
        site: ConversionSite.none,
      );
    }
    if (target == FormatProfile.aacVbr && isPhone) target = FormatProfile.high;
    return planTransferConversion(
      source: source,
      targetFormat: target,
      senderHasFfmpeg: false,
      receiverIsPhone: isPhone,
    );
  }

  String _chooseFinalPath({
    required DownloadCompletionRequest request,
    required TrackMetadata meta,
    required String finalExt,
    required bool converted,
  }) {
    // Companion transfers already have a collision-safe filename.
    if (!converted &&
        request.source == 'companion' &&
        _isInsideDir(request.sourcePath, request.targetDir)) {
      return normalizeNfc(request.sourcePath);
    }

    final String baseName;
    if (request.source == 'companion' || request.source == 'library') {
      final parts = pyPathParts(request.sourcePath);
      baseName = '${parts.stem}.$finalExt';
    } else {
      final title = meta.title.trim().isNotEmpty
          ? meta.title.trim()
          : 'Unknown';
      if (meta.tracknumber > 0) {
        final padded = meta.tracknumber.toString().padLeft(2, '0');
        baseName = '$padded. $title.$finalExt';
      } else {
        baseName = '$title.$finalExt';
      }
    }

    return availableDownloadPath(
      request.targetDir,
      baseName,
      sourcePath: request.source == 'library' ? null : request.sourcePath,
    );
  }

  ScannedTrack _buildScannedTrack(
    String path,
    TrackMetadata fallbackMeta,
    String finalPath, {
    String? songUid,
  }) {
    final st = FileStat.statSync(path);
    final mtime = st.modified.microsecondsSinceEpoch / 1e6;
    final fmt = formatOf(finalPath);
    final tag = TinyTag.get(path);
    if ((tag.duration ?? 0) <= 0) {
      throw const DownloadCompletionException(
        'unreadable_audio',
        'Tagged output did not contain usable audio metadata.',
      );
    }
    final title =
        _firstNonEmpty([tag.title, fallbackMeta.title]) ??
        pyPathParts(path).stem;
    final artist =
        _firstNonEmpty([
          tag.albumartist,
          tag.artist,
          fallbackMeta.album.artist,
          fallbackMeta.artist,
        ]) ??
        'Unknown Artist';
    final album =
        _firstNonEmpty([tag.album, fallbackMeta.album.album]) ??
        'Unknown Album';
    return ScannedTrack(
      title: title,
      artist: artist,
      album: album,
      year: _firstNonEmpty([tag.year, fallbackMeta.album.year]),
      genre: _firstNonEmpty([tag.genre, fallbackMeta.album.getGenres()]),
      duration: tag.duration!,
      path: finalPath,
      format: fmt,
      addedDate: mtime,
      bitrate: (tag.bitrate != null && tag.bitrate! > 0) ? tag.bitrate! : 0,
      trackNum:
          tag.track ??
          (fallbackMeta.tracknumber > 0 ? fallbackMeta.tracknumber : null),
      songTags: {
        'title': title,
        'artist': fallbackMeta.artist,
        'album_artist': artist,
        'album': album,
        if (fallbackMeta.tracknumber > 0) 'track_no': fallbackMeta.tracknumber,
        if (fallbackMeta.album.year.isNotEmpty) 'year': fallbackMeta.album.year,
        ...songTagsOf(tag),
      },
      songUid: songUid ?? songUidOf(tag),
      facts: fileFactsOf(tag, codec: fmt, mtime: mtime),
    );
  }
}

/// Reserve space for the extension and collision suffix before truncating
/// the title to the filesystem's UTF-8 byte limit.
String availableDownloadPath(String dir, String name, {String? sourcePath}) {
  final parts = pyPathParts(name.replaceAll('/', ''));
  final stem = cleanFilename(parts.stem);
  final bytes = utf8.encode(stem.isEmpty ? 'Unknown' : stem);
  for (var counter = 1; ; counter++) {
    final suffix = counter == 1 ? parts.suffix : ' ($counter)${parts.suffix}';
    final limit = 255 - utf8.encode(suffix).length;
    var end = bytes.length;
    if (end > limit) {
      end = limit;
      while (end > 0 && (bytes[end] & 0xc0) == 0x80) {
        end--;
      }
    }
    final path =
        '${_withSlash(dir)}${utf8.decode(bytes.sublist(0, end))}$suffix';
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
            FileSystemEntityType.notFound ||
        (sourcePath != null &&
            _canonicalPath(path) == _canonicalPath(sourcePath))) {
      return path;
    }
  }
}

const _genericFolderNames = <String>{
  'music',
  'soulseek',
  'downloads',
  'download',
  'complete',
  'completed',
  'flac',
  'mp3',
  'm4a',
  'aac',
  'wav',
  'lossless',
  'audio',
  'shared',
  'share',
  '0',
  'emulated',
  'storage',
  'sdcard',
};

final _discFolderRe = RegExp(r'^(?:cd|disc|disk)\s*\d+$', caseSensitive: false);

/// Resolves [TrackMetadata] from (1) explicit provider metadata, (2) source
/// file tags read by [TinyTag], and (3) folder & filename fallback parsing.
TrackMetadata resolveTrackMetadata({
  TrackMetadata? explicit,
  required TinyTag tag,
  required String sourcePath,
  String? fallbackHintPath,
}) {
  final parsed = parseFolderAndFilenameFallback(
    fallbackHintPath ?? sourcePath,
    secondaryPath: fallbackHintPath != null ? sourcePath : null,
  );

  final title =
      _firstNonEmpty([explicit?.title, tag.title, parsed.title]) ??
      pyPathParts(sourcePath).stem;
  final artist =
      _firstNonEmpty([
        explicit?.artist,
        tag.artist,
        tag.albumartist,
        parsed.artist,
      ]) ??
      'Unknown Artist';
  final albumArtist =
      _firstNonEmpty([
        explicit?.album.artist,
        tag.albumartist,
        tag.artist,
        explicit?.artist,
        parsed.artist,
      ]) ??
      artist;
  final albumTitle =
      _firstNonEmpty([explicit?.album.album, tag.album, parsed.album]) ??
      'Unknown Album';
  final year =
      _firstNonEmpty([explicit?.album.year, tag.year, parsed.year]) ?? '';
  final genre = _firstNonEmpty([explicit?.album.getGenres(), tag.genre]);
  final trackNum = _firstPositive([
    explicit?.tracknumber,
    tag.track,
    parsed.trackNumber,
  ]);
  final discNum = _firstPositive([explicit?.discnumber, tag.disc, 1]);
  final trackTotal = _firstPositive([
    explicit?.album.tracktotal,
    tag.trackTotal,
    0,
  ]);
  final discTotal = _firstPositive([
    explicit?.album.disctotal,
    tag.discTotal,
    0,
  ]);

  return TrackMetadata(
    id: explicit?.id ?? '',
    title: title,
    artist: artist,
    album: AlbumMetadata(
      id: explicit?.album.id ?? '',
      album: albumTitle,
      artist: albumArtist,
      year: year,
      tracktotal: trackTotal,
      disctotal: discTotal,
      genres: genre != null ? [genre] : explicit?.album.genres,
      copyright: explicit?.album.copyright,
    ),
    tracknumber: trackNum,
    discnumber: discNum,
    isrc: explicit?.isrc,
    composer: _firstNonEmpty([explicit?.composer, tag.composer]),
    lyrics: explicit?.lyrics,
  );
}

/// Parses fallback `(artist, album, title, trackNumber, year)` from a virtual
/// or local file path such as `@@music\Artist\Album (2022)\01 - Track.flac`
/// or `Music/Soulseek/Artist - Album/02. Song.flac`.
({String? artist, String? album, String? title, int? trackNumber, String? year})
parseFolderAndFilenameFallback(String path, {String? secondaryPath}) {
  final segs = [
    for (final s in path.split(RegExp(r'[\\/]')))
      if (s.trim().isNotEmpty && !s.startsWith('@@')) s.trim(),
  ];
  final fileName = segs.isNotEmpty
      ? segs.last
      : (secondaryPath != null ? pyPathParts(secondaryPath).name : path);
  var stem = pyPathParts(fileName).stem.trim();

  int? trackNum;
  final trackMatch = RegExp(
    r'^(\d{1,3})(?:\s*[-._)]\s*|\s+)(.+)$',
  ).firstMatch(stem);
  if (trackMatch != null) {
    trackNum = int.tryParse(trackMatch.group(1)!);
    stem = trackMatch.group(2)!.trim();
  }

  String? artist;
  String? title = stem.isNotEmpty ? stem : null;
  if (stem.contains(' - ')) {
    final idx = stem.indexOf(' - ');
    final left = stem.substring(0, idx).trim();
    final right = stem.substring(idx + 3).trim();
    if (left.isNotEmpty && right.isNotEmpty) {
      artist = left;
      title = right;
    }
  }

  // Meaningful ancestor folders (skip generic roots and "CD1"/"Disc 2").
  final dirs = <String>[
    for (var i = segs.length - 2; i >= 0; i--)
      if (!_isGenericFolder(segs[i])) segs[i],
  ];

  String? album;
  String? year;
  if (dirs.isNotEmpty) {
    final parent = dirs.first;
    final yearMatch = RegExp(
      r'[\(\[]?((?:19|20)\d{2})[\)\]]?',
    ).firstMatch(parent);
    if (yearMatch != null) {
      year = yearMatch.group(1);
    }
    final cleanedParent = parent
        .replaceAll(RegExp(r'\s*[\(\[]\s*(?:19|20)\d{2}\s*[\)\]]\s*$'), '')
        .trim();
    if (cleanedParent.contains(' - ')) {
      final idx = cleanedParent.indexOf(' - ');
      final left = cleanedParent.substring(0, idx).trim();
      final right = cleanedParent.substring(idx + 3).trim();
      if (left.isNotEmpty && right.isNotEmpty) {
        artist ??= left;
        album = right;
      } else {
        album = cleanedParent;
      }
    } else {
      album = cleanedParent.isNotEmpty ? cleanedParent : parent;
      if (artist == null && dirs.length >= 2) {
        artist = dirs[1];
      }
    }
  }

  return (
    artist: artist,
    album: album,
    title: title,
    trackNumber: trackNum,
    year: year,
  );
}

bool _isGenericFolder(String seg) {
  final lower = seg.trim().toLowerCase();
  if (lower.isEmpty || lower.startsWith('tmp') || lower.contains('temp')) {
    return true;
  }
  return _genericFolderNames.contains(lower) || _discFolderRe.hasMatch(lower);
}

// ── Cover discovery helpers (explicit -> embedded FLAC -> sidecar) ───────────

const _sidecarCoverNames = <String>[
  'cover.jpg',
  'cover.jpeg',
  'cover.png',
  'folder.jpg',
  'folder.jpeg',
  'folder.png',
  'front.jpg',
  'front.jpeg',
  'front.png',
  'album.jpg',
  'album.png',
];

Future<String?> _resolveCover({
  required String? explicitCoverPath,
  required Uint8List? coverBytes,
  required String sourcePath,
  required String sourceExt,
  required String scratchDir,
  required bool converting,
  required bool peerFolder,
}) async {
  if (explicitCoverPath != null && explicitCoverPath.isNotEmpty) {
    final f = File(explicitCoverPath);
    if (f.existsSync() && f.lengthSync() > 0) {
      return explicitCoverPath;
    }
  }

  final embedded =
      coverBytes ??
      (converting && sourceExt == 'flac'
          ? extractFlacPictureBytes(sourcePath)
          : null);
  if (embedded != null && embedded.isNotEmpty) {
    final ext = _looksLikePng(embedded) ? 'png' : 'jpg';
    final cover = File('$scratchDir/cover.$ext')..writeAsBytesSync(embedded);
    return cover.path;
  }

  if (converting &&
      (Platform.isAndroid || Platform.isIOS) &&
      sourceExt != 'flac') {
    try {
      final file = File(sourcePath);
      final art = await MaianNative.resolveArtwork(
        path: sourcePath,
        key:
            'download:$sourcePath:${file.lastModifiedSync().millisecondsSinceEpoch}',
      ).timeout(const Duration(seconds: 8));
      if (art != null && File(art).existsSync()) return art;
    } catch (error) {
      debugPrint('Could not read embedded artwork: $error');
    }
  }
  if (!peerFolder) return null;
  final parent = File(sourcePath).parent;
  if (parent.existsSync()) {
    try {
      final entries = parent.listSync(followLinks: false);
      final byLower = <String, String>{};
      for (final e in entries) {
        if (e is! File) continue;
        final name = pyPathParts(e.path).name.toLowerCase();
        byLower[name] = e.path;
      }
      for (final want in _sidecarCoverNames) {
        final match = byLower[want];
        if (match != null && File(match).lengthSync() > 0) {
          return match;
        }
      }
    } on FileSystemException {
      // Best effort.
    }
  }

  return null;
}

/// Extracts the first embedded `METADATA_BLOCK_PICTURE` (block type 6) image
/// payload from a FLAC file, or null if none is present.
Uint8List? extractFlacPictureBytes(String flacPath) {
  RandomAccessFile? raf;
  try {
    raf = File(flacPath).openSync();
    final magic = raf.readSync(4);
    if (magic.length < 4 ||
        magic[0] != 0x66 ||
        magic[1] != 0x4C ||
        magic[2] != 0x61 ||
        magic[3] != 0x43) {
      return null;
    }
    while (true) {
      final hdr = raf.readSync(4);
      if (hdr.length < 4) return null;
      final isLast = (hdr[0] & 0x80) != 0;
      final type = hdr[0] & 0x7F;
      final len = (hdr[1] << 16) | (hdr[2] << 8) | hdr[3];
      if (type == 6 && len > 32) {
        final data = raf.readSync(len);
        if (data.length < len) return null;
        final bd = ByteData.sublistView(data);
        var pos = 4; // skip picture type
        if (pos + 4 > len) return null;
        final mimeLen = bd.getUint32(pos);
        pos += 4 + mimeLen;
        if (pos + 4 > len) return null;
        final descLen = bd.getUint32(pos);
        pos += 4 + descLen + 16; // skip width/height/depth/colors
        if (pos + 4 > len) return null;
        final imgLen = bd.getUint32(pos);
        pos += 4;
        if (imgLen <= 0 || pos + imgLen > len) return null;
        return Uint8List.sublistView(data, pos, pos + imgLen);
      } else {
        raf.setPositionSync(raf.positionSync() + len);
      }
      if (isLast) return null;
    }
  } catch (_) {
    return null;
  } finally {
    try {
      raf?.closeSync();
    } catch (_) {}
  }
}

bool _looksLikePng(Uint8List b) =>
    b.length >= 4 &&
    b[0] == 0x89 &&
    b[1] == 0x50 &&
    b[2] == 0x4E &&
    b[3] == 0x47;

bool _hasBasicTags(TinyTag tag) =>
    (tag.title?.trim().isNotEmpty ?? false) &&
    ((tag.artist?.trim().isNotEmpty ?? false) ||
        (tag.albumartist?.trim().isNotEmpty ?? false));

String? _firstNonEmpty(List<String?> values) {
  for (final v in values) {
    final s = v?.trim();
    if (s != null && s.isNotEmpty) return s;
  }
  return null;
}

int _firstPositive(List<int?> values) {
  for (final v in values) {
    if (v != null && v > 0) return v;
  }
  return 0;
}

String _extOf(String path) {
  final suf = pyPathParts(path).suffix;
  return suf.startsWith('.') ? suf.substring(1).toLowerCase() : '';
}

String _withSlash(String dir) => dir.endsWith('/') ? dir : '$dir/';

String _canonicalPath(String path) {
  try {
    final f = File(path);
    if (f.existsSync()) return f.resolveSymbolicLinksSync();
  } catch (_) {}
  return File(path).absolute.uri.normalizePath().path;
}

bool _isInsideDir(String filePath, String dirPath) {
  final fileNorm = _canonicalPath(filePath);
  final dirNorm = _withSlash(_canonicalPath(dirPath));
  return fileNorm.startsWith(dirNorm);
}

bool _deleteQuietly(String path) {
  try {
    File(path).deleteSync();
    return true;
  } on FileSystemException {
    return false;
  }
}
