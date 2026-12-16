/// Application entry point: wires pages, routing, drag-and-drop, and SSE (`/js/app.js`).
const uiAppJs = r'''
import {app} from '/js/state.js';
import {
  $, post, go, openMenu, closeMenu, popper, notify, getMenuOpen, liveClient, viaOf, linked,
  healthWarnings, H_, remote,
} from '/js/core.js';
import {createEventStream, clearConfirmCache} from '/js/rpc.js';
import {fromPhone} from '/js/macplayer.js';
import {confirmPrompt, hasOpenOverlay} from '/js/components.js';
import {openOmni, closeOmni, omniOpen, mountOmni} from '/js/omni.js';
import {renderHome, initHome} from '/js/pages/home.js';
import {renderDevices, renderReportsSeen, initDevices, updateState, CORE_SVCS} from '/js/pages/devices.js';
import {initPhone} from '/js/pages/phone.js';
import {renderLibrary, setFilter, libSearch, paintNowRow, libPlayFrom, initLibrary} from '/js/pages/library.js';
import {renderMetadata, openTrackTagEditor, initMetadata} from '/js/pages/metadata.js';
import {initListening} from '/js/pages/listening.js';
import {renderPlaylists, addToPlaylist, newPlaylistPop, smartPop, op, initPlaylists} from '/js/pages/playlists.js';
import {renderAssistant, leaveAssistant, initAssistant} from '/js/pages/assistant.js';
import {renderSearch, leaveSearch, searchOnline, searchSource, initSearch} from '/js/pages/search.js';
import {renderDownloads} from '/js/pages/downloads.js';
import {renderAudio, leaveAudio, initAudio} from '/js/pages/audio.js';
import {handleFiles, initTransfers} from '/js/pages/transfers.js';
import {chooseApk, initUpdates} from '/js/pages/updates.js';
import {renderSettings, initSettings} from '/js/pages/settings.js';
import {
  renderMini, renderQueue, drawNP, openQueue, closeQueue, queueWhy, queueItems,
  playFromItem, playPaths, enqueue, canDo, startRadio, initPlayer, nowCmd,
} from '/js/player.js';

const PAGE_TITLES = {
  home: 'Home', library: 'Library', downloads: 'Downloads', playlists: 'Playlists',
  jarvis: 'Jarvis', audio: 'Audio & DSP', devices: 'Network', settings: 'Settings',
};

// Sidebar order: Search & Downloads now live inside Home.
const PAGES = {
  home: s => { renderHome(s); renderSearch(s); },
  library: renderLibrary,
  downloads: renderDownloads,
  playlists: renderPlaylists,
  jarvis: renderAssistant,
  audio: renderAudio,
  devices: renderDevices,
  settings: renderSettings,
};

// Number keys and g-chords.
const PAGE_KEYS = {
  1: 'home', 2: 'library', 3: 'playlists', 4: 'downloads', 5: 'jarvis',
  6: 'audio', 7: 'library/metadata', 8: 'home/listening', 9: 'devices', 0: 'devices/transfers', ',': 'settings',
};
const G_CHORDS = {
  h: 'home', l: 'library', s: 'home', d: 'downloads', p: 'playlists', j: 'jarvis',
  a: 'audio', m: 'library/metadata', y: 'home/listening', n: 'devices', f: 'devices', u: 'devices/updates', t: 'devices/transfers', ',': 'settings',
};

// Old and friendly names: '#updates' still lands on its section, and the
// folded pages' old links ('#transfers', '#metadata', '#listening', '#search') too.
const ALIAS = {
  transfers: 'devices/transfers', music: 'devices/transfers', metadata: 'library/metadata', tags: 'library/metadata',
  review: 'library/review', inbox: 'library/review',
  listening: 'home/listening', stats: 'home/listening',
  overview: 'home', search: 'home', sound: 'audio', dsp: 'audio', eq: 'audio', soulseek: 'home', assistant: 'jarvis', ai: 'jarvis',
  phone: 'devices/health', health: 'devices/health', updates: 'devices/updates', app: 'devices/updates',
  reports: 'devices/reports', network: 'devices', household: 'devices',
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
  if ($('ver')) $('ver').textContent = 'v' + s.version;
  app.restarting = !!(s.companion_update && s.companion_update.phase === 'restarting');
  const set = (id, text, cls) => { const e = $(id); e.textContent = text || ''; e.className = 'count' + (cls ? ' ' + cls : ''); };
  const moving = s.pending.length + (s.prep ? s.prep.total - s.prep.done : 0) + (s.incoming ? 1 : 0);
  set('tabTx', moving || '', 'acc');
  set('cPlaylists', s.library.pending || (s.library.failures.length ? '!' : ''), s.library.failures.length ? 'bad' : 'acc');
  // The same services the Mac card counts: preferences (low-power, keep
  // awake) and builder chores being off is no problem worth a badge; surface
  // Companion update availability here when no services are off.
  const cu = s.companion_update, updOut = !!(cu && cu.available && !cu.why_not);
  const off = CORE_SVCS.filter(id => !s.services[id]).length;
  set('cSettings', off ? off + ' off' : updOut ? '↑' : '', updOut && !off ? 'acc' : '');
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
  notify('Part of this page (' + name + ') could not be drawn: ' + (e && e.message || e), {kind: 'problem'});
}

function showPage(p, sub = '') {
  if (p.includes('/')) [p, sub] = [p.slice(0, p.indexOf('/')), p.slice(p.indexOf('/') + 1)];
  if (!PAGES[p]) { p = 'home'; sub = ''; }
  const prev = document.body.dataset.page;
  if (prev === 'audio' && p !== 'audio') leaveAudio();
  if (prev === 'home' && p !== 'home') { leaveSearch(); closeOmni(); }
  if (prev === 'jarvis' && p !== 'jarvis') leaveAssistant();
  for (const sec of document.querySelectorAll('section.page')) sec.hidden = sec.dataset.page !== p;
  for (const a of document.querySelectorAll('nav.menu a[data-page]')) a.classList.toggle('on', a.dataset.page === p);
  document.body.dataset.page = p;
  if ($('pageTitle')) $('pageTitle').textContent = PAGE_TITLES[p] || 'Mai An';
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
  renderMetadata, openTrackTagEditor, searchOnline, searchSource,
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
$('who').addEventListener('click', () => go('devices'));
$('who').addEventListener('keydown', e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); go('devices'); } });
// Home's search field: omni dropdown when Library is picked, search results otherwise.
mountOmni($('searchQ'), $('omniList'), {enabled: () => searchSource() === 'local'});
function focusSearch() {
  const active = document.querySelector('section.page:not([hidden]) input[type=search]');
  if (active && active.id !== 'searchQ') { active.focus(); active.select(); return; }
  if (document.body.dataset.page !== 'home') showPage('home');
  setTimeout(() => {
    if (searchSource() === 'local') openOmni();
    else { $('searchQ')?.focus(); $('searchQ')?.select(); }
  }, 0);
}
async function quitCompanion() {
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
