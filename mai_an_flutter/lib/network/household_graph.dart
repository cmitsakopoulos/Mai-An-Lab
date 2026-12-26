import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:mai_an_core/catalogue.dart'
    show EdgeLook, GraphCue, SyncStep, changesCount, graphCues, withLooks;
import 'package:mai_an_core/formats.dart'
    show FormatProfile, parseDeviceKeepFormat;

import '../library/grey_actions.dart' show sizeLabel;
import '../library/library_dialogs.dart' show confirmDelete;
import '../ui/frost.dart' show showFrostedSheet;
import '../ui/tokens.dart';
import 'hub_links.dart';
import 'hub_stage.dart';

/// The household as a graph on the phone (5.1 N6): the model the computer
/// serves as `graph` in `/api/v1/network` (core's `NetworkGraph`). This
/// phone stands in the middle; the links stay as the model has them, from
/// the computer it is connected to (docs/HUB_REDESIGN.md).

/// What the graph shows (5.3 round 2): how each device is reached, and
/// what it holds. Sync and activity are drawn on every lens (arrows, the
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
  GFlow({
    required this.what,
    required this.toThem,
    this.rate,
    this.label,
    this.rows,
  });
  final String what;
  final bool toThem;
  final double? rate;
  final String? label;

  /// Of the library: how many changes go this way.
  final int? rows;

  /// The library syncing over the link.
  bool get sync => what == 'sync';

  /// The two compare what they have: nothing goes either way yet. All an
  /// older computer says of a sync.
  bool get comparing => sync && rows == null;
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
                    rows: n(f['rows']),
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

  /// The same household with [step] of a library sync on the link to [uid]:
  /// this phone's own round, which it knows better than the computer, asked
  /// only now and then. Null: none is on.
  HouseholdModel syncingWith(String uid, SyncStep? step) {
    final e = edgeTo(uid);
    if (e == null || step == null && !e.flows.any((f) => f.sync)) return this;
    return HouseholdModel(here, nodes, [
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
              for (final f in e.flows)
                if (!f.sync) f,
              if (step != null)
                GFlow(
                  what: 'sync',
                  toThem: step.incoming ?? false,
                  rows: step.comparing ? null : step.rows,
                ),
            ],
          ),
    ], raw);
  }
}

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

/// The words under a device: what it does right now, else how it is reached
/// (Connections); or what it holds (Music).
String nodeLine(GNode n, GEdge? e, GraphLens lens) {
  switch (lens) {
    case GraphLens.music:
      return [
        if (n.songs != null) '${compactCount(n.songs!)} songs',
        if ((n.onlyHere ?? 0) > 0) '${compactCount(n.onlyHere!)} only here',
      ].join('\n');
    case GraphLens.links:
      final f = e?.flows ?? const <GFlow>[];
      if (f.where((x) => x.sync).firstOrNull case final s?) {
        return s.comparing
            ? 'Comparing…'
            : '${s.toThem ? 'Getting' : 'Sending'}\n${changesCount(s.rows!)}';
      }
      if (f.isNotEmpty) {
        final stream = f.where((x) => x.what == 'stream').firstOrNull;
        return [
          stream != null
              ? 'Streaming'
              : f.first.toThem
              ? 'Receiving'
              : 'Sending',
          rateText(e?.rate),
        ].where((s) => s.isNotEmpty).join('\n');
      }
      if (e == null) return '';
      return switch (e.path) {
        'asleep' => 'Asleep',
        'none' => n.seen == null || n.here ? '' : 'Seen ${_ago(n.seen!)}',
        _ => edgeLabel(e, n, lens),
      };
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
          'lan' => n.isPhone ? 'Wi-Fi' : 'Local',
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

/// The device in the middle: this phone, or the computer it is linked to
/// when the graph doesn't know the phone.
String householdMiddle(HouseholdModel g, {String? selfUid, String? selfName}) =>
    g.nodes
        .where((n) => !n.here && isSelfNode(n, uid: selfUid, name: selfName))
        .firstOrNull
        ?.uid ??
    g.here;

bool isSelfNode(GNode n, {String? uid, String? name}) =>
    n.isPhone && (uid == null ? n.name == name : n.uid == uid);

/// Where each device stands: [middle] in the middle, the computer first
/// around it. In the Music view a device is as big as what it holds.
Map<String, HubPlace> layoutHousehold(
  HouseholdModel g,
  HubRoom room, {
  required String middle,
  bool music = false,
}) {
  final most = g.nodes.fold<int>(1, (m, n) => math.max(m, n.songs ?? 0));
  return placeDevices(
    room,
    me: middle,
    anchor: middle == g.here ? null : g.here,
    others: [for (final n in g.nodes) n.uid],
    weights: music
        ? {for (final n in g.nodes) n.uid: (n.songs ?? 0) / most}
        : null,
  );
}

/// The far end of the link a tap at [at] hits, or null.
String? hitLink(
  HouseholdModel g,
  Map<String, HubPlace> places,
  String middle,
  Offset at,
) {
  final mid = places[middle];
  if (mid == null) return null;
  for (final e in g.edges) {
    final a = places[e.a], b = places[e.b];
    if (a == null || b == null) continue;
    for (final m in hubLink(a, b, mid).computeMetrics()) {
      for (var t = 0.0; t <= m.length; t += 6) {
        final p = m.getTangentForOffset(t)?.position;
        if (p != null && (p - at).distance < 16) return e.b;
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
    this.selfUid,
    this.onHide,
    this.forget,
    this.useComputer,
    this.lens = GraphLens.links,
    this.stale = false,
    this.searching = false,
    this.syncing,
    this.onLink,
    this.show = kAlwaysCompleteAnimation,
  });

  final HouseholdModel model;

  /// This phone's name: its node is the middle one.
  final String? selfName;
  final String? selfUid;
  final ValueChanged<GNode>? onHide;

  /// Forgetting a device everywhere, when this phone may (null: it can't).
  final VoidCallback? Function(GNode n)? forget;

  /// Moving to the computer [uid], when this phone may (null: it can't).
  final VoidCallback? Function(String uid)? useComputer;
  final GraphLens lens;

  /// The household as it was when the link went: dimmed.
  final bool stale;

  /// This phone looks for its computer: it calls out for a moment.
  final bool searching;

  /// What this phone's own library sync does, null while none is on: it is
  /// drawn on its link to the computer.
  final ValueListenable<SyncStep?>? syncing;

  /// Set when no computer is linked yet: a place for one, to tap.
  final VoidCallback? onLink;

  /// Opens the graph from the middle, and folds it away ([HubStage.show]).
  final Animation<double> show;

  @override
  State<HouseholdGraph> createState() => _HouseholdGraphState();
}

class _HouseholdGraphState extends State<HouseholdGraph>
    with SingleTickerProviderStateMixin {
  static const _link = '+link';

  /// The graph's clock: arrows and cues are placed by it, so they keep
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

  /// Since when this phone looks for its computer, on the clock.
  double? _ping;

  /// The device or link whose sheet is open: its link stands out.
  String? _picked;

  /// Which way changes went in this round, to say at its end who has them.
  bool _came = false, _went = false;

  /// The model as drawn: with this phone's own sync on its link.
  late HouseholdModel _shown = widget.model;

  double get _now => _base + _run;

  @override
  void initState() {
    super.initState();
    widget.syncing?.addListener(_onSyncing);
    if (widget.searching) _ping = _now;
  }

  void _onSyncing() {
    if (!mounted) return;
    switch (widget.syncing!.value?.incoming) {
      case true:
        _came = true;
      case false:
        _went = true;
      // Over: a ring around whoever has them now.
      case null when widget.syncing!.value == null:
        final self = widget.model.nodes.where((n) => !n.here && _isSelf(n));
        if (!_still && !widget.stale) {
          for (final uid in [
            if (_came) ?self.firstOrNull?.uid,
            if (_went) widget.model.here,
          ]) {
            _cues.add(LiveCue(uid, GraphCue.synced, _now));
          }
        }
        _came = _went = false;
      case null:
    }
    setState(_sync);
  }

  HouseholdModel _drawn() {
    final m = widget.model;
    if (widget.stale || widget.syncing == null) return m;
    final me = m.nodes.where((n) => !n.here && _isSelf(n)).firstOrNull;
    return me == null ? m : m.syncingWith(me.uid, widget.syncing!.value);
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
    if (old.searching != widget.searching) {
      _ping = widget.searching ? _now : null;
    }
    if (!identical(old.model.raw, widget.model.raw) && !_still) {
      final now = _now;
      for (final c in graphCues(old.model.raw, widget.model.raw)) {
        _cues.add(LiveCue(c.uid, c.cue, now));
      }
    }
    _sync();
  }

  bool get _pinging => switch (_ping) {
    final p? => _now - p < LinkPainter.pingFor,
    null => false,
  };

  /// Nothing to show, nothing drawn: the clock runs only for a cue, a
  /// flow, or the first moments of looking for the computer.
  bool get _wants => !_still && (_cues.isNotEmpty || _shown.moving || _pinging);

  void _expire() {
    final now = _now;
    _cues.removeWhere((c) => c.progress(now) >= 1);
    if (!_wants) _stop();
  }

  void _sync() {
    _shown = _drawn();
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
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  bool _isSelf(GNode n) =>
      isSelfNode(n, uid: widget.selfUid, name: widget.selfName);

  static IconData iconOf(GNode n) => n.isPhone
      ? Icons.smartphone_rounded
      : n.role == 'server'
      ? Icons.dns_rounded
      : Icons.computer_rounded;

  @override
  Widget build(BuildContext context) {
    final colors = LinkColors.of(context);
    final model = _shown;
    final music = widget.lens == GraphLens.music;
    final middle = householdMiddle(
      model,
      selfUid: widget.selfUid,
      selfName: widget.selfName,
    );
    final link = widget.onLink;
    return AnimatedOpacity(
      duration: _still ? Duration.zero : Tokens.motionSlow,
      opacity: widget.stale ? 0.6 : 1,
      child: HubStage(
        middle: middle,
        origin: middle == model.here ? null : model.here,
        show: widget.show,
        // The friends come up over it.
        keepMiddle: true,
        wordLines: 3,
        nodes: [
          for (final n in model.nodes) _node(model, n, n.uid == middle, music),
          if (link != null)
            HubStageNode(
              id: _link,
              name: 'Link a computer',
              said: 'Link a computer',
              face: (r) => HubDisc(
                icon: Icons.add_rounded,
                r: r,
                tint: colors.accent,
                dashed: true,
              ),
              onTap: link,
            ),
        ],
        place: (room) => {
          ...layoutHousehold(model, room, middle: middle, music: music),
          if (link != null)
            _link: placeDevices(
              room,
              me: middle,
              others: const [_link],
            )[_link]!,
        },
        painter: (places, moving) => LinkPainter(
          edges: model.edges,
          middle: middle,
          places: places,
          colors: colors,
          time: _time,
          moving: moving,
          cues: _cues,
          music: music,
          most: model.edges.fold(1, (m, e) => math.max(m, e.shared ?? 0)),
          still: _still,
          picked: _picked,
          ping: _pinging ? _ping : null,
        ),
        onTapAt: (at, places) {
          final uid = hitLink(model, places, middle, at);
          final e = uid == null ? null : model.edgeTo(uid);
          final n = model.nodes.where((n) => n.uid == uid).firstOrNull;
          if (e != null && n != null) _edgeSheet(e, n);
        },
      ),
    );
  }

  HubStageNode _node(HouseholdModel g, GNode n, bool middle, bool music) {
    final self = _isSelf(n);
    // The computer's own line says how this phone reaches it.
    final e = n.here ? g.edgeTo(householdSelf(g)) : g.edgeTo(n.uid);
    final phone = n.here && e != null
        ? g.nodes.firstWhere((x) => x.uid == e.b, orElse: () => n)
        : n;
    final flows = e?.flows ?? const <GFlow>[];
    final colors = LinkColors.of(context);
    final line = music
        ? nodeLine(n, e, widget.lens)
        // Its own words are on the computer's side of the link.
        : self && middle && flows.isEmpty
        ? ''
        : n.here && flows.isNotEmpty
        ? ''
        : n.here && e?.path == 'none'
        ? 'Not connected'
        : nodeLine(phone, e, widget.lens);
    final behind = !music && !n.here ? n.behind ?? 0 : 0;
    final away = !n.here && !self && n.state == 'away';
    return HubStageNode(
      id: n.uid,
      name: self ? 'This phone' : shortName(n.name),
      said: '${n.name}: ${nodeStatus(n, self: self)}',
      sub: line,
      subColor: !music && flows.isNotEmpty && !n.here
          ? (flows.any((f) => f.sync) ? colors.ok : colors.accent)
          : null,
      dim: away,
      badge: behind > 0 ? compactCount(behind) : null,
      badgeColor: colors.warn,
      face: (r) =>
          HubDisc(icon: iconOf(n), r: r, tint: middle ? colors.accent : null),
      corner: middle || music
          ? null
          : n.state == 'asleep'
          ? _Mark(icon: Icons.bedtime_rounded, color: colors.tones.dim)
          : away || widget.stale
          ? null
          : _Mark(color: colors.ok),
      onTap: () => _nodeSheet(n, g.edgeTo(n.uid)),
    );
  }

  String householdSelf(HouseholdModel g) =>
      g.nodes.where((n) => !n.here && _isSelf(n)).firstOrNull?.uid ?? '';

  (String, Color) _statusOf(GNode n) {
    final self = _isSelf(n);
    final s = nodeStatus(n, self: self);
    if (n.here || self) return (s, Theme.of(context).colorScheme.primary);
    return switch (n.state) {
      'up' => (s, context.success),
      _ => (s, context.tones.dim),
    };
  }

  Color _lookColor(EdgeLook l) => switch (l) {
    EdgeLook.cable ||
    EdgeLook.wifi ||
    EdgeLook.ethernet ||
    EdgeLook.internet ||
    EdgeLook.relay => context.success,
    EdgeLook.cut => context.warning,
    _ => context.tones.dim,
  };

  String _flowLine(GFlow f, GNode n) => f.comparing
      ? 'Comparing the library with ${n.name}'
      : f.sync
      ? '${changesCount(f.rows!)} '
            '${f.toThem ? 'going to' : 'coming from'} ${n.name}'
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
      icon: iconOf(n),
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
      actions: [
        if (use != null) ('Use this computer', Icons.swap_horiz_rounded, use),
        if (canHide)
          (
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
                    'when it checks in again. If it is gone for good, forget '
                    'it instead.',
                confirmLabel: 'Hide from Hub',
              );
              if (ok && mounted) hide(n);
            },
          ),
      ],
      forget: _isSelf(n) ? null : widget.forget?.call(n),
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
    List<(String, IconData, VoidCallback)> actions = const [],
    VoidCallback? forget,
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
              for (final (i, (label, ic, run)) in actions.indexed) ...[
                SizedBox(height: i == 0 ? 12 : 8),
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.pop(context);
                    run();
                  },
                  icon: Icon(ic, size: 18),
                  label: Text(label),
                ),
              ],
              if (forget != null) ...[
                SizedBox(height: actions.isEmpty ? 12 : 4),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: context.danger),
                  onPressed: () {
                    Navigator.pop(context);
                    forget();
                  },
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Forget this device'),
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

/// A small mark on a device: a dot when it is online, a moon asleep.
class _Mark extends StatelessWidget {
  const _Mark({required this.color, this.icon});
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final bg = context.tones.bg;
    return Container(
      width: icon == null ? 13 : 18,
      height: icon == null ? 13 : 18,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: icon == null ? color : context.tones.surfaceElevated,
        border: Border.all(color: bg, width: 2),
      ),
      child: icon == null ? null : Icon(icon, size: 10, color: color),
    );
  }
}
