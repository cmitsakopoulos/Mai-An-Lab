import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart';

/// 5.0 D.1: the SHA-256 of every file in this computer's own folders and
/// drives, worked out a few at a time in the background and synced, so
/// every device knows which exact bytes each one holds (what lets a file
/// be fetched from another and checked, and the last-copy rule).
///
/// A file whose size or time changes loses its hash in the catalogue
/// (`Catalogue._updateFacts`) and is hashed again here.
class FileHasher {
  FileHasher(this._cat, {this.batch = 50, this.paused, this.skip});

  final Catalogue _cat;
  final int batch;

  /// While true (a scan is running), no batch starts.
  final bool Function()? paused;

  /// Files left alone (damaged ones: a hash would vouch for them).
  final Set<int> Function()? skip;

  bool _running = false;

  /// Where the next batch starts: a file that can't be read now (a drive
  /// away) is passed over until the round comes back to it.
  int _after = 0;

  /// Files hashed this session; the latest batch's count.
  int hashed = 0;

  /// Starts a batch unless one is running; returns whether there was work.
  Future<bool> tick() async {
    if (_running || (paused?.call() ?? false)) return false;
    _running = true;
    try {
      final roots = {
        for (final r in _cat.db.select(
          "SELECT id, root FROM locations WHERE kind != 'phone' "
          'AND root IS NOT NULL',
        ))
          r['id'] as int: r['root'] as String,
      };
      var todo = _cat.filesToHash(roots.keys, limit: batch, after: _after);
      if (todo.isEmpty && _after > 0) {
        _after = 0;
        todo = _cat.filesToHash(roots.keys, limit: batch);
      }
      if (todo.isEmpty) return false;
      _after = todo.last.fileId;
      final not = skip?.call() ?? const <int>{};
      final jobs = <(int, String)>[
        for (final f in todo)
          if (!not.contains(f.fileId))
            if (safePathAt(roots[f.locationId]!, f.path) case final path?)
              (f.fileId, path),
      ];
      final out = await Isolate.run(() => _hashAll(jobs));
      for (final (id, sha) in out) {
        _cat.setFileHash(id, sha);
      }
      hashed += out.length;
      return out.isNotEmpty;
    } finally {
      _running = false;
    }
  }
}

/// Hashes each `(fileId, path)`; a file that isn't there or can't be read
/// is left out (it is tried again later).
Future<List<(int, String)>> _hashAll(List<(int, String)> jobs) async {
  final out = <(int, String)>[];
  for (final (id, path) in jobs) {
    final sha = await hashFile(File(path));
    if (sha != null) out.add((id, sha));
  }
  return out;
}

/// The SHA-256 of [f] as lower-case hex, or null when it can't be read.
Future<String?> hashFile(File f) async {
  try {
    return (await sha256.bind(f.openRead()).first).toString();
  } on FileSystemException {
    return null;
  }
}
