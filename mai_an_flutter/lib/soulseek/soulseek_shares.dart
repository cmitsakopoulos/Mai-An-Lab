import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../scan/library_scanner.dart' show diskFiles;
import '../scan/storage_paths.dart' show StoragePlatform;
import '../scan/tinytag.dart';
import '../sources/source_config.dart';

/// What Mai-An shares on Soulseek (M3, docs/SOULSEEK_M3_M4_PLAN.md): the
/// audio files in one folder the user fills on purpose. Mai-An lists them
/// and sends the list to the engine before each login (`setShares`, the
/// contract's §6); the engine keeps it in memory for that session only and
/// serves a file only when a peer asks for exactly a name on this list.

/// The root of every name peers see: `@@maian\Artist\Album\01 - Title.flac`.
const kShareVirtualRoot = r'@@maian\';

/// The engine's ShareIndex limits.
const kMaxSharedFiles = 100000;
const kMaxVirtualPathLength = 1024;

/// One `setShares` part's arguments stay under the engine's 64 KB.
const kSharePartBytes = 60 * 1024;

/// Audio the engine will serve.
const kShareExtensions = [
  '.mp3',
  '.flac',
  '.m4a',
  '.wav',
  '.ogg',
  '.opus',
  '.aac',
];

/// The folder Mai-An suggests: `Music/Soulseek Share`.
String defaultShareFolder(String musicDir) => '$musicDir/Soulseek Share';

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

  String get path => _safe(_relative) ? '${documents.path}/$_relative' : '';
  Future<void> load() async {
    try {
      _relative = await _marker.readAsString();
    } on PathNotFoundException {
      _relative = 'Soulseek Share';
    } on FileSystemException {
      _relative = '';
    } on FormatException {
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
    await tmp.writeAsString(relative, flush: true);
    await tmp.rename(_marker.path);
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

class ShareEntry {
  const ShareEntry({
    required this.virtualPath,
    required this.path,
    required this.size,
    this.length,
    this.bitRate,
    this.sampleRate,
    this.bitDepth,
  });

  final String virtualPath;
  final String path;
  final int size;

  /// Seconds; kbps; Hz; bits.
  final int? length;
  final int? bitRate;
  final int? sampleRate;
  final int? bitDepth;

  Map<String, Object?> toJson() => {
    'virtualPath': virtualPath,
    'path': path,
    'size': size,
    if (length != null) 'length': length,
    if (bitRate != null) 'bitRate': bitRate,
    if (sampleRate != null) 'sampleRate': sampleRate,
    if (bitDepth != null) 'bitDepth': bitDepth,
  };
}

/// The name peers see for [path] inside the share folder [root], or null
/// when the network can't carry it. Files straight in [root] go in a folder
/// named after it, because every shared file needs one.
String? virtualPathFor(String root, String path) {
  final r = root.endsWith('/') ? root.substring(0, root.length - 1) : root;
  if (!path.startsWith('$r/')) return null;
  final parts = path.substring(r.length + 1).split('/');
  if (parts.length == 1) parts.insert(0, r.substring(r.lastIndexOf('/') + 1));
  for (final p in parts) {
    // A backslash would split the name differently on the network.
    if (p.isEmpty || p == '.' || p == '..' || p.contains(r'\')) return null;
    if (p.codeUnits.any((c) => c < 0x20 || c == 0x7f)) return null;
  }
  final v = kShareVirtualRoot + parts.join(r'\');
  return v.length > kMaxVirtualPathLength ? null : v;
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

/// The `setShares` calls for [entries], in order: each a JSON object under
/// [kSharePartBytes]. An empty share is one part with no files.
List<Map<String, Object?>> shareParts(String root, List<ShareEntry> entries) {
  final chunks = <List<Map<String, Object?>>>[[]];
  // part, parts, root and the punctuation around them.
  final overhead = utf8.encode(jsonEncode(root)).length + 64;
  var bytes = overhead;
  for (final e in entries) {
    final json = e.toJson();
    final n = utf8.encode(jsonEncode(json)).length + 1;
    if (chunks.last.isNotEmpty && bytes + n > kSharePartBytes) {
      chunks.add([]);
      bytes = overhead;
    }
    chunks.last.add(json);
    bytes += n;
  }
  return [
    for (var i = 0; i < chunks.length; i++)
      {'part': i, 'parts': chunks.length, 'root': root, 'files': chunks[i]},
  ];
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
