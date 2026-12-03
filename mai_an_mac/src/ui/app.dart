/// Application entry point: wires pages, routing, drag-and-drop, and SSE (`/js/app.js`).
const uiAppJs = r'''
import {app} from '/js/state.js';
import {
  $, post, go, closeMenu, toast, getMenuOpen, liveClient, viaOf, linked,
  healthWarnings, H_, SVCS,
} from '/js/core.js';
import {createEventStream, clearConfirmCache} from '/js/rpc.js';
import {confirmPrompt, hasOpenOverlay} from '/js/components.js';
import {renderHome, initHome} from '/js/pages/home.js';
import {renderDevices, renderReportsSeen, initDevices, updateState} from '/js/pages/devices.js';
import {initPhone} from '/js/pages/phone.js';
import {renderLibrary, setFilter, paintNowRow, libPlayFrom, initLibrary} from '/js/pages/library.js';
import {renderMetadata, openTrackTagEditor, initMetadata} from '/js/pages/metadata.js';
import {renderListening, initListening} from '/js/pages/listening.js';
import {renderPlaylists, addToPlaylist, newPlaylistPop, smartPop, op, initPlaylists} from '/js/pages/playlists.js';
import {renderStations, seedStation, initStations} from '/js/pages/stations.js';
import {renderAssistant, leaveAssistant, initAssistant} from '/js/pages/assistant.js';
import {renderSearch, leaveSearch, searchOnline, initSearch} from '/js/pages/search.js';
import {renderAudio, leaveAudio, initAudio} from '/js/pages/audio.js';
import {renderTransfers, leaveTransfers, handleFiles, initTransfers} from '/js/pages/transfers.js';
import {chooseApk, initUpdates} from '/js/pages/updates.js';
import {renderSettings, initSettings} from '/js/pages/settings.js';
import {
  renderMini, renderQueue, drawNP, openQueue, closeQueue, queueWhy, queueItems,
  playFromItem, playPaths, enqueue, canDo, startRadio, initPlayer, nowCmd,
} from '/js/player.js';

// Sidebar order: the number keys follow it (1 … 0, then ,).
const PAGES = {
  home: renderHome,
  library: renderLibrary,
  search: renderSearch,
  playlists: renderPlaylists,
  stations: renderStations,
  jarvis: renderAssistant,
  audio: renderAudio,
  metadata: renderMetadata,
  listening: renderListening,
  devices: renderDevices,
  transfers: renderTransfers,
  settings: renderSettings,
};

// Number keys, in sidebar order. Listening (3.3) came after the keys were
// learned, so it has only its chord (g y) rather than shifting Devices and
// Transfers off 9 and 0.
const PAGE_KEYS = {
  1: 'home', 2: 'library', 3: 'search', 4: 'playlists', 5: 'stations', 6: 'jarvis',
  7: 'audio', 8: 'metadata', 9: 'devices', 0: 'transfers', ',': 'settings',
};
const G_CHORDS = {
  h: 'home', l: 'library', s: 'search', p: 'playlists', w: 'stations', j: 'jarvis',
  a: 'audio', m: 'metadata', y: 'listening', d: 'devices', f: 'devices', u: 'devices/updates', t: 'transfers', ',': 'settings',
};

// Old and friendly names: '#updates' still lands on its section.
const ALIAS = {
  music: 'transfers', overview: 'home', sound: 'audio', dsp: 'audio', eq: 'audio', tags: 'metadata',
  stats: 'listening', soulseek: 'search', walk: 'stations', assistant: 'jarvis', ai: 'jarvis',
  phone: 'devices/health', health: 'devices/health', updates: 'devices/updates', app: 'devices/updates',
  reports: 'devices/reports',
};

let wasLiveUp = false;

function renderSide(s) {
  const live = app.live;
  const h = H_();
  $('whoDot').className = 'dot ' + (live ? 'on' : '');
  $('whoName').textContent = live ? live.name : 'No phone connected';
  const bat = live && h && h.battery && h.battery.level != null ? ' · ' + h.battery.level + '%' + (h.battery.charging ? ' ⚡' : '') : '';
  $('who').title = linked(s) ? 'Live: what you send reaches the phone at once' : 'The phone';
  $('whoSub').textContent = live ? (linked(s) ? 'Live · ' : '') + viaOf(live) + bat : (s.away ? s.away.title : s.last_client ? 'Last seen: ' + s.last_client : 'Waiting to pair');
  $('ver').textContent = 'v' + s.version;
  const set = (id, text, cls) => { const e = $(id); e.textContent = text || ''; e.className = 'count' + (cls ? ' ' + cls : ''); };
  const moving = s.pending.length + (s.prep ? s.prep.total - s.prep.done : 0) + (s.incoming ? 1 : 0);
  set('cTransfers', moving || '');
  set('cPlaylists', s.library.pending || (s.library.failures.length ? '!' : ''), s.library.failures.length ? 'bad' : 'acc');
  const off = SVCS.filter(([id]) => !s.services[id]).length;
  set('cSettings', off ? off + ' off' : '');
  const up = updateState(s), warn = healthWarnings(s).length;
  set('cDevices', s.reports.unseen || (warn || (up && up.tone === 'bad') ? '!' : up ? '●' : ''), s.reports.unseen || warn || (up && up.tone === 'bad') ? 'bad' : 'acc');
}

function render(s) {
  const isLiveUp = !!(s.live && s.live.up);
  if (isLiveUp !== wasLiveUp) {
    wasLiveUp = isLiveUp;
    clearConfirmCache();
  }
  app.S = s;
  app.live = liveClient(s);
  document.body.classList.remove('stopped');
  const p = document.body.dataset.page;
  // One part failing must not take the others (or the whole page) with it.
  for (const [name, fn] of [['sidebar', renderSide], ['player', renderMini], ['queue', renderQueue],
    ['now playing', () => app.qdOpen && drawNP()], [p, PAGES[p] || renderHome], ['reports', renderReportsSeen]]) {
    try { fn(s); } catch (e) { renderFailed(name, e); }
  }
  const m = getMenuOpen();
  if (m && !m.anchor.isConnected) closeMenu();
}

/// Show page [p], optionally scrolled to its section [sub] (`#devices/updates`
/// shows the Devices page at `#sec-updates`). Settings reads [sub] as a row
/// key or group (`#settings/<key>`) through app.sub.
const failed = new Set();
function renderFailed(name, e) {
  console.error('Mai An: drawing ' + name + ' failed', e);
  if (failed.has(name)) return;
  failed.add(name);
  toast('Part of this page (' + name + ') could not be drawn: ' + (e && e.message || e), {tone: 'bad', duration: 6000});
}

function showPage(p, sub = '') {
  if (p.includes('/')) [p, sub] = [p.slice(0, p.indexOf('/')), p.slice(p.indexOf('/') + 1)];
  if (!PAGES[p]) { p = 'home'; sub = ''; }
  const prev = document.body.dataset.page;
  if (prev === 'audio' && p !== 'audio') leaveAudio();
  if (prev === 'search' && p !== 'search') leaveSearch();
  if (prev === 'jarvis' && p !== 'jarvis') leaveAssistant();
  if (prev === 'transfers' && p !== 'transfers') leaveTransfers();
  for (const sec of document.querySelectorAll('section.page')) sec.hidden = sec.dataset.page !== p;
  for (const a of document.querySelectorAll('nav.menu a[data-page]')) a.classList.toggle('on', a.dataset.page === p);
  document.body.dataset.page = p;
  app.sub = sub;
  const want = '#' + p + (sub ? '/' + sub : '');
  if (location.hash !== want) history.replaceState(null, '', want);
  if (prev !== p || !sub) window.scrollTo(0, 0);
  if (app.S) render(app.S);
  if (sub) setTimeout(() => {
    const t = document.getElementById('sec-' + sub);
    if (t && !t.hidden) { t.scrollIntoView({behavior: 'smooth', block: 'start'}); t.classList.add('flash'); setTimeout(() => t.classList.remove('flash'), 1600); }
  }, 60);
}

function route() {
  const h = decodeURIComponent(location.hash.slice(1));
  const [first, ...rest] = h.split('/');
  const target = ALIAS[first] || first;
  showPage(rest.length ? target.split('/')[0] + '/' + rest.join('/') : target);
}

function stopped() {
  document.body.classList.add('stopped');
  $('whoDot').className = 'dot off';
  $('whoName').textContent = 'Companion stopped';
  $('whoSub').textContent = 'Open Mai An Companion again';
}

// Register cross-module hooks.
Object.assign(app, {
  render, showPage, setFilter, paintNowRow, libPlayFrom,
  openTrackTagEditor, seedStation, searchOnline,
  addToPlaylist, newPlaylistPop, smartPop, op,
  queueWhy, queueItems, playFromItem, playPaths, enqueue, canDo, startRadio,
  drawNP, openQueue, closeQueue, chooseApk, handleFiles, nowCmd,
});

// Initialize pages and global controls.
initHome();
initDevices();
initPhone();
initLibrary();
initSearch();
initMetadata();
initListening();
initPlaylists();
initStations();
initAssistant();
initAudio();
initTransfers();
initUpdates();
initSettings();
initPlayer();

window.addEventListener('hashchange', route);
// A sticky toolbar gets its hairline only once it is actually stuck.
window.addEventListener('scroll', () => {
  const t = document.querySelector('section.page:not([hidden]) .toolbar');
  if (t) t.classList.toggle('stuck', t.getBoundingClientRect().top <= 0.5 && window.scrollY > 0);
}, {passive: true});
let gChordAt = 0;
window.addEventListener('keydown', e => {
  if (hasOpenOverlay() || e.metaKey || e.ctrlKey || e.altKey || /INPUT|TEXTAREA|SELECT/.test(document.activeElement.tagName) || document.activeElement.isContentEditable) return;
  const now = Date.now();
  if (gChordAt && now - gChordAt < 1000) {
    gChordAt = 0;
    const dest = G_CHORDS[e.key.toLowerCase()];
    if (dest) { e.preventDefault(); showPage(dest); return; }
  }
  if (e.key === 'g') { gChordAt = now; return; }
  if (e.key === '/') {
    const active = document.querySelector('section.page:not([hidden]) input[type=search]');
    if (active) { e.preventDefault(); active.focus(); active.select(); return; }
  }
  const k = PAGE_KEYS[e.key];
  if (k) showPage(k);
});
$('who').addEventListener('click', () => go('devices'));
$('quit').addEventListener('click', async () => {
  const ok = await confirmPrompt({
    title: 'Stop Mai An Companion?',
    message: 'The phone loses its connection until you open Mai An Companion again.',
    confirm: 'Quit',
    cancel: 'Cancel',
    danger: true,
  });
  if (!ok) return;
  await post('/api/quit');
  stopped();
});

// Global file drag-and-drop.
let depth = 0;
const fileDrag = e => e.dataTransfer && [...e.dataTransfer.types].includes('Files');
window.addEventListener('dragenter', e => { if (!fileDrag(e)) return; e.preventDefault(); depth++; document.body.classList.add('dragging'); });
window.addEventListener('dragleave', e => { if (!fileDrag(e)) return; e.preventDefault(); if (--depth <= 0) { depth = 0; document.body.classList.remove('dragging'); } });
window.addEventListener('dragover', e => { if (fileDrag(e)) e.preventDefault(); });
window.addEventListener('drop', e => { if (!fileDrag(e)) return; e.preventDefault(); depth = 0; document.body.classList.remove('dragging'); handleFiles(e.dataTransfer.files); });

route();

fetch('/api/state').then(r => r.json()).then(render, stopped);
app.events = createEventStream({onState: render, onDisconnect: stopped});
app.events.start();
''';
