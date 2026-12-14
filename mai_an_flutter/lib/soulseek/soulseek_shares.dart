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
  ShareLibrary({required this.folder, this.scan = scanShareFolder});

  /// The share folder now (from config).
  String Function() folder;
  final Future<List<ShareEntry>> Function(String root) scan;

  List<ShareEntry>? _entries;
  String? _scannedFolder;
  DateTime? _scannedAt;
  Future<List<ShareEntry>>? _running;

  List<ShareEntry>? get entries => _entries;
  int get fileCount => _entries?.length ?? 0;
  DateTime? get scannedAt => _scannedAt;
  bool get scanning => _running != null;

  /// The current list, scanning first when there's none for this folder.
  Future<List<ShareEntry>> current() async {
    if (_entries != null && _scannedFolder == folder()) return _entries!;
    return rescan();
  }

  /// Reads the folder again. Calls while one runs share it.
  Future<List<ShareEntry>> rescan() {
    final running = _running;
    if (running != null) return running;
    final root = folder();
    final f = scan(root).then((list) {
      _entries = list;
      _scannedFolder = root;
      _scannedAt = DateTime.now();
      return list;
    });
    _running = f;
    notifyListeners();
    return f.whenComplete(() {
      _running = null;
      notifyListeners();
    });
  }
}
