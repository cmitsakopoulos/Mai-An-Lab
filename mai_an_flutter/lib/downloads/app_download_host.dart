import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../core/app_config.dart';
import '../core/finite_job.dart';
import '../core/haptics.dart';
import '../library/library_controller.dart';
import '../scan/library_folder.dart';
import '../scan/library_scanner.dart' show kScanExtensions;
import '../scan/ios_folders.dart';
import '../settings/config_controller.dart';
import '../sources/streamrip_api.dart';
import '../sources/tagger.dart';
import '../network/ride_through.dart';
import '../sync/sync_manager.dart';
import 'catalogue_journal.dart';
import 'companion_download.dart';
import 'download_history.dart';
import 'download_queue.dart';

const _appChannel = MethodChannel('mai_an/app');

/// The app's side of the download queue (main.py's `app` as
/// queue_controller.py sees it). Dispatches Companion transfers to
/// [companionDownload] and Qobuz/Deezer downloads to [downloadFromSource]
/// with pure-Dart [tagFile] tagging, history logging, and Android media scan.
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

  /// The Companion manager: it hears how each Mac transfer ended.
  CompanionSyncManager? sync;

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
    final grant = await iosGrantForOperation(dir);
    final List<String> saved;
    if (grant == null) {
      saved = await _receive(job, dir, isPrivate, progress, isCancelled);
    } else {
      // Stage on this device, then publish only the
      // finished, tagged files through the provider's coordinator.
      final docs = await getApplicationDocumentsDirectory();
      final recovery = await Directory(
        '${docs.path}/Download Recovery',
      ).create(recursive: true);
      final receipt = job.receipt;
      final scratch = receipt == null
          ? await recovery.createTemp('Transfer-')
          : await receipt.store.filesStage(receipt.id);
      var keepFinishedFiles = false;
      try {
        final List<String> files;
        try {
          files = await _receive(
            job,
            scratch.path,
            (p) => p != scratch.path,
            progress,
            isCancelled,
          );
        } on JobInterrupted {
          rethrow;
        } on JobCancelled {
          rethrow;
        } catch (_) {
          // Some source exceptions carry signed URLs or account parameters.
          throw const DownloadError(
            'Transfer failed',
            'Could not receive the file from the source.',
          );
        }
        saved = [];
        for (final file in files) {
          if (isCancelled()) throw const JobCancelled();
          try {
            final source = File(file);
            Future<String> publish() =>
                IosFolders.publish(grant, file, [source.uri.pathSegments.last]);
            final destination = receipt == null
                ? await publish()
                : await receipt.store.publishToFiles(
                    receipt.id,
                    grant,
                    source,
                    listDestination: () async => (await IosFolders.listAudio(
                      grant,
                      kScanExtensions,
                    )).keys.where((p) => File(p).parent.path == dir),
                    verify: (p, digest) => IosFolders.read(grant, [
                      p,
                    ], () => CatalogueJournal.matchesDigest(p, digest)),
                    publish: publish,
                    checkCancelled: () {
                      if (isCancelled()) throw const JobCancelled();
                    },
                  );
            saved.add(destination);
          } on FolderAccessException {
            keepFinishedFiles = true;
            var rescue = scratch;
            if (receipt != null) {
              rescue = await recovery.createTemp('Transfer-');
              for (final ready in files) {
                final source = File(ready);
                await source.copy(
                  '${rescue.path}/${source.uri.pathSegments.last}',
                );
              }
            }
            final batch = rescue.path.split('/').last;
            throw FolderAccessException(
              'Could not save to the selected Files folder. Your finished '
              'files are in Mai An → Download Recovery → $batch.',
            );
          }
        }
      } finally {
        if (receipt == null && !keepFinishedFiles) {
          await scratch.delete(recursive: true);
        }
      }
      // The Downloads and Library folders may be different. Index the actual
      // published paths while Files is providing their bytes.
      final audio = saved
          .where((path) => kScanExtensions.any(path.toLowerCase().endsWith))
          .toList();
      if (audio.isNotEmpty) {
        try {
          await IosFolders.read(
            grant,
            audio,
            () => library.importDownloadedFiles(audio),
          );
        } catch (e) {
          onSnack(
            'Files were saved. Could not add them to the library.',
            color: Colors.orange,
          );
        }
      }
    }
    if (history != null && saved.isNotEmpty && !isCompanionUrl(job.url)) {
      await history!.add({...job.metadata, 'url': job.url});
    }
    return saved;
  }

  Future<List<String>> _receive(
    DownloadJob job,
    String dir,
    bool Function(String) isPrivate,
    DownloadProgress progress,
    bool Function() isCancelled,
  ) async {
    final parsed = detectTypeAndId(job.url);
    if (parsed == null) {
      throw FormatException('Could not parse the download URL.');
    }

    if (parsed.source == 'companion') {
      // 5.1 N2: on the session's path now, riding through link drops.
      final s = sync;
      return rideThrough(
        job.url,
        (url) => companionDownload(
          url,
          dir,
          progress: progress,
          isCancelled: isCancelled,
          isAppPrivate: isPrivate,
          onSaved: Platform.isAndroid ? mediaScan : null,
        ),
        rebase: s?.rebaseTransfer,
        linkBack: s?.linkBackAfterLoss,
        stillOk: s?.pathGuard(automatic: true, what: 'this download'),
        cancelled: isCancelled,
        say: (m) => progress('Waiting', null, m),
      );
    }

    final srcConfig =
        config?.config.sources ?? (await AppConfig.load(dataDir)).sources;
    final rawQuality = job.metadata['quality'];
    final quality = rawQuality is num ? rawQuality.toInt() : null;
    try {
      final saved = await downloadFromSource(
        url: job.url,
        downloadDir: dir,
        config: srcConfig,
        quality: quality,
        isAppPrivate: isPrivate,
        progressCallback: progress,
        receipt: job.receipt,
        isCancelled: isCancelled,
        clientFactory: clientFactory,
        tagWriter: tagWriter,
        onFileSaved: Platform.isAndroid ? mediaScan : null,
      );
      if (saved.isEmpty) {
        throw const FormatException(
          'This catalogue request contained no downloadable tracks.',
        );
      }
      return saved;
    } on FileSystemException catch (e) {
      if (Platform.isIOS && const {1, 13}.contains(e.osError?.errorCode)) {
        throw const JobInterrupted(
          'Unlock the iPhone and check access to the selected folder.',
        );
      }
      rethrow;
    }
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
  void quietScan() => library.scan(quiet: true);

  @override
  void transferFinished(String transferId, {required bool ok}) =>
      sync?.onTransferFinished(transferId, ok: ok);
}
