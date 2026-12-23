import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../queue_entry.dart';

/// The covers on their way from the queue's list to the stops of the road, or
/// back: where each stood, and how far they have got.
class CoverFlight {
  CoverFlight(this.t);

  /// 0 where they were, 1 where they belong.
  final Animation<double> t;
  Map<QueueEntry, Rect> _from = const {};

  /// Notes where the covers under [context] stand now.
  void leave(BuildContext context) {
    final from = Map<QueueEntry, Rect>.identity();
    void look(Element e) {
      if (e.widget case FlyingCover(:final row)) {
        final box = e.renderObject;
        if (box is _RenderFlyingCover && box.attached && box.hasSize) {
          // One still on its way turns round where it is.
          final at = box._at ?? _seen(box);
          if (at != null) from.putIfAbsent(row, () => at);
        }
        return;
      }
      e.visitChildren(look);
    }

    context.visitChildElements(look);
    _from = from;
  }

  /// Where [box] is on the screen, or null when scrolled out of its view.
  static Rect? _seen(RenderBox box) {
    Rect place(RenderBox b) =>
        MatrixUtils.transformRect(b.getTransformTo(null), Offset.zero & b.size);
    final at = place(box);
    final view = RenderAbstractViewport.maybeOf(box);
    return view is RenderBox && !place(view as RenderBox).overlaps(at)
        ? null
        : at;
  }

  /// What belongs to a cover comes once the cover is nearly there.
  late final _rest = t.drive(
    CurveTween(curve: const Interval(.4, 1, curve: Curves.easeOut)),
  );

  /// 0 to 1 as the covers arrive.
  Animation<double> get arrival => _rest;

  static Widget rest(CoverFlight? flight, Widget child) => flight == null
      ? child
      : FadeTransition(opacity: flight._rest, child: child);
}

/// A cover that takes part. It is laid out where it belongs from the start and
/// only painted on its way there, so a flight costs no layout and no build.
class FlyingCover extends SingleChildRenderObjectWidget {
  const FlyingCover({
    super.key,
    required this.row,
    required this.order,
    required this.flight,
    required Widget super.child,
  });

  final QueueEntry row;

  /// Its place in the row of songs: the next one leaves first.
  final int order;

  /// Null for a second showing of the same song.
  final CoverFlight? flight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFlyingCover(flight, row, order);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderFlyingCover)
    ..flight = flight
    ..row = row
    ..order = order;
}

class _RenderFlyingCover extends RenderProxyBox {
  _RenderFlyingCover(this._flight, this.row, this.order);

  QueueEntry row;
  int order;

  /// Where it was last painted on its way.
  Rect? _at;
  CoverFlight? _flight;
  set flight(CoverFlight? v) {
    if (v == _flight) return;
    if (attached) {
      _flight?.t.removeListener(markNeedsPaint);
      v?.t.addListener(markNeedsPaint);
    }
    _flight = v;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _flight?.t.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _flight?.t.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _at = null;
    final flight = _flight, all = flight?.t.value ?? 1;
    if (flight == null || all >= 1) {
      layer = null;
      return super.paint(context, offset);
    }
    final part = ((all - math.min(order, 8) * .05) / .6).clamp(0.0, 1.0);
    // Nobody sees it arrive: it doesn't set out.
    final to = CoverFlight._seen(this);
    if (to == null) return;
    // Quick to its height, then across: they swing into the road rather than
    // slide over it.
    final up = Curves.easeOutCubic.transform(part);
    final over = Curves.easeInOutCubic.transform(part);
    // One that wasn't on screen grows where it belongs.
    final from = flight._from[row] ?? to.center & Size.zero;
    final scale = math.max(.01, from.width / to.width * (1 - up) + up);
    final c = size.center(Offset.zero);
    final way = from.center - to.center;
    _at = Rect.fromCenter(
      center: to.center + Offset(way.dx * (1 - over), way.dy * (1 - up)),
      width: to.width * scale,
      height: to.height * scale,
    );
    layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.translationValues(
          c.dx + way.dx * (1 - over),
          c.dy + way.dy * (1 - up),
          0,
        )
        ..scaleByDouble(scale, scale, 1, 1)
        ..translateByDouble(-c.dx, -c.dy, 0, 1),
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer : null,
    );
  }
}
