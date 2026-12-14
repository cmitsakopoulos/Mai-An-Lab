/// Search page module (`/js/pages/search.js`): Local mirror, Qobuz, Deezer, and
/// Soulseek (Phase B6), plus Pack 3: the phone's landing cards and recent
/// searches, result sort / filter / hide-owned, multi-select batch download,
/// 30-second previews played on this Mac, and Soulseek power controls (stay
/// online, folder view, format / bitrate filters, wishlist, share rescan).
const uiPageSearchJs = r'''
import {app} from '/js/state.js';
import {
  $, get, el, icon, size, mmss, nTracks, fill, badge, btn, empty, notice,
  item, more, notify, go, extCover, showPop, closeMenu, getMenuOpen,
  phoneAway,
} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {artistArt} from '/js/covers.js';
import {recentSearches, rememberSearch, completionFor, matchingRecent, ghostText, recentRow} from '/js/suggest.js';
import {confirmAction, openSheet} from '/js/components.js';

// Where a query goes. Library is the default; the others are picked on the
// glass each time (never restored on their own) and run on the phone, which
// refuses Qobuz and Deezer while its VPN is off.
const SOURCES = {
  local: {name: 'Library', color: null, sub: 'Instant, in this computer\'s copy of the phone\'s library'},
  qobuz: {name: 'Qobuz', color: '#4C8DFF'},
  deezer: {name: 'Deezer', color: '#B26BFF'},
  soulseek: {name: 'Soulseek', color: '#3DBE7A'},
};
const external = src => src !== 'local';

const SR = {
  source: 'local', // 'local' | 'qobuz' | 'deezer' | 'soulseek'
  // The phone's VPN as last asked: 'on' | 'off' | 'old' (phone can't say) | null
  vpn: null,
  vpnAt: 0,
  q: '',
  mediaFilter: 'all', // 'all' | 'track' | 'album' | 'artist'
  quality: 'cd',
  localRows: [],
  showN: {},         // rows shown per list before "Show more" (P5)
  onlineOffset: 0,
  onlineMore: false,
  onlineLoadingMore: false,
  rows: null,        // the phone's ranked rows for the last search (search.rows)
  rowsFor: null,     // that search's id
  rowsKey: '',
  onlineError: null,
  onlineStage: '',
  // Active streamed search call
  searchId: null,
  searchUnsub: null,
  // Soulseek state + streaming results
  slskState: null,
  slskSubId: null,
  slskSubUnsub: null,
  lastLive: false,
  // Pack 3: one-off text filter, multi-select, landing cards
  filterText: '',
  selecting: false,
  picked: new Map(),
  landing: null,
  landingAt: 0,
  landingLoading: false,
  sortFor: null,
};

// ── Refine preferences (kept per source, like the phone's SearchRefine) ──

const RF_KEY = 'maian.searchRefine.v1';
const RF_DEFAULT = {sort: 'relevance', hideOwned: false, lossless: false, freeSlot: false, format: '', minBr: 0, view: 'files'};
const RF = (() => {
  let saved = {};
  try { saved = JSON.parse(localStorage.getItem(RF_KEY) || '{}') || {}; } catch (_) {}
  const out = {};
  for (const src of ['qobuz', 'deezer', 'soulseek']) out[src] = {...RF_DEFAULT, ...(saved[src] || {})};
  return out;
})();
const rf = () => RF[SR.source] || RF_DEFAULT;
function saveRf() { try { localStorage.setItem(RF_KEY, JSON.stringify(RF)); } catch (_) {} }

const SORTS = {
  online: [['relevance', 'Best match'], ['title', 'Title A–Z'], ['artist', 'Artist A–Z'], ['newest', 'Newest'], ['oldest', 'Oldest']],
  soulseek: [['relevance', 'Best match'], ['quality', 'Quality'], ['size', 'Largest'], ['speed', 'Fastest peer'], ['queue', 'Shortest queue'], ['title', 'Title A–Z'], ['peer', 'User A–Z']],
};

const yearOf = m => { const y = /\d{4}/.exec(String(m.year || m.release_date || '')); return y ? +y[0] : 0; };

// The phone ranks and filters every result list with the rules the phone
// app uses (5.2 R3): the page sends what the user picked and draws the rows
// it gets back, in that order. Nothing is sorted or filtered here.
function refineWire(src = SR.source) {
  const r = RF[src] || RF_DEFAULT;
  const w = {sort: r.sort, text: SR.filterText.trim()};
  if (src === 'soulseek') {
    Object.assign(w, {lossless_only: !!r.lossless, free_slot_only: !!r.freeSlot, formats: r.format ? [r.format] : [], min_bitrate: r.minBr || 0});
  } else {
    w.hide_owned = !!r.hideOwned;
  }
  return w;
}

const rowsView = () => SR.source === 'soulseek'
  ? (RF.soulseek.view === 'folders' ? 'folders' : 'files')
  : (SR.mediaFilter || 'all');
const rowsKey = () => JSON.stringify([rowsView(), refineWire()]);

let rowsSeq = 0;
async function refreshRows() {
  const id = SR.rowsFor;
  if (!id || !rpcCan(app.S, 'search.rows')) { if (app.S) drawSearch(app.S); return; }
  const seq = ++rowsSeq;
  try {
    const res = await rpcCall('search.rows', {searchId: id, source: SR.source, view: rowsView(), refine: refineWire()}, {timeoutMs: 15000});
    if (seq !== rowsSeq || SR.rowsFor !== id) return;
    SR.rows = res;
    SR.rowsKey = rowsKey();
  } catch (e) {
    if (seq !== rowsSeq) return;
    if (e.code === 'not_found') { SR.rows = null; SR.rowsFor = null; }
    SR.onlineError = e.message || 'Could not load the results';
  }
  if (app.S) drawSearch(app.S);
}

// No silent caps (5.2 P5): a long list shows its first rows and says how
// many more there are, with a button for the next ones.
const SHOW_STEP = 200;
function capped(list, key, render) {
  const n = SR.showN[key] || SHOW_STEP;
  const out = list.slice(0, n).map(render);
  const left = list.length - n;
  if (left > 0) {
    out.push(el('div', {class: 'row', style: 'justify-content:center;padding:10px'},
      btn('Show ' + Math.min(SHOW_STEP, left) + ' more · ' + left.toLocaleString() + ' not shown yet',
        () => { SR.showN[key] = n + SHOW_STEP; drawSearch(app.S); }, 'ghost')));
  }
  return out;
}

const ONLINE_PAGE = 100;

// The next page of Qobuz/Deezer results for the current search.
async function loadMoreOnline() {
  const id = SR.rowsFor;
  if (!id || SR.onlineLoadingMore || !SR.onlineMore) return;
  SR.onlineLoadingMore = true;
  drawSearch(app.S);
  const types = SR.mediaFilter === 'all' ? ['track', 'album', 'artist'] : [SR.mediaFilter];
  try {
    const res = await rpcCall('search.online', {
      query: SR.q.trim(), source: SR.source, mediaTypes: types,
      limit: ONLINE_PAGE, offset: SR.onlineOffset, record: false, appendTo: id,
    }, {timeoutMs: 60000});
    if (SR.rowsFor !== id) return;
    SR.onlineOffset += ONLINE_PAGE;
    SR.onlineMore = (res && res.added) > 0;
  } catch (e) {
    notify(e.message || 'Could not load more', {kind: 'problem'});
  } finally {
    SR.onlineLoadingMore = false;
  }
  refreshRows();
}

const peerOf = row => ({username: row.username, hasFreeUploadSlot: !!row.free_slot, queueLength: row.queue_length || 0, uploadSpeed: row.upload_speed || 0});

function refineActive() {
  const r = rf();
  if (SR.filterText.trim() || r.sort !== 'relevance') return true;
  if (SR.source === 'soulseek') return r.lossless || r.freeSlot || !!r.format || r.minBr > 0;
  return r.hideOwned;
}

function uid(prefix) {
  return prefix + '_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 7);
}

// ── 30-second previews (played on this Mac; the phone queue is untouched) ──

// A 0-sample WAV: played inside the click so WebKit lets the real preview
// start after the phone answers.
const SILENT = 'data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=';
const PV = {audio: null, key: null, state: 'idle', blobUrl: null, listeners: new Set()};

function pvChanged() {
  if (document.body.dataset.page === 'search' && app.S) drawSearch(app.S);
  for (const l of PV.listeners) l();
}
const pvKey = it => (it.source || SR.source) + ':' + it.id;

function stopPreview(redraw = true) {
  const a = PV.audio;
  if (a) {
    a.onended = a.onerror = a.ontimeupdate = null;
    a.pause();
    a.removeAttribute('src');
    a.load();
  }
  if (PV.blobUrl) { URL.revokeObjectURL(PV.blobUrl); PV.blobUrl = null; }
  const had = PV.key != null;
  PV.key = null;
  PV.state = 'idle';
  if (redraw && had) pvChanged();
}

async function togglePreview(it) {
  const key = pvKey(it);
  if (PV.key === key) { stopPreview(); return; }
  stopPreview(false);
  const a = PV.audio || (PV.audio = new Audio());
  a.src = SILENT;
  a.play().catch(() => {});
  PV.key = key;
  PV.state = 'loading';
  pvChanged();
  try {
    // The phone fetches the preview behind its VPN and sends the bytes: this
    // Mac never contacts Qobuz or Deezer.
    const res = await rpcCall('search.preview_audio', {source: it.source || SR.source, id: String(it.id)}, {timeoutMs: 30000});
    if (PV.key !== key) return;
    const raw = atob(res.data || '');
    const buf = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) buf[i] = raw.charCodeAt(i);
    PV.blobUrl = URL.createObjectURL(new Blob([buf], {type: res.type || 'audio/mpeg'}));
    const cap = (res && res.maxSeconds) || 30;
    a.onended = () => { if (PV.key === key) stopPreview(); };
    a.onerror = () => { if (PV.key === key) { notify('The preview could not play', {kind: 'problem'}); stopPreview(); } };
    a.ontimeupdate = () => { if (PV.key === key && a.currentTime >= cap) stopPreview(); };
    a.src = PV.blobUrl;
    await a.play();
    if (PV.key !== key) return;
    PV.state = 'playing';
    pvChanged();
  } catch (e) {
    if (PV.key !== key) return;
    notify(e.message || 'No preview for this track', {kind: 'problem'});
    stopPreview();
  }
}

function previewBtn(it) {
  if (!rpcCan(app.S, 'search.preview_audio') || !it.id) return null;
  const key = pvKey(it);
  const on = PV.key === key;
  const label = on ? (PV.state === 'loading' ? 'Loading…' : 'Stop') : 'Preview';
  const b = btn(label, () => togglePreview(it), on ? 'ghost acc' : 'ghost', on && PV.state === 'playing' ? 'x' : 'play');
  b.title = on ? 'Stop the preview' : 'Play 30 seconds on this computer';
  return b;
}

/// A new release's cover, fetched by the phone. An older phone can't, and a
/// failed fetch keeps the disc placeholder rather than a broken image.
// Swaps an item's grey icon for the artist's picture.
function withArtist(row, name) {
  const t = row.querySelector(':scope > .thumb');
  if (t && name) t.replaceWith(artistArt(name));
  return row;
}

function relCover(r) {
  const ph = el('span', {class: 'ph'}, icon('disc'));
  if (!r.cover || !rpcCan(app.S, 'search.image')) return ph;
  const im = el('img', {src: extCover(r.cover), alt: '', loading: 'lazy'});
  im.addEventListener('error', () => im.replaceWith(ph));
  return im;
}

// ── Page lifecycle ──

// ── Source picker (the glass) and the phone's VPN ──

/// Asks the phone whether its VPN is up (at most every 8 s unless [force]).
async function checkVpn(force) {
  if (!rpcCan(app.S, 'search.vpn')) { SR.vpn = rpcCan(app.S, 'search.online') || app.S && app.S.live && app.S.live.up ? 'old' : null; return SR.vpn; }
  if (!force && Date.now() - SR.vpnAt < 8000) return SR.vpn;
  SR.vpnAt = Date.now();
  try {
    const r = await rpcCall('search.vpn', {}, {timeoutMs: 6000});
    SR.vpn = r && r.vpnUp ? 'on' : 'off';
  } catch (_) {
    SR.vpn = 'off';
  }
  return SR.vpn;
}

const vpnBlocks = src => (src === 'qobuz' || src === 'deezer') && SR.vpn !== 'on';

function vpnLine(src) {
  const live = app.S && app.S.live && app.S.live.up;
  if (src === 'local') return [SOURCES.local.sub, ''];
  if (!live) return ['The phone is not connected', 'bad'];
  if (src === 'soulseek') return ['On the phone, only through its VPN', SR.vpn === 'on' ? 'ok' : ''];
  if (SR.vpn === 'old') return ['Update the phone to search ' + SOURCES[src].name + ' from this computer', 'bad'];
  if (SR.vpn === 'off') return ['Phone VPN is off: turn it on to search', 'bad'];
  if (SR.vpn === 'on') return ['On the phone · VPN on', 'ok'];
  return ['On the phone · checking its VPN…', ''];
}

function paintSrc() {
  const src = SR.source, b = $('searchSrc');
  $('searchBox').dataset.src = src;
  const ico = icon('chev'); ico.classList.add('caret');
  b.replaceChildren(...[icon('search'), external(src) ? el('span', {}, SOURCES[src].name) : null, ico].filter(Boolean));
  b.setAttribute('aria-label', 'Searching ' + SOURCES[src].name + '. Change where to search');
  b.title = 'Searching ' + SOURCES[src].name + ': click to change';
}

function openSrcMenu(anchor) {
  closeMenu();
  const pop = el('div', {class: 'menu-pop src-pop', role: 'menu'});
  const draw = () => {
    const rows = [];
    for (const [k, v] of Object.entries(SOURCES)) {
      if (k === 'qobuz') rows.push(el('div', {class: 'sep'}), el('div', {class: 'note'}, 'Online: only when you pick it, through the phone'));
      const [line, tone] = vpnLine(k);
      rows.push(el('button', {class: 'mi' + (k === SR.source ? ' on' : ''), role: 'menuitemradio', 'aria-checked': String(k === SR.source),
        onclick: () => { closeMenu(true); setSource(k); }},
        v.color ? el('i', {class: 'src-dot', style: '--c:' + v.color}) : el('span', {class: 'src-glass'}, icon('search')),
        el('span', {class: 'grow'}, el('b', {}, v.name), el('small', {class: tone}, line))));
    }
    pop.replaceChildren(...rows);
  };
  draw();
  showPop(pop, anchor);
  // Open under the glass, not right-aligned to it.
  const r = anchor.getBoundingClientRect();
  pop.style.left = Math.max(8, Math.min(r.left, innerWidth - pop.offsetWidth - 8)) + 'px';
  pop.style.transformOrigin = 'top left';
  const first = pop.querySelector('.mi.on') || pop.querySelector('.mi'); if (first) first.focus();
  checkVpn(true).then(() => { if (getMenuOpen() && getMenuOpen().pop === pop) { draw(); const on = pop.querySelector('.mi.on'); if (on) on.focus(); } });
}

function setSource(src) {
  if (src === SR.source) return;
  stopActiveSearch();
  stopPreview(false);
  SR.source = src;
  SR.rows = null;
  SR.rowsFor = null;
  SR.onlineError = null;
  SR.onlineStage = '';
  SR.selecting = false;
  SR.picked.clear();
  if (src === 'local') runLocalSearch(SR.q);
  else checkVpn(true).then(() => app.S && document.body.dataset.page === 'search' && drawSearch(app.S));
  if (app.S) renderSearch(app.S);
  $('searchQ').focus();
}

export function renderSearch(s) {
  const canOnline = rpcCan(s, 'search.online');
  if (canOnline && !SR.lastLive) {
    SR.slskState = null;
  }
  SR.lastLive = canOnline;

  paintSrc();
  if (external(SR.source) && Date.now() - SR.vpnAt > 8000) checkVpn(false).then(() => document.body.dataset.page === 'search' && drawSearch(app.S));

  if (SR.source === 'soulseek' && rpcCan(s, 'downloads.subscribe') && !SR.slskSubId) {
    startSoulseekSub();
  } else if (SR.source !== 'soulseek' && SR.slskSubId) {
    stopSoulseekSub();
  }
  if (SR.source !== 'soulseek' && !SR.q.trim()) wantLanding();

  drawSearch(s);
}

export function searchOnline(query, source = 'qobuz', mediaFilter) {
  stopActiveSearch();
  SR.source = source;
  SR.q = query || '';
  SR.onlineError = null;
  if (mediaFilter) {
    SR.mediaFilter = mediaFilter;
    if ($('searchMediaType')) $('searchMediaType').value = mediaFilter;
  }
  if ($('searchQ')) $('searchQ').value = SR.q;
  if (document.body.dataset.page !== 'search') go('search');
  else if (app.S) renderSearch(app.S);
  if (SR.q.trim()) submitSearch();
}

export function leaveSearch() {
  stopActiveSearch();
  stopSoulseekSub();
  stopPreview(false);
  // External search is picked each time: leaving Search goes back to Library.
  if (external(SR.source)) {
    SR.source = 'local';
    SR.rows = null;
    SR.rowsFor = null;
    SR.onlineError = null;
    SR.selecting = false;
    SR.picked.clear();
    if (SR.q.trim()) runLocalSearch(SR.q);
  }
}

async function startSoulseekSub() {
  if (SR.slskSubId || !app.events) return;
  try {
    const res = await rpcCall('downloads.subscribe', {}, {timeoutMs: 8000});
    if (!res || !res.sub) return;
    if (res.state && res.state.soulseek) SR.slskState = res.state.soulseek;
    if (res.state && res.state.defaultQuality) SR.quality = res.state.defaultQuality;
    if (document.body.dataset.page !== 'search' || SR.source !== 'soulseek') {
      rpcCancel(res.sub).catch(() => {});
      return;
    }
    SR.slskSubId = res.sub;
    SR.slskSubUnsub = app.events.onRpcEvent(SR.slskSubId, data => {
      if (data && data.soulseek) {
        SR.slskState = data.soulseek;
        if (document.body.dataset.page === 'search' && SR.source === 'soulseek') {
          drawSearch(app.S);
        }
      }
    });
    drawSearch(app.S);
  } catch (_) {}
}

function stopSoulseekSub() {
  const id = SR.slskSubId;
  SR.slskSubId = null;
  if (SR.slskSubUnsub) { SR.slskSubUnsub(); SR.slskSubUnsub = null; }
  if (id) rpcCancel(id).catch(() => {});
}

function stopActiveSearch() {
  const id = SR.searchId;
  SR.searchId = null;
  if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
  if (id) rpcCancel(id).catch(() => {});
}

function resetResultView() {
  SR.showN = {};
  SR.filterText = '';
  if ($('searchFilter')) $('searchFilter').value = '';
  SR.picked.clear();
  SR.selecting = false;
  stopPreview(false);
}

// ── Landing (New releases, Most played, Top artists / genres, Recent) ──

async function loadLanding(refresh) {
  if (!rpcCan(app.S, 'search.landing') || SR.landingLoading) return;
  SR.landingLoading = true;
  SR.landingAt = Date.now();
  try {
    SR.landing = await rpcCall('search.landing', {refresh: !!refresh}, {timeoutMs: 25000});
  } catch (e) {
    if (refresh) notify(e.message || 'Could not load the landing cards', {kind: 'problem'});
  } finally {
    SR.landingLoading = false;
    if (document.body.dataset.page === 'search' && app.S) drawSearch(app.S);
  }
}

function wantLanding() {
  if (Date.now() - SR.landingAt > 60000) loadLanding(false);
}

async function checkNewReleases() {
  try {
    await rpcCall('search.refresh_releases', {}, {timeoutMs: 10000});
    if (SR.landing) SR.landing.refreshingReleases = true;
    drawSearch(app.S);
    setTimeout(() => loadLanding(true), 8000);
  } catch (e) {
    notify(e.message || 'Could not start the new-release check', {kind: 'problem'});
  }
}

function runQuery(q) {
  SR.q = q;
  $('searchQ').value = q;
  submitSearch();
}

function landingCards() {
  const L = SR.landing;
  if (!L) {
    return SR.landingLoading && rpcCan(app.S, 'search.landing')
      ? [el('div', {class: 'card', style: 'margin-top:14px'}, empty('spark', 'Loading your Search cards…', ''))]
      : [];
  }
  const cards = [];
  const onlineSrc = SR.source === 'deezer' ? 'deezer' : 'qobuz';

  // Recent searches are in the search field's drop-down, not a card.

  const secs = L.sections || {};
  if (secs.newReleases !== false && ((L.newReleases || []).length || L.refreshingReleases)) {
    const canCheck = rpcCan(app.S, 'search.refresh_releases');
    cards.push(el('div', {class: 'card'},
      el('div', {class: 'head'},
        el('h2', {}, 'New from your artists'),
        el('div', {class: 'right'},
          L.refreshingReleases ? badge('Checking…', 'warn') : null,
          canCheck ? btn('Check now', checkNewReleases, 'ghost', 'refresh') : null),
      ),
      (L.newReleases || []).length
        ? el('div', {class: 'rel-grid'}, L.newReleases.map(r => el('button', {
            class: 'rel', type: 'button',
            title: 'Search ' + onlineSrc + ' for ' + [r.artist, r.title].filter(Boolean).join(' – '),
            onclick: () => searchOnline([r.artist, r.title].filter(Boolean).join(' '), onlineSrc, r.type === 'single' ? 'track' : 'album'),
          },
            relCover(r),
            el('b', {}, r.title || 'Untitled'),
            el('small', {}, r.artist || ''),
            el('small', {class: 'faint'}, [r.dateLabel || r.date, r.type].filter(Boolean).join(' · ')),
          )))
        : empty('spark', 'Looking for new releases…', 'The phone checks Deezer and MusicBrainz for your library artists.'),
    ));
  }

  const lists = [];
  if ((L.mostPlayed || []).length) {
    const paths = L.mostPlayed.map(t => t.path);
    lists.push(el('div', {class: 'card'},
      el('div', {class: 'head'}, el('h2', {}, 'Most listened tracks'),
        el('div', {class: 'right'}, btn('Play all', () => app.playPaths(paths, 0, 'most listened'), 'ghost', 'play'))),
      el('div', {class: 'list'}, L.mostPlayed.map((t, i) =>
        item('', 'note', (i + 1) + '. ' + (t.title || 'Untitled'), [t.artist || 'Unknown artist', t.count + ' play' + (t.count === 1 ? '' : 's')].join(' · '),
          btn('Play', () => app.playPaths(paths, i, '“' + (t.title || 'Track') + '”'), 'ghost', 'play')))),
    ));
  }
  if ((L.topArtists || []).length) {
    lists.push(el('div', {class: 'card'},
      el('div', {class: 'head'}, el('h2', {}, 'Most listened artists')),
      el('div', {class: 'list'}, L.topArtists.map((a, i) =>
        withArtist(item('', 'user', (i + 1) + '. ' + (a.name || 'Unknown'), a.plays + ' plays · ' + a.tracks + ' tracks',
          a.name ? btn('Library', () => app.setFilter('artist', a.name), 'ghost', 'arrow') : null), a.name))),
    ));
  }
  if ((L.topGenres || []).length) {
    lists.push(el('div', {class: 'card'},
      el('div', {class: 'head'}, el('h2', {}, 'Most listened genres')),
      el('div', {class: 'list'}, L.topGenres.map((g, i) =>
        item('', 'spark', (i + 1) + '. ' + (g.name || 'Unknown'), g.plays + ' plays · ' + g.albums + ' albums',
          g.name ? btn('Library', () => app.setFilter('genre', g.name), 'ghost', 'arrow') : null))),
    ));
  }
  if (lists.length) cards.push(el('div', {class: 'grid g2'}, lists));

  if (L.counts) {
    const c = L.counts;
    const tile = (l, v) => el('div', {class: 'tile'}, el('div', {class: 'l'}, l), el('div', {class: 'v num'}, (v || 0).toLocaleString()));
    cards.push(el('div', {class: 'grid g4'}, tile('Tracks', c.tracks), tile('Albums', c.albums), tile('Artists', c.artists), tile('Playlists', c.playlists)));
  }

  if (!cards.length) return [];
  return [el('div', {class: 'grid', style: 'margin-top:14px'},
    el('div', {class: 'row between'},
      el('span', {class: 'small mute'}, 'From the phone’s Search page'),
      btn(SR.landingLoading ? 'Refreshing…' : 'Refresh', () => loadLanding(true), 'ghost small', 'refresh')),
    cards)];
}

// ── Searches ──

async function runLocalSearch(q) {
  const trimmed = q.trim();
  if (!trimmed) {
    SR.localRows = [];
    wantLanding();
    drawSearch(app.S);
    return;
  }
  const r = await get('/api/library/search?q=' + encodeURIComponent(trimmed)).catch(() => null);
  if (SR.q.trim() !== trimmed) return;
  SR.localRows = (r && r.tracks) || [];
  drawSearch(app.S);
}

async function runOnlineSearch() {
  const q = SR.q.trim();
  if (!q) return;
  // The phone refuses too; asking first gives a clear answer at once.
  if ((await checkVpn(true)) !== 'on') {
    SR.onlineError = vpnLine(SR.source)[0];
    drawSearch(app.S);
    return;
  }
  stopActiveSearch();
  resetResultView();
  const id = uid('srch');
  SR.searchId = id;
  SR.rows = null;
  SR.rowsFor = null;
  SR.onlineError = null;
  SR.onlineStage = 'Searching ' + SR.source + '…';

  if (app.events) {
    SR.searchUnsub = app.events.onRpcEvent(id, ev => {
      if (SR.searchId !== id || !ev) return;
      if (ev.kind === 'progress') {
        SR.onlineStage = [ev.stage, ev.detail].filter(Boolean).join(' · ');
        drawSearch(app.S);
      }
    });
  }
  drawSearch(app.S);

  const types = SR.mediaFilter === 'all' ? ['track', 'album', 'artist'] : [SR.mediaFilter];
  try {
    const res = await rpcCall('search.online', {
      query: q,
      source: SR.source,
      mediaTypes: types,
      limit: ONLINE_PAGE,
    }, {timeoutMs: 60000, id});
    if (SR.searchId === id) {
      SR.rowsFor = (res && res.searchId) || id;
      SR.onlineOffset = ONLINE_PAGE;
      SR.onlineMore = ((res && res.items) || []).length > 0;
      SR.onlineError = (res && res.error) || null;
      SR.onlineStage = '';
      if (SR.landing) SR.landingAt = 0; // recent searches changed
    }
  } catch (e) {
    if (e.code === 'cancelled') {
      SR.onlineStage = '';
      notify('Search stopped');
    } else {
      SR.onlineError = e.message || 'Online search failed';
      SR.onlineStage = '';
    }
  } finally {
    if (SR.searchId === id) {
      SR.searchId = null;
      if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
      drawSearch(app.S);
    }
  }
  if (SR.rowsFor === id) refreshRows();
}

async function runSoulseekSearch() {
  const q = SR.q.trim();
  if (!q) return;

  // Parity rule: going online requires confirmation when offline.
  if (!SR.slskState || !SR.slskState.connected) {
    const ok = await confirmAction('soulseek.connect', {
      fallback: {
        title: 'Go online on Soulseek?',
        message: 'Connects your phone to the Soulseek network. The phone enforces the VPN check and keeps its foreground notification visible.',
        confirm: 'Go online',
        cancel: 'Cancel',
      },
    });
    if (!ok) return;
  }

  stopActiveSearch();
  resetResultView();
  const id = uid('slsk');
  SR.searchId = id;
  SR.rows = null;
  SR.rowsFor = id;
  SR.onlineError = null;
  SR.onlineStage = 'Listening for Soulseek peers…';

  const startKey = SR.rowsKey = rowsKey();
  if (app.events) {
    SR.searchUnsub = app.events.onRpcEvent(id, ev => {
      if (SR.searchId !== id || !ev) return;
      if (ev.kind === 'rows') {
        // Rows ranked with the choices the search started with; after a
        // change ask the phone for rows with the new ones.
        if (ev.view === rowsView() && SR.rowsKey === startKey) { SR.rows = ev; drawSearch(app.S); }
        else refreshRows();
      } else if (ev.kind === 'error') {
        SR.onlineError = ev.message || 'Soulseek search error';
        drawSearch(app.S);
      }
    });
  }
  drawSearch(app.S);

  try {
    const res = await rpcCall('soulseek.search', {query: q, rows: true, view: rowsView(), refine: refineWire('soulseek')}, {timeoutMs: 55000, id});
    if (res && res.soulseek) SR.slskState = res.soulseek;
    if (SR.searchId === id) SR.onlineStage = '';
  } catch (e) {
    if (e.code === 'cancelled') {
      SR.onlineStage = '';
      notify('Soulseek search stopped');
    } else {
      SR.onlineError = e.message || 'Soulseek search blocked or failed';
      SR.onlineStage = '';
      notify(SR.onlineError, {kind: 'problem'});
    }
  } finally {
    if (SR.searchId === id) {
      SR.searchId = null;
      if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
      drawSearch(app.S);
    }
  }
}

async function enqueueOnline(items, label) {
  try {
    const res = await rpcCall('downloads.enqueue', {items, qualityTier: SR.quality}, {timeoutMs: 12000});
    notify('Queued ' + (label || nTracks(res.queued || items.length)) + ' on the phone (' + SR.quality.toUpperCase() + ')');
    return true;
  } catch (e) {
    notify(e.message || 'Could not queue download', {kind: 'problem'});
    return false;
  }
}

function ownedBadge(it) {
  return it.owned_badge ? badge(it.owned_badge, it.is_in_library ? 'ok' : '') : null;
}

async function openAlbumSheet(album) {
  const title = album.ui_title || album.title || album.name || 'Album';
  const sheet = openSheet({
    title,
    subtitle: [album.ui_subtitle || album.artist, (album.source || SR.source).toUpperCase()].filter(Boolean).join(' · '),
    width: 'min(560px, 95vw)',
    body: el('div', {class: 'empty'}, icon('disc'), el('b', {}, 'Loading album tracks…')),
    actions: [
      btn('Close', () => sheet.close(), 'ghost'),
      btn('Download full album', () => enqueueOnline([album], '“' + title + '”'), 'primary', 'down'),
    ],
    onClose: () => { PV.listeners.delete(draw); stopPreview(); },
  });
  let tracks = [];
  const draw = () => tracks.length && sheet.setBody(el('div', {class: 'list'}, tracks.map(t =>
    item(t.is_in_library ? 'ok' : '', 'note', t.ui_title || t.title || t.name || 'Track',
      [t.ui_subtitle || t.artist, t.duration ? mmss(t.duration) : null].filter(Boolean).join(' · '),
      ownedBadge(t),
      previewBtn(t),
      btn('Download', () => enqueueOnline([t], '“' + (t.ui_title || t.name || 'track') + '”'), 'ghost', 'down')),
  )));
  try {
    const res = await rpcCall('search.album_tracks', {source: album.source || SR.source, albumId: String(album.id)}, {timeoutMs: 20000});
    tracks = (res && res.items) || [];
    if (!tracks.length) {
      sheet.setBody(empty('disc', 'No tracks returned', 'Try downloading the full album directly.'));
      return;
    }
    draw();
    PV.listeners.add(draw);
  } catch (e) {
    sheet.setBody(notice('bad', 'alert', e.message || 'Could not load album tracks'));
  }
}

async function openArtistAlbumsSheet(artist) {
  const name = artist.ui_title || artist.name || 'Artist';
  const sheet = openSheet({
    title: name,
    subtitle: 'Albums on ' + (artist.source || SR.source).toUpperCase(),
    width: 'min(560px, 95vw)',
    body: el('div', {class: 'empty'}, icon('user'), el('b', {}, 'Loading artist discography…')),
    actions: [btn('Close', () => sheet.close(), 'ghost')],
  });
  try {
    const res = await rpcCall('search.artist_albums', {source: artist.source || SR.source, artistId: String(artist.id)}, {timeoutMs: 20000});
    const albums = ((res && res.items) || []).filter(x => x.media_type === 'album');
    if (!albums.length) {
      sheet.setBody(empty('disc', 'No albums found', ''));
      return;
    }
    sheet.setBody(el('div', {class: 'list'}, albums.map(a =>
      item(a.is_in_library ? 'ok' : '', 'disc', a.ui_title || a.name || 'Album', a.ui_subtitle || a.artist || '',
        ownedBadge(a),
        btn('Tracks', () => { sheet.close(); openAlbumSheet(a); }, 'ghost'),
        btn('Download', () => enqueueOnline([a], '“' + (a.ui_title || a.name || 'album') + '”'), 'primary', 'down')),
    )));
  } catch (e) {
    sheet.setBody(notice('bad', 'alert', e.message || 'Could not load artist albums'));
  }
}

// ── Soulseek controls ──

async function soulseekToggle(goOnline) {
  if (goOnline) {
    const ok = await confirmAction('soulseek.connect', {
      fallback: {
        title: 'Go online on Soulseek?',
        message: 'Connects your phone to the Soulseek network. The phone enforces the VPN check and keeps its foreground notification visible.',
        confirm: 'Go online',
        cancel: 'Cancel',
      },
    });
    if (!ok) return;
    try {
      SR.slskState = await rpcCall('soulseek.connect', {}, {timeoutMs: 25000});
      notify('Soulseek is online through your phone VPN');
    } catch (e) {
      notify(e.message || 'Soulseek refused connection', {kind: 'problem'});
    }
  } else {
    try {
      SR.slskState = await rpcCall('soulseek.disconnect', {}, {timeoutMs: 12000});
      notify('Soulseek disconnected');
    } catch (e) {
      notify(e.message || 'Could not disconnect Soulseek', {kind: 'problem'});
    }
  }
  drawSearch(app.S);
}

async function setStayOnline(on) {
  try {
    SR.slskState = await rpcCall('soulseek.stay_online', {on}, {timeoutMs: 10000});
    notify(on ? 'Soulseek stays online when you leave Mai-An on the phone' : 'Soulseek disconnects again when you leave Mai-An');
  } catch (e) {
    notify(e.message || 'Could not change Stay online', {kind: 'problem'});
  }
  drawSearch(app.S);
}

async function rescanShare() {
  try {
    const res = await rpcCall('soulseek.share_rescan', {}, {timeoutMs: 120000});
    if (res && res.soulseek) SR.slskState = res.soulseek;
    const n = (res && res.files) || 0;
    notify(n ? 'Sharing ' + n.toLocaleString() + ' file' + (n === 1 ? '' : 's') : 'Nothing to share yet: add music to the share folder on the phone');
  } catch (e) {
    notify(e.message || 'Could not rescan the share folder', {kind: 'problem'});
  }
  drawSearch(app.S);
}

async function soulseekDownloadFiles(username, files, label) {
  try {
    const res = await rpcCall('soulseek.download', {username, files}, {timeoutMs: 25000});
    if (res && res.soulseek) SR.slskState = res.soulseek;
    notify('Queued ' + (label || nTracks(res.queued || files.length)) + ' from ' + username);
    drawSearch(app.S);
  } catch (e) {
    notify(e.message || 'Soulseek download refused', {kind: 'problem'});
  }
}

function fileSpecs(file) {
  return [
    file.extension ? String(file.extension).toUpperCase() : null,
    file.bitDepth && file.sampleRate ? file.bitDepth + 'bit/' + Math.round(file.sampleRate / 1000) + 'kHz' : (file.bitRate ? file.bitRate + ' kbps' : null),
    file.lengthSeconds ? mmss(file.lengthSeconds) : null,
    size(file.size),
  ].filter(Boolean);
}

function peerSpecs(peer) {
  return [peer.username, peer.hasFreeUploadSlot ? 'free slot' : 'queue ' + (peer.queueLength || 0)];
}

const folderName = f => String(f || '').split(/[\\/]/).filter(Boolean).pop() || f || 'Folder';

function fileRows(peer, files) {
  return files.map(f => item(f.isLossless ? 'ok' : '', 'note', f.basename || f.filename,
    [...fileSpecs(f), ...peerSpecs(peer)].join(' · '),
    btn('Download', () => soulseekDownloadFiles(peer.username, [f], '“' + (f.basename || 'file') + '”'), 'ghost', 'down')));
}

function openFolderSheet(group) {
  const sheet = openSheet({
    title: group.name,
    subtitle: [group.files.length + ' file' + (group.files.length === 1 ? '' : 's'), size(group.size), ...peerSpecs(group.peer)].join(' · '),
    width: 'min(600px, 95vw)',
    body: el('div', {class: 'list'}, fileRows(group.peer, group.files)),
    actions: [
      btn('Close', () => sheet.close(), 'ghost'),
      btn('Download ' + group.files.length, () => { soulseekDownloadFiles(group.peer.username, group.files, group.files.length + ' files'); sheet.close(); }, 'primary', 'down'),
    ],
  });
}

async function openWishlist() {
  const input = el('input', {type: 'search', placeholder: 'An artist, album or track to watch for', 'aria-label': 'Wishlist search', style: 'flex:1'});
  const sheet = openSheet({
    title: 'Soulseek wishlist',
    subtitle: 'Saved searches the phone repeats while Soulseek is online. Matches show here and on the phone.',
    width: 'min(600px, 95vw)',
    body: el('div', {class: 'empty'}, icon('list'), el('b', {}, 'Loading the wishlist…')),
    actions: [btn('Close', () => sheet.close(), 'ghost')],
  });
  let W = null;
  const draw = () => {
    const terms = (W && W.terms) || [];
    sheet.setBody(el('div', {},
      el('div', {class: 'row', style: 'gap:8px;margin-bottom:12px'}, input, btn('Add', add, 'primary', 'plus')),
      terms.length
        ? el('div', {class: 'list'}, terms.map(t => item(t.newHits ? 'ok' : '', 'search', t.term,
            t.hits ? t.hits + ' match' + (t.hits === 1 ? '' : 'es') + (t.newHits ? ' · ' + t.newHits + ' new' : '') : 'No matches yet',
            t.hits ? btn('Matches', () => openHits(t.term), 'ghost', 'arrow') : null,
            btn('Remove', () => remove(t.term), 'ghost danger', 'x'))))
        : empty('search', 'Nothing on your wishlist', 'Add a search and the phone keeps looking for it while online.'),
      W ? el('div', {class: 'tiny mute', style: 'margin-top:10px'}, terms.length + ' of ' + W.max + ' searches') : null,
    ));
  };
  async function load() {
    try { W = await rpcCall('soulseek.wishlist', {}, {timeoutMs: 10000}); draw(); }
    catch (e) { sheet.setBody(notice('bad', 'alert', e.message || 'Could not load the wishlist')); }
  }
  async function add() {
    const term = input.value.trim();
    if (!term) return;
    try {
      W = await rpcCall('soulseek.wishlist_add', {term}, {timeoutMs: 10000});
      input.value = '';
      draw();
      notify('Added “' + term + '” to your wishlist');
    } catch (e) { notify(e.message || 'Could not add it', {kind: 'problem'}); }
  }
  async function remove(term) {
    try { W = await rpcCall('soulseek.wishlist_remove', {term}, {timeoutMs: 10000}); draw(); }
    catch (e) { notify(e.message || 'Could not remove it', {kind: 'problem'}); }
  }
  async function openHits(term) {
    sheet.setTitle('Matches for “' + term + '”');
    sheet.setActions([btn('Back', () => { sheet.setTitle('Soulseek wishlist'); sheet.setActions([btn('Close', () => sheet.close(), 'ghost')]); load(); }, 'ghost', 'undo')]);
    sheet.setBody(el('div', {class: 'empty'}, icon('search'), el('b', {}, 'Loading matches…')));
    try {
      const res = await rpcCall('soulseek.wishlist_hits', {term}, {timeoutMs: 10000});
      const rows = [];
      for (const r of (res && res.responses) || []) rows.push(...fileRows(r, r.files || []));
      sheet.setBody(rows.length ? el('div', {class: 'list'}, rows) : empty('search', 'No matches right now', ''));
    } catch (e) {
      sheet.setBody(notice('bad', 'alert', e.message || 'Could not load matches'));
    }
  }
  input.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); add(); } });
  load();
}

async function addCurrentToWishlist() {
  const term = SR.q.trim();
  if (!term) return;
  try {
    await rpcCall('soulseek.wishlist_add', {term}, {timeoutMs: 10000});
    notify('Added “' + term + '” to your wishlist');
  } catch (e) {
    notify(e.message || 'Could not add it', {kind: 'problem'});
  }
}

// ── Refine bar (static controls, so typing in the filter never loses focus) ──

function syncRefineBar() {
  const src = SR.source;
  const online = src === 'qobuz' || src === 'deezer';
  const slsk = src === 'soulseek';
  const show = (online || slsk) && !!(SR.rows || SR.searchId);
  $('searchRefine').hidden = !show;
  if (!show) return;
  const r = rf();
  if (SR.sortFor !== src) {
    SR.sortFor = src;
    $('searchSort').replaceChildren(...SORTS[slsk ? 'soulseek' : 'online'].map(([v, l]) => el('option', {value: v}, l)));
  }
  $('searchSort').value = r.sort;
  $('searchOwnedWrap').hidden = !online;
  $('searchHideOwned').checked = !!r.hideOwned;
  for (const id of ['slskView', 'slskFormat', 'slskMinBr', 'slskLosslessWrap', 'slskFreeWrap']) $(id).hidden = !slsk;
  if (slsk) {
    for (const b of $('slskView').children) b.classList.toggle('on', b.dataset.v === r.view);
    $('slskFormat').value = r.format || '';
    $('slskMinBr').value = String(r.minBr || 0);
    $('slskLossless').checked = !!r.lossless;
    $('slskFree').checked = !!r.freeSlot;
  }
  $('searchSelect').hidden = !online;
  $('searchSelect').textContent = SR.selecting ? 'Done selecting' : 'Select';
  $('searchRefineClear').hidden = !refineActive();
}

function clearRefine() {
  const r = rf();
  SR.filterText = '';
  $('searchFilter').value = '';
  Object.assign(r, {sort: 'relevance', hideOwned: false, lossless: false, freeSlot: false, format: '', minBr: 0});
  saveRf();
  refreshRows();
}

// ── Drawing ──

function drawSearch(s) {
  const src = SR.source;
  const searching = !!SR.searchId;

  // Update controls bar visibility
  $('searchMediaType').hidden = !(src === 'qobuz' || src === 'deezer');
  $('searchQuality').hidden = !(src === 'qobuz' || src === 'deezer');
  $('searchGo').hidden = src === 'local' || searching;
  $('searchGo').disabled = vpnBlocks(src) && SR.vpn !== null;
  $('searchStop').hidden = !searching;
  $('searchQ').placeholder = src === 'local'
    ? 'Search your library…'
    : 'Search ' + SOURCES[src].name + ' through the phone…';
  syncRefineBar();

  // Local mirror search
  if (src === 'local') {
    if (!s || !s.library || !s.library.known) {
      fill('searchBody', el('div', {class: 'card'}, empty('search', 'Library mirror is empty', 'Connect the phone once so this computer copies its catalogue.')), landingCards());
      return;
    }
    if (!SR.q.trim()) {
      fill('searchBody', el('div', {class: 'card'}, empty('search', 'Search your library', 'Instant search over ' + s.library.tracks.toLocaleString() + ' tracks.')), landingCards());
      return;
    }
    if (!SR.localRows.length) {
      fill('searchBody', el('div', {class: 'card'}, empty('search', 'Nothing in your library matches', 'To look online, pick Qobuz, Deezer or Soulseek on the glass at the left of the search box.')));
      return;
    }
    const paths = SR.localRows.map(t => t.p);
    fill('searchBody', el('div', {class: 'card'},
      el('div', {class: 'head'},
        el('h2', {}, nTracks(SR.localRows.length) + ' in library'),
        el('div', {class: 'right'},
          btn('Show in Library', () => app.libSearch(SR.q.trim()), 'ghost', 'list'),
          btn('Play all', () => app.playPaths(paths, 0, 'search results'), 'primary', 'play'),
        ),
      ),
      el('div', {class: 'list'}, capped(SR.localRows, 'local', (t, i) =>
        item('', 'note', t.t || t.p.split('/').pop(),
          [t.a, t.al, t.f ? t.f.toUpperCase() : null, t.d ? mmss(t.d) : null].filter(Boolean).join(' · '),
          btn('Play', () => app.playPaths(paths, i, '“' + (t.t || 'Track') + '”'), 'ghost', 'play'),
          more(b => [
            ...app.queueItems([t.p], '“' + (t.t || 'It') + '”'),
            {label: 'Add to playlist…', icon: 'addpl', run: () => app.addToPlaylist(b, [t.p], '“' + (t.t || 'It') + '”')},
            {label: 'Edit tags…', icon: 'file', disabled: !rpcCan(app.S, 'meta.apply'), run: () => app.openTrackTagEditor([t.p])},
          ], 'More for ' + (t.t || 'track'))),
      )),
    ));
    return;
  }

  // Phone-backed online search (Qobuz / Deezer)
  if (src === 'qobuz' || src === 'deezer') {
    drawOnline(s, src, searching);
    return;
  }
  drawSoulseek(s, searching);
}

function drawOnline(s, src, searching) {
  if (!rpcCan(s, 'search.online')) {
    fill('searchBody', el('div', {class: 'card'}, phoneAway(s, 'Phone is offline', 'Connect the phone (or turn on Stay reachable) to search ' + src + ' and queue downloads.', 'search')));
    return;
  }
  const kids = [];
  if (vpnBlocks(src) && SR.vpn && !SR.onlineError) kids.push(notice('bad', 'lock', vpnLine(src)[0]));
  if (SR.onlineStage) {
    kids.push(el('div', {class: 'card', style: 'margin-bottom:14px'},
      el('div', {class: 'row between'},
        el('span', {class: 'small strong'}, SR.onlineStage),
        btn('Cancel', stopActiveSearch, 'ghost danger'),
      ),
      el('div', {class: 'bar blue indet', style: 'margin-top:8px'}, el('i', {})),
    ));
  }
  if (SR.onlineError) {
    kids.push(notice('bad', 'alert', SR.onlineError));
  }
  if (SR.rowsFor && !rpcCan(s, 'search.rows')) kids.push(updatePhoneNotice());
  // Rows as the phone ranked and filtered them (search.rows).
  const total = SR.rows ? SR.rows.total || 0 : 0;
  const visible = SR.rows ? SR.rows.rows || [] : [];

  if (!total && !searching) {
    kids.push(el('div', {class: 'card'}, empty('search',
      SR.q.trim() ? 'No results on ' + src : 'Search ' + src.charAt(0).toUpperCase() + src.slice(1),
      SR.q.trim() ? 'Try another query or check your account in Settings → Phone.' : 'Press Enter or click Search. Downloads enter the phone\'s queue and show on Transfers.')));
    if (!SR.q.trim()) kids.push(...landingCards());
  } else if (total && !visible.length) {
    kids.push(el('div', {class: 'card'}, empty('search', 'Every result is filtered out', 'Clear the filters to see all ' + total + '.'),
      el('div', {class: 'row', style: 'justify-content:center'}, btn('Clear filters', clearRefine, 'ghost'))));
  } else if (visible.length) {
    const keyOf = it => (it.source || src) + ':' + (it.media_type || 'track') + ':' + it.id;
    const pickable = visible.filter(it => (it.media_type || 'track') !== 'artist');
    const hidden = total - visible.length;
    const head = SR.selecting
      ? el('div', {class: 'head'},
          el('h2', {}, SR.picked.size + ' selected'),
          el('div', {class: 'right'},
            btn('Select all ' + pickable.length, () => { for (const it of pickable) SR.picked.set(keyOf(it), it); drawSearch(app.S); }, 'ghost'),
            SR.picked.size ? btn('Clear', () => { SR.picked.clear(); drawSearch(app.S); }, 'ghost') : null,
            btn('Download ' + SR.picked.size, async () => {
              const items = [...SR.picked.values()];
              if (!items.length) return;
              if (await enqueueOnline(items, items.length + ' item' + (items.length === 1 ? '' : 's'))) {
                SR.picked.clear();
                SR.selecting = false;
                drawSearch(app.S);
              }
            }, 'primary', 'down'),
          ))
      : el('div', {class: 'head'},
          el('h2', {}, visible.length + ' result' + (visible.length === 1 ? '' : 's') + (hidden ? ' (' + hidden + ' hidden)' : '')),
          el('div', {class: 'right'}, btn('View Transfers', () => go('devices/transfers'), 'ghost', 'arrow')));
    kids.push(el('div', {class: 'card'}, head,
      el('div', {class: 'list'}, capped(visible, 'online', it => {
        const mt = it.media_type || 'track';
        const title = it.ui_title || it.title || it.name || 'Unknown';
        const sub = [it.ui_subtitle || it.artist, mt.toUpperCase(), yearOf(it) || null, it.duration ? mmss(it.duration) : null, it.quality_badge || null].filter(Boolean).join(' · ');
        const acts = [ownedBadge(it)];
        if (mt === 'track') acts.push(previewBtn(it));
        if (mt === 'album') acts.push(btn('Tracks', () => openAlbumSheet(it), 'ghost'));
        if (mt === 'artist') acts.push(btn('Albums', () => openArtistAlbumsSheet(it), 'ghost'));
        if (!SR.selecting && (mt === 'track' || mt === 'album')) {
          acts.push(btn('Download', () => enqueueOnline([it], '“' + title + '”'), 'primary', 'down'));
        }
        let row = item(it.is_in_library ? 'ok' : '', mt === 'album' ? 'disc' : mt === 'artist' ? 'user' : 'note', title, sub, ...acts);
        if (mt === 'artist') row = withArtist(row, it.name || it.title);
        if (SR.selecting) {
          const k = keyOf(it);
          row.prepend(el('input', {
            type: 'checkbox',
            checked: SR.picked.has(k) ? true : null,
            disabled: mt === 'artist' ? true : null,
            'aria-label': 'Select ' + title,
            onchange: e => { if (e.target.checked) SR.picked.set(k, it); else SR.picked.delete(k); drawSearch(app.S); },
          }));
        }
        return row;
      })),
      SR.onlineMore
        ? el('div', {class: 'row', style: 'justify-content:center;padding:10px'},
            btn(SR.onlineLoadingMore ? 'Loading…' : 'More from ' + src.charAt(0).toUpperCase() + src.slice(1), loadMoreOnline, 'ghost', 'down'))
        : null,
    ));
  }
  fill('searchBody', ...kids);
}

function drawSoulseek(s, searching) {
  // Parity rule: the phone enforces the VPN gate + loud notification.
  if (!rpcCan(s, 'soulseek.state')) {
    fill('searchBody', el('div', {class: 'card'}, phoneAway(s, 'Phone is offline', 'Connect the phone to control Soulseek and search peers.', 'search')));
    return;
  }
  const st = SR.slskState || {phase: 'offline', connected: false, enabled: false};
  const phaseTone = st.phase === 'online' ? 'acc' : st.phase === 'draining' || st.phase === 'connecting' ? 'warn' : '';
  const phaseLabel = {
    online: 'Soulseek is online through your phone VPN',
    connecting: 'Connecting to Soulseek through your phone VPN…',
    draining: 'Soulseek is draining active downloads before going offline',
    offline: st.enabled ? 'Soulseek is offline' : 'Soulseek is turned off in Phone Settings',
  }[st.phase] || 'Soulseek: ' + st.phase;

  const canWish = rpcCan(s, 'soulseek.wishlist');
  const canRescan = rpcCan(s, 'soulseek.share_rescan');
  const wishLabel = 'Wishlist' + (st.wishlistNewHits ? ' (' + st.wishlistNewHits + ' new)' : st.wishlistCount ? ' (' + st.wishlistCount + ')' : '');
  const shareLine = st.shareScanning ? 'Scanning the share folder…'
    : st.shareFiles != null ? 'Sharing ' + st.shareFiles.toLocaleString() + ' file' + (st.shareFiles === 1 ? '' : 's') + '.' : '';

  const banner = notice(phaseTone, st.connected ? 'wave' : 'lock',
    el('div', {},
      el('b', {}, phaseLabel),
      el('div', {class: 'tiny mute'}, st.note || 'The phone enforces the VPN check and keeps its foreground notification visible while online. Peer chat stays on the phone.'),
      shareLine ? el('div', {class: 'tiny mute'}, shareLine) : null,
    ),
    canWish ? btn(wishLabel, openWishlist, 'ghost', 'list') : null,
    canRescan ? btn(st.shareScanning ? 'Scanning…' : 'Rescan share', rescanShare, 'ghost', 'refresh') : null,
    st.connected
      ? btn('Go offline', () => soulseekToggle(false), 'danger')
      : btn('Go online', () => soulseekToggle(true), 'primary'),
  );

  const kids = [banner];
  if (st.connected && rpcCan(s, 'soulseek.stay_online')) {
    kids.push(el('div', {class: 'card', style: 'margin-top:12px'},
      el('label', {class: 'row between', style: 'gap:12px;cursor:pointer'},
        el('div', {},
          el('b', {class: 'small'}, 'Stay online when I leave'),
          el('div', {class: 'tiny mute'}, st.stayOnline && st.stayOnlineUntilMs
            ? 'On until ' + new Date(st.stayOnlineUntilMs).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'}) + '. The phone reminds you every 15 minutes.'
            : 'Off: leaving Mai-An on the phone disconnects as soon as the files that are moving finish.'),
        ),
        el('span', {class: 'switch'}, el('input', {type: 'checkbox', checked: st.stayOnline ? true : null, onchange: e => setStayOnline(e.target.checked)}), el('span', {})),
      ),
    ));
  }
  if (SR.onlineStage) {
    kids.push(el('div', {class: 'card', style: 'margin-top:12px'},
      el('div', {class: 'row between'},
        el('span', {class: 'small strong'}, SR.onlineStage + ' (' + ((SR.rows && SR.rows.responses) || 0) + ' peers)'),
        btn('Stop search', stopActiveSearch, 'ghost danger'),
      ),
      el('div', {class: 'bar blue indet', style: 'margin-top:8px'}, el('i', {})),
    ));
  }
  if (SR.onlineError) {
    kids.push(el('div', {style: 'margin-top:12px'}, notice('bad', 'alert', SR.onlineError)));
  }

  if (SR.rowsFor && !rpcCan(s, 'search.rows')) kids.push(updatePhoneNotice());
  // Rows as the phone ranked and filtered them (search.rows): folders carry
  // their files that pass the file filters, files carry their peer.
  const r = RF.soulseek;
  const data = SR.rows && SR.rows.source === 'soulseek' ? SR.rows : null;
  const peersAnswered = data ? data.responses || 0 : 0;
  const rows = data ? data.rows || [] : [];
  const transfersBtn = btn('Transfers (' + ((st.activeCount || 0) + (st.waitingCount || 0)) + ')', () => go('devices/transfers'), 'ghost');
  const wishBtn = SR.q.trim() && canWish ? btn('Add search to wishlist', addCurrentToWishlist, 'ghost', 'plus') : null;

  if (r.view === 'folders') {
    const groups = data && data.view === 'folders' ? rows.map(row => {
      const files = (row.files || []).map(f => f.file).filter(Boolean);
      return {peer: peerOf(row), folder: row.folder, name: row.ui_title || folderName(row.folder), files, best: row.best ? row.best.file : null, size: files.reduce((n, f) => n + (f.size || 0), 0)};
    }) : [];
    if (!groups.length) {
      kids.push(el('div', {class: 'card', style: 'margin-top:12px'}, empty('folder',
        peersAnswered ? 'No folders match your filters' : SR.q.trim() ? 'No matching Soulseek folders yet' : 'Search the Soulseek network',
        'Type an artist, album, or track and press Enter. Results stream live from peers.')));
    } else {
      kids.push(el('div', {class: 'card', style: 'margin-top:12px'},
        el('div', {class: 'head'}, el('h2', {}, groups.length + ' folder' + (groups.length === 1 ? '' : 's') + ' from ' + peersAnswered + ' peers'),
          el('div', {class: 'right'}, wishBtn, transfersBtn)),
        el('div', {class: 'list'}, capped(groups, 'folders', g => {
          const spec = g.best ? fileSpecs(g.best).slice(0, 2) : [];
          return item(g.best && g.best.isLossless ? 'ok' : '', 'folder', g.name,
            [g.files.length + ' file' + (g.files.length === 1 ? '' : 's'), size(g.size), ...spec, ...peerSpecs(g.peer)].join(' · '),
            btn('Files', () => openFolderSheet(g), 'ghost'),
            btn('Download ' + g.files.length, () => soulseekDownloadFiles(g.peer.username, g.files, g.files.length + ' file' + (g.files.length === 1 ? '' : 's')), 'primary', 'down'));
        })),
      ));
    }
    fill('searchBody', ...kids);
    return;
  }

  const flat = data && data.view === 'files'
    ? rows.filter(row => row.file).map(row => ({peer: peerOf(row), file: row.file}))
    : [];
  // A file's folder-mates among the rows shown (same peer, same folder).
  const mates = new Map();
  for (const e of flat) {
    const k = e.peer.username + '\u0000' + e.file.folder;
    if (!mates.has(k)) mates.set(k, []);
    mates.get(k).push(e.file);
  }

  if (!flat.length) {
    kids.push(el('div', {class: 'card', style: 'margin-top:12px'},
      empty('search', peersAnswered ? 'No files match your filters' : SR.q.trim() ? 'No matching Soulseek files yet' : 'Search the Soulseek network',
        'Type an artist, album, or track and press Enter. Results stream live from peers.')));
  } else {
    kids.push(el('div', {class: 'card', style: 'margin-top:12px'},
      el('div', {class: 'head'}, el('h2', {}, flat.length + ' file' + (flat.length === 1 ? '' : 's') + ' from ' + peersAnswered + ' peers'),
        el('div', {class: 'right'}, wishBtn, transfersBtn)),
      el('div', {class: 'list'}, capped(flat, 'files', ({peer, file}) => {
        const folderFiles = mates.get(peer.username + '\u0000' + file.folder) || [];
        return item(file.isLossless ? 'ok' : '', 'note', file.basename || file.filename, [...fileSpecs(file), ...peerSpecs(peer)].join(' · '),
          folderFiles.length > 1 ? btn('Folder (' + folderFiles.length + ')', () => soulseekDownloadFiles(peer.username, folderFiles, folderFiles.length + ' files'), 'ghost') : null,
          btn('Download', () => soulseekDownloadFiles(peer.username, [file], '“' + (file.basename || 'file') + '”'), 'primary', 'down'));
      })),
    ));
  }
  fill('searchBody', ...kids);
}

// An older phone app has no search.rows: say what to update rather than
// draw results this page would have to rank itself.
function updatePhoneNotice() {
  return el('div', {style: 'margin-bottom:12px'}, notice('warn', 'alert', 'Update Mai-An on the phone to see these results here. This page now shows results in the order the phone ranks them.'));
}

function submitSearch() {
  rememberSearch(SR.q);
  if (SR.source === 'local') runLocalSearch(SR.q);
  else if (SR.source === 'soulseek') runSoulseekSearch();
  else runOnlineSearch();
}

// The search field's drop-down: recent searches (this browser's and the
// phone's), the arrows to move, Tab to take one or the faint completion
// into the field, Enter to search.
function initRecent() {
  const sq = $('searchQ'), drop = $('searchSug'), gh = ghostText(sq);
  let list = [], sel = -1;
  const recents = () => recentSearches((SR.landing && SR.landing.recent) || []);
  const close = () => { sel = -1; list = []; drop.hidden = true; drop.replaceChildren(); gh.set(''); sq.setAttribute('aria-expanded', 'false'); };
  const run = q => { sq.value = q; SR.q = q; close(); submitSearch(); };
  const fillIn = q => {
    sq.value = q; sel = -1;
    sq.dispatchEvent(new Event('input', {bubbles: true}));
    const end = q.length; sq.setSelectionRange(end, end);
  };
  function draw() {
    list = document.activeElement === sq ? matchingRecent(sq.value, recents(), 6) : [];
    if (sel >= list.length) sel = -1;
    drop.hidden = !list.length;
    sq.setAttribute('aria-expanded', String(!!list.length));
    drop.replaceChildren(...(list.length ? [el('div', {class: 'omni-group'}, 'Recent searches'),
      ...list.map((q, i) => recentRow(q, {on: i === sel, id: 'sug-' + i, onPick: run}))] : []));
    if (sel >= 0) sq.setAttribute('aria-activedescendant', 'sug-' + sel); else sq.removeAttribute('aria-activedescendant');
    gh.set(completionFor(sq.value, recents()));
  }
  sq.setAttribute('role', 'combobox');
  sq.setAttribute('aria-controls', 'searchSug');
  sq.setAttribute('aria-autocomplete', 'both');
  sq.setAttribute('autocomplete', 'off');
  sq.addEventListener('focus', draw);
  sq.addEventListener('input', () => { sel = -1; draw(); });
  sq.addEventListener('blur', () => setTimeout(() => { if (document.activeElement !== sq) close(); }, 120));
  sq.addEventListener('keydown', e => {
    const open = !drop.hidden && list.length;
    if (e.key === 'ArrowDown' && open) { e.preventDefault(); sel = (sel + 1) % list.length; draw(); }
    else if (e.key === 'ArrowUp' && open) { e.preventDefault(); sel = sel <= 0 ? list.length - 1 : sel - 1; draw(); }
    else if (e.key === 'Tab' && !e.shiftKey && (gh.rest || (open && sel >= 0))) {
      e.preventDefault();
      if (!gh.accept()) fillIn(list[sel]);
    }
    else if (e.key === 'ArrowRight' && gh.rest && sq.selectionStart === sq.value.length) { e.preventDefault(); gh.accept(); }
    else if (e.key === 'Enter') { e.preventDefault(); if (open && sel >= 0) run(list[sel]); else { close(); submitSearch(); } }
    else if (e.key === 'Escape' && open) { e.preventDefault(); e.stopPropagation(); close(); }
  });
}

let localTimer = null;
let filterTimer = null;

export function initSearch() {
  $('searchSrc').addEventListener('click', e => {
    e.stopPropagation();
    const m = getMenuOpen();
    if (m && m.anchor === e.currentTarget) closeMenu(); else openSrcMenu(e.currentTarget);
  });
  $('searchQ').addEventListener('input', e => {
    SR.q = e.target.value;
    if (SR.source === 'local') {
      clearTimeout(localTimer);
      localTimer = setTimeout(() => runLocalSearch(SR.q), 140);
    } else if (!SR.q.trim() && app.S) {
      drawSearch(app.S);
    }
  });
  initRecent();
  $('searchGo').addEventListener('click', submitSearch);
  $('searchStop').addEventListener('click', stopActiveSearch);
  $('searchMediaType').addEventListener('change', e => {
    SR.mediaFilter = e.target.value;
    refreshRows();
  });
  $('searchQuality').addEventListener('change', e => {
    SR.quality = e.target.value;
  });

  // Refine bar
  const redraw = () => { saveRf(); refreshRows(); };
  $('searchSort').addEventListener('change', e => { rf().sort = e.target.value; redraw(); });
  $('searchFilter').addEventListener('input', e => {
    SR.filterText = e.target.value;
    clearTimeout(filterTimer);
    filterTimer = setTimeout(refreshRows, 200);
  });
  $('searchHideOwned').addEventListener('change', e => { rf().hideOwned = e.target.checked; redraw(); });
  $('slskView').addEventListener('click', e => {
    const v = e.target.dataset && e.target.dataset.v;
    if (!v) return;
    RF.soulseek.view = v;
    redraw();
  });
  $('slskFormat').addEventListener('change', e => { RF.soulseek.format = e.target.value; redraw(); });
  $('slskMinBr').addEventListener('change', e => { RF.soulseek.minBr = +e.target.value || 0; redraw(); });
  $('slskLossless').addEventListener('change', e => { RF.soulseek.lossless = e.target.checked; redraw(); });
  $('slskFree').addEventListener('change', e => { RF.soulseek.freeSlot = e.target.checked; redraw(); });
  $('searchSelect').addEventListener('click', () => {
    SR.selecting = !SR.selecting;
    if (!SR.selecting) SR.picked.clear();
    if (app.S) drawSearch(app.S);
  });
  $('searchRefineClear').addEventListener('click', clearRefine);
}
''';
