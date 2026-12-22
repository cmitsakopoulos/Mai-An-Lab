import 'dart:math' as math;

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

Map<String, Object?> household(int others, {int phones = 0}) => {
  'nodes': [
    {'uid': 'me', 'here': true, 'role': 'companion', 'songs': 9000},
    for (var i = 0; i < others; i++)
      {
        'uid': 'd$i',
        'role': i < phones ? 'phone' : 'companion',
        'songs': 1000 * i,
      },
  ],
};

void main() {
  for (final (w, h) in [(760.0, 360.0), (360.0, 250.0)]) {
    for (var k = 0; k <= 11; k++) {
      test('$k others in $w×$h: inside, centred, apart', () {
        final l = layoutGraph(
          household(k, phones: k ~/ 2),
          w: w,
          h: h,
        );
        expect(l.places, hasLength(k + 1));
        final s = l.scale;
        final halfW = math.max(22 * s, 60 * s);
        var x0 = double.infinity, x1 = -double.infinity;
        var y0 = double.infinity, y1 = -double.infinity;
        for (final p in l.places.values) {
          x0 = math.min(x0, p.x - halfW);
          x1 = math.max(x1, p.x + halfW);
          y0 = math.min(y0, p.y - 22 * s * 1.25);
          y1 = math.max(y1, p.y + 22 * s * 1.2 + 34 * s);
        }
        // Equal margins.
        expect(x0, closeTo(w - x1, 0.01));
        expect(y0, closeTo(h - y1, 0.01));
        expect(x0, greaterThanOrEqualTo(-0.01));
        // No two devices on top of each other.
        final ps = l.places.values.toList();
        for (var i = 0; i < ps.length; i++) {
          for (var j = i + 1; j < ps.length; j++) {
            final d = math.sqrt(
              math.pow(ps[i].x - ps[j].x, 2) + math.pow(ps[i].y - ps[j].y, 2),
            );
            expect(d, greaterThan(ps[i].r + ps[j].r), reason: '$i/$j');
          }
        }
      });
    }
  }

  test('two rings: phones outside, computers inside', () {
    final l = layoutGraph(household(8, phones: 4), w: 760, h: 360);
    final c = l.places['me']!;
    double dist(String u) {
      final p = l.places[u]!;
      return math.sqrt(math.pow(p.x - c.x, 2) + math.pow(p.y - c.y, 2));
    }

    expect(dist('d0'), greaterThan(dist('d7')));
    expect(l.crowded, isTrue);
    expect(l.scale, lessThan(1));
  });

  test('withLayout adds the Companion layout', () {
    final g = withLayout(household(3));
    final lay = g['layout'] as Map;
    expect(lay['w'], 760.0);
    expect((lay['nodes'] as Map).keys, containsAll(['me', 'd0', 'd1', 'd2']));
  });

  test('withLayout in the box the page asks for, within reason', () {
    final lay = withLayout(household(6), w: 420, h: 290)['layout'] as Map;
    expect((lay['w'], lay['h']), (420.0, 290.0));
    for (final p in (lay['nodes'] as Map).values.cast<Map>()) {
      expect(p['x'], inInclusiveRange(20, 400));
      expect(p['y'], inInclusiveRange(15, 260));
    }
    final odd = withLayout(household(1), w: 5, h: 1e9)['layout'] as Map;
    expect((odd['w'], odd['h']), (280.0, 2000.0));
  });
}
