// Web demo replacement for core/db_worker.dart: the same API, with the
// connection on the main thread (browsers have no isolates for this).
import 'dart:async';

import 'package:maian_web_shims/sqlite3.dart';

typedef DbJob<T> = T Function(Database db);

class DbWorkerException implements Exception {
  DbWorkerException(this.message, [this.remoteStack]);
  final String message;
  final String? remoteStack;
  @override
  String toString() => 'DbWorkerException: $message';
}

class DbWorker {
  DbWorker._(this._db, String? watch) {
    if (watch != null) {
      final prefixes = watch.split(',');
      _db.updates.listen((u) {
        if (prefixes.any(u.tableName.startsWith)) _dirty = true;
      });
    }
  }

  final Database _db;
  final _changed = StreamController<void>.broadcast(sync: false);
  bool _closed = false, _dirty = false;
  Stream<void> get changed => _changed.stream;

  static Future<DbWorker> open(String path, {bool readOnly = true, String? watch}) async {
    try {
      return DbWorker._(sqlite3.open(path), watch);
    } catch (e) {
      throw DbWorkerException('Could not open $path: $e');
    }
  }

  Future<T> run<T>(DbJob<T> job) async {
    if (_closed) throw DbWorkerException('worker is closed');
    await Future<void>.delayed(Duration.zero);
    try {
      return job(_db);
    } on SqliteException catch (e, st) {
      throw DbWorkerException(e.message, '$st');
    } finally {
      if (_dirty) {
        _dirty = false;
        _changed.add(null);
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _db.close();
    await _changed.close();
  }
}
