/// Home page module (`/js/pages/home.js`), Companion 3.3 step 1c.
///
/// What's playing and what's new, with covers: a now-playing hero with the
/// next few tracks, new releases from your artists (the phone's release
/// sync), your playlists, recently added albums, recently played tracks and a
/// listening teaser. Device status is one line; problems live on Devices.
/// Pairing takes over the page only before any phone has paired.
const uiPageHomeJs = r'''
import {app} from '/js/state.js';
import {
  $, post, get, el, icon, size, agoMs, dur, fill, item, btn, go, badge,
  qrPair, viaOf, awayInfo, linked, healthWarnings, H_, movingItems, secHead, toast, extCover,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {coverArt, coverUrl, mosaic} from '/js/covers.js';
import {renderListening} from '/js/pages/listening.js';
import {morphKids, morphFill} from '/js/morph.js';

const HM = {
  landing: null, landingAt: 0, landingBusy: false,
  added: null, addedKey: '',
  played: null, playedKey: '',
  queue: null, queueRev: null,
  sigs: {},
};

function greeting() {
  const h = new Date().getHours();
  return h < 5 ? 'Good night' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
}

const onHome = () => document.body.dataset.page === 'home';
const redraw = () => { if (onHome() && app.S) drawShelves(app.S); };

/// Draws [part] only when its signature changed: state events arrive often,
/// and rebuilding shelves each time would restart their cover loads.
function changed(part, sig) {
  if (HM.sigs[part] === sig) return false;
  HM.sigs[part] = sig;
  return true;
}

export function renderHome(s) {
  $('greet').textContent = greeting();
  statusLine(s);
  pairHero(s);
  nowHero(s);
  renderMoving(s);
  load(s);
  drawShelves(s);
}

// ── One line of device status ──

function statusLine(s) {
  const live = app.live, h = H_();
  const bits = [];
  if (live) {
    bits.push(live.name, viaOf(live));
    if (h && h.battery && h.battery.level != null) bits.push(h.battery.level + '%' + (h.battery.charging ? ' charging' : ''));
    if (h && h.storage && h.storage.free != null) bits.push(size(h.storage.free) + ' free');
  } else if (s.last_client) {
    bits.push(s.last_client + (s.wake && s.wake.waking ? ': waking it…' : ' isn’t connected'));
  } else {
    bits.push(s.name);
  }
  const issues = (s.reports.unseen || 0) + healthWarnings(s).length;
  const cu = s.companion_update;
  morphFill('homeSub', bits.join(' · '),
    issues ? el('a', {class: 'lnk', href: '#devices', style: 'margin-left:10px'}, badge(issues === 1 ? '1 thing to look at' : issues + ' things to look at', 'bad')) : null,
    cu && cu.available && !cu.why_not ? el('a', {class: 'lnk', href: '#settings/selfupdate', style: 'margin-left:10px'}, badge('Companion ' + cu.latest + ' is out', 'ok')) : null);
}

// ── Pairing (before any phone has paired) or why the phone is away ──

function pairHero(s) {
  const hero = $('hero'), live = app.live;
  if (live) { hero.hidden = true; HM.sigs.hero = ''; return; }
  const why = s.last_client ? awayInfo(s) : null;
  if (s.last_client) {
    const w = s.wake || {};
    if (!changed('hero', 'away|' + s.last_client + '|' + (why ? why.textContent : '') + '|' + !!w.wakeable + !!w.waking)) return;
    hero.hidden = false;
    hero.replaceChildren(el('div', {class: 'row', style: 'gap:14px;align-items:center;flex-wrap:wrap'},
      el('div', {class: 'phone off'}, icon('phone')),
      el('div', {class: 'grow'},
        el('h2', {}, w.waking ? 'Waking ' + s.last_client + '…' : s.last_client + ' isn’t connected'),
        w.waking ? el('div', {class: 'lede'}, 'It was asked to connect. This takes a few seconds; a phone that is off, or offline, can’t answer.')
          : why || el('div', {class: 'lede'}, w.wakeable
            ? 'Playing, searching or streaming from here wakes it, or wake it now.'
            : 'Open Mai An on the phone with Companion Sync on: it finds this computer by itself. Until then, Home shows what this computer last saw.')),
      el('div', {class: 'btns'},
        w.wakeable && !w.waking ? btn('Wake it', () => post('/api/phone/wake', {}).catch(e => toast(e.message || 'The phone didn’t answer', {tone: 'bad'})), '', 'phone') : null,
        btn('Network', () => go('devices'), 'ghost', 'phone'))));
    return;
  }
  if (!changed('hero', 'pair|' + s.pin + '|' + s.ips.join(','))) return;
  hero.hidden = false;
  hero.replaceChildren(el('div', {class: 'row', style: 'gap:18px;align-items:flex-start;flex-wrap:wrap'},
    el('div', {class: 'phone off'}, icon('phone')),
    el('div', {class: 'grow'},
      el('h2', {}, 'Pair your phone'),
      el('div', {class: 'lede'}, 'On the phone: Settings → Companion & Sync → Find computer, then enter'),
      el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
      el('div', {class: 'small mute'}, 'Or by hand: ', el('span', {class: 'mono'}, s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network')),
      qrPair(s)),
    el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), 'ghost'))));
}

// ── Now playing ──

function upNext(s) {
  const q = HM.queue;
  if (!q || !q.rows) return [];
  const cur = q.current;
  const at = q.rows.findIndex(r => r.i === cur);
  return q.rows.slice(at < 0 ? 0 : at + 1, (at < 0 ? 0 : at + 1) + 4);
}

function nowHero(s) {
  const n = app.NP;
  if (!n) { if (changed('now', '')) morphFill('homeNow'); return; }
  const next = upNext(s);
  const sig = [n.path, n.art, n.playing, n.title, n.device, canPlay(), next.map(r => r.i + r.path).join(',')].join('|');
  if (!changed('now', sig)) return;
  const art = n.art
    ? el('div', {class: 'cover hero-art'}, el('img', {src: coverUrl(n.art), alt: ''}))
    : coverArt(n.path, {seed: n.album || n.title || '', cls: 'hero-art'});
  const lnk = (text, k) => text ? el('span', {class: 'lnk', title: 'Show in the Library', onclick: () => app.setFilter(k, text)}, text) : null;
  const rows = next.map(r => el('div', {class: 'np-next-row', 'data-key': r.i + '|' + r.path, title: 'Double-click to play now', ondblclick: () => app.nowCmd('play_at', {index: r.i, path: r.path, rev: HM.queue.rev})},
    coverArt(r.path, {seed: r.title || '', size: 34, round: 7}),
    el('div', {class: 't'}, el('b', {class: 'ell'}, r.title || (r.path || '').split('/').pop()), el('small', {class: 'ell'}, r.artist || ''))));
  // Patched, not replaced: a skip changes the words and the cover, and
  // nothing else on the page moves.
  morphFill('homeNow', el('div', {class: 'card np-hero'},
    art,
    el('div', {class: 'np-main'},
      el('div', {class: 'eyebrow'}, el('span', {class: 'dot on'}), (n.playing ? 'Playing on ' : 'Paused on ') + (n.device || 'the phone')),
      el('h2', {class: 'np-title'}, n.title || 'Unknown'),
      el('div', {class: 'mute'}, lnk(n.artist, 'artist'), n.artist && n.album ? ' · ' : null, lnk(n.album, 'album')),
      // The transport is the mini player's, always at the bottom: one set
      // of controls, with seek, shuffle and repeat, rather than two.
      s.queue ? el('div', {class: 'np-ctl'}, btn('Queue', () => app.openQueue(), 'ghost', 'list')) : null),
    rows.length ? el('div', {class: 'np-next'}, el('div', {class: 'eyebrow'}, 'Up next'), rows) : null));
}

const canPlay = () => app.canDo('play_paths');

// ── Right now (transfers and edits moving) ──

function renderMoving(s) {
  const live = app.live;
  const items = movingItems(s);
  const waitingN = s.pending.filter(t => !s.streaming[t.id]).length;
  if (waitingN) items.push(item('out', 'clock', waitingN + ' track' + (waitingN === 1 ? '' : 's') + ' waiting for the phone', linked(s) ? 'On their way to the phone now' : live ? 'It picks them up on its next check' : 'Sent when the phone connects', btn('View', () => go('devices/transfers'), 'ghost')));
  if (s.library.pending && !linked(s)) items.push(item('', 'list', s.library.pending + ' playlist edit' + (s.library.pending === 1 ? '' : 's') + ' waiting', live ? 'Applied on the phone’s next check' : 'Applied when the phone connects', btn('View', () => go('playlists'), 'ghost')));
  morphFill('now', el('div', {class: 'list'}, items));
  $('nowCard').hidden = !items.length;
}

// ── Loading ──

async function load(s) {
  const L = s.library;
  const libKey = L.at + '|' + L.rev + '|' + L.tracks;
  if (L.known && HM.addedKey !== libKey) {
    HM.addedKey = libKey;
    get('/api/library/tracks?sort=added&desc=1&limit=400').then(d => { HM.added = (d && d.rows) || []; redraw(); }).catch(() => {});
  }
  const playKey = L.at + '|' + L.plays;
  if (L.known && HM.playedKey !== playKey) {
    HM.playedKey = playKey;
    get('/api/library/history?limit=120').then(d => { HM.played = (d && d.rows) || []; redraw(); }).catch(() => {});
  }
  const q = s.queue && s.live && s.live.up ? s.queue : null;
  if (!q) HM.queue = null;
  else if (q.rev !== HM.queueRev) {
    HM.queueRev = q.rev;
    get('/api/now/queue').then(d => { if (d && d.rows) HM.queue = d; if (onHome() && app.S) nowHero(app.S); }).catch(() => {});
  }
  if (rpcCan(s, 'search.landing') && !HM.landingBusy && Date.now() - HM.landingAt > 600000) loadLanding(false);
}

async function loadLanding(refresh) {
  HM.landingBusy = true;
  HM.landingAt = Date.now();
  try {
    HM.landing = await rpcCall('search.landing', {refresh: !!refresh}, {timeoutMs: 25000});
  } catch (e) {
    if (refresh) toast(e.message || 'Could not load new releases', {tone: 'bad'});
  } finally {
    HM.landingBusy = false;
    redraw();
  }
}

async function checkReleases() {
  try {
    await rpcCall('search.refresh_releases', {}, {timeoutMs: 10000});
    toast('Checking your artists for new releases on the phone…');
    if (HM.landing) HM.landing.refreshingReleases = true;
    HM.sigs.releases = '';
    redraw();
    setTimeout(() => loadLanding(true), 8000);
  } catch (e) {
    toast(e.message || 'Could not start the new-release check', {tone: 'bad'});
  }
}

// ── Shelves ──

function drawShelves(s) {
  drawReleases(s);
  drawPlaylists(s);
  drawAdded(s);
  drawPlayed(s);
  // Listening (its own page before 4.2.0) closes Home.
  renderListening(s);
}

function shelf(id, title, desc, tiles, ...actions) {
  const sec = $(id);
  sec.hidden = !tiles.length;
  if (!tiles.length) { sec.replaceChildren(); return; }
  // Tiles carry keys, so a new play slides in at the front while the rest
  // keep their nodes (and their loaded covers).
  morphKids(sec, secHead(title, desc, ...actions), el('div', {class: 'shelf'}, tiles));
}

/// A shelf tile: cover, two lines, and a play button over the cover.
function tile(cover, title, sub, {open, play, hint, note, key} = {}) {
  const t = el('div', {class: 'stile', 'data-key': key || null, title: hint || title, role: open ? 'button' : null, tabindex: open ? '0' : null,
    onclick: open ? e => { if (!e.target.closest('.stile-play')) open(); } : null,
    onkeydown: open ? e => { if (e.key === 'Enter') open(); } : null},
    el('div', {class: 'stile-art'}, cover,
      play ? el('button', {class: 'stile-play', title: 'Play', 'aria-label': 'Play ' + title, onclick: e => { e.stopPropagation(); play(); }}, icon('play')) : null),
    el('b', {class: 'ell'}, title),
    sub ? el('small', {class: 'ell'}, sub) : null,
    note ? el('small', {class: 'ell faint'}, note) : null);
  return t;
}

function drawReleases(s) {
  const L = HM.landing;
  const secs = (L && L.sections) || {};
  const list = (L && L.newReleases) || [];
  const can = rpcCan(s, 'search.landing');
  const sig = [can, secs.newReleases, L && L.refreshingReleases, list.map(r => r.artist + r.title).join(','), rpcCan(s, 'search.refresh_releases'), rpcCan(s, 'search.image')].join('|');
  if (!changed('releases', sig)) return;
  if (!can || secs.newReleases === false || (!list.length && !(L && L.refreshingReleases))) { shelf('sec-releases', '', '', []); return; }
  const tiles = list.slice(0, 18).map(r => {
    const q = [r.artist, r.title].filter(Boolean).join(' ');
    // The phone fetches release covers (the page may not); an older phone
    // can't, so its tiles keep the placeholder instead of a broken image.
    const cover = coverArt('', {seed: r.title || ''});
    if (r.cover && rpcCan(s, 'search.image')) {
      const im = el('img', {src: extCover(r.cover), alt: '', loading: 'lazy'});
      im.addEventListener('error', () => im.remove());
      cover.append(im);
    }
    return tile(cover, r.title || 'Untitled', r.artist || '',
      {key: 'r:' + r.artist + '\u0000' + r.title, note: [r.dateLabel || r.date, r.type === 'single' ? 'Single' : r.type === 'ep' ? 'EP' : null].filter(Boolean).join(' · '), open: () => app.searchOnline(q, 'qobuz', r.type === 'single' ? 'track' : 'album'), hint: 'Find “' + q + '” to download'});
  });
  const sync = L.releaseSync;
  const desc = L.refreshingReleases ? 'The phone is checking your artists now.'
    : sync && sync.finishedAt ? 'Checked ' + agoMs(sync.finishedAt * (sync.finishedAt < 1e12 ? 1000 : 1)) + ' · ' + sync.artistsChecked + ' artists. Click one to find it to download.'
    : 'Releases by artists in your library. Click one to find it to download.';
  const noCovers = list.some(r => r.cover) && !rpcCan(s, 'search.image') ? ' Update Mai An on the phone to see their covers.' : '';
  const actions = [];
  if (L.refreshingReleases) actions.push(badge('Checking…', 'warn'));
  else if (rpcCan(s, 'search.refresh_releases')) actions.push(btn('Check now', checkReleases, 'ghost', 'refresh'));
  shelf('sec-releases', 'New from your artists', desc + noCovers, tiles.length ? tiles : [el('div', {class: 'small mute'}, 'Looking for new releases…')], ...actions);
}

async function playPlaylist(id, name) {
  const d = await get('/api/library/playlist?id=' + encodeURIComponent(id)).catch(() => null);
  const paths = d && d.tracks ? d.tracks.filter(t => !t.missing).map(t => t.p) : [];
  if (!paths.length) { toast('Nothing in “' + name + '” to play'); return; }
  app.playPaths(paths, 0, '“' + name + '”');
}

function drawPlaylists(s) {
  const L = s.library;
  const pls = L.known ? L.playlists.filter(p => !p.deleting) : [];
  const sig = [canPlay(), pls.map(p => [p.id, p.name, p.color, p.count, (p.art || []).map(t => t.p).join(';')].join(':')).join(',')].join('|');
  if (!changed('mine', sig)) return;
  const tiles = pls.map(p => tile(
    mosaic(p.art || [], {color: p.color || '#FF9F0A', glyph: p.smart ? 'spark' : 'note'}),
    p.name, p.count + ' track' + (p.count === 1 ? '' : 's') + (p.seconds ? ' · ' + dur(p.seconds) : ''),
    {key: 'pl:' + p.id, open: () => go('playlists/' + p.id), play: canPlay() && p.count && !p.new ? () => playPlaylist(p.id, p.name) : null}));
  shelf('sec-mine', 'Your playlists', null, tiles, btn('All playlists', () => go('playlists'), 'ghost', 'arrow'));
}

/// Track rows grouped into albums, in first-seen order: `{al, a, paths, p}`.
function albumsOf(rows, max) {
  const out = new Map();
  for (const t of rows) {
    if (!t || !t.p || t.missing) continue;
    const named = t.al && t.al !== 'Unknown';
    const k = named ? (t.a || '') + '\u0000' + t.al : t.p;
    let g = out.get(k);
    if (!g) {
      if (out.size >= max) continue;
      g = {al: named ? t.al : (t.t || t.p.split('/').pop()), a: t.a || '', paths: [], p: t.p, single: !named, ad: t.ad};
      out.set(k, g);
    }
    g.paths.push(t.p);
  }
  // Files in an album folder are usually numbered: play them in that order.
  for (const g of out.values()) g.paths.sort((x, y) => x.localeCompare(y, undefined, {numeric: true}));
  return [...out.values()];
}

function drawAdded(s) {
  const rows = HM.added || [];
  const sig = canPlay() + '|' + rows.slice(0, 400).map(r => r.p).join(',').length + '|' + (rows[0] && rows[0].p);
  if (!changed('added', sig)) return;
  const albums = albumsOf(rows, 16);
  const tiles = albums.map(g => tile(coverArt(g.p, {seed: g.al}), g.al, [g.a, g.ad ? agoMs(g.ad * 1000) : null].filter(Boolean).join(' · '),
    {key: 'al:' + g.a + '\u0000' + g.al, open: () => { if (g.single) app.setFilter('artist', g.a); else app.setFilter('album', g.al); },
      play: canPlay() ? () => app.playPaths(g.paths, 0, '“' + g.al + '”') : null,
      hint: g.single ? g.al : 'Show “' + g.al + '” in the Library'}));
  shelf('sec-added', 'Recently added', null, tiles, btn('Library', () => go('library'), 'ghost', 'arrow'));
}

function drawPlayed(s) {
  const rows = HM.played || [];
  const seen = new Set(), picks = [];
  for (const r of rows) {
    if (!r.p || r.missing || seen.has(r.p)) continue;
    seen.add(r.p); picks.push(r);
    if (picks.length >= 16) break;
  }
  const sig = canPlay() + '|' + picks.map(r => r.p + r.at).join(',');
  if (!changed('played', sig)) return;
  const paths = picks.map(r => r.p);
  const tiles = picks.map((r, i) => tile(coverArt(r.p, {seed: r.al || r.t || ''}), r.t || r.p.split('/').pop(), [r.a, agoMs(r.at)].filter(Boolean).join(' · '),
    {key: 'p:' + r.p, open: canPlay() ? () => app.playPaths(paths, i, 'recently played') : () => app.setFilter('artist', r.a),
      play: canPlay() ? () => app.playPaths([r.p], 0, '“' + (r.t || 'Track') + '”') : null,
      hint: canPlay() ? 'Play from here' : r.t}));
  shelf('sec-played', 'Recently played', null, tiles, btn('History', () => go('library/recent'), 'ghost', 'clock'));
}

export function initHome() {}
''';
