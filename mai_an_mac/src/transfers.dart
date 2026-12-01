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
