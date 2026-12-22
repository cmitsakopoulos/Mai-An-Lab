import 'dart:math' as math;

/// Where each device of the household graph sits (PLAN_5.3_HUB_POLISH
/// round 2, D2): one layout for the Companion's SVG and the phone's
/// painter. The device looking is in the middle of the others, but the
/// *drawing* (every device and its label) is centred in the box, with the
/// same margin on every side. The shape follows the count: side by side,
/// a line, an ellipse, then two rings (computers inside, phones outside).

/// One device's place: its centre, its radius, and how much its edge from
/// the middle bows (a share of the edge's length, signed).
class GraphPlace {
  const GraphPlace(this.x, this.y, this.r, {this.bend = 0});
  final double x, y, r, bend;

  Map<String, Object?> toJson() => {
    'x': double.parse(x.toStringAsFixed(1)),
    'y': double.parse(y.toStringAsFixed(1)),
    'r': double.parse(r.toStringAsFixed(1)),
    if (bend != 0) 'bend': double.parse(bend.toStringAsFixed(3)),
  };
}

/// The whole layout: places by uid, and [scale] (1 for a few devices,
/// smaller as they grow), which line widths and labels follow.
class GraphLayout {
  const GraphLayout(this.w, this.h, this.places, this.scale);
  final double w, h, scale;
  final Map<String, GraphPlace> places;

  /// With five devices or more, edge labels show only when picked.
  bool get crowded => places.length > 5;

  Map<String, Object?> toJson() => {
    'w': w,
    'h': h,
    'scale': double.parse(scale.toStringAsFixed(3)),
    'nodes': {for (final e in places.entries) e.key: e.value.toJson()},
  };
}

/// The size factor for [count] devices in all.
double graphScale(int count) => count <= 4
    ? 1.0
    : count <= 6
    ? 0.88
    : count <= 9
    ? 0.76
    : 0.66;

/// Lays out [graph] (core's `NetworkGraph` JSON) in a [w] × [h] box.
/// [radius]: a device's radius before scaling; [label]: the space a label
/// takes below a device; [labelWidth]: the widest a label is drawn;
/// [pad]: the least margin.
GraphLayout layoutGraph(
  Map<String, Object?> graph, {
  required double w,
  required double h,
  double radius = 22,
  double label = 34,
  double labelWidth = 120,
  double pad = 14,
}) {
  final nodes = [
    for (final n in (graph['nodes'] as List?) ?? const [])
      if (n is Map && n['uid'] is String) n,
  ];
  final count = nodes.length;
  if (count == 0) return GraphLayout(w, h, const {}, 1);
  final scale = graphScale(count);
  final maxSongs = nodes.fold<num>(
    1,
    (m, n) => math.max(m, (n['songs'] as num?) ?? 0),
  );
  double rOf(Map n) {
    final share = math.sqrt(((n['songs'] as num?) ?? 0) / maxSongs);
    return radius * scale * (0.8 + 0.4 * share);
  }

  final here = nodes.where((n) => n['here'] == true).firstOrNull;
  final others = [
    for (final n in nodes)
      if (!identical(n, here)) n,
  ];
  final k = others.length;

  // Unit places: the middle at 0,0, the others on a ring of radius 1
  // (the outer ring at 1 and the inner at 0.58 when there are two).
  final unit = <String, (double, double)>{};
  if (here != null) unit[here['uid'] as String] = (0, 0);
  void ring(List<Map> on, double rad, double turn) {
    final m = on.length;
    for (var i = 0; i < m; i++) {
      // Phones to the left, computers to the right, as the model orders
      // them; one device on the left, two on either side.
      final a =
          math.pi +
          (m == 1
              ? 0
              : m == 2
              ? i * math.pi
              : (i / m) * 2 * math.pi - math.pi / 2 + math.pi / m + turn);
      unit[on[i]['uid'] as String] = (rad * math.cos(a), rad * math.sin(a));
    }
  }

  if (k >= 7) {
    final phones = [
      for (final n in others)
        if (n['role'] == 'phone') n,
    ];
    final rest = [
      for (final n in others)
        if (n['role'] != 'phone') n,
    ];
    if (phones.length >= 2 && rest.length >= 2) {
      ring(phones, 1, math.pi / phones.length);
      // Turn the inner ring so no computer sits under a phone: the turn
      // whose nearest inner–outer pair is furthest apart, measured on the
      // flattened ellipse the box will make of the rings.
      final outer = [for (final n in phones) unit[n['uid'] as String]!];
      final ax = ((w - 2 * pad) / math.max(1.0, h - 2 * pad)).clamp(1.0, 3.0);
      final m = rest.length;
      var best = 0.0, bestGap = -1.0;
      for (var s = 0; s < 36; s++) {
        final turn = s / 36 * 2 * math.pi / m;
        var gap = double.infinity;
        for (var i = 0; i < m; i++) {
          final a =
              math.pi +
              (i / m) * 2 * math.pi -
              math.pi / 2 +
              math.pi / m +
              turn;
          final x = 0.56 * math.cos(a) * ax, y = 0.56 * math.sin(a);
          for (final (ox, oy) in outer) {
            gap = math.min(
              gap,
              math.sqrt(math.pow(x - ox * ax, 2) + math.pow(y - oy, 2)),
            );
          }
        }
        if (gap > bestGap + 1e-9) {
          bestGap = gap;
          best = turn;
        }
      }
      ring(rest, 0.56, best);
    } else {
      ring(others, 1, 0);
    }
  } else {
    ring(others, 1, 0);
  }

  // Margins every device needs around its centre.
  final halfW = math.max(radius * scale, labelWidth * scale / 2);
  final top = radius * scale * 1.25;
  final bottom = radius * scale * 1.2 + label * scale;

  var minX = 0.0, maxX = 0.0, minY = 0.0, maxY = 0.0;
  for (final (x, y) in unit.values) {
    minX = math.min(minX, x);
    maxX = math.max(maxX, x);
    minY = math.min(minY, y);
    maxY = math.max(maxY, y);
  }
  final spanX = maxX - minX, spanY = maxY - minY;
  final roomX = w - 2 * pad - 2 * halfW, roomY = h - 2 * pad - top - bottom;
  // An edge (the unit ring's radius scaled) no longer than is comfortable.
  final longest = math.min(w * 0.62, 340.0);
  var sx = spanX > 0 ? math.max(0.0, roomX) / spanX : 0.0;
  var sy = spanY > 0 ? math.max(0.0, roomY) / spanY : 0.0;
  sx = math.min(sx, longest);
  // An ellipse no flatter than 3:1 and no taller than wide.
  if (sx > 0 && sy > 0) {
    sy = math.min(sy, sx);
    sx = math.min(sx, sy * 3);
  }

  final raw = <String, GraphPlace>{};
  var bx0 = double.infinity, bx1 = -double.infinity;
  var by0 = double.infinity, by1 = -double.infinity;
  final byUid = {for (final n in nodes) n['uid'] as String: n};
  for (final e in unit.entries) {
    final x = e.value.$1 * sx, y = e.value.$2 * sy;
    final r = rOf(byUid[e.key]!);
    raw[e.key] = GraphPlace(x, y, r);
    bx0 = math.min(bx0, x - halfW);
    bx1 = math.max(bx1, x + halfW);
    by0 = math.min(by0, y - top);
    by1 = math.max(by1, y + bottom);
  }
  // Centre the drawing: the same margin left and right, top and bottom.
  final dx = (w - (bx0 + bx1)) / 2, dy = (h - (by0 + by1)) / 2;

  // Edges bow a little once spokes crowd, alternately, so they fan out.
  final bow = k >= 5 ? 0.08 : 0.0;
  final places = <String, GraphPlace>{};
  var i = 0;
  for (final e in raw.entries) {
    final p = e.value;
    final isHere = here != null && e.key == here['uid'];
    places[e.key] = GraphPlace(
      p.x + dx,
      p.y + dy,
      p.r,
      bend: isHere ? 0.0 : ((i++).isEven ? bow : -bow),
    );
  }
  return GraphLayout(w, h, places, scale);
}

/// The Companion's box (the SVG's viewBox), for the layout served in the
/// graph JSON.
const companionGraphBox = (w: 760.0, h: 360.0);

/// [graph] with the layout for the page's box added under `layout`: the
/// size the page asks for ([w] × [h]), so its words keep their size in a
/// narrow window, or [companionGraphBox].
Map<String, Object?> withLayout(
  Map<String, Object?> graph, {
  double? w,
  double? h,
}) {
  final width = (w ?? companionGraphBox.w).clamp(280.0, 2000.0);
  return {
    ...graph,
    'layout': layoutGraph(
      graph,
      w: width,
      h: (h ?? companionGraphBox.h).clamp(200.0, 2000.0),
      labelWidth: width < 560 ? 92 : 120,
    ).toJson(),
  };
}
