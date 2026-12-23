import 'dart:convert';

/// The Hub's graph, remembered (PLAN_5.3_HUB_POLISH H5): the last network
/// the computer served (its `me` and `graph`), when, and the lens last
/// picked. The Hub draws it at once on open, and as it stood when the link
/// went, instead of a list or nothing. Kept in the phone's prefs, written
/// when the shape changes or a minute has passed, so a poll every 5 s
/// doesn't write every 5 s.
class GraphMemory {
  GraphMemory(this._read, this._write);

  static const pref = 'hub_graph_last';
  static const lensPref = 'hub_graph_lens';

  final Object? Function(String key) _read;
  final Future<void> Function(String key, Object? value) _write;

  Map<String, Object?>? _net;
  DateTime? _at;
  String? _self;
  bool _loaded = false;
  String _savedShape = '';
  DateTime? _savedAt;

  void _load() {
    if (_loaded) return;
    _loaded = true;
    final raw = _read(pref);
    if (raw is! String || raw.isEmpty) return;
    try {
      final j = jsonDecode(raw);
      if (j is! Map || j['net'] is! Map || j['at'] is! num) return;
      _net = (j['net'] as Map).cast<String, Object?>();
      _at = DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt());
      _self = j['self'] as String?;
      _savedShape = _shape(_net!);
    } catch (_) {}
  }

  /// The last network (`me` + `graph`), or null when none was ever seen.
  Map<String, Object?>? get net {
    _load();
    return _net;
  }

  /// When [net] was the household.
  DateTime? get at {
    _load();
    return _at;
  }

  /// This phone's name then.
  String? get self {
    _load();
    return _self;
  }

  /// [n] is the household now, as `/api/v1/network` said it.
  void remember(Map<String, Object?> n, {String? self, DateTime? now}) {
    final g = n['graph'];
    if (g is! Map) return;
    _loaded = true;
    final t = now ?? DateTime.now();
    _net = {
      'me': n['me'],
      'graph': {...g.cast<String, Object?>(), 'cues': const <Object?>[]},
    };
    _at = t;
    _self = self ?? _self;
    final shape = _shape(_net!);
    if (shape != _savedShape ||
        _savedAt == null ||
        t.difference(_savedAt!) > const Duration(minutes: 1)) {
      _savedShape = shape;
      _savedAt = t;
      _write(
        pref,
        jsonEncode({
          'net': _net,
          'at': t.millisecondsSinceEpoch,
          'self': _self,
        }),
      );
    }
  }

  /// Forgets it: the phone has no computer now.
  Future<void> clear() async {
    _loaded = true;
    _net = null;
    _at = null;
    _self = null;
    _savedAt = null;
    _savedShape = '';
    await _write(pref, '');
  }

  /// Who is there and how each is reached: a change is written at once.
  static String _shape(Map<String, Object?> n) {
    final g = n['graph'];
    if (g is! Map) return '';
    return [
      for (final x in (g['nodes'] as List?) ?? const [])
        if (x is Map) '${x['uid']}:${x['state']}:${x['behind']}',
      for (final e in (g['edges'] as List?) ?? const [])
        if (e is Map) '${e['b']}:${e['path']}',
    ].join(',');
  }

  /// [graph] without the devices in [gone] and their links. The computer it
  /// is seen from stays: without it there is no graph.
  static Map<String, Object?> without(
    Map<String, Object?> graph,
    Set<String> gone,
  ) {
    bool out(Object? uid) => uid != graph['here'] && gone.contains(uid);
    final nodes = (graph['nodes'] as List?) ?? const [];
    if (!nodes.any((n) => n is Map && out(n['uid']))) return graph;
    return {
      ...graph,
      'nodes': [
        for (final n in nodes)
          if (n is! Map || !out(n['uid'])) n,
      ],
      'edges': [
        for (final e in (graph['edges'] as List?) ?? const [])
          if (e is! Map || !(out(e['a']) || out(e['b']))) e,
      ],
    };
  }

  /// The lens last picked, by name.
  String? get lens => _read(lensPref) as String?;
  set lens(String? v) => _write(lensPref, v);
}
