import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PathMetric, Tangent;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:mai_an_core/catalogue.dart'
    show
        EdgeLook,
        GraphCue,
        GraphLayout,
        flowPace,
        graphCues,
        layoutGraph,
        withLooks;
import 'package:mai_an_core/formats.dart'
    show FormatProfile, parseDeviceKeepFormat;

import '../library/grey_actions.dart' show sizeLabel;
import '../library/library_dialogs.dart' show confirmDelete;
import '../ui/frost.dart' show showFrostedSheet;
import '../ui/tokens.dart';

/// The household as a graph on the phone (5.1 N6): the model the computer
/// serves as `graph` in `/api/v1/network` (core's `NetworkGraph`), drawn
/// with a [CustomPainter] the way the Companion's page draws it in SVG.
/// The computer this phone is connected to is in the middle (the model is
/// its view: it knows its own links); this phone is marked.

/// What the graph shows (5.3 round 2): how each device is reached, and
/// what it holds. Sync and activity are drawn on every lens (beads, the
/// amber "behind" badge), so they need none of their own.
enum GraphLens {
  links('Connections', Icons.hub_outlined),
  music('Music', Icons.library_music_outlined);

  const GraphLens(this.label, this.icon);
  final String label;
  final IconData icon;

  /// A lens kept by name; one no longer offered ('sync', 'activity') is
  /// Connections.
  static GraphLens parse(String? name) =>
      values.asNameMap()[name] ?? GraphLens.links;
}

class GFlow {
  GFlow({required this.what, required this.toThem, this.rate, this.label});
  final String what;
  final bool toThem;
  final double? rate;
  final String? label;

  /// The library syncing over the link (either way: beads both ways).
  bool get sync => what == 'sync';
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
    this.hideSeen,
    this.keepFormat = FormatProfile.original,
  });
  final String uid, name, role, state;
  final bool here, wakeable;
  final DateTime? seen, syncedAt;
  final int? songs, onlyHere, behind;
  final int? hideSeen;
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
    this.how,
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

  /// How the tunnel reached it, in one plain line (5.3 direct first).
  final String? how;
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

  static HouseholdModel? parse(Object? source, {String? wiredPhone}) {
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
            hideSeen: n(x['hide_seen']),
            keepFormat: parseDeviceKeepFormat(x['keep_format']),
          ),
    ];
    if (nodes.isEmpty) return null;
    // The Mac sees a LAN socket for USB Personal Hotspot. Use the local
    // NWPath hint only for this phone's edge, never to select a route.
    if (wiredPhone != null && wiredPhone.isNotEmpty) {
      final matches = nodes.where((n) => n.isPhone && n.name == wiredPhone);
      if (matches.length == 1) {
        final uid = matches.single.uid;
        json = {
          ...json,
          'edges': [
            for (final edge in (json['edges'] as List?) ?? const [])
              if (edge is Map &&
                  edge['b'] == uid &&
                  edge['a'] == json['here'] &&
                  edge['path'] == 'lan')
                {
                  ...edge.cast<String, Object?>(),
                  'path': 'cable',
                  'look': 'cable',
                }
              else
                edge,
          ],
        };
      }
    }
    final edges = [
      for (final x in (json['edges'] as List?) ?? const [])
        if (x is Map && x['a'] is String && x['b'] is String)
          GEdge(
            a: x['a'] as String,
            b: x['b'] as String,
            path: '${x['path'] ?? 'none'}',
            rttMs: d(x['rtt_ms']),
            relay: x['relay'] as String?,
            how: x['how'] as String?,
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

  /// Where each device sits in a box of [size]: core's [layoutGraph], the
  /// same layout the Companion draws (kept until the size changes).
  GraphLayout layout(Size size) {
    final l = _laid;
    if (l != null && l.w == size.width && l.h == size.height) return l;
    return _laid = layoutGraph(
      raw,
      w: size.width,
      h: size.height,
      radius: 19,
      label: 32,
      labelWidth: 92,
      pad: 8,
    );
  }

  GraphLayout? _laid;

  /// The same household with the library syncing on the link to [uid]
  /// (this phone's own round, which the computer may not report yet).
  HouseholdModel syncingWith(String uid) {
    if (edgeTo(uid)?.flows.any((f) => f.sync) ?? true) return this;
    final m = HouseholdModel(here, nodes, [
      for (final e in edges)
        if (e.b != uid)
          e
        else
          GEdge(
            a: e.a,
            b: e.b,
            path: e.path,
            rttMs: e.rttMs,
            relay: e.relay,
            how: e.how,
            rate: e.rate,
            shared: e.shared,
            look: e.look,
            was: e.was,
            flows: [
              ...e.flows,
              GFlow(what: 'sync', toThem: false),
            ],
          ),
    ], raw);
    m._laid = _laid;
    return m;
  }
}

/// How tall the graph is for [count] devices: room to breathe as more join.
double graphHeight(int count) => count <= 4
    ? 250
    : count <= 7
    ? 290
    : 330;

/// A name as a node shows it: 14 characters at most.
/// A computer's network suffix (`.local`) goes first: it says nothing.
String shortName(String s) {
  s = s.replaceFirst(RegExp(r'\.(local|lan|home)$', caseSensitive: false), '');
  return s.runes.length <= 14
      ? s
      : '${String.fromCharCodes(s.runes.take(13))}…';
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

/// The second line under a device: only when something is happening
/// (Connections) or what it holds (Music); its state is in its look and
/// its sheet.
String nodeLine(GNode n, GEdge? e, GraphLens lens) {
  switch (lens) {
    case GraphLens.music:
      return n.songs == null ? '' : '${compactCount(n.songs!)} songs';
    case GraphLens.links:
      final f = e?.flows ?? const <GFlow>[];
      if (f.any((x) => x.sync)) return 'Syncing…';
      if (f.any((x) => x.what == 'stream')) return 'Streaming';
      return f.isEmpty ? '' : 'Sending';
  }
}

/// A device's state in words: its sheet's chip, and what is read aloud.
String nodeStatus(GNode n, {bool self = false}) {
  if (self) return 'This phone';
  if (n.here) return 'Connected';
  if (n.state == 'up') return 'Online';
  if (n.state == 'asleep') return 'Asleep · can be woken';
  return n.seen != null ? 'Seen ${_ago(n.seen!)}' : 'Not seen yet';
}

String edgeLabel(GEdge e, GNode n, GraphLens lens) {
  switch (lens) {
    case GraphLens.music:
      return e.shared == null ? '' : '${compactCount(e.shared!)} shared';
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

IconData lookIcon(EdgeLook l) => switch (l) {
  EdgeLook.cable => Icons.usb_rounded,
  EdgeLook.wifi => Icons.wifi_rounded,
  EdgeLook.ethernet => Icons.lan_outlined,
  EdgeLook.internet => Icons.public_rounded,
  EdgeLook.relay => Icons.cloud_outlined,
  EdgeLook.asleep => Icons.bedtime_outlined,
  EdgeLook.cut => Icons.usb_off_rounded,
  _ => Icons.link_off_rounded,
};

/// Where each node sits in [size] (core's layout).
Map<String, Offset> layoutHousehold(HouseholdModel g, Size size) => {
  for (final e in g.layout(size).places.entries)
    e.key: Offset(e.value.x, e.value.y),
};

/// The edge's curve: bowed by the layout ([bend], a share of its length,
/// so many spokes fan out), and outwards through its relay.
(Path, Offset mid) _curve(
  Offset a,
  Offset b, {
  bool relay = false,
  double bend = 0,
}) {
  final m = (a + b) / 2;
  final len = math.max(1.0, (b - a).distance);
  final nx = -(b.dy - a.dy) / len, ny = (b.dx - a.dx) / len;
  final out = ny > 0 ? -1.0 : 1.0;
  final off = (relay ? 30.0 * out : 0.0) + bend * len;
  final ctl = m + Offset(nx * off, ny * off);
  final p = Path()
    ..moveTo(a.dx, a.dy)
    ..quadraticBezierTo(ctl.dx, ctl.dy, b.dx, b.dy);
  return (p, (a + ctl * 2 + b) / 4);
}

/// What a tap at [at] hits: a node's uid, or an edge's (its far end's)
/// uid as `edge:<uid>`, or null.
String? hitHousehold(HouseholdModel g, Size size, Offset at) {
  final places = g.layout(size).places;
  for (final n in g.nodes) {
    final p = places[n.uid];
    if (p != null &&
        (Offset(p.x, p.y) - at).distance <= math.max(22, p.r + 10)) {
      return n.uid;
    }
  }
  for (final e in g.edges) {
    final a = places[e.a], b = places[e.b];
    if (a == null || b == null) continue;
    final (path, _) = _curve(
      Offset(a.x, a.y),
      Offset(b.x, b.y),
      relay: e.path == 'relay',
      bend: b.bend,
    );
    for (final m in path.computeMetrics()) {
      for (var t = 0.0; t <= m.length; t += 6) {
        final p = m.getTangentForOffset(t)?.position;
        if (p != null && (p - at).distance < 14) return 'edge:${e.b}';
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
    this.selfUid,
    this.onHide,
    this.useComputer,
    this.height,
    this.stale = false,
    this.initialLens,
    this.onLens,
    this.syncing,
  });

  final HouseholdModel model;

  /// This phone's name: its node is marked.
  final String? selfName;
  final String? selfUid;
  final ValueChanged<GNode>? onHide;

  /// Moving to the computer [uid], when this phone may (null: it can't).
  final VoidCallback? Function(String uid)? useComputer;

  /// Null: by how many devices there are ([graphHeight]).
  final double? height;

  /// The household as it was when the link went: dimmed, nothing ambient.
  final bool stale;

  /// The lens last picked (its name), and where a new pick is kept.
  final String? initialLens;
  final ValueChanged<String>? onLens;

  /// This phone's own library sync: while a round is on, beads run on its
  /// link to the computer.
  final ValueListenable<bool>? syncing;

  @override
  State<HouseholdGraph> createState() => _HouseholdGraphState();
}

class _HouseholdGraphState extends State<HouseholdGraph>
    with SingleTickerProviderStateMixin {
  late GraphLens lens = GraphLens.parse(widget.initialLens);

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

  /// The device or link whose sheet is open: its link's words show even
  /// when the graph is crowded.
  String? _picked;

  /// A sync round shows for a moment at least, however quick it was:
  /// [_held] until [_hold] runs out.
  bool _held = false;
  Timer? _hold;

  double get _now => _base + _run;

  @override
  void initState() {
    super.initState();
    widget.syncing?.addListener(_onSyncing);
  }

  void _onSyncing() {
    if (!mounted) return;
    if (widget.syncing!.value) {
      _held = true;
      _hold?.cancel();
      _hold = Timer(const Duration(milliseconds: 2500), () {
        _held = false;
        if (mounted) setState(_sync);
      });
    }
    setState(_sync);
  }

  bool get _syncingNow =>
      !widget.stale && ((widget.syncing?.value ?? false) || _held);

  /// The model as drawn: with this phone's own sync on its link.
  HouseholdModel get _shown {
    final m = widget.model;
    if (!_syncingNow) return m;
    final me = m.nodes.where((n) => !n.here && _isSelf(n)).firstOrNull;
    return me == null ? m : m.syncingWith(me.uid);
  }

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
    if (!identical(old.syncing, widget.syncing)) {
      old.syncing?.removeListener(_onSyncing);
      widget.syncing?.addListener(_onSyncing);
    }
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
          _shown.moving ||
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
    widget.syncing?.removeListener(_onSyncing);
    _hold?.cancel();
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = GraphColors(
      tones: context.tones,
      ok: context.success,
      warn: context.warning,
      accent: Theme.of(context).colorScheme.primary,
    );
    final model = _shown;
    final height = widget.height ?? graphHeight(model.nodes.length);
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
                  icon: Icon(l.icon, size: 16),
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
        AnimatedContainer(
          duration: _still ? Duration.zero : const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
          height: height,
          child: LayoutBuilder(
            builder: (context, box) {
              final size = Size(box.maxWidth, box.maxHeight);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) => _tap(model, size, d.localPosition),
                onLongPressStart: (d) => _tap(model, size, d.localPosition),
                child: Semantics(
                  label: _describe(),
                  child: CustomPaint(
                    size: size,
                    painter: HouseholdPainter(
                      model: model,
                      lens: lens,
                      selfName: widget.selfName,
                      selfUid: widget.selfUid,
                      colors: colors,
                      time: _time,
                      cues: _cues,
                      stale: widget.stale,
                      still: _still,
                      picked: _picked,
                      font: Theme.of(context).textTheme.bodyMedium?.fontFamily,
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

  bool _isSelf(GNode n) =>
      n.isPhone &&
      (widget.selfUid == null
          ? n.name == widget.selfName
          : n.uid == widget.selfUid);

  String _describe() => [
    if (widget.stale) 'As last seen',
    for (final n in widget.model.nodes)
      '${n.name}: ${nodeStatus(n, self: _isSelf(n))}',
  ].join('. ');

  void _tap(HouseholdModel g, Size size, Offset at) {
    final hit = hitHousehold(g, size, at);
    if (hit == null) return;
    final uid = hit.startsWith('edge:') ? hit.substring(5) : hit;
    final n = g.nodes.where((x) => x.uid == uid).firstOrNull;
    if (n == null) return;
    final e = g.edgeTo(uid);
    if (hit.startsWith('edge:')) {
      if (e != null) _edgeSheet(e, n);
    } else {
      _nodeSheet(n, e);
    }
  }

  (String, Color) _statusOf(GNode n) {
    final self = _isSelf(n);
    final s = nodeStatus(n, self: self);
    if (n.here) return (s, GraphColors.blue);
    if (self) return (s, Theme.of(context).colorScheme.primary);
    return switch (n.state) {
      'up' => (s, context.success),
      'asleep' => (s, GraphColors.teal),
      _ => (s, context.tones.dim),
    };
  }

  Color _lookColor(EdgeLook l) => switch (l) {
    EdgeLook.cable || EdgeLook.wifi || EdgeLook.ethernet => context.success,
    EdgeLook.internet => GraphColors.blue,
    EdgeLook.relay => GraphColors.violet,
    EdgeLook.asleep => GraphColors.teal,
    EdgeLook.cut => context.warning,
    _ => context.tones.dim,
  };

  String _flowLine(GFlow f, GNode n) => f.sync
      ? 'Syncing the library with ${n.name}'
      : '${f.what == 'stream' ? 'Streaming' : 'Sending'}'
            '${f.label != null ? ' “${f.label}”' : ''}'
            ' ${f.toThem ? 'to' : 'from'} ${n.name}'
            '${f.rate != null ? ' · ${rateText(f.rate)}' : ''}';

  IconData _flowIcon(GFlow f) => f.sync
      ? Icons.sync_rounded
      : f.what == 'stream'
      ? Icons.graphic_eq_rounded
      : Icons.swap_vert_rounded;

  void _nodeSheet(GNode n, GEdge? e) {
    final (status, tone) = _statusOf(n);
    final use = n.isPhone || n.here ? null : widget.useComputer?.call(n.uid);
    final hide = widget.onHide;
    final stamp = n.hideSeen;
    final canHide =
        hide != null &&
        stamp != null &&
        !widget.stale &&
        widget.selfUid?.isNotEmpty == true &&
        !_isSelf(n) &&
        n.isPhone &&
        !n.here &&
        n.state == 'away' &&
        !n.wakeable &&
        e != null &&
        e.path == 'none' &&
        e.flows.isEmpty;
    _sheet(
      pick: n.uid,
      icon: n.isPhone
          ? Icons.smartphone_rounded
          : n.role == 'server'
          ? Icons.dns_rounded
          : Icons.computer_rounded,
      title: n.name,
      status: status,
      tone: tone,
      facts: [
        if (n.here)
          (Icons.link_rounded, 'The computer this phone is connected to'),
        if (e != null)
          (
            lookIcon(e.look),
            [
              pathWord(e.path, computer: !n.isPhone),
              msText(e.rttMs),
            ].where((s) => s.isNotEmpty).join(' · '),
          ),
        if (n.songs != null)
          (
            Icons.library_music_outlined,
            '${compactCount(n.songs!)} songs'
                '${(n.onlyHere ?? 0) > 0 ? ', ${compactCount(n.onlyHere!)} only here' : ''}',
          ),
        (
          Icons.high_quality_outlined,
          'Keeps files as: ${n.keepFormat.shortLabel}',
        ),
        if (!n.here && n.behind != null)
          (
            Icons.sync_rounded,
            n.behind == 0
                ? 'In sync'
                : '${compactCount(n.behind!)} changes behind',
          ),
        if (n.syncedAt != null && !n.here)
          (Icons.history_rounded, 'Synced ${_ago(n.syncedAt!)}'),
        for (final f in e?.flows ?? const <GFlow>[])
          (_flowIcon(f), _flowLine(f, n)),
      ],
      action: canHide
          ? (
              'Hide from Hub',
              Icons.visibility_off_outlined,
              () async {
                final day = MaterialLocalizations.of(
                  context,
                ).formatMediumDate(DateTime.fromMillisecondsSinceEpoch(stamp));
                final ok = await confirmDelete(
                  context,
                  title: 'Hide ${n.name}?',
                  message:
                      'Last seen $day · ID ${n.uid}'
                      '${(n.songs ?? 0) > 0 ? ' · ${n.songs} songs on it' : ''}'
                      '\n\n'
                      'It leaves the connected computer’s Hub and phones viewing '
                      'it. Pairing and music stay as they are, and it comes back '
                      'when it checks in again. If you lost it, remove it from '
                      'the household on the computer instead.',
                  confirmLabel: 'Hide from Hub',
                );
                if (ok && mounted) hide(n);
              },
            )
          : use == null
          ? null
          : ('Use this computer', Icons.swap_horiz_rounded, use),
    );
  }

  void _edgeSheet(GEdge e, GNode n) {
    final status = [
      pathWord(e.path, computer: !n.isPhone),
      msText(e.rttMs),
    ].where((s) => s.isNotEmpty).join(' · ');
    _sheet(
      pick: e.b,
      icon: lookIcon(e.look),
      title: 'Link to ${n.name}',
      status: status,
      tone: _lookColor(e.look),
      facts: [
        if (e.look == EdgeLook.cut)
          (Icons.power_off_rounded, 'The cable was unplugged'),
        if (e.relay != null)
          (Icons.cloud_outlined, 'Relay: ${relayPlace(e.relay)} (${e.relay})'),
        if (e.how case final how?) (Icons.route_rounded, how),
        if (e.rate != null && e.rate! > 0)
          (Icons.speed_rounded, rateText(e.rate)),
        for (final f in e.flows) (_flowIcon(f), _flowLine(f, n)),
        if (e.shared != null)
          (
            Icons.library_music_outlined,
            '${compactCount(e.shared!)} songs on both',
          ),
      ],
    );
  }

  /// A device's or a link's sheet, in the app's frosted glass: a tinted
  /// tile, the name, a chip with its state, then a row per fact.
  void _sheet({
    required String pick,
    required IconData icon,
    required String title,
    required String status,
    required Color tone,
    required List<(IconData, String)> facts,
    (String, IconData, VoidCallback)? action,
  }) {
    setState(() => _picked = pick);
    showFrostedSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: tone.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: tone.withValues(alpha: 0.45)),
                    ),
                    child: Icon(icon, color: tone, size: 24),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: tone.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            status,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: tone,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              for (final (i, t) in facts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(i, size: 18, color: context.tones.dim),
                      const SizedBox(width: 14),
                      Expanded(child: Text(t)),
                    ],
                  ),
                ),
              if (action case (final label, final ic, final run)) ...[
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.pop(context);
                    run();
                  },
                  icon: Icon(ic, size: 18),
                  label: Text(label),
                ),
              ],
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      if (mounted) setState(() => _picked = null);
    });
  }
}

class GraphColors {
  const GraphColors({
    this.tones = SurfaceTones.dark,
    required this.ok,
    required this.warn,
    required this.accent,
  });
  final SurfaceTones tones;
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
    this.selfUid,
    this.stale = false,
    this.still = false,
    this.picked,
    this.font,
  }) : super(repaint: time);

  final HouseholdModel model;
  final GraphLens lens;
  final String? selfName;
  final String? selfUid;
  final GraphColors colors;
  final ValueListenable<double> time;
  final List<LiveCue> cues;
  final bool stale, still;

  /// The device whose sheet is open: its link's words always show.
  final String? picked;

  /// The app's font, for the words drawn on the graph.
  final String? font;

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
    final laid = model.layout(size);
    final places = laid.places;
    final crowded = laid.crowded;
    // Strokes thin a little as the household grows.
    final thin = 0.7 + 0.3 * laid.scale;
    final maxSongs = model.nodes.fold<int>(
      1,
      (m, n) => math.max(m, n.songs ?? 0),
    );
    final byUid = {for (final n in model.nodes) n.uid: n};
    final particles = !still && !stale;
    // A device that just joined slides out from the middle.
    final centre = places[model.here] == null
        ? size.center(Offset.zero)
        : Offset(places[model.here]!.x, places[model.here]!.y);
    double grown(String uid) {
      final j = _cue(uid, {GraphCue.joined});
      return j == null ? 1 : _ease(j.progress(now));
    }

    final pos = <String, Offset>{
      for (final e in places.entries)
        e.key: Offset.lerp(centre, Offset(e.value.x, e.value.y), grown(e.key))!,
    };
    double radius(String uid) => places[uid]?.r ?? 18;

    for (final e in model.edges) {
      final a = pos[e.a], b = pos[e.b], n = byUid[e.b];
      if (a == null || b == null || n == null) continue;
      final (full, mid) = _curve(
        a,
        b,
        relay: e.path == 'relay',
        bend: places[e.b]?.bend ?? 0,
      );
      // A new link draws itself out from the middle.
      final grow = grown(e.b);
      final curve = grow < 1
          ? (full.computeMetrics().firstOrNull?.extractPath(
                  0,
                  grow * full.computeMetrics().first.length,
                ) ??
                full)
          : full;
      final metric = full.computeMetrics().firstOrNull;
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
      final syncing = e.flows.any((f) => f.sync);
      const fade = 1.0;
      final decoFade = grow < 1
          ? 0.0
          : lens == GraphLens.music
          ? 0.35
          : 1.0;
      final look = e.look;
      final musicLine = lens == GraphLens.music && e.shared != null;
      final toThem = e.flows.isEmpty || e.flows.first.toThem;
      final ra = radius(e.a), rb = radius(e.b);

      // ── Under the line: the cord, or the halves of a cut / lost link ──
      if (look == EdgeLook.cable && !musicLine) {
        canvas.drawPath(
          curve,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 9 * thin
            ..color = Color.alphaBlend(
              colors.ok.withValues(alpha: 0.30),
              colors.tones.surface2,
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
              colors.tones.dim.withValues(alpha: 0.35),
              colors.tones.surface2,
            ).withValues(alpha: fade * flick);
        } else {
          paint
            ..strokeWidth = 1.4
            ..color = colors.tones.border.withValues(alpha: fade * flick);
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
              ..color = colors.tones.border
              ..strokeWidth = 1;
        }
        if (musicLine) {
          paint
            ..color = GraphColors.blue.withValues(alpha: 0.8)
            ..strokeWidth = 1.5 + 6 * math.sqrt(e.shared! / maxSongs);
          dash = null;
        }
        paint.strokeWidth *= thin;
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
        canvas.drawCircle(mid, 4.5, Paint()..color = colors.tones.surface);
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
      if (syncing && particles && grow >= 1) {
        // The library syncing: green beads both ways.
        for (var i = 0; i < 6; i++) {
          final back = i.isOdd;
          final u = ((now + (i ~/ 2) * 0.6 + (back ? 0.3 : 0)) / 1.8) % 1;
          final p = at(back ? 1 - u : u);
          final edgeFade = math.min(1.0, math.min(u, 1 - u) * 6);
          canvas.drawCircle(
            p,
            4.6,
            Paint()
              ..color = colors.ok.withValues(alpha: 0.35 * edgeFade)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
          );
          canvas.drawCircle(
            p,
            2.4,
            Paint()
              ..color =
                  (back
                          ? Color.lerp(colors.ok, Colors.white, 0.45)!
                          : colors.ok)
                      .withValues(alpha: edgeFade),
          );
        }
      }
      if (moving && look != EdgeLook.cable) {
        var i = 0;
        for (final f in e.flows.where((f) => !f.sync).take(3)) {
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
      // The words fit between the two devices, cut short if need be, so
      // they never run over a device or its name (none when too tight).
      var room = (b - a).distance - radius(e.a) - radius(e.b) - 14;
      var at0 = mid - Offset(0, e.path == 'relay' ? 14 : 10);
      // An upright link: beside it, below the name of the upper device.
      if ((b.dy - a.dy).abs() > (b.dx - a.dx).abs() * 1.2) {
        final (up, low) = a.dy < b.dy ? (e.a, e.b) : (e.b, e.a);
        final hasSub =
            byUid[up] != null &&
            nodeLine(byUid[up]!, model.edgeTo(up), lens).isNotEmpty;
        final top = pos[up]!.dy + radius(up) + (hasSub ? 36 : 22);
        final bottom = pos[low]!.dy - radius(low) - 3;
        final right = mid.dx < size.width * 0.6;
        room = bottom - top < 14
            ? 0
            : (right ? size.width - mid.dx : mid.dx) - 22;
        final w = math.min(
          room,
          _layout(label, TextStyle(fontSize: 10.5, fontFamily: font)).width,
        );
        at0 = Offset(
          mid.dx + (right ? 1 : -1) * (w / 2 + 14),
          (top + bottom) / 2,
        );
      }
      if (label.isNotEmpty &&
          grow >= 1 &&
          room >= 32 &&
          (!crowded || picked == e.b)) {
        _text(
          canvas,
          label,
          at0,
          TextStyle(fontSize: 10.5, color: colors.tones.dim),
          maxWidth: room,
          halo: true,
        );
      }
    }

    for (final n in model.nodes) {
      final p = pos[n.uid];
      if (p == null) continue;
      final r = radius(n.uid);
      final self =
          n.isPhone &&
          (selfUid == null ? n.name == selfName : n.uid == selfUid);
      final away = n.state == 'away';
      final link = model.edgeTo(n.uid);
      final busy = link?.flows.any((f) => f.sync) ?? false;
      // A device that just joined fades and grows in as it slides out.
      final g = grown(n.uid);
      if (g < 1) {
        canvas
          ..saveLayer(
            Rect.fromCircle(center: p, radius: r + 160),
            Paint()..color = Colors.black.withValues(alpha: g),
          )
          ..translate(p.dx, p.dy)
          ..scale(0.5 + 0.5 * g)
          ..translate(-p.dx, -p.dy);
      }
      if (_cue(n.uid, {GraphCue.woke, GraphCue.synced}) case final c?) {
        // A ripple: woken, or just synced.
        final q = c.progress(now);
        for (final lag in const [0.0, 0.25]) {
          final k = ((q - lag) / (1 - lag)).clamp(0.0, 1.0);
          if (k <= 0) continue;
          canvas.drawCircle(
            p,
            r * (1 + 1.3 * _ease(k)),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = (c.cue == GraphCue.woke ? GraphColors.teal : colors.ok)
                  .withValues(alpha: 0.8 * (1 - k)),
          );
        }
      }
      if (busy && !still && !stale) {
        // Syncing: a soft glow that breathes.
        final b = 0.5 + 0.5 * math.sin(2 * math.pi * now / 1.6);
        canvas.drawCircle(
          p,
          r + 5,
          Paint()
            ..color = colors.ok.withValues(alpha: 0.16 + 0.16 * b)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }
      final edgeColor = n.here
          ? GraphColors.blue
          : n.state == 'up'
          ? colors.ok.withValues(alpha: 0.6)
          : n.state == 'asleep'
          ? GraphColors.teal
          : colors.tones.border;
      canvas.drawCircle(
        p,
        r,
        Paint()
          ..color = n.here
              ? Color.alphaBlend(
                  GraphColors.blue.withValues(alpha: 0.14),
                  colors.tones.surface2,
                )
              : away
              ? colors.tones.surface
              : colors.tones.surface2,
      );
      final outline = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = self || n.here ? 2 : 1.5
        ..color = self ? colors.accent : edgeColor;
      _stroke(
        canvas,
        Path()..addOval(Rect.fromCircle(center: p, radius: r)),
        outline,
        n.state == 'asleep' && !n.here ? const [3, 3] : null,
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
            ? colors.tones.textTertiary
            : colors.tones.text,
      );
      final small = laid.scale < 1;
      _text(
        canvas,
        shortName(n.name),
        p + Offset(0, r + 13),
        TextStyle(
          fontSize: small ? 11 : 12,
          fontWeight: FontWeight.w600,
          color: away ? colors.tones.dim : colors.tones.text,
        ),
        maxWidth: 110,
      );
      final sub = nodeLine(n, link, lens);
      if (sub.isNotEmpty) {
        _text(
          canvas,
          sub,
          p + Offset(0, r + (small ? 26 : 28)),
          TextStyle(
            fontSize: small ? 9.5 : 10.5,
            color: busy ? colors.ok : colors.tones.dim,
          ),
          maxWidth: 110,
        );
      }
      // A badge at the top right: how far behind (Connections), what only
      // it holds (Music).
      final badge = lens == GraphLens.music
          ? ((n.onlyHere ?? 0) > 0
                ? ('${compactCount(n.onlyHere!)} only here', colors.accent)
                : null)
          : (!n.here && (n.behind ?? 0) > 0
                ? (compactCount(n.behind!), colors.warn)
                : null);
      if (badge case (final t, final c)) {
        final tp = _layout(
          t,
          TextStyle(
            fontFamily: font,
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            color: Color(0xFF151200),
          ),
        );
        final rect = Rect.fromLTWH(
          p.dx + r * 0.35,
          p.dy - r - 8,
          tp.width + 10,
          16,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(8)),
          Paint()..color = c,
        );
        tp.paint(canvas, rect.topLeft + Offset(5, (16 - tp.height) / 2));
      }
      if (g < 1) canvas.restore();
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
      Paint()..color = colors.tones.surface2.withValues(alpha: alpha),
    );
    c.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color =
            (live ? colors.ok.withValues(alpha: 0.7) : colors.tones.border)
                .withValues(alpha: (live ? 0.7 : 1) * alpha),
    );
    final pin = Paint()
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round
      ..color = colors.tones.dim.withValues(alpha: alpha);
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

  /// One paint for every rim, so the words it lays out are kept.
  static final _rims = {
    for (final tones in SurfaceTones.values)
      tones: Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5
        ..strokeJoin = StrokeJoin.round
        ..color = tones.surface,
  };

  /// Laid-out words, kept: the graph repaints every frame while it moves.
  static final _painters = <(String, TextStyle, double?), TextPainter>{};

  static TextPainter _layout(String s, TextStyle style, {double? maxWidth}) {
    final key = (s, style, maxWidth);
    if (_painters[key] case final tp?) return tp;
    if (_painters.length > 300) _painters.clear();
    return _painters[key] = TextPainter(
      text: TextSpan(text: s, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth ?? double.infinity);
  }

  void _text(
    Canvas c,
    String s,
    Offset centre,
    TextStyle style, {
    double? maxWidth,
    bool halo = false,
    bool outline = true,
  }) {
    final tp = _layout(s, style.copyWith(fontFamily: font), maxWidth: maxWidth);
    final at = centre - Offset(tp.width / 2, tp.height / 2);
    if (outline) {
      // A rim of the card's colour round the letters, so a line running
      // under a name does not cut through it.
      _layout(
        s,
        TextStyle(
          fontFamily: font,
          fontSize: style.fontSize,
          fontWeight: style.fontWeight,
          foreground: _rims[colors.tones],
        ),
        maxWidth: maxWidth,
      ).paint(c, at);
    }
    if (halo) {
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(at.dx - 4, at.dy - 1, tp.width + 8, tp.height + 2),
          const Radius.circular(6),
        ),
        Paint()..color = colors.tones.surface.withValues(alpha: 0.85),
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
    final tp = _layout(
      String.fromCharCode(i.codePoint),
      TextStyle(
        fontSize: size,
        fontFamily: i.fontFamily,
        package: i.fontPackage,
        color: color,
      ),
    );
    tp.paint(c, centre - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(HouseholdPainter old) =>
      old.colors.tones != colors.tones ||
      old.colors.accent != colors.accent ||
      old.model != model ||
      old.lens != lens ||
      old.selfName != selfName ||
      old.selfUid != selfUid ||
      old.stale != stale ||
      old.still != still ||
      old.picked != picked;
}
