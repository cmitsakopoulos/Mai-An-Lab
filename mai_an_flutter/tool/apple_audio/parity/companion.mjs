// Runs the scenarios it can (no seek) through the Companion's own
// punch_worklet.dart, in a stand-in worklet scope.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const [dir, dart] = process.argv.slice(2);
const js = fs.readFileSync(dart, 'utf8').split("r'''")[1].split("''';")[0];
for (const f of fs.readdirSync(dir).filter(f => f.endsWith('.scn')).sort()) {
  const base = path.join(dir, f.slice(0, -4)), lines = fs.readFileSync(base + '.scn', 'utf8').split('\n').filter(Boolean);
  if (lines.some(l => l.startsWith('seek'))) continue;
  const [rate, nc] = lines[0].split(' ').slice(1).map(Number);
  let Proc;
  const scope = {sampleRate: rate, AudioWorkletProcessor: class { constructor() { this.port = {}; } }, registerProcessor: (_, c) => { Proc = c; }};
  vm.runInNewContext(js, Object.assign(scope, {Float32Array, Float64Array, Array, Math, Number, isFinite}));
  const p = new Proc(), raw = fs.readFileSync(base + '.in');
  const x = new Float32Array(raw.buffer, raw.byteOffset, raw.length / 4), out = new Float32Array(x.length);
  let at = 0;
  for (const line of lines) {
    const [op, arg = ''] = line.split(/ (.*)/);
    if (op === 'params') {
      const m = {};
      for (const kv of arg.split(';').filter(Boolean)) {
        const [k, v] = kv.split('=');
        m[k] = v === 'true' ? true : v === 'false' ? false : k === 'crossoversHz' || k === 'amounts' ? v.split(',').filter(Boolean).map(Number) : Number(v);
      }
      p.port.onmessage({data: {params: m}});
    } else if (op === 'feed') {
      for (let left = Number(arg); left > 0;) {
        const n = Math.min(128, left);
        const i = Array.from({length: nc}, (_, c) => Float32Array.from({length: n}, (_, k) => x[(at + k) * nc + c]));
        const o = i.map(() => new Float32Array(n));
        p.process([i], [o]);
        o.forEach((ch, c) => ch.forEach((v, k) => { out[(at + k) * nc + c] = v; }));
        at += n; left -= n;
      }
    }
  }
  fs.writeFileSync(base + '.js.out', out);
}
