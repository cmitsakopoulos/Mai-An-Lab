import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'package:mai_an_core/catalogue.dart'
    show fileFactsOf, songTagsOf, songUidOf;

import '../data/catalogue_sync.dart' show Projected, projectFilesBatch;
import '../data/library_repository.dart';
import '../downloads/file_names.dart' show catalogueStagingFolder;
import 'scan_report.dart';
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
  void Function(int found)? onFound,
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
            if (onFound != null && out.length % 100 == 0) onFound(out.length);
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

/// How a scan reports where it is (PLAN_SCAN_UI.md S2).
typedef ScanReporter = void Function(ScanReport report);

/// `utils/library_scanner.py`: indexes the library folder into the
/// database. Only new and changed files (mtime moved by more than 1 s) are
/// read; files gone from disk are removed. A large scan (200 files or more)
/// runs with the database's bulk-import mode on and rebuilds in one pass at
/// the end.
///
/// The folder walk runs on a background isolate, tag reading on one
/// long-lived isolate for the whole scan, the writes on the database's own
/// isolate; a batch is written while the next one is read.
class LibraryScanner {
  LibraryScanner({
    required String targetFolder,
    required this.repo,
    this.onReport,
    this.onInsertedNew,
    String? home,
  }) : targetFolder = targetFolder.isEmpty
           ? ''
           : absPath(targetFolder, home: home);

  final String targetFolder;
  final LibraryRepository repo;
  final ScanReporter? onReport;
  final Future<void> Function(List<String> paths)? onInsertedNew;
  bool _stop = false;

  static const batchSize = 500; // database insert granularity
  static const readChunkSize = 50; // tag-read granularity, for progress
  static const bulkThreshold = 200;

  /// What the last [run] changed (its done line).
  ScanOutcome outcome = const ScanOutcome();

  /// Time per stage of the last [run], for the debug log (S4).
  final timings = <String, Duration>{};

  void stop() => _stop = true;

  void _report(ScanReport r) => onReport?.call(r);

  /// Runs the scan. Returns how many files were read (Python's completion
  /// count: files skipped for lacking tags count too), or null when stopped
  /// before the walk finished (Python returns without completing).
  Future<int?> run() async {
    final clock = Stopwatch()..start();
    var mark = Duration.zero;
    void lap(String stage) {
      timings[stage] = clock.elapsed - mark;
      mark = clock.elapsed;
    }

    timings.clear();
    outcome = const ScanOutcome();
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
    _report(const ScanReport(ScanStage.walking));
    final dbState = await repo.pathMtimeMap();
    final root = targetFolder;
    final Map<String, double> disk;
    if (grant == null) {
      // The walk counts as it goes, so a big folder never looks stuck.
      final found = ReceivePort();
      final send = found.sendPort;
      found.listen((n) {
        if (n is int) {
          _report(
            ScanReport(
              ScanStage.walking,
              done: n,
              detail: 'Found ${countLabel(n)} files',
            ),
          );
        }
      });
      try {
        disk = await _walk(root, Platform.isIOS, send);
      } finally {
        found.close();
      }
    } else {
      disk = await IosFolders.listAudio(grant, kScanExtensions);
    }
    lap('walk');
    if (_stop) return null;
    _report(
      ScanReport(
        ScanStage.comparing,
        detail: '${countLabel(disk.length)} files',
      ),
    );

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
    var fresh = 0, changed = 0;
    disk.forEach((path, mtime) {
      final known = dbState[path];
      if (!dbState.containsKey(path) && ignored.containsKey(path)) return;
      if (!dbState.containsKey(path)) {
        fresh++;
        toProcess.add((path, mtime));
      } else if (known == null || (known - mtime).abs() > 1.0) {
        changed++;
        toProcess.add((path, mtime));
      }
    });
    lap('compare');

    final total = toProcess.length;
    _report(
      ScanReport(
        ScanStage.comparing,
        detail: [
          '${countLabel(disk.length)} files',
          if (total == 0 && deleted.isEmpty) 'nothing new',
          if (fresh > 0) '${countLabel(fresh)} new',
          if (changed > 0) '${countLabel(changed)} changed',
          if (deleted.isNotEmpty) '${countLabel(deleted.length)} gone',
        ].join(' · '),
      ),
    );
    var retagged = 0;
    if (total == 0) {
      _report(const ScanReport(ScanStage.tidying));
      await repo.pruneOrphans();
      lap('tidy');
      if (grant == null) {
        retagged += await _readImports();
        retagged += await _projectStale();
        lap('tags');
      }
      outcome = ScanOutcome(removed: deleted.length, retagged: retagged);
      _logTimings();
      return 0;
    }

    final aliases = await repo.artistAliases();
    // iOS may terminate us between batches. Keep database triggers enabled
    // there so a half-finished scan still has consistent counts and search.
    final bulk = !Platform.isIOS && total >= bulkThreshold;
    final reader = grant == null ? await _TagReader.start() : null;
    if (bulk) await repo.beginBulkImport();
    var processed = 0, added = 0, updated = 0;
    final pace = Stopwatch()..start();
    // The batch being written while the next is read (S4).
    Future<void>? writing;
    try {
      for (var i = 0; i < total && !_stop; i += batchSize) {
        final chunk = toProcess.sublist(i, _min(i + batchSize, total));
        final results = <ScannedTrack>[];
        for (var j = 0; j < chunk.length && !_stop; j += readChunkSize) {
          final sub = chunk.sublist(j, _min(j + readChunkSize, chunk.length));
          results.addAll(
            reader != null
                ? await reader.read(sub)
                : await IosFolders.read(grant!, [
                    for (final e in sub) e.$1,
                  ], () => _readOff(sub)),
          );
          processed += sub.length;
          final current = sub.isEmpty ? '' : _basename(sub.last.$1);
          Duration? eta;
          final spent = pace.elapsed;
          if (processed >= readChunkSize * 2 &&
              spent > const Duration(seconds: 1)) {
            eta = spent * ((total - processed) / processed);
          }
          _report(
            ScanReport(
              ScanStage.reading,
              done: processed,
              total: total,
              detail:
                  '${countLabel(processed)} of ${countLabel(total)}'
                  '${current.isEmpty ? '' : ' · $current'}',
              eta: eta,
            ),
          );
        }
        for (final r in results) {
          if (dbState.containsKey(r.path)) {
            updated++;
          } else {
            added++;
          }
        }
        if (writing != null) await writing;
        writing = null;
        if (results.isNotEmpty) {
          writing = repo.insertTracksBatch(results, aliases).then((_) async {
            if (onInsertedNew != null) {
              final newlyAdded = [
                for (final r in results)
                  if (!dbState.containsKey(r.path)) r.path,
              ];
              if (newlyAdded.isNotEmpty) await onInsertedNew!(newlyAdded);
            }
          });
        }
      }
      if (writing != null) {
        _report(
          ScanReport(
            ScanStage.saving,
            done: processed,
            total: total,
            detail: '${countLabel(added + updated)} songs',
          ),
        );
        await writing;
        writing = null;
      }
    } finally {
      reader?.close();
      if (writing != null) {
        // Another error is on its way out: this write's own is secondary.
        try {
          await writing;
        } catch (e) {
          debugPrint('scan write after a failure: $e');
        }
      }
      lap('read');
      _report(const ScanReport(ScanStage.tidying));
      if (bulk) await repo.endBulkImport();
    }
    await repo.checkpoint();
    if (_stop) return null;
    await repo.pruneOrphans();
    lap('tidy');
    // An external scan reads provider files. The legacy whole-library
    // migration and automatic tag rewrites belong to local maintenance.
    if (grant == null) {
      retagged += await _readImports();
      retagged += await _projectStale();
      lap('tags');
    }
    outcome = ScanOutcome(
      added: added,
      updated: updated,
      removed: deleted.length,
      retagged: retagged,
    );
    _logTimings();
    return processed;
  }

  void _logTimings() {
    debugPrint(
      'Library scan: ${[for (final e in timings.entries) '${e.key} ${e.value.inMilliseconds} ms'].join(', ')}',
    );
  }

  /// Files whose tags are behind their songs (a merge, a turned-down
  /// proposal; the metadata editor writes its own) get them rewritten from
  /// the song: artwork and tags the song doesn't hold stay. A file that
  /// can't be rewritten intact is left as it was and tried next scan.
  Future<int> _projectStale() async {
    var after = 0, done = 0, failed = 0;
    while (!_stop) {
      final batch = await repo.catalogueStale(after, readChunkSize);
      if (batch.isEmpty) break;
      after = batch.last.id;
      final out = await Isolate.run(() => projectFilesBatch(batch));
      await repo.catalogueProjected(out);
      done += out.where((Projected o) => o.error == null).length;
      failed += out.where((Projected o) => o.error != null).length;
      _report(
        ScanReport(
          ScanStage.tags,
          label: 'Updating tags in files',
          detail: '${countLabel(done)} written',
        ),
      );
    }
    if (failed > 0) {
      debugPrint('Tags: $failed files could not be rewritten');
    }
    return done;
  }

  /// Files the 4.0 catalogue imported from the 3.x tables hold guesses
  /// (one artist per track, no composer or disc) until their tags are read
  /// once. The first scan after the update reads them all, in the
  /// background like any scan; later scans find none.
  Future<int> _readImports() async {
    var left = await repo.catalogueUnreadImportCount();
    if (left == 0) return 0;
    final total = left;
    List<String>? last;
    while (!_stop) {
      final paths = await repo.catalogueUnreadImports(readChunkSize * 4);
      // Done, or a write that keeps failing (logged): don't spin.
      if (paths.isEmpty || listEquals(paths, last)) break;
      last = paths;
      final batch = [for (final p in paths) (p, _mtimeOf(p) ?? 0.0)];
      final read = await Isolate.run(() => readTagsBatch(batch));
      if (_stop) return total - left;
      await repo.catalogueReadImports(paths, read);
      left = (left - paths.length).clamp(0, total);
      _report(
        ScanReport(
          ScanStage.tags,
          label: 'Reading tags for the 4.0 library',
          done: total - left,
          total: total,
          detail: '${countLabel(total - left)} of ${countLabel(total)}',
        ),
      );
    }
    return total - left;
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

/// The folder walk on its own isolate, counting to [found] as it goes.
/// Top level: a closure inside the scanner would carry the scanner (and
/// its database handle) into the isolate message.
Future<Map<String, double>> _walk(String root, bool strict, SendPort found) =>
    Isolate.run(
      () => diskFiles(root, strict: strict, onFound: (n) => found.send(n)),
    );

Future<List<ScannedTrack>> _readOff(List<(String, double)> batch) =>
    Isolate.run(() => readTagsBatch(batch));

/// One tag-reading isolate for a whole scan (S4), instead of a new one per
/// 50 files. One request at a time.
class _TagReader {
  _TagReader._(this._isolate, this._inbox, this._replies);

  final Isolate _isolate;
  final SendPort _inbox;
  final StreamIterator<Object?> _replies;

  static Future<_TagReader> start() async {
    final port = ReceivePort();
    final isolate = await Isolate.spawn(_main, port.sendPort);
    final replies = StreamIterator<Object?>(port);
    await replies.moveNext();
    return _TagReader._(isolate, replies.current! as SendPort, replies);
  }

  Future<List<ScannedTrack>> read(List<(String, double)> batch) async {
    _inbox.send(batch);
    if (!await _replies.moveNext()) {
      throw StateError('The tag reader stopped');
    }
    final r = _replies.current;
    if (r is List) return r.cast<ScannedTrack>();
    throw StateError('Reading tags failed: $r');
  }

  void close() {
    _inbox.send(null);
    unawaited(_replies.cancel());
    _isolate.kill(priority: Isolate.beforeNextEvent);
  }

  static void _main(SendPort out) {
    final inbox = ReceivePort();
    out.send(inbox.sendPort);
    inbox.listen((m) {
      if (m == null) {
        inbox.close();
        return;
      }
      try {
        out.send(readTagsBatch(m as List<(String, double)>));
      } catch (e) {
        out.send('$e');
      }
    });
  }
}
