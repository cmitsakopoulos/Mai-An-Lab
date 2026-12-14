import 'dart:io';

import 'package:flutter/foundation.dart';
import 'ios_folders.dart';

/// `utils/storage_paths.py`: where music lives. One resolver for the library
/// and download folders.
///
/// Every user-facing folder must be one the user can reach from a file
/// manager. On Android 11+ the app's sandbox (`/data/user/0/<pkg>/…`, and
/// the app-specific `/storage/emulated/0/Android/data/<pkg>/…`) is sealed:
/// no files app can open it without root, so a track saved there is lost.
///
/// The rules:
///  * An app-private path is never returned, whatever is stored.
///  * Downloads follow the library: no download folder, or an unusable one,
///    means "download into the library folder".
///  * Fallbacks are resolved in memory and never written back. The user's
///    settings change only when they change them.
///
/// Python reads the platform and the sandbox roots from globals; here they
/// are a [StoragePlatform], so tests can stand in for Android.
class StoragePlatform {
  const StoragePlatform({
    required this.isAndroid,
    required this.realHome,
    this.appHome,
    this.documentsDir,
    this.privateRoots = const [],
  });

  /// This device. [privateRoots] are the app's own directories (Python:
  /// the Flet sandbox env vars, the temp dir, the config dir, the data dir).
  factory StoragePlatform.current({
    required String dataDir,
    String? documentsDir,
    List<String> privateRoots = const [],
  }) {
    final android = Platform.isAndroid;
    return StoragePlatform(
      isAndroid: android,
      realHome: android
          ? '/storage/emulated/0'
          : (Platform.environment['HOME'] ?? '/'),
      appHome: dataDir,
      documentsDir: documentsDir,
      privateRoots: [dataDir, ...privateRoots, Directory.systemTemp.path],
    );
  }

  final bool isAndroid;

  /// On iOS only, Files exposes Documents inside the current app container.
  final String? documentsDir;

  /// `real_home()`: the user's own home, never the app's data dir.
  final String realHome;

  /// What `~` expands to. The Flet app points HOME at its data dir
  /// (main.py), so a stored `~/Music` means a folder inside the sandbox,
  /// which is never usable.
  final String? appHome;
  final List<String> privateRoots;

  static const androidMusicDirs = [
    '/storage/emulated/0/Music',
    '/sdcard/Music',
  ];
}

/// `os.path.normpath` (POSIX).
String normpath(String path) {
  if (path.isEmpty) return '.';
  final initial = path.startsWith('/')
      // POSIX allows exactly two leading slashes to mean something else.
      ? (path.startsWith('//') && !path.startsWith('///') ? '//' : '/')
      : '';
  final out = <String>[];
  for (final c in path.split('/')) {
    if (c.isEmpty || c == '.') continue;
    if (c != '..' ||
        (initial.isEmpty && out.isEmpty) ||
        (out.isNotEmpty && out.last == '..')) {
      out.add(c);
    } else if (out.isNotEmpty) {
      out.removeLast();
    }
  }
  final s = initial + out.join('/');
  return s.isEmpty ? '.' : s;
}

/// `os.path.abspath(os.path.expanduser(path))`, with `~` as [home].
String absPath(String path, {String? home}) {
  var p = path;
  if (home != null && (p == '~' || p.startsWith('~/'))) {
    p = home + p.substring(1);
  }
  if (!p.startsWith('/')) p = '${Directory.current.path}/$p';
  return normpath(p);
}

class StoragePaths {
  const StoragePaths(this.platform, {this.selectedFolders = const {}});
  final StoragePlatform platform;
  final Map<String, String> selectedFolders;

  /// `os.path.expanduser`.
  String _expand(String p) => (p == '~' || p.startsWith('~/'))
      ? (platform.appHome ?? platform.realHome) + p.substring(1)
      : p;

  /// `_norm`: absolute, normalised, symlinks resolved where the path exists.
  String _norm(String path) {
    final p = absPath(_expand(path));
    if (!p.startsWith('/')) return p;
    try {
      return normpath(Directory(p).resolveSymbolicLinksSync());
    } on FileSystemException {
      return p;
    }
  }

  static bool _under(String path, String root) {
    final r = root.endsWith('/') ? root.substring(0, root.length - 1) : root;
    return path == root || path.startsWith('$r/');
  }

  List<String> _privateRoots() {
    final home = _norm(platform.realHome);
    // The user's home is never a sandbox, even when a root sits above it.
    return {
      for (final r in platform.privateRoots)
        if (r.isNotEmpty) _norm(r),
    }.where((r) => !_under(home, r)).toList();
  }

  /// `is_app_private`: inside storage only this app can see.
  bool isAppPrivate(String? path) {
    if (path == null || path.isEmpty) return false;
    if (platform.documentsDir case final root?) {
      // Only accept descendants of the Files folder. Resolve the closest
      // existing parent too, since a download folder may not exist yet.
      final raw = _expand(path);
      if (!raw.startsWith('/') || raw.split('/').contains('..')) return true;
      final dir = Directory(raw);
      var parent = dir;
      while (!parent.existsSync() && parent.path != parent.parent.path) {
        if (FileSystemEntity.isLinkSync(parent.path)) return true;
        parent = parent.parent;
      }
      final canonical =
          _norm(parent.path) + dir.path.substring(parent.path.length);
      return ![
        root,
        ...selectedFolders.values,
      ].any((granted) => _under(normpath(canonical), _norm(granted)));
    }
    final p = _norm(path);
    if (platform.isAndroid) {
      final raw = absPath(path);
      if (_under(raw, '/data') || _under(p, '/data')) return true;
      // App-specific external storage: other apps (file managers included)
      // are locked out of these since Android 11.
      final parts = p.split('/');
      final i = parts.indexOf('Android');
      if (i >= 0 &&
          i + 1 < parts.length &&
          (parts[i + 1] == 'data' || parts[i + 1] == 'obb')) {
        return true;
      }
    }
    return _privateRoots().any((r) => _under(p, r));
  }

  /// `usable`: set, absolute, and not app-private. A missing folder is fine
  /// (it is created at download time).
  bool usable(String? path) {
    if (path == null || path.trim().isEmpty) return false;
    final p = _expand(path.trim());
    return p.startsWith('/') && !isAppPrivate(p);
  }

  /// `default_music_dir`: the platform's public music folder.
  String defaultMusicDir() {
    if (platform.documentsDir case final root?) return '$root/Music';
    if (platform.isAndroid) {
      for (final d in StoragePlatform.androidMusicDirs) {
        if (Directory(d).existsSync()) return d;
      }
      return StoragePlatform.androidMusicDirs.first;
    }
    return '${platform.realHome}/Music';
  }

  /// `resolve_library_dir`: the user's choice, else their download folder,
  /// else the public Music folder.
  String resolveLibraryDir(String? libraryPref, [String? downloadCfg]) {
    for (final cand in [libraryPref, downloadCfg]) {
      if (platform.documentsDir != null &&
          cand != null &&
          IosFolders.isReference(cand)) {
        return selectedFolders[cand] ?? cand;
      }
      if (usable(cand)) return _expand(cand!.trim());
    }
    return defaultMusicDir();
  }

  /// `resolve_download_dir`: the user's choice, else the library folder.
  String resolveDownloadDir(String? downloadCfg, String libraryDir) {
    if (platform.documentsDir != null &&
        downloadCfg != null &&
        IosFolders.isReference(downloadCfg)) {
      return selectedFolders[downloadCfg] ?? downloadCfg;
    }
    if (usable(downloadCfg)) return _expand(downloadCfg!.trim());
    if (platform.documentsDir != null && IosFolders.isReference(libraryDir)) {
      return libraryDir;
    }
    return usable(libraryDir) ? libraryDir : defaultMusicDir();
  }

  /// `pick_download_dir`: the folder a download actually goes to. The
  /// download folder, then the library folder, then the public Music
  /// folder, skipping anything app-private or not writable. Throws rather
  /// than ever falling back into the sandbox.
  String pickDownloadDir(
    String? downloadDir,
    String? libraryDir, {
    bool Function(String path)? writable,
  }) {
    final canWrite = writable ?? isWritableDir;
    if (platform.documentsDir != null && downloadDir != null) {
      if (IosFolders.isReference(downloadDir)) {
        throw const FolderAccessException(IosFolders.unavailable);
      }
      // Never create or substitute a missing provider root. A coordinated
      // save will report if the read/write permission has since changed.
      if (selectedFolders.containsValue(downloadDir) ||
          (usable(downloadDir) && canWrite(downloadDir))) {
        return downloadDir;
      }
      throw const StoragePermissionError(
        'Cannot write to the selected folder. Choose a download folder in Settings → Storage.',
      );
    }
    final tried = <String>[];
    for (final c in [downloadDir, libraryDir, defaultMusicDir()]) {
      if (!usable(c)) continue;
      final cand = _expand(c!.trim());
      if (tried.contains(cand)) continue;
      tried.add(cand);
      if (canWrite(cand)) return cand;
    }
    throw StoragePermissionError(
      'No writable music folder. Grant storage access, or pick a download '
      'folder in Settings → Storage.'
      '${tried.isNotEmpty ? ' Tried: ${tried.join(', ')}' : ''}',
    );
  }
}

/// storage_paths.py `_writable`: create the folder, then write and remove a
/// probe file in it.
bool isWritableDir(String path) {
  try {
    Directory(path).createSync(recursive: true);
    Directory(path).createTempSync('.mai_an_lab_probe_').deleteSync();
    return true;
  } on FileSystemException catch (e) {
    debugPrint('download folder $path not writable: ${e.osError ?? e}');
    return false;
  }
}

/// Python's PermissionError from the storage rules: its text is what the
/// user sees (the download dock shows `str(exc)`).
class StoragePermissionError implements Exception {
  const StoragePermissionError(this.message);
  final String message;
  @override
  String toString() => message;
}
