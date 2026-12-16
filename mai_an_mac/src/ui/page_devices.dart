/// Network page module (`/js/pages/devices.js`; Devices before 5.0 C2): the
/// household as a picture (this computer wired to each phone and computer,
/// with how it is reached and its delay), one card per device and what
/// needs a look, then one tab
/// at a time: Phone health, Maintenance (phone.js), Updates (updates.js),
/// Problem reports, Transfers (transfers.js, its own page before 4.2.0) and
/// Activity.
const uiPageDevicesJs = r'''
import {app} from '/js/state.js';
import {
  $, post, get, el, icon, size, ago, agoMs, fill, badge, item, btn, go, meter, pctOf,
  viaOf, linked, healthWarnings, H_, ver, copyText, more, empty, notify,
  openMenu, compact, sv,
} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';
import {revealItem, installHint} from '/js/core.js';
import {clearCacheButton, cacheSize} from '/js/household.js';
import {renderPhone} from '/js/pages/phone.js';
import {renderUpdates} from '/js/pages/updates.js';
import {renderTransfers} from '/js/pages/transfers.js';
import {drawGraph, LENSES, pathWord, msText, rateText, relayPlace, keepFormatLabel} from '/js/netgraph.js';

// ── Tabs ── `#devices/<tab>` picks one; a section link such as
// `#devices/care` opens the tab that holds it. The last tab is remembered.
const TABS = ['health', 'care', 'updates', 'reports', 'transfers', 'activity'];
const TAB_OF = {health: 'health', care: 'care', maint: 'care', upkeep: 'care', updates: 'updates', reports: 'reports', transfers: 'transfers', received: 'transfers', activity: 'activity', log: 'activity'};
let devTab = TABS.includes(localStorage.getItem('maian.devtab')) ? localStorage.getItem('maian.devtab') : 'health';
let devSub = null;

function paintTabs(s) {
  if (app.sub !== devSub) { devSub = app.sub; if (TAB_OF[app.sub]) devTab = TAB_OF[app.sub]; }
  for (const b of $('devTabs').children) {
    const on = b.dataset.tab === devTab;
    b.classList.toggle('on', on);
    b.setAttribute('aria-selected', String(on));
  }
  for (const p of document.querySelectorAll('.dev-panel')) p.hidden = p.dataset.tab !== devTab;
  const up = updateState(s), R = s.reports;
  const count = (id, text, cls) => { const e = $(id); e.textContent = text || ''; e.className = 'count' + (cls ? ' ' + cls : ''); };
  count('tabAct', (s.streams || []).length, 'acc');
  count('tabUpd', up ? '●' : '', up && up.tone === 'bad' ? 'bad' : 'acc');
  count('tabRep', R.unseen || R.total || '', R.unseen ? 'bad' : '');
}

function showTab(t) {
  if (!TABS.includes(t)) return;
  const bar = $('devTabs'), barTop = parseFloat(getComputedStyle(bar).top) || 0;
  const stuck = bar.getBoundingClientRect().top <= barTop + 0.5 && window.scrollY > 0;
  devTab = devSub = app.sub = t;
  localStorage.setItem('maian.devtab', t);
  history.replaceState(null, '', '#devices/' + t);
  if (app.S) renderDevices(app.S);
  // Keep the bar where it was: a new tab starts at its top, not mid-way.
  if (stuck) window.scrollTo(0, bar.parentElement.querySelector('.dev-panel:not([hidden])').offsetTop - bar.offsetHeight - barTop - 8);
}

export function renderDevices(s) {
  paintTabs(s);
  renderNet(s);
  renderCards(s);
  renderAttention(s);
  if (devTab === 'health' || devTab === 'care' || devTab === 'activity') renderPhone(s, devTab);
  if (devTab === 'updates') renderUpdates(s);
  if (devTab === 'reports') renderReports(s);
  if (devTab === 'transfers') renderTransfers(s);
  if (devTab === 'activity') { renderCache(s); pullJournal(true); renderLog(s); }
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
  return spoke(p.live ? '' : 'off', wire, node('phone', p.live ? 'on' : '', p.name, sub, e => phoneMenu(e.currentTarget, p)));
}

const ROLE = {server: 'Server', companion: 'Companion', phone: 'Phone'};
const roleOf = r => ROLE[r] || 'Companion';

function computerSpoke(c) {
  const on = !c.error && c.synced && Date.now() - c.synced < 11 * 60e3;
  const parts = [];
  if (c.songs != null) parts.push(compact(c.songs) + ' songs');
  if (c.cache > 0) parts.push(cacheSize(c.cache) + ' cached');
  if (c.free != null) parts.push(size(c.free) + ' free');
  const sub = roleOf(c.role) + ' · ' + (c.running ? 'Syncing…' : c.error ? c.error : parts.join(' · ') || (c.synced ? 'Synced ' + agoMs(c.synced) : 'Not synced yet'));
  const wire = c.error ? 'not reached' : [c.address, ms(c.rtt)].filter(Boolean).join(' · ');
  return spoke(c.error ? 'bad' : on ? '' : 'off', wire, node('chip', on ? 'mac' : '', c.name, sub, e => computerMenu(e.currentTarget, c)));
}

const hubItems = s => [
  roleItem(null, s.name, s.role),
  '-',
  {label: 'Pair a phone or computer', icon: 'plus', run: () => go('settings/household')},
  {label: 'Services on this computer', icon: 'wrench', run: () => go('settings/mac')},
  {label: 'Other devices in a browser', icon: 'external', run: () => go('settings/page')},
];

// ── The household as a graph (5.1 N5) ── Fetched from /api/network/graph
// on each state change (at most every 1.5 s, the last change always
// fetched); the spoke picture above stays for a catalogue not open yet.
let graph = null, graphBusy = false, graphAgain = false, graphAt = 0, graphNetSig = '';
let lens = LENSES.some(([k]) => k === localStorage.getItem('maian.netlens')) ? localStorage.getItem('maian.netlens') : 'links';

function netSigOf(s) {
  if (!s) return '';
  const cls = (s.clients || []).map(c => `${c.name}:${c.via}:${c.rtt}:${c.ago < 90 ? 1 : 0}:${c.cache || 0}`).join(',');
  const comps = ((s.household && s.household.computers) || []).map(c => `${c.uid}:${c.role}:${!!c.running}:${c.rtt}:${c.error || ''}:${c.synced || 0}`).join(',');
  const st = (s.streams || []).map(x => `${x.id || x.key || ''}:${x.rate || 0}`).join(',');
  const off = s.offload ? `${!!s.offload.active}:${s.offload.done || 0}:${s.offload.total || 0}` : '';
  return `${s.role || ''}|${s.songs || 0}|${cls}|${comps}|${st}|${off}|${s.remote ? s.remote.state || '' : ''}`;
}

async function pullGraph(force = false) {
  if (document.hidden || document.body.dataset.page !== 'devices') return;
  const sig = netSigOf(app.S);
  const due = force || sig !== graphNetSig || (Date.now() - graphAt >= 15000);
  if (!due && graph) return;
  if (graphBusy) { graphAgain = true; return; }
  graphBusy = true; graphAgain = false;
  try {
    const wait = 1500 - (Date.now() - graphAt);
    if (wait > 0 && !force) await new Promise(r => setTimeout(r, wait));
    graphAt = Date.now();
    graphNetSig = netSigOf(app.S);
    const g = await get('/api/network/graph');
    graph = g && Array.isArray(g.nodes) && g.nodes.length ? g : null;
  } catch (_) {
  } finally { graphBusy = false; }
  if (app.S && document.body.dataset.page === 'devices') renderNet(app.S, true);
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

const LEGEND = [['cable', 'Cable'], ['lan', 'Wi-Fi'], ['direct', 'Direct'], ['relay', 'Relay'], ['asleep', 'Asleep'], ['none', 'Not reached']];

function legend() {
  return el('div', {class: 'ng-legend'}, LEGEND.map(([p, label]) => {
    const s = sv('svg', {viewBox: '0 0 26 8', width: '26', height: '8', class: 'ng-edge p-' + p});
    s.append(sv('path', {class: 'ng-line', d: 'M1 4H25'}));
    return el('span', {}, s, label);
  }));
}

let graphRenderSig = '';
function renderGraph(s) {
  const host = $('netMap');
  if (!host.classList.contains('ng-card')) {
    host.className = 'card net ng-card';
    host.replaceChildren(
      el('div', {class: 'ng-head'}, el('div', {class: 'ng-lens'}), el('div', {class: 'ng-legend-slot'})),
      el('div', {class: 'ng-stage'}),
      el('div', {class: 'ng-foot small mute'}));
    graphRenderSig = '';
  }
  const [head, stage, foot] = host.children;
  syncLensBar(head.firstChild);
  if (head.lastChild.dataset.lens !== lens) {
    head.lastChild.dataset.lens = lens;
    head.lastChild.replaceChildren(lens === 'links' ? legend() : el('span', {class: 'small mute'}, {
      sync: 'The ring fills as a device catches up with every change.',
      music: 'Edges thicken with songs two devices share.',
      activity: 'What moves now: streams and transfers.',
    }[lens] || ''));
  }
  const gSig = lens + '|' + JSON.stringify(graph);
  if (gSig !== graphRenderSig || !stage.querySelector('svg.ng')) {
    graphRenderSig = gSig;
    drawGraph(stage, graph, lens, {node: (n, at) => nodeMenu(s, n, at), edge: (e, n, at) => edgeMenu(s, e, n, at)});
  }
  const others = graph.nodes.length - 1;
  const footMsg = others ? 'Click a device or a link for what you can do with it.' : 'Nothing paired yet. Pair a phone, or add a computer in Settings → Household.';
  if (foot.textContent !== footMsg) foot.textContent = footMsg;
}

const nodeOf = uid => graph && graph.nodes.find(n => n.uid === uid);

function nodeSummary(n, e) {
  const parts = [];
  if (!n.here) parts.push(e ? pathWord(e.path, n.role !== 'phone') + (e.rtt_ms != null ? ' · ' + msText(e.rtt_ms) : '') : '');
  if (n.songs != null) parts.push(compact(n.songs) + ' songs' + (n.only_here ? ', ' + compact(n.only_here) + ' only here' : ''));
  if (n.keep_format) parts.push('Keeps ' + keepFormatLabel(n.keep_format));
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
    const p = phonesOf(s).find(x => x.name === n.name);
    return openMenu(at, [head, wake, e ? link : null, '-', ...(p ? phoneItems(p) : [{label: 'Transfers', icon: 'arrow', run: () => go('devices/transfers')}])]);
  }
  const c = ((s.household && s.household.computers) || []).find(x => x.uid === n.uid);
  if (c) return openMenu(at, [head, e ? link : null, '-', ...computerItems(c)]);
  openMenu(at, [head,
    {note: n.name + ' shares the library through another device. Pair it here to reach it directly.'},
    {label: 'Pair a phone or computer', icon: 'plus', run: () => go('settings/household')}]);
}

/// The link: its path, delay, relay and what moves, then the last things
/// the journal says about it.
async function edgeMenu(s, e, n, at) {
  if (!e) return;
  const items = [{note: n.name + ': ' + pathWord(e.path, n.role !== 'phone') + (e.rtt_ms != null ? ' · ' + msText(e.rtt_ms) : '')}];
  if (e.relay) items.push({note: 'Relay: ' + relayPlace(e.relay) + ' (' + e.relay + ')'});
  for (const f of e.flows || []) items.push({note: (f.what === 'stream' ? 'Streaming ' : 'Sending ') + (f.label ? '“' + f.label + '” ' : '') + (f.to_them ? 'to ' + n.name : 'from ' + n.name) + (f.rate ? ' · ' + rateText(f.rate) : '')});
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
  items.push({label: 'The whole link journal', icon: 'list', run: () => go('devices/activity')});
  if (at.isConnected) openMenu(at, items);
}

export function renderNet(s, fromGraph) {
  if (!fromGraph) pullGraph();
  if (graph && nodeOf(graph.here)) return renderGraph(s);
  $('netMap').className = 'card net';
  const m = s.mac || {};
  const me = [s.layout?.format ? 'Keeps ' + keepFormatLabel(s.layout.format) : null, s.stream_cache?.used > 0 ? cacheSize(s.stream_cache.used) + ' cached' : null, s.songs != null ? compact(s.songs) + ' songs' : null, m.free != null ? size(m.free) + ' free' : null].filter(Boolean).join(' · ');
  const hub = node('chip', 'mac', s.name, 'This computer · ' + roleOf(s.role) + (me ? ' · ' + me : ''), e => openMenu(e.currentTarget, hubItems(s)));
  const phones = phonesOf(s), computers = (s.household && s.household.computers) || [];
  const spokes = [...phones.map(p => phoneSpoke(s, p)), ...computers.map(computerSpoke), ...elsewhere(s, phones, computers)];
  fill('netMap',
    el('div', {class: 'net-hub'}, hub),
    el('div', {class: 'net-spokes'}, spokes.length ? spokes : el('div', {class: 'net-empty'}, 'Nothing paired yet. Pair a phone, or add a computer in Settings → Household.')));
}

function renderCache(s) {
  const cache = s.stream_cache;
  const row = (ic, name, used, action) => item('', ic, name, used == null ? 'Usage unavailable' : cacheSize(used) + ' cached', action);
  fill('cacheList', row('chip', s.name + ' (this computer)', cache?.used, cache && clearCacheButton(cache.used)),
    ...(s.household?.computers || []).map(c => row('chip', c.name, c.cache)),
    ...phonesOf(s).map(p => row('phone', p.name, p.client?.cache)));
}

function phoneMenu(anchor, p) { openMenu(anchor, phoneItems(p)); }

function phoneItems(p) {
  const live = p.live && app.live && app.live.name === p.name;
  return [
    live ? {label: 'Health', icon: 'battery', run: () => go('devices/health')} : null,
    {label: 'Updates', icon: 'up', run: () => go('devices/updates')},
    {label: 'Transfers', icon: 'arrow', run: () => go('devices/transfers')},
    p.key ? '-' : null,
    p.key ? {label: 'Remove from the household', icon: 'trash', danger: true, run: () => removeDevice(p.key.id, p.name)} : null,
    !p.key ? {note: 'Paired before 5.0: it has no key of its own until it pairs again.'} : null,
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
    const sub = [roleOf(d.role), d.keep_format ? 'Keeps ' + keepFormatLabel(d.keep_format) : null, d.seen ? 'said hello ' + agoMs(d.seen) : null].filter(Boolean).join(' · ');
    return spoke('off', 'through the others', node(d.kind === 'phone' ? 'phone' : 'chip', '', d.name, sub, e => openMenu(e.currentTarget, [
      {note: d.name + ' shares the library through another device. Pair it here to reach it directly.'},
      {label: 'Pair a phone or computer', icon: 'plus', run: () => go('settings/household')},
    ])));
  });
}

/// "Make it the server" / "Make it a Companion", for this computer
/// ([uid] null) or another (5.0 D2.2).
function roleItem(uid, name, role) {
  const server = role === 'server';
  return {
    label: server ? 'Make it a Companion' : 'Make it the server', icon: server ? 'play' : 'chip',
    title: server ? 'Songs can play on it again' : 'Nothing will play on it; the others can stream from it',
    run: async () => {
      if (!server) {
        const ok = await confirmPrompt({title: 'Make ' + name + ' the server?', message: 'Nothing will play on it, and it no longer shows as a place to play. Your phone and any Companion can still stream songs from it.', confirm: 'Make it the server'});
        if (!ok) return;
      }
      const r = await post('/api/household/role', {uid, role: server ? 'companion' : 'server'});
      if (r._ok) notify(name + (server ? ' is a Companion now' : ' is the server now'));
    },
  };
}

function computerMenu(anchor, c) { openMenu(anchor, computerItems(c)); }

function computerItems(c) {
  return [
    {label: c.running ? 'Syncing…' : 'Sync now', icon: 'refresh', disabled: c.running, run: () => post('/api/household/sync')},
    c.error ? {note: c.error} : null,
    '-',
    roleItem(c.uid, c.name, c.role),
    '-',
    {label: 'Remove from the household', icon: 'trash', danger: true, run: () => removeDevice(null, c.name, c.uid)},
  ];
}

async function removeDevice(id, name, uid) {
  const ok = await confirmPrompt({title: 'Remove ' + name + '?', message: 'Its key stops working here, and it stops sharing the library with this computer. What it holds stays. Pairing again needs the PIN.', confirm: 'Remove', danger: true});
  if (!ok) return;
  if (!id && uid) {
    const all = await get('/api/household');
    const d = (all.devices || []).find(x => x.uid === uid);
    id = d && d.id;
  }
  const r = await post('/api/household/remove', id ? {id} : {uid});
  if (r._ok) notify(name + ' is removed');
}

// A stat that leads somewhere ([to], a route) is a button: the cards carry
// no separate link row, since the tabs below already name every place.
function stat(ic, label, value, bar, to, title, {cls = ''} = {}) {
  const kids = [el('div', {class: 'l'}, icon(ic), label), el('div', {class: 'v'}, value), bar || null];
  const base = 'dev-stat' + (cls ? ' ' + cls : '');
  if (!to) return el('div', {class: base}, ...kids);
  // A div, not a <button>: WebKit centres a button's content whatever its
  // display, and these cells must line up with the plain ones.
  const open = () => go(to);
  return el('div', {class: base + ' goes', role: 'button', tabindex: '0', title: title || '', onclick: open,
    onkeydown: e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); open(); } }}, ...kids);
}

/// The services the Mac card counts, and the sidebar's "N off" with it:
/// the ones the phone link needs. Builder chores are left out.
export const CORE_SVCS = ['phone', 'beacon', 'usb', 'offload'];

// ── Refresh on the device cards ── The phone is asked for a fresh health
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
  if (app.S) renderCards(app.S);
  const r = await post('/api/phone/refresh');
  if (!r.asked) {
    phoneAsk = 0;
    notify(name + ' isn\'t connected, so it can\'t report now.', {kind: 'problem'});
  }
  if (app.S) renderCards(app.S);
  const asked = phoneAsk;
  setTimeout(() => {
    if (phoneAsk !== asked || !asked) return;
    phoneAsk = 0;
    notify('No new report from ' + name + ' yet: it may need the latest update.', {kind: 'problem'});
    if (app.S) renderCards(app.S);
  }, 12000);
}

async function refreshMac() {
  macAsk = true;
  if (app.S) renderCards(app.S);
  await Promise.all([post('/api/mac/refresh'), new Promise(r => setTimeout(r, 600))]);
  macAsk = false;
  if (app.S) renderCards(app.S);
}

let cardsSig = '';
function renderCards(s) {
  const live = app.live, h = H_();
  if (phoneAsk && h && h.at !== phoneAskAt) phoneAsk = 0;
  const b = h && h.battery, st = h && h.storage, ap = h && h.app;
  const name = live ? live.name : (h && h.name) || s.last_client || 'Your phone';
  const up = updateState(s);
  const m = s.mac || {};
  const on = CORE_SVCS.filter(k => s.services[k] === true).length;
  const cu = s.companion_update, cuOut = cu && cu.available && !cu.why_not;
  const nextSig = JSON.stringify([
    name, !!live, live && linked(s), live && viaOf(live), live && ago(live.ago),
    s.away && s.away.title, s.last_client, !!phoneAsk, !!macAsk,
    up && [up.tone, up.label], b && [b.level, !!b.charging],
    st && [st.free, st.total], live && live.app_version, ap && ap.version,
    s.name, m.os, m.os_name, m.free, m.total, s.ips[0], s.port,
    s.ffmpeg, s.services.offload, s.version, cuOut && cu.latest, on,
  ]);
  if (nextSig === cardsSig && $('devCards').children.length) return;
  cardsSig = nextSig;

  const phoneStats = [];
  if (b && b.level != null) {
    const sev = (b.level < 15 ? 'bad' : b.level < 30 ? 'warn' : 'ok') + (b.charging ? ' charging' : '');
    phoneStats.push(stat(b.charging ? 'bolt' : 'battery', 'Battery', b.level + '%' + (b.charging ? ' · charging' : ''), meter([[b.level, sev]], 'thin'), 'devices/health', 'Phone health', {cls: b.charging ? 'charging' : ''}));
  }
  if (st && st.total) { const p = pctOf(st.total - st.free, st.total); phoneStats.push(stat('disk', 'Storage', size(st.free) + ' free', meter([[p, p > 92 ? 'bad' : p > 80 ? 'warn' : '']], 'thin'), 'devices/health', 'Phone health')); }
  const appV = live && live.app_version ? live.app_version : ap && ap.version;
  if (appV) phoneStats.push(stat('phone', 'Mai An', ver(appV), null, 'devices/updates', 'Updates'));
  const phone = el('div', {class: 'card dev'},
    el('div', {class: 'dev-head'},
      el('div', {class: 'dev-ico ' + (live ? 'on' : '')}, icon('phone')),
      el('div', {class: 'grow'}, el('h2', {class: 'ell'}, name),
        el('div', {class: 'small mute ell'}, live ? (linked(s) ? 'Live · ' : '') + viaOf(live) + ' · checked in ' + ago(live.ago) : s.away ? s.away.title : s.last_client ? 'Not connected' : 'Not paired yet')),
      live ? refreshBtn(phoneAsk ? 'Asking ' + name + ' for a fresh report…' : 'Ask ' + name + ' for a fresh report', !!phoneAsk, refreshPhone) : btn(s.last_client ? 'Connect' : 'Pair', () => go('settings/sync'), 'ghost'),
      up ? el('button', {class: 'badge ' + up.tone, onclick: () => go('devices/updates')}, up.label) : live ? badge('Connected', 'ok') : badge('Away')),
    phoneStats.length ? el('div', {class: 'dev-stats'}, phoneStats) : el('div', {class: 'small mute'}, live ? 'Waiting for its first health report.' : 'Its battery, storage and version show here once it connects.'));
  const macStats = [];
  if (m.total) { const p = pctOf(m.total - m.free, m.total); macStats.push(stat('disk', 'Disk', size(m.free) + ' free', meter([[p, p > 92 ? 'bad' : p > 80 ? 'warn' : '']], 'thin'))); }
  macStats.push(stat('wave', 'Analysis', s.ffmpeg ? (s.services.offload ? 'Ready' : 'Off') : 'ffmpeg missing', null, 'settings/mac', 'Services on this computer'));
  macStats.push(stat('box', 'Companion', 'v' + s.version + (cuOut ? ' → ' + cu.latest : ''), null, 'settings/selfupdate', cuOut ? 'Companion ' + cu.latest + ' is out' : 'Companion updates'));
  const mac = el('div', {class: 'card dev'},
    el('div', {class: 'dev-head'},
      el('div', {class: 'dev-ico on mac'}, icon('chip')),
      el('div', {class: 'grow'}, el('h2', {class: 'ell'}, s.name),
        el('div', {class: 'small mute ell'}, ['This computer', m.os ? (m.os_name || 'macOS') + ' ' + m.os : null, s.ips.length ? s.ips[0] + ':' + s.port : 'no network'].filter(Boolean).join(' · '))),
      refreshBtn('Check this computer again', macAsk, refreshMac),
      el('button', {class: 'badge ' + (on === CORE_SVCS.length ? 'ok' : 'warn'), onclick: () => go('settings/mac')}, on + ' of ' + CORE_SVCS.length + ' services on')),
    el('div', {class: 'dev-stats'}, macStats));
  fill('devCards', phone, mac);
}

export function renderAttention(s) {
  const live = app.live;
  const out = [];
  for (const [cls, ic, t, d] of healthWarnings(s)) out.push(item(cls, ic, t, d, btn('Health', () => go('devices/health'), 'ghost')));
  const u = s.update.current, st = (s.update.phone && s.update.phone.state) || '';
  if (st === 'failed') out.push(item('bad', 'alert', 'The app update failed on the phone', s.update.phone.error || '', btn('Updates', () => go('devices/updates'), 'ghost')));
  else if (u && live && live.app_version && live.app_version !== u.version_name + '+' + u.version_code && st !== 'installed') out.push(item('warn', 'down', 'Mai An ' + u.version_name + ' (' + u.version_code + ') is waiting on the phone', 'The phone runs ' + ver(live.app_version) + '. It asks before installing.', btn('Updates', () => go('devices/updates'), 'ghost')));
  if (live && live.link_ok === false) out.push(item('bad', 'phone', live.name + ' is too old for this Companion', 'It runs ' + ver(live.app_version || '?') + ' and stays paired, but nothing syncs until it installs the update offered here.', btn('Updates', () => go('devices/updates'), 'ghost')));
  if (s.library.failures.length) out.push(item('bad', 'list', 'The phone refused a playlist edit', s.library.failures[s.library.failures.length - 1].error, btn('Playlists', () => go('library/playlists'), 'ghost')));
  if (!s.ffmpeg) out.push(item('warn', 'wrench', 'ffmpeg is missing', 'Analysis and AAC conversion are off. Install it with: ' + installHint('ffmpeg')));
  if (!s.services.phone) out.push(item('warn', 'phone', 'The phone connection is off', 'The phone can\'t reach this computer', btn('Settings', () => go('settings/mac.phone'), 'ghost')));
  if (s.build.phase === 'failed') out.push(item('bad', 'wrench', 'The last build failed', s.build.error || '', btn('Updates', () => go('devices/updates'), 'ghost')));
  fill('attention', out);
  $('sec-attention').hidden = !out.length;
  return out.length;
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
  if (jrnBusy || devTab !== 'activity' || (!now && document.hidden) || document.body.dataset.page !== 'devices') return;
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

// ── Problem reports ──
let repOpen = null, repBase = null, repMarking = false, repInView = false;
const repText = {};

export function renderReportsSeen(s) {
  const R = s.reports, here = document.body.dataset.page === 'devices' && repInView && !document.hidden;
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
      message: 'Delete all ' + R.total + ' problem reports stored on this computer?',
      confirm: 'Delete all',
      cancel: 'Cancel',
      danger: true,
    });
    if (ok) post('/api/report/clear');
  }, 'ghost danger') : null);
  const sig = R.items.map(r => r.id).join() + '|' + repOpen + '|' + base + '|' + (repOpen && repText[repOpen] ? 1 : 0);
  if (sig === app.repSig) return;
  app.repSig = sig;
  if (!R.items.length) { fill('reports', empty('check', 'No problem reports', 'Reports sent from the phone (Companion & Sync → Report a Problem) and errors it catches show here.')); return; }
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
  $('devTabs').addEventListener('click', e => {
    const b = e.target.closest('[data-tab]');
    if (b) showTab(b.dataset.tab);
  });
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
    if (app.S && !document.hidden && document.body.dataset.page === 'devices' && devTab === 'activity') renderLog(app.S);
  }, 30000);
  setInterval(() => pullJournal(false), 3000);
}
''';
