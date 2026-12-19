import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../data/library_repository.dart';
import '../library/library_controller.dart';
import '../player/player_controller.dart';
import '../player/queue_store.dart';

/// How a job ended: [text] is the line the phone shows.
typedef MaintenanceResult = ({bool ok, String text});

/// Settings → Database Management and Advanced → Cache, out of the widgets
/// so the Mac Companion runs the very same jobs (`maintenance.run`).
class MaintenanceJobs {
  MaintenanceJobs({
    required this.dataDir,
    required this.library,
    required this.player,
    Future<String> Function()? tempDir,
  }) : _tempDir = tempDir ?? _defaultTempDir;

  final String dataDir;
  final LibraryController library;
  final ValueListenable<PlayerController?> player;
  final Future<String> Function() _tempDir;

  static Future<String> _defaultTempDir() async =>
      (await getTemporaryDirectory()).path;

  /// What each job is called over RPC.
  static const kinds = [
    'library_index',
    'dsp_features',
    'wipe_db',
    'artwork_cache',
    'preview_cache',
  ];

  /// The database jobs: not while analysis runs, nor on a read-only library.
  static const databaseKinds = {'library_index', 'dsp_features', 'wipe_db'};

  bool get databaseWritable => library.repository?.writable ?? false;

  Future<MaintenanceResult> run(String kind) => switch (kind) {
    'library_index' => clearLibraryIndex(),
    'dsp_features' => clearDspFeatures(),
    'wipe_db' => wipeDatabase(),
    'artwork_cache' => clearAlbumCache(),
    'preview_cache' => clearPreviewCache(),
    _ => throw ArgumentError.value(kind, 'kind'),
  };

  Future<MaintenanceResult> clearLibraryIndex() => _db(
    (r) => r.clearLibraryIndex(),
    ok: 'Library index cleared successfully.',
    failed: 'Failed to clear library index',
    clearsQueue: true,
  );

  Future<MaintenanceResult> clearDspFeatures() => _db(
    (r) => r.clearDspFeatures(),
    ok: 'Acoustic DSP features cleared successfully.',
    failed: 'Failed to clear DSP features',
  );

  Future<MaintenanceResult> wipeDatabase() => _db(
    (r) => r.wipeDatabase(),
    ok: 'Library database wiped successfully.',
    failed: 'Wipe failed',
    clearsQueue: true,
  );

  Future<MaintenanceResult> _db(
    Future<void> Function(LibraryRepository repo) job, {
    required String ok,
    required String failed,
    bool clearsQueue = false,
  }) async {
    final repo = library.repository;
    if (repo == null) {
      return (ok: false, text: '$failed: the library is not open');
    }
    try {
      await job(repo);
      if (clearsQueue) await _clearQueue();
      await library.reload();
      return (ok: true, text: ok);
    } catch (e) {
      return (ok: false, text: '$failed: $e');
    }
  }

  /// The queue goes with the index (main.py: `audio_engine.clear_queue()`
  /// and the queue files).
  Future<void> _clearQueue() async {
    final p = player.value;
    if (p != null) {
      p.stop();
      p.clearQueue();
      await p.settled;
    }
    final store = QueueStore(dataDir);
    for (final path in [
      store.queueStatePath,
      store.positionPath,
      for (final n in ['regular', 'shuffle', 'similar'])
        store.partitionPath('queue_$n.json'),
    ]) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // Not there.
      }
    }
  }

  /// main.py `clear_album_artwork_cache`: Flet's `temp/` (all but
  /// `.nomedia`), and the artwork cache the Kotlin resolver keeps
  /// (`cacheDir/np_art`), which the port uses instead.
  Future<MaintenanceResult> clearAlbumCache() async {
    try {
      final temp = Directory('$dataDir${Platform.pathSeparator}temp');
      if (await temp.exists()) {
        await for (final e in temp.list()) {
          if (e.uri.pathSegments.where((s) => s.isNotEmpty).last ==
              '.nomedia') {
            continue;
          }
          try {
            await e.delete(recursive: true);
          } on FileSystemException {
            // Python skips what it can't remove.
          }
        }
      }
      if (Platform.isAndroid || Platform.isIOS) {
        final art = Directory('${await _tempDir()}/np_art');
        if (await art.exists()) await art.delete(recursive: true);
      }
      return (ok: true, text: 'Album artwork cache cleared.');
    } catch (e) {
      return (ok: false, text: 'Failed to clear album cache: $e');
    }
  }

  /// main.py `clear_preview_cache`.
  Future<MaintenanceResult> clearPreviewCache() async {
    try {
      final dir = Directory('$dataDir${Platform.pathSeparator}previews');
      if (await dir.exists()) await dir.delete(recursive: true);
      return (ok: true, text: 'Preview cache cleared.');
    } catch (e) {
      return (ok: false, text: 'Could not clear cache: $e');
    }
  }
}
