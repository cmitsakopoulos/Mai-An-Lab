import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart' show renewSyncDevice;
import 'package:mai_an_core/download_history.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/zip_archive.dart';
import '../core/provider_config_vault.dart';

/// utils/state_export.py: the state bundle, a ZIP of library.db (an online
/// backup, consistent while the app writes), config.toml,
/// recent_searches.json and the data folder's other state
/// ([kBundleDataFiles]), with a manifest. Bundles cross between the Flet
/// app and the port in both directions. Synchronous: callers run these on
/// a background isolate.

/// `BUNDLE_VERSION`: import refuses any other.
const kBundleVersion = 3;

/// The data folder's other state, carried as `data/<name>` so a bundle
/// moves the whole app to a new phone (Android backup is off, see
/// AndroidManifest.xml): every pref (appearance, EQ, Punch, Soulseek,
/// Companion pairing), chats, the download history, the network view, the
/// queue and listens not yet counted. Only these names are read back, so a
/// bundle can't write anywhere else. Device-only files (problem reports,
/// the native player's resume point) and caches stay out. Bundles without
/// them still import (the members are optional).
const kBundleDataFiles = [
  'flet_prefs.json',
  'chat_history.json',
  'soulseek_chat.json',
  'graph_state.json',
  'queue_state.json',
  'queue_regular.json',
  'queue_shuffle.json',
  'queue_pos.json',
  'play_ledger.jsonl',
];

/// export_state's timestamped names, and the prefix its pruning keeps five
/// of (`mai_an_lab_state_*.zip`).
const kBundlePrefix = 'mai_an_lab_state_';

/// `_default_bundle_dir`: the phone's Downloads, else ~/Downloads.
String defaultBundleDir({String? home}) {
  for (final p in const ['/sdcard/Download', '/storage/emulated/0/Download']) {
    if (Directory(p).existsSync()) return p;
  }
  return '${home ?? Platform.environment['HOME'] ?? ''}/Downloads';
}

/// `time.strftime("%Y%m%d_%H%M%S")`, local time.
String bundleTimestamp(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}'
      '_${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

/// Build the backup privately. A raw fallback after a failed read could
/// include private requests written by older mobile builds.
Future<void> snapshotSqlite(String src, String dst) async {
  final f = File(src);
  if (!f.existsSync() || f.lengthSync() == 0) return;
  final temp = await Directory.systemTemp.createTemp('maian-snapshot-');
  try {
    final copy = File('${temp.path}/library.db');
    final from = sqlite3.open(src, mode: OpenMode.readOnly);
    try {
      final to = sqlite3.open(copy.path);
      try {
        await from.backup(to, nPage: -1).drain<void>();
        if (to
            .select(
              "SELECT 1 FROM sqlite_master WHERE type='table' AND name='sync_log'",
            )
            .isNotEmpty) {
          to.execute('PRAGMA secure_delete = ON');
          to.execute(
            'DELETE FROM sync_log WHERE ${DownloadHistory.privateCellSql}',
          );
          // Remove discarded payloads from free pages in the copy too.
          if (to.updatedRows > 0) to.execute('VACUUM');
        }
      } finally {
        to.close();
      }
    } finally {
      from.close();
    }
    await copy.copy(dst);
  } finally {
    await temp.delete(recursive: true);
  }
}

/// export_state's and export_state_snapshot's shared body: the ZIP at
/// [out], from the snapshot at [tmpDb] and the other files, with
/// [extra] in the manifest. Returns nothing; [out] is complete or absent.
void _writeBundle({
  required String out,
  required String tmpDb,
  required String? configPath,
  required String? searchHistoryPath,
  required String? dataDir,
  required Map<String, Object?> manifestHead,
}) {
  final contents = <String, Object?>{};
  final zip = ZipWriter(out);
  try {
    void add(String member, String? path) {
      if (path == null || path.isEmpty) return;
      final f = File(path);
      if (!f.existsSync()) return;
      zip.addFile(member, path);
      contents[member] = {'bytes': f.lengthSync()};
    }

    add('library.db', tmpDb);
    if (configPath != null &&
        configPath.isNotEmpty &&
        File(configPath).existsSync()) {
      final text = File(configPath).readAsStringSync();
      // Older installs may still have credentials in TOML because the vault
      // migration hasn't run. Never copy the raw file into a bundle.
      String? portable;
      try {
        portable = splitProviderConfig(text).config;
      } catch (_) {
        // An unparseable configuration cannot be reliably filtered.
      }
      if (portable != null) {
        final bytes = utf8.encode(portable);
        zip.addBytes('config.toml', bytes);
        contents['config.toml'] = {'bytes': bytes.length};
      }
    }
    add('recent_searches.json', searchHistoryPath);
    if (dataDir != null) {
      for (final name in kBundleDataFiles) {
        add('data/$name', '$dataDir${Platform.pathSeparator}$name');
      }
    }
    zip.addString(
      'manifest.json',
      const JsonEncoder.withIndent(
        '  ',
      ).convert({...manifestHead, 'contents': contents}),
    );
  } finally {
    zip.close();
  }
}

void _remove(String path) {
  try {
    File(path).deleteSync();
  } on FileSystemException {
    // Already gone.
  }
}

/// `export_state`: `<outDir>/mai_an_lab_state_<timestamp>.zip`, then the
/// folder's bundles pruned to the newest five. Returns the path.
Future<String> exportState({
  required String dbPath,
  required String? configPath,
  String? searchHistoryPath,
  String? dataDir,
  String? outDir,
  DateTime? now,
}) async {
  final dir = outDir ?? defaultBundleDir();
  Directory(dir).createSync(recursive: true);
  final ts = bundleTimestamp(now ?? DateTime.now());
  final out = '$dir/$kBundlePrefix$ts.zip';
  final tmpDb = '$out.db.tmp';
  try {
    await snapshotSqlite(dbPath, tmpDb);
    _writeBundle(
      out: out,
      tmpDb: tmpDb,
      configPath: configPath,
      searchHistoryPath: searchHistoryPath,
      dataDir: dataDir,
      manifestHead: {'bundle_version': kBundleVersion, 'exported_at': ts},
    );
  } finally {
    _remove(tmpDb);
  }
  pruneBundles(dir);
  return out;
}

/// export_state's auto-prune: the folder's `mai_an_lab_state_*.zip` files
/// beyond the newest [keep] (by mtime) are deleted.
final _timestamped = RegExp(
  '^${RegExp.escape(kBundlePrefix)}\\d{8}_\\d{6}\\.zip\$',
);

void pruneBundles(String dir, {int keep = 5}) {
  try {
    final found = <(DateTime, String)>[];
    for (final e in Directory(dir).listSync(followLinks: false)) {
      final name = e.uri.pathSegments.last;
      // Timestamped exports only: never the boot snapshot or a bundle
      // waiting to be imported, which share the prefix.
      if (e is File && _timestamped.hasMatch(name)) {
        found.add((e.lastModifiedSync(), e.path));
      }
    }
    // Python sorts (mtime, path) tuples, newest first.
    found.sort((a, b) {
      final c = b.$1.compareTo(a.$1);
      return c != 0 ? c : b.$2.compareTo(a.$2);
    });
    for (final (_, path) in found.skip(keep)) {
      try {
        File(path).deleteSync();
      } on FileSystemException catch (e) {
        stderr.writeln('Failed to auto-prune $path: $e');
      }
    }
  } catch (e) {
    stderr.writeln('Error running state bundle auto-pruning: $e');
  }
}

/// `export_state_snapshot`: [name] (Flet's is `mai_an_lab_state_latest.zip`)
/// in [outDir], replaced atomically, so a crash never leaves half a bundle
/// and a reader never sees one. Unique temp names, so overlapping exports
/// never delete each other's database copy. Throws rather than publish a
/// bundle without the library when the snapshot fails.
Future<String> exportStateSnapshot({
  required String dbPath,
  required String? configPath,
  required String outDir,
  required String name,
  String? searchHistoryPath,
  String? dataDir,
  DateTime? now,
}) async {
  Directory(outDir).createSync(recursive: true);
  final out = '$outDir/$name';
  final tag = Random().nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  final tmpDb = '$out.$tag.db.tmp';
  final tmpZip = '$out.$tag.writing.tmp';
  try {
    await snapshotSqlite(dbPath, tmpDb);
    final db = File(dbPath);
    if (!File(tmpDb).existsSync() && db.existsSync() && db.lengthSync() > 0) {
      throw StateError(
        'library DB snapshot failed; not publishing a bundle without it '
        '($dbPath)',
      );
    }
    _writeBundle(
      out: tmpZip,
      tmpDb: tmpDb,
      configPath: configPath,
      searchHistoryPath: searchHistoryPath,
      dataDir: dataDir,
      manifestHead: {
        'bundle_version': kBundleVersion,
        'exported_at': bundleTimestamp(now ?? DateTime.now()),
        'auto_snapshot': true,
      },
    );
    File(tmpZip).renameSync(out);
  } finally {
    _remove(tmpDb);
    _remove(tmpZip);
  }
  return out;
}

/// `inspect_bundle`: the manifest, or `{"error": …}` when it is missing or
/// unreadable. Throws [BadZipFile] for a file that is not a ZIP.
Map<String, Object?> inspectBundle(String zipPath) {
  final zip = ZipReader(zipPath);
  try {
    final raw = zip.read('manifest.json');
    if (raw == null) return {'error': 'missing manifest.json'};
    try {
      final m = jsonDecode(utf8.decode(raw));
      if (m is Map<String, Object?>) return m;
      // Python returns any JSON value; only a mapping has .get().
      return {'error': 'manifest parse failed: not an object'};
    } on FormatException catch (e) {
      return {'error': 'manifest parse failed: ${e.message}'};
    }
  } finally {
    zip.close();
  }
}

/// Python's `str()` of a JSON value, for the version mismatch text.
String _pyStr(Object? v) => switch (v) {
  null => 'None',
  true => 'True',
  false => 'False',
  final double d when d == d.truncateToDouble() && d.isFinite => '$d',
  _ => '$v',
};

/// `import_state`'s result: the members replaced (in that order) and where
/// they went, and the manifest.
typedef ImportResult = ({
  Map<String, String> replaced,
  Map<String, Object?> manifest,
});

/// `import_state`: replaces the live files with the bundle's (each written
/// beside its target, then renamed over it), and deletes library.db's
/// `-wal` and `-shm` so SQLite can't replay the old journal onto the new
/// file. The caller closes the database first and reopens it after.
/// Throws [BundleError] with Python's texts (`ValueError`) for a bad
/// manifest or another bundle version, [BadZipFile] for a non-ZIP.
ImportResult importState({
  required String zipPath,
  required String dbPath,
  required String? configPath,
  String? searchHistoryPath,
  String? dataDir,
}) {
  final manifest = inspectBundle(zipPath);
  if (manifest['error'] case final e?) throw BundleError('$e');
  if (manifest['bundle_version'] != kBundleVersion) {
    throw BundleError(
      'bundle_version ${_pyStr(manifest['bundle_version'])} '
      '!= expected $kBundleVersion',
    );
  }
  final replaced = <String, String>{};
  final zip = ZipReader(zipPath);
  try {
    final names = zip.names.toSet();
    void replace(String member, String? target) {
      if (target == null || target.isEmpty || !names.contains(member)) return;
      File(target).parent.createSync(recursive: true);
      final tmp = '$target.import.tmp';
      zip.extractTo(member, tmp);
      File(tmp).renameSync(target);
      replaced[member] = target;
    }

    replace('library.db', dbPath);
    for (final suffix in const ['-wal', '-shm']) {
      final stale = File('$dbPath$suffix');
      if (stale.existsSync()) {
        try {
          stale.deleteSync();
        } on FileSystemException catch (e) {
          stderr.writeln('Failed to delete stale SQLite journal $stale: $e');
        }
      }
    }
    // The restored file is the library of when it was saved: for the library
    // sync (4.5) it is a new device, as the Mac saw numbers from this phone
    // that the saved file never made.
    if (replaced.containsKey('library.db')) {
      final db = sqlite3.open(dbPath);
      try {
        renewSyncDevice(db);
      } finally {
        db.close();
      }
    }
    replace('config.toml', configPath);
    replace('recent_searches.json', searchHistoryPath);
    if (dataDir != null) {
      for (final name in kBundleDataFiles) {
        replace('data/$name', '$dataDir${Platform.pathSeparator}$name');
      }
    }
  } finally {
    zip.close();
  }
  return (replaced: replaced, manifest: manifest);
}

/// Python's `ValueError` from import_state: the text is shown as is
/// ("Import failed: …").
class BundleError implements Exception {
  BundleError(this.message);
  final String message;
  @override
  String toString() => message;
}
