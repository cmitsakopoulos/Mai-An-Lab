/// Search page module (`/js/pages/search.js`): Local mirror, Qobuz, Deezer, and
/// Soulseek (Phase B6), plus Pack 3: the phone's landing cards and recent
/// searches, result sort / filter / hide-owned, multi-select batch download,
/// 30-second previews played on this Mac, and Soulseek power controls (stay
/// online, folder view, format / bitrate filters, wishlist, share rescan).
const uiPageSearchJs = r'''
import {app} from '/js/state.js';
import {
  $, get, el, icon, size, mmss, nTracks, fill, badge, btn, empty, notice,
  item, notify, go, extCover, showPop, closeMenu, getMenuOpen,
  phoneAway,
} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {artistArt} from '/js/covers.js';
import {recentSearches, rememberSearch, completionFor, matchingRecent, ghostText, recentRow} from '/js/suggest.js';
import {confirmAction, confirmPrompt, openSheet} from '/js/components.js';
import {addressedActive, addressedJobs, withTakeOver} from '/js/download_jobs.js';

// ── Where Soulseek runs (5.2 F9, D20/D23) ──
// This Mac searches and downloads with its own Soulseek; the page goes
// through the phone only when the phone is already online on it (one
// login per account) or this Mac can't (role, VPN check, engine).
const slskHere = () => SR.slskHereLatest || app.S?.soulseek_here || {};
function slskVia() {
  const here = slskHere();
  if (!here.available) return 'phone';
  if (here.connected || here.phase === 'connecting') return 'mac';
  if (SR.slskPhone?.connected && rpcCan(app.S, 'soulseek.state')) return 'phone';
  return 'mac';
}
const slskSt = () => slskVia() === 'mac' ? slskHere() : SR.slskPhone;
function slskCan(s, method) {
  const ours = method.startsWith('soulseek.') || SR.source === 'soulseek';
  if (method === 'search.rows' && onlineVia() === 'mac') return true;
  return (ours && slskVia() === 'mac') || rpcCan(s, method);
}
const slskCall = (method, params = {}, opts = {}) =>
  rpcCall(method, params, slskVia() === 'mac' ? {...opts, device: 'this'} : opts);
const slskWhere = () => slskVia() === 'mac' ? 'on this Mac' : 'through your phone';

// Qobuz and Deezer run on this Mac when it may download (Companion) and the
// household has a login for the service (5.2 F11); the phone is optional.
const onHere = () => app.S?.online_here || {};
const onlineVia = (src = SR.source) =>
  (src === 'qobuz' || src === 'deezer') && onHere().available && onHere()[src] ? 'mac' : 'phone';
const onlineCan = (s, method, src = SR.source) => onlineVia(src) === 'mac' || rpcCan(s, method);
const onlineCall = (method, params = {}, opts = {}, src = SR.source) =>
  rpcCall(method, params, onlineVia(src) === 'mac' ? {...opts, device: 'this'} : opts);

// Where a query goes. Library is the default; the others are picked on the
// glass each time (never restored on their own). Each runs on this Mac when it
// can, else on the phone; both refuse Qobuz and Deezer while their VPN is off.
const SOURCES = {
  local: {name: 'Library', color: null, sub: 'Instant, in this computer\'s copy of the phone\'s library'},
  qobuz: {name: 'Qobuz', color: 'var(--search-qobuz)'},
  deezer: {name: 'Deezer', color: 'var(--search-deezer)'},
  soulseek: {name: 'Soulseek', color: 'var(--search-soulseek)'},
};
const external = src => src !== 'local';
const paletteSources = ['qobuz', 'deezer', 'soulseek'];
let paletteDevice = null;
let paletteAt = 0;
let paletteRequest = null;

async function refreshPalette(s) {
  const device = rpcCan(s, 'search.palette') ? JSON.stringify([s.live.since, s.live.devices]) : null;
  const page = $('searchBox').closest('.page');
  if (device !== paletteDevice) {
    paletteDevice = device;
    paletteAt = 0;
    paletteRequest = null;
    for (const source of paletteSources) page.style.removeProperty('--search-' + source + '-shared');
  }
  if (!device || paletteRequest || Date.now() - paletteAt < 30000) return;
  paletteAt = Date.now();
  const request = paletteRequest = rpcCall('search.palette', {}, {timeoutMs: 5000});
  try {
    const palette = await request;
    if (paletteRequest !== request) return;
    for (const source of paletteSources) {
      const color = palette?.sources?.[source];
      const prop = '--search-' + source + '-shared';
      if (/^#[\da-f]{6}$/i.test(color)) page.style.setProperty(prop, color);
      else page.style.removeProperty(prop);
    }
    const menu = getMenuOpen();
    if (menu?.anchor === $('searchSrc')) paintMenuPalette(menu.pop, menu.anchor);
  } catch (_) {
    // The page's theme supplies source colours while the RPC is unavailable.
  } finally {
    if (paletteRequest === request) paletteRequest = null;
  }
}

function paintMenuPalette(pop, anchor) {
  const palette = getComputedStyle(anchor);
  for (const src of paletteSources) {
    const key = '--search-' + src;
    pop.style.setProperty(key, palette.getPropertyValue(key));
  }
}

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
  stable: [],        // visible Soulseek IDs, in their current order
  better: 0,
  scrolled: false,
  finished: false,
  filtersOpen: false,
  expanded: new Set(),
  children: new Map(),
  sourceChoices: new Map(),
  onlineError: null,
  onlineStage: '',
  // Active streamed search call
  searchId: null,
  searchUnsub: null,
  // Soulseek state + streaming results
  slskPhone: null, // the phone's Soulseek, from its downloads feed
  slskHereLatest: null, // this Mac's, from its last answer until the next state
  slskSubId: null,
  slskSubUnsub: null,
  subPending: false,
  downloads: null,
  sessionSheet: null,
  targets: null,
  targetsPending: null,
  selectedTarget: null,
  selectedTier: null,
  recovery: new Set(),
  dismissals: new Set(),
  lastLive: false,
  // Pack 3: one-off text filter, multi-select, landing cards
  filterText: '',
  selecting: false,
  picked: new Map(),
  landing: null,
  landingAt: 0,
  landingLoading: false,
  landingSig: '',
  landingNodes: [],
  sortFor: null,
  capPrevActive: 0,
  capSeenFailures: 0,
  capJustDone: false,
  capDoneTimer: null,
  capDom: null,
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
    Object.assign(w, {hide_owned: !!r.hideOwned, lossless_only: !!r.lossless, free_slot_only: !!r.freeSlot, formats: r.format ? [r.format] : [], min_bitrate: r.minBr || 0});
  } else {
    w.hide_owned = !!r.hideOwned;
  }
  return w;
}

const rowsView = () => SR.source === 'soulseek'
  ? (RF.soulseek.view === 'folders' ? 'folders' : 'files')
  : (SR.mediaFilter || 'all');
const rowsKey = () => JSON.stringify([rowsView(), refineWire()]);
const rowKey = it => it.group_id || String(it.id ?? it.filename ?? it.folder);
const currentRows = () => SR.q.trim() && SR.rows?.source === SR.source && SR.rows.view === rowsView() ? SR.rows : null;

function acceptRows(data, key) {
  if (data.source === 'soulseek') {
    const ids = (data.rows || []).map(rowKey);
    if (key !== SR.rowsKey || (!SR.searchId && !SR.scrolled)) {
      SR.stable = ids;
      SR.better = 0;
    } else {
      const incoming = new Set(ids);
      const kept = SR.stable.filter(id => incoming.has(id));
      const known = new Set(kept);
      const last = ids.findLastIndex(id => known.has(id));
      SR.better = ids.slice(0, last + 1).filter(id => !known.has(id)).length;
      SR.stable = [...kept, ...ids.slice(last + 1)];
    }
  }
  SR.rows = data;
  SR.rowsKey = key;
}

function visibleRows(data) {
  const rows = data?.rows || [];
  if (SR.source !== 'soulseek') return rows;
  const byId = new Map(rows.map(row => [rowKey(row), row]));
  return SR.stable.map(id => byId.get(id)).filter(Boolean);
}

function showBetter() {
  SR.stable = (currentRows()?.rows || []).map(rowKey);
  SR.better = 0;
  SR.scrolled = true;
  drawSearch(app.S);
}

let rowsSeq = 0;
async function refreshRows() {
  const id = SR.rowsFor;
  if (!id || !slskCan(app.S, 'search.rows')) { if (app.S) drawSearch(app.S); return; }
  const seq = ++rowsSeq;
  const key = rowsKey();
  try {
    const res = await rpcCall('search.rows', {searchId: id, source: SR.source, view: rowsView(), refine: refineWire()}, {timeoutMs: 15000});
    if (seq !== rowsSeq || SR.rowsFor !== id || key !== rowsKey()) return;
    acceptRows(res, key);
  } catch (e) {
    if (seq !== rowsSeq || SR.rowsFor !== id || key !== rowsKey()) return;
    if (e.code === 'not_found') { SR.rows = null; SR.rowsFor = null; }
    SR.onlineError = e.message || 'Could not load the results';
  }
  if (app.S) drawSearch(app.S);
}

// Reveal-on-scroll (F10): no "Show more" button and no remaining count.
const SHOW_STEP = 200;
const revealObserver = typeof IntersectionObserver !== 'undefined'
  ? new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        const key = entry.target.dataset.revealKey;
        if (!key) continue;
        revealObserver.unobserve(entry.target);
        SR.showN[key] = (SR.showN[key] || SHOW_STEP) + SHOW_STEP;
        if (app.S) drawSearch(app.S);
      }
    }, {rootMargin: '240px'})
  : null;

function capped(list, key, render) {
  const n = SR.showN[key] || SHOW_STEP;
  const out = list.slice(0, n).map(render);
  if (list.length > n) {
    const sentinel = el('div', {class: 'search-sentinel', 'data-reveal-key': key, 'aria-hidden': 'true'});
    if (revealObserver) revealObserver.observe(sentinel);
    out.push(sentinel);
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
  try {
    const res = await onlineCall('search.online', {
      query: SR.q.trim(), source: SR.source, mediaTypes: ['track', 'album', 'artist'],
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

function filterCount() {
  const r = rf();
  return [r.sort && r.sort !== 'relevance', SR.filterText.trim(), r.hideOwned, r.lossless, r.freeSlot, r.format, r.minBr].filter(Boolean).length;
}

function uid(prefix) {
  return prefix + '_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 7);
}

// ── 30-second previews (played on this Mac; the phone queue is untouched) ──

// A 0-sample WAV: played inside the click so WebKit lets the real preview
// start after the phone answers.
const SILENT = 'data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=';
const PV = {audio: null, key: null, title: '', cap: 30, state: 'idle', blobUrl: null};

function pvChanged() {
  if (document.body.dataset.page === 'search' && app.S) drawSearch(app.S);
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
  PV.title = resultTitle(it);
  PV.state = 'loading';
  pvChanged();
  try {
    // Fetched behind the VPN by whichever device ran the search.
    const src = it.source || SR.source;
    const res = await onlineCall('search.preview_audio', {source: src, id: String(it.id)}, {timeoutMs: 30000}, src);
    if (PV.key !== key) return;
    const raw = atob(res.data || '');
    const buf = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) buf[i] = raw.charCodeAt(i);
    PV.blobUrl = URL.createObjectURL(new Blob([buf], {type: res.type || 'audio/mpeg'}));
    const cap = (res && res.maxSeconds) || 30;
    PV.cap = cap;
    a.onended = () => { if (PV.key === key) stopPreview(); };
    a.onerror = () => { if (PV.key === key) { notify('The preview could not play', {kind: 'problem'}); stopPreview(); } };
    a.ontimeupdate = () => {
      if (PV.key !== key) return;
      if (a.currentTime >= cap) stopPreview();
      else drawProgress();
    };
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
  if (!canPreview(it)) return null;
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
  if (!r.cover || !(rpcCan(app.S, 'search.image') || onHere().available)) return ph;
  const im = el('img', {src: extCover(r.cover), alt: '', loading: 'lazy'});
  im.addEventListener('error', () => im.replaceWith(ph));
  return im;
}

// ── Page lifecycle ──

// ── Source picker (the glass) and the phone's VPN ──

/// Asks whichever device searches whether its VPN is up (at most every 8 s
/// unless [force]).
async function checkVpn(force) {
  const mac = onlineVia() === 'mac';
  if (mac !== SR.vpnMac) { SR.vpnMac = mac; SR.vpnAt = 0; }
  if (!mac && !rpcCan(app.S, 'search.vpn')) { SR.vpn = rpcCan(app.S, 'search.online') || app.S && app.S.live && app.S.live.up ? 'old' : null; return SR.vpn; }
  if (!force && Date.now() - SR.vpnAt < 8000) return SR.vpn;
  SR.vpnAt = Date.now();
  try {
    const r = await onlineCall('search.vpn', {}, {timeoutMs: 6000});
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
  if (src === 'soulseek' && slskVia() === 'mac') {
    const here = slskHere();
    return [here.connected ? 'On this Mac · online through its VPN' : 'On this Mac, only through its VPN', here.connected ? 'ok' : ''];
  }
  if (onlineVia(src) === 'mac') {
    if (SR.vpn === 'off') return ['This computer\'s VPN is off: turn it on to search', 'bad'];
    if (SR.vpn === 'on') return ['On this computer · VPN on', 'ok'];
    return ['On this computer · checking its VPN…', ''];
  }
  if (!live && external(src) && src !== 'soulseek' && onHere().available)
    return ['Add the ' + SOURCES[src].name + ' login in Settings → Logins to search here', 'bad'];
  if (!live) return [src === 'soulseek' && slskHere().unavailable ? slskHere().unavailable : 'The phone is not connected', 'bad'];
  if (src === 'soulseek') return ['Through the phone, only through its VPN', SR.vpn === 'on' ? 'ok' : ''];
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
  paintMenuPalette(pop, anchor);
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
  SR.selectedTarget = null;
  resetResultView();
  if (src === 'local') runLocalSearch(SR.q);
  else checkVpn(true).then(() => app.S && document.body.dataset.page === 'search' && drawSearch(app.S));
  if (app.S) renderSearch(app.S);
  $('searchQ').focus();
}

export function renderSearch(s) {
  SR.slskHereLatest = null;
  refreshPalette(s);
  const canOnline = rpcCan(s, 'search.online');
  if (canOnline && !SR.lastLive) {
    SR.slskPhone = null;
    SR.targets = null;
  }
  SR.lastLive = canOnline;

  paintSrc();
  if (external(SR.source) && Date.now() - SR.vpnAt > 8000) checkVpn(false).then(() => document.body.dataset.page === 'search' && drawSearch(app.S));

  if (external(SR.source) && rpcCan(s, 'downloads.subscribe') && !SR.slskSubId) {
    startSoulseekSub();
  } else if ((!external(SR.source) || !rpcCan(s, 'downloads.subscribe')) && SR.slskSubId) {
    stopSoulseekSub();
  }
  if (external(SR.source) && SR.q.trim()) loadTargets();
  if (SR.source !== 'soulseek' && !SR.q.trim()) wantLanding();

  drawSearch(s);
}

export function searchOnline(query, source = 'qobuz', mediaFilter) {
  stopActiveSearch();
  if (source !== SR.source) SR.selectedTarget = null;
  SR.source = source;
  SR.q = query || '';
  SR.onlineError = null;
  if (mediaFilter) {
    SR.mediaFilter = mediaFilter;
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
  if (SR.slskSubId || SR.subPending || !app.events) return;
  SR.subPending = true;
  try {
    const res = await rpcCall('downloads.subscribe', {}, {timeoutMs: 8000});
    if (!res || !res.sub) return;
    if (document.body.dataset.page !== 'search' || !external(SR.source)) {
      rpcCancel(res.sub).catch(() => {});
      return;
    }
    receiveDownloads(res.state);
    if (res.state?.defaultQuality) SR.quality = res.state.defaultQuality;
    SR.slskSubId = res.sub;
    SR.slskSubUnsub = app.events.onRpcEvent(SR.slskSubId, data => {
      receiveDownloads(data);
      if (document.body.dataset.page === 'search' && external(SR.source)) drawSearch(app.S);
    });
    drawSearch(app.S);
  } catch (_) {} finally { SR.subPending = false; }
}

function receiveDownloads(data) {
  if (!data) return;
  SR.downloads = data;
  if (data.soulseek) {
    SR.slskPhone = data.soulseek;
    const failed = new Set((data.soulseek.transfers || []).filter(transfer => transferMessage(transfer).tone === 'problem').map(transfer => transfer.id));
    for (const id of SR.dismissals) if (!failed.has(id)) SR.dismissals.delete(id);
    SR.sessionSheet?.setBody(sessionControls(app.S));
  }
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
  SR.stable = [];
  SR.better = 0;
  SR.scrolled = false;
  SR.finished = false;
  SR.filtersOpen = false;
  SR.expanded.clear();
  SR.children = new Map();
  SR.sourceChoices.clear();
  stopPreview(false);
}

function stopSearch() {
  if (!SR.searchId) return;
  stopActiveSearch();
  SR.onlineStage = '';
  SR.finished = false;
  drawSearch(app.S);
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
  const onlineSrc = SR.source === 'deezer' ? 'deezer' : 'qobuz';
  const canImg = rpcCan(app.S, 'search.image') || onHere().available;
  const sig = JSON.stringify([
    L ? [L.sections, L.refreshingReleases, L.newReleases, L.mostPlayed, L.topArtists, L.topGenres, L.counts] : null,
    SR.landingLoading && rpcCan(app.S, 'search.landing'),
    onlineSrc,
    canImg,
    rpcCan(app.S, 'search.refresh_releases'),
    !!(app.S && app.S.artist_pictures),
  ]);
  if (sig === SR.landingSig) return SR.landingNodes;
  SR.landingSig = sig;
  if (!L) {
    SR.landingNodes = SR.landingLoading && rpcCan(app.S, 'search.landing')
      ? [el('div', {class: 'card', style: 'margin-top:14px'}, empty('spark', 'Loading your Search cards…', ''))]
      : [];
    return SR.landingNodes;
  }
  const cards = [];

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

  if (!cards.length) {
    SR.landingNodes = [];
    return SR.landingNodes;
  }
  SR.landingNodes = [el('div', {class: 'grid', style: 'margin-top:14px'},
    el('div', {class: 'row between'},
      el('span', {class: 'small mute'}, 'From the phone’s Search page'),
      btn(SR.landingLoading ? 'Refreshing…' : 'Refresh', () => loadLanding(true), 'ghost small', 'refresh')),
    cards)];
  return SR.landingNodes;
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
  const source = SR.source;
  if (!q) return;
  // The phone refuses too; asking first gives a clear answer at once.
  const vpn = await checkVpn(true);
  if (SR.source !== source || SR.q.trim() !== q) return;
  if (vpn !== 'on') {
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
  loadTargets();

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

  let rowsId;
  try {
    const res = await onlineCall('search.online', {
      query: q,
      source: SR.source,
      mediaTypes: ['track', 'album', 'artist'],
      limit: ONLINE_PAGE,
    }, {timeoutMs: 60000, id});
    if (SR.searchId === id) {
      SR.rowsFor = (res && res.searchId) || id;
      rowsId = SR.rowsFor;
      SR.onlineOffset = ONLINE_PAGE;
      SR.onlineMore = ((res && res.items) || []).length > 0;
      SR.onlineError = (res && res.error) || null;
      SR.onlineStage = '';
      if (SR.landing) SR.landingAt = 0; // recent searches changed
    }
  } catch (e) {
    if (SR.searchId !== id) return;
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
  if (rowsId && SR.rowsFor === rowsId) refreshRows();
}

async function runSoulseekSearch() {
  const q = SR.q.trim();
  if (!q) return;

  // Parity rule: going online requires confirmation when offline.
  if (!slskSt() || !slskSt().connected) {
    const ok = await confirmSlskOnline();
    if (!ok || SR.source !== 'soulseek' || SR.q.trim() !== q) return;
  }

  stopActiveSearch();
  resetResultView();
  const id = uid('slsk');
  SR.searchId = id;
  SR.rows = null;
  SR.rowsFor = id;
  SR.onlineError = null;
  SR.onlineStage = 'Listening for Soulseek peers…';
  loadTargets();

  const startKey = SR.rowsKey = rowsKey();
  if (app.events) {
    SR.searchUnsub = app.events.onRpcEvent(id, ev => {
      if (SR.searchId !== id || !ev) return;
      if (ev.kind === 'rows') {
        // Rows ranked with the choices the search started with; after a
        // change ask the phone for rows with the new ones.
        if (ev.view === rowsView() && rowsKey() === startKey) { acceptRows(ev, startKey); drawSearch(app.S); }
        else refreshRows();
      } else if (ev.kind === 'error') {
        SR.onlineError = ev.message || 'Soulseek search error';
        drawSearch(app.S);
      }
    });
  }
  drawSearch(app.S);

  try {
    const res = await slskCall('soulseek.search', {query: q, rows: true, view: rowsView(), refine: refineWire('soulseek')}, {timeoutMs: 55000, id});
    if (SR.searchId === id) {
      if (res?.soulseek) setSoulseekDownloads(res.soulseek);
      SR.onlineStage = '';
      SR.finished = true;
    }
  } catch (e) {
    if (SR.searchId !== id) return;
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
      if (SR.finished && !SR.scrolled && currentRows()) acceptRows(SR.rows, SR.rowsKey);
      if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
      drawSearch(app.S);
    }
  }
}

const resultKind = it => it.media_type || (it.files ? 'album' : 'track');
const resultTitle = it => it.ui_title || it.title || it.name || it.file?.basename || folderName(it.folder);
const resultSource = it => it.source || SR.source;
const resultKey = it => `${resultSource(it)}:${resultKind(it)}:${rowKey(it)}`;
const sourceEntries = it => it.sources?.length ? it.sources : [it];
const sourceChoice = it => sourceEntries(it).find(peer => peer.username === SR.sourceChoices.get(resultKey(it)))
  || sourceEntries(it)[it.best_source ?? 0] || it;
const canPreview = it => resultKind(it) === 'track' && resultSource(it) !== 'soulseek' && !!it.id && onlineCan(app.S, 'search.preview_audio', resultSource(it));

function filesFor(it, peer = sourceChoice(it)) {
  if (resultKind(it) === 'track') return peer.file ? [peer.file] : [];
  // The RPC has already applied file filters. Use its top-level list for the
  // default peer, and the supplied per-peer files for an explicit choice.
  const files = peer.username === it.username ? it.files : peer.files;
  return (files || []).map(row => row.file).filter(Boolean);
}

const fallbackTiers = [
  {key: 'mp3', label: 'High', subtitle: 'MP3 / AAC 320 kbps'},
  {key: 'cd', label: 'CD Quality', subtitle: '16-bit FLAC'},
  {key: 'hires', label: 'Hi-Res', subtitle: 'Best copy available'},
];
const phoneTarget = {uid: '', name: 'This phone', kind: 'phone'};

function loadTargets(force = false) {
  if (!rpcCan(app.S, 'downloads.targets')) {
    SR.targets = null;
    return Promise.resolve(null);
  }
  if (SR.targetsPending) return SR.targetsPending;
  if (!force && SR.targets) return Promise.resolve(SR.targets);
  SR.targetsPending = rpcCall('downloads.targets', {}, {timeoutMs: 8000})
    .then(data => {
      SR.targets = data;
      if (app.S && document.body.dataset.page === 'search') drawSearch(app.S);
      return data;
    })
    .catch(() => null)
    .finally(() => { SR.targetsPending = null; });
  return SR.targetsPending;
}

// Soulseek files found on this Mac download on this Mac: the rows and the
// peers live here, so the label names it and offers nothing else (5.2 F3).
const thisMac = () => ({uid: 'this', name: app.S?.name || 'this Mac', kind: 'mac'});

function downloadOptions(source) {
  const targets = (SR.targets?.targets || []).filter(device => device.can?.includes(source) && device.reachable);
  const self = app.S?.self_uid;
  const macOnline = source !== 'soulseek' && onlineVia(source) === 'mac';
  const devices = source === 'soulseek' && slskVia() === 'mac' ? [thisMac()]
    : macOnline ? [thisMac(), ...targets.filter(device => device.uid && device.uid !== self)]
    : SR.targets ? targets : [phoneTarget];
  const tiers = SR.targets?.tiers?.length ? SR.targets.tiers : fallbackTiers;
  const device = devices.find(it => it.uid === (SR.selectedTarget ?? SR.targets?.defaults?.[source])) || devices[0];
  const tier = tiers.find(it => it.key === (SR.selectedTier || SR.targets?.defaultTier || SR.quality)) || tiers[0];
  return {devices, tiers, device, tier};
}

// Every device by its name, never "Server" or "this phone" (5.2 F3): the
// phone's own entry is the linked phone.
const deviceName = it => it.kind === 'phone' && !it.uid ? (app.S?.live?.devices?.[0] || 'your phone') : it.name;
const getLabel = (tier, device) => device ? `Get · ${tier.label} · on ${deviceName(device)}` : 'Get';

async function openGet(rows, onQueued = () => {}) {
  const source = resultSource(rows[0]);
  const searchId = SR.rowsFor;
  const canLoadTargets = rpcCan(app.S, 'downloads.targets');
  if (!await loadTargets(true) && canLoadTargets) {
    notify('Could not check which devices can download. Try Get again.', {kind: 'problem'});
    return;
  }
  const options = downloadOptions(source);
  let {device, tier} = options;
  const title = rows.length === 1 ? resultTitle(rows[0]) : rows.length + ' selected';
  if (!device) {
    openSheet({title: 'Get music', subtitle: title, body: empty('down', 'No download device is reachable',
      'Connect a device that can download from ' + SOURCES[source].name + ' and try again.')});
    return;
  }
  let busy = false;
  async function send() {
    if (busy) return;
    busy = true;
    submit.disabled = true;
    const params = {...(device.uid ? {on: device.uid} : {}), qualityTier: tier.key};
    const queued = [];
    let retryHere = false;
    try {
      if (source === 'soulseek') {
        const submitted = new Map();
        for (const row of rows) {
          const peer = sourceChoice(row);
          const files = filesFor(row, peer);
          if (!peer.username || !files.length) continue;
          const known = submitted.get(peer.username) || new Set();
          const newFiles = files.filter(file => !known.has(file.filename));
          if (newFiles.length) await soulseekDownloadFiles(peer.username, newFiles, {...params, searchId, groupId: row.group_id});
          for (const file of newFiles) known.add(file.filename);
          submitted.set(peer.username, known);
          queued.push(row);
        }
      } else {
        // The existing RPC accepts up to 200 items per call, including after
        // the user selects every result in a long list (P5).
        for (let i = 0; i < rows.length; i += SHOW_STEP) {
          const items = rows.slice(i, i + SHOW_STEP);
          // Found on this Mac: this Mac writes the job, for itself or for
          // the chosen device; the phone needn't be there.
          await rpcCall('downloads.enqueue', {items, ...params}, onlineVia(source) === 'mac' ? {timeoutMs: 12000, device: 'this'} : {timeoutMs: 12000});
          queued.push(...items);
        }
      }
      if (!queued.length) throw new Error('There are no files to download.');
      SR.selectedTarget = device.uid;
      SR.selectedTier = tier.key;
      notify('Queued ' + title + ' on ' + deviceName(device));
    } catch (e) {
      notify(e.message || 'Could not queue download', {kind: 'problem'});
      const phone = options.devices.find(target => !target.uid);
      if (phone && device.uid && !queued.length && e.details?.action === 'downloadOnThisPhone') {
        retryHere = await confirmPrompt({title: 'Could not queue download', message: e.message,
          confirm: 'Download on ' + deviceName(phone) + ' instead'});
        if (retryHere) {
          device = phone;
          busy = false;
          return send();
        }
      }
    } finally {
      if (!retryHere) {
        onQueued(queued);
        sheet.close();
        if (app.S) drawSearch(app.S);
      }
    }
  }
  const submit = btn(getLabel(tier, device), send, 'primary');
  const conversion = el('p', {class: 'small mute'});
  function update() {
    submit.textContent = getLabel(tier, device);
    conversion.textContent = source === 'soulseek' && tier.key === 'mp3' && rows.every(it => it.lossless ?? it.file?.isLossless)
      ? 'These lossless files will be converted to AAC 320.' : '';
  }
  function choices(label, name, list, selected, pick, text) {
    return el('fieldset', {}, el('legend', {}, label), ...list.map(value => el('label', {},
      el('input', {type: 'radio', name, checked: value === selected, onchange: () => { pick(value); update(); }}), text(value))));
  }
  const sheet = openSheet({title: 'Get music', subtitle: title,
    body: el('div', {class: 'search-get-options'},
      source === 'soulseek' && rows.length === 1 ? el('p', {class: 'small mute'}, 'From ' + sourceChoice(rows[0]).username) : null,
      choices('Quality', 'search-tier', options.tiers, tier, value => { tier = value; },
        value => el('span', {}, el('b', {}, value.label), ' · ' + (source === 'soulseek' && value.key === 'mp3' ? 'MP3 / AAC 320 kbps (converted if needed)' : value.subtitle || ''))),
      choices('On', 'search-device', options.devices, device, value => { device = value; },
        value => deviceName(value)), conversion), actions: [submit]});
  update();
}

async function toggleBranch(it) {
  const key = resultKey(it);
  if (SR.expanded.delete(key)) { drawSearch(app.S); return; }
  SR.expanded.add(key);
  if (resultSource(it) === 'soulseek' || SR.children.has(key)) { drawSearch(app.S); return; }
  const artist = resultKind(it) === 'artist';
  const children = SR.children;
  children.set(key, {loading: true});
  drawSearch(app.S);
  try {
    const res = await onlineCall(artist ? 'search.artist_albums' : 'search.album_tracks', {
      source: resultSource(it), [artist ? 'artistId' : 'albumId']: String(it.id),
    }, {timeoutMs: 20000}, resultSource(it));
    const rows = res?.items || [];
    children.set(key, {rows: artist ? rows.filter(row => resultKind(row) === 'album') : rows});
  } catch (e) {
    children.delete(key);
    if (children === SR.children) notify(e.message || 'Could not open the result', {kind: 'problem'});
  }
  if (children === SR.children) drawSearch(app.S);
}

// ── Soulseek controls ──

function confirmSlskOnline() {
  if (slskVia() === 'mac') return confirmPrompt({
    title: 'Go online on Soulseek?',
    message: 'Connects this Mac to the Soulseek network, only through its VPN. It logs out by itself a few minutes after you stop searching, and when its downloads finish.',
    confirm: 'Go online',
    cancel: 'Cancel',
  });
  return confirmAction('soulseek.connect', {
    fallback: {
      title: 'Go online on Soulseek?',
      message: 'Connects your phone to the Soulseek network. The phone enforces the VPN check and keeps its foreground notification visible.',
      confirm: 'Go online',
      cancel: 'Cancel',
    },
  });
}

async function soulseekToggle(goOnline) {
  if (goOnline) {
    const ok = await confirmSlskOnline();
    if (!ok) return;
    try {
      const where = slskWhere();
      const st = await withTakeOver(extra => slskCall('soulseek.connect', extra, {timeoutMs: extra.takeOver ? 70000 : 25000}));
      if (!st) { drawSearch(app.S); return; }
      setSoulseekDownloads(st);
      notify('Soulseek is online ' + where);
    } catch (e) {
      notify(e.message || 'Soulseek refused connection', {kind: 'problem'});
    }
  } else {
    try {
      setSoulseekDownloads(await slskCall('soulseek.disconnect', {}, {timeoutMs: 12000}));
      notify('Soulseek disconnected');
    } catch (e) {
      notify(e.message || 'Could not disconnect Soulseek', {kind: 'problem'});
    }
  }
  drawSearch(app.S);
}

async function setStayOnline(on) {
  try {
    setSoulseekDownloads(await slskCall('soulseek.stay_online', {on}, {timeoutMs: 10000}));
    notify(on ? 'Soulseek stays online when you leave Mai-An on the phone' : 'Soulseek disconnects again when you leave Mai-An');
  } catch (e) {
    notify(e.message || 'Could not change Stay online', {kind: 'problem'});
  }
  drawSearch(app.S);
}

async function rescanShare() {
  try {
    const res = await slskCall('soulseek.share_rescan', {}, {timeoutMs: 120000});
    if (res?.soulseek) setSoulseekDownloads(res.soulseek);
    const n = (res && res.files) || 0;
    notify(n ? 'Sharing ' + n.toLocaleString() + ' file' + (n === 1 ? '' : 's') : 'Nothing to share yet: add music to the share folder on the phone');
  } catch (e) {
    notify(e.message || 'Could not rescan the share folder', {kind: 'problem'});
  }
  drawSearch(app.S);
}

async function soulseekDownloadFiles(username, files, extra = {}) {
  const res = await slskCall('soulseek.download', {username, files, ...extra}, {timeoutMs: 25000});
  if (res?.soulseek) setSoulseekDownloads(res.soulseek);
  if (!(res?.queued > 0) && !res?.jobId) throw new Error('Soulseek queued no files from ' + username + '.');
  return res;
}

function fileSpecs(file) {
  return [
    file.extension ? String(file.extension).toUpperCase() : null,
    file.bitDepth && file.sampleRate ? file.bitDepth + 'bit/' + Math.round(file.sampleRate / 1000) + 'kHz' : (file.bitRate ? file.bitRate + ' kbps' : null),
    file.lengthSeconds ? mmss(file.lengthSeconds) : null,
    size(file.size),
  ].filter(Boolean);
}

const folderName = f => String(f || '').split(/[\\/]/).filter(Boolean).pop() || f || 'Folder';

function fileRows(peer, files) {
  return files.map(f => item(f.isLossless ? 'ok' : '', 'note', f.basename || f.filename,
    [...fileSpecs(f), peer.username, peer.hasFreeUploadSlot ? 'free slot' : 'queue ' + (peer.queueLength || 0)].join(' · '),
    btn('Download', async () => {
      try {
        await soulseekDownloadFiles(peer.username, [f]);
        notify('Queued “' + (f.basename || 'file') + '” from ' + peer.username);
        drawSearch(app.S);
      } catch (e) { notify(e.message || 'Soulseek download refused', {kind: 'problem'}); }
    }, 'ghost', 'down')));
}

function setSoulseekDownloads(soulseek) {
  if (soulseek?.here) {
    SR.slskHereLatest = soulseek;
    SR.sessionSheet?.setBody(sessionControls(app.S));
    return;
  }
  receiveDownloads({...SR.downloads, soulseek});
}

function transferMessage(transfer) {
  // Older live phones used a plain diagnostic string.
  return transfer?.say || {line: transfer?.message || transfer?.status || '', tone: transfer?.state === 'failed' ? 'problem' : 'quiet'};
}

function transferFor(it, parent) {
  const group = parent?.group_id || it.group_id;
  const peers = sourceEntries(it);
  const transfers = slskSt()?.transfers || [];
  const matches = transfers.filter(transfer => !SR.dismissals.has(transfer.id) &&
    peers.some(peer => peer.username === transfer.username && filesFor(it, peer).some(file => file.filename === transfer.filename)));
  const related = matches.filter(transfer => transfer.groupId === group && transfer.searchId === SR.rowsFor);
  const candidates = related.length ? related : matches;
  return candidates.findLast(transfer => transferMessage(transfer).tone === 'working' || transferMessage(transfer).tone === 'waiting') || candidates.at(-1);
}

async function tryElse(transfer) {
  if (SR.recovery.has(transfer.id)) return;
  SR.recovery.add(transfer.id);
  try {
    const message = transferMessage(transfer);
    const confirmed = await confirmPrompt({title: message.actionLabel || 'Try someone else',
      message: `${message.line} Ask another source for ${transfer.basename || 'this file'}?`, confirm: 'Get from another source'});
    if (!confirmed) return;
    const res = await slskCall('soulseek.try_else', {transferId: transfer.id}, {timeoutMs: 25000});
    if (res?.soulseek) setSoulseekDownloads(res.soulseek);
    notify('Queued from ' + res.from);
    drawSearch(app.S);
  } catch (e) {
    notify(e.message || 'Could not find another source', {kind: 'problem'});
  } finally {
    SR.recovery.delete(transfer.id);
  }
}

function recoveryButton(transfer) {
  const message = transferMessage(transfer);
  return transfer && message.actionLabel && slskCan(app.S, 'soulseek.try_else') &&
    message.action === 'trySomeoneElse'
    ? btn(message.actionLabel, () => tryElse(transfer), 'ghost small', 'refresh') : null;
}

function openDownloads() {
  go('downloads');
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
    try { W = await slskCall('soulseek.wishlist', {}, {timeoutMs: 10000}); draw(); }
    catch (e) { sheet.setBody(notice('bad', 'alert', e.message || 'Could not load the wishlist')); }
  }
  async function add() {
    const term = input.value.trim();
    if (!term) return;
    try {
      W = await slskCall('soulseek.wishlist_add', {term}, {timeoutMs: 10000});
      input.value = '';
      draw();
      notify('Added “' + term + '” to your wishlist');
    } catch (e) { notify(e.message || 'Could not add it', {kind: 'problem'}); }
  }
  async function remove(term) {
    try { W = await slskCall('soulseek.wishlist_remove', {term}, {timeoutMs: 10000}); draw(); }
    catch (e) { notify(e.message || 'Could not remove it', {kind: 'problem'}); }
  }
  async function openHits(term) {
    sheet.setTitle('Matches for “' + term + '”');
    sheet.setActions([btn('Back', () => { sheet.setTitle('Soulseek wishlist'); sheet.setActions([btn('Close', () => sheet.close(), 'ghost')]); load(); }, 'ghost', 'undo')]);
    sheet.setBody(el('div', {class: 'empty'}, icon('search'), el('b', {}, 'Loading matches…')));
    try {
      const res = await slskCall('soulseek.wishlist_hits', {term}, {timeoutMs: 10000});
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
  return saveToWishlist(SR.q);
}

async function saveToWishlist(query) {
  const term = query.trim();
  if (!term) return;
  try {
    await slskCall('soulseek.wishlist_add', {term}, {timeoutMs: 10000});
    notify('Added “' + term + '” to your wishlist');
  } catch (e) {
    notify(e.message || 'Could not add it', {kind: 'problem'});
  }
}

// ── Results, inline branches and selection ──

function selectionToggle(it, checked) {
  SR.selecting = true;
  SR.scrolled = true;
  if (checked) SR.picked.set(resultKey(it), it);
  else SR.picked.delete(resultKey(it));
  drawSearch(app.S);
}

function endSelection() {
  SR.selecting = false;
  SR.picked.clear();
  drawSearch(app.S);
}

function availability(peer) {
  if (peer.offline || peer.online === false) return ['offline', 'Offline'];
  if (peer.free_slot) return ['free', 'Free upload slot'];
  return ['queued', 'In queue' + (peer.queue_length ? ' · ' + peer.queue_length : '')];
}

function formatBadge(it) {
  const q = it.quality || it.best_quality || it.best?.quality;
  const f = it.file || it.best?.file;
  const depth = q?.bit_depth || f?.bitDepth || it.bit_depth;
  const ext = q?.ext || f?.extension || it.extension || (it.quality_badge?.match(/FLAC|MP3|AAC|ALAC/i) || [])[0] || '';
  const lossless = q?.lossless ?? f?.isLossless ?? it.lossless ?? /^(flac|alac|wav)$/i.test(ext);
  const label = depth > 16 ? depth + '-bit' : ext.toUpperCase() || it.quality_badge;
  return label ? el('span', {class: 'search-format ' + (depth > 16 ? 'hi' : lossless ? 'lossless' : 'lossy')}, label) : null;
}

function choosePeer(it, reopen) {
  const peers = sourceEntries(it);
  const sheet = openSheet({title: 'Choose source', subtitle: resultTitle(it),
    body: el('div', {class: 'list'}, peers.map(peer => {
      const [, status] = availability(peer);
      return item('', 'user', peer.username, [status, size(peer.size || peer.file?.size)].join(' · '),
        btn(peer === sourceChoice(it) ? 'Selected' : 'Use this source', () => {
          SR.sourceChoices.set(resultKey(it), peer.username);
          sheet.close();
          drawSearch(app.S);
          reopen();
        }, 'ghost'));
    }))});
}

function resultDetails(it, parent) {
  const soulseek = resultSource(it) === 'soulseek';
  const peer = sourceChoice(it);
  const files = filesFor(it, peer);
  const duration = files.reduce((total, file) => total + (file.lengthSeconds || 0), 0) || it.duration;
  const transfer = soulseek ? transferFor(it, parent) : null;
  const {tier, device} = downloadOptions(resultSource(it));
  const branch = resultKind(it) !== 'track';
  const action = (label, symbol, run) => btn(label, run, 'ghost search-menu-row', symbol);
  const sheet = openSheet({title: branch ? 'Folder details' : 'Track details', subtitle: resultTitle(it),
    body: el('div', {class: 'stack'},
      el('div', {class: 'card'}, el('b', {}, resultTitle(it)),
        el('p', {class: 'small mute'}, [it.ui_subtitle || it.artist, it.size ? size(it.size) : null, duration ? mmss(duration) : null].filter(Boolean).join(' · ')),
        el('div', {class: 'row'}, formatBadge(it), soulseek ? el('span', {class: 'small mute'}, `${sourceEntries(it).length} source${sourceEntries(it).length === 1 ? '' : 's'} · ${peer.username}`) : null)),
      el('div', {class: 'stack search-menu'},
        previewBtn(it), action(getLabel(tier, device), 'down', () => { sheet.close(); openGet([it]); }),
        soulseek && sourceEntries(it).length > 1 ? action('Choose source…', 'user', () => { sheet.close(); choosePeer(it, () => resultDetails(it, parent)); }) : null,
        recoveryButton(transfer),
        soulseek && slskCan(app.S, 'soulseek.wishlist_add') ? action('Save to wishlist', 'list', () => saveToWishlist(resultTitle(it))) : null,
        action('Select', 'check', () => { sheet.close(); selectionToggle(it, true); })))});
}

function renderResult(it, parent = null) {
  const key = resultKey(it);
  const title = resultTitle(it);
  const soulseek = resultSource(it) === 'soulseek';
  const kind = resultKind(it);
  const branch = kind !== 'track';
  const open = branch && SR.expanded.has(key);
  const selected = SR.selecting && SR.picked.has(key);
  const peer = sourceChoice(it);
  const transfer = soulseek ? transferFor(it, parent) : null;
  const message = transferMessage(transfer);
  const progress = transfer?.state === 'transferring' ? Math.round(100 * (transfer.bytes || 0) / (transfer.size || 1)) : null;
  const [presence, presenceLabel] = availability(peer);
  const sourceCount = it.source_count || sourceEntries(it).length;
  const sourcesFact = soulseek ? `${sourceCount} ${sourceCount === 1 ? 'source' : 'sources'}` : null;
  const facts = soulseek && branch
    ? [it.ui_subtitle || it.artist, (it.num_tracks ?? it.files?.length ?? 0) + ' files', sourcesFact, it.incomplete ? 'Incomplete' : null]
    : [it.ui_subtitle || it.artist, !soulseek && it.album !== it.ui_subtitle ? it.album : null, branch ? yearOf(it) || null : null, !parent ? sourcesFact : null];
  if (soulseek && parent && it.file) facts.push(...fileSpecs(it.file).slice(-2));
  const label = el('span', {class: 'grow', style: 'min-width:0'}, el('b', {class: 'search-line search-title ell', title}, title),
    el('span', {class: 'search-line search-sub ell ' + (message.tone === 'problem' ? 'problem' : 'mute')}, message.line || facts.filter(Boolean).join(' · ')));
  const details = () => resultDetails(it, parent);
  const row = el('div', {class: ['search-result', open && 'open', selected && 'selected', message.tone === 'problem' && 'problem'].filter(Boolean).join(' '),
    'data-result': key, oncontextmenu: kind !== 'artist' ? e => { e.preventDefault(); details(); } : null},
    SR.selecting && kind !== 'artist' ? el('input', {type: 'checkbox', checked: selected, 'aria-label': 'Select ' + title, onchange: e => selectionToggle(it, e.target.checked)}) : null,
    branch ? el('button', {class: 'ghost search-toggle', 'aria-expanded': String(open), onclick: () => toggleBranch(it)},
      icon(kind === 'artist' ? 'user' : 'disc'), label, el('span', {class: 'chevron'}, icon('chev')))
      : [!SR.selecting ? formatBadge(it) || icon('note') : null, label],
    !SR.selecting ? el('div', {class: 'row search-end'},
      it.is_in_library || it.owned_badge ? el('span', {class: 'search-owned', title: it.owned_badge || 'In your library', 'aria-label': it.owned_badge || 'In your library'}, icon('check')) : null,
      soulseek ? el('span', {class: 'dot ' + presence, title: presenceLabel, role: 'img', 'aria-label': presenceLabel}) : null,
      recoveryButton(transfer),
      !branch && progress !== null ? el('button', {class: 'search-progress-ring', style: '--progress:' + Math.max(0, Math.min(progress, 100)) + '%',
        'aria-label': `Download progress, ${progress}%`, title: progress + '%', onclick: openDownloads}, icon('down')) : null,
      !branch && progress === null && message.tone !== 'problem' ? el('button', {class: 'ghost icon', title: 'Get ' + title, 'aria-label': 'Get ' + title, onclick: () => openGet([it])}, icon('down')) : null,
      kind !== 'artist' ? el('button', {class: 'ghost icon', title: 'More for ' + title, 'aria-label': 'More for ' + title, onclick: details}, icon('more')) : null) : null);
  if (!branch) return row;
  const children = open ? (soulseek ? {rows: it.files || []} : SR.children.get(key)) : null;
  const {tier, device} = downloadOptions(resultSource(it));
  return el('div', {class: 'search-branch' + (open ? ' open' : ''), 'data-branch': key}, row,
    el('div', {class: 'search-children-wrap'},
      el('div', {class: 'search-children'},
        open ? [
          children?.loading ? empty('disc', 'Loading ' + (kind === 'album' ? 'tracks' : 'albums') + '…', '') : null,
          children?.rows?.length ? children.rows.map(child => renderResult(child, it))
            : !children?.loading ? empty('disc', children ? 'No results returned' : 'Could not load this list', '') : null,
          kind === 'album' && !SR.selecting ? el('div', {class: 'search-get'}, btn(getLabel(tier, device), () => openGet([it]), 'primary small', 'down')) : null,
        ] : null)));
}

// Keyed list reconciliation (F8): unchanged rows keep their DOM node across
// state ticks so hover, focus and text selection never flicker.
function resultSignature(it) {
  const key = resultKey(it);
  const soulseek = resultSource(it) === 'soulseek';
  const kind = resultKind(it);
  const open = kind !== 'track' && SR.expanded.has(key);
  const peer = sourceChoice(it);
  const transfer = soulseek ? transferFor(it, null) : null;
  const progress = transfer?.state === 'transferring' ? Math.round(100 * (transfer.bytes || 0) / (transfer.size || 1)) : '';
  const ch = open ? (soulseek ? (it.files || []) : SR.children.get(key)) : null;
  const childSig = open
    ? (ch?.loading ? 'L' : String(ch?.rows?.length ?? (Array.isArray(ch) ? ch.length : 0)))
      + (soulseek && it.files ? ':' + it.files.map(f => {
          const ft = transferFor(f, it);
          return ft ? ft.state + ':' + (ft.bytes || 0) : '';
        }).join(',') : '')
    : '';
  return [
    key, resultTitle(it), it.source_count || 0, it.is_in_library ? 1 : 0,
    open ? 1 : 0, SR.selecting ? (SR.picked.has(key) ? 2 : 1) : 0,
    peer?.username || '', peer?.free_slot ? 1 : 0, peer?.queue_length || 0,
    transfer?.state || '', progress, childSig,
  ].join('|');
}

function syncChildren(parent, kids) {
  const flat = kids.flat().filter(Boolean);
  const keep = new Set(flat);
  for (const old of [...parent.children]) {
    if (!keep.has(old)) old.remove();
  }
  for (let i = 0; i < flat.length; i++) {
    const want = flat[i];
    if (parent.children[i] !== want) parent.insertBefore(want, parent.children[i] || null);
  }
}

function reconcileResultCard(existingCard, list, capKey) {
  const card = existingCard || el('div', {class: 'card search-list', 'data-keyed-list': capKey});
  const n = SR.showN[capKey] || SHOW_STEP;
  const shown = list.slice(0, n);
  const byKey = new Map();
  for (const node of [...card.children]) {
    if (node._rk) byKey.set(node._rk, node);
  }
  const nextNodes = [];
  for (const it of shown) {
    const k = resultKey(it);
    const sig = resultSignature(it);
    let node = byKey.get(k);
    if (!node || node._sig !== sig) {
      const fresh = renderResult(it);
      if (node && node.classList.contains('search-branch') && fresh.classList.contains('search-branch')) {
        // Keep the branch & grid wrapper in place so grid-template-rows animates (F9).
        node.firstElementChild.replaceWith(fresh.firstElementChild);
        const wrap = node.querySelector(':scope > .search-children-wrap');
        const freshChildren = fresh.querySelector(':scope > .search-children-wrap > .search-children');
        if (wrap && freshChildren) wrap.firstElementChild.replaceWith(freshChildren);
        node.classList.toggle('open', fresh.classList.contains('open'));
        node._sig = sig;
      } else {
        node = fresh;
        node._rk = k;
        node._sig = sig;
      }
    }
    nextNodes.push(node);
  }
  if (list.length > n) {
    let sentinel = card.querySelector('.search-sentinel');
    if (!sentinel || sentinel.dataset.revealKey !== capKey) {
      sentinel = el('div', {class: 'search-sentinel', 'data-reveal-key': capKey, 'aria-hidden': 'true'});
      if (revealObserver) revealObserver.observe(sentinel);
    }
    nextNodes.push(sentinel);
  }
  syncChildren(card, nextNodes);
  return card;
}

function drawSelection(rows) {
  const bar = $('searchSelection');
  bar.hidden = !SR.selecting;
  bar.classList.toggle('show', SR.selecting);
  if (!SR.selecting) return;
  const all = rows.filter(it => resultKind(it) !== 'artist');
  const get = btn('Get selected', () => openGet([...SR.picked.values()], queued => {
    for (const it of queued) SR.picked.delete(resultKey(it));
    if (!SR.picked.size) endSelection();
  }), 'primary small', 'down');
  get.disabled = !SR.picked.size;
  fill(bar, el('button', {class: 'ghost icon', title: 'Cancel selection', 'aria-label': 'Cancel selection', onclick: endSelection}, icon('x')),
    el('b', {role: 'status'}, SR.picked.size + ' selected'),
    btn('Select all', () => { for (const it of all) SR.picked.set(resultKey(it), it); drawSearch(app.S); }, 'ghost small'), get);
}

// ── Refine bar (static controls, so typing in the filter never loses focus) ──

function syncRefineBar() {
  const src = SR.source;
  const slsk = src === 'soulseek';
  const show = external(src) && !!SR.q.trim() && !!(SR.rowsFor || SR.searchId);
  $('searchActions').hidden = !show;
  $('searchViewBar').hidden = !show;
  $('searchRefine').hidden = !show || !SR.filtersOpen;
  if (!show) return;
  const r = rf();
  if (SR.sortFor !== src) {
    SR.sortFor = src;
    $('searchSort').replaceChildren(...SORTS[slsk ? 'soulseek' : 'online'].map(([v, l]) => el('option', {value: v}, l)));
  }
  $('searchSort').value = r.sort;
  $('searchOwnedWrap').hidden = false;
  $('searchHideOwned').checked = !!r.hideOwned;
  $('searchMediaType').hidden = slsk;
  for (const id of ['slskView', 'slskFormat', 'slskMinBr', 'slskLosslessWrap', 'slskFreeWrap']) $(id).hidden = !slsk;
  const viewBar = $(slsk ? 'slskView' : 'searchMediaType');
  for (const control of viewBar.children) {
    const active = control.dataset.v === rowsView();
    control.classList.toggle('on', active);
    control.setAttribute('aria-pressed', String(active));
  }
  if (slsk) {
    $('slskFormat').value = r.format || '';
    $('slskMinBr').value = String(r.minBr || 0);
    $('slskLossless').checked = !!r.lossless;
    $('slskFree').checked = !!r.freeSlot;
  }
  $('searchSelect').hidden = !currentRows()?.shown;
  $('searchSelect').textContent = SR.selecting ? 'Done selecting' : 'Select';
  $('searchFilters').setAttribute('aria-expanded', String(SR.filtersOpen));
  $('searchFilterCount').textContent = filterCount() || '';
  $('searchRefineClear').hidden = !filterCount();
}

function clearRefine() {
  const r = rf();
  SR.filterText = '';
  $('searchFilter').value = '';
  Object.assign(r, {sort: 'relevance', hideOwned: false, lossless: false, freeSlot: false, format: '', minBr: 0});
  saveRf();
  refreshRows();
}

function progressBanner(text, onStop, fraction) {
  return el('div', {class: 'search-banner'},
    onStop ? el('div', {class: 'bar ' + (fraction == null ? 'indet' : ''), 'aria-hidden': 'true'},
      el('i', {style: fraction == null ? null : 'width:' + Math.round(fraction * 100) + '%'})) : null,
    el('div', {class: 'row between'}, el('span', {class: 'small mute', role: 'status'}, text),
      onStop ? btn('Stop', onStop, 'ghost small') : null));
}

function drawProgress() {
  const progress = $('searchProgress');
  const children = [];
  const rows = currentRows();
  const responses = rows?.responses || 0;
  const files = rows?.files || 0;
  const people = `${responses} ${responses === 1 ? 'person' : 'people'}`;
  if (SR.searchId) {
    const text = SR.source === 'soulseek'
      ? `Asking Soulseek… ${people}, ${files} ${files === 1 ? 'file' : 'files'}` : SR.onlineStage;
    children.push(progressBanner(text, stopSearch));
  } else if (SR.source === 'soulseek' && SR.finished && rows) {
    children.push(progressBanner(`Done — ${people} answered`));
  }
  if (PV.key) {
    const time = Math.min(PV.audio?.currentTime || 0, PV.cap);
    children.push(progressBanner(PV.state === 'playing' ? `Previewing ${PV.title} · ${mmss(time)} / ${mmss(PV.cap)}` : `Loading preview · ${PV.title}`,
      () => stopPreview(), PV.state === 'playing' ? time / PV.cap : null));
  }
  progress.hidden = !children.length || !SR.q.trim();
  fill(progress, children);
}

function capsuleProgress(activeJobs) {
  const cur = (SR.downloads?.jobs || []).find(j => j.state === 'downloading' && typeof j.percent === 'number' && j.percent >= 0);
  if (cur) return Math.max(0, Math.min(100, Math.round(cur.percent)));
  const tr = (slskSt()?.transfers || []).filter(t => t.state === 'transferring' && t.size > 0);
  if (tr.length) {
    const avg = tr.reduce((a, t) => a + Math.min(1, (t.bytes || 0) / t.size), 0) / tr.length;
    return Math.round(avg * 100);
  }
  const rem = activeJobs.filter(j => j.phase === 'transferring' && j.items?.length);
  if (rem.length) {
    let done = 0, total = 0;
    for (const j of rem) {
      total += j.items.length;
      done += (j.progress?.items || []).filter(i => i.state === 'done').length;
    }
    if (total > 0) return Math.round((done / total) * 100);
  }
  return null;
}

function ensureCapsuleDom(bar) {
  if (SR.capDom && SR.capDom.bar === bar && bar.contains(SR.capDom.leftBtn)) return SR.capDom;
  const dot = el('span', {class: 'cap-dot'});
  const nameEl = el('span', {});
  const stateEl = el('span', {class: 'mute', style: 'font-weight:500'});
  const cueEl = el('span', {class: 'cap-cue'}, icon('down'));
  const leftBtn = el('button', {class: 'ghost cap-half', type: 'button'}, dot, nameEl, stateEl, cueEl);
  const rightIcon = el('span', {class: 'cap-ico'});
  const rightNum = el('span', {class: 'cap-num'});
  const rightBtn = el('button', {class: 'ghost cap-half', type: 'button'}, rightIcon, rightNum);
  const rightWrap = el('div', {class: 'cap-right-wrap'},
    el('div', {class: 'cap-right-inner'},
      el('span', {class: 'cap-div', 'aria-hidden': 'true'}),
      rightBtn));
  fill(bar, leftBtn, rightWrap);
  SR.capDom = {bar, dot, nameEl, stateEl, cueEl, leftBtn, rightIcon, rightNum, rightBtn, rightWrap, lastIcon: ''};
  return SR.capDom;
}

function drawActivity(s, show) {
  const bar = $('searchActivity');
  const src = SR.source;
  const jobs = addressedJobs();
  const localIds = new Set(jobs.map(job => job.jobId));
  const activeJobs = jobs.filter(addressedActive);
  const failures = [...jobs, ...(slskSt()?.transfers || []), ...(SR.downloads?.jobs || []).filter(job => !localIds.has(job.jobId))]
    .filter(it => !SR.dismissals.has(it.id) && transferMessage(it).tone === 'problem').length;
  const active = activeJobs.length + (SR.downloads?.activeCount || 0) + (slskSt()?.activeCount || 0) + (slskSt()?.waitingCount || 0);

  if (SR.capPrevActive > 0 && active === 0 && failures <= SR.capSeenFailures) {
    if (SR.capDoneTimer) clearTimeout(SR.capDoneTimer);
    SR.capJustDone = true;
    SR.capDoneTimer = setTimeout(() => {
      SR.capJustDone = false;
      SR.capDoneTimer = null;
      if (app.S) drawActivity(app.S, external(SR.source) || addressedJobs().length);
    }, 3000);
  } else if (active > 0 && SR.capJustDone) {
    if (SR.capDoneTimer) { clearTimeout(SR.capDoneTimer); SR.capDoneTimer = null; }
    SR.capJustDone = false;
  }
  SR.capPrevActive = active;

  const unseenFailed = Math.max(0, failures - SR.capSeenFailures);
  const rightMode = active > 0 ? 'active' : unseenFailed > 0 ? 'failed' : SR.capJustDone ? 'done' : 'hidden';
  const showRight = rightMode !== 'hidden';
  const visible = external(src) || showRight || show;
  bar.hidden = !visible;
  if (!visible) return;

  const isSlsk = src === 'soulseek';
  const dotColor = SOURCES[isSlsk ? 'soulseek' : (external(src) ? src : 'qobuz')].color || 'var(--accent)';
  const leftName = isSlsk ? 'Soulseek' : SOURCES[external(src) ? src : 'qobuz'].name;
  const leftState = isSlsk
    ? (slskSt()?.connected ? 'Online' + (slskVia() === 'mac' ? ' here' : ' via phone') : 'Offline')
    : (vpnBlocks(src) && SR.vpn !== null ? 'VPN off' : 'Ready');

  const dom = ensureCapsuleDom(bar);
  const openDl = () => {
    SR.capSeenFailures = failures;
    if (SR.capDoneTimer) { clearTimeout(SR.capDoneTimer); SR.capDoneTimer = null; }
    SR.capJustDone = false;
    go('downloads');
  };
  dom.dot.style.background = dotColor;
  dom.nameEl.textContent = leftName;
  dom.stateEl.textContent = '· ' + leftState;
  dom.cueEl.hidden = isSlsk || showRight;
  dom.leftBtn.onclick = () => isSlsk ? openSession(s) : openDl();

  const pct = rightMode === 'active' ? capsuleProgress(activeJobs) : null;
  const rightText = rightMode === 'active'
    ? (pct !== null ? `${active} · ${pct}%` : String(active))
    : rightMode === 'done'
    ? 'Done'
    : rightMode === 'failed'
    ? `${unseenFailed} failed`
    : '';
  const iconName = rightMode === 'failed' ? 'alert' : rightMode === 'done' ? 'check' : 'down';
  if (dom.lastIcon !== iconName) {
    dom.lastIcon = iconName;
    fill(dom.rightIcon, icon(iconName));
  }
  dom.rightNum.textContent = rightText;
  dom.rightBtn.className = 'ghost cap-half' + (rightMode === 'failed' ? ' bad' : rightMode === 'done' ? ' ok' : '');
  dom.rightBtn.onclick = openDl;
  dom.rightWrap.classList.toggle('on', showRight);
}

// ── Drawing ──

function drawSearch(s) {
  const src = SR.source;
  const searching = !!SR.searchId;

  // Update controls bar visibility
  const onlineLanding = (src === 'qobuz' || src === 'deezer') && !SR.rowsFor && !SR.searchId;
  $('searchQuality').hidden = !onlineLanding;
  $('searchLandingType').hidden = !onlineLanding;
  $('searchLandingType').value = SR.mediaFilter;
  $('searchGo').hidden = src === 'local' || searching;
  $('searchGo').disabled = vpnBlocks(src) && SR.vpn !== null;
  $('searchQ').placeholder = src === 'local'
    ? 'Search your library…'
    : 'Search ' + SOURCES[src].name + ((src === 'soulseek' ? slskVia() : onlineVia(src)) === 'mac' ? '…' : ' through the phone…');
  syncRefineBar();
  const data = currentRows();
  const rows = visibleRows(data);
  const engaged = external(src) && !!SR.q.trim() && !!(SR.rowsFor || SR.searchId || SR.onlineError);
  const hiddenByFilters = engaged && data && rows.length > 0 ? Math.max(0, (data.total || 0) - (data.shown ?? rows.length)) : 0;
  const hiddenBar = $('searchHidden');
  hiddenBar.hidden = !hiddenByFilters;
  if (hiddenByFilters) {
    fill(hiddenBar,
      el('button', {class: 'ghost small', type: 'button', onclick: () => { SR.filtersOpen = true; syncRefineBar(); }},
        'Filters hide ' + hiddenByFilters.toLocaleString()),
      el('span', {class: 'mute'}, '·'),
      el('button', {class: 'ghost small', type: 'button', onclick: clearRefine}, 'Clear'));
  }
  drawProgress();
  drawSelection(engaged ? rows : []);
  drawActivity(s, engaged || addressedJobs().length);

  // Local mirror search
  if (src === 'local') {
    if (!s || !s.library || !s.library.known) {
      fill('searchBody', el('div', {class: 'card'}, empty('search', 'Library mirror is empty', 'Connect the phone once so this computer copies its catalogue.')), landingCards());
      return;
    }
    if (!SR.q.trim()) {
      syncChildren($('searchBody'), landingCards());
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
      el('div', {class: 'list search-local-list'}, capped(SR.localRows, 'local', (t, i) =>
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

function resultEmpty(symbol, title, text, action) {
  return el('div', {class: 'card search-empty'}, empty(symbol, title, text),
    action ? el('div', {class: 'row', style: 'justify-content:center'}, action) : null);
}

function filteredEmpty() {
  return resultEmpty('sliders', 'No results match these filters.', 'Clear the filters to see the original matches.',
    btn('Clear filters', clearRefine, 'primary small'));
}

function drawOnline(s, src, searching) {
  if (!onlineCan(s, 'search.online', src)) {
    fill('searchBody', onHere().available
      ? resultEmpty('lock', 'Add the ' + SOURCES[src].name + ' login',
          'Add it once in Settings → Logins and every device in the household can use it. Or connect a phone that has it.',
          btn('Open Logins', () => { location.hash = '#settings'; setTimeout(() => document.querySelector('[data-block="logins"]')?.scrollIntoView({block: 'start'}), 120); }, 'primary small'))
      : el('div', {class: 'card'}, phoneAway(s, 'Phone is offline', 'Connect the phone (or turn on Stay reachable) to search ' + src + ' and queue downloads.', 'search')));
    return;
  }
  const kids = [];
  if (vpnBlocks(src) && SR.vpn && !SR.onlineError) kids.push(notice('bad', 'lock', vpnLine(src)[0]));
  if (SR.onlineError) kids.push(notice('bad', 'alert', SR.onlineError));
  if (SR.rowsFor && !slskCan(s, 'search.rows')) kids.push(updatePhoneNotice());
  const data = currentRows();
  const visible = visibleRows(data);
  const sourceName = SOURCES[src].name;
  if (!SR.q.trim()) {
    kids.push(el('div', {class: 'card'}, empty('search', 'Search ' + sourceName,
      'Press Enter or click Search. Downloads show on Transfers.')), ...landingCards());
  } else if (data?.total && !visible.length) {
    kids.push(filteredEmpty());
  } else if (data && !visible.length && !searching && !SR.onlineError) {
    kids.push(resultEmpty('search', 'No results on ' + sourceName, 'Try another query or check the login in Settings → Logins.'));
  }
  if (visible.length) {
    const capKey = 'online:' + rowsView();
    const existing = $('searchBody').querySelector(`[data-keyed-list="${capKey}"]`);
    kids.push(reconcileResultCard(existing, visible, capKey));
  }
  if (data && SR.onlineMore) {
    const more = btn(SR.onlineLoadingMore ? 'Loading…' : 'More from ' + sourceName, loadMoreOnline, 'ghost', 'down');
    more.disabled = SR.onlineLoadingMore;
    kids.push(el('div', {class: 'row', style: 'justify-content:center;padding:10px'}, more));
  }
  syncChildren($('searchBody'), kids);
}

function sessionControls(s) {
  const st = slskSt() || {phase: 'offline', connected: false, enabled: false};
  const phaseTone = st.phase === 'online' ? 'acc' : st.phase === 'draining' || st.phase === 'connecting' ? 'warn' : '';
  const mac = slskVia() === 'mac';
  const phaseLabel = {
    online: 'Soulseek is online ' + (mac ? 'on this Mac, through its VPN' : 'through your phone VPN'),
    connecting: 'Connecting to Soulseek ' + (mac ? 'on this Mac…' : 'through your phone VPN…'),
    draining: 'Soulseek is draining active downloads before going offline',
    offline: mac ? 'Soulseek is offline on this Mac' : st.enabled ? 'Soulseek is offline' : 'Soulseek is turned off in Phone Settings',
  }[st.phase] || 'Soulseek: ' + st.phase;
  const wishLabel = 'Wishlist' + (st.wishlistNewHits ? ' (' + st.wishlistNewHits + ' new)' : st.wishlistCount ? ' (' + st.wishlistCount + ')' : '');
  const shareLine = st.shareScanning ? 'Scanning the share folder…'
    : st.shareFiles != null ? 'Sharing ' + st.shareFiles.toLocaleString() + ' file' + (st.shareFiles === 1 ? '' : 's') + '.' : '';
  return [notice(phaseTone, st.connected ? 'wave' : 'lock',
    el('div', {}, el('b', {}, phaseLabel),
      el('div', {class: 'tiny mute'}, st.note || (mac
        ? (st.enabled === false ? 'Add the Soulseek login in Settings → Logins. ' : '') + 'Online only while you search or a download runs; it logs out by itself.'
        : 'The phone enforces the VPN check and keeps its foreground notification visible while online. Peer chat stays on the phone.')),
      shareLine ? el('div', {class: 'tiny mute'}, shareLine) : null),
    slskCan(s, 'soulseek.wishlist') ? btn(wishLabel, openWishlist, 'ghost', 'list') : null,
    btn('Downloads', () => { SR.sessionSheet?.close(); go('downloads'); }, 'ghost', 'down'),
    slskCan(s, 'soulseek.share_rescan') ? btn(st.shareScanning ? 'Scanning…' : 'Rescan share', rescanShare, 'ghost', 'refresh') : null,
    st.connected ? btn('Go offline', () => soulseekToggle(false), 'danger') : btn('Go online', () => soulseekToggle(true), 'primary')),
  st.connected && slskCan(s, 'soulseek.stay_online') ? el('div', {class: 'card', style: 'margin-top:12px'},
    el('label', {class: 'row between', style: 'gap:12px;cursor:pointer'},
      el('div', {}, el('b', {class: 'small'}, 'Stay online when I leave'),
        el('div', {class: 'tiny mute'}, st.stayOnline && st.stayOnlineUntilMs
          ? 'On until ' + new Date(st.stayOnlineUntilMs).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'}) + '. The phone reminds you every 15 minutes.'
          : 'Off: leaving Mai-An on the phone disconnects as soon as the files that are moving finish.')),
      el('span', {class: 'switch'}, el('input', {type: 'checkbox', checked: !!st.stayOnline, onchange: e => setStayOnline(e.target.checked)}), el('span', {})))) : null];
}

function openSession(s) {
  SR.sessionSheet = openSheet({title: 'Soulseek', body: sessionControls(s), onClose: () => { SR.sessionSheet = null; }});
}

function drawSoulseek(s, searching) {
  if (!slskCan(s, 'soulseek.state')) {
    const why = slskHere().unavailable;
    fill('searchBody', el('div', {class: 'card'}, phoneAway(s, 'Phone is offline', (why ? why + ' ' : '') + 'Connect the phone to control Soulseek and search peers.', 'search')));
    return;
  }
  if (!SR.q.trim()) {
    fill('searchBody', ...sessionControls(s), el('div', {class: 'card', style: 'margin-top:12px'},
      empty('search', 'Search the Soulseek network', 'Type an artist, album, or track and press Enter. Results stream live from peers.')));
    return;
  }
  const data = currentRows();
  const rows = visibleRows(data);
  const kids = [];
  if (SR.onlineError) kids.push(notice('bad', 'alert', SR.onlineError));
  if (SR.rowsFor && !slskCan(s, 'search.rows')) kids.push(updatePhoneNotice());
  if (SR.better && data) {
    kids.push(el('div', {class: 'card row between search-better'}, el('strong', {class: 'row'}, icon('spark'),
      `${SR.better} better ${SR.better === 1 ? 'match' : 'matches'}`), btn('Show', showBetter, 'ghost small')));
  }
  if (rows.length) {
    const capKey = rowsView();
    const existing = $('searchBody').querySelector(`[data-keyed-list="${capKey}"]`);
    kids.push(reconcileResultCard(existing, rows, capKey));
  }
  else if (data?.total) kids.push(filteredEmpty());
  else if (!searching && !SR.onlineError && slskCan(s, 'search.rows')) {
    if (SR.finished || data) kids.push(resultEmpty('search', `Nobody shared anything matching “${SR.q.trim()}”.`,
      'Try fewer words, or leave out the year or format.', slskCan(s, 'soulseek.wishlist_add') ? btn('Save to wishlist', addCurrentToWishlist, 'primary small', 'list') : null));
    else if (!slskSt()?.connected) kids.push(resultEmpty('lock', 'Soulseek is offline', slskVia() === 'mac' ? 'Go online to search from this Mac, through its VPN.' : 'Connect through the phone’s VPN to search.',
      btn('Go online', () => soulseekToggle(true), 'primary small')));
  }
  syncChildren($('searchBody'), kids);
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
      stopActiveSearch();
      SR.rows = null;
      SR.rowsFor = null;
      SR.onlineError = null;
      SR.onlineStage = '';
      resetResultView();
      wantLanding();
      drawSearch(app.S);
    }
  });
  initRecent();
  $('searchGo').addEventListener('click', submitSearch);
  $('searchLandingType').addEventListener('change', e => { SR.mediaFilter = e.target.value; });
  $('searchMediaType').addEventListener('click', e => {
    const view = e.target.closest('[data-v]')?.dataset.v;
    if (!view || view === SR.mediaFilter) return;
    SR.mediaFilter = view;
    refreshRows();
  });
  $('searchQuality').addEventListener('change', e => {
    SR.selectedTier = e.target.value;
  });

  // Refine bar
  const redraw = () => { saveRf(); refreshRows(); };
  $('searchFilters').addEventListener('click', () => {
    SR.filtersOpen = !SR.filtersOpen;
    syncRefineBar();
    if (SR.filtersOpen) $('searchFilter').focus();
  });
  $('searchSettings').addEventListener('click', () => go('settings/downloads'));
  $('searchSort').addEventListener('change', e => { rf().sort = e.target.value; redraw(); });
  $('searchFilter').addEventListener('input', e => {
    SR.filterText = e.target.value;
    clearTimeout(filterTimer);
    filterTimer = setTimeout(refreshRows, 200);
  });
  $('searchHideOwned').addEventListener('change', e => { rf().hideOwned = e.target.checked; redraw(); });
  $('slskView').addEventListener('click', e => {
    const v = e.target.closest('[data-v]')?.dataset.v;
    if (!v || v === RF.soulseek.view) return;
    RF.soulseek.view = v;
    redraw();
  });
  $('slskFormat').addEventListener('change', e => { RF.soulseek.format = e.target.value; redraw(); });
  $('slskMinBr').addEventListener('change', e => { RF.soulseek.minBr = +e.target.value || 0; redraw(); });
  $('slskLossless').addEventListener('change', e => { RF.soulseek.lossless = e.target.checked; redraw(); });
  $('slskFree').addEventListener('change', e => { RF.soulseek.freeSlot = e.target.checked; redraw(); });
  $('searchSelect').addEventListener('click', () => {
    if (SR.selecting) { endSelection(); return; }
    SR.selecting = true;
    SR.scrolled = true;
    if (app.S) drawSearch(app.S);
  });
  $('searchRefineClear').addEventListener('click', clearRefine);
  window.addEventListener('scroll', () => {
    if (document.body.dataset.page === 'search' && SR.source === 'soulseek' && SR.searchId) SR.scrolled = true;
  }, {passive: true});
}
''';
