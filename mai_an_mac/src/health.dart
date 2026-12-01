import 'dart:convert';
import 'dart:io';

import 'home.dart';
import 'store.dart';

/// The phone's health and condition, as it reports it
/// (`POST /api/v1/phone/health`): the latest snapshot, a history for the
/// charts, and the connection sessions seen from here. Kept in
/// `companion.db`: `health_samples` (at most one per [sampleEvery]),
/// `sessions`, and `meta.health_latest`.
class PhoneHealth {
  PhoneHealth(MaiAnHome home, {DateTime Function()? now})
    : _home = home,
      _now = now ?? DateTime.now {
    _import();
    _load();
  }

  static const sampleEvery = Duration(minutes: 10);
  static const maxSamples = 3000;
  static const maxSessions = 60;

  /// A phone not heard from for this long has left: its session ends.
  static const sessionGap = Duration(seconds: 75);

  final MaiAnHome _home;
  final DateTime Function() _now;
  Store get _store => _home.store;

  static const _columns = [
    'battery',
    'free',
    'total',
    'tracks',
    'bytes',
    'analysed',
    'seconds',
  ];

  /// The last full report, with `at` and `device` added.
  Map<String, Object?>? latest;

  /// Slim samples for the charts, oldest first.
  final history = <Map<String, Object?>>[];

  /// `{device, start, end}`, newest last; the open one has `end` == null
  /// until the phone stops answering.
  final sessions = <Map<String, Object?>>[];

  /// The files from before companion.db (once).
  void _import() {
    final root = _home.root.path;
    _store.importLegacy(File('$root/health_latest.json'), (text) {
      final v = jsonDecode(text);
      if (v is Map<String, Object?>)
        _store.setValue('meta', 'health_latest', v);
    });
    _store.importLegacy(File('$root/health.jsonl'), (text) {
      _store.db.execute('DELETE FROM health_samples');
      for (final line in const LineSplitter().convert(text)) {
        if (line.trim().isEmpty) continue;
        try {
          final v = jsonDecode(line);
          if (v is Map<String, Object?> && v['t'] is int) _insert(v);
        } catch (_) {}
      }
    });
    _store.importLegacy(
      File('$root/sessions.json'),
      (text) => _store.saveList('sessions', [
        for (final s in jsonDecode(text) as List)
          if (s is Map<String, Object?>) s,
      ]),
    );
  }

  void _load() {
    final v = _store.value('meta', 'health_latest');
    if (v is Map<String, Object?>) latest = v;
    final rows = _store.db.select(
      'SELECT * FROM (SELECT * FROM health_samples ORDER BY t DESC LIMIT ?) '
      'ORDER BY t',
      [maxSamples],
    );
    for (final r in rows) {
      history.add({
        't': r['t'],
        for (final c in _columns)
          if (r[c] != null) c: r[c],
      });
    }
    sessions.addAll(_store.list('sessions'));
    // A session left open by a Mac that quit ends at its last sighting.
    for (final s in sessions) {
      if (s['end'] == null) s['end'] = s['last'] ?? s['start'];
    }
  }

  void _insert(Map<String, Object?> sample) => _store.db.execute(
    'INSERT OR REPLACE INTO health_samples (t, ${_columns.join(', ')}) '
    'VALUES (?${', ?' * _columns.length})',
    [sample['t'], for (final c in _columns) sample[c]],
  );

  /// Store a report from [device]. Returns the stored snapshot.
  Map<String, Object?> record(Map<String, Object?> body, String device) {
    final at = _now().millisecondsSinceEpoch;
    final snap = <String, Object?>{
      for (final k in const [
        'device',
        'battery',
        'storage',
        'library',
        'app',
        'soulseek',
      ])
        if (body[k] is Map) k: _clean(body[k]! as Map),
      'at': at,
      'name': device,
    };
    latest = snap;
    final last = history.isEmpty ? null : history.last['t'] as int?;
    final sample = last == null || at - last >= sampleEvery.inMilliseconds
        ? _sample(snap, at)
        : null;
    _store.tx(() {
      _store.setValue('meta', 'health_latest', snap);
      if (sample == null) return;
      _insert(sample);
      history.add(sample);
      if (history.length > maxSamples) {
        history.removeRange(0, history.length - maxSamples);
        _store.db.execute('DELETE FROM health_samples WHERE t < ?', [
          history.first['t'],
        ]);
      }
    });
    return snap;
  }

  /// Only plain JSON values, nested maps kept, strings capped: the phone's
  /// report is shown on the page, so it stays small and inert.
  static Map<String, Object?> _clean(Map m, [int depth = 0]) => {
    for (final e in m.entries.take(64))
      if (e.key is String)
        e.key as String: switch (e.value) {
          final num n => n,
          final bool b => b,
          final String s => s.length > 200 ? s.substring(0, 200) : s,
          final Map v when depth < 2 => _clean(v, depth + 1),
          _ => null,
        },
  };

  static Map<String, Object?> _sample(Map<String, Object?> s, int at) {
    num? pick(String a, String b) {
      final m = s[a];
      return m is Map ? m[b] as num? : null;
    }

    return {
      't': at,
      'battery': ?pick('battery', 'level'),
      'free': ?pick('storage', 'free'),
      'total': ?pick('storage', 'total'),
      'tracks': ?pick('library', 'tracks'),
      'bytes': ?pick('library', 'bytes'),
      'analysed': ?pick('library', 'analysed'),
      'seconds': ?pick('library', 'seconds'),
    };
  }

  /// [device] was heard from now: extend its session or start one.
  void seen(String device) {
    final now = _now().millisecondsSinceEpoch;
    _closeStale(now);
    final open = sessions.lastWhere(
      (s) => s['device'] == device && s['end'] == null,
      orElse: () => const {},
    );
    if (open.isNotEmpty) {
      open['last'] = now;
      return;
    }
    sessions.add({'device': device, 'start': now, 'last': now, 'end': null});
    if (sessions.length > maxSessions) {
      sessions.removeRange(0, sessions.length - maxSessions);
    }
    _saveSessions();
  }

  /// End sessions whose phone has gone quiet. True if any ended.
  bool tick() => _closeStale(_now().millisecondsSinceEpoch);

  bool _closeStale(int now) {
    var any = false;
    for (final s in sessions) {
      if (s['end'] != null) continue;
      final last = (s['last'] as int?) ?? (s['start'] as int);
      if (now - last > sessionGap.inMilliseconds) {
        s['end'] = last;
        any = true;
      }
    }
    if (any) _saveSessions();
    return any;
  }

  void _saveSessions() => _store.saveList('sessions', sessions);

  /// For the page's event stream: small (the history is fetched apart).
  Map<String, Object?> toJson() {
    final now = _now().millisecondsSinceEpoch;
    final week = now - const Duration(days: 7).inMilliseconds;
    var connectedMs = 0;
    for (final s in sessions) {
      final start = s['start'] as int;
      final end = (s['end'] as int?) ?? (s['last'] as int?) ?? now;
      if (end < week) continue;
      connectedMs += end - (start < week ? week : start);
    }
    return {
      'latest': latest,
      'samples': history.length,
      'sessions': sessions.reversed.take(12).toList(),
      'connected_7d_ms': connectedMs,
    };
  }

  /// The chart data: the last [days] days, thinned to at most [points].
  List<Map<String, Object?>> historyFor({int days = 30, int points = 400}) {
    final since =
        _now().millisecondsSinceEpoch - Duration(days: days).inMilliseconds;
    final h = [
      for (final s in history)
        if ((s['t'] as int) >= since) s,
    ];
    if (h.length <= points) return h;
    final step = h.length / points;
    return [for (var i = 0; i < points; i++) h[(i * step).floor()], h.last];
  }
}
