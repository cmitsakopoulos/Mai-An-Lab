import 'dart:io';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

/// Whether the library's database is sound: SQLite's own check, on a
/// connection of its own in another isolate, so nothing waits for it. Once a
/// day while somebody looks, or when asked.
class DbCheck {
  DbCheck(this._path, this._get, this._set, {this.onChange, this.log});

  final String Function() _path;
  final Object? Function(String) _get;
  final void Function(String, Object?) _set;
  final void Function()? onChange;
  final void Function(String)? log;

  static const _key = 'db_check', every = Duration(days: 1);

  Future<void>? _run;
  bool get running => _run != null;

  Map<String, Object?>? get last =>
      (_get(_key) as Map?)?.cast<String, Object?>();

  void checkIfDue() {
    final at = last?['at'];
    if (at is int &&
        DateTime.now().millisecondsSinceEpoch - at < every.inMilliseconds) {
      return;
    }
    check();
  }

  /// Checks now; a second call joins the one under way.
  Future<void> check() => _run ??= _check().whenComplete(() {
    _run = null;
    onChange?.call();
  });

  Future<void> _check() async {
    final path = _path();
    String said;
    try {
      said = await Isolate.run(() => _ask(path));
    } catch (e) {
      // Not being able to look says nothing about the database.
      log?.call('The library database could not be checked: $e');
      return;
    }
    if (said != 'ok') log?.call('The library database is damaged: $said');
    _set(_key, {
      'at': DateTime.now().millisecondsSinceEpoch,
      'ok': said == 'ok',
      if (said != 'ok') 'said': said,
    });
  }

  static String _ask(String path) {
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      db.execute('PRAGMA busy_timeout = 5000');
      final said = '${db.select('PRAGMA quick_check(1)').first.values.first}';
      if (said != 'ok') return said;
      final lost = db.select('PRAGMA foreign_key_check').length;
      return lost == 0 ? 'ok' : '$lost rows point at nothing';
    } finally {
      db.close();
    }
  }

  int? get bytes {
    try {
      return File(_path()).lengthSync();
    } on FileSystemException {
      return null;
    }
  }

  Map<String, Object?> toPage() => {
    'last': last,
    'checking': running,
    'bytes': bytes,
  };
}
