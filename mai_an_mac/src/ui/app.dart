/// Application entry point: wires pages, routing, drag-and-drop, and SSE (`/js/app.js`).
const uiAppJs = r'''
import {app} from '/js/state.js';
import {
  $, post, go, closeMenu, getMenuOpen, liveClient, viaOf, linked,
  healthWarnings, H_, SVCS,
} from '/js/core.js';
import {createEventStream, clearConfirmCache} from '/js/rpc.js';
import {confirmPrompt, hasOpenOverlay} from '/js/components.js';
import {renderHome, renderReports, renderReportsSeen, initHome} from '/js/pages/home.js';
import {renderPhone, initPhone} from '/js/pages/phone.js';
import {renderLibrary, setFilter, paintNowRow, libPlayFrom, initLibrary} from '/js/pages/library.js';
import {renderMetadata, openTrackTagEditor, initMetadata} from '/js/pages/metadata.js';
import {renderPlaylists, addToPlaylist, newPlaylistPop, smartPop, op, initPlaylists} from '/js/pages/playlists.js';
import {renderStations, seedStation, initStations} from '/js/pages/stations.js';
import {renderAssistant, leaveAssistant, initAssistant} from '/js/pages/assistant.js';
import {renderSearch, leaveSearch, searchOnline, initSearch} from '/js/pages/search.js';
import {renderAudio, leaveAudio, initAudio} from '/js/pages/audio.js';
import {renderTransfers, leaveTransfers, handleFiles, initTransfers} from '/js/pages/transfers.js';
import {renderUpdates, chooseApk, initUpdates} from '/js/pages/updates.js';
import {renderSettings, initSettings} from '/js/pages/settings.js';
import {
  renderMini, renderQueue, drawNP, openQueue, closeQueue, queueWhy, queueItems,
  playFromItem, playPaths, enqueue, canDo, startRadio, initPlayer,
} from '/js/player.js';

const PAGES = {
  home: renderHome,
  library: renderLibrary,
  search: renderSearch,
  playlists: renderPlaylists,
  stations: renderStations,
  jarvis: renderAssistant,
  audio: renderAudio,
  metadata: renderMetadata,
  transfers: renderTransfers,
  phone: renderPhone,
  updates: renderUpdates,
  settings: renderSettings,
};

const PAGE_KEYS = '1234567890-=';
const G_CHORDS = {
  h: 'home', l: 'library', s: 'search', p: 'playlists', w: 'stations', j: 'jarvis',
  a: 'audio', m: 'metadata', t: 'transfers', f: 'phone', u: 'updates', ',': 'settings',
};

const ALIAS = {music: 'transfers', app: 'updates', reports: 'home', dsp: 'audio', eq: 'audio', tags: 'metadata', soulseek: 'search', walk: 'stations', assistant: 'jarvis', ai: 'jarvis'};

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
  const b = s.build, st = s.update.phone && s.update.phone.state;
  if (b.phase === 'running' || b.phase === 'publishing') set('cUpdates', '●', 'acc');
  else if (b.phase === 'failed' || st === 'failed') set('cUpdates', '!', 'bad');
  else set('cUpdates', '');
  set('cPlaylists', s.library.pending || (s.library.failures.length ? '!' : ''), s.library.failures.length ? 'bad' : 'acc');
  const off = SVCS.filter(([id]) => !s.services[id]).length;
  set('cSettings', off ? off + ' off' : '');
  set('cPhone', healthWarnings(s).length ? '!' : '', 'bad');
  set('cHome', s.reports.unseen || '', 'bad');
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
  renderSide(s);
  renderMini(s);
  renderQueue(s);
  if (app.qdOpen) drawNP();
  const p = document.body.dataset.page;
  (PAGES[p] || renderHome)(s);
  if (p === 'home') renderReports(s);
  renderReportsSeen(s);
  const m = getMenuOpen();
  if (m && !m.anchor.isConnected) closeMenu();
}

function showPage(p) {
  if (!PAGES[p]) p = 'home';
  const prev = document.body.dataset.page;
  if (prev === 'audio' && p !== 'audio') leaveAudio();
  if (prev === 'search' && p !== 'search') leaveSearch();
  if (prev === 'jarvis' && p !== 'jarvis') leaveAssistant();
  if (prev === 'transfers' && p !== 'transfers') leaveTransfers();
  for (const sec of document.querySelectorAll('section.page')) sec.hidden = sec.dataset.page !== p;
  for (const a of $('menu').querySelectorAll('a[data-page]')) a.classList.toggle('on', a.dataset.page === p);
  document.body.dataset.page = p;
  if (location.hash !== '#' + p) history.replaceState(null, '', '#' + p);
  window.scrollTo(0, 0);
  if (app.S) { if (p === 'home') app.repSig = ''; render(app.S); }
}

function route() {
  const h = location.hash.slice(1);
  showPage(ALIAS[h] || h);
  if (h === 'reports') { history.replaceState(null, '', '#home'); setTimeout(() => $('repCard').scrollIntoView({behavior: 'smooth', block: 'start'}), 50); }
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
  drawNP, openQueue, closeQueue, chooseApk, handleFiles,
});

// Initialize pages and global controls.
initHome();
initPhone();
initLibrary();
initSearch();
initMetadata();
initPlaylists();
initStations();
initAssistant();
initAudio();
initTransfers();
initUpdates();
initSettings();
initPlayer();

window.addEventListener('hashchange', route);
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
  const i = PAGE_KEYS.indexOf(e.key);
  if (i >= 0) showPage(Object.keys(PAGES)[i]);
});
$('who').addEventListener('click', () => go('phone'));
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

fetch('/api/state').then(r => r.json()).then(render).catch(stopped);
app.events = createEventStream({onState: render, onDisconnect: stopped});
app.events.start();
''';
