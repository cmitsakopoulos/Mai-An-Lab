// The same from the Companion's own sound_graph.dart.
import fs from 'node:fs';
const [json, dart] = process.argv.slice(2);
const src = fs.readFileSync(dart, 'utf8').split("r'''")[1].split("''';")[0];
// Only the maths: the page's own imports and drawing stay out.
const maths = src.slice(src.indexOf('export const EQ_CENTRES'), src.indexOf('// ── Words ──'));
const m = await import('data:text/javascript,' + encodeURIComponent(maths));
const {curves, rates, grid} = JSON.parse(fs.readFileSync(json));
for (const c of curves) for (const r of rates) {
  const g = m.filterGains(c, r);
  console.log(grid.map(hz => g.reduce((s, v, k) => s + (v ? m.filterDb(k, v, hz, r) : 0), 0)).join(' '));
}
