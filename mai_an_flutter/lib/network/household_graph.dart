import 'dart:math' as math;

import 'package:flutter/material.dart';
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
  });
  final String a, b, path;
  final double? rttMs, rate;
  final String? relay;
  final List<GFlow> flows;
  final int? shared;
}

/// A [graph] JSON read; null when it has no node.
class HouseholdModel {
  HouseholdModel(this.here, this.nodes, this.edges);
  final String here;
  final List<GNode> nodes;
  final List<GEdge> edges;

  static HouseholdModel? parse(Object? json) {
    if (json is! Map) return null;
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
    return HouseholdModel(here, nodes, edges);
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

class HouseholdGraph extends StatefulWidget {
  const HouseholdGraph({
    super.key,
    required this.model,
    this.selfName,
    this.useComputer,
    this.height = 250,
  });

  final HouseholdModel model;

  /// This phone's name: its node is marked.
  final String? selfName;

  /// Moving to the computer [uid], when this phone may (null: it can't).
  final VoidCallback? Function(String uid)? useComputer;

  final double height;

  @override
  State<HouseholdGraph> createState() => _HouseholdGraphState();
}

class _HouseholdGraphState extends State<HouseholdGraph>
    with SingleTickerProviderStateMixin {
  GraphLens lens = GraphLens.links;
  late final AnimationController _flow = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(HouseholdGraph old) {
    super.didUpdateWidget(old);
    _sync();
  }

  /// Particles tick only while something moves.
  void _sync() {
    final moving = widget.model.moving;
    if (moving && !_flow.isAnimating) {
      _flow.repeat();
    } else if (!moving && _flow.isAnimating) {
      _flow.stop();
    }
  }

  @override
  void dispose() {
    _flow.dispose();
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
            onSelectionChanged: (s) => setState(() => lens = s.first),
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
                      flow: _flow,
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
}

class HouseholdPainter extends CustomPainter {
  HouseholdPainter({
    required this.model,
    required this.lens,
    required this.colors,
    required this.flow,
    this.selfName,
  }) : super(repaint: flow);

  final HouseholdModel model;
  final GraphLens lens;
  final String? selfName;
  final GraphColors colors;
  final Animation<double> flow;

  @override
  void paint(Canvas canvas, Size size) {
    final pos = layoutHousehold(model, size);
    final maxSongs = model.nodes.fold<int>(
      1,
      (m, n) => math.max(m, n.songs ?? 0),
    );
    final byUid = {for (final n in model.nodes) n.uid: n};

    for (final e in model.edges) {
      final a = pos[e.a], b = pos[e.b], n = byUid[e.b];
      if (a == null || b == null || n == null) continue;
      final (curve, mid) = _curve(a, b, e.path == 'relay');
      final moving = e.flows.isNotEmpty;
      final dim = lens == GraphLens.activity && !moving;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      List<double>? dash;
      switch (e.path) {
        case 'cable':
          paint
            ..color = colors.ok
            ..strokeWidth = 4.5;
        case 'lan':
          paint
            ..color = colors.ok
            ..strokeWidth = 2.2;
        case 'direct':
          paint
            ..color = GraphColors.blue
            ..strokeWidth = 2;
          dash = [7, 5];
        case 'relay':
          paint
            ..color = GraphColors.violet
            ..strokeWidth = 2.4;
          dash = [0.5, 5];
        case 'asleep':
          paint
            ..color = GraphColors.teal.withValues(alpha: 0.5)
            ..strokeWidth = 1.4;
          dash = [2, 6];
        default:
          paint
            ..color = Tokens.border
            ..strokeWidth = 1;
      }
      if (lens == GraphLens.music && e.shared != null) {
        paint
          ..color = GraphColors.blue.withValues(alpha: 0.8)
          ..strokeWidth = 1.5 + 6 * math.sqrt(e.shared! / maxSongs);
        dash = null;
      }
      if (dim) paint.color = paint.color.withValues(alpha: 0.18);
      if (lens == GraphLens.sync) {
        paint.color = paint.color.withValues(alpha: 0.55);
      }
      _stroke(canvas, curve, paint, dash);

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
      // Particles: the dashes' phase runs with [flow], in the direction
      // things move, faster as more moves.
      if (moving) {
        for (final m in curve.computeMetrics()) {
          var i = 0;
          for (final f in e.flows.take(3)) {
            final speed =
                (math.log(math.max(1, (f.rate ?? 1e4) / 1e4)) /
                            math.ln10 *
                            0.75 +
                        1)
                    .clamp(0.4, 3.5);
            final dot = Paint()
              ..color = f.what == 'stream' ? colors.accent : GraphColors.teal;
            const gap = 22.0;
            final phase = ((flow.value * speed) % 1) * gap + i * 7;
            for (var t = phase; t < m.length; t += gap) {
              final at = f.toThem ? t : m.length - t;
              final p = m.getTangentForOffset(at)?.position;
              if (p != null) canvas.drawCircle(p, 2, dot);
            }
            i++;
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
        canvas.drawArc(
          Rect.fromCircle(center: p, radius: r + 4),
          -math.pi / 2,
          2 * math.pi * part,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..strokeCap = StrokeCap.round
            ..color = c.withValues(alpha: ringFaint ? 0.35 : 1),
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
    }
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
      old.model != model || old.lens != lens || old.selfName != selfName;
}
