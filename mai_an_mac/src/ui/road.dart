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
///
/// A turn swings the view round, as on the phone (`road_swing.dart`): the way
/// that was taken straightens, and what was ahead bends to the side. Whoever
/// plays counts the turns, in the queue it sends, so one taken on the phone
/// turns this road too.
const uiRoadJs = r'''
import {el, sv, fill, empty, clock, post} from '/js/core.js';
import {coverArt} from '/js/covers.js';

const MOST = 10, DEADLINE = 2500, SETTLE = 700;
let host = null, hooks = null, dom = null;
let queue = null, geo = null, geoKey = '';
// The roads at the fork ({label, kind, songs}), and where the listener has
// been, as whoever plays keeps it (null from an older phone).
let ways = [], mirrored = false, rec = null, picked = null;
// [turns]: as the queue last drawn had them. [ask]: what the fork's rules are
// still to answer. [due]: a turn whose songs were seen but not drawn yet.
let song = '', turns = null, ask = null, due = null, busy = null, swing = null;
let gen = 0, wait = 0, drawn = 0;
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
///   routes(now, rows)  {found: [{label, songs}], fork}: other ways to go
///   fork()    where the listener has been: {turns, on, home, left}
///   take(now, way), back()   an answer (with the new fork, if it came along)
///             when done, or null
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

/// The Roadmap tab opened ([fresh]), or what plays or comes next changed.
export async function showRoad(fresh = false) {
  const n = hooks.now();
  const mine = ++gen;
  if (!n) { leave('Nothing is playing', 'Play something, and the road ahead shows here.'); return; }
  if (!dom) fill(host, empty('list', 'Loading the queue…', ''));
  const q = await hooks.queue().catch(() => null);
  if (mine !== gen) return;
  if (!q || !q.rows || !q.rows.length) { leave('No queue to show', 'The road shows what comes after this song.'); return; }
  const turned = q.turns != null && q.turns !== turns;
  if (song !== key(n) || (fresh && turned)) {
    // Another song: its own ways to go, once the change has settled.
    forget();
    song = key(n);
  } else if (due) {
    due.q = q;
    return;
  } else if (turned) {
    return turn(q);
  }
  queue = q; turns = q.turns ?? null;
  await draw();
  findRoutes();
}

/// The queue took a turn, here or on the phone. The road stays as it was
/// until it is known where it leads now, then turns.
async function turn(q) {
  const mine = due = {q}, away = !!rec && rec.on != null;
  const told = busy && busy.fork;
  const now = told && told.turns === q.turns ? told : await hooks.fork().catch(() => null);
  if (mine !== due) return;
  due = null;
  queue = mine.q; turns = queue.turns ?? null;
  clearTimeout(wait);
  rec = now;
  if (rec) ask = {ways: ways.map(w => ({label: w.label, kind: w.kind})), mirrored, away, ...sides()};
  else { ways = []; picked = null; }
  await draw();
  if (!rec) findRoutes();
}

const sides = () => ({on: rec && rec.on != null ? rec.on : null, left: rec && rec.left ? rec.left.label : null});

function forget() {
  clearTimeout(wait);
  ways = []; mirrored = false; rec = null; picked = null;
  ask = null; due = null; busy = null;
  endSwing();
}

const key = n => n.path + '|' + (n.i ?? '');
const left = n => (n.dur || 0) - hooks.pos();
const late = n => !!n.dur && left(n) < DEADLINE;
const forked = n => n.repeat !== 'one' && !late(n);

function findRoutes() {
  clearTimeout(wait);
  const n = hooks.now(), of = song;
  if (!n || ways.length || ask || !forked(n)) return;
  wait = setTimeout(async () => {
    const r = await hooks.routes(n, queue.rows).catch(() => null);
    if (!r || of !== song || ways.length || ask || due || host.hidden || !forked(hooks.now() || n)) return;
    const found = (r.found || []).filter(x => x.songs && x.songs.length);
    rec = r.fork || null;
    if (!found.length && !sides().left && sides().on == null) return;
    ask = {found: found.map(x => x.label), ...sides()};
    ways = found.map(x => ({...x, kind: 'offer'}));
    draw();
  }, SETTLE);
}

/// What waits on the road [w], from what is known: the player's own record
/// for a road the listener has been on, [from] for the rest.
function songsOf(w, from) {
  if (w.kind === 'home') return (rec && rec.home) || [];
  if (w.kind === 'left' && rec && rec.left && (!rec.left.label || rec.left.label === w.label)) return rec.left.songs;
  const same = from.find(x => x.label === w.label && x.kind === w.kind);
  return (same && same.songs) || [];
}

const known = w => w.kind !== 'offer';
const homeInSight = () => ways.some(w => w.kind === 'home');

function leave(title, text) {
  forget();
  dom = null; geo = null; geoKey = ''; song = ''; turns = null;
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
    says: el('div', {class: 'rd-says', role: 'status'}),
    items: new Map(),
  };
  const nav = sv('svg', {viewBox: '0 0 24 24', fill: 'currentColor'});
  nav.append(sv('path', {d: 'M12 3.6 18.6 19 12 15.9 5.4 19z'}));
  dom.arrow.append(nav);
  dom.inner.append(dom.roads, dom.driven, dom.name, dom.arrow);
  dom.view.append(dom.inner);
  dom.view.addEventListener('scroll', () => { dom.home.hidden = away() < 60; }, {passive: true});
  dragging(dom.arrow);
  fill(host, dom.card, el('div', {class: 'rd-stage'}, dom.view, dom.home), dom.foot, dom.says);
}

const SIGN = 36, wayId = w => w.kind + ':' + w.label;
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
  const stops = ahead(), k = [w, h, stops.length, ways.length, mirrored].join(), asked = ask;
  let snap = null;
  if (asked || k !== geoKey) {
    const g = await post('/api/road', {w, h, stops: stops.length, turns: ways.length, mirrored, preview: 2, fork: asked});
    // A later drawing asks the same again.
    if (mine !== drawn || !dom || asked !== ask) return;
    if (!g.road) return;
    if (asked && g.fork) {
      if (asked.ways && g.taken != null && geo && !still() && !document.hidden) snap = snapshot(g.taken, g.main);
      const from = ways;
      ways = g.fork.ways.map(x => ({...x, songs: songsOf(x, from)}));
      mirrored = g.fork.mirrored;
      if (asked.ways) {
        dom.says.textContent = rec.on == null ? 'Your queue after this song.' : (rec.on || 'Another way') + ' after this song.';
      }
    }
    if (asked) { ask = null; picked = null; busy = null; }
    const first = !geo, down = first || snap || away() < 60;
    geo = g.road; geoKey = [w, h, stops.length, ways.length, mirrored].join();
    dom.inner.style.height = geo.h + 'px';
    if (down) home(false);
  }
  if (snap) begin(snap, stops); else paint(stops);
}

function paint(stops, snapped = false) {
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
    e.at = {x, up: g.h - y};
    e.className = e.dataset.cls + (cls ? ' ' + cls : '');
    if (fresh) {
      dom.inner.append(e);
      if (!still() && !snapped) e.animate([{opacity: 0}, {}], {duration: 220, easing: 'ease-out'});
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
    e.at.w = big;
    e.setAttribute('aria-label', tag + (r.title || 'Unknown') + ' by ' + (r.artist || 'Unknown artist'));
    e.onclick = () => hooks.menu(e, r);
  };

  const once = new Map();
  const idOf = r => { const b = (r.i ?? '') + ':' + r.path, c = once.get(b) || 0; once.set(b, c + 1); return b + ':' + c; };
  const way = picked == null ? null : ways[picked];
  // Reading and tab order: next, the other ways, then the rest.
  stops.forEach((r, i) => {
    const s = g.stops[i], id = idOf(r), cls = (i === 0 && !way ? 'next' : '') + (way ? (i === 0 ? ' dim' : ' gone') : '');
    if (!s) return;
    cover('s' + id, r, s, cls, i === 0 ? 'Next: ' : '');
    label('n' + id, r.title || 'Unknown', r.artist || '', s.label, way ? 'gone' : '', s.before ? 'right' : '');
  });
  ways.forEach((r, i) => {
    const t = g.turns[i], first = r.songs[0];
    if (!t || (!first && r.kind !== 'home')) return;
    const at = t.curve[3], on = picked === i, id = wayId(r);
    const e = put('t' + id, () => el('button', {'data-cls': 'rd-sign'}), at[0] - SIGN / 2, at[1] + SIGN / 2,
      (on ? 'on' : '') + (known(r) && first ? ' known' : '') + (busy === r ? ' busy' : ''));
    e.at.w = SIGN;
    // A road one has been on shows what waits there; a new one, a turning.
    const face = known(r) ? (first ? first.path : 'ahead') : t.left ? 'left' : 'right';
    if (e.dataset.face !== face) {
      e.dataset.face = face;
      fill(e, known(r) && first ? coverArt(first.path, {seed: first.title || '', lazy: false}) : shape(face));
    }
    const waits = first ? first.title + ' by ' + first.artist : rec && rec.shuffled ? 'Shuffled' : 'Ends here';
    if (known(r)) e.removeAttribute('aria-pressed'); else e.setAttribute('aria-pressed', String(on));
    e.setAttribute('aria-label', known(r)
      ? 'Back to ' + (r.kind === 'home' ? 'my queue' : r.label) + '. ' + (first ? 'Next: ' : '') + waits
      : 'Another way: ' + r.label + '. ' + waits);
    e.title = known(r) ? 'Go this way after this song' : on ? '' : 'Look at this route. Nothing changes yet.';
    e.onclick = () => known(r) ? go(r) : choose(on ? null : i);
    label('l' + id, r.label, first ? first.title : waits, t.label, on && t.centred ? 'gone' : '', t.centred ? 'center' : '');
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
  if (!swing) roads(stops, way);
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

/// How far up the road goes on past the last song shown.
function topOf(stops) {
  const n = hooks.now() || {}, last = geo.stops[Math.min(stops.length, geo.stops.length) - 1];
  const more = n.repeat === 'all' || n.autoplay || queue.total - 1 > stops.length;
  return more ? 0 : last ? last.at[1] : geo.fork[1];
}

/// The roads themselves, drawn only when the road or the choice changes.
function roads(stops, way) {
  const g = geo, [x, y0] = g.start, top = topOf(stops);
  const line = (d, cls) => sv('path', {d, class: cls});
  const curve = t => 'M' + t.curve[0].join() + 'C' + t.curve.slice(1).map(p => p.join()).join(' ');
  const parts = [];
  g.turns.forEach((t, i) => { if (i !== picked) parts.push(line(curve(t), 'rd-side')); });
  if (way) parts.push(line('M' + g.fork.join() + 'V' + (g.stops[0] ? g.stops[0].at[1] : g.fork[1]), 'rd-side'));
  const trunk = 'M' + x + ',' + y0 + 'V';
  if (way) {
    const t = g.turns[picked] || g.turns[0], on = t.stops.length ? t.stops[t.stops.length - 1].at : t.curve[3];
    // One line from the song round the bend, so no seam shows.
    const bend = trunk + t.curve[0][1] + 'C' + t.curve.slice(1).map(p => p.join()).join(' ');
    parts.push(line(bend + 'V' + on[1], 'rd-main'), line(bend, 'rd-way'));
  } else {
    parts.push(line(trunk + top, 'rd-main'));
    if (g.stops[0]) parts.push(line(trunk + g.stops[0].at[1], 'rd-way'));
  }
  paper(parts);
}

function paper(parts) {
  dom.roads.setAttribute('viewBox', '0 0 ' + geo.w + ' ' + geo.h);
  dom.roads.setAttribute('width', geo.w); dom.roads.setAttribute('height', geo.h);
  dom.roads.replaceChildren(...parts);
}

// ── The turn ──
// Everything starts from where it was drawn when the turn was taken, also
// halfway through another one. Heights count from the bottom, where the song
// is, so a road that gets longer moves nothing.
const TURN = 500, ROUND = 'cubic-bezier(.65,0,.35,1)';
const smooth = t => t < .5 ? 4 * t * t * t : 1 - Math.pow(2 - 2 * t, 3) / 2;
const part = (v, a, b) => Math.max(0, Math.min(1, (v - a) / (b - a)));
const mix = (a, b, t) => a.map((p, i) => [p[0] + (b[i][0] - p[0]) * t, p[1] + (b[i][1] - p[1]) * t]);
const rise = pts => pts.map(p => [p[0], geo.h - p[1]]);
const straight = () => {
  const f = geo.fork, to = geo.stops[0] ? geo.stops[0].at : f;
  return rise([0, 1 / 3, 2 / 3, 1].map(k => [f[0] + (to[0] - f[0]) * k, f[1] + (to[1] - f[1]) * k]));
};

/// How it all is drawn now, before the way [taken] becomes the road ahead
/// and that road the way [main].
function snapshot(taken, main) {
  const box = dom.inner.getBoundingClientRect(), items = new Map();
  for (const [id, e] of dom.items) {
    const r = e.getBoundingClientRect(), seen = getComputedStyle(e).opacity;
    items.set(id, {e, x: r.left - box.left, up: box.bottom - r.bottom, w: r.width, seen: +seen});
  }
  const was = swing && swing.now;
  const bend = i => was && was.ways[i] || rise((geo.turns[i] || geo.turns[0]).curve);
  const next = [...items.keys()].find(id => id[0] === 's');
  return {
    items, main, next, taken: ways[taken], lit: picked === taken,
    keep: dom.inner.contains(document.activeElement) || dom.foot.contains(document.activeElement),
    way: bend(taken), others: ways.map((w, i) => i === taken ? null : {w, pts: bend(i), left: (geo.turns[i] || {}).left}).filter(Boolean),
    // Its songs were being looked at, with the road up to them.
    wayEnd: picked === taken && geo.turns[taken].stops.length ? geo.h - geo.turns[taken].stops.at(-1).at[1] : 0,
    ahead: was ? was.ahead : straight(), end: was ? was.end : geo.h - topOf(ahead()),
    previews: picked === taken ? [0, 1].map(k => items.get('r' + taken + ':' + k)).filter(Boolean) : [],
  };
}

function begin(snap, stops) {
  endSwing();
  // Nothing drawn before is moved: it leaves, or hands its place on.
  for (const {e, x, up, seen} of snap.items.values()) {
    for (const a of e.getAnimations()) a.cancel();
    e.style.transform = 'translate(' + x + 'px,' + -up + 'px)';
    e.style.opacity = seen;
    e.inert = true;
  }
  dom.items = new Map();
  dom.inner.classList.add('turning');
  // A road that changes sides goes, and comes back over there: it doesn't
  // cross the one being driven.
  const stays = w => { const i = ways.findIndex(x => same(x, w)), o = snap.others.find(x => same(x.w, w)); return o && i >= 0 && geo.turns[i] && geo.turns[i].left === o.left ? i : null; };
  swing = {
    from: performance.now(), way: snap.way, lit: snap.lit, wayEnd: snap.wayEnd, ahead: snap.ahead, end: snap.end, main: snap.main ?? null,
    others: snap.others.map(o => ({pts: o.pts, to: stays(o.w)})), ghosts: [], now: null,
  };
  paint(stops, true);

  const spent = new Set(), item = id => dom.items.get(id);
  const move = (e, from, seen) => {
    const a = e.at, at = p => 'translate(' + p.x + 'px,' + -p.up + 'px) scale(' + p.w / a.w + ')';
    e.animate([{transform: at(from)}, {transform: at(a)}], {duration: TURN * .8, easing: ROUND, fill: 'backwards'});
    if (seen) e.animate(seen, {duration: TURN, fill: 'backwards'});
  };
  // The same picture goes on: it isn't loaded or faded in again.
  const carry = (e, old) => {
    const a = e.querySelector('.cover'), b = old.e.querySelector('.cover');
    if (!a || !b || a.dataset.cp !== b.dataset.cp) return false;
    a.replaceWith(b);
    if (old.e.classList.contains('dim')) b.animate([{opacity: .35}, {opacity: 1}], {duration: TURN * .4});
    old.e.remove(); spent.add(old.e);
    return true;
  };
  const late = [{opacity: 0}, {opacity: 0, offset: .55}, {opacity: 1}], unveil = [{opacity: 0}, {opacity: 0, offset: .25}, {opacity: 1, offset: .75}, {opacity: 1}];

  const covers = [...dom.items].filter(([id]) => id[0] === 's').map(([, e]) => e);
  const sign = snap.items.get('t' + wayId(snap.taken));
  covers.forEach((e, k) => {
    const from = k === 0 ? sign : snap.previews[k - 1];
    if (from) {
      const carried = carry(e, from);
      move(e, from, carried ? null : unveil);
      if (!carried && k === 0) {
        // Its sign goes along, and becomes the cover on the way.
        const g = from.e, a = e.at;
        spent.add(g); swing.ghosts.push(g);
        g.animate([{transform: 'translate(' + from.x + 'px,' + -from.up + 'px) scale(1)'},
          {transform: 'translate(' + a.x + 'px,' + -a.up + 'px) scale(' + a.w / from.w + ')'}], {duration: TURN * .8, easing: ROUND, fill: 'forwards'});
        g.animate([{opacity: 1}, {opacity: 1, offset: .25}, {opacity: 0, offset: .75}, {opacity: 0}], {duration: TURN, fill: 'forwards'});
      }
    } else {
      const x = (sign ? sign.x + sign.w / 2 : e.at.x + e.at.w / 2) - e.at.w / 2;
      move(e, {x, up: e.at.up, w: e.at.w}, [{opacity: 0}, {opacity: 1, offset: .8}, {opacity: 1}]);
    }
  });
  ways.forEach((w, i) => {
    const e = item('t' + wayId(w));
    if (!e) return;
    const from = i === swing.main ? snap.items.get(snap.next) : stays(w) === i ? snap.items.get('t' + wayId(w)) : null;
    if (!from) { e.animate(late, {duration: TURN, fill: 'backwards'}); return; }
    move(e, from, carry(e, from) ? null : unveil);
  });
  // Names come last, once their songs stand.
  for (const [id, e] of dom.items) if ('nlm'.includes(id[0])) e.animate(late, {duration: TURN, fill: 'backwards'});
  for (const {e, seen} of snap.items.values()) {
    if (spent.has(e)) continue;
    swing.ghosts.push(e);
    e.animate([{opacity: seen}, {opacity: 0}], {duration: TURN * .4, fill: 'forwards'});
  }
  if (snap.keep && covers[0]) covers[0].focus({preventScroll: true});

  const mine = swing;
  const step = () => {
    if (swing !== mine || !dom) return;
    const v = (performance.now() - mine.from) / TURN;
    if (v >= 1) { endSwing(); roads(ahead(), picked == null ? null : ways[picked]); return; }
    swung(Math.max(0, v));
    requestAnimationFrame(step);
  };
  step();
  // A hidden page draws no frames.
  setTimeout(() => { if (swing === mine) { endSwing(); if (dom) draw(); } }, TURN * 2);
}

const same = (a, b) => a.kind === b.kind && a.label === b.label;

function endSwing() {
  if (!swing) return;
  for (const e of swing.ghosts) e.remove();
  swing = null;
  if (dom) dom.inner.classList.remove('turning');
}

/// The roads [v] (0 to 1) of the way through the turn.
function swung(v) {
  const s = swing, t = smooth(part(v, 0, .8)), over = part(v, 0, .3), h = geo.h;
  const goal = i => i == null || !geo.turns[i] ? null : rise(geo.turns[i].curve);
  const main = goal(s.main);
  const way = mix(s.way, straight(), t), old = main ? mix(s.ahead, main, t) : s.ahead;
  const p = q => q[0].toFixed(1) + ',' + (h - q[1]).toFixed(1);
  const curve = b => 'M' + p(b[0]) + 'C' + b.slice(1).map(p).join(' ');
  const line = (d, cls, seen = 1) => sv('path', {d, class: cls, style: 'opacity:' + seen.toFixed(3)});
  const sides = [], mains = [], lines = [], drawnWays = [];
  for (const o of s.others) {
    const to = goal(o.to), at = to ? mix(o.pts, to, t) : o.pts;
    if (to) drawnWays[o.to] = at;
    sides.push(line(curve(at), 'rd-side', to ? 1 : 1 - part(v, 0, .4)));
  }
  if (s.main != null) drawnWays[s.main] = old;
  ways.forEach((_, i) => {
    if (i !== s.main && !s.others.some(o => o.to === i)) sides.push(line(curve(goal(i)), 'rd-side', part(v, .55, 1)));
  });
  // What was ahead: its far end goes, the bend stays as a side road.
  const gone = 1 - t, tip = old[3][1];
  sides.push(line(curve(old), 'rd-side', main ? 1 : gone), line(curve(way), 'rd-side'));
  if (!s.lit) mains.push(line(curve(old) + 'V' + (h - Math.max(tip, tip + (s.end - tip) * gone)).toFixed(1), 'rd-main', gone));
  const trunk = 'M' + geo.start[0] + ',' + geo.start[1] + 'V' + (h - way[0][1]).toFixed(1);
  const up = way[3][1], far = Math.max(s.wayEnd, s.way[3][1]), end = Math.max(up, far + (h - topOf(ahead()) - far) * t);
  mains.push(line(trunk, 'rd-main'), line(curve(way) + 'V' + (h - end).toFixed(1), 'rd-main', s.lit ? 1 : over));
  // The line lets go of one way and follows the other.
  if (!s.lit) lines.push(line(curve(old), 'rd-way', .7 * (1 - over)));
  lines.push(line(trunk, 'rd-way', .7), line(curve(way), 'rd-way', s.lit ? .7 : .7 * over));
  s.now = {ways: drawnWays, ahead: way, end};
  paper([...sides, ...mains, ...lines]);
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
    // The way back is a road. Only where none can be seen (a song that
    // repeats, its last seconds) is it a button.
    !hooks.onRoute() || way ? null
      : homeInSight() || ask || due ? (rec && rec.on ? el('span', {class: 'rd-on ell', title: 'The route you are on'}, rec.on) : null)
      : el('button', {class: 'ghost', title: 'Back to the queue you had', 'aria-label': 'Back to my queue', onclick: () => go({kind: 'home', label: 'My queue', songs: []})}, shape('back'), 'My queue'));
}

function foot(way) {
  fill(dom.foot, way ? [
    el('button', {onclick: () => choose(null)}, 'Cancel'),
    el('button', {class: 'primary grow', onclick: e => take(e.currentTarget)}, 'Take this route'),
  ] : el('div', {class: 'tiny mute'}, ways.length ? 'Click a side road to change direction.' : 'Drag the arrow to seek. Click a song for more.'));
}

function choose(i) {
  const n = hooks.now();
  if (i != null && (!n || !forked(n))) return;
  picked = i;
  draw();
}

function take(b) {
  const way = ways[picked], n = hooks.now();
  if (!way || !n || !forked(n)) { choose(null); return; }
  b.disabled = true;
  return go(way, b);
}

/// Goes [way] after this song. The road turns once the queue has.
async function go(way, b = null) {
  const n = hooks.now();
  if (busy || !n || (way.kind !== 'home' && !forked(n))) return;
  busy = way;
  if (!b) draw();
  const done = await (way.kind === 'home' ? hooks.back() : hooks.take(n, way)).catch(() => null);
  if (busy !== way) return;
  if (!done) {
    busy = null;
    if (b) b.disabled = false;
    if (dom) draw();
    return;
  }
  way.fork = done.fork;
  // An older phone doesn't count its turns: the fork is behind, and the next
  // song brings its own. So too if the queue never came.
  setTimeout(() => {
    if (busy !== way) return;
    forget();
    song = '';
    if (dom) showRoad();
  }, turns == null ? 0 : 4000);
}

/// Four times a second from the player's own clock, only while open.
export function tickRoad() {
  if (!dom || !geo || host.hidden || document.hidden || drag) return;
  const n = hooks.now();
  if (!n) return;
  if (late(n) && ways.length) { ways = []; mirrored = false; picked = null; draw(); return; }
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
