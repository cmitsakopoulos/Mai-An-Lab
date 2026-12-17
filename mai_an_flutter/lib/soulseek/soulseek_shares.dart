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
  String _relative = 'Soulseek Share';
  bool _missing = true;
  bool _readable = true;

  // 41 knows only the marker. A separate commit record distinguishes an
  // untouched legacy install from an interrupted change or a lost marker.
  File get _state => File('${_marker.path}.state');

  String _choice(String? consent) => consent != null
      ? 'library:$consent'
      : _relative.isEmpty
      ? 'off'
      : 'folder:$_relative';

  Future<bool> agreesWith(String? consent, {bool restoring = false}) async {
    if (!_readable || (consent != null && (_missing || _relative.isNotEmpty))) {
      return false;
    }
    try {
      if (await FileSystemEntity.isLink(_state.path) ||
          await FileSystemEntity.isLink(_marker.path)) {
        return false;
      }
      if (_missing
          ? await _marker.exists()
          : await _marker.readAsString() != _relative) {
        return false;
      }
      final String saved;
      try {
        saved = await _state.readAsString();
      } on PathNotFoundException {
        // A pending legacy write is not evidence of first use.
        if (consent != null ||
            await FileSystemEntity.type(
                  '${_marker.path}.tmp',
                  followLinks: false,
                ) !=
                FileSystemEntityType.notFound) {
          return false;
        }
        if (!_missing) {
          if (!restoring) return false;
          await _writeState('legacy');
        }
        return true;
      }
      if (_missing) return false;
      if (saved == 'legacy') return consent == null;
      return saved == _choice(consent);
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  // A torn write (including an empty file) grants nothing. Invalidate the
  // previous choice before touching either of the two legacy files.
  Future<void> _writeState(String value) async {
    if (await FileSystemEntity.isLink(_state.path)) {
      throw const FileSystemException('Cannot save sharing settings.');
    }
    await _state.writeAsString(value, flush: true);
  }

  Future<void> beginChange() => _writeState('pending');

  Future<void> commitChange(String? consent) async {
    if (_missing ||
        (consent != null && _relative.isNotEmpty) ||
        await _marker.readAsString() != _relative) {
      throw const FileSystemException('The shared folder changed.');
    }
    await _writeState(_choice(consent));
  }

  // A failed write to the normal staging path must not leave 41 pointing
  // to the previous folder if an empty replacement can still be staged.
  Future<void> emergencyOff() => _save('', suffix: '.off');

  String get path => _safe(_relative) ? '${documents.path}/$_relative' : '';
  Future<void> load() async {
    _readable = true;
    _missing = false;
    try {
      _relative = await _marker.readAsString();
    } on PathNotFoundException {
      _missing = true;
      _relative =
          await FileSystemEntity.type(_state.path, followLinks: false) ==
              FileSystemEntityType.notFound
          ? 'Soulseek Share'
          : '';
    } on FileSystemException {
      _readable = false;
      _relative = '';
    } on FormatException {
      _readable = false;
      _relative = '';
    }
  }

  bool _safe(String relative) =>
      relative.isNotEmpty &&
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
  Future<void> _save(String relative, {String suffix = '.tmp'}) async {
    final tmp = File('${_marker.path}$suffix');
    if (await FileSystemEntity.isLink(tmp.path)) {
      throw const FileSystemException('Cannot save shared folder.');
    }
    await tmp.writeAsString(relative, flush: true);
    await tmp.rename(_marker.path);
    _missing = false;
    _readable = true;
    _relative = relative;
  }

  Future<List<ShareEntry>> scan(String selected) async {
    if (selected != path || !_safe(_relative)) return [];
    if (_relative == 'Soulseek Share' &&
        !await _marker.exists() &&
        await FileSystemEntity.type(path, followLinks: false) ==
            FileSystemEntityType.notFound) {
      await Directory(path).create();
    }
    return _accessible(_relative) ? scanShareFolder(selected) : [];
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
