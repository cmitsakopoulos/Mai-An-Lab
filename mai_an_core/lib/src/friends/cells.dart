import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../catalogue.dart';
import '../sync.dart' show SyncEngine;

/// One household-only cell in the catalogue's sync log: an entity and key
/// with `field = ''`, newest change wins (the pattern of 5.2 logins and
/// download history). A removed cell holds `''`.
///
/// Friend data lives in these cells (Friends plan, section 6): every device
/// of the household knows the same friends, and none of it is ever sent
/// over the friend link.
class FriendCells {
  FriendCells(this.catalogue) {
    if (catalogue.sync == null) {
      throw StateError('Attach catalogue sync before reading friends');
    }
  }

  final Catalogue catalogue;
  Database get db => catalogue.db;
  SyncEngine get _engine => catalogue.sync! as SyncEngine;
  String get deviceUid => _engine.deviceUid;

  static Object? _decode(Object? raw) {
    if (raw is! String) return null;
    try {
      var v = jsonDecode(raw);
      if (v is String && v.isNotEmpty) v = jsonDecode(v);
      return v;
    } catch (_) {
      return null;
    }
  }

  /// The cell's value (a JSON map), or null when missing or removed.
  Map<String, Object?>? read(String entity, String key) {
    final r = db.select(
      'SELECT value FROM sync_log '
      "WHERE entity = ? AND key = ? AND field = ''",
      [entity, key],
    ).firstOrNull;
    final v = _decode(r?['value']);
    return v is Map ? v.cast<String, Object?>() : null;
  }

  /// The clock of the cell's last change, removed or not.
  String? clockOf(String entity, String key) =>
      db.select(
            'SELECT clock FROM sync_log '
            "WHERE entity = ? AND key = ? AND field = ''",
            [entity, key],
          ).firstOrNull?['clock']
          as String?;

  /// Every live cell of [entity], by key, optionally keys starting [prefix].
  Map<String, Map<String, Object?>> all(String entity, {String? prefix}) {
    final out = <String, Map<String, Object?>>{};
    for (final r in db.select(
      'SELECT key, value FROM sync_log '
      "WHERE entity = ? AND field = '' "
      "AND (? IS NULL OR substr(key, 1, length(?)) = ?) ORDER BY key",
      [entity, prefix, prefix, prefix],
    )) {
      final v = _decode(r['value']);
      if (v is Map) out[r['key'] as String] = v.cast<String, Object?>();
    }
    return out;
  }

  /// Writes [value] (null removes). A value equal to the one held changes
  /// nothing, so devices don't ping-pong. Returns whether it wrote.
  bool write(String entity, String key, Map<String, Object?>? value) {
    final held = read(entity, key);
    if (value == null) {
      if (held == null) return false;
    } else if (held != null && canonicalJson(held) == canonicalJson(value)) {
      return false;
    }
    final text = value == null ? '' : jsonEncode(value);
    db.execute('SAVEPOINT friend_cell');
    try {
      final clock = _engine.clock();
      db.execute("UPDATE sync_state SET v = v + 1 WHERE k = 'seq'");
      db.execute(
        "DELETE FROM sync_log WHERE entity = ? AND key = ? AND field = ''",
        [entity, key],
      );
      db.execute(
        'INSERT INTO sync_log (origin,seq,entity,key,field,value,clock) '
        "SELECT ?,v,?,?,'',?,? FROM sync_state WHERE k = 'seq'",
        [deviceUid, entity, key, jsonEncode(text), clock],
      );
      db.execute('RELEASE friend_cell');
    } catch (_) {
      db.execute('ROLLBACK TO friend_cell');
      db.execute('RELEASE friend_cell');
      rethrow;
    }
    return true;
  }
}

/// JSON with map keys sorted at every level: the bytes a signature covers.
String canonicalJson(Object? v) => jsonEncode(_sortDeep(v));

Object? _sortDeep(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return {for (final k in keys) k: _sortDeep(v[k])};
  }
  if (v is List) return [for (final x in v) _sortDeep(x)];
  return v;
}
