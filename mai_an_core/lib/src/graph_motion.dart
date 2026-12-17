import 'dart:math' as math;

/// What the household graph's edges *are* and what just *happened* to them
/// (PLAN_5.3_HUB_POLISH.md §2–3). Core decides; the Companion's SVG and the
/// phone's CustomPainter only draw. Works on the graph's JSON
/// ([NetworkGraph.toJson]) so the phone can use it on what it was sent.

/// How an edge is drawn: its path, the far end's kind, and (when down) the
/// way it was last up.
enum EdgeLook {
  /// The USB cable, up: a cord with current running through it.
  cable,

  /// The same network, to a phone: radio.
  wifi,

  /// The same network, to a computer: a wire.
  ethernet,

  /// iroh, hole-punched: packets over the internet.
  internet,

  /// iroh through a relay.
  relay,

  /// Down, and a push can wake it.
  asleep,

  /// Down, and the cable was the last way it was up: a cord cut in two.
  cut,

  /// Down, and it was up some other way: a line with a gap.
  lost,

  /// Never seen up.
  none;

  static EdgeLook parse(Object? v) =>
      values.firstWhere((l) => l.name == v, orElse: () => none);
}

/// Paths best first, as [LinkPath] orders them; `up` are the first four.
const _rank = {
  'cable': 0,
  'lan': 1,
  'direct': 2,
  'relay': 3,
  'asleep': 4,
  'none': 5,
};

bool pathUp(Object? path) => (_rank[path] ?? 5) <= 3;

/// The look of an edge on [path] to a device of [role] (`phone`,
/// `companion`, `server`), last up on [was].
EdgeLook edgeLook({required String path, required String role, String? was}) =>
    switch (path) {
      'cable' => EdgeLook.cable,
      'lan' => role == 'phone' ? EdgeLook.wifi : EdgeLook.ethernet,
      'direct' => EdgeLook.internet,
      'relay' => EdgeLook.relay,
      'asleep' => EdgeLook.asleep,
      _ =>
        was == 'cable'
            ? EdgeLook.cut
            : was != null && pathUp(was)
            ? EdgeLook.lost
            : EdgeLook.none,
    };

/// Something that just happened to an edge or a node, played once.
enum GraphCue {
  plugged(900),
  unplugged(1200),
  connected(700),
  dropped(900),
  upgraded(900),
  downgraded(600),
  woke(1400),
  joined(500),
  left(500),
  synced(800);

  const GraphCue(this.ms);

  /// How long it plays.
  final int ms;

  static GraphCue? parse(Object? v) =>
      values.where((c) => c.name == v).firstOrNull;
}

/// Particle pace: seconds for one run along an edge, from bytes a second;
/// a slow trickle to a quick stream.
double flowPace(num? bytesPerSecond) {
  final r = math.max(1.0, (bytesPerSecond ?? 1e4).toDouble() / 1e4);
  return (2.6 - math.log(r) / math.ln10 * 0.75).clamp(0.35, 2.6);
}

/// What the Companion's page reads as `motion`: each cue's length.
Map<String, Object?> graphMotionJson() => {
  for (final c in GraphCue.values) c.name: c.ms,
};

Map<String, Map<String, Object?>> _edgesOf(Map<String, Object?> g) => {
  for (final e in (g['edges'] as List?) ?? const [])
    if (e is Map && e['b'] is String) e['b'] as String: e.cast(),
};

Map<String, Map<String, Object?>> _nodesOf(Map<String, Object?> g) => {
  for (final n in (g['nodes'] as List?) ?? const [])
    if (n is Map && n['uid'] is String) n['uid'] as String: n.cast(),
};

/// What changed from [prev] to [next], per device.
List<({String uid, GraphCue cue})> graphCues(
  Map<String, Object?> prev,
  Map<String, Object?> next,
) {
  final out = <({String uid, GraphCue cue})>[];
  final pn = _nodesOf(prev), nn = _nodesOf(next);
  final pe = _edgesOf(prev), ne = _edgesOf(next);
  for (final uid in nn.keys) {
    if (nn[uid]!['here'] == true) continue;
    if (!pn.containsKey(uid)) {
      out.add((uid: uid, cue: GraphCue.joined));
      continue;
    }
    final p = '${pe[uid]?['path'] ?? 'none'}';
    final n = '${ne[uid]?['path'] ?? 'none'}';
    if (p != n) {
      final cue = n == 'cable'
          ? GraphCue.plugged
          : p == 'cable'
          ? GraphCue.unplugged
          : !pathUp(p) && pathUp(n)
          ? (p == 'asleep' ? GraphCue.woke : GraphCue.connected)
          : pathUp(p) && !pathUp(n)
          ? GraphCue.dropped
          : pathUp(p) && pathUp(n)
          ? (_rank[n]! < _rank[p]! ? GraphCue.upgraded : GraphCue.downgraded)
          : null;
      if (cue != null) out.add((uid: uid, cue: cue));
    }
    final b0 = pn[uid]!['behind'], b1 = nn[uid]!['behind'];
    if (b0 is num && b0 > 0 && b1 == 0) {
      out.add((uid: uid, cue: GraphCue.synced));
    }
  }
  for (final uid in pn.keys) {
    if (pn[uid]!['here'] != true && !nn.containsKey(uid)) {
      out.add((uid: uid, cue: GraphCue.left));
    }
  }
  return out;
}

/// Gives each edge its `look` (and `was`, the way it was last up, while it
/// is down) by role, with no memory: what a reader does with a graph that
/// came without looks.
Map<String, Object?> withLooks(
  Map<String, Object?> g, {
  Map<String, String> was = const {},
}) {
  final nodes = _nodesOf(g);
  return {
    ...g,
    'edges': [
      for (final e in (g['edges'] as List?) ?? const [])
        if (e is Map)
          () {
            final m = Map<String, Object?>.of(e.cast());
            final path = '${m['path'] ?? 'none'}';
            final w = pathUp(path)
                ? null
                : (m['was'] as String? ?? was[m['b']]);
            if (w != null) m['was'] = w;
            m['look'] = edgeLook(
              path: path,
              role: '${nodes[m['b']]?['role'] ?? 'companion'}',
              was: w,
            ).name;
            return m;
          }(),
    ],
  };
}

/// The graph as it stood when this phone lost its link ([at]): nothing is
/// known to move any more, and this phone's own edge (its node named
/// [selfName]) is down, cut when it was the cable.
Map<String, Object?> staleGraph(
  Map<String, Object?> g, {
  String? selfName,
  required DateTime at,
}) {
  final nodes = _nodesOf(g);
  String? selfUid;
  for (final n in nodes.values) {
    if (n['role'] == 'phone' && n['name'] == selfName) selfUid = '${n['uid']}';
  }
  final edges = <Map<String, Object?>>[];
  for (final e in (g['edges'] as List?) ?? const []) {
    if (e is! Map) continue;
    final m = Map<String, Object?>.of(e.cast())
      ..remove('flows')
      ..remove('rate');
    if (m['b'] == selfUid && pathUp(m['path'])) {
      m['was'] = m['path'];
      m['path'] = 'none';
      m.remove('rtt_ms');
    }
    edges.add(m);
  }
  return withLooks({
    ...g,
    'edges': edges,
    'cues': const [],
    'stale_at': at.millisecondsSinceEpoch,
  });
}

/// The Companion's memory of its graph: each build goes through [feed],
/// which adds the looks, the way each down device was last up, and the
/// cues of the last [keep] (each once, with an id and when it happened).
class GraphTimeline {
  GraphTimeline({
    this.keep = const Duration(seconds: 30),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration keep;
  final DateTime Function() _clock;
  Map<String, Object?>? _last;
  final _was = <String, String>{};
  final _cues = <Map<String, Object?>>[];
  var _seq = 0;

  Map<String, Object?> feed(Map<String, Object?> graph) {
    final now = _clock();
    final ms = now.millisecondsSinceEpoch;
    if (_last case final last?) {
      for (final c in graphCues(last, graph)) {
        _cues.add({
          'id': '$ms.${_seq++}',
          'uid': c.uid,
          'cue': c.cue.name,
          'at': ms,
        });
      }
    }
    _cues.removeWhere((c) => ms - (c['at'] as int) > keep.inMilliseconds);
    _last = graph;
    for (final e in _edgesOf(graph).values) {
      final path = '${e['path'] ?? 'none'}';
      if (pathUp(path)) _was[e['b'] as String] = path;
    }
    return {
      ...withLooks(graph, was: _was),
      'cues': List.of(_cues),
      'motion': graphMotionJson(),
    };
  }
}
