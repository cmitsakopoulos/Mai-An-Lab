import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'home.dart';
import 'store.dart';

/// `_transfer_id`: stable across runs, so re-sending a track replaces its
/// pending entry instead of duplicating it.
String transferId(String path, String quality) => sha1
    .convert(utf8.encode('$path\u0000$quality'))
    .toString()
    .substring(0, 16);

/// The path's hash used to name its transcode (transcoder.py).
String pathDigest(String path) =>
    sha1.convert(utf8.encode(path)).toString().substring(0, 12);

/// Tracks queued for the phone to pick up. Persisted, so quitting the Mac
/// program doesn't drop what the phone hasn't fetched yet.
class TransferQueue {
  TransferQueue(MaiAnHome home) : _home = home;
  final MaiAnHome _home;
  Store get _store => _home.store;
  List<Map<String, Object?>> items = [];

  void load() {
    _store.importLegacy(
      _home.transfersFile,
      (text) => _store.saveList('transfers', [
        for (final t in jsonDecode(text) as List)
          if (t is Map<String, Object?>) t,
      ]),
    );
    // Files moved or deleted since are dropped, not offered and 404'd.
    items = [
      for (final t in _store.list('transfers'))
        if (File((t['path'] as String?) ?? '').existsSync()) t,
    ];
  }

  void save() => _store.saveList('transfers', items);

  bool hasPath(String path) => items.any((t) => t['path'] == path);

  void addAll(List<Map<String, Object?>> fresh) {
    final ids = {for (final f in fresh) f['id']};
    items = [
      for (final t in items)
        if (!ids.contains(t['id'])) t,
      ...fresh,
    ];
    save();
  }

  void ack(Iterable<String> ids) {
    final s = ids.toSet();
    items = [
      for (final t in items)
        if (!s.contains('${t['id']}')) t,
    ];
    save();
  }

  void clear() {
    items = [];
    save();
  }
}

/// A weak-enough validator for a file the phone may fetch in pieces: its
/// size and modification time. A transcode redone or a file replaced
/// between two pieces changes it, so the phone starts over instead of
/// stitching two files together.
String fileTag(File f) =>
    '"${f.lengthSync()}-${f.lastModifiedSync().millisecondsSinceEpoch}"';

/// What to send for a GET of [total] bytes tagged [etag], given the
/// request's `Range` and `If-Range` headers.
///
/// - null: the whole file, with 200. That's the answer to no Range, to an
///   If-Range that no longer matches (the file changed), and to ranges this
///   server doesn't do (several parts, nonsense).
/// - `(first, last)`: those bytes, inclusive, with 206.
/// - `(first, -1)`: nothing in the file starts there, 416.
(int, int)? byteRange(String? range, String? ifRange, String etag, int total) {
  if (range == null) return null;
  if (ifRange != null && ifRange.trim() != etag) return null;
  final m = RegExp(r'^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$').firstMatch(range);
  if (m == null) return null;
  final a = m[1]!, b = m[2]!;
  if (a.isEmpty && b.isEmpty) return null;
  if (a.isEmpty) {
    // bytes=-N: the last N bytes.
    final n = int.tryParse(b);
    if (n == null) return null;
    if (n == 0 || total == 0) return (0, -1);
    return (n >= total ? 0 : total - n, total - 1);
  }
  final first = int.tryParse(a);
  if (first == null) return null;
  if (first >= total) return (first, -1);
  final last = b.isEmpty ? total - 1 : int.tryParse(b);
  if (last == null || last < first) return null;
  return (first, last >= total ? total - 1 : last);
}
