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
  bool _readable = false;
  bool _canInherit = false;

  // 41 knows only the marker. Reserve the one opportunity to inherit it
  // *before* reading it. The empty receipt never grants access. If saving the
  // choice is interrupted or the choice is lost, a replacement marker must
  // not look like a fresh upgrade on the next launch.
  File get _seen => File('${_marker.path}.seen');
  File get _state => File('${_marker.path}.state');
  File get _staged => File('${_state.path}.tmp');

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

  /// Reserve legacy inheritance only when a controller can verify both stores.
  Future<void> loadForReview() async {
    _relative = '';
    _readable = _canInherit = false;
    try {
      if (await _type(_seen.path) == FileSystemEntityType.notFound) {
        await _seen.create(exclusive: true);
        _canInherit = await _type(_state.path) == FileSystemEntityType.notFound;
      }
      if (await _type(_marker.path) != FileSystemEntityType.file) return;
      final saved = await _marker.readAsString();
      if (saved.isNotEmpty && !_safe(saved)) return;
      _relative = saved;
      _readable = true;
    } on FileSystemException {
      // Unavailable settings cannot establish a choice.
    } on FormatException {
      // Invalid marker.
    }
  }

  String _choice(String? consent) => consent != null
      ? 'library:$consent'
      : _relative.isEmpty
      ? 'off'
      : 'folder:$_relative';

  Future<bool> _markerMatches(String relative) async =>
      _readable &&
      await _type(_seen.path) == FileSystemEntityType.file &&
      await _type('${_marker.path}.tmp') == FileSystemEntityType.notFound &&
      await _type(_marker.path) == FileSystemEntityType.file &&
      await _marker.readAsString() == relative &&
      _relative == relative;

  Future<bool> agreesWith(String? consent, {bool Function()? inheritIf}) async {
    final inherit = _canInherit;
    _canInherit = false;
    final relative = _relative;
    if (consent != null && relative.isNotEmpty) return false;
    try {
      if (await _type(_staged.path) != FileSystemEntityType.notFound) {
        return false;
      }
      if (inherit) {
        if (inheritIf == null ||
            !inheritIf() ||
            consent != null ||
            (relative.isNotEmpty && !_accessible(relative)) ||
            !await _markerMatches(relative)) {
          return false;
        }
        // Do not replace another writer's choice. An empty reservation is
        // also a closed state if the process stops before the rename.
        await _state.create(exclusive: true);
        await commitChange(null, stillCurrent: inheritIf);
      }
      // Includes existing exact choices. Neither "legacy" nor a missing
      // choice is evidence for any particular folder.
      return await _type(_state.path) == FileSystemEntityType.file &&
          await _state.readAsString() == _choice(consent) &&
          await _markerMatches(relative);
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  Future<void> beginChange() async {
    _canInherit = false;
    if (await FileSystemEntity.isLink(_state.path)) {
      throw const FileSystemException('Cannot save sharing settings.');
    }
    await _state.writeAsString('pending', flush: true);
    if (await _type(_seen.path) == FileSystemEntityType.notFound) {
      await _seen.create(exclusive: true);
    }
  }

  Future<void> commitChange(
    String? consent, {
    required bool Function() stillCurrent,
  }) async {
    final relative = _relative;
    if ((consent != null && relative.isNotEmpty) ||
        await FileSystemEntity.isLink(_staged.path)) {
      throw const FileSystemException('Cannot save sharing settings.');
    }
    // Never expose a partially written folder name as a complete choice.
    await _staged.writeAsString(_choice(consent), flush: true);
    if (!await _markerMatches(relative)) {
      throw const FileSystemException('The shared folder changed.');
    }
    // A later tap may have superseded this save during the flush. Keep
    // the final check and the same-directory rename in one event turn.
    if (stillCurrent()) _staged.renameSync(_state.path);
  }

  // A failed write to the normal staging path must not leave 41 pointing
  // to the previous folder if an empty replacement can still be staged.
  Future<void> emergencyOff() => _save('', suffix: '.off');

  String get path => _safe(_relative) ? '${documents.path}/$_relative' : '';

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

  /// The chosen folder exists inside Documents with no link on its path.
  bool get accessible => _accessible(_relative);

  bool _accessible(String relative) {
    if (!_safe(relative)) return false;
    try {
      final canonical = documents.resolveSymbolicLinksSync();
      final dir = Directory('${documents.path}/$relative');
      if (dir.resolveSymbolicLinksSync() != '$canonical/$relative') {
        return false;
      }
      dir.listSync(followLinks: false);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  String _validateSelection(String selected) {
    final prefix = '${documents.path}/';
    final relative = selected.startsWith(prefix)
        ? selected.substring(prefix.length)
        : '';
    if (!_accessible(relative)) {
      throw const FileSystemException(
        'Choose a folder inside Mai An in Files.',
      );
    }
    return relative;
  }

  Future<void> stageFolder(String selected) async =>
      _save(_validateSelection(selected));

  Future<void> stageOff() => _save('');
  Future<void> _save(String relative, {String suffix = '.tmp'}) async {
    final tmp = File('${_marker.path}$suffix');
    if (await FileSystemEntity.isLink(tmp.path)) {
      throw const FileSystemException('Cannot save shared folder.');
    }
    await tmp.writeAsString(relative, flush: true);
    await tmp.rename(_marker.path);
    _readable = true;
    _relative = relative;
  }

  Future<void> select(String selected) async =>
      _selectOnly(_validateSelection(selected));

  Future<void> clear() => _selectOnly('');
  Future<void> _selectOnly(String relative) async {
    await beginChange();
    await _save(relative);
    await commitChange(null, stillCurrent: () => true);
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
      // Shared all the same, without its audio details. Never log full paths.
      debugPrint('Soulseek share: tags unreadable (${e.runtimeType})');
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
    if (iphoneFolder == null &&
        _entries != null &&
        _scannedFolder == folder()) {
      return _entries!;
    }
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
          if (!identical(_running, next)) return <ShareEntry>[];
          if (folder() != root) {
            if (iphoneFolder != null) {
              _entries = null;
              _scannedFolder = null;
              _scannedAt = null;
            }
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
