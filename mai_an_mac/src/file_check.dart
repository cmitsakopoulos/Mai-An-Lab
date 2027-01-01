import 'dart:async';

import 'package:mai_an_core/catalogue.dart';

/// How a damaged file can be put right now.
enum Mend {
  /// The right bytes are back in place.
  done,

  /// The song is coming again; this file goes once it is in.
  coming,

  /// A device has a good copy, but it can't be reached now.
  later,

  /// No other device has a good copy.
  none,
}

/// A server's files, read again a few each night, so that a disk that goes
/// bad is noticed while another device still has the song. Each file is
/// read about once a month. One whose bytes changed while its size and time
/// did not is damaged: [mend] puts it right from another device.
///
/// While it is damaged its hash is taken back, so no device counts it as a
/// good copy (what lets a phone free its own).
class FileCheck {
  FileCheck(
    this._cat, {
    required this.get,
    required this.set,
    required this.on,
    required this.mend,
    this.paused,
    this.away,
    this.scan,
    this.onChange,
    this.onNews,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Catalogue _cat;

  /// The settings, where the round is kept across restarts.
  final Object? Function(String key) get;
  final void Function(String key, Object? value) set;

  /// Whether this computer checks its files (a server does).
  final bool Function() on;
  final bool Function()? paused;

  /// Whether location `id`'s drive is away: its files are left for later.
  final bool Function(int id)? away;

  /// Scans the folders before a night's check, so a file that is gone is
  /// noticed too.
  final Future<void> Function()? scan;

  /// Puts file [fileId] of song [uid], whose bytes were [sha], right.
  final Future<Mend> Function(int fileId, String uid, String path, String sha)
  mend;
  final void Function()? onChange;

  /// Files found damaged and not put right ([bad]), or put right.
  final void Function(int files, {required bool bad})? onNews;
  final DateTime Function() _now;

  static const _key = 'file_check';
  static const _days = 30, _least = 50, _chunk = 10;

  bool _running = false;
  DateTime? _mendAt;

  Map<String, Object?> get _state => {
    ...?(get(_key) as Map?)?.cast<String, Object?>(),
  };

  /// The damaged files not right yet, by file id: `{uid, sha, state}`.
  static Map<String, Map<String, Object?>> _bad(Map<String, Object?> s) => {
    for (final e in ((s['bad'] as Map?) ?? const {}).entries)
      '${e.key}': (e.value as Map).cast<String, Object?>(),
  };

  /// The files the hasher leaves alone: their bytes are not the song's.
  Set<int> get damaged => {for (final k in _bad(_state).keys) int.parse(k)};

  /// Whether tonight's files are due: at night, or by day on a computer
  /// that is off at night.
  bool _due(int last) {
    final now = _now();
    final since = now.difference(DateTime.fromMillisecondsSinceEpoch(last));
    if (since.isNegative) return true;
    return (now.hour >= 2 && now.hour < 6 && since.inHours >= 12) ||
        since.inHours >= 36;
  }

  bool get _mendDue =>
      _mendAt == null ||
      _now().difference(_mendAt!) >= const Duration(minutes: 1);

  /// The bytes file [id] had before it was found damaged, or null: it isn't.
  String? shaOf(int id) => _bad(_state)['$id']?['sha'] as String?;

  /// A person's own check (5.3) found file [id] of song [uid], whose bytes
  /// were [sha], damaged: from now on no device counts it as a good copy.
  void report(int id, String uid, String sha) {
    final s = _state, bad = _bad(s);
    if (bad.containsKey('$id')) return;
    bad['$id'] = {'uid': uid, 'sha': sha};
    _cat.setFileHash(id, null);
    set(_key, {...s, 'bad': bad});
  }

  /// That check read file [id] and its bytes are right again.
  void clear(int id) {
    final s = _state, bad = _bad(s);
    final had = bad.remove('$id');
    if (had == null) return;
    _cat.setFileHash(id, had['sha'] as String?);
    set(_key, {...s, 'bad': bad});
  }

  /// Puts the damaged files [ids] right now, for somebody who asked: how
  /// each can be.
  Future<Map<int, Mend>> mendNow(Set<int> ids) async {
    while (_running) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    _running = true;
    try {
      return await _mend(only: ids);
    } finally {
      _running = false;
    }
  }

  /// Called every few seconds. Reads a few files, or puts damaged ones
  /// right, when there is something to do.
  Future<void> tick() async {
    if (_running || (paused?.call() ?? false)) return;
    final s = _state;
    if (!on()) {
      // What a person's own check found, and is coming again.
      if (_bad(s).values.any((b) => b['state'] == Mend.coming.name) &&
          _mendDue) {
        await mendNow({
          for (final e in _bad(s).entries)
            if (e.value['state'] == Mend.coming.name) int.parse(e.key),
        });
        _mendAt = _now();
      }
      return;
    }
    _running = true;
    try {
      final ms = _now().millisecondsSinceEpoch;
      final last = s['at'] as int?;
      if (last == null) {
        // New here: its files were only just read.
        set(_key, {...s, 'at': ms});
      } else if ((s['left'] as int? ?? 0) > 0) {
        await _some(s);
      } else if (_due(last)) {
        await scan?.call();
        final n =
            _cat.db.select('SELECT COUNT(*) AS n FROM files f $_own').first['n']
                as int;
        final each = (n / _days).ceil();
        set(_key, {
          ..._state,
          'at': ms,
          'left': each < _least ? _least : each,
          'seen': 0,
        });
      } else if (_bad(s).isNotEmpty && _mendDue) {
        await _mend();
        _mendAt = _now();
      }
    } finally {
      _running = false;
    }
  }

  static const _own =
      'JOIN locations l ON l.id = f.location_id '
      "WHERE l.kind != 'phone' AND l.root IS NOT NULL "
      'AND f.sha256 IS NOT NULL AND f.mtime IS NOT NULL';

  Future<void> _some(Map<String, Object?> s) async {
    final left = s['left'] as int, after = s['after'] as int? ?? 0;
    final rows = _cat.db.select(
      'SELECT f.id, f.path, f.size, f.mtime, f.sha256, f.location_id, '
      'l.root, s.uid FROM files f JOIN songs s ON s.id = f.song_id $_own '
      'AND f.id > ? ORDER BY f.id LIMIT ?',
      [after, left < _chunk ? left : _chunk],
    );
    if (rows.isEmpty) {
      // Every file was read: the next night starts over.
      set(_key, {...s, 'after': 0, 'left': 0});
      onChange?.call();
      return;
    }
    final gone = {
      for (final id in {for (final r in rows) r['location_id'] as int})
        if (away?.call(id) ?? false) id,
    };
    final jobs = <_Job>[
      for (final r in rows)
        if (!gone.contains(r['location_id']))
          if (safePathAt(r['root'] as String, r['path'] as String)
              case final path?)
            (
              id: r['id'] as int,
              path: path,
              size: r['size'] as int?,
              mtime: (r['mtime'] as num).toDouble(),
              sha: r['sha256'] as String,
            ),
    ];
    final found = jobs.isEmpty
        ? const <int>[]
        : [
            for (final j in jobs)
              if ((await readAgain(
                    j.path,
                    size: j.size,
                    mtime: j.mtime,
                    sha: j.sha,
                  )).how ==
                  FileRead.damaged)
                j.id,
          ];
    final now = _state, bad = _bad(now);
    var fresh = 0;
    for (final r in rows) {
      final id = r['id'] as int;
      // Asked again: the file may have been written meanwhile.
      if (!found.contains(id) ||
          _cat.db.select(
            'SELECT 1 FROM files WHERE id = ? AND sha256 = ? AND mtime = ?',
            [id, r['sha256'], r['mtime']],
          ).isEmpty) {
        continue;
      }
      bad['$id'] = {'uid': r['uid'], 'sha': r['sha256']};
      _cat.setFileHash(id, null);
      fresh++;
    }
    final n = left - rows.length;
    set(_key, {
      ...now,
      'after': rows.last['id'],
      'left': n,
      'seen': (now['seen'] as int? ?? 0) + jobs.length,
      'bad': bad,
    });
    if (fresh > 0) _mendAt = null;
    if (fresh > 0 || n <= 0) onChange?.call();
  }

  /// How each damaged file, or each of [only], was put right.
  Future<Map<int, Mend>> _mend({Set<int>? only}) async {
    var good = 0, lost = 0;
    final ways = <int, Mend>{};
    for (final MapEntry(key: k, value: b) in _bad(_state).entries) {
      final id = int.parse(k), sha = '${b['sha']}';
      if (only != null && !only.contains(id)) continue;
      final r = _cat.db.select(
        'SELECT f.path, f.sha256, f.location_id, l.root FROM files f '
        'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
        [id],
      );
      final path = r.isEmpty || r.first['root'] == null
          ? null
          : safePathAt('${r.first['root']}', '${r.first['path']}');
      if (r.isNotEmpty &&
          (away?.call(r.first['location_id'] as int) ?? false)) {
        ways[id] = Mend.later;
        continue;
      }
      Mend how;
      if (path == null || r.first['sha256'] != null) {
        // Gone, for a new copy or by hand, or its bytes are known again.
        how = Mend.done;
      } else {
        try {
          how = await mend(id, '${b['uid']}', path, sha);
        } catch (_) {
          how = Mend.later;
        }
      }
      ways[id] = how;
      final now = _state, bad = _bad(now);
      if (how == Mend.done) {
        bad.remove(k);
        // Deleted by hand is not put right.
        if (r.isNotEmpty || b['state'] == Mend.coming.name) good++;
      } else {
        if (how == Mend.none && b['state'] != how.name) lost++;
        bad[k] = {...b, 'state': how.name};
      }
      set(_key, {...now, 'bad': bad});
    }
    // Somebody who asked sees it where they asked.
    if (only == null) {
      if (good > 0) onNews?.call(good, bad: false);
      if (lost > 0) onNews?.call(lost, bad: true);
    }
    if (good + lost > 0) onChange?.call();
    return ways;
  }

  /// `{at, seen, damaged, lost}`: when files were last read again and how
  /// many, those damaged, and those of them no other device can replace.
  Map<String, Object?>? toPage() {
    if (!on()) return null;
    final s = _state, bad = _bad(s);
    return {
      if (s['seen'] != null) 'at': s['at'],
      'seen': s['seen'] ?? 0,
      'damaged': bad.length,
      'lost': bad.values.where((b) => b['state'] == Mend.none.name).length,
    };
  }
}

typedef _Job = ({int id, String path, int? size, double mtime, String sha});
