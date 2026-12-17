import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_core/search_result.dart' show AudioQuality;

import '../convert/convert.dart';
import '../data/scan_writes.dart' show ScannedTrack;
import '../scan/library_scanner.dart' show kScanExtensions;
import '../sources/metadata_objects.dart';
import '../sources/streamrip_api.dart' show TrackTagWriter;
import '../sources/tagger.dart';
import 'companion_download.dart' show DownloadProgress, JobCancelled;
import 'completion_pipeline.dart';
import 'file_names.dart';

/// Exact confirmed source identity carried from search/selection through
/// download, conversion, tagging, filing, and cataloguing.
class ConfirmedSourceIdentity {
  const ConfirmedSourceIdentity({
    required this.source,
    this.peer,
    this.remotePath,
    this.expectedSizeBytes,
    this.songUid,
    this.providerId,
  });

  /// Origin of the download (`'soulseek'`, `'qobuz'`, `'deezer'`, `'companion'`,
  /// `'library'`).
  final String source;

  /// Confirmed Soulseek peer username, when [source] is `'soulseek'`.
  final String? peer;

  /// Confirmed remote virtual path (Soulseek) or source URL/path.
  final String? remotePath;

  /// Confirmed remote file size in bytes when known before transfer.
  final int? expectedSizeBytes;

  /// Existing library song UID when transferring or converting a known song.
  final String? songUid;

  /// Provider track/album ID for Qobuz/Deezer items.
  final String? providerId;

  @override
  bool operator ==(Object other) =>
      other is ConfirmedSourceIdentity &&
      other.source == source &&
      other.peer == peer &&
      other.remotePath == remotePath &&
      other.expectedSizeBytes == expectedSizeBytes &&
      other.songUid == songUid &&
      other.providerId == providerId;

  @override
  int get hashCode => Object.hash(
    source,
    peer,
    remotePath,
    expectedSizeBytes,
    songUid,
    providerId,
  );

  @override
  String toString() =>
      'ConfirmedSourceIdentity(source: $source, peer: $peer, '
      'remotePath: $remotePath, expectedSizeBytes: $expectedSizeBytes, '
      'songUid: $songUid, providerId: $providerId)';
}

/// One track input for [FormatCompletionAdapter.completeSoulseekAlbum].
class AlbumTrackCompletionInput {
  const AlbumTrackCompletionInput({
    required this.sourcePath,
    required this.identity,
    this.metadata,
    this.coverPath,
    this.coverBytes,
  });

  final String sourcePath;
  final ConfirmedSourceIdentity identity;
  final TrackMetadata? metadata;
  final String? coverPath;
  final Uint8List? coverBytes;
}

/// Verified outcome of completing one downloaded or library track through
/// [FormatCompletionAdapter].
class FormatCompletionOutcome {
  const FormatCompletionOutcome({
    required this.finalPath,
    required this.converted,
    required this.appliedFormat,
    required this.sourceQuality,
    required this.catalogued,
    required this.sourceRemoved,
    required this.inputBytes,
    required this.outputBytes,
    required this.sourceIdentity,
    this.nonAudioPassThrough = false,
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
  final int inputBytes;
  final int outputBytes;
  final ConfirmedSourceIdentity sourceIdentity;

  /// True when a non-audio Soulseek file (e.g. PDF booklet, cover, text) was
  /// kept untouched without conversion or audio indexing.
  final bool nonAudioPassThrough;

  /// Truthful capability note when conversion was skipped or fell back.
  final String? conversionNote;

  final int? durationMs;
  final int? inputDurationMs;

  /// Positive when local conversion reduced stored bytes on the device.
  int get bytesSaved => inputBytes - outputBytes;
}

/// Aggregate outcome of completing a multi-track album download.
class AlbumCompletionOutcome {
  const AlbumCompletionOutcome({required this.tracks});

  final List<FormatCompletionOutcome> tracks;

  int get totalInputBytes =>
      tracks.fold<int>(0, (sum, t) => sum + t.inputBytes);

  int get totalOutputBytes =>
      tracks.fold<int>(0, (sum, t) => sum + t.outputBytes);

  int get totalBytesSaved => totalInputBytes - totalOutputBytes;

  int get convertedCount => tracks.where((t) => t.converted).length;

  List<String> get notes => [
    for (final t in tracks)
      if (t.conversionNote != null && t.conversionNote!.isNotEmpty)
        t.conversionNote!,
  ];
}

typedef DeviceFormatReader = FormatProfile Function();
typedef ConversionNoteCallback = void Function(String note);
typedef PlayabilityCheck = Future<bool> Function(String path);

/// Shared completion adapter and callback contract for iOS/Android format
/// conversion across:
/// - Both iPhone Soulseek search paths (direct and Companion-backed) plus
///   Search 5.2 inline Search
/// - Qobuz / Deezer provider downloads
/// - Companion transfers (respecting `senderFormat` when Companion converted)
/// - Stream-cache "Keep on this phone" (`keepCachedCopy`)
/// - Library "Convert copies" with C7 last-lossless-copy protection
class FormatCompletionAdapter {
  FormatCompletionAdapter({
    Transcoder? transcoder,
    DeviceFormatReader? deviceFormat,
    CatalogueTracksInserter? catalogueInsert,
    MediaFileScanner? mediaScan,
    TrackTagWriter tagWriter = tagFile,
    bool Function(String path)? isAppPrivate,
    bool? isPhone,
    TranscodeCapabilities? capabilities,
    this.playabilityCheck,
    this.onConversionNote,
  }) : _transcoder = transcoder ?? Transcoder(),
       _deviceFormat = deviceFormat ?? _defaultDeviceFormat,
       _capabilities = capabilities ?? TranscodeCapabilities.forPlatform(),
       pipeline = DownloadCompletionPipeline(
         transcoder: transcoder ?? Transcoder(),
         tagWriter: tagWriter,
         catalogueInsert: catalogueInsert,
         mediaScan: mediaScan,
         isAppPrivate: isAppPrivate,
         isPhone: isPhone ?? isLocalPhoneTranscoderSupported,
       );

  static FormatProfile _defaultDeviceFormat() => FormatProfile.original;

  final Transcoder _transcoder;
  final DeviceFormatReader _deviceFormat;
  final TranscodeCapabilities _capabilities;

  /// Optional native playability check (e.g. iOS `isPlayableDownload`) run
  /// before cataloguing pass-through/non-converted audio if desired.
  final PlayabilityCheck? playabilityCheck;

  /// Optional observer invoked whenever a truthful capability note is emitted.
  final ConversionNoteCallback? onConversionNote;

  /// Underlying unified 5.2 C2 completion pipeline.
  final DownloadCompletionPipeline pipeline;

  /// Synchronous baseline capabilities for UI labels and menu enablement.
  TranscodeCapabilities get capabilities => _capabilities;

  /// Queries live runtime codec capabilities from the native channel.
  Future<TranscodeCapabilities> runtimeCapabilities() =>
      _transcoder.capabilities();

  /// Whether local phone AAC conversion is active for this adapter.
  bool get isLocalConversionSupported =>
      pipeline.isPhone && _capabilities.supportsAacLc;

  /// Current synced per-device "Keep files here as" preference.
  FormatProfile get currentDeviceFormat => _deviceFormat();

  /// Whether [path] has an indexed audio extension handled by the audio
  /// completion pipeline.
  static bool isAudioPath(String path) {
    final ext = _extOf(path);
    return ext.isNotEmpty && kScanExtensions.contains('.$ext');
  }

  /// Completes a single Soulseek track from either iPhone search path (direct
  /// or Companion) while preserving [identity].
  ///
  /// Non-audio files (e.g. `.pdf`, `.jpg`, `.txt`) are returned untouched with
  /// [FormatCompletionOutcome.nonAudioPassThrough] set to `true`.
  Future<FormatCompletionOutcome> completeSoulseekTrack({
    required String sourcePath,
    required String targetDir,
    required ConfirmedSourceIdentity identity,
    FormatProfile? requestedTier,
    FormatProfile? deviceFormat,
    TrackMetadata? metadata,
    String? coverPath,
    Uint8List? coverBytes,
    DownloadProgress? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
    TranscodeCancel? cancel,
    bool Function()? isCancelled,
  }) async {
    final srcFile = File(sourcePath);
    final inputBytes = srcFile.existsSync() ? srcFile.lengthSync() : 0;

    if (!isAudioPath(sourcePath)) {
      return FormatCompletionOutcome(
        finalPath: sourcePath,
        converted: false,
        appliedFormat: FormatProfile.original,
        sourceQuality: AudioQuality.unknown,
        catalogued: false,
        sourceRemoved: false,
        inputBytes: inputBytes,
        outputBytes: inputBytes,
        sourceIdentity: identity,
        nonAudioPassThrough: true,
      );
    }

    return _completeAudio(
      request: DownloadCompletionRequest(
        sourcePath: sourcePath,
        source: identity.source,
        targetDir: targetDir,
        requestedTier: requestedTier,
        deviceFormat: deviceFormat ?? _deviceFormat(),
        metadata: metadata,
        coverPath: coverPath,
        coverBytes: coverBytes,
        fallbackHintPath: identity.remotePath,
        songUid: identity.songUid,
        onProgress: onProgress,
        onPauseChanged: onPauseChanged,
        cancel: cancel,
        isCancelled: isCancelled,
      ),
      identity: identity,
      inputBytes: inputBytes,
    );
  }

  /// Completes all tracks of a Soulseek album sequentially, preserving each
  /// track's exact [ConfirmedSourceIdentity] and leaving unfinished originals
  /// untouched if cancelled or if an error occurs.
  Future<AlbumCompletionOutcome> completeSoulseekAlbum({
    required List<AlbumTrackCompletionInput> tracks,
    required String targetDir,
    FormatProfile? requestedTier,
    FormatProfile? deviceFormat,
    DownloadProgress? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
    TranscodeCancel? cancel,
    bool Function()? isCancelled,
  }) async {
    final outcomes = <FormatCompletionOutcome>[];
    for (final track in tracks) {
      if ((cancel?.isCancelled ?? false) || (isCancelled?.call() ?? false)) {
        throw const JobCancelled();
      }
      final outcome = await completeSoulseekTrack(
        sourcePath: track.sourcePath,
        targetDir: targetDir,
        identity: track.identity,
        requestedTier: requestedTier,
        deviceFormat: deviceFormat,
        metadata: track.metadata,
        coverPath: track.coverPath,
        coverBytes: track.coverBytes,
        onProgress: onProgress,
        onPauseChanged: onPauseChanged,
        cancel: cancel,
        isCancelled: isCancelled,
      );
      outcomes.add(outcome);
    }
    return AlbumCompletionOutcome(tracks: outcomes);
  }

  /// Completes a Companion transfer received on the iPhone.
  ///
  /// When Companion already converted the file before transmitting
  /// ([senderFormat] matches the effective target), bytes transferred over the
  /// network were already reduced and the iPhone does not re-encode it.
  /// When Companion could not convert (e.g. no ffmpeg on sender), the iPhone
  /// converts locally if supported by [capabilities].
  Future<FormatCompletionOutcome> completeCompanionTransfer({
    required String sourcePath,
    required String targetDir,
    required ConfirmedSourceIdentity identity,
    FormatProfile? requestedFormat,
    FormatProfile? senderFormat,
    String? senderNote,
    bool alreadyPresent = false,
    FormatProfile? deviceFormat,
    DownloadProgress? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
    TranscodeCancel? cancel,
    bool Function()? isCancelled,
  }) async {
    final srcFile = File(sourcePath);
    final inputBytes = srcFile.existsSync() ? srcFile.lengthSync() : 0;

    return _completeAudio(
      request: DownloadCompletionRequest(
        sourcePath: sourcePath,
        source: 'companion',
        targetDir: targetDir,
        requestedTier: requestedFormat,
        deviceFormat: deviceFormat ?? _deviceFormat(),
        senderFormat: senderFormat,
        songUid: identity.songUid,
        alreadyPresent: alreadyPresent,
        onProgress: onProgress,
        onPauseChanged: onPauseChanged,
        cancel: cancel,
        isCancelled: isCancelled,
      ),
      identity: identity,
      inputBytes: inputBytes,
      senderNote: senderNote,
    );
  }

  /// Completes a Qobuz/Deezer track download using the same unified pipeline.
  Future<FormatCompletionOutcome> completeProviderTrack({
    required String sourcePath,
    required String targetDir,
    required ConfirmedSourceIdentity identity,
    required TrackMetadata metadata,
    String? coverPath,
    Uint8List? coverBytes,
    FormatProfile? requestedTier,
    FormatProfile? deviceFormat,
    DownloadProgress? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
    TranscodeCancel? cancel,
    bool Function()? isCancelled,
  }) async {
    final srcFile = File(sourcePath);
    final inputBytes = srcFile.existsSync() ? srcFile.lengthSync() : 0;

    return _completeAudio(
      request: DownloadCompletionRequest(
        sourcePath: sourcePath,
        source: identity.source,
        targetDir: targetDir,
        requestedTier: requestedTier,
        deviceFormat: deviceFormat ?? _deviceFormat(),
        metadata: metadata,
        coverPath: coverPath,
        coverBytes: coverBytes,
        songUid: identity.songUid,
        onProgress: onProgress,
        onPauseChanged: onPauseChanged,
        cancel: cancel,
        isCancelled: isCancelled,
      ),
      identity: identity,
      inputBytes: inputBytes,
    );
  }

  /// Direct callback compatible with `StreamPlayer.convertKept`.
  Future<void> keepCachedCopy(
    File file,
    String uid,
    String destination,
    FormatProfile format,
  ) => pipeline.keepCachedCopy(file, uid, destination, format);

  /// Converts an existing local library copy under C7's last-lossless-copy
  /// rule. [replaceCopy] must enforce `allowLast` before committing.
  Future<FormatCompletionOutcome> convertLibraryCopy({
    required String sourcePath,
    required FormatProfile targetFormat,
    required ConfirmedSourceIdentity identity,
    required Future<void> Function(ScannedTrack, AudioQuality) replaceCopy,
    DownloadProgress? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
    TranscodeCancel? cancel,
    bool Function()? isCancelled,
  }) async {
    final srcFile = File(sourcePath);
    final inputBytes = srcFile.existsSync() ? srcFile.lengthSync() : 0;

    return _completeAudio(
      request: DownloadCompletionRequest(
        sourcePath: sourcePath,
        source: 'library',
        targetDir: File(sourcePath).parent.path,
        requestedTier: targetFormat,
        replaceCopy: replaceCopy,
        songUid: identity.songUid,
        onProgress: onProgress,
        onPauseChanged: onPauseChanged,
        cancel: cancel,
        isCancelled: isCancelled,
      ),
      identity: identity,
      inputBytes: inputBytes,
    );
  }

  Future<FormatCompletionOutcome> _completeAudio({
    required DownloadCompletionRequest request,
    required ConfirmedSourceIdentity identity,
    required int inputBytes,
    String? senderNote,
  }) async {
    if (playabilityCheck != null &&
        File(request.sourcePath).existsSync() &&
        !await playabilityCheck!(request.sourcePath)) {
      throw DownloadCompletionException(
        'unreadable_audio',
        'Downloaded file has no supported playable audio: ${request.sourcePath}',
      );
    }

    final result = await pipeline.complete(request);
    final outputFile = File(result.finalPath);
    final outputBytes = outputFile.existsSync() ? outputFile.lengthSync() : 0;

    final rawNote =
        result.conversionNote ?? (result.converted ? null : senderNote);
    final note = _normalizeCapabilityNote(rawNote);
    if (note != null) {
      onConversionNote?.call(note);
    }

    return FormatCompletionOutcome(
      finalPath: result.finalPath,
      converted: result.converted,
      appliedFormat: result.appliedFormat,
      sourceQuality: result.sourceQuality,
      catalogued: result.catalogued,
      sourceRemoved: result.sourceRemoved,
      inputBytes: inputBytes,
      outputBytes: outputBytes,
      sourceIdentity: identity,
      conversionNote: note,
      durationMs: result.durationMs,
      inputDurationMs: result.inputDurationMs,
    );
  }

  String? _normalizeCapabilityNote(String? rawNote) {
    if (rawNote == null || rawNote.isEmpty) return null;
    if (_capabilities.platform == 'ios' &&
        rawNote.contains('has no FLAC resampler')) {
      return _capabilities.localSkipNote(FormatProfile.cd) ?? rawNote;
    }
    return rawNote;
  }

  static String _extOf(String path) {
    final suf = pyPathParts(path).suffix;
    return suf.startsWith('.') ? suf.substring(1).toLowerCase() : '';
  }
}
