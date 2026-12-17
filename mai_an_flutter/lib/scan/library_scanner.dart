import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'package:mai_an_core/catalogue.dart'
    show fileFactsOf, songTagsOf, songUidOf;

import '../data/catalogue_sync.dart' show Projected, projectFilesBatch;
import '../data/library_repository.dart';
import '../downloads/file_names.dart' show catalogueStagingFolder;
import 'storage_paths.dart';
import 'ios_folders.dart';
import 'library_folder.dart' show iosGrantForOperation;
import 'tinytag.dart';

/// `LibraryScanner.supported_extensions`.
const kScanExtensions = [
  '.mp3',
  '.flac',
  '.m4a',
  '.wav',
  '.ogg',
  '.opus',
  '.aac',
  '.mp4',
];

/// `_get_disk_files`: every supported file under [root] with its mtime, in
/// `os.scandir` order (depth first, a folder's entries in directory order).
/// Symlinked files count; symlinked folders are not followed. Unreadable
/// entries and folders are skipped.
Map<String, double> diskFiles(
  String root, {
  bool Function()? stop,
  bool strict = false,
}) {
  final out = <String, double>{};
  void scan(String dir) {
    if (stop?.call() ?? false) return;
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(dir).listSync(followLinks: false);
    } on FileSystemException {
      if (strict) rethrow;
      return;
    }
    for (final e in entries) {
      if (stop?.call() ?? false) break;
      final isFile =
          e is File || (e is Link && FileSystemEntity.isFileSync(e.path));
      if (isFile) {
        if (_supported(e.path)) {
          try {
            final st = FileStat.statSync(e.path);
            if (st.type == FileSystemEntityType.notFound) {
              if (strict) {
                throw FileSystemException('Cannot stat music file', e.path);
              }
              continue;
            }
            // Milliseconds: dart:io has no finer mtime (Python: ns). The
            // scanner only rereads a file whose mtime moved by over 1 s.
            out[e.path] = st.modified.microsecondsSinceEpoch / 1e6;
          } on FileSystemException {
            if (strict) rethrow;
            // skipped, as in Python
          }
        }
      } else if (e is Directory &&
          _basename(e.path) != catalogueStagingFolder) {
        scan(e.path);
      }
    }
  }

  scan(root);
  return out;
}

bool _supported(String path) {
  final name = path.toLowerCase();
  return kScanExtensions.any(name.endsWith);
}

String _basename(String path) => path.substring(path.lastIndexOf('/') + 1);

/// `os.path.splitext(path)[1][1:].upper()`: leading dots of the name don't
/// start an extension.
String formatOf(String path) {
  final name = _basename(path);
  var i = name.lastIndexOf('.');
  if (i <= 0) return '';
  var j = 0;
  while (j < i && name[j] == '.') {
    j++;
  }
  if (j == i) return '';
  return name.substring(i + 1).toUpperCase();
}

bool _truthy(Object? v) => v != null && v != '' && v != 0;

/// `_read_tags_batch`: the files tinytag can read and that have a title or
/// an artist; the rest are skipped.
List<ScannedTrack> readTagsBatch(
  List<(String, double)> batch, {
  bool imported = false,
}) {
  final out = <ScannedTrack>[];
  for (final (path, mtime) in batch) {
    try {
      final tag = TinyTag.get(path);
      final untagged = !_truthy(tag.title) && !_truthy(tag.artist);
      if (untagged && (!imported || (tag.duration ?? 0) <= 0)) continue;
      final name = _basename(path);
      final title = untagged && name.lastIndexOf('.') > 0
          ? name.substring(0, name.lastIndexOf('.'))
          : tag.title ?? name;
      out.add(
        ScannedTrack(
          title: _truthy(title) ? title : name,
          artist: [
            tag.albumartist,
            tag.artist,
          ].firstWhere(_truthy, orElse: () => 'Unknown Artist')!,
          album: _truthy(tag.album) ? tag.album! : 'Unknown Album',
          year: tag.year,
          genre: tag.genre,
          duration: _truthy(tag.duration) ? tag.duration! : 0.0,
          path: path,
          format: formatOf(path),
          addedDate: mtime,
          bitrate: _truthy(tag.bitrate) ? tag.bitrate! : 0,
          trackNum: tag.track,
          songTags: {...songTagsOf(tag), if (untagged) 'title': title},
          songUid: songUidOf(tag),
          facts: fileFactsOf(tag, codec: formatOf(path), mtime: mtime),
        ),
      );
    } on FileSystemException catch (e) {
      if (Platform.isIOS && const {1, 13}.contains(e.osError?.errorCode)) {
        rethrow;
      }
      debugPrint('Failed to read $path: $e');
    } catch (e) {
      debugPrint('Failed to parse $path: $e');
    }
  }
  return out;
}

/// Progress: [percent] is -1 while the folder is being walked, else 0–100.
typedef ScanProgress = void Function(double percent, String message);

/// `utils/library_scanner.py`: indexes the library folder into the
/// database. Only new and changed files (mtime moved by more than 1 s) are
/// read; files gone from disk are removed. A large scan (200 files or more)
/// drops the per-row insert trigger and rebuilds counts and search in one
/// pass at the end.
///
/// The folder walk and tag reading run on background isolates (Python:
/// `asyncio.to_thread`), the writes on the database's own isolate.
class LibraryScanner {
  LibraryScanner({
    required String targetFolder,
    required this.repo,
    this.onProgress,
    this.onInsertedNew,
    String? home,
  }) : targetFolder = targetFolder.isEmpty
           ? ''
           : absPath(targetFolder, home: home);

  final String targetFolder;
  final LibraryRepository repo;
  final ScanProgress? onProgress;
  final Future<void> Function(List<String> paths)? onInsertedNew;
  bool _stop = false;

  static const batchSize = 500; // database insert granularity
  static const readChunkSize = 50; // tag-read granularity, for progress
  static const bulkThreshold = 200;

  void stop() => _stop = true;

  /// Runs the scan. Returns how many files were read (Python's completion
  /// count: files skipped for lacking tags count too), or null when stopped
  /// before the walk finished (Python returns without completing).
  Future<int?> run() async {
    final grant = await iosGrantForOperation(targetFolder);
    if (targetFolder.isEmpty ||
        (grant == null && !Directory(targetFolder).existsSync())) {
      if (Platform.isIOS) {
        throw FileSystemException(
          'Library folder unavailable. Unlock the iPhone and check Files access.',
          targetFolder,
        );
      }
      debugPrint('Target folder does not exist or is empty.');
      return 0;
    }
    final dbState = await repo.pathMtimeMap();
    onProgress?.call(-1, 'Calculating library size...');
    final root = targetFolder;
    final disk = grant == null
        ? await Isolate.run(() => diskFiles(root, strict: Platform.isIOS))
        : await IosFolders.listAudio(grant, kScanExtensions);
    if (_stop) return null;

    // On iPhone other folders may contain existing local imports or saved
    // downloads. Only this folder's contents were observed by this scan.
    bool scanned(String path) =>
        !IosFolders.enabled || path.startsWith('$root/');
    final deleted = [
      for (final p in dbState.keys)
        if (scanned(p) && !disk.containsKey(p)) p,
    ];
    if (deleted.isNotEmpty) await repo.deleteTracksByPaths(deleted);

    // Files of songs deleted from the library are passed over while they
    // are unchanged; one that changed or left is no longer on the list.
    final ignored = await repo.ignoredFiles();
    final unignore = [
      for (final e in ignored.entries)
        if (scanned(e.key) &&
            (!disk.containsKey(e.key) ||
                e.value == null ||
                (e.value! - disk[e.key]!).abs() > 1.0))
          e.key,
    ];
    if (unignore.isNotEmpty) await repo.unignoreFiles(unignore);
    for (final p in unignore) {
      ignored.remove(p);
    }

    final toProcess = <(String, double)>[];
    disk.forEach((path, mtime) {
      final known = dbState[path];
      if (!dbState.containsKey(path) && ignored.containsKey(path)) return;
      if (!dbState.containsKey(path) ||
          known == null ||
          (known - mtime).abs() > 1.0) {
        toProcess.add((path, mtime));
      }
    });

    final total = toProcess.length;
    if (total == 0) {
      await repo.pruneOrphans();
      if (grant == null) {
        await _readImports();
        await _projectStale();
      }
      return 0;
    }

    final aliases = await repo.artistAliases();
    // iOS may terminate us between batches. Keep database triggers enabled
    // there so a half-finished scan still has consistent counts and search.
    final bulk = !Platform.isIOS && total >= bulkThreshold;
    if (bulk) await repo.beginBulkImport();
    var processed = 0;
    try {
      for (var i = 0; i < total && !_stop; i += batchSize) {
        final chunk = toProcess.sublist(i, _min(i + batchSize, total));
        final results = <ScannedTrack>[];
        for (var j = 0; j < chunk.length && !_stop; j += readChunkSize) {
          final sub = chunk.sublist(j, _min(j + readChunkSize, chunk.length));
          Future<List<ScannedTrack>> read() =>
              Isolate.run(() => readTagsBatch(sub));
          results.addAll(
            grant == null
                ? await read()
                : await IosFolders.read(grant, [
                    for (final e in sub) e.$1,
                  ], read),
          );
          processed += sub.length;
          final current = sub.isEmpty ? '' : _basename(sub.last.$1);
          var msg = '$processed/$total';
          if (current.isNotEmpty) msg += ' — $current';
          onProgress?.call(processed / total * 100, msg);
        }
        if (results.isNotEmpty) {
          await repo.insertTracksBatch(results, aliases);
          if (onInsertedNew != null) {
            final newlyAdded = [
              for (final r in results)
                if (!dbState.containsKey(r.path)) r.path,
            ];
            if (newlyAdded.isNotEmpty) await onInsertedNew!(newlyAdded);
          }
        }
      }
    } finally {
      if (bulk) await repo.endBulkImport();
    }
    await repo.checkpoint();
    if (_stop) return null;
    await repo.pruneOrphans();
    // An external scan reads provider files. The legacy whole-library
    // migration and automatic tag rewrites belong to local maintenance.
    if (grant == null) {
      await _readImports();
      await _projectStale();
    }
    return processed;
  }

  /// Files whose tags are behind their songs (a merge, a turned-down
  /// proposal; the metadata editor writes its own) get them rewritten from
  /// the song: artwork and tags the song doesn't hold stay. A file that
  /// can't be rewritten intact is left as it was and tried next scan.
  Future<void> _projectStale() async {
    var after = 0, done = 0, failed = 0;
    while (!_stop) {
      final batch = await repo.catalogueStale(after, readChunkSize);
      if (batch.isEmpty) break;
      after = batch.last.id;
      final out = await Isolate.run(() => projectFilesBatch(batch));
      await repo.catalogueProjected(out);
      done += out.where((Projected o) => o.error == null).length;
      failed += out.where((Projected o) => o.error != null).length;
      onProgress?.call(100, 'Updating tags: $done written');
    }
    if (failed > 0) {
      debugPrint('Tags: $failed files could not be rewritten');
    }
  }

  /// Files the 4.0 catalogue imported from the 3.x tables hold guesses
  /// (one artist per track, no composer or disc) until their tags are read
  /// once. The first scan after the update reads them all, in the
  /// background like any scan; later scans find none.
  Future<void> _readImports() async {
    var left = await repo.catalogueUnreadImportCount();
    if (left == 0) return;
    final total = left;
    List<String>? last;
    while (!_stop) {
      final paths = await repo.catalogueUnreadImports(readChunkSize * 4);
      // Done, or a write that keeps failing (logged): don't spin.
      if (paths.isEmpty || listEquals(paths, last)) break;
      last = paths;
      final batch = [for (final p in paths) (p, _mtimeOf(p) ?? 0.0)];
      final read = await Isolate.run(() => readTagsBatch(batch));
      if (_stop) return;
      await repo.catalogueReadImports(paths, read);
      left = (left - paths.length).clamp(0, total);
      onProgress?.call(
        (total - left) / total * 100,
        'Reading tags for the 4.0 library: ${total - left}/$total',
      );
    }
  }
}

double? _mtimeOf(String path) {
  try {
    final st = FileStat.statSync(path);
    if (st.type == FileSystemEntityType.notFound) return null;
    return st.modified.microsecondsSinceEpoch / 1e6;
  } on FileSystemException {
    return null;
  }
}

int _min(int a, int b) => a < b ? a : b;
