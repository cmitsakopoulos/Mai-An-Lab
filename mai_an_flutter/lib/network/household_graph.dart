import 'dart:math' as math;
import 'dart:ui' show PathMetric, Tangent;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:mai_an_core/catalogue.dart'
    show EdgeLook, GraphCue, flowPace, graphCues, withLooks;
import 'package:mai_an_core/formats.dart'
    show FormatProfile, parseDeviceKeepFormat;

import '../library/grey_actions.dart' show sizeLabel;
import '../ui/tokens.dart';

/// The household as a graph on the phone (5.1 N6): the model the computer
/// serves as `graph` in `/api/v1/network` (core's `NetworkGraph`), drawn
/// with a [CustomPainter] the way the Companion's page draws it in SVG.
/// The computer this phone is connected to is in the middle (the model is
/// its view: it knows its own links); this phone is marked.

enum GraphLens {
  links('Connections'),
  sync('Sync'),
  music('Music'),
  activity('Activity');

  const GraphLens(this.label);
  final String label;
}

class GFlow {
  GFlow({required this.what, required this.toThem, this.rate, this.label});
  final String what;
  final bool toThem;
  final double? rate;
  final String? label;
}

class GNode {
  GNode({
    required this.uid,
    required this.name,
    required this.role,
    required this.here,
    required this.state,
    this.wakeable = false,
    this.seen,
    this.songs,
    this.onlyHere,
    this.behind,
    this.syncedAt,
    this.keepFormat = FormatProfile.original,
  });
  final String uid, name, role, state;
  final bool here, wakeable;
  final DateTime? seen, syncedAt;
  final int? songs, onlyHere, behind;
  final FormatProfile keepFormat;
  bool get isPhone => role == 'phone';
}

class GEdge {
  GEdge({
    required this.a,
    required this.b,
    required this.path,
    this.rttMs,
    this.relay,
    this.flows = const [],
    this.rate,
    this.shared,
    this.look = EdgeLook.none,
    this.was,
  });
  final String a, b, path;

  /// What the link is drawn as (core's `edgeLook`), and the way it was
  /// last up while it is down.
  final EdgeLook look;
  final String? was;
  final double? rttMs, rate;
  final String? relay;
  final List<GFlow> flows;
  final int? shared;
}

/// A [graph] JSON read; null when it has no node.
class HouseholdModel {
  HouseholdModel(this.here, this.nodes, this.edges, [this.raw = const {}]);
  final String here;
  final List<GNode> nodes;
  final List<GEdge> edges;

  /// The JSON it was read from (with looks): what cues are diffed on.
  final Map<String, Object?> raw;

  static HouseholdModel? parse(Object? source) {
    if (source is! Map) return null;
    var json = source.cast<String, Object?>();
    // A Companion before 5.3 sends no looks: core gives them.
    if (((json['edges'] as List?) ?? const []).any(
      (e) => e is Map && e['look'] == null,
    )) {
      json = withLooks(json);
    }
    DateTime? at(Object? v) =>
        v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
    int? n(Object? v) => v is num ? v.toInt() : null;
    double? d(Object? v) => v is num ? v.toDouble() : null;
    final nodes = [
      for (final x in (json['nodes'] as List?) ?? const [])
        if (x is Map && x['uid'] is String)
          GNode(
            uid: x['uid'] as String,
            name: '${x['name'] ?? ''}',
            role: '${x['role'] ?? 'companion'}',
            here: x['here'] == true,
            state: '${x['state'] ?? 'away'}',
            wakeable: x['wakeable'] == true,
            seen: at(x['seen']),
            songs: n(x['songs']),
            onlyHere: n(x['only_here']),
            behind: n(x['behind']),
            syncedAt: at(x['synced_at']),
            keepFormat: parseDeviceKeepFormat(x['keep_format']),
          ),
    ];
    if (nodes.isEmpty) return null;
    final edges = [
      for (final x in (json['edges'] as List?) ?? const [])
        if (x is Map && x['a'] is String && x['b'] is String)
          GEdge(
            a: x['a'] as String,
            b: x['b'] as String,
            path: '${x['path'] ?? 'none'}',
            rttMs: d(x['rtt_ms']),
            relay: x['relay'] as String?,
            rate: d(x['rate']),
            shared: n(x['shared']),
            look: EdgeLook.parse(x['look']),
            was: x['was'] as String?,
            flows: [
              for (final f in (x['flows'] as List?) ?? const [])
                if (f is Map)
                  GFlow(
                    what: '${f['what'] ?? 'transfer'}',
                    toThem: f['to_them'] == true,
                    rate: d(f['rate']),
                    label: f['label'] as String?,
                  ),
            ],
          ),
    ];
    final here = json['here'] is String
        ? json['here'] as String
        : nodes.first.uid;
    return HouseholdModel(here, nodes, edges, json);
  }

  GEdge? edgeTo(String uid) {
    for (final e in edges) {
      if (e.b == uid) return e;
    }
    return null;
  }

  bool get moving => edges.any((e) => e.flows.isNotEmpty);
}

// ── Words (as the Companion's page says them) ──

String pathWord(String p, {bool computer = false}) => switch (p) {
  'cable' => 'Cable',
  'lan' => computer ? 'Same network' : 'Wi-Fi',
  'direct' => 'Direct over the internet',
  'relay' => 'Through a relay',
  'asleep' => 'Asleep, can be woken',
  _ => 'Not reached',
};

String msText(double? v) => v == null
    ? ''
    : v < 1
    ? '<1 ms'
    : '${v.round()} ms';

String rateText(double? r) =>
    r == null || r <= 0 ? '' : '${sizeLabel(r.round())}/s';

String compactCount(int n) => n >= 1000000
    ? '${(n / 1e6).toStringAsFixed(1).replaceAll('.0', '')}M'
    : n >= 10000
    ? '${(n / 1e3).toStringAsFixed(1).replaceAll('.0', '')}K'
    : '$n';

/// iroh's public relays by region; any other relay by its first label.
String relayPlace(String? host) {
  if (host == null || host.isEmpty) return '';
  final first = host.split('.').first;
  return const {
        'use1': 'US East',
        'usw1': 'US West',
        'euc1': 'Frankfurt',
        'aps1': 'Singapore',
      }[first.replaceAll(RegExp(r'-\d+$'), '')] ??
      first;
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}

String nodeLine(GNode n, GEdge? e, GraphLens lens, {bool self = false}) {
  switch (lens) {
    case GraphLens.sync:
      if (n.here) return 'Holds the newest';
      final b = n.behind;
      if (b == null) {
        return n.syncedAt != null
            ? 'Synced ${_ago(n.syncedAt!)}'
            : 'Not pulled yet';
      }
      return b == 0
          ? 'In sync'
          : '${compactCount(b)} change${b == 1 ? '' : 's'} behind';
    case GraphLens.music:
      if (n.songs == null) return n.keepFormat.shortLabel;
      return '${compactCount(n.songs!)} songs · ${n.keepFormat.shortLabel}';
    case GraphLens.activity:
      if (n.here) return '';
      final f = e?.flows ?? const [];
      if (f.isEmpty) return n.state == 'up' ? 'Nothing moving' : '';
      return f.length == 1
          ? (f.first.what == 'stream' ? 'Streaming' : 'Sending')
          : '${f.length} moving';
    case GraphLens.links:
      if (self) return 'This phone';
      if (n.here) return 'Connected';
      if (n.state == 'up') return 'Online';
      if (n.state == 'asleep') return 'Asleep · can be woken';
      return n.seen != null ? 'Seen ${_ago(n.seen!)}' : 'Not seen yet';
  }
}

String edgeLabel(GEdge e, GNode n, GraphLens lens) {
  switch (lens) {
    case GraphLens.sync:
      final b = n.behind;
      return b == null
          ? ''
          : b == 0
          ? '✓'
          : '${compactCount(b)} to send';
    case GraphLens.music:
      return e.shared == null ? '' : '${compactCount(e.shared!)} shared';
    case GraphLens.activity:
      if (e.flows.isEmpty) return '';
      return [
        ?e.flows.first.label,
        rateText(e.rate),
      ].where((s) => s.isNotEmpty).join(' · ');
    case GraphLens.links:
      if (e.path == 'asleep' || e.path == 'none') return '';
      return [
        switch (e.path) {
          'cable' => 'cable',
          'relay' =>
            relayPlace(e.relay).isEmpty ? 'relay' : relayPlace(e.relay),
          'direct' => 'direct',
          _ => '',
        },
        msText(e.rttMs),
        rateText(e.rate),
      ].where((s) => s.isNotEmpty).join(' · ');
  }
}

/// Where each node sits in [size]: the middle one, phones to the left,
/// computers to the right (the model's order), on an ellipse.
Map<String, Offset> layoutHousehold(HouseholdModel g, Size size) {
  final c = Offset(size.width / 2, size.height / 2 - 14);
  final others = [
    for (final n in g.nodes)
      if (!n.here) n,
  ];
  final k = others.length;
  final rx = size.width * (k <= 2 ? 0.34 : 0.36);
  final ry = k <= 2 ? 0.0 : size.height * 0.30;
  final pos = <String, Offset>{
    for (final n in g.nodes)
      if (n.here) n.uid: c,
  };
  for (var i = 0; i < k; i++) {
    final a =
        math.pi +
        (k == 1
            ? 0
            : k == 2
            ? i * math.pi
            : (i / k) * 2 * math.pi - math.pi / 2 + math.pi / k);
    pos[others[i].uid] = c + Offset(rx * math.cos(a), ry * math.sin(a));
  }
  return pos;
}

double _radius(GNode n, int maxSongs) =>
    15 + 10 * math.sqrt((n.songs ?? 0) / math.max(1, maxSongs));

/// The edge's curve: straight, or bowed outwards through its relay.
(Path, Offset mid) _curve(Offset a, Offset b, bool relay) {
  final m = (a + b) / 2;
  final len = math.max(1.0, (b - a).distance);
  final nx = -(b.dy - a.dy) / len, ny = (b.dx - a.dx) / len;
  final out = ny > 0 ? -1.0 : 1.0;
  final bend = relay ? 30.0 : 0.0;
  final ctl = m + Offset(nx * bend * out, ny * bend * out);
  final p = Path()
    ..moveTo(a.dx, a.dy)
    ..quadraticBezierTo(ctl.dx, ctl.dy, b.dx, b.dy);
  return (p, (a + ctl * 2 + b) / 4);
}

/// What a tap at [at] hits: a node's uid, or an edge's (its far end's)
/// uid as `edge:<uid>`, or null.
String? hitHousehold(HouseholdModel g, Size size, Offset at) {
  final pos = layoutHousehold(g, size);
  final maxSongs = g.nodes.fold<int>(1, (m, n) => math.max(m, n.songs ?? 0));
  for (final n in g.nodes) {
    final p = pos[n.uid];
    if (p != null && (p - at).distance <= _radius(n, maxSongs) + 12) {
      return n.uid;
    }
  }
  for (final e in g.edges) {
    final a = pos[e.a], b = pos[e.b];
    if (a == null || b == null) continue;
    final (path, _) = _curve(a, b, e.path == 'relay');
    for (final m in path.computeMetrics()) {
      for (var t = 0.0; t <= m.length; t += 6) {
        final p = m.getTangentForOffset(t)?.position;
        if (p != null && (p - at).distance < 16) return 'edge:${e.b}';
      }
    }
  }
  return null;
}

/// A cue playing on the graph: what happened to [uid], since [start]
/// (seconds on the graph's clock).
class LiveCue {
  LiveCue(this.uid, this.cue, this.start);
  final String uid;
  final GraphCue cue;
  final double start;

  double progress(double now) =>
      ((now - start) / (cue.ms / 1000)).clamp(0.0, 1.0);
}

/// Looks that move on their own while the link is up.
const _ambient = {
  EdgeLook.cable,
  EdgeLook.wifi,
  EdgeLook.ethernet,
  EdgeLook.internet,
  EdgeLook.relay,
  EdgeLook.asleep,
};

class HouseholdGraph extends StatefulWidget {
  const HouseholdGraph({
    super.key,
    required this.model,
    this.selfName,
    this.useComputer,
    this.height = 250,
    this.stale = false,
    this.initialLens,
    this.onLens,
  });

  final HouseholdModel model;

  /// This phone's name: its node is marked.
  final String? selfName;

  /// Moving to the computer [uid], when this phone may (null: it can't).
  final VoidCallback? Function(String uid)? useComputer;

  final double height;

  /// The household as it was when the link went: dimmed, nothing ambient.
  final bool stale;

  /// The lens last picked (its name), and where a new pick is kept.
  final String? initialLens;
  final ValueChanged<String>? onLens;

  @override
  State<HouseholdGraph> createState() => _HouseholdGraphState();
}

class _HouseholdGraphState extends State<HouseholdGraph>
    with SingleTickerProviderStateMixin {
  late GraphLens lens =
      GraphLens.values.asNameMap()[widget.initialLens] ?? GraphLens.links;

  /// The graph's clock: particles and cues are placed by it, so they keep
  /// their place when the ticker stops and starts.
  double _base = 0, _run = 0;
  final _time = ValueNotifier<double>(0);
  late final Ticker _ticker = createTicker((elapsed) {
    _run = elapsed.inMicroseconds / 1e6;
    _time.value = _now;
    _expire();
  });
  final _cues = <LiveCue>[];
  bool _still = false;

  double get _now => _base + _run;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) _cues.clear();
    _sync();
  }

  @override
  void didUpdateWidget(HouseholdGraph old) {
    super.didUpdateWidget(old);
    if (!identical(old.model.raw, widget.model.raw) && !_still) {
      final now = _now;
      for (final c in graphCues(old.model.raw, widget.model.raw)) {
        _cues.add(LiveCue(c.uid, c.cue, now));
      }
    }
    _sync();
  }

  bool get _wants =>
      !_still &&
      (_cues.isNotEmpty ||
          widget.model.moving ||
          (!widget.stale &&
              widget.model.edges.any((e) => _ambient.contains(e.look))));

  void _expire() {
    if (_cues.isEmpty) return;
    final now = _now;
    _cues.removeWhere((c) => c.progress(now) >= 1);
    if (!_wants) _stop();
  }

  /// The clock ticks only while something moves or plays.
  void _sync() {
    if (_wants && !_ticker.isActive) {
      _ticker.start();
    } else if (!_wants && _ticker.isActive) {
      _stop();
    }
  }

  void _stop() {
    _ticker.stop();
    _base += _run;
    _run = 0;
    _time.value = _now;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = GraphColors(
      ok: context.success,
      warn: context.warning,
      accent: Theme.of(context).colorScheme.primary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: SegmentedButton<GraphLens>(
            showSelectedIcon: false,
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            segments: [
              for (final l in GraphLens.values)
                ButtonSegment(
                  value: l,
                  label: Text(
                    l.label,
                    style: const TextStyle(fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                  ),
                ),
            ],
            selected: {lens},
            onSelectionChanged: (s) {
              setState(() => lens = s.first);
              widget.onLens?.call(s.first.name);
            },
          ),
        ),
        SizedBox(
          height: widget.height,
          child: LayoutBuilder(
            builder: (context, box) {
              final size = Size(box.maxWidth, widget.height);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) => _tap(size, d.localPosition),
                onLongPressStart: (d) => _tap(size, d.localPosition),
                child: Semantics(
                  label: _describe(),
                  child: CustomPaint(
                    size: size,
                    painter: HouseholdPainter(
                      model: widget.model,
                      lens: lens,
                      selfName: widget.selfName,
                      colors: colors,
                      time: _time,
                      cues: _cues,
                      stale: widget.stale,
                      still: _still,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  String _describe() => [
    if (widget.stale) 'As last seen',
    for (final n in widget.model.nodes)
      '${n.name}: ${nodeLine(n, widget.model.edgeTo(n.uid), GraphLens.links, self: n.name == widget.selfName)}',
  ].join('. ');

  void _tap(Size size, Offset at) {
    final hit = hitHousehold(widget.model, size, at);
    if (hit == null) return;
    final g = widget.model;
    final uid = hit.startsWith('edge:') ? hit.substring(5) : hit;
    final n = g.nodes.where((x) => x.uid == uid).firstOrNull;
    if (n == null) return;
    final e = g.edgeTo(uid);
    if (hit.startsWith('edge:')) {
      _sheet(n.name, _edgeLines(e!, n), null);
    } else {
      _sheet(
        n.name,
        _nodeLines(n, e),
        n.isPhone || n.here ? null : widget.useComputer?.call(n.uid),
      );
    }
  }

  List<String> _nodeLines(GNode n, GEdge? e) => [
    if (n.name == widget.selfName) 'This phone',
    if (n.here) 'The computer this phone is connected to',
    if (e != null)
      [
        pathWord(e.path, computer: !n.isPhone),
        msText(e.rttMs),
      ].where((s) => s.isNotEmpty).join(' · '),
    if (n.songs != null)
      '${compactCount(n.songs!)} songs'
          '${(n.onlyHere ?? 0) > 0 ? ', ${compactCount(n.onlyHere!)} only here' : ''}',
    'Keeps files as: ${n.keepFormat.shortLabel}',
    if (!n.here && n.behind != null)
      n.behind == 0 ? 'In sync' : '${compactCount(n.behind!)} changes behind',
    if (n.state != 'up' && !n.here && n.seen != null) 'Seen ${_ago(n.seen!)}',
  ];

  List<String> _edgeLines(GEdge e, GNode n) => [
    [
      pathWord(e.path, computer: !n.isPhone),
      msText(e.rttMs),
    ].where((s) => s.isNotEmpty).join(' · '),
    if (e.look == EdgeLook.cut) 'The cable was unplugged',
    if (e.relay != null) 'Relay: ${relayPlace(e.relay)} (${e.relay})',
    for (final f in e.flows)
      '${f.what == 'stream' ? 'Streaming' : 'Sending'}'
          '${f.label != null ? ' “${f.label}”' : ''}'
          ' ${f.toThem ? 'to' : 'from'} ${n.name}'
          '${f.rate != null ? ' · ${rateText(f.rate)}' : ''}',
    if (e.shared != null) '${compactCount(e.shared!)} songs on both',
  ];

  void _sheet(String title, List<String> lines, VoidCallback? use) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              for (final l in lines)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(l, style: const TextStyle(color: Tokens.dim)),
                ),
              if (use != null) ...[
                const SizedBox(height: 12),
                FilledButton.tonal(
                  onPressed: () {
                    Navigator.pop(context);
                    use();
                  },
                  child: const Text('Use this computer'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class GraphColors {
  const GraphColors({
    required this.ok,
    required this.warn,
    required this.accent,
  });
  final Color ok, warn, accent;
  static const blue = Color(0xFF0A84FF);
  static const violet = Color(0xFFBF5AF2);
  static const teal = Color(0xFF40C8E0);
  static const spark = Color(0xFFFFF8D6);
  static const burst = Color(0xFFFFD56B);
}

double _ease(double t) => Curves.easeOutCubic.transform(t.clamp(0.0, 1.0));

/// Draws the household: each link by its look (PLAN_5.3_HUB_POLISH), as
/// the Companion's page draws it in SVG, and the cues playing on it.
class HouseholdPainter extends CustomPainter {
  HouseholdPainter({
    required this.model,
    required this.lens,
    required this.colors,
    required this.time,
    this.cues = const [],
    this.selfName,
    this.stale = false,
    this.still = false,
  }) : super(repaint: time);

  final HouseholdModel model;
  final GraphLens lens;
  final String? selfName;
  final GraphColors colors;
  final ValueListenable<double> time;
  final List<LiveCue> cues;
  final bool stale, still;

  LiveCue? _cue(String uid, Set<GraphCue> kinds) {
    for (final c in cues) {
      if (c.uid == uid && kinds.contains(c.cue)) return c;
    }
    return null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final now = time.value;
    if (stale) {
      canvas.saveLayer(
        Offset.zero & size,
        Paint()..color = const Color(0xA0000000),
      );
    }
    final pos = layoutHousehold(model, size);
    final maxSongs = model.nodes.fold<int>(
      1,
      (m, n) => math.max(m, n.songs ?? 0),
    );
    final byUid = {for (final n in model.nodes) n.uid: n};
    final particles = !still && !stale;

    for (final e in model.edges) {
      final a = pos[e.a], b = pos[e.b], n = byUid[e.b];
      if (a == null || b == null || n == null) continue;
      final (curve, mid) = _curve(a, b, e.path == 'relay');
      final metric = curve.computeMetrics().firstOrNull;
      if (metric == null) continue;
      final len = metric.length;
      Tangent tan(double f) =>
          metric.getTangentForOffset(f.clamp(0.0, 1.0) * len)!;
      Offset at(double f) => tan(f).position;
      double dir(double f) {
        final v = tan(f).vector;
        return math.atan2(v.dy, v.dx);
      }

      final moving = e.flows.isNotEmpty;
      final dim = lens == GraphLens.activity && !moving;
      final fade = dim
          ? 0.18
          : lens == GraphLens.sync
          ? 0.55
          : 1.0;
      final decoFade = dim
          ? 0.0
          : lens == GraphLens.music || lens == GraphLens.sync
          ? 0.35
          : 1.0;
      final look = e.look;
      final musicLine = lens == GraphLens.music && e.shared != null;
      final toThem = e.flows.isEmpty || e.flows.first.toThem;
      final ra = _radius(byUid[e.a] ?? n, maxSongs), rb = _radius(n, maxSongs);

      // ── Under the line: the cord, or the halves of a cut / lost link ──
      if (look == EdgeLook.cable && !musicLine) {
        canvas.drawPath(
          curve,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 9
            ..color = Color.alphaBlend(
              colors.ok.withValues(alpha: 0.30),
              Tokens.surface2,
            ).withValues(alpha: fade),
        );
      }
      final broken =
          (look == EdgeLook.cut || look == EdgeLook.lost) && !musicLine;
      if (broken) {
        final unplug = _cue(e.b, {GraphCue.unplugged});
        final drop = look == EdgeLook.cut
            ? 18 * (unplug == null ? 1.0 : _ease(unplug.progress(now)))
            : 0.0;
        final drop1 = _cue(e.b, {GraphCue.dropped});
        final flick = drop1 == null
            ? 1.0
            : 1 - 0.65 * math.sin(math.pi * drop1.progress(now));
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
        if (look == EdgeLook.cut) {
          paint
            ..strokeWidth = 6
            ..color = Color.alphaBlend(
              Tokens.dim.withValues(alpha: 0.35),
              Tokens.surface2,
            ).withValues(alpha: fade * flick);
        } else {
          paint
            ..strokeWidth = 1.4
            ..color = Tokens.border.withValues(alpha: fade * flick);
        }
        for (final (from, f) in [(a, 0.42), (b, 0.58)]) {
          final end = at(f);
          final hang = end + Offset(0, drop);
          final ctl = (from + end) / 2 + Offset(0, drop * 0.2);
          final half = Path()
            ..moveTo(from.dx, from.dy)
            ..quadraticBezierTo(ctl.dx, ctl.dy, hang.dx, hang.dy);
          _stroke(canvas, half, paint, look == EdgeLook.lost ? [3, 4] : null);
          if (look == EdgeLook.cut) {
            final fray = Paint()
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round
              ..strokeWidth = 1.2
              ..color = colors.warn.withValues(alpha: 0.7 * fade);
            for (final d in const [Offset(-3, 5), Offset(0, 6), Offset(3, 5)]) {
              canvas.drawLine(hang, hang + d, fray);
            }
          }
        }
      }

      // ── The line ──
      if (!broken) {
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
        List<double>? dash;
        switch (look) {
          case EdgeLook.cable:
            paint
              ..color = colors.ok
              ..strokeWidth = 3;
          case EdgeLook.wifi:
            paint
              ..color = colors.ok.withValues(alpha: moving ? 1 : 0.75)
              ..strokeWidth = 1.6;
            dash = [1, 5];
          case EdgeLook.ethernet:
            paint
              ..color = colors.ok
              ..strokeWidth = 2.4;
          case EdgeLook.internet:
            paint
              ..color = GraphColors.blue
              ..strokeWidth = 2;
            dash = [7, 5];
          case EdgeLook.relay:
            paint
              ..color = GraphColors.violet
              ..strokeWidth = 2.4;
            dash = [0.5, 5];
          case EdgeLook.asleep:
            final doze = still || stale
                ? 0.45
                : 0.3 + 0.35 * (0.5 + 0.5 * math.sin(2 * math.pi * now / 4.2));
            paint
              ..color = GraphColors.teal.withValues(alpha: doze)
              ..strokeWidth = 1.4;
            dash = [2, 6];
          default:
            paint
              ..color = Tokens.border
              ..strokeWidth = 1;
        }
        if (musicLine) {
          paint
            ..color = GraphColors.blue.withValues(alpha: 0.8)
            ..strokeWidth = 1.5 + 6 * math.sqrt(e.shared! / maxSongs);
          dash = null;
        }
        paint.color = paint.color.withValues(alpha: paint.color.a * fade);
        _stroke(canvas, curve, paint, dash);
        if (_cue(e.b, {GraphCue.downgraded}) case final c?) {
          canvas.drawPath(
            curve,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round
              ..strokeWidth = paint.strokeWidth + 0.6
              ..color = colors.warn.withValues(
                alpha: (1 - c.progress(now)) * fade,
              ),
          );
        }
      }

      // ── Over the line: plugs, current, radio, packets ──
      if (decoFade > 0 && !musicLine) {
        if (look == EdgeLook.cable || look == EdgeLook.cut) {
          final plugged = _cue(e.b, {GraphCue.plugged});
          var snap = 1.0;
          if (plugged != null) {
            final t = ((now - plugged.start) / 0.42).clamp(0.0, 1.0);
            snap = t < 0.6
                ? 1.6 + (0.9 - 1.6) * (t / 0.6)
                : 0.9 + 0.1 * ((t - 0.6) / 0.4);
          }
          final ta = math.min(0.3, (ra + 9) / len);
          final tb = math.max(0.7, 1 - (rb + 9) / len);
          for (final f in [ta, tb]) {
            _plug(
              canvas,
              at(f),
              dir(f),
              snap,
              look == EdgeLook.cable,
              decoFade,
            );
          }
        }
        if (particles) {
          double run(double frac) => toThem ? frac : 1 - frac;
          switch (look) {
            case EdgeLook.cable:
              final k = moving ? 4 : 1;
              final dur = moving ? flowPace(e.rate) * 0.8 : 2.6;
              for (var i = 0; i < k; i++) {
                final p = at(run(((now + i * dur / k) / dur) % 1));
                canvas.drawCircle(
                  p,
                  moving ? 5.5 : 4.5,
                  Paint()
                    ..color = colors.ok.withValues(alpha: 0.35 * decoFade)
                    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
                );
                canvas.drawCircle(
                  p,
                  moving ? 2.6 : 2,
                  Paint()
                    ..color = GraphColors.spark.withValues(
                      alpha: (moving ? 1 : 0.7) * decoFade,
                    ),
                );
              }
            case EdgeLook.wifi when !moving:
              final arc = Paint()
                ..style = PaintingStyle.stroke
                ..strokeCap = StrokeCap.round
                ..strokeWidth = 1.6
                ..color = colors.ok.withValues(alpha: 0.8 * decoFade);
              for (var i = 0; i < 3; i++) {
                final f = ((now + i * 0.7) / 2.1) % 1;
                canvas
                  ..save()
                  ..translate(at(f).dx, at(f).dy)
                  ..rotate(dir(f))
                  ..drawArc(
                    Rect.fromCircle(center: const Offset(-6, 0), radius: 7),
                    -math.pi / 3,
                    2 * math.pi / 3,
                    false,
                    arc,
                  )
                  ..restore();
              }
            case EdgeLook.ethernet when !moving:
              final p = at((now / 3.4) % 1);
              canvas.drawCircle(
                p,
                5,
                Paint()
                  ..color = colors.ok.withValues(alpha: 0.35 * decoFade)
                  ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
              );
              canvas.drawCircle(
                p,
                3,
                Paint()..color = colors.ok.withValues(alpha: decoFade),
              );
            case EdgeLook.internet when !moving:
              for (var i = 0; i < 3; i++) {
                final f = ((now + i * 0.8) / 2.4) % 1;
                _packet(canvas, at(f), dir(f), GraphColors.blue, decoFade);
              }
            case EdgeLook.relay when !moving:
              // Packets wait a moment at the relay, then go on.
              for (var i = 0; i < 2; i++) {
                final u = ((now + i * 1.6) / 3.2) % 1;
                final f = u < 0.4
                    ? u / 0.4 * 0.5
                    : u < 0.6
                    ? 0.5
                    : 0.5 + (u - 0.6) / 0.4 * 0.5;
                _packet(canvas, at(f), dir(f), GraphColors.violet, decoFade);
              }
            default:
          }
        }
      }

      if (e.path == 'relay') {
        canvas.drawCircle(mid, 4.5, Paint()..color = Tokens.surface);
        canvas.drawCircle(
          mid,
          4.5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = GraphColors.violet,
        );
      }
      if (e.path == 'asleep') {
        _glyph(
          canvas,
          Icons.notifications_none_rounded,
          mid,
          14,
          GraphColors.teal,
        );
      }
      // What moves (not on a cable: its current is the sparks): dashes
      // that run the way things go, faster as more moves.
      if (moving && look != EdgeLook.cable) {
        var i = 0;
        for (final f in e.flows.take(3)) {
          final dur = flowPace(f.rate);
          final dot = Paint()
            ..color = f.what == 'stream' ? colors.accent : GraphColors.teal;
          const gap = 22.0;
          final phase = (still ? 0.0 : (now / dur) % 1) * gap + i * 7;
          for (var t = phase; t < len; t += gap) {
            final p = metric
                .getTangentForOffset(f.toThem ? t : len - t)
                ?.position;
            if (p != null) canvas.drawCircle(p, 2, dot);
          }
          i++;
        }
      }

      // ── Cues on the link ──
      final arrive = _cue(e.b, {
        GraphCue.plugged,
        GraphCue.connected,
        GraphCue.woke,
      });
      if (arrive != null) {
        final p = arrive.progress(now);
        final drawn = math.min(1.0, p / 0.7) * len;
        final alpha = p < 0.7 ? 1.0 : 1 - (p - 0.7) / 0.3;
        final part = metric.extractPath(0, drawn);
        canvas.drawPath(
          part,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 8
            ..color = colors.ok.withValues(alpha: 0.45 * alpha)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
        );
        canvas.drawPath(
          part,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 3.5
            ..color = Colors.white.withValues(alpha: alpha),
        );
        if (arrive.cue == GraphCue.plugged && p > 0.55) {
          _sweep(canvas, metric, (p - 0.55) / 0.45);
        }
      }
      if (_cue(e.b, {GraphCue.upgraded}) case final c?) {
        _sweep(canvas, metric, c.progress(now));
      }
      if (_cue(e.b, {GraphCue.unplugged}) case final c?) {
        final q = (c.progress(now) / 0.6).clamp(0.0, 1.0);
        if (q < 1) {
          final centre = at(0.5);
          final ray = Paint()
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 1.6
            ..color = GraphColors.burst.withValues(alpha: 1 - q);
          final reach = 9 * (0.4 + 1.1 * q);
          for (var i = 0; i < 7; i++) {
            final ang = i * 2 * math.pi / 7 - math.pi / 2;
            canvas.drawLine(
              centre + Offset(math.cos(ang), math.sin(ang)) * reach * 0.3,
              centre + Offset(math.cos(ang), math.sin(ang)) * reach,
              ray,
            );
          }
        }
      }

      final label = edgeLabel(e, n, lens);
      if (label.isNotEmpty && !dim) {
        _text(
          canvas,
          label,
          mid - Offset(0, e.path == 'relay' ? 14 : 10),
          const TextStyle(fontSize: 10.5, color: Tokens.dim),
          halo: true,
        );
      }
    }

    for (final n in model.nodes) {
      final p = pos[n.uid];
      if (p == null) continue;
      final r = _radius(n, maxSongs);
      final self = n.name == selfName && n.isPhone;
      final away = n.state == 'away';
      final ringFaint = lens != GraphLens.sync;
      // A device that just joined grows in.
      final joined = _cue(n.uid, {GraphCue.joined});
      if (joined != null) {
        final g = _ease(joined.progress(now));
        canvas
          ..saveLayer(
            Rect.fromCircle(center: p, radius: r + 160),
            Paint()..color = Colors.black.withValues(alpha: g),
          )
          ..translate(p.dx, p.dy)
          ..scale(0.3 + 0.7 * g)
          ..translate(-p.dx, -p.dy);
      }
      if (_cue(n.uid, {GraphCue.woke, GraphCue.synced}) case final c?) {
        final q = c.progress(now);
        canvas.drawCircle(
          p,
          r * (1 + 1.2 * q),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = (c.cue == GraphCue.woke ? GraphColors.teal : colors.ok)
                .withValues(alpha: 0.8 * (1 - q)),
        );
      }
      // The ring: sync, full when in sync, a gap and amber when behind.
      canvas.drawCircle(
        p,
        r + 4,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = Tokens.borderSubtle,
      );
      final part = n.here
          ? 1.0
          : n.behind == null
          ? 0.0
          : n.behind == 0
          ? 1.0
          : math.max(0.12, 1 / (1 + n.behind! / 150));
      if (part > 0) {
        final c = (n.behind ?? 0) > 0 && !n.here ? colors.warn : colors.ok;
        final synced = _cue(n.uid, {GraphCue.synced});
        final flash = synced == null ? 0.0 : 1 - synced.progress(now);
        canvas.drawArc(
          Rect.fromCircle(center: p, radius: r + 4),
          -math.pi / 2,
          2 * math.pi * part,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5 + 4.5 * flash
            ..strokeCap = StrokeCap.round
            ..color = c.withValues(
              alpha: math.max(ringFaint ? 0.35 : 1, flash),
            ),
        );
      }
      final edgeColor = n.here
          ? GraphColors.blue
          : n.state == 'up'
          ? colors.ok.withValues(alpha: 0.6)
          : n.state == 'asleep'
          ? GraphColors.teal
          : Tokens.border;
      canvas.drawCircle(
        p,
        r,
        Paint()
          ..color = n.here
              ? Color.alphaBlend(
                  GraphColors.blue.withValues(alpha: 0.14),
                  Tokens.surface2,
                )
              : away
              ? Tokens.surface
              : Tokens.surface2,
      );
      canvas.drawCircle(
        p,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = self || n.here ? 2 : 1.5
          ..color = self ? colors.accent : edgeColor,
      );
      _glyph(
        canvas,
        n.isPhone
            ? Icons.smartphone_rounded
            : n.role == 'server'
            ? Icons.dns_rounded
            : Icons.computer_rounded,
        p,
        r * 0.95,
        n.here
            ? GraphColors.blue
            : away
            ? Tokens.textTertiary
            : Tokens.text,
      );
      _text(
        canvas,
        n.name,
        p + Offset(0, r + 16),
        TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: away ? Tokens.dim : Tokens.text,
        ),
        maxWidth: 130,
      );
      final sub = nodeLine(n, model.edgeTo(n.uid), lens, self: self);
      if (sub.isNotEmpty) {
        _text(
          canvas,
          sub,
          p + Offset(0, r + 31),
          const TextStyle(fontSize: 10.5, color: Tokens.dim),
          maxWidth: 130,
        );
      }
      if (lens == GraphLens.music && (n.onlyHere ?? 0) > 0) {
        final t = '${compactCount(n.onlyHere!)} only here';
        final tp = _layout(
          t,
          const TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            color: Color(0xFF151200),
          ),
        );
        final rect = Rect.fromLTWH(
          p.dx + r * 0.4,
          p.dy - r - 12,
          tp.width + 10,
          16,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(8)),
          Paint()..color = colors.accent,
        );
        tp.paint(canvas, rect.topLeft + Offset(5, (16 - tp.height) / 2));
      }
      if (joined != null) canvas.restore();
    }
    if (stale) canvas.restore();
  }

  /// A plug at [at], pointing along the cord.
  void _plug(
    Canvas c,
    Offset at,
    double angle,
    double scale,
    bool live,
    double alpha,
  ) {
    c
      ..save()
      ..translate(at.dx, at.dy)
      ..rotate(angle)
      ..scale(scale);
    final body = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-6, -4.5, 12, 9),
      const Radius.circular(2.5),
    );
    c.drawRRect(
      body,
      Paint()..color = Tokens.surface2.withValues(alpha: alpha),
    );
    c.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = (live ? colors.ok.withValues(alpha: 0.7) : Tokens.border)
            .withValues(alpha: (live ? 0.7 : 1) * alpha),
    );
    final pin = Paint()
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round
      ..color = Tokens.dim.withValues(alpha: alpha);
    c
      ..drawLine(const Offset(-2, -2.2), const Offset(-2, 2.2), pin)
      ..drawLine(const Offset(2, -2.2), const Offset(2, 2.2), pin)
      ..restore();
  }

  static void _packet(
    Canvas c,
    Offset at,
    double angle,
    Color color,
    double a,
  ) {
    c
      ..save()
      ..translate(at.dx, at.dy)
      ..rotate(angle)
      ..drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(-3, -2, 6, 4),
          const Radius.circular(1),
        ),
        Paint()..color = color.withValues(alpha: 0.9 * a),
      )
      ..restore();
  }

  /// A bright band running the length of the link, [q] of the way along.
  void _sweep(Canvas c, PathMetric m, double q) {
    final head = q * 1.18 * m.length;
    final tail = head - 0.18 * m.length;
    final from = tail.clamp(0.0, m.length), to = head.clamp(0.0, m.length);
    if (to <= from) return;
    c.drawPath(
      m.extractPath(from, to),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 5
        ..color = Color.lerp(
          Colors.white,
          colors.ok,
          0.2,
        )!.withValues(alpha: 0.9),
    );
  }

  static void _stroke(Canvas c, Path p, Paint paint, List<double>? dash) {
    if (dash == null) return c.drawPath(p, paint);
    for (final m in p.computeMetrics()) {
      var t = 0.0, on = true, i = 0;
      while (t < m.length) {
        final len = dash[i % dash.length];
        if (on) {
          c.drawPath(m.extractPath(t, math.min(t + len, m.length)), paint);
        }
        t += len;
        on = !on;
        i++;
      }
    }
  }

  static TextPainter _layout(String s, TextStyle style, {double? maxWidth}) =>
      TextPainter(
        text: TextSpan(text: s, style: style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: maxWidth ?? double.infinity);

  static void _text(
    Canvas c,
    String s,
    Offset centre,
    TextStyle style, {
    double? maxWidth,
    bool halo = false,
  }) {
    final tp = _layout(s, style, maxWidth: maxWidth);
    final at = centre - Offset(tp.width / 2, tp.height / 2);
    if (halo) {
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(at.dx - 4, at.dy - 1, tp.width + 8, tp.height + 2),
          const Radius.circular(6),
        ),
        Paint()..color = Tokens.surface.withValues(alpha: 0.85),
      );
    }
    tp.paint(c, at);
  }

  static void _glyph(
    Canvas c,
    IconData i,
    Offset centre,
    double size,
    Color color,
  ) {
    final tp = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(i.codePoint),
        style: TextStyle(
          fontSize: size,
          fontFamily: i.fontFamily,
          package: i.fontPackage,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, centre - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(HouseholdPainter old) =>
      old.model != model ||
      old.lens != lens ||
      old.selfName != selfName ||
      old.stale != stale ||
      old.still != still;
}
