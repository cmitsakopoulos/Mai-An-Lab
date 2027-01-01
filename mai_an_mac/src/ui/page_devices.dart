/// The household network and the system tabs (`/js/pages/devices.js`; the
/// Network page until 5.3, Devices before 5.0 C2). Two halves, two homes:
/// [renderNetwork] draws the household as a picture with its inspector
/// (phone health and maintenance, this computer's analysis) and what needs
/// a look on the Hub's home; [renderSystem] draws Updates (updates.js) and Diagnostics (problem reports, connections, the
/// link and activity log) as tabs of Tools.
const uiPageDevicesJs = r'''
import {app} from '/js/state.js';
import {
  $, post, get, el, icon, size, ago, agoMs, fill, badge, item, btn, go, meter, pctOf,
  viaOf, linked, healthWarnings, H_, ver, copyText, more, empty, notify,
  openMenu, compact, sv, fuelIcon, fillingWords,
} from '/js/core.js';
import {confirmPrompt, openSheet, row, section} from '/js/components.js';
import {revealItem, installHint} from '/js/core.js';
import {
  forgetDevice, syncNow, syncAsked, renderHousehold, householdInfo, onHousehold,
  roleControl, setComputerRole, iconControl, phoneSettingsNodes, holdsOf,
} from '/js/household.js';
import {ensurePhoneManifest, phoneDeviceControls, onPhoneControls} from '/js/pages/settings.js';
import {deviceIcon, acrossSig, onAcross} from '/js/across.js';
import {clearCacheButton, cacheSize, renderExceptionsPanel, songsOf} from '/js/drives.js';
import {healthOpened, healthLevels} from '/js/health.js';
import {renderPhone} from '/js/pages/phone.js';
import {renderUpdates} from '/js/pages/updates.js';
import {drawGraph, lookOf, graphBox, flowWords, LENSES, pathWord, msText, rateText, relayPlace} from '/js/netgraph.js';

// ── Tools tabs ── `#tools/<tab>`: `updates`,
// `diagnostics` (or `reports`, `activity`, `log`, which scroll to their card).
// ── Hub focus ── `#hub/<sub>`: `health`, `care` (`maint`, `upkeep`),
// `offload`, `add`, `libhealth`, `drives`, or `companion.<key>` focus the
// matching device, control, or section on the Hub.
export const SYS_TAB = {
  updates: 'updates',
  diagnostics: 'diagnostics', reports: 'diagnostics', activity: 'diagnostics', log: 'diagnostics',
};
export const NET_SUBS = ['health', 'care', 'maint', 'upkeep', 'offload', 'add', 'libhealth', 'drives'];
export const isNetSub = sub => NET_SUBS.includes(sub) || (typeof sub === 'string' && sub.startsWith('companion.'));
let sysTab = null, sysSub = null, netSub = null, pendingHubKey = '';
let insTab = 'overview'; // 'overview' | 'health' | 'care' | 'offload'

/// Whether the household picture is on screen (the Hub's home).
const netOn = () => document.body.dataset.page === 'hub' && !!$('hubHome') && !$('hubHome').hidden;
/// Whether Tools shows system tab [t].
const sysOn = t => document.body.dataset.page === 'tools' && sysTab === t;

// ── Map or Devices ── The Map shows the household at a glance; Devices
// shows one device at a time, with everything that can be changed on it.
let hubView = localStorage.getItem('maian.hubview') === 'devices' ? 'devices' : 'map';

function setHubView(v, keep = true) {
  if (v === hubView) return;
  hubView = v;
  if (keep) localStorage.setItem('maian.hubview', v);
  insSig = '';
}

/// To the other view, with the same device selected.
function showHubView(v) {
  setHubView(v);
  clearNetSub();
  if (app.S) renderNetwork(app.S);
}

function clearNetSub() {
  if (!isNetSub(app.sub)) return;
  app.sub = netSub = '';
  history.replaceState(null, '', '#hub');
}

/// How many things need a look: the devices' and the library's together.
function paintNeeds(mine) {
  const lib = healthLevels();
  if (!lib) return;
  const all = [...mine, ...lib], bad = all.includes('bad'), n = all.filter(x => x === 'bad' || x === 'warn').length;
  const b = $('hubNeeds'), text = !n ? 'Healthy' : n === 1 ? '1 thing to look at' : n + ' things to look at';
  if (b.textContent !== text) b.textContent = text;
  b.className = 'badge ' + (bad ? 'bad' : n ? 'warn' : 'ok');
}

let topWired = false;
function paintHubView() {
  if (!topWired) {
    topWired = true;
    for (const b of $('hubView').children) b.addEventListener('click', () => showHubView(b.dataset.view));
    $('hubAdd').addEventListener('click', openAdd);
    $('hubNeeds').addEventListener('click', openHealth);
  }
  for (const b of $('hubView').children) {
    const on = b.dataset.view === hubView;
    b.classList.toggle('on', on);
    b.setAttribute('aria-selected', String(on));
  }
  $('hubMap').hidden = hubView !== 'map';
  $('hubDevices').hidden = hubView !== 'devices';
}

/// A part of the page kept in `#hubPark`, shown in a sheet while asked for.
let hubSheet = null;
function openParked(id, title, subtitle) {
  const body = $(id);
  if (!body || !$('hubPark').contains(body)) return;
  const leave = () => { if (!isNetSub(app.sub)) hubSheet?.close(); };
  hubSheet = openSheet({title, subtitle, body, onClose: () => {
    removeEventListener('hashchange', leave);
    hubSheet = null;
    $('hubPark').append(body);
    clearNetSub();
  }});
  addEventListener('hashchange', leave);
}
const openAdd = () => openParked('hubAddBody', 'Add a device', 'A phone, or another computer');
function openHealth() {
  openParked('hubHealthBody', 'Library health', 'Whether every device is up to date');
  if (app.S) renderAttention(app.S);
  healthOpened();
}

function selectPhoneForSub(s, tab) {
  const phones = phonesOf(s);
  const pNode = (graph && (graph.nodes.find(n => !n.here && n.role === 'phone' && n.state === 'up') || graph.nodes.find(n => !n.here && n.role === 'phone'))) || null;
  const pUid = pNode ? pNode.uid : (phones[0] ? 'phone:' + phones[0].name : selUid);
  if (pUid) { selKind = 'node'; selUid = pUid; }
  insTab = tab;
  insSig = '';
}

function applyNetSub(s) {
  const sub = isNetSub(app.sub) ? app.sub : null;
  if (sub === netSub) return;
  netSub = sub;
  if (!sub) { pendingHubKey = ''; return; }
  if (sub === 'add') { openAdd(); return; }
  if (sub === 'libhealth') { openHealth(); return; }
  setHubView('devices', false);
  if (sub === 'drives') { selKind = 'node'; selUid = (graph && graph.here) || 'here'; insTab = 'overview'; insSig = ''; return; }
  if (sub.startsWith('companion.')) {
    selectPhoneForSub(s, 'overview');
    pendingHubKey = sub;
    return;
  }
  if (sub !== 'offload') {
    selectPhoneForSub(s, sub === 'health' ? 'health' : 'care');
  } else {
    selKind = 'node';
    selUid = (graph && graph.here) || 'here';
    insTab = 'offload';
    insSig = '';
  }
}

function resolveHubKey() {
  if (!pendingHubKey) return;
  // The limits of Stay reachable show only while it is on.
  const elKey = $('set-' + pendingHubKey) || (pendingHubKey.startsWith('companion.reachable_') ? $('set-companion.stay_reachable') : null);
  if (!elKey) return;
  pendingHubKey = '';
  let cur = elKey;
  while (cur) {
    const det = cur.closest('details');
    if (!det) break;
    det.open = true;
    cur = det.parentElement;
  }
  requestAnimationFrame(() => {
    if (!elKey.isConnected || !netOn()) return;
    elKey.scrollIntoView({behavior: 'smooth', block: 'nearest'});
    elKey.classList.add('flash');
    setTimeout(() => elKey.classList.remove('flash'), 1600);
  });
}

/// The counts on the Tools tabs: an update, reports.
function paintSysCounts(s) {
  const up = updateState(s), R = s.reports;
  const count = (id, text, cls) => { const e = $(id); if (!e) return; e.textContent = text || ''; e.className = 'count' + (cls ? ' ' + cls : ''); };
  count('tabUpd', up ? '●' : '', up && up.tone === 'bad' ? 'bad pip' : 'acc pip');
  const diagN = R.unseen || (s.streams || []).length || R.total || '';
  count('tabDiag', diagN, R.unseen ? 'bad' : (s.streams || []).length ? 'acc' : '');
}

/// The Hub's home: the Map with the selected device in short, or Devices
/// with its facts, drives and settings. Adding a device and the library's
/// health open over either.
export function renderNetwork(s) {
  ensurePhoneManifest(s);
  applyNetSub(s);
  paintHubView();
  renderHousehold(s);
  renderNet(s);
  const dockScope = renderInspector(s);
  paintNeeds(renderAttention(s));
  if (dockScope) renderPhone(s, dockScope);
  resolveHubKey();
}

/// Tools with [view] showing: the tab counts always, and the system tab's
/// panel when [view] is one (`null` for Metadata, To review and Jarvis).
export function renderSystem(s, view) {
  paintSysCounts(s);
  const tab = SYS_TAB[view] || null;
  sysTab = tab;
  for (const p of document.querySelectorAll('.dev-panel')) p.hidden = p.dataset.tab !== tab;
  if (!tab) { sysSub = null; return; }
  if (view !== sysSub) {
    sysSub = view;
    if (view === 'reports' || view === 'activity' || view === 'log') {
      requestAnimationFrame(() => $(view === 'reports' ? 'repCard' : 'logCard')?.scrollIntoView({behavior: 'smooth', block: 'start'}));
    }
  }
  if (tab === 'updates') renderUpdates(s);
  if (tab === 'diagnostics') {
    renderPhone(s, 'diagnostics');
    renderDiagExceptions(s);
    renderReports(s);
    pullJournal(true);
    renderLog(s);
  }
}

/// What the phone runs vs. what is on offer: null, or {label, tone}.
export function updateState(s) {
  const live = app.live, u = s.update.current, st = (s.update.phone && s.update.phone.state) || '';
  if (st === 'failed') return {label: 'Update failed', tone: 'bad'};
  if (live && live.link_ok === false) return {label: 'Needs the update', tone: 'bad'};
  if (u && live && live.app_version && live.app_version !== u.version_name + '+' + u.version_code && st !== 'installed') return {label: 'Update ready', tone: 'warn'};
  return null;
}

// ── The household picture (5.0 C2.2) ──

const ms = v => v == null ? '' : v < 1 ? '<1 ms' : Math.round(v) + ' ms';
const seenAgo = iso => { const t = Date.parse(iso); return isNaN(t) ? 'not seen yet' : 'seen ' + agoMs(t); };

/// The phones: those seen this run (with how they came) and those paired
/// with a key of their own.
function phonesOf(s) {
  const out = new Map();
  for (const c of s.clients || []) out.set(c.device_id ?? c.name, {name: c.name, live: c.ago < 90, client: c});
  for (const p of (s.household && s.household.phones) || []) {
    const id = p.device_id ?? p.name, was = out.get(id);
    if (was) was.key = p; else out.set(id, {name: p.name, live: false, key: p});
  }
  return [...out.values()].sort((a, b) => (b.live - a.live) || a.name.localeCompare(b.name));
}


function node(ic, cls, title, sub, onclick) {
  return el('button', {class: 'net-node', type: 'button', onclick, title: title + (sub ? ' · ' + sub : '')},
    el('div', {class: 'dev-ico ' + cls}, icon(ic)),
    el('div', {class: 'grow', style: 'min-width:0'}, el('b', {class: 'ell'}, title), el('small', {class: 'ell'}, sub)));
}

function spoke(state, label, n) {
  return el('div', {class: 'net-spoke' + (state ? ' ' + state : '')}, el('div', {class: 'net-wire'}, el('span', {}, label)), n);
}

function phoneSpoke(s, p) {
  const c = p.client, h = H_();
  const parts = [];
  if (p.live && h && h.storage && h.storage.free != null && app.live && app.live.name === p.name) parts.push(size(h.storage.free) + ' free');
  if (c?.cache > 0) parts.push(cacheSize(c.cache) + ' cached');
  if (c && c.app_version) parts.push('Mai An ' + ver(c.app_version));
  const sub = p.live ? (parts.join(' · ') || 'Online') : c ? 'Last seen ' + ago(c.ago) : p.key ? seenAgo(p.key.seen) : '';
  const wire = p.live ? [viaOf(c), ms(c.rtt)].filter(Boolean).join(' · ') : 'offline';
  return spoke(p.live ? '' : 'off', wire, node('phone', p.live ? 'on' : '', p.name, sub, () => selectNode('phone:' + p.name)));
}

const ROLE = {server: 'Server', companion: 'Companion', phone: 'Phone'};
const roleOf = r => ROLE[r] || 'Companion';

function computerSpoke(c) {
  const on = !c.error && c.synced && Date.now() - c.synced < 11 * 60e3;
  const parts = [];
  if (c.songs != null) parts.push(songsOf(c.songs));
  if (c.cache > 0) parts.push(cacheSize(c.cache) + ' cached');
  if (c.free != null) parts.push(size(c.free) + ' free');
  const sub = roleOf(c.role) + ' · ' + (c.running ? 'Syncing…' : c.error ? c.error : parts.join(' · ') || (c.synced ? 'Synced ' + agoMs(c.synced) : 'Not synced yet'));
  const wire = c.error ? 'not reached' : [c.address, ms(c.rtt)].filter(Boolean).join(' · ');
  return spoke(c.error ? 'bad' : on ? '' : 'off', wire, node('chip', on ? 'mac' : '', c.name, sub, () => selectNode(c.uid)));
}

const hubItems = s => [
  roleItem(null, s.name, s.role),
  '-',
  {label: 'Add a device', icon: 'plus', run: () => openAdd()},
  {label: 'Services on this computer', icon: 'wrench', run: () => go('settings/mac')},
  {label: 'Other devices in a browser', icon: 'external', run: () => go('settings/page')},
];

// ── The household as a graph (5.1 N5) ── Fetched from /api/network/graph
// on each state change (at most every 1.5 s, the last change always
// fetched); the spoke picture above stays for a catalogue not open yet.
let graph = null, graphBusy = false, graphAgain = false, graphAt = 0, graphNetSig = '';
let lens = LENSES.some(([k]) => k === localStorage.getItem('maian.netlens')) ? localStorage.getItem('maian.netlens') : 'links';
let selKind = 'node', selUid = null;

function nodeMetaOf(s) {
  const meta = {};
  if (!graph || !s) return meta;
  const h = H_(), live = app.live, b = h && h.battery;
  const on = CORE_SVCS.filter(k => s.services[k] === true).length;
  for (const n of graph.nodes) {
    if (n.here) {
      if (s.offload && s.offload.active && s.offload.total) {
        meta[n.uid] = {pill: 'DSP ' + Math.round(s.offload.done / s.offload.total * 100) + '%', tone: 'acc', busy: true};
      } else if (on < CORE_SVCS.length) {
        meta[n.uid] = {pill: on + '/' + CORE_SVCS.length + ' svc', tone: 'warn'};
      }
    } else if (n.role === 'phone') {
      const matchLive = live && live.name === n.name;
      const matchHealth = h && (h.name === n.name || matchLive);
      if (matchHealth && b && b.level != null) {
        const tone = b.charging ? 'ok' : b.level < 20 ? 'warn' : '';
        meta[n.uid] = {pill: b.level + '%' + (b.charging ? ' ⚡' : ''), tone, charging: !!b.charging};
      }
    }
  }
  return meta;
}

function selectNode(uid) {
  if (selUid !== uid) insTab = 'overview';
  selKind = 'node'; selUid = uid; insSig = '';
  if (app.S) { renderNet(app.S, true); const sc = renderInspector(app.S); if (sc) renderPhone(app.S, sc); }
}

function selectEdge(n) {
  selKind = 'edge'; selUid = n.uid; insTab = 'overview'; insSig = '';
  if (app.S) { renderNet(app.S, true); renderInspector(app.S); }
}

function setInsTab(tab) {
  insTab = tab;
  setHubView('devices');
  clearNetSub();
  paintHubView();
  insSig = '';
  if (app.S) { const sc = renderInspector(app.S); if (sc) renderPhone(app.S, sc); }
}

/// The sync rounds as this state has them: fresher than the graph's own.
const syncFlows = s => (s.household && s.household.syncing) || [];

function withSync(s) {
  if (!s || !graph) return;
  const now = syncFlows(s);
  for (const e of graph.edges) e.flows = [...(e.flows || []).filter(f => f.what !== 'sync'), ...now.filter(f => f.uid === e.b)];
}

/// "Sync now", wherever it is on this page: the buttons turn meanwhile.
async function syncAll() {
  const done = syncNow();
  const redraw = () => { if (app.S && netOn()) { renderNet(app.S, true); renderInspector(app.S); } };
  redraw();
  await done;
  redraw();
  pullGraph(true);
}
const syncItem = () => ({label: syncAsked() ? 'Syncing…' : 'Sync now', icon: 'refresh', disabled: syncAsked(), run: syncAll});

function netSigOf(s) {
  if (!s) return '';
  const cls = (s.clients || []).map(c => `${c.name}:${c.via}:${c.rtt == null ? '' : Math.round(c.rtt)}:${c.ago < 90 ? 1 : 0}:${c.cache || 0}`).join(',');
  const comps = ((s.household && s.household.computers) || []).map(c => `${c.uid}:${c.role}:${!!c.running}:${c.rtt == null ? '' : Math.round(c.rtt)}:${c.error || ''}:${c.synced || 0}`).join(',');
  const st = (s.streams || []).map(x => `${x.id || x.key || ''}:${x.rate || 0}`).join(',');
  const off = s.offload ? `${!!s.offload.active}:${s.offload.done || 0}:${s.offload.total || 0}` : '';
  return `${s.role || ''}|${s.songs || 0}|${cls}|${comps}|${st}|${off}|${syncFlows(s).length ? 1 : 0}|${s.remote ? s.remote.state || '' : ''}`;
}

// The size the graph is drawn at: asked for with it, and again when the
// window changes.
function graphSize() {
  const stage = document.querySelector('#netMap .ng-stage');
  if (hubView !== 'map' && graph && graph.layout) return {w: graph.layout.w, h: graph.layout.h};
  return stage ? graphBox(stage, graph ? graph.nodes.length : 0) : {w: 760, h: 360};
}
let graphResize = 0;
window.addEventListener('resize', () => {
  clearTimeout(graphResize);
  graphResize = setTimeout(checkGraphSize, 200);
});
function checkGraphSize() {
  if (!graph || !graph.layout || !netOn() || hubView !== 'map') return;
  const box = graphSize();
  if (box.w !== graph.layout.w || box.h !== graph.layout.h) pullGraph(true);
}

async function pullGraph(force = false) {
  if (document.hidden || !netOn()) return;
  const sig = netSigOf(app.S);
  const due = force || sig !== graphNetSig || (Date.now() - graphAt >= 15000);
  if (!due && graph) return;
  if (graphBusy) { graphAgain = true; if (force) graphAt = 0; return; }
  graphBusy = true; graphAgain = false;
  try {
    const wait = 1500 - (Date.now() - graphAt);
    if (wait > 0 && !force) await new Promise(r => setTimeout(r, wait));
    graphAt = Date.now();
    graphNetSig = netSigOf(app.S);
    const box = graphSize();
    const g = await get('/api/network/graph?w=' + box.w + '&h=' + box.h);
    graph = g && Array.isArray(g.nodes) && g.nodes.length ? g : null;
  } catch (_) {
  } finally { graphBusy = false; }
  if (app.S && netOn()) { renderNet(app.S, true); renderInspector(app.S); }
  if (graphAgain) pullGraph();
}

function syncLensBar(slot) {
  if (!slot.children.length) {
    slot.replaceChildren(el('div', {class: 'seg', role: 'tablist', 'aria-label': 'What the graph shows'},
      LENSES.map(([k, label]) => el('button', {type: 'button', role: 'tab', 'data-lens': k, onclick: () => {
        lens = k; localStorage.setItem('maian.netlens', k);
        if (app.S) renderNet(app.S, true);
      }}, label))));
  }
  for (const b of slot.firstChild.children) {
    const on = b.dataset.lens === lens;
    b.classList.toggle('on', on);
    b.setAttribute('aria-selected', String(on));
  }
}

// [look, path, label]: the swatch wears the same classes as a real edge.
const LEGEND = [['cable', 'cable', 'Cable'], ['wifi', 'lan', 'Wi-Fi'], ['ethernet', 'lan', 'Same network'], ['internet', 'direct', 'Internet'], ['relay', 'relay', 'Relay'], ['asleep', 'asleep', 'Asleep'], ['', 'none', 'Not reached']];

function legend(looks) {
  return el('div', {class: 'ng-legend'}, LEGEND.filter(([look]) => looks.includes(look || 'none')).map(([look, p, label]) => {
    const s = sv('svg', {viewBox: '0 0 26 10', width: '26', height: '10', class: 'ng-edge p-' + p + (look ? ' l-' + look : '')});
    if (look === 'cable') s.append(sv('path', {class: 'ng-cord', d: 'M3 5H23', style: 'stroke-width:6'}));
    s.append(sv('path', {class: 'ng-line', d: 'M1 5H25'}));
    return el('span', {}, s, label);
  }));
}

/// Under the map: what to do on it, and the regions. Their table is a
/// download, so it comes only when asked for; DB-IP's licence asks for the
/// link.
function paintFoot(foot, words) {
  const r = graph.regions || {}, sig = words + JSON.stringify(r);
  if (foot.dataset.sig === sig) return;
  foot.dataset.sig = sig;
  const turn = async on => {
    if (on && !await confirmPrompt({
      title: 'Show regions on the map?',
      message: 'This downloads a free table of addresses from DB-IP once (about 60 MB, 130 MB on disk). Places are then looked up on this computer: your devices’ addresses are never sent. With a VPN on, a device shows where the VPN is.',
      confirm: 'Download',
    })) return;
    await post('/api/network/regions', {on});
    pullGraph(true);
  };
  foot.replaceChildren(el('span', {}, r.error || words),
    r.busy ? el('span', {role: 'status'}, 'Downloading regions… ' + (r.pct != null ? r.pct + '%' : ''))
      : r.ready ? el('span', {}, 'Regions are approximate, by ', el('a', {href: 'https://db-ip.com', target: '_blank', rel: 'noreferrer'}, 'DB-IP'), ' ',
        btn('Turn off', () => turn(false), 'ghost small'))
      : btn(r.error ? 'Try again' : 'Show regions', () => turn(true), 'ghost small', 'globe'));
}

let graphRenderSig = '';
function renderGraph(s) {
  const host = $('netMap');
  const firstDraw = !host.classList.contains('ng-card');
  if (firstDraw) {
    host.className = 'card net ng-card';
    host.replaceChildren(
      el('div', {class: 'ng-head'},
        el('div', {class: 'ng-bar'}, el('div', {class: 'ng-lens'})),
        el('div', {class: 'ng-legend-slot'})),
      el('div', {class: 'ng-stage'}),
      el('div', {class: 'ng-foot small mute'}));
    graphRenderSig = '';
  }
  const [head, stage, foot] = host.children;
  syncLensBar(head.querySelector('.ng-lens'));
  const others = graph.nodes.length - 1;
  // Only the kinds of link there are now: one line, not seven.
  const looks = [...new Set(graph.edges.map(e => lookOf(e, nodeOf(e.b))).map(l => LEGEND.some(x => x[0] === l) ? l : 'none'))].sort().join();
  if (head.lastChild.dataset.lens !== lens + looks) {
    head.lastChild.dataset.lens = lens + looks;
    head.lastChild.replaceChildren(lens === 'links' ? legend(looks.split(',')) : el('span', {class: 'small mute'}, 'Edges thicken with songs two devices share.'));
  }
  const meta = nodeMetaOf(s);
  const gSig = lens + '|' + selKind + ':' + (selUid || '') + '|' + JSON.stringify(meta) + '|' + JSON.stringify(graph);
  if (hubView === 'map' && (gSig !== graphRenderSig || !stage.querySelector('svg.ng'))) {
    graphRenderSig = gSig;
    drawGraph(stage, graph, lens, {
      node: n => selectNode(n.uid),
      edge: (e, n) => selectEdge(n),
      nodeMenu: (n, at) => nodeMenu(s, n, at),
      edgeMenu: (e, n, at) => edgeMenu(s, e, n, at),
    }, {
      selectedNode: selKind === 'node' ? selUid : null,
      selectedEdge: selKind === 'edge' ? selUid : null,
      nodeMeta: meta,
    });
  }
  if (hubView === 'map') requestAnimationFrame(checkGraphSize);
  const footMsg = others ? 'Click a device or a link to see more.' : 'Nothing paired yet. Add a device to start.';
  paintFoot(foot, footMsg);
}

const nodeOf = uid => graph && graph.nodes.find(n => n.uid === uid);

function nodeSummary(n, e) {
  const parts = [];
  if (!n.here) parts.push(e ? pathWord(e.path, n.role !== 'phone') + (e.rtt_ms != null ? ' · ' + msText(e.rtt_ms) : '') : '');
  if (n.songs != null) parts.push(compact(n.songs) + ' songs' + (n.only_here ? ', ' + compact(n.only_here) + ' only here' : ''));
  if (!n.here && n.behind != null) parts.push(n.behind === 0 ? 'in sync' : compact(n.behind) + ' changes behind');
  return parts.filter(Boolean).join(' · ');
}

async function wakeIt(name) {
  const r = await post('/api/phone/wake');
  if (r._ok) notify(name + ' is back');
}

function nodeMenu(s, n, at) {
  const e = graph.edges.find(x => x.b === n.uid);
  const head = {note: n.name + (nodeSummary(n, e) ? ' · ' + nodeSummary(n, e) : '')};
  if (n.here) return openMenu(at, [head, '-', ...hubItems(s)]);
  const wake = n.wakeable && n.state !== 'up' ? {label: 'Wake it', icon: 'bell', run: () => wakeIt(n.name)} : null;
  const link = {label: 'Its link', icon: 'wave', run: () => edgeMenu(s, e, n, at)};
  if (n.role === 'phone') {
    return openMenu(at, [head, wake, e ? link : null, '-', ...phoneItems(graphPhone(phonesOf(s), n, graph.nodes), n)]);
  }
  const c = ((s.household && s.household.computers) || []).find(x => x.uid === n.uid);
  if (c) return openMenu(at, [head, e ? link : null, '-', ...computerItems(c)]);
  openMenu(at, [head,
    {note: n.name + ' is reached through another device. Pair it here to connect directly.'},
    {label: 'Add a device', icon: 'plus', run: () => openAdd()}]);
}

/// The link: its path, delay, relay and what moves, then the last things
/// the journal says about it.
async function edgeMenu(s, e, n, at) {
  if (!e) return;
  const items = [{note: n.name + ': ' + pathWord(e.path, n.role !== 'phone') + (e.rtt_ms != null ? ' · ' + msText(e.rtt_ms) : '')}];
  if (e.relay) items.push({note: 'Relay: ' + relayPlace(e.relay) + ' (' + e.relay + ')'});
  for (const f of e.flows || []) items.push({note: flowWords(f, n.name)});
  if (e.shared != null) items.push({note: compact(e.shared) + ' songs on both'});
  try {
    const j = await get('/api/link/journal');
    const mine = (j.events || []).filter(x => {
      const d = x.data || {};
      if (n.role === 'phone') return x.dev === n.name || d.peer === n.name || /^(p2p\.(conn|path)|path|wake|live)/.test(x.kind);
      return d.peer === n.name || x.dev === n.name;
    }).filter(x => !/^(screen|idle|power)$/.test(x.kind)).slice(-5);
    if (mine.length) {
      items.push('-');
      for (const x of mine) items.push({note: new Date(x.at).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'}) + '  ' + journalText(x)});
    }
  } catch (_) {}
  items.push('-');
  if (n.wakeable && n.state !== 'up') items.push({label: 'Wake it', icon: 'bell', run: () => wakeIt(n.name)});
  items.push({label: 'The whole link journal', icon: 'list', run: () => go('tools/activity')});
  if (at.isConnected) openMenu(at, items);
}

export function renderNet(s, fromGraph) {
  if (!fromGraph) pullGraph();
  withSync(s);
  if (graph && nodeOf(graph.here)) return renderGraph(s);
  $('netMap').className = 'card net';
  const places = s.places || [];
  const me = [places.length ? places.length + (places.length === 1 ? ' drive' : ' drives') : null, s.stream_cache?.used > 0 ? cacheSize(s.stream_cache.used) + ' cached' : null, s.songs != null ? compact(s.songs) + ' songs' : null].filter(Boolean).join(' · ');
  const hub = node('chip', 'mac', s.name, 'This computer · ' + roleOf(s.role) + (me ? ' · ' + me : ''), () => selectNode('here'));
  const phones = phonesOf(s), computers = (s.household && s.household.computers) || [];
  const spokes = [...phones.map(p => phoneSpoke(s, p)), ...computers.map(computerSpoke), ...elsewhere(s, phones, computers)];
  fill('netMap',
    el('div', {class: 'net-hub'}, hub),
    el('div', {class: 'net-spokes'}, spokes.length ? spokes : el('div', {class: 'net-empty'}, 'Nothing paired yet. Add a device to start.')));
}

function phoneMenu(anchor, p) { openMenu(anchor, phoneItems(p)); }

/// The pairing behind graph node [n]: by its catalogue id. A phone paired by
/// QR code has none, so its name decides, for the phone of that name seen
/// last and only while one pairing (or one live one) can be meant.
export function graphPhone(phones, n, nodes) {
  const id = p => String(p.key?.device_id ?? p.client?.device_id ?? '');
  const exact = phones.find(p => id(p) === 'uid:' + n.uid);
  if (exact) return exact;
  const free = nodes.filter(x => x.role === 'phone' && x.name === n.name && !phones.some(p => id(p) === 'uid:' + x.uid))
    .sort((a, b) => (b.state === 'up') - (a.state === 'up') || (b.seen || 0) - (a.seen || 0));
  let mine = phones.filter(p => p.name === n.name && !id(p).startsWith('uid:'));
  if (mine.length > 1) mine = mine.filter(p => p.live);
  return free[0]?.uid === n.uid && mine.length === 1 ? mine[0] : {name: n.name, live: n.state === 'up'};
}

async function hidePhone(here, n) {
  const ok = await confirmPrompt({
    title: 'Hide ' + n.name + '?',
    message: 'Last seen ' + new Date(n.hide_seen).toLocaleDateString() + ' · ID ' + n.uid +
      (n.songs ? ' · ' + compact(n.songs) + ' songs on it' : '') +
      '. It only leaves the Hub, and comes back when it connects again. If you no longer have it, forget it instead.',
    confirm: 'Hide from Hub',
  });
  if (!ok) return;
  try {
    const r = await post('/api/network/hide', {here, uid: n.uid, name: n.name, songs: n.songs, seen: n.hide_seen});
    if (r._ok) notify(n.name + ' hidden from this Hub');
  } catch (_) { notify('Could not confirm the change. Check the Hub again.', {kind: 'problem'}); }
  await pullGraph(true);
}

function phoneItems(p, n) {
  const here = graph?.here;
  // A phone drawn only from its connection has no record to forget.
  const known = n && !n.uid.startsWith('phone:');
  const live = p.live && app.live && app.live.name === p.name;
  return [
    n ? syncItem() : null,
    live ? {label: 'Health', icon: 'battery', run: () => go('hub/health')} : null,
    {label: 'Updates', icon: 'up', run: () => go('tools/updates')},
    {label: 'Downloads', icon: 'down', run: () => go('downloads')},
    p.key || known ? '-' : null,
    n?.hide_seen ? {label: 'Hide from Hub', icon: 'phone', run: () => hidePhone(here, n)} : null,
    p.key || known ? {label: 'Forget this phone…', icon: 'trash', danger: true, run: () => forget({id: p.key?.id, uid: known ? n.uid : null, name: p.name, only: n?.only_here})} : null,
    !p.key && (!n || p.client) ? {note: 'Paired before 5.0: it has no key of its own until it pairs again.'} : null,
  ];
}

/// Devices of the household not paired with this computer (5.0 D2.2):
/// known from their records, which every device keeps; reached through
/// the others.
function elsewhere(s, phones, computers) {
  const h = s.household || {};
  const near = new Set([h.me, ...computers.map(c => c.uid)]);
  const names = new Set(phones.map(p => p.name));
  return (h.devices || []).filter(d => !near.has(d.uid) && !(d.kind === 'phone' && names.has(d.name))).map(d => {
    const sub = [roleOf(d.role), d.seen ? 'said hello ' + agoMs(d.seen) : null].filter(Boolean).join(' · ');
    return spoke('off', 'through the others', node(d.kind === 'phone' ? 'phone' : 'chip', '', d.name, sub, e => openMenu(e.currentTarget, [
      {note: d.name + ' is reached through another device. Pair it here to connect directly.'},
      {label: 'Add a device', icon: 'plus', run: () => openAdd()},
      '-',
      {label: 'Forget this device…', icon: 'trash', danger: true, run: () => forget({uid: d.uid, name: d.name})},
    ])));
  });
}

/// "Make it the server" / "Make it a Companion", unified with household.js.
function roleItem(uid, name, role) {
  const server = role === 'server';
  return {
    label: server ? 'Make it a Companion' : 'Make it the server', icon: server ? 'play' : 'chip',
    title: server ? 'Songs can play on it again' : 'Nothing will play on it; the others can stream from it',
    run: () => setComputerRole(uid, name, server ? 'companion' : 'server', role),
  };
}

function computerMenu(anchor, c) { openMenu(anchor, computerItems(c)); }

function computerItems(c, n) {
  return [
    syncItem(),
    c.error ? {note: c.error} : null,
    '-',
    roleItem(c.uid, c.name, c.role),
    '-',
    {label: 'Forget this computer…', icon: 'trash', danger: true, run: () => forget({uid: c.uid, name: c.name, only: n?.only_here})},
  ];
}

/// Forgets a device everywhere, and draws the graph without it.
async function forget(d) {
  if (await forgetDevice(d)) await pullGraph(true);
}

function insKv(ic, label, value, bar, to, title, {cls = ''} = {}) {
  const kids = [el('div', {class: 'l'}, icon(ic), label), el('div', {class: 'v'}, value), bar || null];
  const base = 'net-ins-kv' + (cls ? ' ' + cls : '');
  if (!to) return el('div', {class: base}, ...kids);
  const open = typeof to === 'function' ? to : () => go(to);
  return el('div', {class: base + ' goes', role: 'button', tabindex: '0', title: title || '', onclick: open,
    onkeydown: e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); open(); } }}, ...kids);
}

/// The services the Mac card counts, and the sidebar's "N off" with it:
/// the ones the phone link needs. Builder chores are left out.
export const CORE_SVCS = ['phone', 'beacon', 'usb', 'offload'];

// ── Refresh on the inspected node ── The phone is asked for a fresh health
// report (it spins until one lands); this Mac reads its disk again.
let phoneAsk = 0, phoneAskAt = null, macAsk = false;

function refreshBtn(title, busy, run) {
  const b = el('button', {class: 'ghost icon dev-refresh' + (busy ? ' busy' : ''), title, 'aria-label': title, onclick: run}, icon('refresh'));
  b.disabled = busy;
  return b;
}

async function refreshPhone() {
  const h = H_(), name = app.live ? app.live.name : 'The phone';
  phoneAskAt = h && h.at; phoneAsk = Date.now();
  if (app.S) renderInspector(app.S);
  const r = await post('/api/phone/refresh');
  if (!r.asked) {
    phoneAsk = 0;
    notify(name + ' isn\'t connected, so it can\'t report now.', {kind: 'problem'});
  }
  if (app.S) renderInspector(app.S);
  const asked = phoneAsk;
  setTimeout(() => {
    if (phoneAsk !== asked || !asked) return;
    phoneAsk = 0;
    notify('No new report from ' + name + ' yet: it may need the latest update.', {kind: 'problem'});
    if (app.S) renderInspector(app.S);
  }, 12000);
}

async function refreshMac() {
  macAsk = true;
  if (app.S) renderInspector(app.S);
  await Promise.all([post('/api/mac/refresh'), new Promise(r => setTimeout(r, 600))]);
  macAsk = false;
  if (app.S) renderInspector(app.S);
}

function resolveSelection(s) {
  const phones = phonesOf(s);
  const comps = (s.household && s.household.computers) || [];
  if (graph && nodeOf(graph.here)) {
    if (selUid === 'here') selUid = graph.here;
    const valid = selUid && nodeOf(selUid);
    if (!valid) {
      selKind = 'node';
      const firstPhone = graph.nodes.find(n => !n.here && n.role === 'phone' && n.state === 'up') || graph.nodes.find(n => !n.here);
      selUid = firstPhone ? firstPhone.uid : graph.here;
    }
    const n = nodeOf(selUid);
    const e = graph.edges.find(x => x.b === selUid) || null;
    if (selKind === 'edge' && e) return {kind: 'edge', node: n, edge: e};
    if (n && n.here) return {kind: 'mac', node: n};
    if (n && n.role === 'phone') {
      const p = graphPhone(phones, n, graph.nodes);
      return {kind: 'phone', node: n, edge: e, phone: p};
    }
    const c = comps.find(x => x.uid === selUid);
    if (c) return {kind: 'computer', node: n, edge: e, computer: c};
    const d = ((s.household && s.household.devices) || []).find(x => x.uid === selUid);
    return {kind: 'remote', node: n, edge: e, device: d};
  }
  // Pre-catalogue fallback
  if (!selUid || (selUid !== 'here' && !phones.some(p => 'phone:' + p.name === selUid) && !comps.some(c => c.uid === selUid))) {
    const p = phones.find(x => x.live) || phones[0];
    selUid = p ? 'phone:' + p.name : 'here';
    selKind = 'node';
  }
  if (selUid === 'here') return {kind: 'mac', node: null};
  if (selUid.startsWith('phone:')) {
    const p = phones.find(x => 'phone:' + x.name === selUid) || phones[0];
    return {kind: 'phone', node: null, edge: null, phone: p};
  }
  const c = comps.find(x => x.uid === selUid);
  if (c) return {kind: 'computer', node: null, edge: null, computer: c};
  return {kind: 'mac', node: null};
}

function parkDock(keepId = null) {
  const dock = $('netDock');
  if (!dock) return;
  for (const id of ['phoneHealthHost', 'phoneMaintHost', 'macOffloadCard']) {
    if (id === keepId) continue;
    const node = $(id);
    if (node && node.parentElement !== dock) dock.append(node);
  }
}

function insTabBar(items, active) {
  return el('div', {class: 'seg', role: 'tablist'},
    items.map(([id, label]) => el('button', {
      type: 'button', role: 'tab', class: id === active ? 'on' : '',
      'aria-selected': String(id === active),
      onclick: () => setInsTab(id),
    }, label)));
}

let insSig = '', insSelKey = '';
/// The selected device: in short under the map, or whole in Devices, its
/// settings beside its drives.
function renderInspector(s) {
  const brief = hubView === 'map';
  const host = $(brief ? 'hubMini' : 'nodeInspector');
  if (!host) return null;
  // A link is looked at on the map only.
  if (!brief && selKind === 'edge') selKind = 'node';
  if (brief) insTab = 'overview';
  if (!host.querySelector('.net-ins-top')) {
    host.replaceChildren(
      el('div', {class: 'net-ins-top'}),
      el('div', {class: 'net-ins-mount', id: 'insMount'}));
  }
  const topSlot = host.firstElementChild;
  const mount = host.lastElementChild;
  const live = app.live, h = H_();
  if (phoneAsk && h && h.at !== phoneAskAt) phoneAsk = 0;
  const target = resolveSelection(s);
  if (target.kind === 'phone' && !['overview', 'health', 'care'].includes(insTab)) insTab = 'overview';
  else if (target.kind === 'mac' && !['overview', 'offload'].includes(insTab)) insTab = 'overview';
  else if (target.kind !== 'phone' && target.kind !== 'mac') insTab = 'overview';

  let mountId = null, dockScope = null;
  if (target.kind === 'phone' && insTab === 'health') { mountId = 'phoneHealthHost'; dockScope = 'health'; }
  else if (target.kind === 'phone' && insTab === 'care') { mountId = 'phoneMaintHost'; dockScope = 'care'; }
  else if (target.kind === 'mac' && insTab === 'offload') { mountId = 'macOffloadCard'; dockScope = 'offload'; }

  parkDock(mountId);
  if (mountId) {
    const elDock = $(mountId);
    if (elDock && elDock.parentElement !== mount) mount.replaceChildren(elDock);
  } else if (mount.children.length) {
    mount.replaceChildren();
  }

  const b = h && h.battery, st = h && h.storage, ap = h && h.app, m = s.mac || {};
  const on = CORE_SVCS.filter(k => s.services[k] === true).length;
  const up = updateState(s);
  const cu = s.companion_update, cuOut = cu && cu.available && !cu.why_not;
  const hh = householdInfo();
  const meUid = (s.across && s.across.me) || (graph && graph.here) || null;
  const pCtrls = target.kind === 'phone' ? phoneDeviceControls(s) : null;
  const places = s.places || [];
  const insOpt = (title, text, ...right) => row(null, title, text, ...right);

  // Compute dynamic subtitle text cleanly so time/ping ticks patch #insSub in place without rebuilding the panel.
  let subText = null;
  if (target.kind === 'edge') {
    const n = target.node, e = target.edge;
    subText = pathWord(e.path, n.role !== 'phone') + (e.rtt_ms != null ? ' · ' + msText(e.rtt_ms) : '');
  } else if (target.kind === 'phone') {
    const p = target.phone, isLive = p && p.live && live && live.name === p.name, c = p && p.client;
    const fill = fillingWords(s, p && p.name);
    subText = fill
      ? fill
      : isLive
      ? (linked(s) ? 'Live · ' : '') + viaOf(live) + (live.rtt != null ? ' · ' + ms(live.rtt) : '') + ' · ' + ago(live.ago)
      : c ? 'Last seen ' + ago(c.ago) : (target.node && target.node.state === 'asleep' ? 'Asleep · wakeable' : s.away ? s.away.title : 'Not connected');
  } else if (target.kind === 'mac') {
    subText = ['This computer', roleOf(s.role), m.os ? (m.os_name || 'macOS') + ' ' + m.os : null, s.ips.length ? s.ips[0] + ':' + s.port : 'no network'].filter(Boolean).join(' · ');
  } else if (target.kind === 'computer') {
    const c = target.computer;
    subText = roleOf(c.role) + ' · ' + (c.running ? 'Syncing…' : c.error ? c.error : c.synced ? 'Synced ' + agoMs(c.synced) : 'Not synced yet');
  } else {
    const d = target.device || target.node || {role: 'companion'};
    subText = roleOf(d.role) + ' · Reached through another device';
  }

  if (!brief) { paintDevList(s, target); paintDrivesOf(s, target); }
  const place = target.node && target.node.place;

  const selKey = (brief ? 'map|' : '') + target.kind + '|' + ((target.node && target.node.uid) || (target.phone && target.phone.name) || (target.computer && target.computer.uid) || 'here') + '|' + insTab;
  const ov = insTab === 'overview';
  const meAddrs = (hh && hh.me && hh.me.addresses) || (s.ips || []).map(ip => ip + ':' + s.port);
  const nextSig = JSON.stringify([
    selKey,
    acrossSig(), place,
    target.kind === 'edge' ? [target.edge.path, msText(target.edge.rtt_ms), target.edge.relay, target.edge.shared, target.edge.flows, target.node && target.node.wakeable, target.node && target.node.state, target.node && target.node.place] : null,
    target.kind === 'phone' ? [
      target.phone && target.phone.name, !!(target.phone && target.phone.live),
      !!fillingWords(s, target.phone && target.phone.name),
      target.phone && target.phone.client && target.phone.client.cache,
      target.phone && target.phone.client && target.phone.client.app_version,
      target.phone && target.phone.client && viaOf(target.phone.client),
      target.phone?.key?.id, target.node?.hide_seen, target.node?.synced_at, syncAsked(),
      target.node && [target.node.state, target.node.wakeable, ov ? target.node.songs : null, ov ? target.node.behind : null],
      !!live, live && live.name, !!phoneAsk, up && [up.tone, up.label], s.last_client, s.away && [s.away.device, s.away.title, s.away.detail],
      ov && b && [b.level, !!b.charging], ov && st && [st.free, st.total], ov && ap && ap.version,
      ov && pCtrls && pCtrls.sig,
    ] : null,
    target.kind === 'mac' ? [
      s.name, s.role, !!s.server_only, !!macAsk, on, CORE_SVCS.length, meAddrs,
      ov && [places.map(p => [p.key, p.name, p.here !== false]), s.ffmpeg, s.services.offload, s.offload && [!!s.offload.active, s.offload.done, s.offload.total], s.stream_cache?.used, s.version, cuOut && cu.latest],
    ] : null,
    target.kind === 'computer' ? [
      target.computer.name, target.computer.role, target.computer.running, syncAsked(), target.computer.error, target.computer.refused,
      target.computer.address, !!target.computer.away, target.computer.in, target.computer.out,
      target.computer.songs, target.computer.cache, holdsOf(target.computer.uid),
      target.node && target.node.behind,
    ] : null,
  ]);

  if (nextSig === insSig && topSlot.children.length) {
    const subEl = $('insSub');
    if (subEl && subText != null && subEl.textContent !== subText) subEl.textContent = subText;
    return dockScope;
  }
  const animate = selKey !== insSelKey;
  insSelKey = selKey;
  insSig = nextSig;
  const openFolds = animate ? new Set() : new Set([...$('hubDevCtrls').querySelectorAll('details[open]')].map(d => d.id).filter(Boolean));

  const kids = [];
  let ctrls = [];
  const grid = stats => el('div', {class: 'net-ins-grid line'}, stats);
  const placeKv = () => place ? insKv('globe', 'Region', place, null, null, place + ', from its internet address') : null;
  const manage = brief ? btn('Manage', () => showHubView('devices'), 'primary', 'sliders') : null;
  if (target.kind === 'edge') {
    const n = target.node, e = target.edge;
    const pIcon = {cable: 'usb', lan: 'wifi', direct: 'globe', relay: 'server', asleep: 'bell', none: 'alert'}[e.path] || 'wave';
    const pathName = pathWord(e.path, n.role !== 'phone');
    const relayName = e.relay ? (relayPlace(e.relay) || e.relay) : 'Direct';
    kids.push(
      el('div', {class: 'net-ins-head'},
        el('div', {class: 'dev-ico ' + (e.path === 'asleep' || e.path === 'none' ? '' : 'on')}, icon(pIcon)),
        el('div', {class: 'grow', style: 'min-width:0'},
          el('h2', {class: 'ell'}, 'Link to ' + n.name),
          el('div', {class: 'small mute ell', id: 'insSub'}, subText)),
        n.wakeable && n.state !== 'up' ? btn('Wake', () => wakeIt(n.name), 'primary', 'bell') : null,
        btn('Device', () => selectNode(n.uid), 'ghost'),
        more(edgeMenuItems(s, e, n), 'Link menu')),
      el('div', {class: 'net-ins-grid line'},
        insKv(pIcon, 'Path', pathName),
        insKv('clock', 'Latency', e.rtt_ms != null ? msText(e.rtt_ms) : '—'),
        e.relay ? insKv('server', 'Relay', relayName, null, null, e.relay) : null,
        e.shared != null ? insKv('note', 'Shared library', compact(e.shared) + ' tracks') : null));
    // 5.3 direct first: how the tunnel reached it, in one plain line.
    if (e.how) kids.push(el('div', {class: 'small mute', }, e.how));
    if ((e.flows || []).length) {
      kids.push(el('div', {class: 'net-ins-list'},
        ...e.flows.map(f => item('acc', f.what === 'stream' ? 'play' : f.what === 'sync' ? 'refresh' : 'send',
          flowWords(f, n.name), ''))));
    }
  } else if (target.kind === 'phone') {
    const p = target.phone, isLive = p && p.live && live && live.name === p.name;
    const pName = (p && p.name) || (h && h.name) || s.last_client || 'Your phone';
    const pUid = (target.node && target.node.uid) || (p && p.key && p.key.device_id && String(p.key.device_id).replace(/^uid:/, '')) || '';
    const c = p && p.client;
    const away = !isLive && s.away && s.away.device === pName ? s.away : null;
    const pIc = deviceIcon(pUid, 'phone');
    kids.push(
      el('div', {class: 'net-ins-head'},
        fillingWords(s, p && p.name) ? fuelIcon('dev-ico filling') : el('div', {class: 'dev-ico ' + (isLive ? 'on' : '')}, icon(pIc)),
        el('div', {class: 'grow', style: 'min-width:0'},
          el('h2', {class: 'ell'}, pName),
          el('div', {class: 'small mute ell', id: 'insSub'}, subText)),
        brief ? null : insTabBar([['overview', 'Overview'], ['health', 'Health & Charts'], ['care', 'Upkeep & Backup']], insTab),
        isLive ? refreshBtn(phoneAsk ? 'Asking ' + pName + ' for a fresh report…' : 'Ask ' + pName + ' for a fresh report', !!phoneAsk, refreshPhone) : null,
        up ? el('button', {class: 'badge ' + up.tone, onclick: () => go('tools/updates')}, up.label) : isLive ? badge('Connected', 'ok') : badge(target.node && target.node.state === 'asleep' ? 'Asleep' : 'Away'),
        target.node && target.node.wakeable && target.node.state !== 'up' ? btn('Wake', () => wakeIt(pName), brief ? 'ghost' : 'primary', 'bell') : null,
        manage,
        more(p ? phoneItems(p, target.node) : [{label: 'Add a device', icon: 'plus', run: () => openAdd()}], 'Phone actions')),
      );
    if (insTab === 'overview') {
      const stats = [];
      if (isLive && b && b.level != null) {
        const sev = (b.level < 15 ? 'bad' : b.level < 30 ? 'warn' : 'ok') + (b.charging ? ' charging' : '');
        stats.push(insKv(b.charging ? 'bolt' : 'battery', 'Battery', b.level + '%' + (b.charging ? ' · charging' : ''), meter([[b.level, sev]], 'thin'), () => setInsTab('health'), 'Health & Charts', {cls: b.charging ? 'charging' : ''}));
      }
      if (isLive && st && st.total) {
        const pct = pctOf(st.total - st.free, st.total);
        stats.push(insKv('disk', 'Storage', size(st.free) + ' free', meter([[pct, pct > 92 ? 'bad' : pct > 80 ? 'warn' : '']], 'thin'), () => setInsTab('health'), 'Health & Charts'));
      }
      const appV = (c && c.app_version) || (ap && ap.version);
      if (appV && !brief) stats.push(insKv('phone', 'Mai An', ver(appV), null, 'tools/updates', 'Updates'));
      if (!brief && c && c.cache != null) stats.push(insKv('box', 'Stream cache', cacheSize(c.cache), null, null, 'Cache used on phone'));
      if (target.node && target.node.songs != null) {
        if (target.node.synced_at) stats.push(insKv('refresh', 'Last sync', agoMs(target.node.synced_at)));
        const syncTxt = target.node.behind === 0 ? 'In sync' : target.node.behind > 0 ? compact(target.node.behind) + ' behind' : 'Ready';
        stats.push(insKv('note', 'Songs on it', songsOf(target.node.songs), null, () => go('library'), syncTxt));
      }
      if (place) stats.push(placeKv());
      ctrls = [
        away ? insOpt(away.title, away.detail) : null,
        ...(isLive && pCtrls ? phoneSettingsNodes(pUid || pName, pCtrls) : []),
        pUid ? iconControl(pUid) : null,
      ];
      kids.push(stats.length ? grid(stats) : el('div', {class: 'small mute'}, 'Battery, storage and version show here once it connects.'));
    }
  } else if (target.kind === 'mac') {
    const o = s.offload || {};
    const offloadLabel = !s.ffmpeg ? 'ffmpeg missing' : o.active && o.total ? Math.round(o.done / o.total * 100) + '% analysing' : s.services.offload ? 'Ready' : 'Off';
    const meIc = deviceIcon(meUid, s.role === 'server' ? 'server' : 'desktop');
    const driveNames = places.map(p => p.name).filter(Boolean).join(', ');
    const driveVal = places.length ? (places.length === 1 ? (places[0].name || '1 drive') : places.length + ' drives') : 'None yet';
    kids.push(
      el('div', {class: 'net-ins-head'},
        el('div', {class: 'dev-ico on mac'}, icon(meIc)),
        el('div', {class: 'grow', style: 'min-width:0'},
          el('h2', {class: 'ell'}, s.name),
          el('div', {class: 'small mute ell', id: 'insSub'}, subText)),
        brief ? null : insTabBar([['overview', 'Overview'], ['offload', 'Acoustic Analysis']], insTab),
        refreshBtn('Check this computer again', macAsk, refreshMac),
        on === CORE_SVCS.length ? null : el('button', {class: 'badge warn', onclick: () => go('settings/mac')}, on + '/' + CORE_SVCS.length + ' on'),
        manage,
        more(hubItems(s), 'Computer actions')),
      );
    if (insTab === 'overview') {
      const stats = [
        brief ? insKv('disk', 'Drives', driveVal, null, () => showHubView('devices'), driveNames || 'Manage drives') : null,
        target.node && target.node.songs != null ? insKv('note', 'Songs on it', songsOf(target.node.songs), null, () => go('library')) : null,
        brief ? null : insKv('wave', 'Analysis engine', offloadLabel, null, () => setInsTab('offload'), 'Acoustic Analysis'),
        brief ? null : insKv('sliders', 'Services', on + ' of ' + CORE_SVCS.length + ' active', null, 'settings/mac', 'Services on this computer'),
        insKv('box', 'Companion', 'v' + s.version + (cuOut ? ' → ' + cu.latest : ''), null, 'settings/selfupdate', 'Companion updates'),
        placeKv(),
      ].filter(Boolean);
      ctrls = [
        roleControl(s, {uid: null, name: s.name, role: s.role, locked: !!s.server_only}),
        insOpt('Address', meAddrs.length ? meAddrs.join(' or ') : 'No network address'),
        s.stream_cache ? insOpt('Stream cache', cacheSize(s.stream_cache.used || 0) + ' used', clearCacheButton(s.stream_cache.used)) : null,
        meUid ? iconControl(meUid) : null,
      ];
      kids.push(grid(stats));
    }
  } else if (target.kind === 'computer') {
    const c = target.computer, n = target.node, onC = !c.error && c.synced && Date.now() - c.synced < 11 * 60e3;
    const cIc = deviceIcon(c.uid, c.role === 'server' ? 'server' : 'desktop');
    const synced = c.synced ? 'Synced ' + agoMs(c.synced) : 'Not synced yet';
    const stats = [];
    if (c.songs != null) stats.push(insKv('note', 'Songs', compact(c.songs)));
    if (n && n.behind != null) stats.push(insKv('refresh', 'Sync state', n.behind === 0 ? 'In sync' : compact(n.behind) + ' behind'));
    if (c.cache != null) stats.push(insKv('box', 'Stream cache', cacheSize(c.cache)));
    if (place) stats.push(placeKv());
    ctrls = [
      c.error ? insOpt(c.refused ? 'It no longer knows this computer' : 'Could not reach it', c.error) : null,
      roleControl(s, {uid: c.uid, name: c.name, role: c.role}),
      holdsOf(c.uid) ? insOpt('Songs on it', holdsOf(c.uid)) : null,
      insOpt('Library', synced + (c.in || c.out ? ' · ' + (c.in || 0) + ' in, ' + (c.out || 0) + ' out' : ''), btn('Sync now', syncAll, 'ghost', 'refresh')),
      c.away ? insOpt('Encrypted link', 'On another network. The connection is encrypted.') : insOpt('Address', c.address || '—'),
      iconControl(c.uid),
    ];
    kids.push(
      el('div', {class: 'net-ins-head'},
        el('div', {class: 'dev-ico ' + (onC ? 'mac' : '')}, icon(cIc)),
        el('div', {class: 'grow', style: 'min-width:0'},
          el('h2', {class: 'ell'}, c.name),
          el('div', {class: 'small mute ell', id: 'insSub'}, subText)),
        manage,
        more(computerItems(c, n), 'Computer actions')),
      stats.length ? grid(stats) : null);
  } else {
    const d = target.device || target.node || {name: 'Device', role: 'companion'};
    kids.push(
      el('div', {class: 'net-ins-head'},
        el('div', {class: 'dev-ico'}, icon(d.kind === 'phone' ? 'phone' : 'chip')),
        el('div', {class: 'grow', style: 'min-width:0'},
          el('h2', {class: 'ell'}, d.name),
          el('div', {class: 'small mute ell', id: 'insSub'}, subText)),
        btn('Add a device', () => openAdd(), 'primary', 'plus'),
        d.uid ? more([{label: 'Forget this device…', icon: 'trash', danger: true, run: () => forget({uid: d.uid, name: d.name, only: target.node?.only_here})}], 'Device actions') : null),
      el('div', {class: 'small mute'}, d.name + ' is reached through another device. Pair it here to connect directly.'));
  }
  const wrap = el('div', {class: (animate ? 'net-ins-anim ' : '') + 'stack', style: 'gap:12px'}, kids);
  for (const id of openFolds) {
    const det = wrap.querySelector('#' + CSS.escape(id));
    if (det) { det.open = true; det.classList.add('was-open'); }
  }
  topSlot.replaceChildren(wrap);
  if (!brief) paintControls(ctrls.filter(Boolean), openFolds);
  return dockScope;
}

/// The selected device's settings, beside its drives.
function paintControls(rows, openFolds) {
  const box = $('hubDevCtrls');
  box.hidden = !rows.length;
  box.replaceChildren(rows.length ? section('Settings', null, ...rows) : '');
  for (const id of openFolds) {
    const det = box.querySelector('#' + CSS.escape(id));
    if (det) { det.open = true; det.classList.add('was-open'); }
  }
}

/// Only the drives of the device that is open: this computer's, or the
/// connected phone's. Another computer keeps its own.
function paintDrivesOf(s, target) {
  const over = insTab === 'overview', mine = $('layMine'), ph = $('layPhone');
  const isPhone = target.kind === 'phone' && !!app.live && target.phone && target.phone.name === app.live.name;
  if (mine) mine.hidden = target.kind !== 'mac';
  if (ph) ph.hidden = !isPhone;
  $('layBody').hidden = target.kind !== 'mac' && !isPhone;
  $('hubDevCols').hidden = !over;
}

let devListSig = '';
function paintDevList(s, target) {
  const box = $('hubDevList');
  const rows = graph && nodeOf(graph.here)
    ? graph.nodes.map(n => {
      const e = graph.edges.find(x => x.b === n.uid);
      const said = n.here ? 'This computer' : n.state === 'up' ? 'Online' + (e && e.path ? ' · ' + pathWord(e.path, n.role !== 'phone') : '') : n.state === 'asleep' ? 'Asleep' : n.seen ? 'Seen ' + agoMs(n.seen) : 'Not seen yet';
      return [n.uid, n.name, said, deviceIcon(n.uid, n.role === 'phone' ? 'phone' : n.role === 'server' ? 'server' : 'desktop'), n.here || n.state === 'up'];
    })
    : [['here', s.name, 'This computer', 'desktop', true],
      ...phonesOf(s).map(p => ['phone:' + p.name, p.name, p.live ? 'Online' : 'Away', 'phone', p.live]),
      ...((s.household && s.household.computers) || []).map(c => [c.uid, c.name, roleOf(c.role), 'desktop', !c.error])];
  const sel = (target.node && target.node.uid) || selUid, sig = JSON.stringify([rows, sel]);
  if (sig === devListSig) return;
  devListSig = sig;
  const focused = box.contains(document.activeElement) ? document.activeElement.dataset.uid : null;
  box.replaceChildren(...rows.map(([uid, name, said, ic, up]) => el('button', {
    type: 'button', class: 'hub-dev-row' + (uid === sel ? ' on' : ''), 'data-uid': uid, 'aria-current': uid === sel ? 'true' : null, onclick: () => selectNode(uid),
  }, el('span', {class: 'dev-ico' + (up ? ' on' : '')}, icon(ic)),
    el('span', {class: 'grow', style: 'min-width:0'}, el('b', {class: 'ell', title: name}, name), el('small', {class: 'ell'}, said)))));
  if (focused) [...box.children].find(b => b.dataset.uid === focused)?.focus();
}

function edgeMenuItems(s, e, n) {
  return [
    {note: n.name + ': ' + pathWord(e.path, n.role !== 'phone') + (e.rtt_ms != null ? ' · ' + msText(e.rtt_ms) : '')},
    e.relay ? {note: 'Relay: ' + relayPlace(e.relay) + ' (' + e.relay + ')'} : null,
    e.shared != null ? {note: compact(e.shared) + ' songs on both'} : null,
    '-',
    n.wakeable && n.state !== 'up' ? {label: 'Wake it', icon: 'bell', run: () => wakeIt(n.name)} : null,
    {label: 'The whole link journal', icon: 'list', run: () => go('tools/activity')},
  ];
}

export function renderAttention(s) {
  const live = app.live;
  const out = [];
  for (const [cls, ic, t, d] of healthWarnings(s)) out.push(item(cls, ic, t, d, btn('Health', () => go('hub/health'), 'ghost')));
  const u = s.update.current, st = (s.update.phone && s.update.phone.state) || '';
  if (st === 'failed') out.push(item('bad', 'alert', 'The app update failed on the phone', s.update.phone.error || '', btn('Updates', () => go('tools/updates'), 'ghost')));
  else if (u && live && live.app_version && live.app_version !== u.version_name + '+' + u.version_code && st !== 'installed') out.push(item('warn', 'down', 'Mai An ' + u.version_name + ' (' + u.version_code + ') is waiting on the phone', 'The phone runs ' + ver(live.app_version) + '. It asks before installing.', btn('Updates', () => go('tools/updates'), 'ghost')));
  if (live && live.link_ok === false) out.push(item('bad', 'phone', live.name + ' is too old for this Companion', 'It runs ' + ver(live.app_version || '?') + ' and stays paired, but nothing syncs until it installs the update offered here.', btn('Updates', () => go('tools/updates'), 'ghost')));
  if (s.library.failures.length) out.push(item('bad', 'list', 'The phone refused a playlist edit', s.library.failures[s.library.failures.length - 1].error, btn('Playlists', () => go('library/playlists'), 'ghost')));
  if (!s.ffmpeg) out.push(item('warn', 'wrench', 'ffmpeg is missing', 'Analysis and AAC conversion are off. Install it with: ' + installHint('ffmpeg')));
  if (!s.services.phone) out.push(item('warn', 'phone', 'The phone connection is off', 'The phone can\'t reach this computer', btn('Settings', () => go('settings/mac.phone'), 'ghost')));
  if (s.build.phase === 'failed') out.push(item('bad', 'wrench', 'The last build failed', s.build.error || '', btn('Updates', () => go('tools/updates'), 'ghost')));
  fill('attention', out);
  $('sec-attention').hidden = !out.length;
  return out.map(x => x.querySelector('.thumb')?.classList.contains('bad') ? 'bad' : 'warn');
}

// ── Log ── One box: what this computer did (Activity) and the link
// journal from both sides (Link logs), filtered by kind and device.
let logSince = 0, logSig = '';
const logFmt = t => new Date(t).toLocaleString([], {month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit'});

function logLines(s) {
  const type = $('logType').value, dev = $('logDev').value;
  const out = [];
  if (type !== 'link') for (const l of (s ? s.log : [])) out.push({at: l.at, dev: HERE, kind: 'app', text: l.text, bad: false});
  if (type !== 'app') for (const e of jrn) out.push({at: e.at, dev: e.dev || HERE, kind: e.kind, text: journalText(e), bad: /down|miss|lost|sleep/.test(e.kind), seq: e.seq, data: e.data});
  return out.filter(l => l.at > logSince && (dev === 'all' || l.dev === dev))
    .sort((a, b) => a.at - b.at || (a.seq || 0) - (b.seq || 0));
}

export function renderLog(s) {
  const pick = $('logDev'), have = [...pick.options].map(o => o.value);
  for (const d of [HERE, ...new Set(jrn.map(e => e.dev || HERE))]) if (!have.includes(d)) { pick.append(el('option', {value: d}, d)); have.push(d); }
  const lines = logLines(s);
  const last = lines.length ? lines[lines.length - 1] : null;
  const sig = $('logType').value + '|' + pick.value + '|' + logSince + '|' + lines.length + '|' + (last ? last.at + ':' + (last.seq || '') : '');
  if (sig === logSig) return;
  logSig = sig;
  const L = $('log'), stick = L.scrollTop + L.clientHeight >= L.scrollHeight - 8;
  const many = pick.value === 'all';
  L.replaceChildren(...lines.slice(-800).map(l => el('div', {class: l.bad ? 'bad' : ''},
    el('time', {}, logFmt(l.at)), many ? el('b', {style: 'flex:none'}, l.dev) : null, l.text)));
  if (!lines.length) L.append(el('div', {class: 'faint'}, 'Nothing yet.'));
  if (stick) L.scrollTop = L.scrollHeight;
}

function copyLog() {
  const lines = logLines(app.S).map(l => new Date(l.at).toISOString() + '\t' + l.dev + '\t' + l.kind + '\t' + (l.data ? JSON.stringify(l.data) : l.text));
  copyText(lines.join('\n'), lines.length + ' log lines copied');
}

// ── Link journal (5.1 N0) ── Both sides of each drop on one time line,
// pulled while the Activity tab is open.
let jrn = [], jrnLast = 0, jrnBusy = false;
const HERE = 'This computer';

// [now]: drawing the tab (even in a window not shown yet); the timer
// pulls only while it can be seen.
async function pullJournal(now) {
  if (jrnBusy || !sysOn('diagnostics') || (!now && document.hidden)) return;
  jrnBusy = true;
  try {
    const r = await get('/api/link/journal' + (jrnLast ? '?since=' + jrnLast : ''));
    if (r && Array.isArray(r.events)) {
      if (r.last < jrnLast) jrn = [];
      jrn = jrn.concat(r.events).slice(-2000);
      jrnLast = r.last;
      renderLog(app.S);
    }
  } catch (_) {
  } finally { jrnBusy = false; }
}

const onOff = v => v ? 'on' : 'off';
/// One event in words.
export function journalText(e) {
  const d = e.data || {}, mine = !e.dev;
  switch (e.kind) {
    case 'link.up': return mine ? d.peer + ' connected over ' + d.via + (d.replaced ? ' (took over its older link)' : '') : 'Connected to ' + d.peer + ' over ' + d.via;
    case 'link.down':
      if (mine) return d.peer + '\'s link ended' + (d.code === 1000 ? ': ' + (d.reason || 'closed') : ' (lost' + (d.code ? ', code ' + d.code : '') + ')');
      return 'Disconnected: ' + (d.reason || '?');
    case 'wake': return ({sent: 'Woke the phone', waking: 'Already waking the phone', gone: 'The phone can no longer be woken (the app was removed or reset)'}[d.result] || ('Could not wake the phone: ' + String(d.result).replace(/^failed: /, ''))) + (d.why ? ' · ' + d.why : '');
    case 'phone.woken': return 'Woken' + (d.by ? ' by ' + d.by : '');
    case 'live.up': return 'Live link up' + (d.reconnected ? ' (again)' : '');
    case 'live.down': return 'Live link down';
    case 'path': return 'Remote path: ' + (d.kind || d.label || 'none') + (d.rtt_ms != null ? ' · ' + Math.round(d.rtt_ms) + ' ms' : '') + (d.was ? ' (was ' + d.was + ')' : '');
    case 'p2p.conn.up': return 'Tunnel connected' + (d.path ? ' · ' + d.path : '') + (d.rtt_ms != null ? ' · ' + Math.round(d.rtt_ms) + ' ms' : '');
    case 'p2p.conn.down': return 'Tunnel closed' + (d.why ? ': ' + d.why : '');
    case 'p2p.path.selected': return 'Tunnel now ' + (d.path === 'relay' ? 'relayed' : 'direct') + (d.addr ? ' via ' + d.addr : '') + (d.rtt_ms != null ? ' · ' + Math.round(d.rtt_ms) + ' ms' : '');
    case 'p2p.path.closed': return 'Tunnel path closed: ' + (d.path || '') + (d.addr ? ' ' + d.addr : '');
    case 'p2p.path.open': return 'Tunnel path opened: ' + (d.path || '') + (d.addr ? ' ' + d.addr : '');
    case 'p2p.net.change': return 'Tunnel told the network changed';
    case 'p2p.missed': return d.n + ' tunnel events missed';
    case 'net':
      if (d.ifaces) return 'Network: ' + (d.ifaces.join(', ') || 'none');
      if (d.error) return 'Network watch failed: ' + d.error;
      return 'Network: ' + d.transport + (d.under ? ' over ' + d.under : '') + (d.transport !== 'none' && d.validated === false ? ' (no internet)' : '') + (d.metered ? ' · metered' : '') + (d.iface ? ' · ' + d.iface : '');
    case 'screen': return 'Screen ' + onOff(d.on);
    case 'idle': return d.doze != null ? 'Doze ' + onOff(d.doze) : 'Light Doze ' + onOff(d.light);
    case 'power': return d.saver != null ? 'Battery Saver ' + onOff(d.saver) : (d.charging ? 'Charger in' : 'Charger out') + (d.battery != null ? ' · ' + d.battery + '%' : '');
    case 'keepalive.miss': if (d.why) return 'Checked at once (' + d.why + '): no answer' + (d.error ? ', ' + d.error : ''); return 'Ping missed (' + d.n + (d.live ? ', live' : '') + (d.background ? ', background' : '') + '): ' + (d.error || '');
    case 'sleep': return 'This computer slept or froze for ' + Math.round(d.gap_ms / 1000) + ' s';
    case 'sleep.idle': return 'Sync paused after ' + d.minutes + ' min idle';
    case 'reach': return 'Stay reachable ' + onOff(d.on) + (d.why ? ' (' + d.why + ')' : '');
    case 'app.start': return 'App started' + (d.reason ? ' (' + d.reason + ')' : '') + (d.bucket ? ' · standby ' + d.bucket : '') + (d.exempt != null ? ' · battery exempt ' + (d.exempt ? 'yes' : 'no') : '') + (d.os ? ' · ' + d.os : '');
  }
  const rest = Object.entries(d).filter(([k]) => k !== 'rseq').map(([k, v]) => k + '=' + (typeof v === 'object' ? JSON.stringify(v) : v)).join(' ');
  return e.kind + (rest ? ' ' + rest : '');
}

// ── Mirror exceptions (Diagnostics) ──
let excAt = 0, excBusy = false, excSig = '', excData = null;

async function pullExceptions(force = false) {
  if (excBusy) return;
  if (!force && Date.now() - excAt < 15000 && excData !== null) return;
  excBusy = true;
  try {
    const h = await get('/api/library/health');
    excData = h.exceptions || [];
    excAt = Date.now();
    drawDiagExceptions();
  } catch (_) {
  } finally { excBusy = false; }
}

function renderDiagExceptions(s) {
  const key = JSON.stringify((s.places || []).map(p => [p.key, p.songs, p.exceptions || 0, p.here]));
  if (key !== excSig) {
    excSig = key;
    pullExceptions(true);
  } else {
    pullExceptions(false);
  }
}

function drawDiagExceptions() {
  const box = $('diagExceptions');
  if (!box) return;
  const list = excData || [];
  const total = list.reduce((a, e) => a + (e.n || 0), 0);
  fill('excRight', total ? badge(songsOf(total), 'warn') : badge('All matched', 'ok'));
  if (!list.length) {
    fill(box, el('div', {class: 'rep-none'}, icon('check'), el('span', {}, el('b', {}, 'No mirror exceptions.'), ' Every mirror drive matches its source.')));
    return;
  }
  const host = (app.S && app.S.name) || 'This computer';
  fill(box, ...list.map(exc => {
    const from = exc.drive_name || (host + '’s own disk');
    const summary = [
      songsOf(exc.n) + ' on ' + from + ' not on ' + exc.source_name,
      exc.bytes ? size(exc.bytes) : null,
      exc.movable ? songsOf(exc.movable) + ' can move' : null,
      exc.lossy_only ? songsOf(exc.lossy_only) + ' lossy' : null,
    ].filter(Boolean).join(' · ');
    return el('div', {class: 'diag-exc-group'},
      el('div', {class: 'diag-exc-head'}, el('b', {}, from + ' → ' + exc.source_name), el('span', {class: 'small mute'}, summary)),
      renderExceptionsPanel(exc, {onDone: () => pullExceptions(true)}));
  }));
}

// ── Problem reports ──
let repOpen = null, repBase = null, repMarking = false, repInView = false;
const repText = {};

export function renderReportsSeen(s) {
  const R = s.reports, here = sysOn('diagnostics') && repInView && !document.hidden;
  if (!here) repBase = null;
  else if (R.unseen && !repMarking) {
    if (repBase == null) repBase = R.seen_at;
    repMarking = true;
    post('/api/report/seen').finally(() => { repMarking = false; });
  }
}

export function renderReports(s) {
  const R = s.reports, base = repBase ?? R.seen_at;
  fill('repRight', R.items.length ? btn('Clear all', async () => {
    const ok = await confirmPrompt({
      title: 'Delete all reports?',
      message: 'Delete all ' + R.total + ' reports stored on this computer?',
      confirm: 'Delete all',
      cancel: 'Cancel',
      danger: true,
    });
    if (ok) post('/api/report/clear');
  }, 'ghost danger') : null);
  const sig = R.items.map(r => r.id).join() + '|' + repOpen + '|' + base + '|' + (repOpen && repText[repOpen] ? 1 : 0);
  if (sig === app.repSig) return;
  app.repSig = sig;
  // Nothing to read: one quiet line, not a big empty card (5.3 fixes T4).
  if (!R.items.length) { fill('reports', el('div', {class: 'rep-none'}, icon('check'), el('span', {}, el('b', {}, 'No errors.'), ' Any the phone catches land here by themselves.'))); return; }
  fill('reports', R.items.map(r => {
    const isNew = r.at > base, open = repOpen === r.id;
    const row = el('div', {class: 'item', style: 'cursor:pointer', onclick: () => toggleReport(r.id)},
      el('div', {class: 'thumb ' + (r.kind === 'error' ? 'bad' : 'warn')}, icon('alert')),
      el('div', {class: 't'}, el('b', {}, r.title), el('small', {}, [(r.kind === 'error' ? 'Caught error' : 'Reported'), r.device, r.app_version, agoMs(r.at), r.count > 1 ? r.count + '×' : null, r.log_lines + ' log lines'].filter(Boolean).join(' · '))),
      isNew ? badge('New', 'bad') : null);
    if (!open) return row;
    return el('div', {}, row, el('pre', {class: 'reptext'}, repText[r.id] || 'Loading…'),
      el('div', {class: 'btns', style: 'margin-bottom:10px'}, btn('Copy report', () => copyReport(r.id), 'primary'),
        more([revealItem(() => post('/api/report/reveal', {id: r.id})), '-',
          {label: 'Delete report', icon: 'trash', danger: true, run: () => { repOpen = null; post('/api/report/delete', {id: r.id}); }}], 'More for this report')));
  }));
}

async function toggleReport(id) {
  repOpen = repOpen === id ? null : id;
  if (repOpen && !repText[id]) { const r = await post('/api/report/text', {id}); if (r.text) repText[id] = r.text; }
  if (app.S) renderReports(app.S);
}

async function copyReport(id) {
  const t = repText[id] || (await post('/api/report/text', {id})).text;
  if (!t) return;
  copyText(t, 'Report copied: paste it into an issue or a chat');
}


export function initDevices() {
  const refreshHub = () => {
    if (!app.S || !netOn()) return;
    renderInspector(app.S);
    resolveHubKey();
  };
  onPhoneControls(refreshHub);
  onHousehold(refreshHub);
  onAcross(refreshHub);
  $('logClear').addEventListener('click', () => {
    const lines = logLines(app.S);
    if (lines.length) { logSince = lines[lines.length - 1].at; renderLog(app.S); }
  });
  for (const id of ['logType', 'logDev']) $(id).addEventListener('change', () => renderLog(app.S));
  $('logCopy').addEventListener('click', copyLog);
  new IntersectionObserver(es => {
    repInView = es.some(e => e.isIntersecting);
    if (repInView && app.S) renderReportsSeen(app.S);
  }, {threshold: 0.25}).observe($('repCard'));
  setInterval(() => {
    if (app.S && !document.hidden && sysOn('diagnostics')) renderLog(app.S);
  }, 30000);
  setInterval(() => pullJournal(false), 3000);
}
''';
