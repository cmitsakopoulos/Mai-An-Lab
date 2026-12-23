// Settings → Audio & DSP's graph: the curves it draws are what Punch does,
// what a finger can take hold of, and that the page still scrolls.
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/player/dsp.dart';
import 'package:mai_an_lab/player/punch.dart';
import 'package:mai_an_lab/player/sound_curves.dart';
import 'package:mai_an_lab/settings/sound_graph.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:maian_native/maian_native.dart' show PunchMeter;

const _flat = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];

void main() {
  group('curves', () {
    const splits = [120.0, 500.0, 3000.0];

    test('the bands add up to the song at every frequency', () {
      for (var hz = 25.0; hz < 20000; hz *= 1.3) {
        final shares = punchBandShares(splits, hz);
        expect(shares.length, 4);
        expect(shares.reduce((a, b) => a + b), closeTo(1, 1e-9));
        expect(punchGainAt(shares, const [0, 0, 0, 0]), closeTo(0, 1e-9));
      }
    });

    test('a lifted band is lifted where it lies, half-way at its split', () {
      double at(double hz) =>
          punchGainAt(punchBandShares(splits, hz), const [8, 0, 0, 0]);
      expect(at(40), closeTo(8, 0.1));
      expect(at(1000), closeTo(0, 0.05));
      expect(at(120), inInclusiveRange(4, 6));
    });

    test('the outline never passes the most a hit may get', () {
      final heavy = kPunchPresets['Heavy']!;
      expect(punchReachDb(heavy, 0), closeTo(7.2, 1e-9));
      expect(punchReachDb(heavy.copyWith(maxBoostDb: 3), 0), 3);
      expect(punchReachDb(kPunchPresets['Tame']!, 0), closeTo(-3.2, 1e-9));
    });

    test('loudness: flat is 0, a flat lift is itself, treble beats sub', () {
      expect(eqLoudnessDb(_flat), closeTo(0, 1e-9));
      expect(eqLoudnessDb(List.filled(10, 4)), closeTo(4, 1e-9));
      expect(
        eqLoudnessDb([..._flat]..[7] = 6),
        greaterThan(eqLoudnessDb([..._flat]..[0] = 6)),
      );
    });

    test('Compare follows what Punch does to the level', () {
      const c = PunchConfig(enabled: true, outputDb: -1);
      final l = PunchLoudness();
      expect(l.db, 0);
      for (var i = 0; i < 50; i++) {
        l.add(_meter(bands: const [2, 2, 2, 2], headroom: -3), c);
      }
      expect(l.db, closeTo(-2, 1e-6));
      l.clear();
      expect(l.db, 0);
    });
  });

  group('geometry', () {
    final g = SoundGeometry(const Size(340, 266));

    test('positions and values are each other’s inverse; 0 catches', () {
      expect(g.hzAt(g.x(500)), closeTo(500, 1e-6));
      expect(g.gainFor(g.y(3.4)), 3.4);
      expect(g.gainFor(g.y(0.3)), 0);
      expect(g.gainFor(-50), kEqMaxDb);
      expect(g.amountFor(g.y(2 + 0.6 * kPunchReachDb), 2), closeTo(0.6, 1e-9));
    });

    test('a split stays off its neighbours', () {
      const c = [120.0, 500.0, 3000.0];
      expect(splitWithin(c, 1, 130), 150);
      expect(splitWithin(c, 1, 9000), 2400);
      expect(splitWithin(c, 0, 1), 30);
    });

    SoundHandle? hit(Offset p, SoundTool tool, {bool on = true}) => g.hit(
      p,
      tool: tool,
      gains: _flat,
      base: _flat,
      eqOn: on,
      punch: PunchConfig(enabled: on),
    );

    test('only a handle is taken', () {
      final k1 = Offset(g.x(1000), g.y(0));
      expect(hit(k1, SoundTool.eq), (part: SoundPart.gain, index: 5));
      expect(hit(k1.translate(0, 60), SoundTool.eq), isNull);
      expect(hit(k1, SoundTool.eq, on: false), isNull);
      expect(hit(Offset(g.x(500), g.bottom - 10), SoundTool.punch), (
        part: SoundPart.split,
        index: 1,
      ));
      expect(
        hit(
          Offset(g.x(g.bandCentre([120, 500, 3000], 0)), g.y(4.8)),
          SoundTool.punch,
        ),
        (part: SoundPart.amount, index: 0),
      );
    });
  });

  testWidgets('the page scrolls past the graph, a point does not', (t) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final gains = [..._flat];
    var ended = 0;
    final tapped = <SoundHandle>[];
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, set) => ListView(
              controller: scroll,
              children: [
                SoundGraph(
                  gains: gains,
                  eqOn: true,
                  punch: const PunchConfig(),
                  tool: SoundTool.eq,
                  meter: ValueNotifier(null),
                  onMove: (h, v) => set(() => gains[h.index] = v),
                  onEnd: () => ended++,
                  onTap: tapped.add,
                ),
                const SizedBox(height: 2000),
              ],
            ),
          ),
        ),
      ),
    );
    final at = t.getTopLeft(find.byType(SoundGraph)) + const Offset(1, 1);
    final geo = SoundGeometry(
      (t.getRect(find.byType(SoundGraph))).deflate(1).size,
    );
    final point = at + Offset(geo.x(1000), geo.y(0));

    // Held a little off its middle: it moves by as much as the finger does.
    await t.dragFrom(
      point + const Offset(3, 8),
      Offset(0, geo.y(6) - geo.y(0)),
    );
    await t.pump();
    expect(gains[5], closeTo(6, 0.2));
    expect(ended, 1);
    expect(scroll.offset, 0);

    await t.tapAt(at + Offset(geo.x(125), geo.y(0)));
    expect(tapped, [(part: SoundPart.gain, index: 2)]);
    expect(gains[2], 0, reason: 'a tap asks, it does not move');

    await t.dragFrom(
      at + Offset(geo.x(1000), geo.y(-10)),
      const Offset(0, -80),
    );
    await t.pump();
    expect(scroll.offset, greaterThan(30));
    expect(ended, 1);
  });

  testWidgets('a screen reader can read and step every handle', (t) async {
    final semantics = t.ensureSemantics();
    final moved = <(SoundHandle, double)>[];
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SoundGraph(
            gains: _flat,
            eqOn: false,
            punch: const PunchConfig(enabled: true),
            tool: SoundTool.punch,
            meter: ValueNotifier(_meter()),
            onMove: (h, v) => moved.add((h, v)),
            onEnd: () {},
            onTap: (_) {},
          ),
        ),
      ),
    );
    final sub = find.semantics.byLabel('Punch, Sub');
    expect(sub, findsOne);
    expect(sub.evaluate().single.value, '+0.60×');
    expect(find.semantics.byLabel('Split between Sub and Body'), findsOne);
    t.semantics.performAction(sub, SemanticsAction.increase);
    expect(moved.single.$1, (part: SoundPart.amount, index: 0));
    expect(moved.single.$2, closeTo(0.65, 1e-9));
    semantics.dispose();
  });
}

PunchMeter _meter({
  List<double> bands = const [6, 2, 0, 0],
  double headroom = 0,
}) => (
  bands: bands,
  levels: const [-12, -20, -26, -34],
  averages: const [-18, -22, -26, -34],
  limiterDb: 0,
  headroomDb: headroom,
  active: true,
);
