import 'package:mai_an_core/soulseek_shares.dart';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../scan/library_scanner.dart' show diskFiles;
import '../scan/storage_paths.dart' show StoragePlatform;
import '../scan/tinytag.dart';
import '../sources/source_config.dart';

export 'package:mai_an_core/soulseek_shares.dart';

/// The share folder these settings name, or the suggested one.
String soulseekShareFolder(SoulseekConfig cfg) => cfg.shareFolder.isNotEmpty
    ? cfg.shareFolder
    : defaultShareFolder(StoragePlatform.androidMusicDirs.first);

/// Build 27 used a dedicated Files folder. A new choice is stored relative
/// to Documents on this phone, independently of imported or paired settings.
class IPhoneShareFolder {
  IPhoneShareFolder(this.documents, String dataDir)
    : _marker = File('$dataDir/iphone-soulseek-share');
  final Directory documents;
  final File _marker;
  String _relative = '';

  String get path => _safe(_relative) ? '${documents.path}/$_relative' : '';
  File get _state => File('${_marker.path}.state');
  File get _seen => File('${_marker.path}.seen');

  Future<FileSystemEntityType> _type(String path) =>
      FileSystemEntity.type(path, followLinks: false);

  // Older builds stored just the explicit folder. Build 45 also recorded a
  // matching consent receipt. A missing, staged, conflicting or library-only
  // choice never authorizes a default folder on an automatic Direct login.
  Future<String> _selected() async {
    try {
      if (await _type(_marker.path) != FileSystemEntityType.file ||
          await _type('${_marker.path}.tmp') != FileSystemEntityType.notFound ||
          await _type('${_state.path}.tmp') != FileSystemEntityType.notFound) {
        return '';
      }
      final saved = await _marker.readAsString();
      if (!_safe(saved)) return '';
      final seen = await _type(_seen.path);
      final state = await _type(_state.path);
      if (seen == FileSystemEntityType.notFound &&
          state == FileSystemEntityType.notFound) {
        final library =
            '${_marker.parent.path}/iphone-soulseek-library-share.json';
        return await _type(library) == FileSystemEntityType.notFound
            ? saved
            : '';
      }
      if (seen == FileSystemEntityType.file &&
          state == FileSystemEntityType.file &&
          await _state.readAsString() == 'folder:$saved') {
        return saved;
      }
    } on FileSystemException {
      return '';
    } on FormatException {
      return '';
    }
    return '';
  }

  Future<void> load() async => _relative = await _selected();

  bool _safe(String relative) =>
      relative.isNotEmpty &&
      !relative.contains(RegExp(r'[\x00-\x1f\x7f]')) &&
      relative
          .split('/')
          .every(
            (p) =>
                p.isNotEmpty &&
                p != '.' &&
                p != '..' &&
                !p.startsWith('.') &&
                !p.contains(r'\'),
          );

  bool _accessible(String relative) {
    if (!_safe(relative)) return false;
    try {
      final canonical = documents.resolveSymbolicLinksSync();
      return Directory(
            '${documents.path}/$relative',
          ).resolveSymbolicLinksSync() ==
          '$canonical/$relative';
    } on FileSystemException {
      return false;
    }
  }

  Future<void> select(String selected) async {
    final prefix = '${documents.path}/';
    final relative = selected.startsWith(prefix)
        ? selected.substring(prefix.length)
        : '';
    if (!_accessible(relative)) {
      throw const FileSystemException(
        'Choose a folder inside Mai An in Files.',
      );
    }
    await _save(relative);
  }

  Future<void> clear() => _save('');
  Future<void> _save(String relative) async {
    final tmp = File('${_marker.path}.tmp');
    final staged = File('${_state.path}.tmp');
    for (final f in [tmp, staged, _seen]) {
      if (await FileSystemEntity.isLink(f.path)) {
        throw const FileSystemException('Cannot save shared folder.');
      }
    }
    // Replacing the marker and receipt in either order must fail closed
    // after interruption. Only an explicit choice writes these files.
    await _seen.create();
    await staged.writeAsString(
      relative.isEmpty ? 'off' : 'folder:$relative',
      flush: true,
    );
    await tmp.writeAsString(relative, flush: true);
    await tmp.rename(_marker.path);
    await staged.rename(_state.path);
    _relative = relative;
  }

  Future<List<ShareEntry>> scan(String selected) async {
    if (selected != path ||
        !_accessible(_relative) ||
        await _selected() != _relative) {
      return [];
    }
    final entries = await scanShareFolder(selected);
    if (selected != path || await _selected() != _relative) return [];
    return entries;
  }
}

/// The share folder's audio files, with their tags. Symlinks are left out:
/// a link inside the folder could point anywhere. Runs on an isolate.
Future<List<ShareEntry>> scanShareFolder(String root) =>
    Isolate.run(() => _scan(root));

List<ShareEntry> _scan(String root) {
  if (!Directory(root).existsSync()) return const [];
  final out = <ShareEntry>[];
  final paths = diskFiles(root).keys.toList()..sort();
  for (final path in paths) {
    if (out.length >= kMaxSharedFiles) break;
    final lower = path.toLowerCase();
    if (!kShareExtensions.any(lower.endsWith)) continue;
    if (FileSystemEntity.isLinkSync(path)) continue;
    final v = virtualPathFor(root, path);
    if (v == null) continue;
    final int size;
    try {
      size = File(path).lengthSync();
    } on FileSystemException {
      continue;
    }
    if (size <= 0) continue;
    int? length, bitRate, sampleRate, bitDepth;
    try {
      final tag = TinyTag.get(path);
      length = tag.duration?.round();
      bitRate = tag.bitrate?.round();
      sampleRate = tag.samplerate;
      bitDepth = tag.bitdepth;
    } catch (e) {
      // Shared all the same, without its audio details.
      debugPrint('Soulseek share: no tags for $path: $e');
    }
    out.add(
      ShareEntry(
        virtualPath: v,
        path: path,
        size: size,
        length: length,
        bitRate: bitRate,
        sampleRate: sampleRate,
        bitDepth: bitDepth,
      ),
    );
  }
  return out;
}

/// The share folder's last scan, kept for the session (sent before each
/// login) and for Settings (the file count).
class ShareLibrary extends ChangeNotifier {
  ShareLibrary({
    required this.folder,
    this.scan = scanShareFolder,
    this.iphoneFolder,
  });

  final IPhoneShareFolder? iphoneFolder;

  /// The share folder now (from config).
  String Function() folder;
  final Future<List<ShareEntry>> Function(String root) scan;

  List<ShareEntry>? _entries;
  String? _scannedFolder;
  DateTime? _scannedAt;
  Future<List<ShareEntry>>? _running;
  String? _runningFolder;

  List<ShareEntry>? get entries => _entries;
  int get fileCount => _entries?.length ?? 0;
  DateTime? get scannedAt => _scannedAt;
  bool get scanning => _running != null;

  /// The current list, scanning first when there's none for this folder.
  Future<List<ShareEntry>> current() async {
    if (_entries != null && _scannedFolder == folder()) return _entries!;
    return rescan();
  }

  /// Coalesce reads only when they belong to the same selected folder.
  Future<List<ShareEntry>> rescan() {
    final root = folder();
    final running = _running;
    if (running != null && _runningFolder == root) return running;
    late final Future<List<ShareEntry>> next;
    next = scan(root)
        .then((list) {
          if (!identical(_running, next) || folder() != root) {
            return <ShareEntry>[];
          }
          _entries = list;
          _scannedFolder = root;
          _scannedAt = DateTime.now();
          return list;
        })
        .whenComplete(() {
          if (identical(_running, next)) {
            _running = null;
            notifyListeners();
          }
        });
    _running = next;
    _runningFolder = root;
    notifyListeners();
    return next;
  }
}
