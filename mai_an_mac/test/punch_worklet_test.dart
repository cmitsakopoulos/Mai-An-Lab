// Punch on the Mac (Library 4.0 step 2.9c): the AudioWorklet port of the
// phone's PunchProcessor, run under node with a stand-in worklet scope.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/ui/punch_worklet.dart';
import '../src/ui/sound_graph.dart';

const _harness = r'''
let Proc = null;
globalThis.sampleRate = 48000;
globalThis.AudioWorkletProcessor = class { constructor() { this.port = {}; } };
globalThis.registerProcessor = (name, cls) => { Proc = cls; };
eval(WORKLET);

function run(params, signal, {flushAt = -1} = {}) {
  const p = new Proc();
  if (params) p.port.onmessage({data: {params}});
  const out = [];
  for (let i = 0; i < signal.length; i += 128) {
    if (i === flushAt) p.port.onmessage({data: {flush: true}});
    const l = Float32Array.from(signal.slice(i, i + 128)), r = Float32Array.from(l);
    const o = [new Float32Array(l.length), new Float32Array(l.length)];
    p.process([[l, r]], [o]);
    out.push(...o[0]);
  }
  return out;
}

// Quiet bass, then a loud kick-like burst, then quiet again.
const sr = 48000, n = sr;
const sig = Array.from({length: n}, (_, i) => {
  const loud = i > sr / 2 && i < sr / 2 + 2400;
  return (loud ? 0.5 : 0.05) * Math.sin(2 * Math.PI * 60 * i / sr);
});
const rms = (a, s, e) => Math.sqrt(a.slice(s, e).reduce((x, y) => x + y * y, 0) / (e - s));

const off = run({enabled: false}, sig);
const on = run({enabled: true, crossoversHz: [120, 500, 3000], amounts: [0.6, 0.3, 0.1, 0], maxBoostDb: 8, outputDb: 0, ceilingDb: -0.3}, sig);
// Off, and with every amount at 0, the sound is the song's, 20 ms late (the
// look-ahead is always there, so switching Punch never jumps).
const D = 960;
const late = (a, b, eps) => a.every((x, i) => Math.abs(x - (i < D ? 0 : b[i - D])) < eps);
const rmsAt = f => {
  const s = Array.from({length: sr}, (_, i) => 0.1 * Math.sin(2 * Math.PI * f * i / sr));
  const o = run({enabled: true, amounts: [0, 0, 0, 0], outputDb: 0}, s);
  return 20 * Math.log10(rms(o, sr / 2, sr) / rms(s, sr / 2, sr));
};
const sig8k = Array.from({length: n}, (_, i) => (i > sr / 2 && i < sr / 2 + 2400 ? 0.5 : 0.05) * Math.sin(2 * Math.PI * 8000 * i / sr));
const tame = run({enabled: true, amounts: [0, 0, 0, -0.6], outputDb: 0}, sig8k);
const loud = sig.map(x => x * 4);
const limited = run({enabled: true, amounts: [0, 0, 0, 0], outputDb: 0, ceilingDb: -0.3}, loud);
const junk = run({enabled: true, crossoversHz: ['x', NaN, 5, 1e9], amounts: [99], memoryMs: -1}, sig);

const burst = [sr / 2 + D + 200, sr / 2 + D + 2400], dry = [sr / 2 + 200, sr / 2 + 2400];
console.log(JSON.stringify({
  bypass: late(off, sig, 1e-6),
  flat: Math.max(...[40, 120, 300, 500, 1000, 3000, 9000].map(f => Math.abs(rmsAt(f)))),
  hitStart: 20 * Math.log10(rms(on, sr / 2 + D, sr / 2 + D + 400) / rms(sig, sr / 2, sr / 2 + 400)),
  finite: [on, tame, limited, junk].every(a => a.every(Number.isFinite)),
  burstGainDb: 20 * Math.log10(rms(on, ...burst) / rms(sig, ...dry)),
  tameGainDb: 20 * Math.log10(rms(tame, ...burst) / rms(sig8k, ...dry)),
  quietGainDb: 20 * Math.log10(rms(on, 30000, 40000) / rms(sig, 30000, 40000)),
  peak: Math.max(...limited.map(Math.abs)),
}));
''';

const _soundHarness = r'''
const D = await import('data:text/javascript,' + encodeURIComponent(SRC));
const curves = {all: Array(10).fill(6), rock: [4, 4, 2.9, 2, -.4, -1.9, .4, 2, 3.3, 4], one: [0, 0, 0, 0, 12, 0, 0, 0, 0, 0]};
// What the ten filters together do at [hz].
const plays = (g, hz, rate) => g.reduce((sum, v, k) => sum + D.filterDb(k, v, hz, rate), 0);
let off = 0, between = 0;
for (const rate of [44100, 48000]) for (const want of Object.values(curves)) {
  const g = D.filterGains(want, rate);
  D.EQ_CENTRES.forEach((hz, i) => { off = Math.max(off, Math.abs(plays(g, hz, rate) - want[i])); });
  for (let hz = 20; hz < 20000; hz *= 1.05) between = Math.max(between, Math.abs(plays(g, hz, rate) - D.eqCurveAt(D.EQ_CENTRES, want, hz)));
}
const splits = [120, 500, 3000], reach = [4.8, 2.4, .8, 0];
const loud = D.punchLoudness();
for (let i = 0; i < 50; i++) loud.add({active: true, bands: [6, 6, 6, 6], levels: [-20, -20, -20, -20], headroomDb: -2, limiterDb: 0}, {crossovers_hz: splits, output_db: -1});
console.log(JSON.stringify({
  off, between,
  shares: Math.max(...[30, 120, 400, 3000, 15000].map(hz => Math.abs(D.bandShares(splits, hz).reduce((a, b) => a + b) - 1))),
  sub: D.gainAt(D.bandShares(splits, 35), reach),
  air: D.gainAt(D.bandShares(splits, 15000), reach),
  eqLoud: D.eqLoudnessDb(curves.all),
  punchLoud: loud.db(),
  names: D.bandNames(splits),
}));
''';

Future<Map<String, Object?>?> _node(String script) async {
  final dir = Directory.systemTemp.createTempSync('punch');
  try {
    final f = File('${dir.path}/t.mjs')..writeAsStringSync(script);
    final r = await Process.run('node', [f.path]);
    if (r.exitCode != 0) fail('node: ${r.stderr}');
    return jsonDecode((r.stdout as String).trim()) as Map<String, Object?>;
  } on ProcessException {
    return null;
  } finally {
    dir.deleteSync(recursive: true);
  }
}

void main() {
  test('Punch lifts a hit, tames with negative amounts, never clips', () async {
    final r = await _node(
      'const WORKLET = ${jsonEncode(uiPunchWorkletJs)};\n$_harness',
    );
    if (r == null) return markTestSkipped('node not installed');
    expect(r['bypass'], isTrue, reason: 'off only delays');
    expect(r['flat'] as num, lessThan(0.1), reason: 'zero amounts are flat');
    expect(
      r['hitStart'] as num,
      greaterThan(1),
      reason: 'the lift is there when the hit starts',
    );
    expect(r['finite'], isTrue);
    expect(r['burstGainDb'] as num, greaterThan(1.5));
    expect(r['tameGainDb'] as num, lessThan(-1));
    expect((r['quietGainDb'] as num).abs(), lessThan(1.5));
    expect(r['peak'] as num, lessThanOrEqualTo(0.97));
  });

  test('the equalizer here plays the curve the graph draws', () async {
    // The module imports others by absolute URL: stub them away.
    final src = uiSoundGraphJs.replaceAll(
      RegExp(r'''^import .*$''', multiLine: true),
      '',
    );
    final r = await _node('const SRC = ${jsonEncode(src)};\n$_soundHarness');
    if (r == null) return markTestSkipped('node not installed');
    expect(r['off'] as num, lessThan(0.05), reason: 'at the ten points');
    expect(r['between'] as num, lessThan(2), reason: 'and between them');
    expect(r['shares'] as num, lessThan(1e-9));
    expect(r['sub'] as num, closeTo(4.8, 0.1));
    expect(r['air'] as num, closeTo(0, 0.05));
    // Compare plays the plain song this much louder.
    expect(r['eqLoud'] as num, closeTo(6, 0.01));
    expect(r['punchLoud'] as num, closeTo(3, 0.01));
    expect(r['names'], ['Sub', 'Body', 'Mid', 'Air']);
  });
}
