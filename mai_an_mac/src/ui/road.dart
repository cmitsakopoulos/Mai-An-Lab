/// The queue as a road (docs/PLAYER_REDESIGN.md in mai_an_flutter,
/// `/js/road.js`): the drawer's Roadmap tab. The playing song drives towards
/// the next ones; other ways to go branch off at its end.
///
/// The computer lays it out (`/api/road`, core's `SongRoad`, the phone's own
/// geometry); this draws it and never decides what plays. The player module
/// says what plays, finds the routes and takes them ([mountRoad]'s hooks).
///
/// While driving only the arrow and the driven part move, by whole steps of
/// half a pixel: about one small change a second.
const uiRoadJs = r'''
import {el, sv, fill, empty, clock, post} from '/js/core.js';
import {coverArt} from '/js/covers.js';

const MOST = 10, DEADLINE = 2500, SETTLE = 700;
let host = null, hooks = null, dom = null;
let queue = null, geo = null, geoKey = '';
let routes = [], picked = null, song = '', gen = 0, wait = 0, drawn = 0;
let lastY = null, drag = false, lastLeft = '', resized = 0;

const SHAPES = {
  ahead: 'M12 19V5|M6.5 10.5 12 5l5.5 5.5',
  left: 'M18 19v-6a3 3 0 0 0-3-3H6|M10.5 5.5 6 10l4.5 4.5',
  right: 'M6 19v-6a3 3 0 0 1 3-3h9|M13.5 5.5 18 10l-4.5 4.5',
  back: 'M9 6.5 4.5 11 9 15.5|M5 11h9.5a4.5 4.5 0 0 1 0 9H11',
  end: 'M6 20V4.5|M6 5h11l-2.5 3.5L17 12H6',
};
function shape(name) {
  const s = sv('svg', {viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', 'stroke-width': '2.4', 'stroke-linecap': 'round', 'stroke-linejoin': 'round'});
  for (const d of SHAPES[name].split('|')) s.append(sv('path', {d}));
  return s;
}

/// [h] tells and does what the road shows:
///   now()     what plays, as the mini-player has it, or null
///   pos()     where it is, in ms
///   seek(ms), menu(row) items for a stop, can(row) whether it has any
///   queue()   {rows, total} from the playing song on
///   routes(now, rows)  other ways to go: [{label, songs}]
///   take(now, route), back()   true when done
///   onRoute() whether there is a queue to go back to
export function mountRoad(node, h) {
  host = node; hooks = h;
  if ('ResizeObserver' in window) {
    new ResizeObserver(() => {
      if (host.hidden || !dom) return;
      clearTimeout(resized);
      resized = setTimeout(draw, 80);
    }).observe(host);
  }
}

/// The Roadmap tab opened, or what plays or comes next changed.
export async function showRoad() {
  const n = hooks.now();
  const mine = ++gen;
  if (!n) { leave('Nothing is playing', 'Play something, and the road ahead shows here.'); return; }
  if (!dom) fill(host, empty('list', 'Loading the queue…', ''));
  const q = await hooks.queue().catch(() => null);
  if (mine !== gen) return;
  if (!q || !q.rows || !q.rows.length) { leave('No queue to show', 'The road shows what comes after this song.'); return; }
  queue = q;
  if (song !== key(n)) {
    // Another song: its own ways to go, once the change has settled.
    song = key(n); routes = []; picked = null;
  }
  await draw();
  findRoutes();
}

/// Looks for the routes again for the same song (back on the own queue).
export function freshRoutes() { song = ''; }

const key = n => n.path + '|' + (n.i ?? '');
const left = n => (n.dur || 0) - hooks.pos();
const late = n => !!n.dur && left(n) < DEADLINE;
const forked = n => n.repeat !== 'one' && !late(n);

function findRoutes() {
  clearTimeout(wait);
  const n = hooks.now(), of = song;
  if (!n || routes.length || !forked(n)) return;
  wait = setTimeout(async () => {
    const found = await hooks.routes(n, queue.rows).catch(() => []);
    if (of !== song || host.hidden || !found.length || !forked(hooks.now() || n)) return;
    routes = found.slice(0, 2);
    draw();
  }, SETTLE);
}

function leave(title, text) {
  dom = null; geo = null; geoKey = ''; song = ''; routes = []; picked = null;
  fill(host, empty('list', title, text));
}

function build() {
  dom = {
    card: el('div', {class: 'rd-card'}),
    view: el('div', {class: 'rd-view'}),
    inner: el('div', {class: 'rd-inner'}),
    roads: sv('svg', {class: 'rd-roads', 'aria-hidden': 'true'}),
    driven: el('div', {class: 'rd-driven'}),
    arrow: el('div', {class: 'rd-arrow', title: 'Drag to seek'}),
    name: el('div', {class: 'rd-name rd-now', 'aria-hidden': 'true'}),
    foot: el('div', {class: 'rd-foot'}),
    home: el('button', {class: 'rd-home', hidden: true, onclick: () => home(true)}, shape('ahead'), 'Recentre'),
    items: new Map(),
  };
  const nav = sv('svg', {viewBox: '0 0 24 24', fill: 'currentColor'});
  nav.append(sv('path', {d: 'M12 3.6 18.6 19 12 15.9 5.4 19z'}));
  dom.arrow.append(nav);
  dom.inner.append(dom.roads, dom.driven, dom.name, dom.arrow);
  dom.view.append(dom.inner);
  dom.view.addEventListener('scroll', () => { dom.home.hidden = away() < 60; }, {passive: true});
  dragging(dom.arrow);
  fill(host, dom.card, el('div', {class: 'rd-stage'}, dom.view, dom.home), dom.foot);
}

const away = () => dom.view.scrollHeight - dom.view.clientHeight - dom.view.scrollTop;
function home(smooth) {
  dom.view.scrollTo({top: dom.view.scrollHeight, behavior: smooth && !still() ? 'smooth' : 'auto'});
}
const still = () => matchMedia('(prefers-reduced-motion:reduce)').matches;

function ahead() {
  const n = hooks.now() || {};
  if (n.repeat === 'one') return [queue.rows[0]];
  return queue.rows.slice(1, 1 + MOST);
}

async function draw() {
  if (!dom) build();
  const mine = ++drawn;
  const w = Math.round(dom.view.clientWidth), h = Math.round(dom.view.clientHeight);
  if (!w || !h || !queue) return;
  const stops = ahead(), k = [w, h, stops.length, routes.length].join();
  if (k !== geoKey) {
    const g = await post('/api/road', {w, h, stops: stops.length, turns: routes.length, preview: 2});
    if (mine !== drawn || !dom) return;
    if (!g.road) return;
    const first = !geo, down = first || away() < 60;
    geo = g.road; geoKey = k;
    dom.inner.style.height = geo.h + 'px';
    if (down) home(false);
  }
  paint(stops);
}

function paint(stops) {
  const g = geo, n = hooks.now();
  if (!n) return;
  const seen = new Set();
  // Everything hangs from the bottom, where the song is: a longer road
  // grows at the top and nothing else moves.
  const put = (id, make, x, y, cls = '') => {
    seen.add(id);
    let e = dom.items.get(id);
    const fresh = !e;
    if (fresh) { e = make(); dom.items.set(id, e); }
    e.style.transform = 'translate(' + x.toFixed(1) + 'px,' + (y - g.h).toFixed(1) + 'px)';
    e.className = e.dataset.cls + (cls ? ' ' + cls : '');
    if (fresh) {
      dom.inner.append(e);
      if (!still()) e.animate([{opacity: 0}, {}], {duration: 220, easing: 'ease-out'});
    }
    return e;
  };
  const label = (id, title, sub, box, cls = '', align = '') => {
    if (!box) return;
    const e = put(id, () => el('div', {'data-cls': 'rd-name', 'aria-hidden': 'true'}, el('b', {class: 'ell'}), el('small', {class: 'ell'})), box[0], box[1] + box[3], cls);
    e.firstChild.textContent = title; e.lastChild.textContent = sub;
    e.style.width = box[2] + 'px'; e.style.textAlign = align;
  };
  const cover = (id, r, s, cls, tag) => {
    const big = s.size;
    const e = put(id, () => el('button', {'data-cls': 'rd-stop'}, coverArt(r.path, {seed: r.title || '', lazy: false})), s.at[0] - big / 2, s.at[1] + big / 2, cls);
    e.style.width = e.style.height = big + 'px';
    e.setAttribute('aria-label', tag + (r.title || 'Unknown') + ' by ' + (r.artist || 'Unknown artist'));
    e.onclick = () => hooks.menu(e, r);
  };

  const once = new Map();
  const idOf = r => { const b = (r.i ?? '') + ':' + r.path, c = once.get(b) || 0; once.set(b, c + 1); return b + ':' + c; };
  const way = picked == null ? null : routes[picked];
  // Reading and tab order: next, the other ways, then the rest.
  stops.forEach((r, i) => {
    const s = g.stops[i], id = idOf(r), cls = (i === 0 && !way ? 'next' : '') + (way ? (i === 0 ? ' dim' : ' gone') : '');
    if (!s) return;
    cover('s' + id, r, s, cls, i === 0 ? 'Next: ' : '');
    label('n' + id, r.title || 'Unknown', r.artist || '', s.label, way ? 'gone' : '', s.before ? 'right' : '');
  });
  routes.forEach((r, i) => {
    const t = g.turns[i], first = r.songs[0];
    if (!t || !first) return;
    const at = t.curve[3], on = picked === i;
    const e = put('t' + i, () => el('button', {'data-cls': 'rd-sign'}), at[0] - 18, at[1] + 18, on ? 'on' : '');
    fill(e, shape(t.left ? 'left' : 'right'));
    e.setAttribute('aria-pressed', String(on));
    e.setAttribute('aria-label', 'Another way: ' + r.label + '. ' + first.title + ' by ' + first.artist);
    e.title = on ? '' : 'Look at this route. Nothing changes yet.';
    e.onclick = () => choose(on ? null : i);
    label('l' + i, r.label, first.title, t.label, on && t.centred ? 'gone' : '', t.centred ? 'center' : '');
    if (on) {
      r.songs.slice(1, 1 + t.stops.length).forEach((x, k) => {
        const s = t.stops[k], id = 'r' + i + ':' + k;
        cover(id, x, s, '', 'Then: ');
        label('m' + id, x.title, x.artist, s.label, '', s.before ? 'right' : '');
      });
    }
  });
  for (const [id, e] of [...dom.items]) {
    if (seen.has(id)) continue;
    dom.items.delete(id);
    if (still()) e.remove();
    else e.animate([{}, {opacity: 0}], {duration: 180, easing: 'ease-in', fill: 'forwards'}).onfinish = () => e.remove();
  }
  roads(stops, way);
  card(stops, way);
  foot(way);
  const now = dom.name;
  fill(now, el('b', {class: 'ell'}, n.title || 'Unknown'), el('small', {class: 'ell'}, n.artist || ''));
  // A new song starts at the bottom: the arrow glides there once.
  if (dom.arrow.dataset.song !== song) {
    if (dom.arrow.dataset.song && !still()) {
      dom.inner.classList.add('glide');
      setTimeout(() => dom && dom.inner.classList.remove('glide'), 380);
    }
    dom.arrow.dataset.song = song;
  }
  lastY = null;
  tickRoad();
}

/// The roads themselves, drawn only when the road or the choice changes.
function roads(stops, way) {
  const g = geo, [x, y0] = g.start, last = g.stops[Math.min(stops.length, g.stops.length) - 1];
  const n = hooks.now() || {};
  const more = n.repeat === 'all' || n.autoplay || queue.total - 1 > stops.length;
  const top = more ? 0 : last ? last.at[1] : g.fork[1];
  const line = (d, cls) => sv('path', {d, class: cls});
  const curve = t => 'M' + t.curve[0].join() + 'C' + t.curve.slice(1).map(p => p.join()).join(' ');
  const parts = [];
  g.turns.forEach((t, i) => { if (i !== picked) parts.push(line(curve(t), 'rd-side')); });
  if (way) parts.push(line('M' + g.fork.join() + 'V' + (g.stops[0] ? g.stops[0].at[1] : g.fork[1]), 'rd-side'));
  const trunk = 'M' + x + ',' + y0 + 'V';
  if (way) {
    const t = g.turns[picked], on = t.stops.length ? t.stops[t.stops.length - 1].at : t.curve[3];
    // One line from the song round the bend, so no seam shows.
    const bend = trunk + t.curve[0][1] + 'C' + t.curve.slice(1).map(p => p.join()).join(' ');
    parts.push(line(bend + 'V' + on[1], 'rd-main'), line(bend, 'rd-way'));
  } else {
    parts.push(line(trunk + top, 'rd-main'));
    if (g.stops[0]) parts.push(line(trunk + g.stops[0].at[1], 'rd-way'));
  }
  dom.roads.setAttribute('viewBox', '0 0 ' + g.w + ' ' + g.h);
  dom.roads.setAttribute('width', g.w); dom.roads.setAttribute('height', g.h);
  dom.roads.replaceChildren(...parts);
}

function card(stops, way) {
  const n = hooks.now() || {}, next = stops[0];
  const s = way ? way.songs[0] : next;
  const sign = way ? (geo.turns[picked].left ? 'left' : 'right') : next ? 'ahead' : 'end';
  const title = way ? s.title : !next ? 'The road ends here' : n.repeat === 'one' ? 'This song again' : next.title || 'Unknown';
  dom.left = el('span', {class: 'num'}); lastLeft = '';
  const sub = way ? [way.label + ' · after this song'] : next ? [n.repeat === 'one' ? '' : (next.artist || 'Unknown artist') + ' · ', dom.left] : ['Nothing after this song'];
  fill(dom.card, el('span', {class: 'rd-ic'}, shape(sign)),
    el('div', {class: 'grow'}, el('b', {class: 'ell', style: 'display:block'}, title), el('div', {class: 'small mute ell'}, ...sub)),
    hooks.onRoute() && !way ? el('button', {class: 'ghost', title: 'Back to the queue you had', 'aria-label': 'Back to my queue', onclick: goBack}, shape('back'), 'My queue') : null);
}

function foot(way) {
  fill(dom.foot, way ? [
    el('button', {onclick: () => choose(null)}, 'Cancel'),
    el('button', {class: 'primary grow', onclick: e => take(e.currentTarget)}, 'Take this route'),
  ] : el('div', {class: 'tiny mute'}, routes.length ? 'Click a grey road to change direction.' : 'Drag the arrow to seek. Click a song for more.'));
}

function choose(i) {
  const n = hooks.now();
  if (i != null && (!n || !forked(n))) return;
  picked = i;
  draw();
}

async function take(b) {
  const n = hooks.now(), way = routes[picked];
  if (!way || !n || !forked(n)) { choose(null); return; }
  b.disabled = true;
  const ok = await hooks.take(n, way).catch(() => false);
  if (!ok) { b.disabled = false; return; }
  // The fork is behind. The next song brings its own.
  routes = []; picked = null;
  if (dom) draw();
}

async function goBack() {
  if (await hooks.back().catch(() => false)) freshRoutes();
}

/// Four times a second from the player's own clock, only while open.
export function tickRoad() {
  if (!dom || !geo || host.hidden || document.hidden || drag) return;
  const n = hooks.now();
  if (!n) return;
  if (late(n) && routes.length) { routes = []; picked = null; draw(); return; }
  const ms = left(n), says = 'in ' + clock(Math.max(0, ms));
  if (dom.left && n.dur && says !== lastLeft) { lastLeft = says; dom.left.textContent = says; }
  drive(n.dur ? hooks.pos() / n.dur : 0);
}

function drive(f) {
  const g = geo, y = g.start[1] + (g.fork[1] - g.start[1]) * Math.max(0, Math.min(1, f));
  if (lastY != null && Math.abs(y - lastY) < .5) return;
  lastY = y;
  const up = y - g.h, x = g.start[0];
  dom.arrow.style.transform = 'translate(' + (x - 19) + 'px,' + (up + 19).toFixed(1) + 'px)';
  dom.driven.style.cssText = 'left:' + (x - 7) + 'px;bottom:' + (g.h - g.start[1] - 7) + 'px;height:' + (g.start[1] - y + 7).toFixed(1) + 'px';
  // Near the fork the name stays below the turnings.
  const ny = Math.max(y, g.fork[1] + 22);
  dom.name.style.transform = 'translate(' + (x + 34) + 'px,' + (ny + 18 - g.h).toFixed(1) + 'px)';
  dom.name.style.width = (g.w - x - 46) + 'px';
}

function dragging(a) {
  let from = 0, f = 0;
  const at = e => {
    const r = dom.inner.getBoundingClientRect(), y = e.clientY - r.top - from;
    return Math.max(0, Math.min(1, (geo.start[1] - y) / (geo.start[1] - geo.fork[1])));
  };
  a.addEventListener('pointerdown', e => {
    const n = hooks.now();
    if (e.button !== 0 || !geo || !n || !n.dur) return;
    e.preventDefault();
    a.setPointerCapture(e.pointerId);
    from = e.clientY - dom.inner.getBoundingClientRect().top - lastY;
    f = at(e); drag = true; a.classList.add('drag');
  });
  a.addEventListener('pointermove', e => {
    if (!drag) return;
    f = at(e);
    const n = hooks.now();
    if (n && n.dur && dom.left) { lastLeft = ''; dom.left.textContent = 'in ' + clock((1 - f) * n.dur); }
    drive(f);
  });
  const end = go => {
    if (!drag) return;
    drag = false; a.classList.remove('drag');
    const n = hooks.now();
    if (go && n && n.dur) hooks.seek(Math.round(Math.min(f * n.dur, n.dur - 1000)));
    lastY = null; tickRoad();
  };
  a.addEventListener('pointerup', () => end(true));
  a.addEventListener('pointercancel', () => end(false));
}
''';
