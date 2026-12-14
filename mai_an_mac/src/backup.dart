import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:mai_an_core/catalogue.dart'
    show renameDirRetrying, renameFileRetrying, renewSyncDevice;
import 'package:sqlite3/sqlite3.dart';

import 'home.dart';

/// Backup in one step (4.1, step 3.2): this Mac's library brain in one
/// folder per backup, on demand or on a schedule, to a folder or drive the
/// listener picks, and restorable from the page.
///
/// A backup is `MaiAn-backup-<time>/` holding `catalogue.db` (songs, files,
/// history, plays, suggestions), `companion.db` (settings and pairing, the
/// phone's mirror, transfer and health history, the analysis cache), the
/// newest state bundle the phone uploaded (`phone_state.zip`, its own
/// library) when there is one, and `manifest.json`. Copies of the music are
/// not in it: they're rebuilt from where they live.
///
/// The databases are copied with `VACUUM INTO` on their own connections in
/// another isolate, so the page keeps answering. A restore is staged and
/// applied at the next start ([applyPendingRestore]), before anything
/// opens them; what it replaces is kept in `state_backups/`.
class Backups {
  Backups(
    this.home,
    this._get,
    this._set, {
    this.log,
    this.onChange,
    this.onAutoFailed,
  });

  /// A scheduled backup failed (one by hand says so on the page).
  final void Function(String error)? onAutoFailed;

  final MaiAnHome home;
  final Object? Function(String) _get;
  final void Function(String, Object?) _set;
  final void Function(String)? log;
  final void Function()? onChange;

  static const prefix = 'MaiAn-backup-';
  static const schedules = {'off': 0, 'daily': 1, 'weekly': 7};
  static const keepDefault = 10;

  /// Goes up with every change, so the page fetches again.
  int rev = 0;
  bool running = false;
  DateTime _checked = DateTime.fromMillisecondsSinceEpoch(0);

  String? get dir => _get('backup_dir') as String?;
  String get every {
    final v = _get('backup_every');
    return v is String && schedules.containsKey(v) ? v : 'off';
  }

  int get keep => (_get('backup_keep') as int?) ?? keepDefault;
  Map<String, Object?>? get last =>
      (_get('backup_last') as Map?)?.cast<String, Object?>();

  void configure({String? dir, String? every, int? keep}) {
    if (dir != null) _set('backup_dir', dir);
    if (every != null) {
      if (!schedules.containsKey(every)) {
        throw ArgumentError.value(every, 'every', 'off, daily or weekly');
      }
      _set('backup_every', every);
    }
    if (keep != null) _set('backup_keep', keep.clamp(1, 100));
    _changed();
  }

  void _changed() {
    rev++;
    onChange?.call();
  }

  /// Backs up now into [dir]. Returns the backup's entry.
  Future<Map<String, Object?>> now({String reason = 'by hand'}) async {
    final to = dir;
    if (to == null) throw StateError('Choose where backups go first.');
    if (!Directory(to).existsSync()) {
      throw StateError('$to isn\'t there (a drive not plugged in?).');
    }
    if (running) throw StateError('A backup is already running.');
    running = true;
    _changed();
    final t = DateTime.now();
    // Two in the same second (a quick second click) get their own names.
    var out = Directory('$to/$prefix${_stamp(t)}');
    for (var n = 2; out.existsSync(); n++) {
      out = Directory('$to/$prefix${_stamp(t)}-$n');
    }
    final part = Directory('${out.path}.part');
    try {
      if (part.existsSync()) part.deleteSync(recursive: true);
      part.createSync(recursive: true);
      final root = home.root.path;
      final counts = await Isolate.run(() => _copyDatabases(root, part.path));
      final bundle = _newestPhoneBundle();
      if (bundle != null) bundle.copySync('${part.path}/phone_state.zip');
      File('${part.path}/manifest.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'app': 'mai-an',
          'kind': 'mac-library-backup',
          'format': 1,
          'at': t.toIso8601String(),
          'reason': reason,
          'from': home.root.path,
          'counts': counts,
          if (bundle != null)
            'phone_state': {
              'name': bundle.uri.pathSegments.last,
              'at': bundle.lastModifiedSync().toIso8601String(),
            },
        }),
      );
      // Complete or not at all: only a finished backup gets its name.
      renameDirRetrying(part, out.path);
      _prune(to);
      final entry = _describe(out)!;
      _set('backup_last', {
        'at': t.millisecondsSinceEpoch,
        'ok': true,
        'path': out.path,
        'size': entry['size'],
      });
      log?.call('Backed up the library to ${out.path}');
      return entry;
    } catch (e) {
      try {
        if (part.existsSync()) part.deleteSync(recursive: true);
      } catch (_) {}
      _set('backup_last', {
        'at': t.millisecondsSinceEpoch,
        'ok': false,
        'error': '$e',
      });
      log?.call('Backup failed: $e');
      rethrow;
    } finally {
      running = false;
      _changed();
    }
  }

  static String _stamp(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)}_'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  /// In an isolate: consistent copies of both databases, and what's in them.
  static Map<String, Object?> _copyDatabases(String root, String to) {
    final counts = <String, Object?>{};
    for (final name in const ['catalogue.db', 'companion.db']) {
      final src = File('$root/$name');
      if (!src.existsSync()) continue;
      final db = sqlite3.open(src.path, mode: OpenMode.readOnly);
      try {
        db.execute('PRAGMA busy_timeout = 10000');
        db.execute('VACUUM INTO ?', ['$to/$name']);
        if (name == 'catalogue.db') {
          for (final t in const ['songs', 'files', 'plays', 'song_revisions']) {
            try {
              counts[t] = db.select('SELECT COUNT(*) AS n FROM $t').first['n'];
            } catch (_) {}
          }
        }
      } finally {
        db.close();
      }
    }
    return counts;
  }

  File? _newestPhoneBundle() {
    if (!home.backups.existsSync()) return null;
    final zips =
        home.backups
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('_portable.zip'))
            .toList()
          ..sort(
            (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
          );
    return zips.firstOrNull;
  }

  void _prune(String to) {
    final all = _folders(to);
    for (final d in all.skip(keep)) {
      try {
        d.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// Finished backups in [to], newest first.
  static List<Directory> _folders(String to) {
    final d = Directory(to);
    if (!d.existsSync()) return const [];
    return d.listSync().whereType<Directory>().where((x) {
      final n = x.uri.pathSegments.where((s) => s.isNotEmpty).last;
      return n.startsWith(prefix) &&
          !n.endsWith('.part') &&
          File('${x.path}/manifest.json').existsSync();
    }).toList()..sort((a, b) => b.path.compareTo(a.path));
  }

  /// A backup folder's entry: `{path, name, at (ms), size, counts,
  /// phone_state?}`, or null when it isn't one.
  static Map<String, Object?>? _describe(Directory d) {
    try {
      final m =
          jsonDecode(File('${d.path}/manifest.json').readAsStringSync())
              as Map<String, Object?>;
      if (m['kind'] != 'mac-library-backup') return null;
      var size = 0;
      for (final f in d.listSync().whereType<File>()) {
        size += f.lengthSync();
      }
      return {
        'path': d.path,
        'name': d.uri.pathSegments.where((s) => s.isNotEmpty).last,
        'at': DateTime.parse(m['at'] as String).millisecondsSinceEpoch,
        'size': size,
        'counts': m['counts'],
        if (m['reason'] is String) 'reason': m['reason'],
        if (m['phone_state'] != null) 'phone_state': m['phone_state'],
        'has': [
          for (final n in const ['catalogue.db', 'companion.db'])
            if (File('${d.path}/$n').existsSync()) n,
        ],
      };
    } catch (_) {
      return null;
    }
  }

  /// The backups in the chosen folder, newest first.
  List<Map<String, Object?>> list() {
    final to = dir;
    if (to == null) return const [];
    return [
      for (final d in _folders(to))
        if (_describe(d) case final e?) e,
    ];
  }

  /// Every hour or so: backs up when one is due and the folder is there
  /// (a drive that's away is tried again later, quietly).
  Future<void> tick({DateTime? clock}) async {
    final t = clock ?? DateTime.now();
    if (t.difference(_checked) < const Duration(minutes: 10)) return;
    _checked = t;
    final days = schedules[every]!;
    final to = dir;
    if (days == 0 || to == null || running) return;
    if (!Directory(to).existsSync()) return;
    final l = last;
    final lastOk = l != null && l['ok'] == true ? l['at'] as int : 0;
    final failedLately =
        l != null &&
        l['ok'] != true &&
        t.millisecondsSinceEpoch - (l['at'] as int) <
            const Duration(hours: 6).inMilliseconds;
    if (failedLately) return;
    if (t.millisecondsSinceEpoch - lastOk <
        Duration(days: days).inMilliseconds) {
      return;
    }
    try {
      await now(reason: every);
    } catch (e) {
      // Recorded in backup_last; shown on the page, and said.
      onAutoFailed?.call('$e');
    }
  }

  // ── Restore ──

  Directory get _pending => Directory('${home.root.path}/restore_pending');

  /// The backup waiting to be put back at the next start, or null.
  Map<String, Object?>? get pending {
    final f = File('${_pending.path}/manifest.json');
    if (!f.existsSync()) return null;
    final e = _describe(_pending);
    return e == null ? null : {...e, 'path': _readFrom()};
  }

  String? _readFrom() {
    try {
      return File('${_pending.path}/from.txt').readAsStringSync();
    } catch (_) {
      return null;
    }
  }

  /// Checks backup [path] and stages it, to be put back at the next start.
  void stageRestore(String path) {
    final d = Directory(path);
    final e = _describe(d);
    if (e == null) throw ArgumentError.value(path, 'path', 'not a backup');
    final has = (e['has']! as List).cast<String>();
    if (!has.contains('catalogue.db')) {
      throw ArgumentError.value(path, 'path', 'has no catalogue.db');
    }
    for (final n in has) {
      final db = sqlite3.open('${d.path}/$n', mode: OpenMode.readOnly);
      try {
        final ok = db.select('PRAGMA quick_check').first.values.first;
        if (ok != 'ok') {
          throw ArgumentError.value(path, 'path', '$n is damaged ($ok)');
        }
        if (n == 'catalogue.db') db.select('SELECT 1 FROM songs LIMIT 1');
      } finally {
        db.close();
      }
    }
    cancelRestore();
    _pending.createSync(recursive: true);
    for (final n in [...has, 'manifest.json']) {
      File('${d.path}/$n').copySync('${_pending.path}/$n');
    }
    File('${_pending.path}/from.txt').writeAsStringSync(path);
    log?.call('Restore of $path waits for the next start');
    _changed();
  }

  void cancelRestore() {
    if (_pending.existsSync()) _pending.deleteSync(recursive: true);
    _changed();
  }

  Map<String, Object?> status() => {
    'dir': dir,
    'dirThere': dir != null && Directory(dir!).existsSync(),
    'every': every,
    'keep': keep,
    'last': last,
    'running': running,
    'pending': pending,
    'backups': list(),
  };
}

/// At start, before any database opens: puts back a staged restore. The
/// databases it replaces go to `state_backups/before_restore_<time>/`.
/// Returns what happened, for the log, or null when nothing was staged.
String? applyPendingRestore(MaiAnHome home) {
  final staged = Directory('${home.root.path}/restore_pending');
  if (!File('${staged.path}/manifest.json').existsSync()) return null;
  final t = DateTime.now();
  final keep = Directory(
    '${home.backups.path}/before_restore_${Backups._stamp(t)}',
  )..createSync(recursive: true);
  final put = <String>[];
  for (final n in const ['catalogue.db', 'companion.db']) {
    final src = File('${staged.path}/$n');
    if (!src.existsSync()) continue;
    for (final suffix in const ['', '-wal', '-shm']) {
      final cur = File('${home.root.path}/$n$suffix');
      if (cur.existsSync()) renameFileRetrying(cur, '${keep.path}/$n$suffix');
    }
    renameFileRetrying(src, '${home.root.path}/$n');
    if (n == 'catalogue.db') _newSyncDevice('${home.root.path}/$n');
    put.add(n);
  }
  String from = '';
  try {
    from = File('${staged.path}/from.txt').readAsStringSync();
  } catch (_) {}
  staged.deleteSync(recursive: true);
  return 'Restored ${put.join(' and ')} from ${from.isEmpty ? 'a backup' : from}; '
      'the previous ones are in ${keep.path}';
}

/// A catalogue put back from a copy syncs as a new device: the phones saw
/// numbers from this Mac that the copy never made (see `renewSyncDevice`).
void _newSyncDevice(String path) {
  final db = sqlite3.open(path);
  try {
    renewSyncDevice(db);
  } finally {
    db.close();
  }
}
