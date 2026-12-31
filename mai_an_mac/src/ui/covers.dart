/// Album covers in the page (`/js/covers.js`, Companion 3.3 step 1e).
///
/// [coverArt] draws a placeholder at once (a gradient and the album's first
/// letter, from a hash of its name, so it is stable) and swaps in the cover
/// when the Mac has it. Covers are asked for only once the tile scrolls into
/// view, in batches, through `POST /api/covers`; the Mac answers known paths
/// from its index and asks the phone (`art.covers`) for the rest.
///
/// [artistArt] does the same for artist pictures by name (4.2.0), through
/// `POST /api/artists`: the phone finds them on Deezer's free API.
const uiCoversJs = r'''
import {el, icon} from '/js/core.js';
import {app} from '/js/state.js';

const H = {'x-maian': '1', 'content-type': 'application/json'};
const NULL_MS = 120000;

export function coverUrl(key) { return key[0] === '/' ? key : '/api/now/art?key=' + encodeURIComponent(key); }

// Batches lookups by id (a track path, or an artist name) to [url], which
// answers {covers: {id: key | null}}.
function resolver(url, field, per) {
  // id → {key, at}. A null is retried after a while: it may only mean the
  // phone was away.
  const known = new Map();
  const waiting = new Map();
  let timer = 0, busy = false;
  function cached(id) {
    const k = known.get(id);
    if (!k) return undefined;
    if (k.key == null && Date.now() - k.at > NULL_MS) { known.delete(id); return undefined; }
    return k.key;
  }
  function lookup(id) {
    if (!id) return Promise.resolve(null);
    const c = cached(id);
    if (c !== undefined) return Promise.resolve(c);
    return new Promise(res => {
      const list = waiting.get(id);
      if (list) list.push(res); else waiting.set(id, [res]);
      if (!timer) timer = setTimeout(flush, 40);
    });
  }
  async function flush() {
    timer = 0;
    if (busy) { timer = setTimeout(flush, 80); return; }
    const ids = [...waiting.keys()].slice(0, per);
    if (!ids.length) return;
    const cbs = ids.map(p => { const l = waiting.get(p); waiting.delete(p); return l; });
    busy = true;
    let covers = {};
    try {
      const r = await fetch(url, {method: 'POST', headers: H, body: JSON.stringify({[field]: ids})});
      const j = await r.json();
      covers = (j && j.covers) || {};
    } catch (_) {}
    busy = false;
    const now = Date.now();
    ids.forEach((p, i) => {
      const key = typeof covers[p] === 'string' ? covers[p] : null;
      known.set(p, {key, at: now});
      for (const cb of cbs[i]) cb(key);
    });
    if (waiting.size && !timer) timer = setTimeout(flush, 0);
  }
  return {known, cached, lookup};
}

const albums = resolver('/api/covers', 'paths', 200);
const artists = resolver('/api/artists', 'names', 20);
// Few at a time: these may be looked up online, one after the other.
const results = resolver('/api/search/covers', 'albums', 2);
const known = albums.known;
const cached = albums.cached;

/// The cover key for a track path, or null when it has none (or the phone
/// can't say right now).
export function coverKey(path) { return albums.lookup(path); }

// What a tile shows: the picture [key], or its placeholder alone.
function put(box, key) {
  for (const i of box.querySelectorAll(':scope > img')) i.remove();
  if (key) box.append(img(key));
}

/// The songs [refs] and the artists [names] were just edited: every tile on
/// screen that shows one asks for its picture again.
export function picturesChanged(refs, names) {
  const songs = new Set(refs || []), acts = new Set((names || []).filter(Boolean));
  for (const p of songs) known.delete(p);
  for (const n of acts) artists.known.delete(n);
  for (const box of document.querySelectorAll('.cover[data-cp]')) if (songs.has(box.dataset.cp)) coverKey(box.dataset.cp).then(k => put(box, k));
  for (const box of document.querySelectorAll('.cover[data-an]')) if (acts.has(box.dataset.an)) artists.lookup(box.dataset.an).then(k => put(box, k));
  for (const box of document.querySelectorAll('.cover.mosaic')) if (box._again && box._of.some(p => songs.has(p))) box._again();
}

function hash(s) {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); }
  return h >>> 0;
}

/// A stable gradient and letter for an album with no cover.
export function placeholder(seed = '', {glyph = null} = {}) {
  const h = hash(seed || '?');
  const a = h % 360, b = (a + 40 + (h >> 9) % 60) % 360;
  const letter = (seed.replace(/^(the|a|an)\s+/i, '').match(/[\p{L}\p{N}]/u) || [''])[0].toUpperCase();
  const ph = el('div', {class: 'cover-ph', style: `background:linear-gradient(135deg,hsl(${a} 42% 38%),hsl(${b} 48% 22%))`},
    glyph ? icon(glyph) : letter ? el('span', {}, letter) : icon('note'));
  return ph;
}

// Tiles ask for their cover once they come into view.
const seen = new WeakMap();
const io = 'IntersectionObserver' in window ? new IntersectionObserver(es => {
  for (const e of es) {
    if (!e.isIntersecting) continue;
    io.unobserve(e.target);
    const go = seen.get(e.target); seen.delete(e.target);
    if (go) go();
  }
}, {rootMargin: '300px'}) : null;

/// A tile dropped before it was seen (/js/morph.js kept the one on screen).
export function forgetCover(node) { if (io && seen.has(node)) { io.unobserve(node); seen.delete(node); } }

function whenSeen(node, go) {
  if (!io) return go();
  seen.set(node, go);
  io.observe(node);
}

function img(key, onFail) {
  const i = el('img', {src: coverUrl(key), alt: '', loading: 'lazy', decoding: 'async'});
  i.addEventListener('error', () => { i.remove(); if (onFail) onFail(); });
  return i;
}

/// The picture at [src], or [instead]'s node where it can't be loaded: never
/// the browser's broken picture.
export function pictureOr(src, instead, attrs = {}) {
  const i = el('img', {alt: '', ...attrs, src});
  i.addEventListener('error', () => i.replaceWith(instead()), {once: true});
  return i;
}

/// A small picture the library keeps, by its key; an artist's is [round].
export function keptPicture(key, round) {
  const size = 'width:48px;height:48px;border-radius:' + (round ? '50%' : '6px');
  return pictureOr(coverUrl(key),
    () => el('div', {class: 'cover', 'data-key': key, style: size}, placeholder('', {glyph: round ? 'user' : 'note'})),
    {'data-key': key, loading: 'lazy', style: size + ';object-fit:cover;flex:none'});
}

/// A cover tile for the album [path] belongs to. [seed] names the album for
/// the placeholder (e.g. album + artist). [size] in px, or null for CSS.
/// [lazy] false asks at once (a sheet's tile, which is always in view).
export function coverArt(path, {seed = '', size = null, cls = '', round = null, lazy = true} = {}) {
  const box = el('div', {class: 'cover' + (cls ? ' ' + cls : '')});
  if (size) box.style.cssText = `width:${size}px;height:${size}px`;
  if (round != null) box.style.borderRadius = round + 'px';
  box.append(placeholder(seed));
  if (path) box.dataset.cp = path;
  // /js/morph.js keeps a picture box for the same song as it is.
  box.dataset.pic = 'c:' + path + '|' + seed;
  const show = key => put(box, key);
  const c = cached(path);
  if (c !== undefined) show(c);
  else if (path && !lazy) coverKey(path).then(show);
  else if (path) whenSeen(box, () => coverKey(path).then(show));
  return box;
}

/// The cover of an album Soulseek found, by its [artist] and name: the
/// library's own, or one looked up online (search_covers.dart).
export function resultCover(artist, album, seed) {
  const box = el('div', {class: 'cover'}, placeholder(seed || album || '')), id = artist && album ? artist + '\n' + album : '';
  box.dataset.pic = 'f:' + id + '|' + seed;
  const c = id ? results.cached(id) : null;
  if (c !== undefined) put(box, c);
  else whenSeen(box, () => results.lookup(id).then(key => { box.classList.add('fresh'); put(box, key); }));
  return box;
}

/// Covers in the library changed: ask again as tiles are drawn.
export function forgetAllCovers() { known.clear(); artists.known.clear(); }

/// An artist's picture, round, over a placeholder with their initial. The
/// library's own (5.3), found with the other missing details or chosen by hand.
export function artistArt(name, {size = null, cls = '', lazy = true} = {}) {
  const box = el('div', {class: 'cover artist' + (cls ? ' ' + cls : '')});
  if (size) box.style.cssText = `width:${size}px;height:${size}px`;
  box.append(placeholder(name || '?', {glyph: name ? null : 'user'}));
  box.dataset.pic = 'a:' + (name || '') + '|' + !!(app.S && app.S.artist_art);
  if (!(app.S && app.S.artist_art)) return box;
  if (name) box.dataset.an = name;
  const show = key => put(box, key);
  const c = name ? artists.cached(name) : null;
  if (c !== undefined) show(c);
  else if (!lazy) artists.lookup(name).then(show);
  else whenSeen(box, () => artists.lookup(name).then(show));
  return box;
}

/// A playlist's cover, like the phone's: up to four of its albums in a 2×2
/// grid (one fills it), or the playlist's colour and [glyph] when none has art.
/// A [cover] chosen for it (its key) fills it instead.
export function mosaic(tracks = [], {color = '#FF9F0A', size = null, cls = '', glyph = 'note', cover = null} = {}) {
  const box = el('div', {class: 'cover mosaic' + (cls ? ' ' + cls : '')});
  if (size) box.style.cssText = `width:${size}px;height:${size}px`;
  const ph = el('div', {class: 'cover-ph tint', style: `--tint:${color}`}, icon(glyph));
  box.append(ph);
  if (cover) { box.append(el('div', {class: 'cover-grid'}, img(cover))); return box; }
  // One track per album, the first dozen albums: enough to find four covers.
  const byAlbum = new Map();
  for (const t of tracks) {
    if (!t || !t.p || t.missing) continue;
    const k = t.al && t.al !== 'Unknown' ? (t.aa || t.a || '') + '\u0000' + t.al : t.p;
    if (!byAlbum.has(k)) byAlbum.set(k, t.p);
    if (byAlbum.size >= 12) break;
  }
  const paths = [...byAlbum.values()];
  if (!paths.length) return box;
  const draw = keys => {
    for (const g of box.querySelectorAll(':scope > .cover-grid')) g.remove();
    const got = [...new Set(keys.filter(Boolean))];
    if (!got.length) return;
    const grid = el('div', {class: 'cover-grid' + (got.length >= 4 ? ' four' : '')},
      (got.length >= 4 ? got.slice(0, 4) : got.slice(0, 1)).map(k => img(k)));
    box.append(grid);
  };
  box._of = paths;
  box._again = () => Promise.all(paths.map(coverKey)).then(draw);
  const sync = paths.map(cached);
  if (sync.every(k => k !== undefined)) draw(sync);
  else whenSeen(box, box._again);
  return box;
}
''';
