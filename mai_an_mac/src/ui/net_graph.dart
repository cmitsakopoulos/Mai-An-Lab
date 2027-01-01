/// The household as a graph (5.1 N5, `/js/netgraph.js`): draws the model
/// the Companion serves at `/api/network/graph` (core's `NetworkGraph`) in
/// one SVG on the Network page. This device in the middle, the others on an
/// ellipse around it; edges styled by the path in use, with its sign on
/// them; arrows run along an edge the way something moves, and at rest
/// nothing does. The SVG is patched in place, keyed by device, so a path
/// change restyles its edge instead of redrawing.
const uiNetGraphJs = r'''
import {sv, icon, compact, agoMs, size} from '/js/core.js';

// Round 2 R1: two lenses; what moves (sync, streams, transfers) shows in
// both.
export const LENSES = [
  ['links', 'Connections'],
  ['music', 'Music'],
];

/// The path in words; [computer]: a computer's LAN is not always Wi-Fi.
export function pathWord(p, computer) {
  return {cable: 'Cable', lan: computer ? 'Same network' : 'Wi-Fi', direct: 'Direct over the internet', relay: 'Through a relay', asleep: 'Asleep, can be woken', none: 'Not reached'}[p] || p;
}

// iroh's public relays by region; any other relay by its first label.
const REGIONS = {use1: 'US East', usw1: 'US West', euc1: 'Frankfurt', aps1: 'Singapore'};
export function relayPlace(host) {
  if (!host) return '';
  const first = String(host).split('.')[0];
  return REGIONS[first.replace(/-\d+$/, '')] || first.slice(0, 22);
}

export const msText = v => v == null ? '' : v < 1 ? '<1 ms' : Math.round(v) + ' ms';
export const rateText = r => r == null || r <= 0 ? '' : size(r) + '/s';
export const keepFormatLabel = w => ({original: 'Original', flac_16: 'CD', cd: 'CD', aac_320k: 'High', mp3: 'High', aac_256k: 'AAC 256', aac_192k: 'AAC 192', opus_256k: 'Opus 256', opus_192k: 'Opus 192', opus_160k: 'Opus 160'}[w] || 'Original');

const W = 760, H = 360, CX = W / 2, CY = H / 2 - 6;
const ROLE_ICON = {phone: 'phone', companion: 'chip', server: 'disk'};

function layout(nodes) {
  const pos = new Map(), others = nodes.filter(n => !n.here), n = others.length;
  for (const x of nodes) if (x.here) pos.set(x.uid, [CX, CY]);
  const rx = n <= 2 ? 250 : 285, ry = n <= 2 ? 0 : 118;
  others.forEach((o, i) => {
    // Phones to the left, computers to the right, as the list orders them.
    const a = Math.PI + (n === 1 ? 0 : n === 2 ? i * Math.PI : (i / n) * 2 * Math.PI - Math.PI / 2 + Math.PI / n);
    pos.set(o.uid, [CX + rx * Math.cos(a), CY + (ry || 0) * Math.sin(a)]);
  });
  return pos;
}

/// One child of [parent] by key, made by [make] the first time.
function keyed(parent, key, make) {
  for (const c of parent.children) if (c.dataset.k === key) return c;
  const e = make();
  e.dataset.k = key;
  parent.append(e);
  return e;
}

function prune(parent, keep) {
  for (const c of [...parent.children]) if (!keep.has(c.dataset.k)) c.remove();
}

function text(parent, cls, x, y, s) {
  const t = keyed(parent, cls, () => sv('text', {class: cls, 'text-anchor': 'middle'}));
  t.setAttribute('x', x); t.setAttribute('y', y);
  if (t.textContent !== s) t.textContent = s;
  t.style.display = s ? '' : 'none';
  return t;
}

/// Shortens [t] to [max] wide with an ellipsis (its words are set already).
function fit(t, max) {
  let s = t.textContent;
  if (!s || t.getComputedTextLength() <= max) return;
  while (s.length > 1) {
    s = s.slice(0, -1);
    t.textContent = s.trimEnd() + '…';
    if (t.getComputedTextLength() <= max) return;
  }
}

/// A device's name on the graph: a computer's network suffix says nothing.
const plainName = s => String(s || '').replace(/\.(local|lan|home)$/i, '');

/// The box to ask core's layout for: the stage's own size, so words keep
/// theirs in a narrow window; a large stage is drawn larger instead. In
/// steps of 10, so a scrollbar doesn't ask again.
export function graphBox(stage, count) {
  const r = stage.getBoundingClientRect();
  if (r.width < 100) return {w: W, h: H};
  const fits = getComputedStyle(stage).overflow === 'hidden' && r.height > 150;
  const w = r.width - 10, h = fits ? r.height - 14 : count <= 4 ? 290 : count <= 7 ? 340 : 380;
  const z = Math.max(1, Math.min(1.6, w / W, h / H));
  const step = v => Math.round(v / z / 10) * 10;
  return {w: Math.max(280, step(w)), h: Math.max(200, step(h))};
}

/// What moves, as one line: which way, and between whom.
export function flowWords(f, name) {
  const way = f.to_them ? 'to ' + name : 'from ' + name;
  if (comparing(f)) return 'Comparing the library with ' + name;
  if (f.what === 'sync') return changes(f.rows) + (f.to_them ? ' going ' : ' coming ') + way;
  return (f.what === 'stream' ? 'Streaming ' : 'Sending ') + (f.label ? '“' + f.label + '” ' : '') + way + (f.rate ? ' · ' + rateText(f.rate) : '');
}

const changes = n => compact(n) + ' change' + (n === 1 ? '' : 's');

/// A sync that moves nothing yet: the two find out what differs.
const comparing = f => f.what === 'sync' && f.rows == null;

/// The one a link takes its colour from.
const leading = flows => flows.find(f => !comparing(f)) || flows[0];

/// What the device does now, else how it is.
function nodeLine(n, e, lens) {
  if (lens === 'music') {
    const parts = [];
    if (n.songs != null) parts.push(compact(n.songs) + (n.songs === 1 ? ' song' : ' songs'));
    if (n.keep_format) parts.push(keepFormatLabel(n.keep_format));
    return parts.join(' · ');
  }
  if (n.here) return 'This ' + (n.role === 'phone' ? 'phone' : 'computer');
  const fl = (e && e.flows) || [], sync = fl.find(f => f.what === 'sync');
  if (sync) return comparing(sync) ? 'Comparing…' : (sync.to_them ? 'Getting ' : 'Sending ') + changes(sync.rows);
  if (fl.some(f => f.what === 'stream')) return 'Streaming';
  if (fl.length) return fl[0].to_them ? 'Receiving' : 'Sending';
  if (n.state === 'up') return 'Online';
  if (n.state === 'asleep') return 'Asleep · can be woken';
  return n.seen ? 'Seen ' + agoMs(n.seen) : 'Not seen yet';
}

function edgeLabel(e, n, lens) {
  if (lens === 'music') return e.shared == null ? '' : compact(e.shared) + ' shared';
  if (e.path === 'asleep' || e.path === 'none') return '';
  return [{cable: 'Cable', relay: 'Relay', direct: 'Internet', lan: n.role === 'phone' ? 'Wi-Fi' : 'Same network'}[e.path], msText(e.rtt_ms), rateText(e.rate)].filter(Boolean).join(' · ');
}

/// The arrows' pace from bytes a second: a slow trickle to a quick stream.
const pace = r => Math.max(0.35, Math.min(2.6, 2.6 - Math.log10(Math.max(1, (r || 1e4) / 1e4)) * 0.75));

// ── Looks and cues (PLAN_5.3_HUB_POLISH H4): core says what an edge is
// (`look`) and what just happened (`cues`); this only draws them. ──

/// The look, for a graph from a Companion before 5.3 (no `look`).
export const lookOf = (e, n) => e.look || ({cable: 'cable', lan: n && n.role === 'phone' ? 'wifi' : 'ethernet', direct: 'internet', relay: 'relay', asleep: 'asleep'}[e.path] || 'none');

const nodeR = (n, maxSongs) => 20 + 13 * Math.sqrt(((n && n.songs) || 0) / maxSongs);
const qAt = (a, c, b, t) => [(1 - t) * (1 - t) * a[0] + 2 * (1 - t) * t * c[0] + t * t * b[0], (1 - t) * (1 - t) * a[1] + 2 * (1 - t) * t * c[1] + t * t * b[1]];
const qDeg = (a, c, b, t) => {
  const dx = 2 * (1 - t) * (c[0] - a[0]) + 2 * t * (b[0] - c[0]), dy = 2 * (1 - t) * (c[1] - a[1]) + 2 * t * (b[1] - c[1]);
  return Math.atan2(dy, dx) * 180 / Math.PI;
};
const f1 = v => v.toFixed(1);

/// Something that runs along [path] for ever: SMIL, so it needs no timer.
/// It starts [begin] seconds into its run (a negative begin), so nothing
/// waits parked at the corner for its turn. It stays hidden until its
/// motion is running, so a paused timeline never shows it at the corner.
function rider(shape, path, dur, begin, extra) {
  const m = sv('animateMotion', Object.assign({path, dur: dur + 's', begin: '-' + (+begin || 0.01) + 's', repeatCount: 'indefinite', rotate: 'auto'}, extra || {}));
  shape.setAttribute('visibility', 'hidden');
  shape.append(m, sv('set', {attributeName: 'visibility', to: 'visible', begin: '0s'}));
  return shape;
}

/// A plug at [t] along the edge, pointing along it.
function plug(a, c, b, t) {
  const [x, y] = qAt(a, c, b, t);
  const g = sv('g', {class: 'ng-plug', transform: `translate(${f1(x)} ${f1(y)}) rotate(${f1(qDeg(a, c, b, t))})`});
  g.append(sv('rect', {x: '-6', y: '-4.5', width: '12', height: '9', rx: '2.5'}), sv('path', {d: 'M-2 -2.2v4.4M2 -2.2v4.4'}));
  return g;
}

/// Under the line: the cord's sheath, or the cut / lost halves.
function decoUnder(look, G) {
  const {a, b, c, d} = G;
  if (look === 'cable') return [sv('path', {class: 'ng-cord', d})];
  if (look === 'cut' || look === 'lost') {
    const drop = look === 'cut' ? 18 : 0;
    const half = (from, t) => {
      const end = qAt(a, c, b, t);
      const hang = [end[0], end[1] + drop];
      const mid = [(from[0] + end[0]) / 2, (from[1] + end[1]) / 2 + drop * 0.2];
      const straight = `M${f1(from[0])} ${f1(from[1])} Q${f1(mid[0])} ${f1(mid[1] - drop * 0.2)} ${f1(end[0])} ${f1(end[1])}`;
      const hung = `M${f1(from[0])} ${f1(from[1])} Q${f1(mid[0])} ${f1(mid[1])} ${f1(hang[0])} ${f1(hang[1])}`;
      const p = sv('path', {class: look === 'cut' ? 'ng-cord ng-half' : 'ng-half', d: hung});
      if (look === 'cut') p.append(sv('animate', {class: 'ng-droop', attributeName: 'd', from: straight, to: hung, dur: '1.1s', begin: 'indefinite', fill: 'freeze', calcMode: 'spline', keyTimes: '0;1', keySplines: '.3 0 .2 1'}));
      return {p, hang};
    };
    const L = half(a, 0.42), R = half(b, 0.58);
    const out = [L.p, R.p];
    if (look === 'cut') {
      for (const h of [L.hang, R.hang]) {
        out.push(sv('path', {class: 'ng-fray', d: `M${f1(h[0])} ${f1(h[1])}l-3 5M${f1(h[0])} ${f1(h[1])}l0 6M${f1(h[0])} ${f1(h[1])}l3 5`}));
      }
    }
    return out;
  }
  return [];
}

/// Over the line: the plugs.
function decoOver(look, G) {
  const {a, b, c, ra, rb, len} = G;
  if (look !== 'cable' && look !== 'cut') return [];
  return [plug(a, c, b, Math.min(0.3, (ra + 9) / len)), plug(b, c, a, Math.min(0.3, (rb + 9) / len))];
}

const curve = (a, c, b) => `M${f1(a[0])} ${f1(a[1])} Q${f1(c[0])} ${f1(c[1])} ${f1(b[0])} ${f1(b[1])}`;

/// What moves on the edge: arrows running the way it goes, one lane for
/// each way when it goes both; while two only compare, one light there and
/// back. [still]: the same, standing.
function drawFlows(flows, G, still) {
  const {a, b, c, len, ra, rb, rate} = G;
  const moving = flows.filter(f => !comparing(f));
  const ways = [true, false].map(way => moving.find(f => !!f.to_them === way)).filter(Boolean);
  if (!ways.length) {
    if (!flows.length) return [];
    const light = () => sv('circle', {class: 'ng-light', r: '4'});
    if (!still) return [rider(light(), curve(a, c, b), 2.8, 0, {keyPoints: '0;1;0', keyTimes: '0;.5;1', calcMode: 'spline', keySplines: '.4 0 .6 1;.4 0 .6 1'})];
    return [0.3, 0.7].map(t => { const l = light(), [x, y] = qAt(a, c, b, t); l.setAttribute('cx', f1(x)); l.setAttribute('cy', f1(y)); return l; });
  }
  const out = [], n = Math.max(3, Math.min(8, Math.round(len / 34)));
  for (const f of ways) {
    const [from, to] = f.to_them ? [a, b] : [b, a];
    // Each way keeps to its own side of the line, so they pass.
    const off = ways.length > 1 ? 6 : 0, side = p => [p[0] - (to[1] - from[1]) / len * off, p[1] + (to[0] - from[0]) / len * off];
    const [p, q, r] = [side(from), side(c), side(to)];
    const dur = (f.what === 'sync' ? 2.4 : pace(f.rate || rate) * 1.5) * Math.max(0.7, Math.min(1.8, len / 200));
    // Standing ones only where the devices don't cover them.
    const [t0, t1] = [(f.to_them ? ra : rb) / len, 1 - (f.to_them ? rb : ra) / len];
    for (let i = 0; i < n; i++) {
      const head = sv('path', {class: 'ng-arrow ' + f.what, d: 'M-3.5 -5L3 0L-3.5 5'});
      if (still) {
        const t = t0 + (t1 - t0) * (i + 0.5) / n, [x, y] = qAt(p, q, r, t);
        head.setAttribute('transform', `translate(${f1(x)} ${f1(y)}) rotate(${f1(qDeg(p, q, r, t))})`);
        out.push(head);
      } else out.push(rider(head, curve(p, q, r), dur.toFixed(2), (i * dur / n).toFixed(2)));
    }
  }
  return out;
}

/// The sign of each kind of link, beside it.
const LOOK_ICON = {cable: 'usb', wifi: 'wifi', ethernet: 'lan', internet: 'globe', relay: 'server', asleep: 'bell'};

const played = new Set();
let primed = false;

/// Plays each cue once: none on the first graph, none older than 20 s,
/// none when motion is reduced.
function playCues(svg, g) {
  const cues = g.cues || [];
  if (!primed) { primed = true; for (const c of cues) played.add(c.id); return; }
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  for (const c of cues) {
    if (played.has(c.id)) continue;
    played.add(c.id);
    if (still || Date.now() - (c.at || 0) > 20000) continue;
    cue(svg, c, ((g.motion || {})[c.cue]) || 800);
  }
}

const css = v => getComputedStyle(document.documentElement).getPropertyValue(v).trim();

function overlay(ge, cls) {
  const line = ge && ge.querySelector('.ng-line');
  if (!line) return null;
  const o = sv('path', {class: cls, d: line.getAttribute('d'), pathLength: '100'});
  ge.append(o);
  return o;
}

function cue(svg, c, ms) {
  const ge = svg.querySelector(`.ng-edges > [data-k="${CSS.escape(c.uid)}"]`);
  const gn = svg.querySelector(`.ng-nodes > [data-k="${CSS.escape(c.uid)}"]`);
  const ease = 'cubic-bezier(.22,1,.36,1)';
  const done = o => a => { a.onfinish = () => o.remove(); };
  const draw = () => {
    const o = overlay(ge, 'ng-cue-draw');
    if (o) done(o)(o.animate([{strokeDashoffset: 100, opacity: 1}, {strokeDashoffset: 0, opacity: 1, offset: 0.7}, {strokeDashoffset: 0, opacity: 0}], {duration: ms, easing: ease}));
  };
  const sweep = () => {
    const o = overlay(ge, 'ng-cue-sweep');
    if (o) done(o)(o.animate([{strokeDashoffset: 118}, {strokeDashoffset: 0}], {duration: ms, easing: 'ease-in-out'}));
  };
  const ripple = () => {
    const dot = gn && gn.querySelector('.ng-dot');
    if (!dot) return;
    const r = sv('circle', {class: 'ng-cue-ripple', r: dot.getAttribute('r')});
    gn.prepend(r);
    done(r)(r.animate([{transform: 'scale(1)', opacity: 0.8}, {transform: 'scale(2.2)', opacity: 0}], {duration: ms, easing: 'ease-out'}));
  };
  switch (c.cue) {
    case 'plugged':
      draw();
      setTimeout(sweep, ms * 0.55);
      for (const p of (ge ? ge.querySelectorAll('.ng-plug rect') : [])) p.animate([{transform: 'scale(1.6)'}, {transform: 'scale(.9)', offset: 0.6}, {transform: 'scale(1)'}], {duration: 420, easing: ease});
      break;
    case 'connected': draw(); break;
    case 'woke': ripple(); draw(); break;
    case 'upgraded': sweep(); break;
    case 'downgraded': {
      const line = ge && ge.querySelector('.ng-line');
      if (line) line.animate([{stroke: css('--warn')}, {stroke: css('--warn'), offset: 0.4}, {}], {duration: ms});
      break;
    }
    case 'unplugged': {
      for (const a of (ge ? ge.querySelectorAll('animate.ng-droop') : [])) a.beginElement();
      const half = ge && ge.querySelector('.ng-half');
      if (half) {
        const box = half.getBBox(), [x, y] = [box.x + box.width / 2, box.y + box.height / 2];
        const burst = sv('g', {class: 'ng-burst', transform: `translate(${f1(x)} ${f1(y)})`});
        for (let i = 0; i < 7; i++) burst.append(sv('path', {d: 'M0 0L0 -9', transform: `rotate(${i * 51})`}));
        ge.append(burst);
        done(burst)(burst.animate([{transform: burst.getAttribute('transform') + ' scale(.4)', opacity: 1}, {transform: burst.getAttribute('transform') + ' scale(1.5)', opacity: 0}], {duration: ms * 0.6, easing: 'ease-out'}));
      }
      break;
    }
    case 'dropped':
      for (const h of (ge ? ge.querySelectorAll('.ng-half') : [])) h.animate([{opacity: 1}, {opacity: 0.35}], {duration: ms, easing: ease});
      break;
    case 'synced': {
      const dot = gn && gn.querySelector('.ng-dot');
      if (dot) dot.animate([{stroke: css('--ok'), strokeWidth: '4px'}, {}], {duration: ms, easing: ease});
      ripple();
      break;
    }
    case 'joined': {
      const dot = gn && gn.querySelector('.ng-dot');
      if (dot) dot.animate([{transform: 'scale(.3)', opacity: 0}, {transform: 'scale(1)', opacity: 1}], {duration: ms, easing: ease});
      break;
    }
  }
}

/// Draws (or patches) [g] into [host]. [on.node](n, el) and [on.edge](e,
/// n, el) select/inspect; optional [on.nodeMenu]/[on.edgeMenu] open quick
/// context menus on right-click. [opts] carries `{selectedNode, selectedEdge, nodeMeta}`.
export function drawGraph(host, g, lens, on, opts = {}) {
  let svg = host.querySelector('svg.ng');
  if (!svg) {
    svg = sv('svg', {class: 'ng', viewBox: `0 0 ${W} ${H}`, role: 'group', 'aria-label': 'The household'});
    svg.append(sv('g', {class: 'ng-edges'}), sv('g', {class: 'ng-nodes'}));
    host.replaceChildren(svg);
  }
  svg.dataset.lens = lens;
  const [E, N] = svg.children;
  // Core's layout (round 2 D2), in the box the page asked for.
  const L = g.layout && g.layout.w && g.layout.h && g.layout.nodes ? g.layout : null;
  const vw = L ? L.w : W, vh = L ? L.h : H;
  const box = `0 0 ${vw} ${vh}`;
  if (svg.getAttribute('viewBox') !== box) svg.setAttribute('viewBox', box);
  const pos = L ? new Map(Object.entries(L.nodes).map(([k, p]) => [k, [p.x, p.y]])) : layout(g.nodes);
  const byUid = new Map(g.nodes.map(n => [n.uid, n]));
  const edgeOf = new Map(g.edges.map(e => [e.b, e]));
  const maxSongs = Math.max(1, ...g.nodes.map(n => n.songs || 0));
  const rOf = n => (L && n && L.nodes[n.uid]) ? L.nodes[n.uid].r : nodeR(n, maxSongs);
  const crowded = g.nodes.length > 5;
  svg.classList.toggle('dense', !!L && L.scale < 1);
  svg.classList.toggle('crowded', crowded);
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const hereUid = (g.nodes.find(n => n.here) || {}).uid;
  const selNode = opts.selectedNode || null;
  const selEdge = opts.selectedEdge || null;
  const nodeMeta = opts.nodeMeta || {};

  // ── Edges ──
  const keepE = new Set();
  for (const e of g.edges) {
    const n = byUid.get(e.b), a = pos.get(e.a), b = pos.get(e.b);
    if (!n || !a || !b) continue;
    keepE.add(e.b);
    const ge = keyed(E, e.b, () => {
      const x = sv('g', {class: 'ng-edge', tabindex: '0', role: 'button'});
      x.addEventListener('click', ev => { ev.stopPropagation(); on.edge(x.__e, x.__n, x); });
      x.addEventListener('contextmenu', ev => { if (on.edgeMenu) { ev.preventDefault(); ev.stopPropagation(); on.edgeMenu(x.__e, x.__n, x); } });
      x.addEventListener('keydown', ev => { if (ev.key === 'Enter' || ev.key === ' ') { ev.preventDefault(); on.edge(x.__e, x.__n, x); } });
      x.__new = true;
      return x;
    });
    ge.__e = e; ge.__n = n;
    const flows = e.flows || [], moving = flows.length > 0;
    const isSel = selEdge === e.b;
    const look = lookOf(e, n);
    ge.setAttribute('class', 'ng-edge p-' + e.path + ' l-' + look + (moving ? ' moving f-' + leading(flows).what : '') + (isSel ? ' is-sel' : ''));
    ge.setAttribute('aria-pressed', String(isSel));
    ge.setAttribute('aria-label', n.name + ': ' + [pathWord(e.path, n.role !== 'phone'), ...flows.map(f => flowWords(f, n.name))].join('. '));
    // A relayed link bends through its relay.
    const [mx, my] = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
    const len = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1;
    // Bend away from the middle, so a relayed edge bows outwards; crowded
    // spokes bow a little either way (core's `bend`), so they fan out.
    const nx = -(b[1] - a[1]) / len, ny = (b[0] - a[0]) / len, out = ny > 0 ? -1 : 1;
    const bend = (e.path === 'relay' ? 42 : 0) * out + ((L && L.nodes[e.b] && L.nodes[e.b].bend) || 0) * len;
    const ctl = [mx + nx * bend, my + ny * bend];
    const d = `M${a[0]} ${a[1]} Q${ctl[0]} ${ctl[1]} ${b[0]} ${b[1]}`;
    const hit = keyed(ge, 'hit', () => sv('path', {class: 'ng-hit'}));
    hit.setAttribute('d', d);
    const under = keyed(ge, 'under', () => sv('g', {class: 'ng-under'}));
    const line = keyed(ge, 'line', () => sv('path', {class: 'ng-line'}));
    line.setAttribute('d', d);
    const G = {a, b, c: ctl, d, len, ra: rOf(byUid.get(e.a)), rb: rOf(n), rate: e.rate};
    const over = keyed(ge, 'over', () => sv('g', {class: 'ng-over'}));
    const dsig = [look, d, f1(G.ra), f1(G.rb)].join('|');
    if (over.dataset.sig !== dsig) {
      over.dataset.sig = dsig;
      under.replaceChildren(...decoUnder(look, G));
      over.replaceChildren(...decoOver(look, G));
    }
    if (lens === 'music' && e.shared != null) line.style.strokeWidth = (1.5 + 7 * Math.sqrt(e.shared / maxSongs)).toFixed(1);
    else line.style.strokeWidth = '';
    // Rebuilt only when what moves changes, so the arrows don't jump.
    const fl = keyed(ge, 'flows', () => sv('g', {class: 'ng-flows'}));
    const sig = flows.map(f => f.what + (comparing(f) ? '=' : f.to_them ? '>' : '<') + pace(f.rate || e.rate).toFixed(1)).join(',') + '|' + d + '|' + still;
    if (fl.dataset.sig !== sig) {
      fl.dataset.sig = sig;
      fl.replaceChildren(...drawFlows(flows, G, still));
    }
    // Beside the line, never on it: the link's sign and its words, clear of
    // both devices and of the name under the upper one; shorter when there
    // is little room, else only the sign (the inspector has the words).
    const lx = (a[0] + 2 * ctl[0] + b[0]) / 4, ly = (a[1] + 2 * ctl[1] + b[1]) / 4;
    const relayName = relayPlace(e.relay), sign = lens === 'music' ? null : LOOK_ICON[look];
    const words = (crowded && !isSel) ? '' : edgeLabel(e, n, lens);
    const tries = words ? [e.path === 'relay' && lens === 'links' && relayName ? words + ' · ' + relayName : words, words, msText(e.rtt_ms)] : [''];
    const steep = Math.abs(b[1] - a[1]) > Math.abs(b[0] - a[0]) * 1.2, wide0 = sign ? 17 : 0;
    // Along a steep one they go to the outside, where no other link's are.
    const [up, low, ru, rl] = a[1] < b[1] ? [a, b, G.ra, G.rb] : [b, a, G.rb, G.ra];
    const top = up[1] + ru + 42, bottom = low[1] - rl - 4;
    const dx = b[0] - a[0], right = Math.abs(dx) < 20 ? lx < vw * 0.6 : dx > 0;
    const y = steep ? Math.max(ly, (top + bottom) / 2) + 4 : ly - (flows.some(f => !comparing(f) && !f.to_them !== !leading(flows).to_them) ? 18 : 14);
    // Where the link is at that height, not at its middle.
    const at = steep ? qAt(a, ctl, b, Math.max(0, Math.min(1, (y - 4 - a[1]) / (b[1] - a[1]))))[0] : lx;
    const edge = at + (right ? 16 : -16);
    const room = (steep ? (bottom - top < 13 ? 0 : (right ? vw - edge : edge) - 6) : len - G.ra - G.rb - 14) - wide0;
    const et = text(ge, 'ng-elabel', 0, y, tries[0]);
    et.setAttribute('text-anchor', steep && !right ? 'end' : 'start');
    let long = 0;
    for (const s of tries) {
      et.textContent = s;
      long = s ? et.getComputedTextLength() : 0;
      if (long <= room) break;
      et.textContent = ''; long = 0;
    }
    const from = steep ? edge : lx - (wide0 + long - (long ? 0 : 3)) / 2;
    et.setAttribute('x', steep && !right ? edge - wide0 : from + wide0);
    const mark = keyed(ge, 'mark', () => sv('g', {class: 'ng-mark'}));
    if (mark.dataset.look !== (sign || '')) {
      mark.dataset.look = sign || '';
      mark.replaceChildren();
      if (sign) {
        const s = icon(sign);
        s.setAttribute('width', '14'); s.setAttribute('height', '14');
        mark.append(s);
      }
    }
    mark.setAttribute('transform', `translate(${f1(steep && !right ? edge - 14 : from)} ${f1(y - 11)})`);
    // The first time an edge is drawn it grows out from the middle.
    if (ge.__new) {
      ge.__new = false;
      if (!still) {
        const o = overlay(ge, 'ng-cue-draw');
        ge.animate([{opacity: 0}, {opacity: 1}], {duration: 520, easing: 'ease-out'});
        if (o) o.animate([{strokeDashoffset: 100, opacity: 1}, {strokeDashoffset: 0, opacity: 0}], {duration: 760, easing: 'cubic-bezier(.22,1,.36,1)'}).onfinish = () => o.remove();
      }
    }
  }
  prune(E, keepE);

  // ── Nodes ──
  const keepN = new Set();
  for (const n of g.nodes) {
    const p = pos.get(n.uid);
    if (!p) continue;
    keepN.add(n.uid);
    const e = edgeOf.get(n.uid);
    const meta = nodeMeta[n.uid] || {};
    const moving = !!(e && (e.flows || []).length);
    const isSel = selNode === n.uid;
    const gn = keyed(N, n.uid, () => {
      const x = sv('g', {class: 'ng-node is-enter', tabindex: '0', role: 'button'});
      x.addEventListener('click', ev => { ev.stopPropagation(); on.node(x.__n, x); });
      x.addEventListener('contextmenu', ev => { if (on.nodeMenu) { ev.preventDefault(); ev.stopPropagation(); on.nodeMenu(x.__n, x); } });
      x.addEventListener('keydown', ev => { if (ev.key === 'Enter' || ev.key === ' ') { ev.preventDefault(); on.node(x.__n, x); } });
      x.__new = true;
      x.append(
        sv('circle', {class: 'ng-aura'}),
        sv('circle', {class: 'ng-sel-ring'}),
        sv('circle', {class: 'ng-dot'}),
      );
      return x;
    });
    gn.__n = n;
    gn.setAttribute('class',
      'ng-node s-' + n.state
      + (n.here ? ' here' : '')
      + (n.role === 'server' ? ' server' : '')
      + (isSel ? ' is-sel' : '')
      + (moving || meta.busy ? ' is-busy' : '') + (moving ? ' f-' + leading(e.flows).what : '')
      + (meta.charging ? ' is-charging' : ''));
    gn.setAttribute('aria-pressed', String(isSel));
    gn.setAttribute('aria-label', n.name + ': ' + nodeLine(n, e, 'links'));
    gn.style.transform = `translate(${p[0].toFixed(1)}px,${p[1].toFixed(1)}px)`;
    const r = rOf(n);
    // A device that joins slides in from the middle.
    if (gn.__new) {
      gn.__new = false;
      const c = pos.get(hereUid);
      if (!still && c && !n.here) {
        gn.animate([{transform: `translate(${c[0].toFixed(1)}px,${c[1].toFixed(1)}px) scale(.3)`, opacity: 0}, {transform: gn.style.transform, opacity: 1}], {duration: 620, easing: 'cubic-bezier(.22,1,.36,1)'});
      }
    }
    const [aura, selRing, dot] = gn.children;
    aura.setAttribute('r', (r + 13).toFixed(1));
    selRing.setAttribute('r', (r + 9).toFixed(1));
    dot.setAttribute('r', r.toFixed(1));
    // Changes not yet seen: a small amber count.
    const behind = !n.here && (n.behind || 0) > 0 ? compact(n.behind) : '';
    const bd = keyed(gn, 'behind', () => {
      const x = sv('g', {class: 'ng-behind'});
      x.append(sv('rect', {height: '16', rx: '8'}), sv('text', {'text-anchor': 'middle'}));
      return x;
    });
    if (behind) {
      const w = 10 + behind.length * 6;
      const [br, bt] = bd.children;
      br.setAttribute('x', (r * 0.6).toFixed(1)); br.setAttribute('y', (r * 0.45).toFixed(1)); br.setAttribute('width', w.toFixed(1));
      bt.setAttribute('x', (r * 0.6 + w / 2).toFixed(1)); bt.setAttribute('y', (r * 0.45 + 11.5).toFixed(1));
      bt.textContent = behind;
      bd.setAttribute('aria-label', behind + ' changes behind');
    }
    bd.classList.toggle('gone', !behind);
    const ic = keyed(gn, 'ic', () => {
      const s = icon(ROLE_ICON[n.role] || 'chip');
      s.setAttribute('class', 'ng-ic'); s.setAttribute('x', '-10'); s.setAttribute('y', '-10'); s.setAttribute('width', '20'); s.setAttribute('height', '20');
      return s;
    });
    ic.dataset.role = n.role;
    // Words stay inside the picture and off the next device's.
    // The middle one's narrower in a small box: links leave it below too.
    const wide = Math.min(2 * Math.min(p[0], vw - p[0]) - 8, vw / 3, n.here && vw < 560 ? 104 : 170);
    fit(text(gn, 'ng-name', 0, r + 22, plainName(n.name)), wide);
    fit(text(gn, 'ng-sub', 0, r + 37, nodeLine(n, e, lens)), wide);
    // Its region, on the Connections lens.
    fit(text(gn, 'ng-place', 0, r + 51, lens === 'links' && n.place ? n.place : ''), wide);
    const full = keyed(gn, 'title', () => sv('title', {}));
    if (full.textContent !== n.name) full.textContent = n.name;
    // Music: unique songs badge; otherwise show live vitals pill (battery/offload/services).
    const pillText = (lens === 'music' && n.only_here > 0) ? compact(n.only_here) + ' only here' : (meta.pill || '');
    const pillTone = (lens === 'music' && n.only_here > 0) ? 'acc' : (meta.tone || '');
    const badge = keyed(gn, 'badge', () => sv('g', {class: 'ng-badge'}));
    const bSig = pillTone + '|' + pillText;
    if (badge.dataset.t !== bSig) {
      badge.dataset.t = bSig;
      badge.setAttribute('class', 'ng-badge' + (pillTone ? ' t-' + pillTone : ''));
      badge.replaceChildren();
      if (pillText) {
        const w = 12 + pillText.length * 6.1;
        badge.append(sv('rect', {x: (r * 0.55).toFixed(1), y: (-r - 12).toFixed(1), width: w.toFixed(1), height: '18', rx: '9'}));
        const t = sv('text', {x: (r * 0.55 + w / 2).toFixed(1), y: (-r + 1).toFixed(1), 'text-anchor': 'middle'});
        t.textContent = pillText;
        badge.append(t);
      }
    }
  }
  prune(N, keepN);
  playCues(svg, g);
}
''';
