import 'dart:io';

import '../core/progress_notify.dart';
import 'state_bundles.dart';
import 'sync_manager.dart';

/// Why a backup did not start.
class BackupRefused implements Exception {
  const BackupRefused(this.message, {this.busy = false});
  final String message;

  /// One is already running (Settings' or the Mac's).
  final bool busy;

  @override
  String toString() => message;
}

/// `_do_upload_bundle`, out of Settings → Companion & Sync so the Mac can
/// start it too: a fresh timestamped bundle, sent to the Mac with the link
/// held awake, then deleted here (the Mac has it). The `sync` notification
/// follows it. One at a time, whoever starts it.
class BackupUpload {
  BackupUpload._();

  static bool running = false;

  /// The saved file's name on the Mac. [stage] hears each step as the
  /// notification does. Throws [BackupRefused] when it can't start, and
  /// the upload's own error when it fails.
  static Future<String> run({
    required CompanionSyncManager manager,
    required StateBundles bundles,
    void Function(String stage)? stage,
  }) async {
    final client = manager.client;
    if (running) {
      throw const BackupRefused('A backup is already running', busy: true);
    }
    if (client == null || !manager.isConnected) {
      throw const BackupRefused('Connect to the computer first');
    }
    running = true;
    final mac = manager.macName('the computer');
    final notifier = ProgressNotifier(
      'backup',
      'Backing up to $mac',
      look: manager.transferLook('backup', phases: const ['Pack', 'Upload']),
    )..stage('Packing your library state…', phase: 0);
    stage?.call('Creating snapshot bundle...');
    var summary = '';
    var failed = false;
    try {
      return await manager.activity(() async {
        try {
          final path = await bundles.export();
          notifier.stage('Uploading to $mac…', phase: 1);
          stage?.call('Transmitting bundle to the computer...');
          final res = await client.uploadStateBundle(path);
          final saved = '${res['saved_path'] ?? 'mai_an_lab_state.zip'}'
              .split('/')
              .last;
          summary = 'Backup saved on $mac: $saved';
          try {
            File(path).deleteSync();
          } on FileSystemException {
            // Already gone.
          }
          return saved;
        } catch (e) {
          failed = true;
          summary = 'Backup to $mac failed: $e';
          rethrow;
        } finally {
          notifier.finish(summary, null, null, failed);
        }
      });
    } finally {
      running = false;
    }
  }
}
