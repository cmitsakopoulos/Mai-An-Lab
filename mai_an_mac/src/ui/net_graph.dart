/// The household as a graph (5.1 N5, `/js/netgraph.js`): draws the model
/// the Companion serves at `/api/network/graph` (core's `NetworkGraph`) in
/// one SVG on the Network page. This device in the middle, the others on an
/// ellipse around it; edges styled by the path in use; particles where
/// something moves; one of four lenses. The SVG is patched in place, keyed
/// by device, so a path change restyles its edge instead of redrawing.
const uiNetGraphJs = r'''
import {sv, icon, compact, agoMs, size} from '/js/core.js';

export const LENSES = [
  ['links', 'Connections'],
  ['sync', 'Sync'],
  ['music', 'Music'],
  ['activity', 'Activity'],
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
export const keepFormatLabel = w => ({original: 'Original', flac_16: 'CD', cd: 'CD', aac_320k: 'High', mp3: 'High', aac_256k: 'AAC 256', aac_192k: 'AAC 192'}[w] || 'Original');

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

function nodeLine(n, e, lens) {
  if (lens === 'sync') {
    if (n.here) return 'Holds the newest';
    if (n.behind == null) return n.synced_at ? 'Synced ' + agoMs(n.synced_at) : 'Not pulled yet';
    return n.behind === 0 ? 'In sync' : compact(n.behind) + ' change' + (n.behind === 1 ? '' : 's') + ' behind';
  }
  if (lens === 'music') {
    const parts = [];
    if (n.songs != null) parts.push(compact(n.songs) + ' songs');
    if (n.keep_format) parts.push(keepFormatLabel(n.keep_format));
    return parts.join(' · ');
  }
  if (lens === 'activity') {
    const f = (e && e.flows) || [];
    if (n.here) return '';
    if (!f.length) return n.state === 'up' ? 'Nothing moving' : '';
    return f.length === 1 ? (f[0].what === 'stream' ? 'Streaming' : 'Sending') : f.length + ' moving';
  }
  if (n.here) return 'This ' + (n.role === 'phone' ? 'phone' : 'computer');
  if (n.state === 'up') return 'Online';
  if (n.state === 'asleep') return 'Asleep · can be woken';
  return n.seen ? 'Seen ' + agoMs(n.seen) : 'Not seen yet';
}

function edgeLabel(e, n, lens) {
  if (lens === 'sync') return n.behind == null ? '' : n.behind === 0 ? '✓' : compact(n.behind) + ' to send';
  if (lens === 'music') return e.shared == null ? '' : compact(e.shared) + ' shared';
  if (lens === 'activity') {
    const f = e.flows || [];
    return f.length ? [f[0].label, rateText(e.rate)].filter(Boolean).join(' · ') : '';
  }
  if (e.path === 'asleep' || e.path === 'none') return '';
  return [e.path === 'cable' ? 'cable' : e.path === 'relay' ? 'relay' : e.path === 'direct' ? 'direct' : '', msText(e.rtt_ms), rateText(e.rate)].filter(Boolean).join(' · ');
}

/// The ring: full when in sync, a gap for changes not yet seen.
function ringPart(n) {
  if (n.here) return 1;
  if (n.behind == null) return 0;
  return n.behind === 0 ? 1 : Math.max(0.12, 1 / (1 + n.behind / 150));
}

/// Particle pace from bytes a second: a slow trickle to a quick stream.
const pace = r => Math.max(0.35, Math.min(2.6, 2.6 - Math.log10(Math.max(1, (r || 1e4) / 1e4)) * 0.75));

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
  const pos = layout(g.nodes);
  const byUid = new Map(g.nodes.map(n => [n.uid, n]));
  const edgeOf = new Map(g.edges.map(e => [e.b, e]));
  const maxSongs = Math.max(1, ...g.nodes.map(n => n.songs || 0));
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
      return x;
    });
    ge.__e = e; ge.__n = n;
    const moving = (e.flows || []).length > 0;
    const isSel = selEdge === e.b;
    ge.setAttribute('class', 'ng-edge p-' + e.path + (moving ? ' moving' : '') + (isSel ? ' is-sel' : ''));
    ge.setAttribute('aria-pressed', String(isSel));
    ge.setAttribute('aria-label', n.name + ': ' + pathWord(e.path, n.role !== 'phone'));
    // A relayed link bends through its relay.
    const [mx, my] = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
    const len = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1;
    const bend = e.path === 'relay' ? 42 : 0;
    // Bend away from the middle, so a relayed edge bows outwards.
    const nx = -(b[1] - a[1]) / len, ny = (b[0] - a[0]) / len, out = ny > 0 ? -1 : 1;
    const ctl = [mx + nx * bend * out, my + ny * bend * out];
    const d = `M${a[0]} ${a[1]} Q${ctl[0]} ${ctl[1]} ${b[0]} ${b[1]}`;
    const dBack = `M${b[0]} ${b[1]} Q${ctl[0]} ${ctl[1]} ${a[0]} ${a[1]}`;
    const hit = keyed(ge, 'hit', () => sv('path', {class: 'ng-hit'}));
    hit.setAttribute('d', d);
    const line = keyed(ge, 'line', () => sv('path', {class: 'ng-line'}));
    line.setAttribute('d', d);
    if (lens === 'music' && e.shared != null) line.style.strokeWidth = (1.5 + 7 * Math.sqrt(e.shared / maxSongs)).toFixed(1);
    else line.style.strokeWidth = '';
    // Particles: rebuilt only when what moves changes, so they don't jump.
    const fl = keyed(ge, 'flows', () => sv('g', {class: 'ng-flows'}));
    const sig = (e.flows || []).map(f => f.what + (f.to_them ? '>' : '<') + pace(f.rate).toFixed(1)).join(',') + '|' + d;
    if (fl.dataset.sig !== sig) {
      fl.dataset.sig = sig;
      const kids = [];
      (e.flows || []).slice(0, 3).forEach((f, i) => {
        const pathD = f.to_them ? d : dBack;
        const durSec = pace(f.rate).toFixed(2) + 's';
        const delaySec = (-i * 0.35).toFixed(2) + 's';
        const glow = sv('path', {class: 'ng-flow-glow ' + f.what, d: pathD});
        glow.style.animationDuration = durSec;
        glow.style.animationDelay = delaySec;
        const p = sv('path', {class: 'ng-flow ' + f.what, d: pathD});
        p.style.animationDuration = durSec;
        p.style.animationDelay = delaySec;
        kids.push(glow, p);
      });
      fl.replaceChildren(...kids);
    }
    // Where the label sits: the curve's middle, a little above it.
    const lx = (a[0] + 2 * ctl[0] + b[0]) / 4, ly = (a[1] + 2 * ctl[1] + b[1]) / 4;
    const relayName = relayPlace(e.relay);
    const rPulse = keyed(ge, 'relay-pulse', () => sv('circle', {class: 'ng-relay-pulse', r: '5'}));
    rPulse.setAttribute('cx', lx); rPulse.setAttribute('cy', ly);
    rPulse.style.display = e.path === 'relay' ? '' : 'none';
    const relay = keyed(ge, 'relay', () => sv('circle', {class: 'ng-relay', r: '5'}));
    relay.setAttribute('cx', lx); relay.setAttribute('cy', ly);
    relay.style.display = e.path === 'relay' ? '' : 'none';
    text(ge, 'ng-elabel', lx, ly - (e.path === 'relay' ? 11 : 7), edgeLabel(e, n, lens) + (e.path === 'relay' && lens === 'links' && relayName ? ' · ' + relayName : ''));
    // A sleeping phone that a push can reach: a small bell.
    const bell = keyed(ge, 'bell', () => {
      const s = icon('bell');
      s.setAttribute('class', 'ng-bell'); s.setAttribute('width', '14'); s.setAttribute('height', '14');
      return s;
    });
    bell.setAttribute('x', lx - 7); bell.setAttribute('y', ly - 7);
    bell.style.display = e.path === 'asleep' ? '' : 'none';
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
      x.append(
        sv('circle', {class: 'ng-aura'}),
        sv('circle', {class: 'ng-sel-ring'}),
        sv('circle', {class: 'ng-ring-bg'}),
        sv('circle', {class: 'ng-ring', pathLength: '100'}),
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
      + (moving || meta.busy ? ' is-busy' : '')
      + (meta.charging ? ' is-charging' : ''));
    gn.setAttribute('aria-pressed', String(isSel));
    gn.setAttribute('aria-label', n.name + ': ' + nodeLine(n, e, 'links'));
    gn.style.transform = `translate(${p[0].toFixed(1)}px,${p[1].toFixed(1)}px)`;
    const r = 20 + 13 * Math.sqrt((n.songs || 0) / maxSongs);
    const [aura, selRing, bg, ring, dot] = gn.children;
    aura.setAttribute('r', (r + 13).toFixed(1));
    selRing.setAttribute('r', (r + 9).toFixed(1));
    for (const c of [bg, ring]) c.setAttribute('r', (r + 5).toFixed(1));
    dot.setAttribute('r', r.toFixed(1));
    const part = ringPart(n);
    ring.style.strokeDasharray = `${(part * 100).toFixed(1)} 100`;
    ring.classList.toggle('behind', !n.here && (n.behind || 0) > 0);
    ring.style.display = part > 0 ? '' : 'none';
    const ic = keyed(gn, 'ic', () => {
      const s = icon(ROLE_ICON[n.role] || 'chip');
      s.setAttribute('class', 'ng-ic'); s.setAttribute('x', '-10'); s.setAttribute('y', '-10'); s.setAttribute('width', '20'); s.setAttribute('height', '20');
      return s;
    });
    ic.dataset.role = n.role;
    text(gn, 'ng-name', 0, r + 22, n.name);
    text(gn, 'ng-sub', 0, r + 37, nodeLine(n, e, lens));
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
}
''';
