import 'dart:io';
import 'dart:math';

/// Whether a file still fits on a disk with some room left over: a server
/// that keeps every song stops before its disk is full, since a full one
/// stops the library itself.
class DiskRoom {
  DiskRoom(this._space, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final Future<({int free, int total})?> Function(String path) _space;
  final DateTime Function() _now;

  static const _gb = 1000 * 1000 * 1000;

  /// What stays free on a disk of [total] bytes: 1 GB, or a tenth of a
  /// small one.
  static int reserve(int total) => min(_gb, total ~/ 10);

  final _known = <String, ({DateTime at, int free, int total})>{};

  /// Null when [bytes] fit on the disk of [path], keeping the [reserve];
  /// else the bytes free there. A disk that can't be read stops nothing.
  /// What fits is counted as taken for a few seconds; the disk is always
  /// asked before the answer is no (what was counted may never have come).
  Future<int?> lacks(String path, int bytes) async {
    final dir = there(path);
    final d = _known[dir];
    if (d != null &&
        _now().difference(d.at) <= const Duration(seconds: 5) &&
        d.free - bytes >= reserve(d.total)) {
      _known[dir] = (at: d.at, free: d.free - bytes, total: d.total);
      return null;
    }
    final s = await _space(dir);
    if (s == null) return null;
    final fits = s.free - bytes >= reserve(s.total);
    _known[dir] = (
      at: _now(),
      free: fits ? s.free - bytes : s.free,
      total: s.total,
    );
    return fits ? null : s.free;
  }

  /// What can still be put on the disk of [path], keeping the [reserve].
  Future<int?> free(String path) async {
    final s = await _space(there(path));
    return s == null ? null : max(0, s.free - reserve(s.total));
  }

  /// [path], or the nearest folder above it that is there.
  static String there(String path) {
    var d = Directory(path);
    while (!d.existsSync() && d.parent.path != d.path) {
      d = d.parent;
    }
    return d.path;
  }

  /// [bytes] as people read them: `0.8 GB`, `640 MB`.
  static String say(int bytes) => bytes >= _gb
      ? '${(bytes / _gb).toStringAsFixed(1)} GB'
      : '${bytes ~/ 1000000} MB';
}
