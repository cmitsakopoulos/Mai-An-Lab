import 'dart:math' as math;
import 'dart:ui' as ui show PointMode;
import 'dart:ui' show PathMetric, Tangent;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show EdgeLook, GraphCue, flowPace;

import '../ui/tokens.dart';
import 'household_graph.dart';
import 'hub_stage.dart';

/// The colours of the links: quiet at rest, so a colour means something
/// moves or needs a look.
@immutable
class LinkColors {
  const LinkColors({
    required this.tones,
    required this.ok,
    required this.warn,
    required this.accent,
  });

  factory LinkColors.of(BuildContext context) => LinkColors(
    tones: context.tones,
    ok: context.success,
    warn: context.warning,
    accent: Theme.of(context).colorScheme.primary,
  );

  final SurfaceTones tones;
  final Color ok, warn, accent;

  Color get rest =>
      tones.isLight ? const Color(0xFF8E8B82) : const Color(0xFF7C7C82);

  /// What a flow runs in: the library green, a song the accent, a file
  /// plain.
  Color flow(GFlow f) => f.sync
      ? ok
      : f.what == 'stream'
      ? accent
      : tones.text;

  @override
  bool operator ==(Object other) =>
      other is LinkColors &&
      other.tones == tones &&
      other.ok == ok &&
      other.warn == warn &&
      other.accent == accent;

  @override
  int get hashCode => Object.hash(tones, ok, warn, accent);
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

/// The line of one link, between where its ends stand.
class _Road {
  _Road(this.a, this.b, this.mid) {
    final whole = hubLink(a, b, mid).computeMetrics().firstOrNull;
    if (whole == null) return;
    // From rim to rim: a line never shows through a dimmed circle.
    final from = a.r + 3, to = whole.length - b.r - 3;
    if (to - from < 4) return;
    path = whole.extractPath(from, to);
    metric = path!.computeMetrics().firstOrNull;
  }
  final HubPlace a, b, mid;
  Path? path;
  PathMetric? metric;
}

/// Draws the household's links under the devices. The line says how a
/// device is reached: a cord is a cable, solid the same network, dots
/// Wi-Fi, dashes the internet, fine dots through a ring a relay. Nothing
/// on it moves by itself: only what flows, and what just happened.
class LinkPainter extends CustomPainter {
  LinkPainter({
    required this.edges,
    required this.middle,
    required this.places,
    required this.colors,
    required this.time,
    required Listenable moving,
    this.cues = const [],
    this.music = false,
    this.most = 1,
    this.still = false,
    this.picked,
    this.ping,
  }) : super(repaint: Listenable.merge([time, moving]));

  final List<GEdge> edges;
  final String middle;
  final ValueGetter<Map<String, HubPlace>> places;
  final LinkColors colors;
  final ValueListenable<double> time;
  final List<LiveCue> cues;

  /// The Music view: a link is as thick as the songs both hold, of [most].
  final bool music;
  final int most;
  final bool still;
  final String? picked;

  /// Since when this phone looks for its computer, on the clock.
  final double? ping;

  static const pingFor = 12.0;
  static const _pingEvery = 2.4;

  LiveCue? _cue(String uid, Set<GraphCue> kinds) {
    for (final c in cues) {
      if (c.uid == uid && kinds.contains(c.cue)) return c;
    }
    return null;
  }

  static double _ease(double t) =>
      Curves.easeOutCubic.transform(t.clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) {
    final at = places();
    final mid = at[middle];
    if (mid == null) return;
    final now = time.value;
    paintHubGround(
      canvas,
      size,
      mid,
      const [],
      glow: colors.accent,
      line: colors.tones.borderSubtle,
    );
    if (ping case final since? when !still) {
      _paintPing(canvas, mid, now - since);
    }
    for (final e in edges) {
      final a = at[e.a], b = at[e.b];
      if (a == null || b == null) continue;
      _link(canvas, e, a, b, mid, now);
    }
    for (final c in cues) {
      final p = at[c.uid];
      if (p == null) continue;
      final ring = switch (c.cue) {
        GraphCue.synced || GraphCue.connected || GraphCue.plugged => colors.ok,
        GraphCue.woke || GraphCue.joined => colors.accent,
        _ => null,
      };
      if (ring != null) _ripple(canvas, p, c.progress(now), ring);
    }
  }

  void _paintPing(Canvas canvas, HubPlace mid, double t) {
    if (t < 0 || t > pingFor) return;
    final q = (t % _pingEvery) / _pingEvery;
    canvas.drawCircle(
      mid.at,
      mid.r * (1 + 2.6 * _ease(q)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = colors.accent.withValues(alpha: 0.6 * (1 - q)),
    );
  }

  void _ripple(Canvas canvas, HubPlace p, double q, Color color) {
    for (final lag in const [0.0, 0.25]) {
      final k = ((q - lag) / (1 - lag)).clamp(0.0, 1.0);
      if (k <= 0 || k >= 1) continue;
      canvas.drawCircle(
        p.at,
        p.r * (1 + 0.9 * _ease(k)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = color.withValues(alpha: 0.8 * (1 - k) * p.alpha),
      );
    }
  }

  final _roads = <String, _Road>{};

  void _link(
    Canvas canvas,
    GEdge e,
    HubPlace a,
    HubPlace b,
    HubPlace mid,
    double now,
  ) {
    final fade = math.min(a.alpha, b.alpha);
    if (fade <= 0) return;
    // Beads run along a link that stands still: it is worked out once.
    var road = _roads[e.b];
    if (road == null || road.a != a || road.b != b || road.mid != mid) {
      road = _roads[e.b] = _Road(a, b, mid);
    }
    final path = road.path, m = road.metric;
    if (path == null || m == null) return;
    final len = m.length;
    Tangent tan(double f) => m.getTangentForOffset(f.clamp(0.0, 1.0) * len)!;

    if (music) {
      if (e.shared case final s? when s > 0) {
        canvas.drawPath(
          path,
          _line(
            colors.accent.withValues(alpha: 0.55 * fade),
            1.5 + 7 * math.sqrt(s / math.max(1, most)),
          ),
        );
      } else {
        canvas.drawPath(path, _line(_quiet(0.3 * fade), 1));
      }
    } else {
      _look(canvas, e, path, m, tan, fade, now);
    }
    // Which way things go, and how fast.
    var lane = 0;
    for (final f in e.flows.take(3)) {
      _beads(canvas, m, f, e.rate, lane++, fade, now);
    }
    _cuesOn(canvas, e, m, tan, fade, now);
  }

  Color _quiet(double alpha) => colors.rest.withValues(alpha: alpha);

  static Paint _line(Color c, double w) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = w
    ..color = c;

  void _look(
    Canvas canvas,
    GEdge e,
    Path path,
    PathMetric m,
    Tangent Function(double) tan,
    double fade,
    double now,
  ) {
    final len = m.length;
    final lead = e.flows.firstOrNull;
    final strong = picked == e.b;
    // A link in use takes the colour of what runs on it.
    final up = lead != null
        ? colors.flow(lead).withValues(alpha: 0.5 * fade)
        : strong
        ? colors.accent.withValues(alpha: fade)
        : _quiet(fade);
    switch (e.look) {
      case EdgeLook.cable:
        canvas
          ..drawPath(
            path,
            _line(colors.tones.surfaceElevated.withValues(alpha: fade), 7),
          )
          ..drawPath(path, _line(up, 2));
        final snap = _snap(e.b, now);
        for (final f in [7 / len, 1 - 7 / len]) {
          _plug(canvas, tan(f), snap, fade);
        }
      case EdgeLook.ethernet:
        canvas.drawPath(path, _line(up, 2));
      case EdgeLook.wifi:
        _dashed(canvas, m, _line(up, 2.4), 0.1, 6);
      case EdgeLook.internet:
        _dashed(canvas, m, _line(up, 1.8), 7, 6);
      case EdgeLook.relay:
        _dashed(canvas, m, _line(up, 1.8), 0.1, 4.5);
        final p = tan(0.5).position;
        canvas
          ..drawCircle(p, 6, Paint()..color = colors.tones.bg)
          ..drawCircle(p, 4.5, _line(up, 1.8));
      case EdgeLook.asleep:
        _dashed(canvas, m, _line(_quiet(0.55 * fade), 1.4), 2, 7);
      case EdgeLook.cut || EdgeLook.lost:
        _broken(canvas, e, m, fade, now);
      default:
        _dashed(canvas, m, _line(_quiet(0.4 * fade), 1), 2, 7);
    }
  }

  /// The plugs snapping in: from wide of the mark, past it, home.
  double _snap(String uid, double now) {
    final c = _cue(uid, {GraphCue.plugged});
    if (c == null) return 1;
    final t = ((now - c.start) / 0.42).clamp(0.0, 1.0);
    return t < 0.6 ? 1.6 - 0.7 * (t / 0.6) : 0.9 + 0.1 * ((t - 0.6) / 0.4);
  }

  /// The two halves of a cable pulled out, hanging, or of a link that was
  /// lost, drawing apart.
  void _broken(Canvas canvas, GEdge e, PathMetric m, double fade, double now) {
    final cut = e.look == EdgeLook.cut;
    final c = _cue(e.b, {GraphCue.unplugged, GraphCue.dropped});
    final open = c == null ? 1.0 : _ease(c.progress(now));
    final gap = m.length * 0.09 * open;
    final half = m.length / 2;
    for (final (from, to) in [(0.0, half - gap), (half + gap, m.length)]) {
      if (to <= from) continue;
      final first = from == 0;
      final root = m.getTangentForOffset(first ? from : to)!.position;
      final end =
          m.getTangentForOffset(first ? to : from)!.position +
          Offset(0, cut ? 14 * open : 0);
      final ctl = (root + end) / 2 + Offset(0, cut ? 5 * open : 0);
      final p = Path()
        ..moveTo(root.dx, root.dy)
        ..quadraticBezierTo(ctl.dx, ctl.dy, end.dx, end.dy);
      if (cut) {
        canvas
          ..drawPath(
            p,
            _line(colors.tones.surfaceElevated.withValues(alpha: fade), 6),
          )
          ..drawCircle(
            end,
            3,
            Paint()..color = colors.warn.withValues(alpha: fade),
          );
      } else {
        for (final pm in p.computeMetrics()) {
          _dashed(canvas, pm, _line(_quiet(0.6 * fade), 1.6), 2, 6);
        }
      }
    }
  }

  void _beads(
    Canvas canvas,
    PathMetric m,
    GFlow f,
    double? rate,
    int lane,
    double fade,
    double now,
  ) {
    final color = colors.flow(f);
    // The library goes both ways, a song or a file one.
    final n = f.sync ? 6 : 4;
    final pace = f.sync ? 2.2 : flowPace(f.rate ?? rate) * 1.5;
    for (var i = 0; i < n; i++) {
      final t = still ? (i + 0.5) / n : (now / pace + i / n + lane * 0.11) % 1;
      final there = f.sync ? i.isEven : f.toThem;
      final p = m.getTangentForOffset((there ? t : 1 - t) * m.length)?.position;
      if (p == null) continue;
      final ends = math.min(1.0, math.min(t, 1 - t) * 7) * fade;
      canvas
        ..drawCircle(
          p,
          5.5,
          Paint()..color = color.withValues(alpha: 0.22 * ends),
        )
        ..drawCircle(p, 2.8, Paint()..color = color.withValues(alpha: ends));
    }
  }

  void _cuesOn(
    Canvas canvas,
    GEdge e,
    PathMetric m,
    Tangent Function(double) tan,
    double fade,
    double now,
  ) {
    final len = m.length;
    // Up again: the link draws itself out to the device.
    if (_cue(e.b, {GraphCue.plugged, GraphCue.connected, GraphCue.woke})
        case final c?) {
      final p = c.progress(now);
      final alpha = (p < 0.6 ? 1.0 : 1 - (p - 0.6) / 0.4) * fade;
      final part = m.extractPath(0, _ease(p / 0.7) * len);
      canvas
        ..drawPath(part, _line(colors.ok.withValues(alpha: 0.3 * alpha), 9))
        ..drawPath(part, _line(colors.ok.withValues(alpha: alpha), 3));
    }
    // A better way: a light runs along it. A worse one: a blink of amber.
    if (_cue(e.b, {GraphCue.upgraded}) case final c?) {
      final head = c.progress(now) * 1.2 * len;
      final from = (head - 0.2 * len).clamp(0.0, len),
          to = head.clamp(0.0, len);
      if (to > from) {
        canvas.drawPath(
          m.extractPath(from, to),
          _line(colors.ok.withValues(alpha: fade), 4),
        );
      }
    }
    if (_cue(e.b, {GraphCue.downgraded, GraphCue.dropped}) case final c?) {
      canvas.drawPath(
        m.extractPath(0, len),
        _line(
          colors.warn.withValues(alpha: 0.7 * (1 - c.progress(now)) * fade),
          3,
        ),
      );
    }
    if (_cue(e.b, {GraphCue.unplugged}) case final c?) {
      final q = c.progress(now) / 0.5;
      if (q < 1) {
        final at = tan(0.5).position;
        final ray = _line(colors.warn.withValues(alpha: (1 - q) * fade), 1.8);
        for (var i = 0; i < 7; i++) {
          final d = Offset.fromDirection(i * 2 * math.pi / 7 - math.pi / 2);
          canvas.drawLine(at + d * (4 + 6 * q), at + d * (6 + 12 * q), ray);
        }
      }
    }
  }

  void _plug(Canvas canvas, Tangent t, double scale, double fade) {
    final body = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-6, -5, 12, 10),
      const Radius.circular(3),
    );
    canvas
      ..save()
      ..translate(t.position.dx, t.position.dy)
      ..rotate(math.atan2(t.vector.dy, t.vector.dx))
      ..scale(scale)
      ..drawRRect(
        body,
        Paint()..color = colors.tones.surfaceElevated.withValues(alpha: fade),
      )
      ..drawRRect(body, _line(colors.rest.withValues(alpha: fade), 1.2))
      ..restore();
  }

  static void _dashed(
    Canvas canvas,
    PathMetric m,
    Paint paint,
    double on,
    double off,
  ) {
    // Points and short straight strokes: far cheaper than cutting a path.
    final dots = on < 1;
    final all = <Offset>[
      for (var t = 0.0; t < m.length; t += on + off) ...[
        m.getTangentForOffset(t)!.position,
        if (!dots) m.getTangentForOffset(math.min(t + on, m.length))!.position,
      ],
    ];
    canvas.drawPoints(
      dots ? ui.PointMode.points : ui.PointMode.lines,
      all,
      paint,
    );
  }

  @override
  bool shouldRepaint(LinkPainter old) =>
      old.edges != edges ||
      old.middle != middle ||
      old.colors != colors ||
      old.music != music ||
      old.most != most ||
      old.still != still ||
      old.picked != picked ||
      old.ping != ping ||
      old.time != time;
}
