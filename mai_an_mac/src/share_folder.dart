import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:mai_an_core/soulseek_shares.dart';
import 'package:mai_an_core/tinytag.dart';
import 'package:path/path.dart' as p;

/// What the shared Soulseek folder held when it was last read.
class SharedMusic {
  const SharedMusic(this.folder, this.files, this.readAt);
  final String folder;
  final List<ShareEntry> files;
  final DateTime readAt;
}

/// The folder this computer shares on Soulseek, read as the phone reads its
/// own: every song with its length and quality, which other people's searches
/// show. Kept in [store], so a restart still knows what is shared and only
/// new or changed songs are opened again.
class SharedFolder {
  SharedFolder(this.store);

  /// A JSON file; null keeps nothing.
  final String? store;

  SharedMusic? _last;
  final _seen = <String, List<int?>>{};
  bool _loaded = false;

  /// What [folder] held when last read; null when it has not been.
  SharedMusic? last(String folder) {
    _load();
    return _last?.folder == folder ? _last : null;
  }

  /// Reads [folder]. One that isn't there (its drive unplugged) is empty,
  /// and what is known about its songs stays.
  Future<List<ShareEntry>> read(String folder) async {
    _load();
    final seen = Map.of(_seen);
    if (!await Directory(folder).exists()) {
      _last = SharedMusic(folder, const [], DateTime.now());
      return const [];
    }
    final (files, now) = await Isolate.run(() => scanShare(folder, seen));
    _seen
      ..clear()
      ..addAll(now);
    _last = SharedMusic(folder, files, DateTime.now());
    await _save();
    return files;
  }

  void _load() {
    if (_loaded) return;
    _loaded = true;
    final path = store;
    if (path == null) return;
    try {
      final j = jsonDecode(File(path).readAsStringSync()) as Map;
      final folder = j['folder'] as String;
      final files = <ShareEntry>[];
      for (final MapEntry(:key, :value) in (j['files'] as Map).entries) {
        final path = key as String;
        final known = (value as List).cast<int?>();
        _seen[path] = known;
        final virtual = virtualPathFor(folder, path);
        if (virtual != null) files.add(_entry(virtual, path, known));
      }
      _last = SharedMusic(
        folder,
        files,
        DateTime.fromMillisecondsSinceEpoch(j['at'] as int),
      );
    } catch (_) {
      // Not written yet, or unreadable: the folder is read again.
      _seen.clear();
    }
  }

  Future<void> _save() async {
    final path = store, last = _last;
    if (path == null || last == null) return;
    try {
      final tmp = File('$path.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'folder': last.folder,
          'at': last.readAt.millisecondsSinceEpoch,
          'files': _seen,
        }),
        flush: true,
      );
      await tmp.rename(path);
    } on FileSystemException {
      // Read again after the next start.
    }
  }
}

ShareEntry _entry(String virtual, String path, List<int?> k) => ShareEntry(
  virtualPath: virtual,
  path: path,
  size: k[0]!,
  length: k[2],
  bitRate: k[3],
  sampleRate: k[4],
  bitDepth: k[5],
);

/// The songs in [root], and what was read of each: size, time changed,
/// seconds, kbps, Hz and bits. A song in [seen] that has not changed is not
/// opened.
(List<ShareEntry>, Map<String, List<int?>>) scanShare(
  String root,
  Map<String, List<int?>> seen,
) {
  final paths = <String>[];
  void walk(Directory dir) {
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      return; // A folder that can't be opened keeps the others shared.
    }
    for (final e in entries) {
      // Hidden folders hold unfinished work, a download's among them.
      if (p.basename(e.path).startsWith('.')) continue;
      if (e is Directory) walk(e);
      if (e is File &&
          kShareExtensions.contains(p.extension(e.path).toLowerCase())) {
        paths.add(e.path);
      }
    }
  }

  walk(Directory(root).absolute);
  paths.sort();
  final files = <ShareEntry>[];
  final now = <String, List<int?>>{};
  for (final path in paths) {
    if (files.length >= kMaxSharedFiles) break;
    final virtual = virtualPathFor(root, path);
    if (virtual == null) continue;
    final stat = FileStat.statSync(path);
    if (stat.type != FileSystemEntityType.file || stat.size <= 0) continue;
    final changed = stat.modified.millisecondsSinceEpoch;
    var known = seen[path];
    if (known == null ||
        known.length != 6 ||
        known[0] != stat.size ||
        known[1] != changed) {
      int? length, bitRate, sampleRate, bitDepth;
      try {
        final tag = TinyTag.get(path);
        length = tag.duration?.round();
        bitRate = tag.bitrate?.round();
        sampleRate = tag.samplerate;
        bitDepth = tag.bitdepth;
      } catch (_) {
        // Shared all the same, without its length and quality.
      }
      known = [stat.size, changed, length, bitRate, sampleRate, bitDepth];
    }
    now[path] = known;
    files.add(_entry(virtual, path, known));
  }
  return (files, now);
}
