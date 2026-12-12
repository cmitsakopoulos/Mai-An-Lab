import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/app_config.dart';
import '../player/queue_store.dart' show Prefs;
import 'ios_folders.dart';
import 'storage_paths.dart';

/// main.py `sync_config_to_ui` + library.py `start_scan`: the folder a scan
/// indexes. Read fresh each time, as Flet does, from flet_prefs.json's
/// `library_path` and config.toml's `[downloads] folder`; a stored path
/// that is empty or app-private falls back (never written back).
Future<String> resolveLibraryFolder(String dataDir) async {
  final (library, _, _) = await resolveFolders(dataDir);
  if (IosFolders.isReference(library)) {
    throw const FolderAccessException(IosFolders.unavailable);
  }
  return library;
}

/// Direct and Mac Soulseek receipts use paths relative to the original Music
/// folder. A Files provider selection must never redirect an existing receipt.
Future<String> soulseekMusicFolder(
  String documents,
  Prefs prefs,
  String? downloadFolder,
) async {
  const key = 'iphone_soulseek_music_relative';
  final paths = StoragePaths(
    StoragePlatform(
      isAndroid: false,
      realHome: documents,
      documentsDir: documents,
    ),
  );
  final prior = prefs.getString(key, '');
  if (prior.isNotEmpty && !prior.startsWith('/')) {
    final restored = normpath('$documents/$prior');
    if (!prior.split('/').contains('..') && paths.usable(restored)) {
      return restored;
    }
  }
  final base = normpath(documents);
  final canonical = Directory(base).resolveSymbolicLinksSync();
  String? legacySuffix(String? raw) {
    if (raw == null || !raw.startsWith('/') || raw.split('/').contains('..')) {
      return null;
    }
    final path = normpath(raw);
    for (final prefix in [base, canonical]) {
      if (path == prefix) return '.';
      if (path.startsWith('$prefix/')) return path.substring(prefix.length + 1);
    }
    // A restore can change the iOS app data container's UUID.
    final old = RegExp(
      r'/Application/[0-9A-Fa-f-]{36}/Documents(?:/(.*))?$',
    ).firstMatch(path);
    return old == null ? null : old[1] ?? '.';
  }

  for (final path in [prefs.getString('library_path', ''), downloadFolder]) {
    final suffix = legacySuffix(path);
    if (suffix == null) continue;
    final restored = normpath('$base/$suffix');
    if (paths.usable(restored)) {
      await prefs.set(key, suffix);
      return restored;
    }
  }
  await prefs.set(key, 'Music');
  return paths.defaultMusicDir();
}

/// A selection may be replaced while a job waits. Only Documents can
/// legitimately use ordinary file I/O with no active provider grant.
Future<String?> iosGrantForOperation(String path) async {
  if (!IosFolders.enabled) return null;
  final grant = IosFolders.referenceFor(path);
  if (grant != null) return grant;
  final docs = (await getApplicationDocumentsDirectory()).path;
  final container = StoragePaths(
    StoragePlatform(isAndroid: false, realHome: docs, documentsDir: docs),
  );
  if (!container.usable(path)) {
    throw const FolderAccessException(IosFolders.unavailable);
  }
  return null;
}

/// main.py `sync_config_to_ui`: the effective library and download
/// folders (`library_folder`, `target_folder`), in memory only; and the
/// rules they were resolved with (`is_app_private` for Settings).
Future<(String library, String download, StoragePaths paths)> resolveFolders(
  String dataDir, {
  bool startup = false,
}) async {
  final config = await AppConfig.load(dataDir);
  final prefs = Prefs(dataDir);
  await prefs.load();
  final dl = config.downloadsFolder;
  final lib = prefs.getString('library_path', '');
  final roots = IosFolders.enabled
      ? await IosFolders.restore([lib, dl], startup: startup)
      : const <String, String>{};
  final sp = await storagePathsFor(dataDir, selectedFolders: roots);
  final library = sp.resolveLibraryDir(lib, dl);
  return (library, sp.resolveDownloadDir(dl, library), sp);
}

Future<StoragePaths> storagePathsFor(
  String dataDir, {
  Map<String, String> selectedFolders = const {},
}) async {
  final support = await getApplicationSupportDirectory();
  final documents = IosFolders.enabled
      ? await getApplicationDocumentsDirectory()
      : null;
  if (documents != null) {
    await Directory('${documents.path}/Music').create(recursive: true);
  }
  return StoragePaths(
    StoragePlatform.current(
      dataDir: dataDir,
      documentsDir: documents?.path,
      privateRoots: [
        support.path,
        File(AppConfig.pathFor(dataDir)).parent.path,
      ],
    ),
    selectedFolders: selectedFolders,
  );
}
