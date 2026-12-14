import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;

import '../core/app_config.dart';
import '../core/haptics.dart';
import '../library/library_controller.dart';
import '../scan/library_folder.dart';
import '../settings/config_controller.dart';
import '../sources/streamrip_api.dart';
import '../sources/metadata_objects.dart';
import '../sources/tagger.dart';
import '../network/ride_through.dart';
import '../sync/sync_manager.dart';
import 'companion_download.dart';
import 'completion_pipeline.dart';
import 'download_history.dart';
import 'download_queue.dart';
import 'download_vpn.dart';
import 'file_names.dart';

const _appChannel = MethodChannel('mai_an/app');

/// The app's side of the download queue (main.py's `app` as
/// queue_controller.py sees it). Dispatches Companion transfers to
/// [companionDownload] and Qobuz/Deezer downloads to [downloadFromSource],
/// then runs every saved file through the unified C2
/// [DownloadCompletionPipeline] (verify → convert → tag/cover → file →
/// catalogue + Android media scan).
class AppDownloadHost implements DownloadHost {
  AppDownloadHost({
    required this.dataDir,
    required this.library,
    required this.haptics,
    required this.onSnack,
    this.config,
    this.history,
    this.clientFactory,
    this.tagWriter = tagFile,
    this.downloadDirOverride,
    this.isAppPrivateOverride,
    this.completion,
    this.deviceFormat,
  });

  final String dataDir;
  final LibraryController library;
  final Haptics haptics;
  final void Function(String text, {IconData? icon, Color? color}) onSnack;
  final ConfigController? config;
  final DownloadHistoryStore? history;
  final SourceClientFactory? clientFactory;
  final TrackTagWriter tagWriter;
  final Future<String> Function()? downloadDirOverride;
  final bool Function(String path)? isAppPrivateOverride;

  /// Completion pipeline. When omitted, uses the phone encoder and indexes
  /// finished tracks in [library].
  final DownloadCompletionPipeline? completion;

  /// Current per-device storage format rule (C7 `KeepHere.format`).
  final FormatProfile Function()? deviceFormat;

  /// The Companion manager: it hears how each Mac transfer ended.
  CompanionSyncManager? sync;

  DownloadCompletionPipeline _pipeline(bool Function(String path) isPrivate) =>
      completion ??
      DownloadCompletionPipeline(
        tagWriter: tagWriter,
        isPhone: Platform.isAndroid,
        catalogueInsert: library.catalogueTracks,
        mediaScan: Platform.isAndroid ? mediaScan : null,
        isAppPrivate: isPrivate,
      );

  FormatProfile _currentDeviceFormat() =>
      deviceFormat?.call() ?? FormatProfile.original;

  @override
  void snack(String text) => onSnack(text);

  @override
  Future<String> downloadDir() async {
    if (downloadDirOverride != null) return downloadDirOverride!();
    final (lib, target, paths) = await resolveFolders(dataDir);
    return paths.pickDownloadDir(target, lib);
  }

  @override
  Future<List<String>> download(
    DownloadJob job,
    String dir, {
    required DownloadProgress progress,
    required bool Function() isCancelled,
  }) async {
    final isPrivate =
        isAppPrivateOverride ?? (await resolveFolders(dataDir)).$3.isAppPrivate;
    final parsed = detectTypeAndId(job.url);
    if (parsed == null) {
      throw FormatException(
        'Could not parse Qobuz, Deezer, or Companion URL: ${job.url}',
      );
    }

    // The queue retries the whole host call. Keep fully acquired inputs so
    // retries resume at the first unfinished track without downloading again.
    final retained = _acquired[job.metadata];
    final tracks =
        retained != null &&
            retained.every((t) => File(t.finalPath ?? t.path).existsSync())
        ? retained
        : await _acquire(
            job,
            parsed.source,
            dir,
            isPrivate,
            progress,
            isCancelled,
          );
    _acquired[job.metadata] = tracks;
    final pipe = _pipeline(isPrivate);
    final requestedTier = parsed.source == 'companion'
        ? FormatProfile.tryParse(job.metadata['requested_format'])
        : FormatProfile.tryParse(job.qualityLabel);
    final published = <String>[];
    for (final track in tracks) {
      published.add(
        track.finalPath ??= await track.finish(
          pipe,
          source: parsed.source,
          targetDir: dir,
          requestedTier: requestedTier,
          deviceFormat: _currentDeviceFormat(),
          senderFormat: FormatProfile.tryParse(job.metadata['sender_format']),
          songUid: job.metadata['song_uid'] as String?,
          onDegraded: (message) => snack('${job.title}: $message'),
          senderNote: job.metadata['conversion_note'] as String?,
          onProgress: progress,
          isCancelled: isCancelled,
        ),
      );
    }
    if (parsed.source != 'companion' &&
        history != null &&
        published.isNotEmpty) {
      await history!.add({...job.metadata, 'url': job.url});
    }
    _acquired[job.metadata] = null;
    return published;
  }

  // A user Retry creates a new job with the original metadata object.
  // A discarded history entry releases its retained completion inputs.
  final _acquired = Expando<List<_AcquiredTrack>>();

  Future<List<_AcquiredTrack>> _acquire(
    DownloadJob job,
    String source,
    String dir,
    bool Function(String) isPrivate,
    DownloadProgress progress,
    bool Function() isCancelled,
  ) async {
    if (source == 'companion') {
      final s = sync;
      var saved = false;
      final received = await rideThrough(
        job.url,
        (url) => companionDownload(
          url,
          dir,
          progress: (stage, percent, detail) {
            if (stage != 'Finished') progress(stage, percent, detail);
          },
          isCancelled: isCancelled,
          isAppPrivate: isPrivate,
          onSaved: (_) async {
            saved = true;
          },
        ),
        rebase: s?.rebaseTransfer,
        linkBack: s?.linkBackAfterLoss,
        stillOk: s?.pathGuard(automatic: true, what: 'this download'),
        cancelled: isCancelled,
        say: (m) => progress('Waiting', null, m),
      );
      // Companion can acknowledge an existing same-size file. A resend
      // must never replace that library copy or remove it after conversion.
      return [
        for (final path in received)
          _AcquiredTrack(path, alreadyPresent: !saved),
      ];
    }

    final srcConfig =
        config?.config.sources ?? (await AppConfig.load(dataDir)).sources;
    final rawQuality = job.metadata['quality'];
    final tracks = <_AcquiredTrack>[];
    final covers = <String, Uint8List>{};
    if (isPrivate(dir)) {
      throw FileSystemException(
        'Cannot save music in app-private storage',
        dir,
      );
    }
    // O6 writes to the supplied directory before invoking completeTrack.
    // Isolate this attempt so a matching library name cannot be truncated.
    final destination = await Directory(dir).create(recursive: true);
    final incoming = await destination.createTemp('.maian-incoming-');
    final vpn = clientFactory == null ? DownloadVpn() : null;
    try {
      await vpn?.start();
      await downloadFromSource(
        url: job.url,
        downloadDir: incoming.path,
        config: srcConfig,
        quality: rawQuality is num ? rawQuality.toInt() : null,
        isAppPrivate: isPrivate,
        progressCallback: (status, percent, message) {
          if (status != 'Tagging' && status != 'Finished') {
            progress(status, percent, message);
          }
        },
        isCancelled: isCancelled,
        clientFactory: clientFactory ?? vpn!.client,
        completeTrack: (path, metadata, cover) async {
          final raw = availableDownloadPath(dir, pyPathParts(path).name);
          File(path).renameSync(raw);
          // Album covers repeat for every track. Retain one copy for retries
          // after O6 releases its temporary files.
          Uint8List? bytes;
          if (cover != null) {
            final album = metadata.album.id;
            bytes = album.isEmpty
                ? await File(cover).readAsBytes()
                : covers[album] ??= await File(cover).readAsBytes();
          }
          tracks.add(_AcquiredTrack(raw, metadata: metadata, cover: bytes));
          return raw;
        },
      );
    } finally {
      if (vpn != null && Platform.isAndroid) await vpn.close();
      // Never remove an acquired original that could not be relocated.
      if (incoming.listSync().isEmpty) incoming.deleteSync();
    }
    return tracks;
  }

  /// streamrip_api.py's Android step: make the new file visible to other
  /// apps (Flet broadcasts the deprecated MEDIA_SCANNER_SCAN_FILE; the port
  /// asks MediaScannerConnection).
  static Future<void> mediaScan(String path) async {
    try {
      await _appChannel.invokeMethod<void>('scanMediaFile', path);
    } catch (e) {
      debugPrint('media scan of $path failed: $e');
    }
  }

  @override
  Future<void> Function(String path, Map<String, Object?> dsp)?
  get persistFeatures {
    final repo = library.repository;
    if (repo == null || !repo.writable) return null;
    return repo.persistFeatures;
  }

  @override
  void downloadSucceeded() => haptics.trigger('vibrate');

  @override
  void quietScan() {
    // Completed tracks are indexed before the queue acknowledges success.
  }

  @override
  void transferFinished(String transferId, {required bool ok}) =>
      sync?.onTransferFinished(transferId, ok: ok);
}

/// The provider's temporary cover belongs to the acquisition call. Retain
/// its bytes until C2 has published the matching audio.
class _AcquiredTrack {
  _AcquiredTrack(
    this.path, {
    this.metadata,
    this.cover,
    this.alreadyPresent = false,
  });

  final bool alreadyPresent;

  final String path;
  final TrackMetadata? metadata;
  Uint8List? cover;
  String? finalPath;

  Future<String> finish(
    DownloadCompletionPipeline pipeline, {
    required String source,
    required String targetDir,
    required FormatProfile? requestedTier,
    required FormatProfile deviceFormat,
    FormatProfile? senderFormat,
    String? songUid,
    String? senderNote,
    void Function(String)? onDegraded,
    required DownloadProgress onProgress,
    required bool Function() isCancelled,
  }) async {
    final result = await pipeline.complete(
      DownloadCompletionRequest(
        sourcePath: path,
        source: source,
        targetDir: targetDir,
        requestedTier: requestedTier,
        deviceFormat: deviceFormat,
        songUid: songUid,
        senderFormat: senderFormat,
        metadata: metadata,
        coverBytes: cover,
        alreadyPresent: alreadyPresent,
        onProgress: onProgress,
        isCancelled: isCancelled,
      ),
    );
    final note =
        result.conversionNote ?? (result.converted ? null : senderNote);
    if (note != null) onDegraded?.call(note);
    cover = null;
    return result.finalPath;
  }
}
