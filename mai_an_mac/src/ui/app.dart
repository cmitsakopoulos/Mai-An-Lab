/// Application entry point: wires pages, routing, drag-and-drop, and SSE (`/js/app.js`).
const uiAppJs = r'''
import {app} from '/js/state.js';
import {
  $, post, go, el, icon, openMenu, closeMenu, popper, showPop, notify, getMenuOpen,
  liveClient, viaOf, transportOf, batteryBadge, linked, healthWarnings, H_, remote, ago, agoMs, compact,
  FUEL_SVG, fillingWords,
} from '/js/core.js';
import {createEventStream, clearConfirmCache} from '/js/rpc.js';
import {fromPhone, friendWake, partyWake} from '/js/macplayer.js';
import {hasOpenOverlay} from '/js/components.js';
import {openOmni, closeOmni, omniOpen, mountOmni} from '/js/omni.js';
import {renderHome, initHome} from '/js/pages/home.js';
import {renderWelcome} from '/js/pages/welcome.js';
import {renderSystem, renderReportsSeen, initDevices, updateState, CORE_SVCS, SYS_TAB} from '/js/pages/devices.js';
import {initPhone} from '/js/pages/phone.js';
import {renderLibrary, setFilter, libSearch, paintNowRow, libPlayFrom, initLibrary} from '/js/pages/library.js';
import {renderMetadata, initMetadata} from '/js/pages/metadata.js';
import {renderLibraryFiles} from '/js/library_files.js';
import {initListening} from '/js/pages/listening.js';
import {addToPlaylist, newPlaylistPop, smartPop, op, initPlaylists} from '/js/pages/playlists.js';
import {leaveAssistant, initAssistant} from '/js/pages/assistant.js';
import {renderSearch, leaveSearch, searchOnline, initSearch} from '/js/pages/search.js';
import {searchLibrary, leaveHomeSearch, drawHomeSearch, initHomeSearch} from '/js/pages/home_search.js';
import {newState, followPhone, drawDownloadsButtons, slskSt} from '/js/soulseek.js';
import {renderDownloads, initDownloads} from '/js/pages/downloads.js';
import {renderAudio, leaveAudio, initAudio} from '/js/pages/audio.js';
import {handleFiles, initSend} from '/js/send.js';
import {chooseApk, initUpdates} from '/js/pages/updates.js';
import {renderSettings, initSettings} from '/js/pages/settings.js';
import {applyShared, settle} from '/js/across.js';
import {initSlide} from '/js/slide.js';
import {initSelect} from '/js/select.js';
import {renderTogether} from '/js/pages/together.js';
import {
  renderMini, renderQueue, drawNP, openQueue, closeQueue, queueWhy, queueItems,
  playFromItem, playPaths, enqueue, canDo, startRadio, initPlayer, nowCmd,
} from '/js/player.js';

const PAGE_TITLES = {
  home: 'Home', search: 'Search', library: 'Library', hub: 'Hub', downloads: 'Downloads', tools: 'Tools',
  audio: 'Audio & DSP', settings: 'Settings',
};

// The menu: Playlists and Metadata (with To review) open from Library;
// Updates, Diagnostics and Sound from Settings (PLACES); what moves between devices is in Downloads; the household network, Messages and
// Jarvis (one of the chats, 5.3 fixes H4) on the Hub.
const PAGES = {
  home: s => {
    newState();
    followPhone(!!(slskSt()?.connected || ['connecting', 'draining'].includes(slskSt()?.phase)));
    renderHome(s);
    drawHomeSearch(s);
  },
  search: s => { newState(); followPhone(true); renderSearch(s); },
  library: renderLibrary,
  hub: renderTogether,
  downloads: renderDownloads,
  tools: renderTools,
  audio: renderAudio,
  settings: renderSettings,
};

// ── Places one step in, and the menu's pins (5.3) ──
// The menu holds the four pages everybody uses. These open from where they
// belong; whoever uses one a lot pins it to the menu, on this computer.
const PLACES = {
  metadata: {title: 'Metadata', ic: 'file', to: 'tools/metadata', from: ['Library', 'library'], nav: 'library'},
  review: {title: 'To review', to: 'tools/review', from: ['Metadata', 'tools/metadata'], nav: 'library', pin: 'metadata'},
  audio: {title: 'Audio & DSP', ic: 'sliders', to: 'audio', from: ['Settings', 'settings'], nav: 'settings'},
  updates: {title: 'Updates', ic: 'up', to: 'tools/updates', from: ['Settings', 'settings/updates'], nav: 'settings'},
  diagnostics: {title: 'Diagnostics', ic: 'list', to: 'tools/diagnostics', from: ['Settings', 'settings/advanced'], nav: 'settings'},
};
const PINS_KEY = 'maian.pins';
let pins = [];
try { pins = (JSON.parse(localStorage.getItem(PINS_KEY)) || []).filter(k => PLACES[k] && PLACES[k].ic); } catch (_) {}

/// The key in PLACES of what is open, or null on one of the menu's pages.
function placeNow() {
  const p = document.body.dataset.page;
  return p === 'audio' ? 'audio' : p !== 'tools' ? null : toolsView === 'review' ? 'review' : SYS_TAB[toolsView] || 'metadata';
}
function togglePin(k) {
  k = PLACES[k] && (PLACES[k].pin || k);
  if (!k) return;
  pins = pins.includes(k) ? pins.filter(x => x !== k) : [...pins, k];
  try { localStorage.setItem(PINS_KEY, JSON.stringify(pins)); } catch (_) {}
  drawPins();
}
function drawPins() {
  $('navPins').replaceChildren(...pins.map(k => {
    const P = PLACES[k];
    return el('a', {href: '#' + P.to, 'data-pin': k, title: P.title + ' · right-click to unpin', 'aria-label': P.title,
      oncontextmenu: e => { e.preventDefault(); openMenu(e.currentTarget, [{label: 'Unpin from the menu', icon: 'x', run: () => togglePin(k)}], {x: e.clientX, y: e.clientY}); }},
      icon(P.ic), el('span', {class: 'l'}, P.title), el('span', {class: 'count'}));
  }));
  paintPlace();
  if (app.S) paintToolsBadge(app.S);
}
/// The title, the way back, the pin, and what is lit in the menu.
function paintPlace() {
  const p = document.body.dataset.page, k = placeNow(), P = PLACES[k], pin = P && (P.pin || k), pinned = pins.includes(pin);
  $('pageTitle').textContent = P ? P.title : PAGE_TITLES[p] || 'Mai An';
  const c = $('crumb'), b = $('pinBtn');
  c.hidden = !P;
  if (P && c.dataset.k !== k) { c.dataset.k = k; c.href = '#' + P.from[1]; c.title = 'Back to ' + P.from[0]; c.replaceChildren(icon('left'), P.from[0]); }
  b.hidden = !P || !!P.pin;
  b.setAttribute('aria-pressed', String(!!pinned));
  b.textContent = pinned ? 'Unpin' : 'Pin to menu';
  b.title = pinned ? 'Take it out of the menu' : 'Keep ' + (P ? P.title : '') + ' in the menu at the top';
  const lit = P ? P.nav : p;
  for (const a of document.querySelectorAll('nav.menu a[data-page]')) a.classList.toggle('on', a.dataset.page === lit && !(P && pinned));
  for (const a of document.querySelectorAll('nav.menu a[data-pin]')) a.classList.toggle('on', !!P && a.dataset.pin === pin);
}

let toolsView = 'metadata', toolsSub = '';
function renderTools(s) {
  if (app.sub && app.sub !== toolsSub) {
    toolsSub = app.sub;
    // Jarvis moved to Messages (5.3 fixes H4): old links still land there.
    if (toolsSub === 'jarvis') { go('hub/jarvis'); return; }
    if (['metadata', 'review'].includes(toolsSub) || SYS_TAB[toolsSub]) toolsView = toolsSub;
  }
  document.body.dataset.toolsView = toolsView;
  paintPlace();
  $('libMeta').hidden = toolsView !== 'metadata';
  // Metadata's views sit in the tab row (5.3 fixes T2); the tabs need no
  // description line (T4).
  $('metaViews').hidden = toolsView !== 'metadata';
  paintToReview();
  $('libReview').hidden = toolsView !== 'review';
  // Every tab fits the window: only the lists inside scroll (T1, T4).
  document.body.classList.add('tools-fit');
  wireFitTools();
  renderSystem(s, toolsView);
  // Sized once the open panel shows, and again after layout settles.
  fitTools();
  requestAnimationFrame(fitTools);
  setTimeout(fitTools, 120);
  if (SYS_TAB[toolsView]) return;
  renderLibraryFiles(s, {phone: toolsView === 'review'});
  if (toolsView === 'metadata') renderMetadata(s);
}
/// "To review · n" beside the tabs on Metadata, when anything waits.
function paintToReview() {
  const b = $('toReview');
  if (!b) return;
  const n = app.reviewN || 0;
  b.hidden = toolsView !== 'metadata' || !n;
  const t = 'To review · ' + compact(n);
  if (n && b.textContent !== t) b.textContent = t;
}
/// The open Tools tab reaches from under its bar to just above the mini
/// player (or the window's bottom) on a window big enough (ui_style's
/// tools-fit query); otherwise it scrolls as a page.
const TOOLS_FIT = '(min-width:1041px) and (min-height:620px)';
let fitToolsWired = false;
function wireFitTools() {
  if (fitToolsWired) return;
  fitToolsWired = true;
  addEventListener('resize', fitTools);
  if ($('mini') && window.ResizeObserver) new ResizeObserver(fitTools).observe($('mini'));
}
function fitBoxes() {
  return [$('libMeta'), $('libReview'), ...document.querySelectorAll('.page[data-page="tools"] .dev-panel')].filter(Boolean);
}
function fitTools() {
  const boxes = fitBoxes();
  const on = document.body.dataset.page === 'tools' && matchMedia(TOOLS_FIT).matches;
  // The page itself doesn't scroll while it fits: drop a scroll left over
  // from another page (overflow:hidden still keeps it).
  if (on && scrollY) scrollTo(0, 0);
  for (const box of boxes) {
    if (!on || box.hidden) { box.style.height = ''; continue; }
    const top = box.getBoundingClientRect().top + scrollY;
    const mini = $('mini');
    const bottom = mini && !mini.hidden && mini.offsetHeight ? mini.getBoundingClientRect().top - 12 : innerHeight - 12;
    box.style.height = Math.max(420, Math.floor(bottom - top)) + 'px';
  }
}
function initTools() {
  $('toReview')?.addEventListener('click', () => go('tools/review'));
  $('libOpenMeta').addEventListener('click', () => go('tools/metadata'));
  $('miniSound').addEventListener('click', () => go('audio'));
  $('pinBtn').addEventListener('click', () => togglePin(placeNow()));
  drawPins();
}

// Number keys and g-chords.
const PAGE_KEYS = {
  1: 'home', 2: 'library', 3: 'hub', 4: 'downloads', 5: 'hub/jarvis',
  6: 'audio', 7: 'tools/metadata', 8: 'home/listening', 9: 'hub', 0: 'downloads', ',': 'settings',
};
const G_CHORDS = {
  h: 'home', l: 'library', s: 'search', d: 'downloads', p: 'library/playlists', j: 'hub/jarvis',
  a: 'audio', m: 'tools/metadata', r: 'tools/review', y: 'home/listening', n: 'hub', b: 'hub', f: 'hub/friends', c: 'hub/messages', u: 'tools/updates', t: 'downloads', e: 'tools/diagnostics', ',': 'settings',
};

// Old and friendly names: '#updates' still lands on its section, and the
// folded pages' old links ('#transfers', '#metadata', '#playlists', '#jarvis') too.
const MOVED = ['transfers', 'received'];
const ALIAS = {
  transfers: 'downloads', music: 'downloads', received: 'downloads',
  playlists: 'library/playlists',
  metadata: 'tools/metadata', tags: 'tools/metadata',
  review: 'tools/review', inbox: 'tools/review',
  jarvis: 'hub/jarvis', assistant: 'hub/jarvis', ai: 'hub/jarvis',
  listening: 'home/listening', stats: 'home/listening',
  overview: 'home', sound: 'audio', dsp: 'audio', eq: 'audio', soulseek: 'search',
  phone: 'hub/health', health: 'hub/health', care: 'hub/care', offload: 'hub/offload',
  updates: 'tools/updates', app: 'tools/updates', diagnostics: 'tools/diagnostics',
  reports: 'tools/reports', activity: 'tools/activity', log: 'tools/log',
  household: 'hub',
  together: 'hub', friends: 'hub/friends', party: 'hub/party', chats: 'hub/messages', chat: 'hub/messages', messages: 'hub/messages',
};

let wasLiveUp = false;
let whoSig = '';
let transIconSig = '';
let batSig = '';
const sideSig = {};

function setAttr(el, prop, val) {
  if (el && el[prop] !== val) el[prop] = val;
}

function connectedSummary(s) {
  const phones = (s.clients || []).filter(c => c.ago < 45);
  const computers = ((s.household && s.household.computers) || []).filter(c => !c.error && c.synced && Date.now() - c.synced < 11 * 60e3);
  return {phones, computers, total: phones.length + computers.length};
}

function movingWords(s, phone) {
  const o = s.offload, i = s.incoming;
  if (i) return 'Receiving ' + i.name;
  if (o && o.active) return 'Analysing ' + o.done + ' of ' + o.total + ' for ' + phone;
  if (s.prep) return 'Preparing ' + s.prep.done + ' of ' + s.prep.total + ' for ' + phone;
  const sending = (s.pending || []).filter(t => { const p = s.streaming && s.streaming[t.id]; return p && !p.done; }).length;
  if (sending) return 'Sending ' + sending + (sending === 1 ? ' song' : ' songs') + ' to ' + phone;
  return '';
}

function renderWho(s) {
  const live = app.live, h = H_();
  const {phones, computers, total} = connectedSummary(s);
  const waking = !live && !!(s.wake && s.wake.waking);
  const peerOnly = !live && computers.length > 0 ? computers[0] : null;
  const moving = !!((s.streams && s.streams.length) || s.incoming ||
    (s.pending && s.pending.some(t => s.streaming && s.streaming[t.id])) ||
    (s.offload && s.offload.active) || computers.some(c => c.running));
  const trans = live ? transportOf(live, s)
    : waking ? {kind: 'waking', icon: 'phone', label: 'Waking phone…'}
    : peerOnly ? {kind: /relay/i.test(peerOnly.address || '') ? 'relay' : 'wifi', icon: 'server', label: peerOnly.address || 'Same network'}
    : {kind: 'off', icon: 'phone', label: s.away ? s.away.title : 'Offline'};

  const whoEl = $('who');
  setAttr(whoEl, 'className', 'who' + (live || peerOnly ? ' live' : '') + (moving ? ' moving' : ''));
  setAttr($('whoDot'), 'className', 'dot ' + (live || peerOnly ? 'on' : waking ? 'busy' : ''));
  const wt = $('whoTrans');
  // The catalogue moving with the live phone: a nozzle fills a database.
  const fill = live ? fillingWords(s, live.name) : null;
  setAttr(wt, 'className', 'who-trans ' + (fill ? 'filling' : trans.kind));
  const iconKey = fill ? 'fuel' : trans.icon;
  if (iconKey !== transIconSig) {
    transIconSig = iconKey;
    if (fill) wt.innerHTML = FUEL_SVG;
    else wt.replaceChildren(icon(trans.icon));
  }

  const wName = s.last_client || 'phone';
  const nameText = live ? live.name
    : waking ? 'Waking ' + wName + '…'
    : peerOnly ? peerOnly.name
    : (s.last_client ? s.last_client + ' not connected' : 'No phone connected');
  // L7: what moves, in the header ("Receiving Song.flac", "Analysing 12
  // of 48 for Pixel").
  const busy = live ? movingWords(s, live.name) : '';
  const subText = fill ? fill
    : busy ? busy
    : live
    ? (linked(s) ? 'Live · ' : '') + viaOf(live)
    : waking ? 'Asking the phone to connect…'
    : peerOnly ? 'Household · ' + trans.label + (s.last_client ? ' · ' + s.last_client + ' away' : ' · no phone')
    : (s.away ? s.away.title : s.last_client ? (s.wake && s.wake.wakeable ? 'Click to wake or inspect' : 'Waiting to connect') : 'Waiting to pair');
  setAttr($('whoName'), 'textContent', nameText);
  setAttr($('whoSub'), 'textContent', subText);

  const bat = live && h && h.battery ? h.battery : null;
  const nextBatSig = bat ? `${bat.level ?? ''}|${!!bat.charging}|${!!bat.lowPower}|${bat.label || ''}` : '';
  const batSlot = $('whoBat');
  if (nextBatSig !== batSig) {
    batSig = nextBatSig;
    const batEl = bat ? batteryBadge(bat) : null;
    if (batEl) {
      batSlot.replaceChildren(...batEl.childNodes);
      batSlot.className = batEl.className;
      batSlot.title = batEl.title;
      batSlot.hidden = false;
    } else {
      batSlot.replaceChildren();
      batSlot.hidden = true;
    }
  }

  const moreEl = $('whoMore');
  setAttr(moreEl, 'textContent', total > 1 ? '+' + (total - 1) : '');
  setAttr(moreEl, 'title', total > 1 ? total + ' devices connected — click to view all' : '');
  const parts = [];
  if (live) parts.push(live.name + ' (' + trans.label + ')');
  else if (peerOnly) parts.push(peerOnly.name + ' (' + trans.label + ')');
  if (total > 1) parts.push((total - 1) + ' more connected');
  if (batSlot && !batSlot.hidden && batSlot.title) parts.push(batSlot.title);
  setAttr(whoEl, 'title', parts.length ? parts.join(' · ') : 'Connected devices');
  if (getMenuOpen() && getMenuOpen().anchor === whoEl) {
    const nextPopSig = [nameText, subText, nextBatSig, total, (s.clients || []).length, computers.length].join('|');
    if (nextPopSig !== whoSig) { whoSig = nextPopSig; fillWhoPop(getMenuOpen().pop, s); }
  } else {
    whoSig = '';
  }
}

function whoPopRow(ic, cls, title, sub, end, run) {
  return el('button', {class: 'mi', role: 'menuitem', type: 'button', onclick: () => { closeMenu(); run(); }},
    el('span', {class: 'who-ico ' + (cls || '')}, icon(ic)),
    el('span', {class: 'grow ell'}, el('span', {class: 't ell', style: 'display:block;font-weight:600'}, title),
      sub ? el('small', {class: 'ell', style: 'display:block;max-width:none;color:var(--mute);font-size:11.5px'}, sub) : null),
    end || null);
}

function fillWhoPop(pop, s) {
  const {phones, computers} = connectedSummary(s);
  const h = H_();
  const kids = [];
  const allPhones = (s.clients || []).filter(c => c.ago < 45);
  const offlineComputers = ((s.household && s.household.computers) || []).filter(c => !computers.includes(c));

  if (allPhones.length) {
    kids.push(el('div', {class: 'who-sec'}, allPhones.length === 1 ? 'Phone' : 'Phones (' + allPhones.length + ')'));
    for (const c of allPhones) {
      const tr = transportOf(c, s);
      const rtt = c.rtt != null ? ' · ' + (c.rtt < 1 ? '<1 ms' : Math.round(c.rtt) + ' ms') : '';
      const bat = app.live && app.live.device_id === c.device_id && h && h.battery ? batteryBadge(h.battery, {showPct: true}) : null;
      kids.push(whoPopRow(tr.icon, tr.kind, c.name, (linked(s) && app.live?.name === c.name ? 'Live · ' : '') + tr.label + rtt, bat, () => go('hub/health')));
    }
  } else {
    kids.push(el('div', {class: 'who-sec'}, 'Phone'));
    const w = s.wake || {};
    const sub = s.away ? (s.away.title + (s.away.detail ? ' — ' + s.away.detail : ''))
      : s.last_client ? (w.waking ? 'Asking it to connect…' : 'Open Mai An with Companion Sync on · last seen ' + (s.clients[0] ? ago(s.clients[0].ago) : s.last_client))
      : 'Waiting to pair';
    kids.push(whoPopRow('phone', w.waking ? 'waking' : '', s.last_client ? s.last_client + ' not connected' : 'No phone connected', sub, null, () => go('hub')));
    if (w.wakeable && !w.waking) {
      kids.push(whoPopRow('bell', 'wifi', 'Wake ' + (s.last_client || 'phone'), 'Send a wake signal over relay', null,
        () => post('/api/phone/wake', {}).then(r => { if (r._ok) notify('Wake signal sent'); })));
    }
  }

  if (computers.length || offlineComputers.length) {
    kids.push(el('div', {class: 'who-sec'}, 'Household'));
    for (const c of computers) {
      const relay = /relay/i.test(c.address || '');
      const sub = (c.running ? 'Syncing…' : c.songs != null ? compact(c.songs) + ' songs' : 'Connected') + (c.address ? ' · ' + c.address : '') + (c.rtt != null ? ' · ' + Math.round(c.rtt) + ' ms' : '');
      kids.push(whoPopRow('server', relay ? 'relay' : 'wifi', c.name, sub, null, () => go('hub')));
    }
    for (const c of offlineComputers.slice(0, 3)) {
      const sub = c.error || (c.synced ? 'Last synced ' + agoMs(c.synced) : 'Not synced yet');
      kids.push(whoPopRow('server', c.error ? 'bad' : '', c.name, sub, null, () => go('hub')));
    }
  }

  kids.push(el('div', {class: 'sep', role: 'separator'}),
    whoPopRow('arrow', '', 'Open the household on the Hub', phones.length + computers.length > 1 ? 'Inspect links, sync & latency' : 'Devices, links & health', null, () => go('hub')));
  pop.replaceChildren(...kids);
}

function openWhoPop(anchor) {
  if (!app.S) { go('hub'); return; }
  closeMenu();
  const pop = el('div', {class: 'menu-pop who-pop', role: 'menu'});
  fillWhoPop(pop, app.S);
  showPop(pop, anchor);
  const r = anchor.getBoundingClientRect();
  if (r.left + pop.offsetWidth <= innerWidth - 8) {
    pop.style.left = Math.max(8, r.left) + 'px';
    pop.style.transformOrigin = 'top left';
  }
}

function renderSide(s) {
  renderWho(s);
  setAttr($('ver'), 'textContent', 'v' + s.version);
  app.restarting = !!(s.companion_update && s.companion_update.phase === 'restarting');
  const set = (id, text, cls) => {
    const k = String(text || '') + '|' + (cls || '');
    if (sideSig[id] === k) return;
    sideSig[id] = k;
    const e = $(id);
    if (!e) return;
    e.textContent = text || '';
    e.className = 'count' + (cls ? ' ' + cls : '');
  };
  const plBad = s.library.failures.length;
  const plBadge = s.library.pending || (plBad ? '!' : '');
  set('cLibrary', plBadge, plBad ? 'bad' : 'acc');
  set('tabPlaylists', plBadge, plBad ? 'bad' : 'acc');
  if (document.body.dataset.page !== 'tools' && document.body.dataset.page !== 'settings') renderLibraryFiles(s);
  const fr = s.friends || {}, tg = (fr.chat_unread || 0) + (fr.requests || 0);
  // The Hub holds the household now (5.3): a warning from a device marks it.
  const warn = healthWarnings(s).length;
  set('cTogether', tg || (warn ? '!' : ''), tg ? 'acc' : 'bad');
  paintSettingsBadge(s);
  paintToolsBadge(s);
  drawDownloadsButtons(s);
}

/// The Settings button's mark: the library needs somebody (health.js keeps
/// app.libraryAlarm), then services that are off (the ones the Mac card
/// counts: keep awake or builder chores being off is no problem), then an
/// update. The phone's unseen errors and a failed update count too: they
/// open from Settings.
function paintSettingsBadge(s = app.S) {
  const e = $('cSettings');
  if (!e || !s) return;
  const cu = s.companion_update, updOut = !!(cu && cu.available && !cu.why_not);
  const off = CORE_SVCS.filter(id => !s.services[id]).length;
  const up = updateState(s);
  const [text, cls] = app.libraryAlarm || s.reports.unseen || (up && up.tone === 'bad') ? ['!', 'bad'] : off ? [off + ' off', ''] : updOut || up ? ['↑', 'acc'] : ['', ''];
  if (e.textContent !== text) e.textContent = text;
  const want = 'count' + (cls ? ' ' + cls : '');
  if (e.className !== want) e.className = want;
}

/// What waits at the places one step in, on their pins: what is to review
/// (library_files.js keeps app.reviewN), an update, the phone's errors.
function paintToolsBadge(s = app.S) {
  if (!s) return;
  const up = updateState(s), unseen = s.reports.unseen, n = app.reviewN || 0;
  const says = {
    metadata: n ? [compact(n), 'warn'] : null,
    updates: up ? up.tone === 'bad' ? ['!', 'bad'] : ['●', 'acc pip'] : null,
    diagnostics: unseen ? [String(unseen), 'bad'] : null,
  };
  for (const a of document.querySelectorAll('nav.menu a[data-pin]')) {
    const e = a.querySelector('.count'), [text, cls] = says[a.dataset.pin] || ['', ''];
    if (e.textContent !== text) e.textContent = text;
    const want = 'count' + (cls ? ' ' + cls : '');
    if (e.className !== want) e.className = want;
  }
  paintToReview();
}

function render(s) {
  const isLiveUp = !!(s.live && s.live.up);
  if (isLiveUp !== wasLiveUp) {
    wasLiveUp = isLiveUp;
    clearConfirmCache();
  }
  app.S = s;
  app.live = liveClient(s);
  try { friendWake(s.friends); } catch (_) {}
  try { partyWake(s.party); } catch (_) {}
  applyShared(s);
  document.body.classList.remove('stopped');
  const p = document.body.dataset.page;
  // One part failing must not take the others (or the whole page) with it.
  for (const [name, fn] of [['sidebar', renderSide], ['player', renderMini], ['queue', renderQueue],
    ['now playing', () => app.qdOpen && drawNP()], [p, PAGES[p] || renderHome], ['reports', renderReportsSeen],
    ['first run', renderWelcome]]) {
    try { fn(s); } catch (e) { renderFailed(name, e); }
  }
  const m = getMenuOpen();
  if (m && !m.anchor.isConnected) closeMenu();
}

/// Show page [p], optionally scrolled to its section [sub] (`#tools/updates`
/// shows Tools at `#sec-updates`). Settings reads [sub] as a row
/// key or group (`#settings/<key>`) through app.sub.
const failed = new Set();
function renderFailed(name, e) {
  console.error('Mai An: drawing ' + name + ' failed', e);
  if (failed.has(name)) return;
  failed.add(name);
  notify('Part of this page (' + name + ') could not be drawn: ' + (e && e.message || e), {kind: 'problem'});
}

function showPage(p, sub = '') {
  if (p.includes('/')) [p, sub] = [p.slice(0, p.indexOf('/')), p.slice(p.indexOf('/') + 1)];
  if (!PAGES[p]) { p = 'home'; sub = ''; }
  const prev = document.body.dataset.page;
  if (prev === 'audio' && p !== 'audio') leaveAudio();
  if (prev === 'settings' && (p !== 'settings' || sub !== app.sub)) settle();
  if (prev === 'home' && p !== 'home') { leaveHomeSearch(); closeOmni(); }
  if (prev === 'search' && p !== 'search') leaveSearch();
  if (p !== 'home' && p !== 'search') followPhone(false);
  if (prev === 'hub' && p !== 'hub') leaveAssistant();
  for (const sec of document.querySelectorAll('section.page')) sec.hidden = sec.dataset.page !== p;
  document.body.dataset.page = p;
  app.sub = sub;
  if (p !== 'tools') paintPlace();
  const want = '#' + p + (sub ? '/' + sub : '');
  if (location.hash !== want) history.replaceState(null, '', want);
  if (prev !== p || !sub) window.scrollTo(0, 0);
  if (app.S) render(app.S);
  // Settings opens the page and marks the row itself.
  if (sub && p !== 'settings') setTimeout(() => {
    const t = document.getElementById('sec-' + sub);
    if (t && !t.hidden) { t.scrollIntoView({behavior: 'smooth', block: 'start'}); t.classList.add('flash'); setTimeout(() => t.classList.remove('flash'), 1600); }
  }, 60);
}

function route() {
  const h = decodeURIComponent(location.hash.slice(1));
  const [first, ...rest] = h.split('/');
  // Friends and Party left Settings for the Hub: old links follow them.
  if (first === 'settings' && (rest[0] === 'friends' || rest[0] === 'party')) return showPage('hub/' + rest[0]);
  // The Network page (until 5.3) went two ways: its tabs to Tools, the
  // household and its inspector to the Hub.
  if (first === 'devices' || first === 'network') {
    const r = rest.join('/');
    if (MOVED.includes(rest[0])) return showPage('downloads');
    return showPage(SYS_TAB[rest[0]] ? 'tools/' + r : r ? 'hub/' + r : 'hub');
  }
  // Tools had a Transfers tab until Downloads took it in (5.3).
  if (first === 'tools' && MOVED.includes(rest[0])) return showPage('downloads');
  const target = ALIAS[first] || first;
  showPage(rest.length ? target + '/' + rest.join('/') : target);
}

function stopped() {
  document.body.classList.add('stopped');
  $('who').className = 'who';
  $('whoDot').className = 'dot off';
  $('whoTrans').className = 'who-trans off';
  $('whoTrans').replaceChildren(icon('phone'));
  $('whoBat').hidden = true;
  $('whoMore').textContent = '';
  // Updating itself (4.3): wait for the new version, then reload.
  if (app.restarting) {
    $('whoName').textContent = 'Updating Mai An Companion…';
    $('whoSub').textContent = 'It opens again by itself';
    const t0 = Date.now();
    const again = () => fetch('/api/state').then(r => r.ok ? location.reload() : Promise.reject())
      .catch(() => { if (Date.now() - t0 < 180000) setTimeout(again, 1500); else { app.restarting = false; stopped(); } });
    setTimeout(again, 2000);
    return;
  }
  $('whoName').textContent = 'Companion stopped';
  $('whoSub').textContent = 'Open Mai An Companion again';
}

// Register cross-module hooks.
Object.assign(app, {
  render, showPage, setFilter, libSearch, paintNowRow, libPlayFrom,
  renderMetadata, searchOnline, searchLibrary,
  addToPlaylist, newPlaylistPop, smartPop, op,
  queueWhy, queueItems, playFromItem, playPaths, enqueue, canDo, startRadio,
  drawNP, openQueue, closeQueue, chooseApk, handleFiles, nowCmd, paintToolsBadge, paintSettingsBadge,
});

// Initialize pages and global controls.
initHome();
initDevices();
initPhone();
initLibrary();
initSearch();
initHomeSearch();
initMetadata();
initTools();
initListening();
initPlaylists();
initAssistant();
initAudio();
initSend();
initDownloads();
initUpdates();
initSettings();
initSlide();
initSelect();
initPlayer();

window.addEventListener('hashchange', route);
// Closing the last page ends the Companion here, and a build with it: the
// browser asks first.
window.addEventListener('beforeunload', e => {
  const s = app.S;
  if (s && s.ends_with_page && !document.body.classList.contains('stopped') && s.build && (s.build.phase === 'running' || s.build.phase === 'publishing')) e.preventDefault();
});
// A sticky toolbar gets its hairline only once it is actually stuck.
window.addEventListener('scroll', () => {
  const t = document.querySelector('section.page:not([hidden]) .toolbar');
  if (t) t.classList.toggle('stuck', t.getBoundingClientRect().top <= (parseFloat(getComputedStyle(t).top) || 0) + 0.5 && window.scrollY > 0);
}, {passive: true});
let gChordAt = 0;
window.addEventListener('keydown', e => {
  // ⌘F: the page's own search field, where it has one, else Home's.
  if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'f' && !hasOpenOverlay()) { e.preventDefault(); focusSearch(); return; }
  if (hasOpenOverlay() || omniOpen() || e.metaKey || e.ctrlKey || e.altKey || /INPUT|TEXTAREA|SELECT/.test(document.activeElement.tagName) || document.activeElement.isContentEditable) return;
  const now = Date.now();
  if (gChordAt && now - gChordAt < 1000) {
    gChordAt = 0;
    const dest = G_CHORDS[e.key.toLowerCase()];
    if (dest) { e.preventDefault(); showPage(dest); return; }
  }
  if (e.key === 'g') { gChordAt = now; return; }
  if (e.key === '/') { e.preventDefault(); focusSearch(); return; }
  const k = PAGE_KEYS[e.key];
  if (k) showPage(k);
});
popper($('who'), openWhoPop);
mountOmni($('homeQ'), $('omniList'));
if (!/mac/i.test(navigator.platform || '')) $('searchKbd').textContent = 'Ctrl F';
function focusSearch() {
  const active = document.querySelector('section.page:not([hidden]) input[type=search]');
  if (active && active.id !== 'homeQ') { active.focus(); active.select(); return; }
  if (document.body.dataset.page !== 'home') showPage('home');
  setTimeout(openOmni, 0);
}
async function quitCompanion() {
  await post('/api/quit');
  stopped();
}
const powerMenu = () => [
  {note: 'Companion mode'},
  {
    label: 'Low-power relay mode',
    sub: 'Under development',
    icon: 'battery',
    disabled: true,
    title: 'Under development',
  },
  ...(remote
    ? [{note: 'Quit is only available on this computer.'}]
    : ['-', {
        label: 'Quit Companion',
        sub: 'Stop the background server',
        icon: 'power',
        danger: true,
        run: quitCompanion,
      }]),
];
popper($('powerBtn'), b => openMenu(b, powerMenu));

// Global file drag-and-drop.
let depth = 0;
const fileDrag = e => e.dataTransfer && [...e.dataTransfer.types].includes('Files');
window.addEventListener('dragenter', e => { if (!fileDrag(e)) return; e.preventDefault(); depth++; document.body.classList.add('dragging'); });
window.addEventListener('dragleave', e => { if (!fileDrag(e)) return; e.preventDefault(); if (--depth <= 0) { depth = 0; document.body.classList.remove('dragging'); } });
window.addEventListener('dragover', e => { if (fileDrag(e)) e.preventDefault(); });
window.addEventListener('drop', e => { if (!fileDrag(e)) return; e.preventDefault(); depth = 0; document.body.classList.remove('dragging'); handleFiles(e.dataTransfer.files); });

route();

fetch('/api/state').then(r => r.json()).then(render, stopped);
app.events = createEventStream({onState: render, onDisconnect: stopped, onPlayer: fromPhone});
app.events.start();
''';
