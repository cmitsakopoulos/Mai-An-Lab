import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:maian_native/maian_native.dart' show PunchMeter;

import '../player/dsp.dart';
import '../player/punch.dart';
import '../player/sound_curves.dart';
import '../ui/tokens.dart';

/// What the finger moves on the graph.
enum SoundTool { eq, punch }

/// Something on the graph that can be dragged: an EQ band, how much Punch
/// does in a band, or where two of its bands split.
enum SoundPart { gain, amount, split }

typedef SoundHandle = ({SoundPart part, int index});

/// '62 Hz', '1.2 kHz'.
String soundHz(double f) => f >= 1000
    ? '${(f / 1000).toStringAsFixed(f % 1000 == 0 ? 0 : 1)} kHz'
    : '${f.round()} Hz';

/// '+2.0 dB'.
String soundDb(double g) {
  final s = g.toStringAsFixed(1);
  return s.startsWith('-') ? (s == '-0.0' ? '+0.0 dB' : '$s dB') : '+$s dB';
}

/// '+0.60×'.
String soundAmount(double a) =>
    '${a < 0 ? '-' : '+'}${a.abs().toStringAsFixed(2)}×';

/// Punch's bands by name when there are the usual four, else by where they
/// lie.
List<String> punchBandNames(List<double> crossoversHz) =>
    crossoversHz.length == 3
    ? const ['Sub', 'Body', 'Mid', 'Air']
    : [
        for (var b = 0; b <= crossoversHz.length; b++)
          b == 0
              ? '< ${soundHz(crossoversHz.first)}'
              : b == crossoversHz.length
              ? '> ${soundHz(crossoversHz.last)}'
              : soundHz(crossoversHz[b - 1]),
      ];

/// The equalizer and Punch on one graph (Settings → Audio & DSP).
///
/// The line is the EQ. Filled areas are only ever Punch, at the frequencies
/// it is lifting (or, in a second colour under the line, holding down) as
/// you hear them. The thin outline is what each band gets on a typical hit,
/// so the graph says where Punch aims while nothing plays; a band it leaves
/// alone has none.
///
/// [tool] decides what a finger moves. Only a touch on a handle is taken,
/// the rest of the graph scrolls the page. A handle that is tapped and not
/// moved asks for a typed value ([onTap]).
class SoundGraph extends StatefulWidget {
  const SoundGraph({
    super.key,
    required this.gains,
    required this.eqOn,
    required this.punch,
    required this.tool,
    required this.meter,
    required this.onMove,
    required this.onEnd,
    required this.onTap,
  });

  /// The EQ's [kEqBands] gains (dB).
  final List<double> gains;
  final bool eqOn;
  final PunchConfig punch;
  final SoundTool tool;

  /// Punch's meter, null while there is nothing to show.
  final ValueListenable<PunchMeter?> meter;

  /// A handle at a new value: dB, amount or Hz.
  final void Function(SoundHandle handle, double value) onMove;

  /// The finger left the handle.
  final VoidCallback onEnd;
  final ValueChanged<SoundHandle> onTap;

  static const height = 268.0;

  @override
  State<SoundGraph> createState() => _SoundGraphState();
}

class _SoundGraphState extends State<SoundGraph> {
  SoundHandle? _active;
  SoundGeometry _geo = SoundGeometry(Size.zero);

  /// From the finger to the handle it grabbed, so nothing jumps.
  Offset _grab = Offset.zero;
  Offset _from = Offset.zero;
  bool _moved = false;

  double _value(SoundHandle h) => switch (h.part) {
    SoundPart.gain => widget.gains[h.index],
    SoundPart.amount => widget.punch.amounts[h.index],
    SoundPart.split => widget.punch.crossoversHz[h.index],
  };

  List<double> get _base =>
      widget.eqOn ? widget.gains : const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

  SoundHandle? _hit(Offset p) => _geo.hit(
    p,
    tool: widget.tool,
    gains: widget.gains,
    base: _base,
    eqOn: widget.eqOn,
    punch: widget.punch,
  );

  void _down(Offset p) {
    final h = _hit(p);
    if (h == null) return;
    _grab =
        _geo.at(h, gains: widget.gains, base: _base, punch: widget.punch) - p;
    _from = p;
    _moved = false;
    setState(() => _active = h);
  }

  void _drag(Offset p) {
    final h = _active;
    if (h == null) return;
    if (!_moved && (p - _from).distance < 6) return;
    _moved = true;
    final at = p + _grab;
    final v = switch (h.part) {
      SoundPart.gain => _geo.gainFor(at.dy),
      SoundPart.amount => _geo.amountFor(
        at.dy,
        eqCurveAt(
          kEqCentresHz,
          _base,
          _geo.bandCentre(widget.punch.crossoversHz, h.index),
        ),
      ),
      SoundPart.split => splitWithin(
        widget.punch.crossoversHz,
        h.index,
        _geo.hzAt(at.dx),
      ),
    };
    if (v != _value(h)) widget.onMove(h, v);
  }

  void _up({required bool cancelled}) {
    final h = _active;
    if (h == null) return;
    setState(() => _active = null);
    if (_moved) {
      widget.onEnd();
    } else if (!cancelled) {
      widget.onTap(h);
    }
  }

  /// A screen reader's step up or down.
  void _nudge(SoundHandle h, int dir) {
    final v = _value(h);
    final next = _step(h, v, dir, widget.punch.crossoversHz);
    if (next == v) return;
    widget.onMove(h, next);
    widget.onEnd();
  }

  @override
  Widget build(BuildContext context) {
    final tones = context.tones;
    final accent = Theme.of(context).colorScheme.primary;
    final colors = _Colors(
      text: tones.text,
      dim: tones.dim,
      grid: tones.edge,
      panel: tones.surface2,
      lift: accent,
      cut: _apart(accent, tones.ink(Tokens.libAlbum), context.warning),
      font: DefaultTextStyle.of(context).style.fontFamily,
    );
    return Container(
      height: SoundGraph.height,
      decoration: BoxDecoration(
        color: tones.bg,
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(color: tones.edge),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          _geo = SoundGeometry(box.biggest);
          return RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: {
              _HandleRecognizer:
                  GestureRecognizerFactoryWithHandlers<_HandleRecognizer>(
                    _HandleRecognizer.new,
                    (r) => r
                      ..takes = ((p) => _hit(p) != null)
                      ..onDown = _down
                      ..onMove = _drag
                      ..onUp = () {
                        _up(cancelled: false);
                      }
                      ..onCancel = () {
                        _up(cancelled: true);
                      },
                  ),
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _LivePainter(
                      geo: _geo,
                      base: List.of(_base),
                      punch: widget.punch,
                      meter: widget.meter,
                      colors: colors,
                    ),
                  ),
                ),
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _GraphPainter(
                      geo: _geo,
                      gains: List.of(widget.gains),
                      base: List.of(_base),
                      eqOn: widget.eqOn,
                      punch: widget.punch,
                      tool: widget.tool,
                      active: _active,
                      colors: colors,
                      onNudge: _nudge,
                      onTap: (h) => widget.onTap(h),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// The second colour: [a], unless it is close to the accent.
  static Color _apart(Color accent, Color a, Color b) {
    double hue(Color c) => HSVColor.fromColor(c).hue;
    final d = (hue(accent) - hue(a)).abs();
    return math.min(d, 360 - d) < 40 ? b : a;
  }
}

double _amount(double a) {
  final (lo, hi) = kPunchRanges['amounts']!;
  final v = (a * 20).round() / 20;
  return v.clamp(lo, hi).toDouble();
}

/// [v] one step up or down, for a screen reader.
double _step(SoundHandle h, double v, int dir, List<double> crossoversHz) =>
    switch (h.part) {
      SoundPart.gain => (v + dir * 0.5).clamp(kEqMinDb, kEqMaxDb).toDouble(),
      SoundPart.amount => _amount(v + dir * 0.05),
      SoundPart.split => splitWithin(
        crossoversHz,
        h.index,
        v * (dir > 0 ? 1.1 : 1 / 1.1),
      ),
    };

/// [hz] as split [k], kept off its neighbours and in range.
double splitWithin(List<double> crossoversHz, int k, double hz) {
  final (rMin, rMax) = kPunchRanges['crossovers_hz']!;
  final lo = k == 0 ? rMin : crossoversHz[k - 1] * kPunchCrossoverGap;
  final hi = k == crossoversHz.length - 1
      ? rMax
      : crossoversHz[k + 1] / kPunchCrossoverGap;
  if (hi <= lo) return crossoversHz[k];
  return double.parse(hz.toStringAsPrecision(3)).clamp(lo, hi).toDouble();
}

/// Where frequencies and gains are on the graph.
@visibleForTesting
class SoundGeometry {
  SoundGeometry(this.size);

  final Size size;

  /// A little past the EQ's outer bands, and past its ±12 dB.
  static const minHz = 24.0, maxHz = 20500.0, rangeDb = 14.0;
  static const _left = 28.0, _right = 6.0, _top = 28.0, _bottom = 34.0;

  double get left => _left;
  double get right => size.width - _right;
  double get top => _top;
  double get bottom => size.height - _bottom;

  static final double _lnMin = math.log(minHz), _lnMax = math.log(maxHz);

  double x(double hz) =>
      left +
      (math.log(hz.clamp(minHz, maxHz)) - _lnMin) /
          (_lnMax - _lnMin) *
          (right - left);

  double hzAt(double x) =>
      math.exp(_lnMin + (x - left) / (right - left) * (_lnMax - _lnMin));

  double y(double db) =>
      top +
      (rangeDb - db.clamp(-rangeDb, rangeDb)) / (2 * rangeDb) * (bottom - top);

  double dbAt(double y) => rangeDb - (y - top) / (bottom - top) * 2 * rangeDb;

  /// A band's gain with the handle at [y]: one decimal, and 0 when close.
  double gainFor(double y) {
    final g = (dbAt(y) * 10).round() / 10;
    return g.abs() <= 0.4 ? 0 : g.clamp(kEqMinDb, kEqMaxDb).toDouble();
  }

  /// A Punch amount with the handle at [y], over an EQ at [base] dB there.
  double amountFor(double y, double base) =>
      _amount((dbAt(y) - base) / kPunchReachDb);

  /// The middle of band [b] on the graph (Hz).
  double bandCentre(List<double> crossoversHz, int b) => math.sqrt(
    (b == 0 ? minHz : crossoversHz[b - 1]) *
        (b == crossoversHz.length ? maxHz : crossoversHz[b]),
  );

  Offset at(
    SoundHandle h, {
    required List<double> gains,
    required List<double> base,
    required PunchConfig punch,
  }) {
    switch (h.part) {
      case SoundPart.gain:
        return Offset(x(kEqCentresHz[h.index]), y(gains[h.index]));
      case SoundPart.amount:
        final hz = bandCentre(punch.crossoversHz, h.index);
        return Offset(
          x(hz),
          y(
            eqCurveAt(kEqCentresHz, base, hz) +
                punch.amounts[h.index] * kPunchReachDb,
          ),
        );
      case SoundPart.split:
        return Offset(x(punch.crossoversHz[h.index]), bottom);
    }
  }

  /// The handle a finger at [p] takes, if any.
  SoundHandle? hit(
    Offset p, {
    required SoundTool tool,
    required List<double> gains,
    required List<double> base,
    required bool eqOn,
    required PunchConfig punch,
  }) {
    Offset of(SoundHandle h) => at(h, gains: gains, base: base, punch: punch);
    if (tool == SoundTool.eq) {
      if (!eqOn) return null;
      SoundHandle? best;
      var bestDx = 24.0;
      for (var i = 0; i < kEqBands; i++) {
        final h = (part: SoundPart.gain, index: i);
        final d = of(h) - p;
        if (d.dx.abs() < bestDx && d.dy.abs() < 30) {
          bestDx = d.dx.abs();
          best = h;
        }
      }
      return best;
    }
    if (!punch.enabled) return null;
    SoundHandle? best;
    var near = 26.0;
    for (var b = 0; b < punch.bands; b++) {
      final h = (part: SoundPart.amount, index: b);
      final d = (of(h) - p).distance;
      if (d < near) {
        near = d;
        best = h;
      }
    }
    if (best != null) return best;
    var bestDx = 14.0;
    for (var k = 0; k < punch.crossoversHz.length; k++) {
      final h = (part: SoundPart.split, index: k);
      final dx = (of(h).dx - p.dx).abs();
      if (dx < bestDx) {
        bestDx = dx;
        best = h;
      }
    }
    if (best != null) return best;
    for (var b = 0; b < punch.bands; b++) {
      final h = (part: SoundPart.amount, index: b);
      final lo = b == 0 ? left : x(punch.crossoversHz[b - 1]);
      final hi = b == punch.bands - 1 ? right : x(punch.crossoversHz[b]);
      if (p.dx >= lo && p.dx <= hi && (of(h).dy - p.dy).abs() < 24) return h;
    }
    return null;
  }
}

/// Takes a touch at once when it lands on a handle, so the page under it
/// doesn't scroll away with it, and leaves every other touch alone.
class _HandleRecognizer extends OneSequenceGestureRecognizer {
  late bool Function(Offset) takes;
  late ValueChanged<Offset> onDown, onMove;
  late VoidCallback onUp, onCancel;
  int? _pointer;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_pointer != null || !takes(event.localPosition)) return;
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    resolve(GestureDisposition.accepted);
    onDown(event.localPosition);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      onMove(event.localPosition);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointer = null;
      stopTrackingPointer(event.pointer);
      event is PointerUpEvent ? onUp() : onCancel();
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    if (pointer == _pointer) {
      _pointer = null;
      onCancel();
    }
    super.rejectGesture(pointer);
  }

  @override
  String get debugDescription => 'sound graph handle';
}

class _Colors {
  const _Colors({
    required this.text,
    required this.dim,
    required this.grid,
    required this.panel,
    required this.lift,
    required this.cut,
    this.font,
  });

  final Color text, dim, grid, panel, lift, cut;
  final String? font;

  @override
  bool operator ==(Object other) =>
      other is _Colors &&
      other.text == text &&
      other.dim == dim &&
      other.grid == grid &&
      other.panel == panel &&
      other.lift == lift &&
      other.cut == cut &&
      other.font == font;

  @override
  int get hashCode => Object.hash(text, dim, grid, panel, lift, cut, font);
}

/// The graph's columns: every 3 px, with the EQ and Punch's shares there.
class _Columns {
  _Columns(SoundGeometry geo, List<double> base, List<double> crossoversHz) {
    for (var px = geo.left; px < geo.right + 3; px += 3) {
      final at = math.min(px, geo.right);
      final hz = geo.hzAt(at);
      x.add(at);
      eq.add(eqCurveAt(kEqCentresHz, base, hz));
      shares.add(punchBandShares(crossoversHz, hz));
    }
  }

  final x = <double>[], eq = <double>[];
  final shares = <List<double>>[];

  /// The area between the EQ and the EQ plus [gains]: the part above it, or
  /// ([below]) the part under it.
  Path area(SoundGeometry geo, List<double> gains, {required bool below}) {
    final p = Path();
    final edge = <Offset>[];
    for (var i = 0; i < x.length; i++) {
      final g = punchGainAt(shares[i], gains);
      final part = below ? math.min(g, 0.0) : math.max(g, 0.0);
      edge.add(Offset(x[i], geo.y(eq[i] + part)));
    }
    p.moveTo(x.first, geo.y(eq.first));
    for (final o in edge) {
      p.lineTo(o.dx, o.dy);
    }
    for (var i = x.length - 1; i >= 0; i--) {
      p.lineTo(x[i], geo.y(eq[i]));
    }
    return p..close();
  }
}

/// What moves with the music: Punch's fill, each band's level against its
/// recent average, and what the output gives back.
class _LivePainter extends CustomPainter {
  _LivePainter({
    required this.geo,
    required this.base,
    required this.punch,
    required this.meter,
    required this.colors,
  }) : super(repaint: meter);

  final SoundGeometry geo;
  final List<double> base;
  final PunchConfig punch;
  final ValueListenable<PunchMeter?> meter;
  final _Colors colors;

  late final _Columns _columns = _Columns(geo, base, punch.crossoversHz);

  @override
  void paint(Canvas canvas, Size size) {
    final m = meter.value;
    if (!punch.enabled || size.width < 80) return;

    // The output strip along the top: headroom, then the limiter, eaten
    // from the right over a 12 dB scale.
    final strip = Rect.fromLTRB(geo.left, 7, geo.right, 10);
    void bar(double from, double to, Color c) {
      final r = Rect.fromLTRB(
        strip.right - strip.width * (to / 12).clamp(0, 1),
        strip.top,
        strip.right - strip.width * (from / 12).clamp(0, 1),
        strip.bottom,
      );
      if (r.width > 0.5) canvas.drawRect(r, Paint()..color = c);
    }

    canvas.drawRect(strip, Paint()..color = colors.panel);
    if (m == null || !m.active) return;
    final head = -math.min(m.headroomDb, 0.0);
    final lim = -math.min(m.limiterDb, 0.0);
    bar(0, head, colors.dim);
    bar(head, head + lim, colors.cut);

    for (final below in const [false, true]) {
      if (!m.bands.any((g) => below ? g < -0.1 : g > 0.1)) continue;
      final c = below ? colors.cut : colors.lift;
      canvas.drawPath(
        _columns.area(geo, m.bands, below: below),
        Paint()..color = c.withValues(alpha: 0.42),
      );
    }

    // Each band's level now, and a mark at its recent average: a hit is the
    // bar passing the mark.
    if (m.levels.length != punch.bands || m.averages.length != punch.bands) {
      return;
    }
    double part(double db) => ((db + 60) / 60).clamp(0.0, 1.0);
    for (var b = 0; b < punch.bands; b++) {
      final lo = (b == 0 ? geo.left : geo.x(punch.crossoversHz[b - 1])) + 3;
      final hi =
          (b == punch.bands - 1 ? geo.right : geo.x(punch.crossoversHz[b])) - 3;
      if (hi <= lo) continue;
      final y = size.height - 9;
      Rect to(double f) => Rect.fromLTRB(lo, y, lo + (hi - lo) * f, y + 3);
      canvas.drawRect(to(1), Paint()..color = colors.panel);
      canvas.drawRect(
        to(part(m.levels[b])),
        Paint()..color = m.levels[b] > m.averages[b] ? colors.lift : colors.dim,
      );
      final avg = to(part(m.averages[b])).right;
      canvas.drawRect(
        Rect.fromLTRB(avg - 1, y - 2, avg + 1, y + 5),
        Paint()..color = colors.text,
      );
    }
  }

  @override
  bool shouldRepaint(_LivePainter old) =>
      old.geo.size != geo.size ||
      old.punch != punch ||
      old.colors != colors ||
      !listEquals(old.base, base);
}

/// Everything that only changes by hand.
class _GraphPainter extends CustomPainter {
  _GraphPainter({
    required this.geo,
    required this.gains,
    required this.base,
    required this.eqOn,
    required this.punch,
    required this.tool,
    required this.active,
    required this.colors,
    required this.onNudge,
    required this.onTap,
  });

  final SoundGeometry geo;
  final List<double> gains, base;
  final bool eqOn;
  final PunchConfig punch;
  final SoundTool tool;
  final SoundHandle? active;
  final _Colors colors;
  final void Function(SoundHandle, int) onNudge;
  final ValueChanged<SoundHandle> onTap;

  Offset _at(SoundHandle h) =>
      geo.at(h, gains: gains, base: base, punch: punch);

  TextPainter _text(String s, Color c, {double size = 10, FontWeight? w}) =>
      TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(
            color: c,
            fontFamily: colors.font,
            fontSize: size,
            fontWeight: w ?? FontWeight.w500,
            fontFeatures: const [ui.FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 80) return;
    final onEq = tool == SoundTool.eq;

    // dB lines at ±6 and ±12.
    for (final db in const [12.0, 6.0, 0.0, -6.0, -12.0]) {
      final y = geo.y(db);
      canvas.drawLine(
        Offset(geo.left, y),
        Offset(geo.right, y),
        Paint()
          ..color = colors.grid.withValues(alpha: db == 0 ? 0.9 : 0.4)
          ..strokeWidth = db == 0 ? 1 : 0.7,
      );
      final t = _text(
        db > 0 ? '+${db.round()}' : '${db.round()}',
        colors.dim,
        size: 9,
      )..layout();
      t.paint(canvas, Offset(geo.left - 5 - t.width, y - t.height / 2));
    }
    // Frequencies, one a decade-ish so they never touch.
    for (final hz in const [31.0, 125.0, 500.0, 2000.0, 8000.0]) {
      final t = _text(
        hz >= 1000 ? '${(hz / 1000).round()}k' : '${hz.round()}',
        colors.dim,
        size: 9,
      )..layout();
      t.paint(canvas, Offset(geo.x(hz) - t.width / 2, geo.bottom + 5));
    }

    final columns = _Columns(geo, base, punch.crossoversHz);
    if (punch.enabled || !onEq) {
      _punch(canvas, size, columns, on: punch.enabled, front: !onEq);
    }

    // The EQ. Off, it plays flat: the line lies on 0 and the curve waits,
    // faint, where it was left.
    if (!eqOn && gains.any((g) => g != 0)) {
      _line(canvas, gains, colors.dim.withValues(alpha: 0.45), 1.4);
    }
    _line(
      canvas,
      base,
      eqOn ? colors.text : colors.dim.withValues(alpha: 0.8),
      onEq ? 2.4 : 1.6,
    );
    if (onEq) {
      for (var i = 0; i < kEqBands; i++) {
        final h = (part: SoundPart.gain, index: i);
        final o = _at(h);
        final on = active == h;
        canvas
          ..drawCircle(
            o,
            on ? 8 : 5.5,
            Paint()..color = eqOn ? colors.text : colors.dim,
          )
          ..drawCircle(o, on ? 5 : 3, Paint()..color = colors.panel);
      }
    } else {
      _amounts(canvas);
    }
    if (active != null) _bubble(canvas, active!);
  }

  void _line(Canvas canvas, List<double> g, Color c, double width) {
    final p = Path();
    for (var px = geo.left; px < geo.right + 2; px += 2) {
      final x = math.min(px, geo.right);
      final y = geo.y(eqCurveAt(kEqCentresHz, g, geo.hzAt(x)));
      px == geo.left ? p.moveTo(x, y) : p.lineTo(x, y);
    }
    canvas.drawPath(
      p,
      Paint()
        ..color = c
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeJoin = StrokeJoin.round,
    );
  }

  void _punch(
    Canvas canvas,
    Size size,
    _Columns columns, {
    required bool on,
    required bool front,
  }) {
    final names = punchBandNames(punch.crossoversHz);
    final splits = [for (final f in punch.crossoversHz) geo.x(f)];
    for (final (k, x) in splits.indexed) {
      final held = active == (part: SoundPart.split, index: k);
      canvas.drawLine(
        Offset(x, geo.top - 14),
        Offset(x, geo.bottom),
        Paint()
          ..color = held
              ? colors.text
              : colors.dim.withValues(alpha: front && on ? 0.6 : 0.25)
          ..strokeWidth = held ? 1.6 : 1,
      );
      if (front) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset(x, geo.bottom - 7),
              width: held ? 9 : 7,
              height: held ? 18 : 14,
            ),
            const Radius.circular(4),
          ),
          Paint()..color = on ? colors.dim : colors.grid,
        );
      }
    }
    for (var b = 0; b < punch.bands; b++) {
      final lo = b == 0 ? geo.left : splits[b - 1];
      final hi = b == punch.bands - 1 ? geo.right : splits[b];
      if (hi - lo < 14) continue;
      final idle = !on || punch.amounts[b] == 0;
      final t = _text(
        names[b],
        idle ? colors.dim : colors.text,
        w: FontWeight.w600,
      )..layout(maxWidth: hi - lo - 4);
      t.paint(canvas, Offset((lo + hi - t.width) / 2, geo.top - 14));
    }

    // Where it aims.
    final reach = [
      for (var b = 0; b < punch.bands; b++) punchReachDb(punch, b),
    ];
    for (final below in const [false, true]) {
      if (!reach.any((g) => below ? g < 0 : g > 0)) continue;
      final c = !on ? colors.dim : (below ? colors.cut : colors.lift);
      final p = Path();
      var pen = false;
      for (var i = 0; i < columns.x.length; i++) {
        final g = punchGainAt(columns.shares[i], reach);
        if (below ? g > -0.15 : g < 0.15) {
          pen = false;
          continue;
        }
        final y = geo.y(columns.eq[i] + g);
        pen ? p.lineTo(columns.x[i], y) : p.moveTo(columns.x[i], y);
        pen = true;
      }
      canvas
        ..drawPath(
          columns.area(geo, reach, below: below),
          Paint()..color = c.withValues(alpha: 0.07),
        )
        ..drawPath(
          p,
          Paint()
            ..color = c.withValues(alpha: front ? 0.8 : 0.45)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
    }
  }

  void _amounts(Canvas canvas) {
    for (var b = 0; b < punch.bands; b++) {
      final h = (part: SoundPart.amount, index: b);
      final o = _at(h);
      final a = punch.amounts[b];
      final held = active == h;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: o,
            width: held ? 30 : 24,
            height: held ? 9 : 7,
          ),
          const Radius.circular(5),
        ),
        Paint()
          ..color = !punch.enabled || a == 0
              ? colors.dim
              : (a < 0 ? colors.cut : colors.lift),
      );
    }
  }

  /// The value, above the finger rather than under it.
  void _bubble(Canvas canvas, SoundHandle h) {
    final o = h.part == SoundPart.split
        ? Offset(_at(h).dx, geo.top + 66)
        : _at(h);
    final t = _text(_label(h), colors.panel, size: 12, w: FontWeight.w700)
      ..layout();
    final w = t.width + 16, high = t.height + 8;
    final x = (o.dx - w / 2).clamp(2.0, geo.size.width - w - 2);
    final above = o.dy - 34 - high;
    final y = above < 2 ? o.dy + 26 : above;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, w, high),
        const Radius.circular(8),
      ),
      Paint()..color = colors.text,
    );
    t.paint(canvas, Offset(x + 8, y + 4));
  }

  String _label(SoundHandle h) => switch (h.part) {
    SoundPart.gain =>
      '${soundHz(kEqCentresHz[h.index])}  ${soundDb(gains[h.index])}',
    SoundPart.amount =>
      '${punchBandNames(punch.crossoversHz)[h.index]}  '
          '${soundAmount(punch.amounts[h.index])}',
    SoundPart.split => soundHz(punch.crossoversHz[h.index]),
  };

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final onEq = tool == SoundTool.eq;
    final names = punchBandNames(punch.crossoversHz);
    final can = onEq ? eqOn : punch.enabled;
    final handles = <SoundHandle>[
      if (onEq)
        for (var i = 0; i < kEqBands; i++) (part: SoundPart.gain, index: i)
      else ...[
        for (var b = 0; b < punch.bands; b++)
          (part: SoundPart.amount, index: b),
        for (var k = 0; k < punch.crossoversHz.length; k++)
          (part: SoundPart.split, index: k),
      ],
    ];
    String said(SoundHandle h, int dir) {
      final v = switch (h.part) {
        SoundPart.gain => gains[h.index],
        SoundPart.amount => punch.amounts[h.index],
        SoundPart.split => punch.crossoversHz[h.index],
      };
      final to = dir == 0 ? v : _step(h, v, dir, punch.crossoversHz);
      return switch (h.part) {
        SoundPart.gain => soundDb(to),
        SoundPart.amount => soundAmount(to),
        SoundPart.split => soundHz(to),
      };
    }

    return [
      for (final h in handles)
        CustomPainterSemantics(
          rect: Rect.fromCenter(center: _at(h), width: 32, height: 44),
          properties: SemanticsProperties(
            label: switch (h.part) {
              SoundPart.gain => 'Equalizer, ${soundHz(kEqCentresHz[h.index])}',
              SoundPart.amount => 'Punch, ${names[h.index]}',
              SoundPart.split =>
                'Split between ${names[h.index]} and ${names[h.index + 1]}',
            },
            value: said(h, 0),
            increasedValue: said(h, 1),
            decreasedValue: said(h, -1),
            slider: true,
            enabled: can,
            textDirection: TextDirection.ltr,
            onTap: can ? () => onTap(h) : null,
            onIncrease: can ? () => onNudge(h, 1) : null,
            onDecrease: can ? () => onNudge(h, -1) : null,
          ),
        ),
    ];
  };

  @override
  bool shouldRebuildSemantics(_GraphPainter old) => shouldRepaint(old);

  @override
  bool shouldRepaint(_GraphPainter old) =>
      old.geo.size != geo.size ||
      old.eqOn != eqOn ||
      old.punch != punch ||
      old.tool != tool ||
      old.active != active ||
      old.colors != colors ||
      !listEquals(old.gains, gains) ||
      !listEquals(old.base, base);
}
