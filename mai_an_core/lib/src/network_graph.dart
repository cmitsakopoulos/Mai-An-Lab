import 'catalogue.dart';
import 'formats.dart';
import 'household.dart';
import 'roles.dart';

/// The household as a graph (PLAN_5.1_NETWORK.md, N4): devices are nodes,
/// the sessions from the device looking are edges, and each lens (links,
/// sync, music, activity) is data on them. One model, two painters: the
/// Companion's page draws it in SVG, the phone with a CustomPainter, both
/// from [NetworkGraph.toJson].

/// How an edge is carried now, best first.
enum LinkPath {
  /// The USB cable.
  cable,

  /// The same network (Wi-Fi or Ethernet at home).
  lan,

  /// Straight across the internet (iroh, hole-punched).
  direct,

  /// Through a relay.
  relay,

  /// Asleep, and a push can wake it.
  asleep,

  /// Known, not reachable now.
  none;

  static LinkPath parse(Object? v) =>
      values.firstWhere((p) => p.name == v, orElse: () => none);

  bool get up => index <= relay.index;
}

/// What the device looking knows of its link to one other device.
class LinkFact {
  const LinkFact(
    this.uid, {
    required this.path,
    this.rttMs,
    this.relay,
    this.seen,
    this.how,
  });

  final String uid;
  final LinkPath path;
  final double? rttMs;

  /// The relay in use, for a [LinkPath.relay] edge (its host).
  final String? relay;

  /// How the tunnel reached it, in one plain line (5.3 direct first).
  final String? how;

  /// When it was last heard from.
  final DateTime? seen;
}

/// Something moving now between the device looking and [uid]: a transfer
/// or a stream, [toThem] when it goes to them.
class Flow {
  const Flow(
    this.uid, {
    required this.what,
    required this.toThem,
    this.bytesPerSecond,
    this.label,
    this.rows,
  });

  final String uid;

  /// `transfer`, `stream`, `sync`, `offload`.
  final String what;
  final bool toThem;
  final double? bytesPerSecond;
  final String? label;

  /// Of a `sync`: how many changes go [toThem] or come from them. None
  /// while the two only compare what they have.
  final int? rows;

  Map<String, Object?> toJson() => {
    'what': what,
    'to_them': toThem,
    'rate': ?bytesPerSecond,
    'label': ?label,
    'rows': ?rows,
  };
}

/// Where the household's songs are (the Music lens): per device, its songs
/// and those only it has; per pair, the songs both have.
class MusicSpread {
  const MusicSpread({
    required this.songs,
    required this.onlyHere,
    required this.shared,
  });

  final Map<String, int> songs;
  final Map<String, int> onlyHere;

  /// Keyed by [pairKey].
  final Map<String, int> shared;

  static String pairKey(String a, String b) =>
      a.compareTo(b) <= 0 ? '$a|$b' : '$b|$a';
}

/// The Music lens from the catalogue (every device holds every file row).
/// One pass: each song's set of devices, counted by set.
MusicSpread musicSpread(Catalogue cat) {
  final bySet = <String, int>{};
  for (final r in cat.db.select(
    'SELECT devs, COUNT(*) AS n FROM ('
    '  SELECT f.song_id, GROUP_CONCAT(DISTINCT COALESCE(l.device, l.uid)) AS devs'
    '  FROM files f JOIN locations l ON l.id = f.location_id'
    '  GROUP BY f.song_id'
    ') GROUP BY devs',
  )) {
    // GROUP_CONCAT's order is not defined: the same set may come twice.
    final devs = ('${r['devs'] ?? ''}'.split(',')..sort()).join(',');
    bySet[devs] = (bySet[devs] ?? 0) + (r['n'] as int);
  }
  final songs = <String, int>{},
      only = <String, int>{},
      shared = <String, int>{};
  for (final e in bySet.entries) {
    final devs = e.key.split(',').where((d) => d.isNotEmpty).toList();
    for (final d in devs) {
      songs[d] = (songs[d] ?? 0) + e.value;
    }
    if (devs.length == 1) only[devs.first] = (only[devs.first] ?? 0) + e.value;
    for (var i = 0; i < devs.length; i++) {
      for (var j = i + 1; j < devs.length; j++) {
        final k = MusicSpread.pairKey(devs[i], devs[j]);
        shared[k] = (shared[k] ?? 0) + e.value;
      }
    }
  }
  return MusicSpread(songs: songs, onlyHere: only, shared: shared);
}

/// How many of this catalogue's changes the holder of [theirs] (a
/// device's vector, as it last said it) has not seen: the Sync lens.
int changesNotSeen(Catalogue cat, Map<String, int> theirs) {
  var n = 0;
  for (final r in cat.db.select(
    'SELECT origin, MAX(seq) AS top FROM sync_log GROUP BY origin',
  )) {
    final origin = r['origin'] as String;
    final seen = theirs[origin] ?? 0;
    if ((r['top'] as int) <= seen) continue;
    n +=
        cat.db.select(
              // A device's note that it is there (`friend_device`) is no
              // change of anybody's.
              'SELECT COUNT(*) AS n FROM sync_log WHERE origin = ? '
              "AND seq > ? AND entity <> 'friend_device'",
              [origin, seen],
            ).first['n']
            as int;
  }
  return n;
}

class GraphNode {
  const GraphNode({
    required this.uid,
    required this.name,
    required this.role,
    required this.here,
    required this.path,
    this.wakeable = false,
    this.seen,
    this.songs,
    this.onlyHere,
    this.behind,
    this.syncedAt,
    this.keepFormat = FormatProfile.original,
  });

  final String uid, name;
  final DeviceRole role;

  /// The device looking.
  final bool here;

  /// Its link from the device looking ([LinkPath.cable] … [LinkPath.none]);
  /// for [here], [LinkPath.lan].
  final LinkPath path;
  final bool wakeable;
  final DateTime? seen;

  /// Music lens: its songs, and those on no other device.
  final int? songs, onlyHere;

  /// Sync lens: changes here it had not seen when it last synced.
  final int? behind;
  final DateTime? syncedAt;

  /// Per-device storage format preference (5.2 C7).
  final FormatProfile keepFormat;

  /// `here`, `up`, `asleep` (wakeable) or `away`.
  String get state => here
      ? 'here'
      : path.up
      ? 'up'
      : wakeable
      ? 'asleep'
      : 'away';

  Map<String, Object?> toJson() => {
    'uid': uid,
    'name': name,
    'role': role.name,
    'here': here,
    'state': state,
    'wakeable': wakeable,
    'keep_format': keepFormat.wire,
    'seen': ?seen?.millisecondsSinceEpoch,
    'songs': ?songs,
    'only_here': ?onlyHere,
    'behind': ?behind,
    'synced_at': ?syncedAt?.millisecondsSinceEpoch,
  };
}

class GraphEdge {
  const GraphEdge({
    required this.a,
    required this.b,
    required this.path,
    this.rttMs,
    this.relay,
    this.how,
    this.flows = const [],
    this.shared,
  });

  /// The device looking, and the other.
  final String a, b;
  final LinkPath path;
  final double? rttMs;
  final String? relay;

  /// How the tunnel reached [b], in one plain line (5.3 direct first).
  final String? how;

  /// Activity lens: what moves now.
  final List<Flow> flows;

  /// Music lens: songs both have.
  final int? shared;

  /// Bytes a second, all flows together.
  double get rate => flows.fold(0.0, (s, f) => s + (f.bytesPerSecond ?? 0));

  Map<String, Object?> toJson() => {
    'a': a,
    'b': b,
    'path': path.name,
    'rtt_ms': ?rttMs,
    'relay': ?relay,
    'how': ?how,
    if (flows.isNotEmpty) 'flows': [for (final f in flows) f.toJson()],
    if (flows.isNotEmpty) 'rate': rate,
    'shared': ?shared,
  };
}

class NetworkGraph {
  const NetworkGraph({
    required this.here,
    required this.nodes,
    required this.edges,
  });

  static const version = 3;

  final String here;
  final List<GraphNode> nodes;
  final List<GraphEdge> edges;

  Map<String, Object?> toJson() => {
    'v': version,
    'here': here,
    'nodes': [for (final n in nodes) n.toJson()],
    'edges': [for (final e in edges) e.toJson()],
  };
}

/// The graph as the device [here] sees it: every device of the household
/// ([devices], the catalogue's records) a node, an edge to each it knows a
/// link to ([links]), with the lens data given. A device that is not in
/// the records yet (a phone before it said who it is) comes in through
/// [extra]. Only [here]'s edges: it can't see the links between others.
NetworkGraph buildGraph({
  required String here,
  required List<DeviceRecord> devices,
  List<DeviceRecord> extra = const [],
  List<LinkFact> links = const [],
  List<Flow> flows = const [],
  Set<String> wakeable = const {},
  MusicSpread? music,
  Map<String, ({int behind, DateTime at})> sync = const {},
}) {
  final byUid = <String, DeviceRecord>{
    for (final d in [...devices, ...extra]) d.uid: d,
  };
  final linkOf = {for (final l in links) l.uid: l};
  final nodes = <GraphNode>[];
  final edges = <GraphEdge>[];
  final ordered = byUid.values.toList()
    ..sort((x, y) {
      if (x.uid == here) return -1;
      if (y.uid == here) return 1;
      final r = x.role.index.compareTo(y.role.index);
      return r != 0 ? r : x.name.compareTo(y.name);
    });
  for (final d in ordered) {
    final me = d.uid == here;
    final l = linkOf[d.uid];
    var path = me ? LinkPath.lan : (l?.path ?? LinkPath.none);
    final canWake = !me && wakeable.contains(d.uid);
    if (!path.up && canWake) path = LinkPath.asleep;
    final s = sync[d.uid];
    nodes.add(
      GraphNode(
        uid: d.uid,
        name: d.name,
        role: d.role,
        here: me,
        path: path,
        wakeable: canWake,
        seen: l?.seen ?? d.seen,
        songs: music?.songs[d.uid] ?? (music == null ? null : 0),
        onlyHere: music?.onlyHere[d.uid] ?? (music == null ? null : 0),
        behind: s?.behind,
        syncedAt: s?.at,
        keepFormat: d.keepFormat,
      ),
    );
    if (me) continue;
    edges.add(
      GraphEdge(
        a: here,
        b: d.uid,
        path: path,
        rttMs: path.up ? l?.rttMs : null,
        relay: path == LinkPath.relay ? l?.relay : null,
        how: path.up ? l?.how : null,
        flows: [
          for (final f in flows)
            if (f.uid == d.uid) f,
        ],
        shared: music?.shared[MusicSpread.pairKey(here, d.uid)],
      ),
    );
  }
  return NetworkGraph(here: here, nodes: nodes, edges: edges);
}
