import 'dart:math' as math;

import 'package:mai_an_core/song_road.dart';
import 'package:test/test.dart';

void main() {
  RoadBox cover(RoadStop s, [double extra = 3]) => RoadBox(
    s.at.x - s.size / 2 - extra,
    s.at.y - s.size / 2 - extra,
    s.size + extra * 2,
    s.size + extra * 2,
  );

  /// Everything drawn while nothing is selected, or while [picked] is.
  void check(SongRoad r, String why, {int? picked}) {
    final labels = <(String, RoadBox)>[
      if (picked == null)
        for (final (i, s) in r.stops.indexed)
          if (s.label case final l?) ('stop $i', l),
      for (final (i, t) in r.turns.indexed)
        if (i != picked) ('turn $i', t.label),
      if (picked != null)
        for (final (i, s) in r.turns[picked].stops.indexed)
          ('preview $i', s.label!),
    ];
    final covers = <(String, RoadBox)>[
      for (final (i, s) in r.stops.indexed)
        if (picked == null || i == 0) ('cover $i', cover(s)),
      for (final (i, t) in r.turns.indexed)
        ('sign $i', RoadBox(t.sign.x - 18, t.sign.y - 18, 36, 36)),
    ];
    for (final (i, (name, box)) in labels.indexed) {
      expect(box.width, greaterThan(60), reason: '$why: $name is too narrow');
      expect(box.left, greaterThanOrEqualTo(0), reason: '$why: $name');
      expect(box.right, lessThanOrEqualTo(r.width), reason: '$why: $name');
      expect(box.top, greaterThanOrEqualTo(0), reason: '$why: $name');
      for (final (other, b) in [...labels.skip(i + 1), ...covers]) {
        expect(box.overlaps(b), isFalse, reason: '$why: $name on $other');
      }
      // Off every road.
      const half = SongRoad.roadWidth / 2;
      // While a route is picked the main road ends at the next song.
      final top = picked == null
          ? 0.0
          : (r.stops.firstOrNull?.at.y ?? r.fork.y) - 26;
      final main = RoadBox(r.start.x - half, top, half * 2, r.height - top);
      expect(box.overlaps(main), isFalse, reason: '$why: $name on the road');
      for (final t in r.turns) {
        for (var k = 0; k <= 40; k++) {
          final p = t.at(k / 40);
          final dot = RoadBox(p.x - half, p.y - half, half * 2, half * 2);
          expect(box.overlaps(dot), isFalse, reason: '$why: $name on a turn');
        }
      }
    }
    // The playing song's names, wherever it is.
    for (var k = 0; k <= 20; k++) {
      final box = r.nowLabel(r.at(k / 20).y);
      expect(box.bottom, lessThanOrEqualTo(r.height + .01), reason: why);
      for (final (name, b) in [...labels, ...covers]) {
        expect(box.overlaps(b), isFalse, reason: '$why: playing on $name');
      }
      for (final t in r.turns) {
        for (var j = 1; j <= 40; j++) {
          final p = t.at(j / 40);
          final inside =
              p.x + 7 > box.left &&
              p.x - 7 < box.right &&
              p.y > box.top &&
              p.y < box.bottom;
          expect(inside, isFalse, reason: '$why: playing on a turn');
        }
      }
    }
  }

  test('nothing touches anything, on every size', () {
    for (final (w, h) in [
      (320.0, 300.0),
      (330.0, 260.0),
      (360.0, 330.0),
      (390.0, 480.0),
      (412.0, 560.0),
      (640.0, 900.0),
      (280.0, 300.0),
    ]) {
      for (final scale in [.85, 1.0, 1.3, 1.6, 2.4, 3.1]) {
        for (final stops in [0, 1, 2, 8, 12]) {
          for (final turns in [0, 1, 2]) {
            final r = SongRoad.lay(
              width: w,
              height: h,
              stops: stops,
              turns: turns,
              textScale: scale,
            );
            final why = '$w×$h, $scale×, $stops stops, $turns turns';
            check(r, why);
            for (var i = 0; i < turns; i++) {
              check(r, '$why, $i picked', picked: i);
            }
            expect(r.start.y - r.fork.y, greaterThan(60), reason: why);
            expect(r.stops, hasLength(stops));
            expect(r.turns, hasLength(turns));
          }
        }
      }
    }
  });

  test('the fork, the turnings and the next song show without scrolling', () {
    for (final h in [280.0, 330.0, 480.0, 700.0]) {
      final r = SongRoad.lay(width: 390, height: h, stops: 8, turns: 2);
      final top = r.height - r.view;
      for (final y in [
        r.fork.y,
        r.stops.first.at.y - 26,
        for (final t in r.turns) t.label.top,
      ]) {
        expect(y, greaterThan(top), reason: '$h');
      }
    }
  });

  test('progress and height are each other\'s inverse', () {
    final r = SongRoad.lay(width: 390, height: 500, stops: 3);
    for (final t in [0.0, .25, .5, 1.0]) {
      expect(r.progressAt(r.at(t).y), closeTo(t, 1e-9));
    }
    expect(r.progressAt(-1000), 1);
    expect(r.progressAt(5000), 0);
  });

  test(
    'one way on its own turns left, or mirrored right; two never change',
    () {
      SongRoad lay(int turns, bool mirrored) => SongRoad.lay(
        width: 390,
        height: 500,
        stops: 4,
        turns: turns,
        mirrored: mirrored,
      );
      expect(lay(1, false).turns.single.left, isTrue);
      final right = lay(1, true);
      expect(right.turns.single.left, isFalse);
      check(right, 'mirrored');
      check(right, 'mirrored, picked', picked: 0);
      // Where the second of two stands: a road that stays doesn't move.
      expect(right.turns.single.toJson(), lay(2, false).turns[1].toJson());
      expect(lay(2, true).toJson(), lay(2, false).toJson());
    },
  );

  test('one song more only adds; the same input gives the same road', () {
    String j(int stops) =>
        '${SongRoad.lay(width: 390, height: 500, stops: stops, turns: 2).toJson()}';
    expect(j(5), j(5));
    final a = SongRoad.lay(width: 390, height: 500, stops: 5);
    final b = SongRoad.lay(width: 390, height: 500, stops: 6);
    double up(SongRoad r, double y) => r.height - y;
    for (var k = 0; k < 5; k++) {
      expect(up(a, a.stops[k].at.y), closeTo(up(b, b.stops[k].at.y), 1e-9));
    }
    expect(math.max(a.height, b.height), b.height);
  });
}
