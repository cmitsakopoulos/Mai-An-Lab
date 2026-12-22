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
import {renderMetadata, openTrackTagEditor, initMetadata} from '/js/pages/metadata.js';
import {renderLibraryFiles} from '/js/library_files.js';
import {initListening} from '/js/pages/listening.js';
import {addToPlaylist, newPlaylistPop, smartPop, op, initPlaylists} from '/js/pages/playlists.js';
import {leaveAssistant, initAssistant} from '/js/pages/assistant.js';
import {renderSearch, leaveSearch, searchOnline, searchSource, initSearch} from '/js/pages/search.js';
import {renderDownloads} from '/js/pages/downloads.js';
import {renderAudio, leaveAudio, initAudio} from '/js/pages/audio.js';
import {handleFiles, initTransfers} from '/js/pages/transfers.js';
import {chooseApk, initUpdates} from '/js/pages/updates.js';
import {renderSettings, initSettings} from '/js/pages/settings.js';
import {renderTogether} from '/js/pages/together.js';
import {
  renderMini, renderQueue, drawNP, openQueue, closeQueue, queueWhy, queueItems,
  playFromItem, playPaths, enqueue, canDo, startRadio, initPlayer, nowCmd,
} from '/js/player.js';

const PAGE_TITLES = {
  home: 'Home', library: 'Library', hub: 'Hub', downloads: 'Downloads', tools: 'Tools',
  audio: 'Audio & DSP', settings: 'Settings',
};

// Sidebar order: Playlists lives in Library; Metadata, Review, Transfers,
// Updates & Diagnostics live in Tools; the household network, Messages and
// Jarvis (one of the chats, 5.3 fixes H4) on the Hub.
const PAGES = {
  home: s => { renderHome(s); renderSearch(s); },
  library: renderLibrary,
  hub: renderTogether,
  downloads: renderDownloads,
  tools: renderTools,
  audio: renderAudio,
  settings: renderSettings,
};

let toolsView = 'metadata', toolsSub = '';
function renderTools(s) {
  if (app.sub && app.sub !== toolsSub) {
    toolsSub = app.sub;
    // Jarvis moved to Messages (5.3 fixes H4): old links still land there.
    if (toolsSub === 'jarvis') { go('hub/jarvis'); return; }
    if (['metadata', 'review'].includes(toolsSub) || SYS_TAB[toolsSub]) toolsView = toolsSub;
  }
  // `reports`, `received`… show their tab; the tabs light up by the tab.
  // To review is part of Metadata since 5.3 fixes T4: its tab lights up.
  const tab = toolsView === 'review' ? 'metadata' : SYS_TAB[toolsView] || toolsView;
  document.body.dataset.toolsView = toolsView;
  const tabs = $('toolsTabs');
  if (tabs) for (const b of tabs.children) b.classList.toggle('on', b.dataset.tv === tab);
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
  const tabs = $('toolsTabs');
  if (tabs) {
    tabs.addEventListener('click', e => {
      const b = e.target.closest('[data-tv]'), v = b && b.dataset.tv;
      if (!v || v === toolsView) return;
      toolsView = toolsSub = app.sub = v;
      history.replaceState(null, '', '#tools/' + v);
      if (app.S) renderTools(app.S);
    });
  }
  const toolsGo = v => { toolsView = toolsSub = app.sub = v; history.replaceState(null, '', '#tools/' + v); if (app.S) renderTools(app.S); };
  $('toReview')?.addEventListener('click', () => toolsGo('review'));
  const back = $('reviewBack');
  if (back) { back.append(icon('left')); back.addEventListener('click', () => toolsGo('metadata')); }
}

// Number keys and g-chords.
const PAGE_KEYS = {
  1: 'home', 2: 'library', 3: 'tools', 4: 'downloads', 5: 'hub/jarvis',
  6: 'audio', 7: 'tools/metadata', 8: 'home/listening', 9: 'hub', 0: 'tools/transfers', ',': 'settings',
};
const G_CHORDS = {
  h: 'home', l: 'library', s: 'home', d: 'downloads', p: 'library/playlists', j: 'hub/jarvis',
  a: 'audio', m: 'tools/metadata', r: 'tools/review', y: 'home/listening', n: 'hub', b: 'hub', f: 'hub/friends', c: 'hub/messages', u: 'tools/updates', t: 'tools/transfers', e: 'tools/diagnostics', ',': 'settings',
};

// Old and friendly names: '#updates' still lands on its section, and the
// folded pages' old links ('#transfers', '#metadata', '#playlists', '#jarvis') too.
const ALIAS = {
  transfers: 'tools/transfers', music: 'tools/transfers', received: 'tools/received',
  playlists: 'library/playlists',
  metadata: 'tools/metadata', tags: 'tools/metadata',
  review: 'tools/review', inbox: 'tools/review',
  jarvis: 'hub/jarvis', assistant: 'hub/jarvis', ai: 'hub/jarvis',
  listening: 'home/listening', stats: 'home/listening',
  overview: 'home', search: 'home', sound: 'audio', dsp: 'audio', eq: 'audio', soulseek: 'home',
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
  setAttr(whoEl, 'className', 'who' + (live || peerOnly ? ' live' : '') + (moving || linked(s) ? ' moving' : ''));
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
  // The same services the Mac card counts: preferences (low-power, keep
  // awake) and builder chores being off is no problem worth a badge; surface
  // Companion update availability here when no services are off.
  const cu = s.companion_update, updOut = !!(cu && cu.available && !cu.why_not);
  const off = CORE_SVCS.filter(id => !s.services[id]).length;
  const fr = s.friends || {}, tg = (fr.chat_unread || 0) + (fr.requests || 0);
  // The Hub holds the household now (5.3): a warning from a device marks it.
  const warn = healthWarnings(s).length;
  set('cTogether', tg || (warn ? '!' : ''), tg ? 'acc' : 'bad');
  set('cSettings', off ? off + ' off' : updOut ? '↑' : '', updOut && !off ? 'acc' : '');
  paintToolsBadge(s);
}

/// Tools' sidebar count (5.3: it took the Network page's tabs): unseen
/// problem reports or a failed update first, then what waits for review
/// (library_files.js keeps app.reviewN), then an update ready.
function paintToolsBadge(s = app.S) {
  const e = $('cTools');
  if (!e || !s) return;
  const up = updateState(s), unseen = s.reports.unseen, bad = unseen || (up && up.tone === 'bad'), n = app.reviewN || 0;
  const [text, cls] = bad ? [unseen || '!', 'bad'] : n ? [compact(n), 'warn'] : up ? ['●', 'acc'] : ['', ''];
  if (e.textContent !== String(text)) e.textContent = text;
  const want = 'count' + (cls ? ' ' + cls : '');
  if (e.className !== want) e.className = want;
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
  if (prev === 'home' && p !== 'home') { leaveSearch(); closeOmni(); }
  if (prev === 'hub' && p !== 'hub') leaveAssistant();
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
  // Friends and Party left Settings for the Hub: old links follow them.
  if (first === 'settings' && (rest[0] === 'friends' || rest[0] === 'party')) return showPage('hub/' + rest[0]);
  // The Network page (until 5.3) went two ways: its tabs to Tools, the
  // household and its inspector to the Hub.
  if (first === 'devices' || first === 'network') {
    const r = rest.join('/');
    return showPage(SYS_TAB[rest[0]] ? 'tools/' + r : r ? 'hub/' + r : 'hub');
  }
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
  renderMetadata, openTrackTagEditor, searchOnline, searchSource,
  addToPlaylist, newPlaylistPop, smartPop, op,
  queueWhy, queueItems, playFromItem, playPaths, enqueue, canDo, startRadio,
  drawNP, openQueue, closeQueue, chooseApk, handleFiles, nowCmd, paintToolsBadge,
});

// Initialize pages and global controls.
initHome();
initDevices();
initPhone();
initLibrary();
initSearch();
initMetadata();
initTools();
initListening();
initPlaylists();
initAssistant();
initAudio();
initTransfers();
initUpdates();
initSettings();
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
