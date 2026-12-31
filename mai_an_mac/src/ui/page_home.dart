/// Home page module (`/js/pages/home.js`), Companion 3.3 step 1c.
///
/// Music, with covers: recently played tracks, recently added albums, your
/// playlists, new releases from your artists (the phone's release sync) and
/// what you listened to. The library's health lives in Settings (5.3).
/// Pairing takes over the page only before any phone has paired.
const uiPageHomeJs = r'''
import {app} from '/js/state.js';
import {
  $, post, get, el, icon, agoMs, dur, fill, item, btn, go, badge,
  qrPair, PAIR_BY_PIN, linked, movingItems, secHead, notify, extCover, openMenu,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {coverArt, keptPicture, mosaic} from '/js/covers.js';
import {renderListening} from '/js/pages/listening.js';
import {morphKids, morphFill} from '/js/morph.js';
import {addLocation} from '/js/library_files.js';
import {renderHealth} from '/js/health.js';
import {openEdit} from '/js/edit.js';
import {openSong} from '/js/song.js';
import {plMenu} from '/js/pages/playlists.js';
import {loadFacts, foundText, openFacts, lookupTime, factsNow, factsMark, factsBar} from '/js/pages/metadata.js';

const HM = {
  landing: null, landingAt: 0, landingBusy: false,
  added: null, addedKey: '',
  played: null, playedKey: '',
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
  if ($('pageTitle') && onHome()) $('pageTitle').textContent = greeting();
  notifCard(s);
  pairHero(s);
  foldersCard(s);
  factsCard(s);
  renderMoving(s);
  renderHealth(s);
  load(s);
  drawShelves(s);
}

// ── Pairing (before any phone has paired) or why the phone is away ──

function pairHero(s) {
  const hero = $('hero'), live = app.live;
  // Once a phone has paired, "not connected" status lives in the topbar device
  // pill (#who), never as a banner under the Home search bar.
  if (live || s.last_client) { hero.hidden = true; HM.sigs.hero = ''; return; }
  // The QR code too: shown, withdrawn or expired, and its minutes left.
  const r = s.remote || {}, qr = r.pairing;
  if (!changed('hero', ['pair', s.pin, s.pin_paused || '', s.ips.join(','), !!r.available, qr ? qr.expires_at + ':' + Math.ceil((qr.expires_at - Date.now()) / 60000) : ''].join('|'))) return;
  hero.hidden = false;
  hero.replaceChildren(el('div', {class: 'row', style: 'gap:18px;align-items:flex-start;flex-wrap:wrap'},
    el('div', {class: 'phone off'}, icon('phone')),
    el('div', {class: 'grow'},
      el('h2', {}, 'Pair your phone'),
      el('div', {class: 'lede'}, 'On the phone: ' + PAIR_BY_PIN + ', then enter'),
      el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
      s.pin_paused ? el('div', {class: 'small'}, s.pin_paused) : null,
      el('div', {class: 'small mute'}, 'Or by hand: ', el('span', {class: 'mono'}, s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network')),
      qrPair(s)),
    el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), 'ghost'))));
}

// ── First run: this computer has no music folders ──

const FOLDERS_LATER = 'maian.folders.later';

/// Until this computer has a folder or drive of its own, Home offers one:
/// without it the computer has nothing to play or stream to the others.
/// "Not now" hides it on this browser; Library and Settings still offer it.
function foldersCard(s) {
  const card = $('foldersCard'), c = s.catalogue || {};
  const show = c.folders === 0 && !localStorage.getItem(FOLDERS_LATER);
  if (!changed('folders', String(show))) return;
  card.hidden = !show;
  if (!show) { card.replaceChildren(); return; }
  card.replaceChildren(el('div', {class: 'row', style: 'gap:14px;align-items:center;flex-wrap:wrap;padding:4px 2px'},
    el('div', {class: 'thumb'}, icon('folder')),
    el('div', {class: 'grow'},
      el('h2', {}, 'Add your music'),
      el('div', {class: 'lede'}, 'This computer has no music folders yet. Add a folder or drive: its songs join the library, play here, and stream to your other devices.')),
    el('div', {class: 'btns'},
      btn('Add a folder or drive…', () => addLocation(), 'primary', 'folder'),
      btn('Not now', () => { localStorage.setItem(FOLDERS_LATER, '1'); foldersCard(app.S || s); }, 'ghost'))));
}

/// Filling in what songs lack (5.3): asked here once, shown while the first
/// songs are looked up, and asked again when they show what it brings.
function factsCard(s) {
  const card = $('factsCard'), f = s.facts;
  if (!changed('facts', JSON.stringify(f || null))) return;
  card.hidden = !f;
  if (!f) { card.replaceChildren(); return; }
  const say = async (body, msg) => {
    const r = await loadFacts(body);
    if (r && r._ok) { if (msg) notify(msg); } else notify('That couldn’t be saved');
  };
  if (f.ask === 'first') { morphKids(card, factsFirst(f)); return; }
  const ask = f.ask === 'on', found = ask ? '' : foundText(f);
  card.replaceChildren(el('div', {class: 'row', style: 'gap:14px;align-items:center;flex-wrap:wrap;padding:4px 2px'},
    el('div', {class: 'thumb'}, icon('disc')),
    el('div', {class: 'grow', style: 'min-width:280px;flex-basis:420px'}, ...(ask ? [
      el('h2', {}, 'Fill in missing details?'),
      el('div', {class: 'lede'}, 'Covers, artist pictures, years, genres and track numbers that your songs lack can be looked up. Only gaps are filled, and only where sources agree: nothing you have changes, your music files stay as they are, and all of it can be undone.'),
      el('div', {class: 'small mute', style: 'margin-top:6px'}, 'Song and artist names are sent to MusicBrainz, Deezer and iTunes. Pictures come from Deezer and the Cover Art Archive. It takes ' + lookupTime(f.songs) + ' on this computer, for all your devices. After the first 20 songs it stops and shows you what it found.'),
    ] : [
      el('h2', {}, found ? 'Does this look right?' : 'Nothing found yet'),
      el('div', {class: 'lede'}, found ? 'Filled in so far: ' + found + '. It goes on with the rest when you say so.' : 'The first songs brought nothing that was missing. It goes on with the rest when you say so.'),
      factsArt(f.art),
    ])),
    el('div', {class: 'btns'}, ...(ask ? [
      btn('Turn on', () => say({on: true}, 'Looking up what is missing'), 'primary'),
      btn('Not now', () => say({on: false}, 'You can turn it on in Tools → Metadata'), 'ghost'),
    ] : [
      btn('Keep going', () => say({go: true}), 'primary'),
      found ? btn('See what was found', async () => { if (await loadFacts()) openFacts(); }, 'ghost') : null,
      btn('Stop', () => say({on: false}, 'Stopped. What was found stays until you undo it'), 'ghost'),
    ]))));
}

const factsArt = art => art.length ? el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap;margin-top:10px'},
  ...art.map(a => keptPicture(a.hash, a.artist))) : null;

/// The first songs being looked up: how far, and what they brought so far.
function factsFirst(f) {
  const [mark, words] = factsNow({...f, on: true, waiting: 1}), found = foundText(f);
  return el('div', {class: 'facts'},
    el('div', {class: 'facts-top'},
      factsMark(mark),
      el('div', {class: 'facts-t'},
        el('h2', {}, 'Looking up your first ' + f.of + ' songs'),
        el('div', {class: 'small mute ell', title: words}, words)),
      btn('Open', () => go('tools/metadata'), 'ghost')),
    factsBar(f.looked, f.of, 'Songs looked up'),
    el('div', {class: 'facts-sum small'},
      el('span', {}, f.looked + ' of ' + f.of + ' looked up'),
      el('span', {class: 'mute'}, found ? 'Found: ' + found : f.looked ? 'Nothing found yet' : 'Then it stops and shows you what it found')),
    factsArt(f.art));
}

/// Notifications turned off for the Companion (PLAN_NOTIFICATIONS.md, M6):
/// its messages are only notifications, so it says so here until closed.
function notifCard(s) {
  const card = $('notifCard'), n = s.notifications;
  const show = !!(n && n.off && !n.closed);
  if (!changed('notif', String(show))) return;
  card.hidden = !show;
  if (!show) { card.replaceChildren(); return; }
  card.replaceChildren(el('div', {class: 'row', style: 'gap:14px;align-items:center;flex-wrap:wrap;padding:4px 2px'},
    el('div', {class: 'thumb bad'}, icon('bell')),
    el('div', {class: 'grow'},
      el('h2', {}, 'Notifications are off'),
      el('div', {class: 'lede'}, 'Mai An Companion’s messages, like finished transfers and problems, appear only as notifications on this computer.')),
    el('div', {class: 'btns'},
      btn('Open System Settings', () => post('/api/notifications/open'), 'primary'),
      btn('Close', () => post('/api/notifications/close'), 'ghost'))));
}

const canPlay = () => app.canDo('play_paths');

// ── Right now (transfers and edits moving) ──

function renderMoving(s) {
  const live = app.live;
  const items = movingItems(s);
  const waitingN = s.pending.filter(t => !s.streaming[t.id]).length;
  if (waitingN) items.push(item('out', 'clock', waitingN + ' track' + (waitingN === 1 ? '' : 's') + ' waiting for the phone', linked(s) ? 'On their way to the phone now' : live ? 'It picks them up on its next check' : 'Sent when the phone connects', btn('View', () => go('downloads'), 'ghost')));
  if (s.library.pending && !linked(s)) items.push(item('', 'list', s.library.pending + ' playlist edit' + (s.library.pending === 1 ? '' : 's') + ' waiting', live ? 'Applied on the phone’s next check' : 'Applied when the phone connects', btn('View', () => go('library/playlists'), 'ghost')));
  const f = s.fetch || {}, lost = (s.check || {}).lost;
  if (f.left && f.waiting) items.push(item('warn', 'disk', f.left + (f.left === 1 ? ' song waits' : ' songs wait') + ' to come here', f.waiting + '. They come by themselves once that changes.', btn('View', () => go('library/tracks'), 'ghost')));
  if (lost) items.push(item('bad', 'alert', lost + (lost === 1 ? ' song file is' : ' song files are') + ' damaged on this computer', 'No other device has a good copy', btn('View', () => go('settings/library'), 'ghost')));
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
  if (rpcCan(s, 'search.landing') && !HM.landingBusy && Date.now() - HM.landingAt > 600000) loadLanding(false);
}

async function loadLanding(refresh) {
  HM.landingBusy = true;
  HM.landingAt = Date.now();
  try {
    HM.landing = await rpcCall('search.landing', {refresh: !!refresh}, {timeoutMs: 25000});
  } catch (e) {
    if (refresh) notify(e.message || 'Could not load new releases', {kind: 'problem'});
  } finally {
    HM.landingBusy = false;
    redraw();
  }
}

async function checkReleases() {
  try {
    await rpcCall('search.refresh_releases', {}, {timeoutMs: 10000});
    if (HM.landing) HM.landing.refreshingReleases = true;
    HM.sigs.releases = '';
    redraw();
    setTimeout(() => loadLanding(true), 8000);
  } catch (e) {
    notify(e.message || 'Could not start the new-release check', {kind: 'problem'});
  }
}

// ── Shelves ──

function drawShelves(s) {
  drawPlayed(s);
  drawAdded(s);
  drawPlaylists(s);
  drawReleases(s);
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
/// The right-click menu of a song's tile, or of its album's.
const songMenu = (ref, album) => [
  album ? null : {label: 'Song details…', icon: 'info', run: () => openSong(ref)},
  {label: album ? 'Edit album…' : 'Edit…', icon: 'file', run: () => openEdit(album ? 'album' : 'song', {ref})},
];

export function tile(cover, title, sub, {open, play, hint, note, key, menu} = {}) {
  const t = el('div', {class: 'stile', 'data-key': key || null, title: hint || title, role: open ? 'button' : null, tabindex: open ? '0' : null,
    onclick: open ? e => { if (!e.target.closest('.stile-play')) open(); } : null,
    onkeydown: open ? e => { if (e.key === 'Enter') open(); } : null,
    oncontextmenu: menu ? e => { e.preventDefault(); openMenu(e.currentTarget, menu, {x: e.clientX, y: e.clientY}); } : null},
    el('div', {class: 'stile-art'}, cover,
      play ? el('button', {class: 'stile-play', title: 'Play', 'aria-label': 'Play ' + title, onclick: e => { e.stopPropagation(); play(); }}, icon('play')) : null),
    el('b', {class: 'ell'}, title),
    sub ? el('small', {class: 'ell'}, sub) : null,
    note ? el('small', {class: 'ell faint'}, note) : null);
  return t;
}

/// New releases as tiles; one opens a search for it. Search shows them too.
export function releaseTiles(list, canImg) {
  return list.slice(0, 18).map(r => {
    const q = [r.artist, r.title].filter(Boolean).join(' ');
    // The phone fetches release covers (the page may not); an older phone
    // can't, so its tiles keep the placeholder instead of a broken image.
    const cover = coverArt('', {seed: r.title || ''});
    const hasImg = !!(r.cover && canImg);
    cover.dataset.pic = 'r:' + (hasImg ? r.cover : '') + '|' + (r.title || '');
    if (hasImg) {
      const im = el('img', {src: extCover(r.cover), alt: '', loading: 'lazy'});
      im.addEventListener('error', () => im.remove());
      cover.append(im);
    }
    return tile(cover, r.title || 'Untitled', r.artist || '',
      {key: 'r:' + r.artist + '\u0000' + r.title, note: [r.dateLabel || r.date, r.type === 'single' ? 'Single' : r.type === 'ep' ? 'EP' : null].filter(Boolean).join(' · '), open: () => app.searchOnline(q), hint: 'Find “' + q + '” to download'});
  });
}

function drawReleases(s) {
  const L = HM.landing;
  const secs = (L && L.sections) || {};
  const list = (L && L.newReleases) || [];
  const can = rpcCan(s, 'search.landing');
  const canImg = rpcCan(s, 'search.image') || !!(s.online_here && s.online_here.available);
  const canRefresh = rpcCan(s, 'search.refresh_releases');
  const show = secs.newReleases !== false && (list.length > 0 || (can && !!(L && L.refreshingReleases)));
  const sig = [show, L && L.refreshingReleases, list.map(r => r.artist + r.title + '|' + (r.cover || '')).join(','), canRefresh, canImg].join('|');
  if (!changed('releases', sig)) return;
  if (!show) { shelf('sec-releases', '', '', []); return; }
  const tiles = releaseTiles(list, canImg);
  const sync = L.releaseSync;
  const desc = L.refreshingReleases ? 'The phone is checking your artists now.'
    : sync && sync.finishedAt ? 'Checked ' + agoMs(sync.finishedAt * (sync.finishedAt < 1e12 ? 1000 : 1)) + ' · ' + sync.artistsChecked + ' artists. Click one to find it to download.'
    : 'Releases by artists in your library. Click one to find it to download.';
  const noCovers = list.some(r => r.cover) && !canImg ? ' Update Mai An on the phone to see their covers.' : '';
  const actions = [];
  if (L.refreshingReleases) actions.push(badge('Checking…', 'warn'));
  else if (canRefresh) actions.push(btn('Check now', checkReleases, 'ghost', 'refresh'));
  shelf('sec-releases', 'New from your artists', desc + noCovers, tiles.length ? tiles : [el('div', {class: 'small mute'}, 'Looking for new releases…')], ...actions);
}

async function playPlaylist(id, name) {
  const d = await get('/api/library/playlist?id=' + encodeURIComponent(id)).catch(() => null);
  const paths = d && d.tracks ? d.tracks.filter(t => !t.missing).map(t => t.p) : [];
  if (!paths.length) { notify('Nothing in “' + name + '” to play'); return; }
  app.playPaths(paths, 0, '“' + name + '”');
}

function drawPlaylists(s) {
  const L = s.library;
  const pls = L.known ? L.playlists.filter(p => !p.deleting) : [];
  const sig = [canPlay(), pls.map(p => [p.id, p.name, p.color, p.count, p.cover, (p.art || []).map(t => t.p).join(';')].join(':')).join(',')].join('|');
  if (!changed('mine', sig)) return;
  const tiles = pls.map(p => tile(
    mosaic(p.art || [], {color: p.color || '#FF9F0A', glyph: p.smart ? 'spark' : 'note', cover: p.cover}),
    p.name, p.count + ' track' + (p.count === 1 ? '' : 's') + (p.seconds ? ' · ' + dur(p.seconds) : ''),
    {key: 'pl:' + p.id, menu: plMenu(p, () => go('library/playlists/' + p.id)), open: () => go('library/playlists/' + p.id), play: canPlay() && p.count && !p.new ? () => playPlaylist(p.id, p.name) : null}));
  shelf('sec-mine', 'Your playlists', null, tiles, btn('All playlists', () => go('library/playlists'), 'ghost', 'arrow'));
}

/// Track rows grouped into albums, in first-seen order: `{al, a, paths, p}`.
function albumsOf(rows, max) {
  const out = new Map();
  for (const t of rows) {
    if (!t || !t.p || t.missing) continue;
    const named = t.al && t.al !== 'Unknown';
    const k = named ? (t.aa || t.a || '') + '\u0000' + t.al : t.p;
    let g = out.get(k);
    if (!g) {
      if (out.size >= max) continue;
      g = {al: named ? t.al : (t.t || t.p.split('/').pop()), a: (named && t.aa) || t.a || '', paths: [], p: t.p, single: !named, ad: t.ad};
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
    {key: 'al:' + g.a + '\u0000' + g.al, menu: songMenu(g.p, !g.single), open: () => { if (g.single) app.setFilter('artist', g.a); else app.setFilter('album', g.al); },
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
    {key: 'p:' + r.p, menu: songMenu(r.p), open: canPlay() ? () => app.playPaths(paths, i, 'recently played') : () => app.setFilter('artist', r.a),
      play: canPlay() ? () => app.playPaths([r.p], 0, '“' + (r.t || 'Track') + '”') : null,
      hint: canPlay() ? 'Play from here' : r.t}));
  shelf('sec-played', 'Recently played', null, tiles, btn('History', () => go('library/recent'), 'ghost', 'clock'));
}

export function initHome() {}
''';
