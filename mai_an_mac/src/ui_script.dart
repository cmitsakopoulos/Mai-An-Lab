/// The control page's script (served at /app.js). Live state arrives over
/// /api/events; each page renders from it. Text from the phone is only
/// ever set with textContent.
const uiJs = r'''
'use strict';
const $ = id => document.getElementById(id);
const H = {'x-maian': '1'};
async function post(p, body) {
  const r = await fetch(p, {method: 'POST', headers: {...H, 'content-type': 'application/json'}, body: JSON.stringify(body || {})});
  const j = await r.json().catch(() => ({}));
  if (!r.ok && j.error) toast(j.error);
  return {...j, _ok: r.ok};
}
async function get(p) { const r = await fetch(p); return r.json(); }
function el(tag, props, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') e.className = v;
    else if (k === 'style') e.style.cssText = v;
    else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else e.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat()) if (c != null && c !== false) e.append(c);
  return e;
}
const NS = 'http://www.w3.org/2000/svg';
function sv(tag, attrs) { const e = document.createElementNS(NS, tag); for (const [k, v] of Object.entries(attrs || {})) e.setAttribute(k, v); return e; }
function icon(name) {
  const s = sv('svg', {viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', 'stroke-width': '2', 'stroke-linecap': 'round', 'stroke-linejoin': 'round'});
  for (const d of (ICON[name] || ICON.dot).split('|')) s.append(sv('path', {d}));
  return s;
}
const ICON = {
  note: 'M9 18V5l12-2v13|M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0|M21 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0',
  box: 'M21 8 12 3 3 8v8l9 5 9-5z|M3 8l9 5 9-5|M12 13v8',
  x: 'M6 6l12 12|M18 6 6 18',
  phone: 'M8 2.5h8a2 2 0 0 1 2 2v15a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2v-15a2 2 0 0 1 2-2z|M11 18.5h2',
  battery: 'M3 8h15a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1z|M22 11v2',
  bolt: 'M13 2 4 14h7l-1 8 9-12h-7z',
  disk: 'M4 6a8 3 0 1 0 16 0 8 3 0 1 0-16 0|M4 6v12c0 1.7 3.6 3 8 3s8-1.3 8-3V6|M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3',
  chip: 'M6 6h12v12H6z|M9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4',
  up: 'M12 19V5|m5 12 7-7 7 7',
  down: 'M12 5v14|m19 12-7 7-7-7',
  check: 'M20 6 9 17l-5-5',
  alert: 'M12 9v4|M12 17h.01|M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z',
  info: 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z|M12 11v5|M12 8h.01',
  list: 'M3 6h12|M3 12h12|M3 18h8|M19 15V6l3 1.5|M19 17a2 2 0 1 1-4 0 2 2 0 0 1 4 0',
  clock: 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z|M12 7v5l3 2',
  wave: 'M3 12h3l3-7 4 14 3-7h5',
  plus: 'M12 5v14|M5 12h14',
  trash: 'M3 6h18|M8 6V4h8v2|M6 6l1 14h10l1-14',
  grip: 'M9 6h.01|M15 6h.01|M9 12h.01|M15 12h.01|M9 18h.01|M15 18h.01',
  send: 'M22 2 11 13|M22 2 15 22l-4-9-9-4z',
  folder: 'M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z',
  wrench: 'm15 12-8.5 8.5a2.1 2.1 0 0 1-3-3L12 9|M17.6 6.4 20 4l-2-2-2.4 2.4|m11 7 6 6 3-3-6-6z',
  arrow: 'M5 12h14|m13 6 6 6-6 6',
  undo: 'M9 14 4 9l5-5|M4 9h11a5 5 0 0 1 0 10h-3',
  thermo: 'M14 14.8V4a2 2 0 0 0-4 0v10.8a4 4 0 1 0 4 0z',
  dot: 'M12 12h.01',
  more: 'M5 12h.01|M12 12h.01|M19 12h.01',
  spark: 'M12 3l1.8 4.7 4.7 1.8-4.7 1.8L12 16l-1.8-4.7L5.5 9.5l4.7-1.8z|M19 15l.7 1.8 1.8.7-1.8.7L19 20l-.7-1.8-1.8-.7 1.8-.7z',
  sort: 'M3 6h11|M3 12h8|M3 18h5|M18 6v14|m15 17 3 3 3-3',
  copy: 'M9 9h11v11H9z|M5 15H4V4h11v1',
  refresh: 'M21 12a9 9 0 1 1-2.6-6.4|M21 3v6h-6',
  file: 'M14 3H6v18h12V7z|M14 3v4h4',
  playnext: 'M3 6h13|M3 12h8|M3 18h8|M15 13.5v7l6-3.5z',
  queue: 'M3 6h13|M3 12h13|M3 18h8|M18 15v6|M15 18h6',
  shuffle: 'M16 3h5v5|M4 20 21 3|M21 16v5h-5|M15 15l6 6|M4 4l5 5',
  play: 'M7 4.5v15l12.5-7.5z',
  repeat: 'm17 2 4 4-4 4|M3 11v-1a4 4 0 0 1 4-4h14|m7 22-4-4 4-4|M21 13v1a4 4 0 0 1-4 4H3',
  addpl: 'M3 6h12|M3 12h8|M3 18h8|M18 12v8|M14 16h8',
  search: 'M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14z|m20 20-4-4',
  user: 'M12 4a4 4 0 1 0 0 8 4 4 0 0 0 0-8z|M4 21a8 8 0 0 1 16 0',
  disc: 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z|M12 10a2 2 0 1 0 0 4 2 2 0 0 0 0-4z',
};

// ── formatting ──
const size = n => n == null ? '—' : n >= 1e12 ? (n / 1e12).toFixed(2) + ' TB' : n >= 1e9 ? (n / 1e9).toFixed(n >= 1e10 ? 0 : 1) + ' GB' : n >= 1e6 ? (n / 1e6).toFixed(1) + ' MB' : Math.max(1, Math.round(n / 1e3)) + ' kB';
const compact = n => n == null ? '—' : n >= 1e6 ? (n / 1e6).toFixed(1).replace(/\.0$/, '') + 'M' : n >= 1e4 ? (n / 1e3).toFixed(1).replace(/\.0$/, '') + 'K' : n.toLocaleString();
function ago(s) {
  if (s == null) return '';
  if (s < 10) return 'just now';
  if (s < 90) return s + ' s ago';
  if (s < 5400) return Math.round(s / 60) + ' min ago';
  if (s < 129600) return Math.round(s / 3600) + ' h ago';
  return Math.round(s / 86400) + ' d ago';
}
const since = t => Math.max(0, Math.round((Date.now() - t) / 1000));
const agoMs = t => ago(since(t));
function dur(sec) {
  sec = Math.round(sec || 0);
  if (sec < 60) return sec + ' s';
  const h = Math.floor(sec / 3600), m = Math.round((sec % 3600) / 60);
  return h ? h + ' h' + (m ? ' ' + m + ' min' : '') : m + ' min';
}
const clock = ms => { const t = Math.max(0, Math.round(ms / 1000)); return Math.floor(t / 60) + ':' + String(t % 60).padStart(2, '0'); };
const mmss = s => Math.floor(s / 60) + ':' + String(Math.round(s) % 60).padStart(2, '0');
const when = t => new Date(t).toLocaleString([], {month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit'});
const day = t => new Date(t).toLocaleDateString([], {month: 'short', day: 'numeric'});
const qLabel = q => ({original: 'Original', aac_256k: 'AAC 256', aac_vbr_max: 'AAC best', aac_320k: 'AAC 320', aac_192k: 'AAC 192'}[q] || q);
const ver = v => v ? v.replace('+', ' (') + ')' : '';
let toastT;
function toast(t) { const e = $('toast'); e.textContent = t; e.classList.add('show'); clearTimeout(toastT); toastT = setTimeout(() => e.classList.remove('show'), 2800); }
function sw(id, v) { const e = $(id); if (document.activeElement !== e) e.checked = !!v; }
function fill(id, ...kids) { $(id).replaceChildren(...kids.flat().filter(k => k != null && k !== false)); }
const pctOf = (a, b) => b ? Math.max(0, Math.min(100, a / b * 100)) : 0;
function meter(parts, cls) {
  const m = el('div', {class: 'meter' + (cls ? ' ' + cls : '')});
  for (const [w, c] of parts) { const i = el('i', {class: c || ''}); i.style.width = w + '%'; m.append(i); }
  return m;
}
function badge(text, cls) { return el('span', {class: 'badge' + (cls ? ' ' + cls : '')}, text); }
function empty(ic, title, text) { return el('div', {class: 'empty'}, ic ? icon(ic) : null, el('b', {}, title), text); }
function notice(cls, ic, body, ...actions) { return el('div', {class: 'notice ' + cls}, icon(ic), el('div', {class: 'grow'}, body), actions.length ? el('div', {class: 'btns'}, ...actions) : null); }
function item(thumbCls, ic, title, sub, ...end) {
  return el('div', {class: 'item'}, el('div', {class: 'thumb ' + (thumbCls || '')}, icon(ic)),
    el('div', {class: 't'}, el('b', {}, title), sub ? el('small', {}, sub) : null),
    end.length ? el('div', {class: 'end'}, ...end) : null);
}
// Remote pairing (A2): a one-time QR code the phone scans from anywhere.
function qrPair(s) {
  const r = s.remote;
  if (!r || !r.available) return null;
  const p = r.pairing;
  if (!p) return el('div', {class: 'btns', style: 'margin-top:10px'}, btn('Pair with QR code', () => post('/api/remote/pair'), 'ghost', 'phone'));
  const box = el('div', {class: 'qrbox'}); box.innerHTML = p.svg;
  const min = Math.max(1, Math.ceil((p.expires_at - Date.now()) / 60000));
  return el('div', {class: 'qrpair'}, box, el('div', {class: 'grow'},
    el('div', {class: 't'}, 'Scan with the phone'),
    el('div', {class: 'small mute'}, 'On the phone: Settings → Companion & Sync → Scan QR code. It works from anywhere, no Wi-Fi needed. The code pairs one phone and expires in ' + min + ' min.'),
    el('div', {class: 'btns', style: 'margin-top:10px'}, btn('Cancel', () => post('/api/remote/pair/cancel'), 'ghost'))));
}
function btn(text, onclick, cls, ic) { return el('button', {class: cls || '', onclick}, ic ? icon(ic) : null, text); }
function go(page) { location.hash = '#' + page; }

// ── ⋯ menus: one at a time, keyboard and Esc, closed by an outside click,
// placed so they never clip. Items: {label, icon, run, danger, disabled},
// '-' for a line, {note} for a line of explanation.
let menuOpen = null;
function closeMenu(refocus) {
  const m = menuOpen; if (!m) return;
  menuOpen = null; m.pop.remove(); m.anchor.setAttribute('aria-expanded', 'false');
  if (refocus && m.anchor.isConnected) m.anchor.focus();
}
function showPop(pop, anchor, form) {
  document.body.append(pop);
  const r = anchor.getBoundingClientRect(), w = pop.offsetWidth, h = pop.offsetHeight, m = 8;
  const left = Math.max(m, Math.min(r.right - w, innerWidth - w - m));
  const below = r.bottom + 4 + h <= innerHeight - m;
  const top = below ? r.bottom + 4 : Math.max(m, r.top - h - 4);
  pop.style.left = left + 'px'; pop.style.top = top + 'px';
  pop.style.transformOrigin = (below ? 'top ' : 'bottom ') + (left + w / 2 < r.left + r.width / 2 ? 'left' : 'right');
  anchor.setAttribute('aria-expanded', 'true');
  menuOpen = {pop, anchor, form: !!form};
}
function openMenu(anchor, items) {
  closeMenu();
  const pop = el('div', {class: 'menu-pop', role: 'menu'});
  for (const it of (typeof items === 'function' ? items(anchor) : items)) {
    if (!it) continue;
    if (it === '-') { if (pop.lastChild && !pop.lastChild.classList.contains('sep')) pop.append(el('div', {class: 'sep', role: 'separator'})); continue; }
    if (it.note) { pop.append(el('div', {class: 'note'}, it.note)); continue; }
    pop.append(el('button', {class: 'mi' + (it.danger ? ' danger' : ''), role: 'menuitem', disabled: !!it.disabled, onclick: () => { closeMenu(true); it.run(); }},
      it.icon ? icon(it.icon) : el('i'), el('span', {}, it.label)));
  }
  if (pop.lastChild && pop.lastChild.classList.contains('sep')) pop.lastChild.remove();
  showPop(pop, anchor);
  const first = pop.querySelector('.mi:not(:disabled)'); if (first) first.focus();
}
// A searchable list in a popover: artists, albums, playlists. opts:
// {placeholder, items: [{label, sub, swatch, icon, on, disabled, run}],
// top: rows shown above the list until you type, foot: rows below it,
// create(q): a row offered when nothing matches what was typed}.
function openPicker(anchor, opts) {
  closeMenu();
  const pop = el('div', {class: 'menu-pop picker', role: 'listbox'});
  const input = el('input', {type: 'search', placeholder: opts.placeholder || 'Filter', 'aria-label': opts.placeholder || 'Filter'});
  const list = el('div', {class: 'scroll'});
  const row = it => el('button', {class: 'mi' + (it.on ? ' on' : ''), role: 'option', disabled: !!it.disabled, title: it.title || null, onclick: () => { closeMenu(true); it.run(); }},
    it.swatch ? swatch(it.swatch) : it.icon ? icon(it.icon) : el('i'), el('span', {class: 'grow ell'}, it.label), it.sub != null ? el('small', {}, String(it.sub)) : null);
  const MAX = 250;
  const draw = () => {
    const q = input.value.trim().toLowerCase();
    const hits = q ? opts.items.filter(it => (it.label + ' ' + (it.find || '')).toLowerCase().includes(q)) : opts.items;
    const kids = [];
    if (!q) for (const it of opts.top || []) kids.push(row(it));
    if (!q && opts.top && opts.top.length && hits.length) kids.push(el('div', {class: 'sep'}));
    for (const it of hits.slice(0, MAX)) kids.push(row(it));
    if (hits.length > MAX) kids.push(el('div', {class: 'note'}, (hits.length - MAX).toLocaleString() + ' more: type to narrow it down'));
    if (!hits.length) kids.push(q && opts.create ? row(opts.create(input.value.trim())) : el('div', {class: 'note'}, opts.empty || 'Nothing matches'));
    list.replaceChildren(...kids);
  };
  input.addEventListener('input', draw);
  input.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); const f = list.querySelector('.mi:not(:disabled)'); if (f) f.click(); } });
  pop.append(input, list);
  if (opts.foot && opts.foot.length) pop.append(el('div', {class: 'sep'}), ...opts.foot.map(row));
  draw();
  showPop(pop, anchor, true);
  input.focus();
  // Scroll the chosen one into view.
  const on = list.querySelector('.mi.on'); if (on) on.scrollIntoView({block: 'nearest'});
}
function more(items, label) {
  const b = el('button', {class: 'ghost icon more', type: 'button', title: label || 'More', 'aria-label': label || 'More', 'aria-haspopup': 'menu', 'aria-expanded': 'false'}, icon('more'));
  b.addEventListener('click', e => { e.stopPropagation(); if (menuOpen && menuOpen.anchor === b) closeMenu(); else openMenu(b, items); });
  return b;
}
// A button that opens a popover and closes it again on a second click.
function popper(b, open) {
  b.addEventListener('click', e => { e.stopPropagation(); if (menuOpen && menuOpen.anchor === b) closeMenu(); else open(b); });
  return b;
}
document.addEventListener('pointerdown', e => { if (menuOpen && !menuOpen.pop.contains(e.target) && !menuOpen.anchor.contains(e.target)) closeMenu(); }, true);
document.addEventListener('keydown', e => {
  if (!menuOpen) return;
  if (e.key === 'Escape') { e.preventDefault(); e.stopImmediatePropagation(); closeMenu(true); return; }
  if (e.key === 'Tab') { if (!menuOpen.form) closeMenu(); return; }
  if (e.target.tagName === 'INPUT' && (e.key === 'Home' || e.key === 'End')) return;
  const all = [...menuOpen.pop.querySelectorAll('.mi:not(:disabled)')]; if (!all.length) return;
  const i = all.indexOf(document.activeElement);
  const to = {ArrowDown: (i + 1) % all.length, ArrowUp: (i - 1 + all.length) % all.length, Home: 0, End: all.length - 1}[e.key];
  if (to != null) { e.preventDefault(); e.stopImmediatePropagation(); all[to].focus(); }
}, true);
window.addEventListener('resize', () => closeMenu());
window.addEventListener('scroll', e => { if (menuOpen && !menuOpen.pop.contains(e.target)) closeMenu(); }, true);

// ── state ──
let S = null, live = null;
function liveClient(s) {
  const c = s.clients.find(c => c.ago < 45) || null;
  // A7: once the live link is down, show the away reason right away instead
  // of keeping a stale "checked in … ago" header for 45 s.
  return !c || (s.away && c.link_ok !== false) ? null : c;
}
function viaOf(c) {
  if (c.ip === 'remote') { const r = S && S.remote; return 'Remote · ' + (r && r.path ? r.path : 'connecting'); }
  return (c.ip === '127.0.0.1' || c.ip === '::1') ? 'USB cable' : 'Wi-Fi · ' + c.ip;
}
// A7: why the phone isn't here, and what waits for it.
const hhmm = t => Date.now() - t < 20 * 3600e3 ? new Date(t).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'}) : when(t);
function relayTrouble(s) { const r = s.remote, c = r && r.relay_check; return r && r.phone && c && c.ok === false ? c : null; }
function waitingFor(s) {
  const out = [], n = s.pending.length, e = s.library.pending;
  if (n) { const b = s.pending.reduce((a, t) => a + (t.size || 0), 0); out.push(n + (n === 1 ? ' track' : ' tracks') + (b ? ' (' + size(b) + ')' : '')); }
  if (e) out.push(e + (e === 1 ? ' playlist edit' : ' playlist edits'));
  const u = s.update.current, st = s.update.phone && s.update.phone.state, c = s.clients[0];
  if (u && st !== 'installed' && !(c && c.app_version === u.version_name + '+' + u.version_code)) out.push('Mai An ' + u.version_name);
  return out;
}
function awaySince(a) { return (a.code === 'lost' ? 'Last heard from at ' : 'Since ') + hhmm(a.at) + (a.via === 'remote' ? ', away from home' : ''); }
function awayInfo(s) {
  const a = s.away, rt = relayTrouble(s), w = waitingFor(s);
  if (!a && !rt && !w.length) return null;
  return [
    a ? el('div', {class: 'lede'}, el('b', {}, a.title + '.'), a.detail ? ' ' + a.detail : '') : el('div', {class: 'lede'}, 'Open Mai An on the phone with Companion Sync on: it finds this Mac by itself.'),
    a ? el('div', {class: 'small mute'}, awaySince(a)) : null,
    rt ? notice('warn', 'alert', rt.url ? 'The relay at ' + rt.url + ' doesn\'t answer, so the phone can\'t reach this Mac from away. Wi-Fi at home and the cable still work.' : rt.error) : null,
    w.length ? el('div', {class: 'small', style: 'margin-top:8px'}, el('b', {}, 'Waiting for the phone: '), w.join(' · ')) : null,
  ];
}
const H_ = () => (S && S.health && S.health.latest) || null;
// v3: the phone holds a live link, so what waits reaches it at once.
const linked = s => !!(live && s.live && s.live.up && (s.live.devices || []).includes(live.name));

function render(s) {
  S = s; live = liveClient(s);
  document.body.classList.remove('stopped');
  renderSide(s);
  renderMini(s);
  renderQueue(s);
  if (qdOpen) drawNP();
  const p = document.body.dataset.page;
  (PAGES[p] || renderHome)(s);
  if (p === 'home') renderReports(s);
  renderReportsSeen(s);
  if (menuOpen && !menuOpen.anchor.isConnected) closeMenu();
}

function renderSide(s) {
  const h = H_();
  $('whoDot').className = 'dot ' + (live ? 'on' : '');
  $('whoName').textContent = live ? live.name : 'No phone connected';
  const bat = live && h && h.battery && h.battery.level != null ? ' · ' + h.battery.level + '%' + (h.battery.charging ? ' ⚡' : '') : '';
  // v3: the phone holds a live link (instant transfers and edits).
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
  // Problem reports live on Overview now.
  set('cHome', s.reports.unseen || '', 'bad');
}

function healthWarnings(s) {
  const h = s.health.latest, out = [];
  if (!h) return out;
  const b = h.battery || {}, st = h.storage || {};
  if (st.total && st.free / st.total < 0.08) out.push(['bad', 'disk', 'The phone is almost full', size(st.free) + ' free of ' + size(st.total)]);
  if (b.level != null && b.level < 15 && !b.charging) out.push(['warn', 'battery', 'The phone\'s battery is low', b.level + '% and not charging']);
  if (b.temp != null && b.temp >= 42) out.push(['warn', 'thermo', 'The phone is running hot', 'Battery at ' + b.temp.toFixed(1) + ' °C']);
  return out;
}

// ── Overview ──
function greeting() { const h = new Date().getHours(); return h < 5 ? 'Good night' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening'; }
function renderHome(s) {
  $('greet').textContent = greeting();
  $('homeSub').textContent = s.name + ' · ' + (s.ips.length ? s.ips[0] + ':' + s.port : 'no network') + (s.ffmpeg ? '' : ' · ffmpeg missing');
  const h = H_(), hero = $('hero');
  if (live) {
    const chips = [];
    if (h && h.battery && h.battery.level != null) chips.push(el('span', {class: 'chip'}, icon(h.battery.charging ? 'bolt' : 'battery'), h.battery.level + '%' + (h.battery.charging ? ' · charging' : '')));
    if (h && h.storage && h.storage.free != null) chips.push(el('span', {class: 'chip'}, icon('disk'), size(h.storage.free) + ' free'));
    if (live.app_version) chips.push(el('span', {class: 'chip'}, icon('phone'), 'Mai An ' + ver(live.app_version)));
    hero.replaceChildren(el('div', {class: 'row', style: 'gap:18px;align-items:flex-start'},
      el('div', {class: 'phone'}, icon('phone')),
      el('div', {class: 'grow'},
        el('h2', {}, live.name + ' is connected'),
        el('div', {class: 'lede'}, viaOf(live) + ' · checked in ' + ago(live.ago)),
        el('div', {class: 'chips'}, chips)),
      el('div', {class: 'btns'}, btn('Send music', () => go('transfers'), 'primary', 'send'), btn('Library', () => go('library'), '', 'search'))));
  } else {
    const why = s.last_client ? awayInfo(s) : null;
    hero.replaceChildren(el('div', {class: 'row', style: 'gap:18px;align-items:flex-start;flex-wrap:wrap'},
      el('div', {class: 'phone off'}, icon('phone')),
      el('div', {class: 'grow'},
        el('h2', {}, s.last_client ? s.last_client + ' isn\'t connected' : 'Pair your phone'),
        why || el('div', {class: 'lede'}, s.last_client ? 'Open Mai An on the phone with Companion Sync on: it finds this Mac by itself. A new phone pairs with this PIN:' : 'On the phone: Settings → Companion & Sync → Find Mac, then enter'),
        why ? el('div', {class: 'small mute', style: 'margin-top:12px'}, 'A new phone pairs with this PIN:') : null,
        el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
        el('div', {class: 'small mute'}, 'Or by hand: ', el('span', {class: 'mono'}, s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network')),
        qrPair(s)),
      el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), 'ghost'))));
  }
  // tiles
  const lib = h && h.library, L = s.library;
  const tracks = lib ? lib.tracks : (L.known ? L.tracks : null);
  const week = Date.now() - 7 * 864e5;
  const sentW = s.sent.filter(x => x.at > week).length, recvW = s.received.filter(x => x.at > week).length;
  const tile = (href, ic, label, value, unit, d) => el('a', {class: 'tile', href: '#' + href}, el('div', {class: 'l'}, icon(ic), label), el('div', {class: 'v'}, value, unit ? el('small', {}, unit) : null), d ? el('div', {class: 'd'}, d) : null);
  fill('homeTiles',
    tile('phone', 'note', 'On the phone', tracks == null ? '—' : compact(tracks), 'tracks', lib && lib.seconds ? dur(lib.seconds) + ' of music' : (tracks == null ? 'Connect the phone to see it' : null)),
    tile('playlists', 'list', 'Playlists', L.known ? String(L.playlists.filter(p => !p.deleting).length) : '—', null, L.pending ? L.pending + (L.pending === 1 ? ' edit' : ' edits') + ' waiting for the phone' : L.known ? 'Edit them here' : 'Shared when the phone connects'),
    tile('phone', 'wave', 'Analysed', lib && lib.tracks ? Math.round(lib.analysed / lib.tracks * 100) + '%' : '—', null, lib && lib.tracks ? compact(lib.tracks - lib.analysed) + ' still to analyse' : s.cached_tracks + ' in this Mac\'s cache'),
    tile('transfers', 'send', 'This week', String(sentW + recvW), 'tracks moved', sentW + ' to the phone · ' + recvW + ' from it'));
  renderNow(s); renderAttention(s); renderLog(s);
}

function progressItem(cls, ic, title, sub, pct, indet) {
  const b = el('div', {class: 'bar blue' + (indet ? ' indet' : ''), style: 'margin-top:6px'}, el('i', {}));
  if (!indet) b.firstChild.style.width = pct + '%';
  return el('div', {class: 'item'}, el('div', {class: 'thumb ' + cls}, icon(ic)),
    el('div', {class: 't'}, el('b', {}, title), el('small', {}, sub), b));
}
function movingItems(s) {
  const out = [];
  const b = s.build;
  if (b.phase === 'running' || b.phase === 'publishing') out.push(progressItem('warn', 'wrench', 'Building Mai An', b.phase === 'publishing' ? 'Offering to the phone…' : 'Building ' + clock(Date.now() - b.started_at), b.last_ms ? Math.min(95, (Date.now() - b.started_at) / b.last_ms * 100) : 0, !b.last_ms || b.phase === 'publishing'));
  const o = s.offload;
  if (o.active) out.push(progressItem('warn', 'wave', 'Analysing for the phone', o.done + ' of ' + o.total + ' tracks' + (o.rate ? ' · ' + o.rate.toFixed(1) + '/s' : ''), pctOf(o.done, o.total)));
  if (s.prep) out.push(progressItem('out', 'note', 'Preparing tracks for the phone', s.prep.done + ' of ' + s.prep.total + (s.prep.title ? ' · ' + s.prep.title : ''), pctOf(s.prep.done, s.prep.total)));
  if (s.incoming) { const i = s.incoming; out.push(progressItem('in', 'down', 'Receiving ' + i.name, 'From ' + i.from + ' · ' + size(i.bytes) + (i.total ? ' of ' + size(i.total) : ''), i.total ? pctOf(i.bytes, i.total) : 0, !i.total)); }
  for (const t of s.pending) {
    const p = s.streaming[t.id];
    if (p && !p.done) out.push(progressItem('out', 'up', t.title, 'The phone is downloading · ' + size(p.sent) + ' of ' + size(p.total), pctOf(p.sent, p.total)));
  }
  for (const [served, name] of [[s.update.served, 'Mai An'], [s.engine_update.served, 'the Soulseek engine']]) {
    if (served && !served.done && !served.error) out.push(progressItem('ok', 'down', 'The phone is downloading ' + name, size(served.sent) + ' of ' + size(served.total), pctOf(served.sent, served.total)));
  }
  return out;
}
function renderNow(s) {
  const items = movingItems(s);
  const waitingN = s.pending.filter(t => !s.streaming[t.id]).length;
  if (waitingN) items.push(item('out', 'clock', waitingN + ' track' + (waitingN === 1 ? '' : 's') + ' waiting for the phone', linked(s) ? 'On their way to the phone now' : live ? 'It picks them up on its next check' : 'Sent when the phone connects', btn('View', () => go('transfers'), 'ghost')));
  if (s.library.pending && !linked(s)) items.push(item('', 'list', s.library.pending + ' playlist edit' + (s.library.pending === 1 ? '' : 's') + ' waiting', linked(s) ? 'Reaching the phone now' : live ? 'Applied on the phone\'s next check' : 'Applied when the phone connects', btn('View', () => go('playlists'), 'ghost')));
  fill('now', el('div', {class: 'list'}, items));
  $('nowCard').hidden = !items.length;
  quiet();
}
// Both status cards empty: one quiet line instead of two empty cards.
function quiet() {
  const none = $('nowCard').hidden && $('attCard').hidden;
  $('statusGrid').hidden = none; $('quiet').hidden = !none;
}
function renderAttention(s) {
  const out = [];
  for (const [cls, ic, t, d] of healthWarnings(s)) out.push(item(cls, ic, t, d, btn('Health', () => go('phone'), 'ghost')));
  const u = s.update.current, st = (s.update.phone && s.update.phone.state) || '';
  if (st === 'failed') out.push(item('bad', 'alert', 'The app update failed on the phone', s.update.phone.error || '', btn('Updates', () => go('updates'), 'ghost')));
  else if (u && live && live.app_version && live.app_version !== u.version_name + '+' + u.version_code && st !== 'installed') out.push(item('warn', 'down', 'Mai An ' + u.version_name + ' (' + u.version_code + ') is waiting on the phone', 'The phone runs ' + ver(live.app_version) + '. It asks before installing.', btn('Updates', () => go('updates'), 'ghost')));
  if (live && live.link_ok === false) out.push(item('bad', 'phone', live.name + ' is too old for this Companion', 'It runs ' + ver(live.app_version || '?') + ' and stays paired, but nothing syncs until it installs the update offered here.', btn('Updates', () => go('updates'), 'ghost')));
  if (s.library.failures.length) out.push(item('bad', 'list', 'The phone refused a playlist edit', s.library.failures[s.library.failures.length - 1].error, btn('Playlists', () => go('playlists'), 'ghost')));
  if (!s.ffmpeg) out.push(item('warn', 'wrench', 'ffmpeg is missing', 'Analysis and AAC conversion are off. Install it with: brew install ffmpeg'));
  if (!s.services.phone) out.push(item('warn', 'phone', 'The phone connection is off', 'The phone can\'t reach this Mac', btn('Settings', () => go('settings'), 'ghost')));
  if (s.build.phase === 'failed') out.push(item('bad', 'wrench', 'The last build failed', s.build.error || '', btn('Updates', () => go('updates'), 'ghost')));
  fill('attention', el('div', {class: 'list'}, out));
  $('attCard').hidden = !out.length;
  quiet();
}
let logCount = -1, logLast = 0, logSince = 0;
function renderLog(s) {
  const L = $('log');
  const last = s.log.length ? s.log[s.log.length - 1].at : 0;
  if (s.log.length === logCount && last === logLast) return;
  logCount = s.log.length; logLast = last;
  const lines = s.log.filter(l => l.at > logSince);
  const stick = L.scrollTop + L.clientHeight >= L.scrollHeight - 8;
  const fmt = t => new Date(t).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit', second: '2-digit'});
  L.replaceChildren(...lines.map(l => el('div', {}, el('time', {}, fmt(l.at)), l.text)));
  $('logSum').textContent = lines.length ? ' · ' + lines[lines.length - 1].text : ' · nothing yet';
  if (!lines.length) L.append(el('div', {class: 'faint'}, 'Nothing yet.'));
  if (stick) L.scrollTop = L.scrollHeight;
}

// ── Phone health ──
let histDays = 30, histKey = '', histData = null;
function renderPhone(s) {
  const h = s.health.latest;
  $('phoneBody').hidden = !h;
  fill('phoneEmpty', h ? null : el('div', {class: 'card'}, empty('phone', 'No health report yet',
    live ? live.name + ' runs a Mai An without health reports. Update it from the Updates page and its battery, storage and library show here.' : 'When the phone connects it reports its battery, storage and library here, then every 5 minutes.')));
  renderOffload(s); renderSessions(s);
  if (!h) { fill('phoneHeadRight'); return; }
  const d = h.device || {}, b = h.battery || {}, st = h.storage || {}, lib = h.library || {}, app = h.app || {};
  $('phoneSub').textContent = (h.name || 'The phone') + ' · reported ' + agoMs(h.at) + (live ? '' : ' · not connected now');
  fill('phoneHeadRight', d.model ? badge((d.manufacturer && !d.model.toLowerCase().includes(d.manufacturer.toLowerCase()) ? d.manufacturer + ' ' : '') + d.model) : null, d.android ? badge('Android ' + d.android) : null);
  const tiles = [];
  if (b.level != null) {
    const sev = b.level < 15 ? 'bad' : b.level < 30 ? 'warn' : 'ok';
    tiles.push(el('div', {class: 'tile'}, el('div', {class: 'l'}, icon(b.charging ? 'bolt' : 'battery'), 'Battery'),
      el('div', {class: 'v'}, b.level + '%', el('small', {}, b.charging ? 'charging' + (b.plugged ? ' · ' + b.plugged.toUpperCase() : '') : 'on battery')),
      meter([[b.level, sev]], 'thin'),
      el('div', {class: 'd', style: 'margin-top:6px'}, [b.temp != null ? b.temp.toFixed(1) + ' °C' : null, b.health ? 'health ' + b.health : null, b.cycles != null ? b.cycles + ' cycles' : null].filter(Boolean).join(' · '))));
  }
  if (st.total) {
    const used = st.total - st.free, p = pctOf(used, st.total);
    tiles.push(el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('disk'), 'Storage'),
      el('div', {class: 'v'}, size(st.free), el('small', {}, 'free of ' + size(st.total))),
      meter([[p, p > 92 ? 'bad' : p > 80 ? 'warn' : '']], 'thin'),
      el('div', {class: 'd', style: 'margin-top:6px'}, Math.round(p) + '% used')));
  }
  if (d.mem_total) {
    const p = pctOf(d.mem_total - d.mem_free, d.mem_total);
    tiles.push(el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('chip'), 'Memory'),
      el('div', {class: 'v'}, size(d.mem_total - d.mem_free), el('small', {}, 'in use of ' + size(d.mem_total))),
      meter([[p, '']], 'thin'),
      el('div', {class: 'd', style: 'margin-top:6px'}, [size(d.mem_free) + ' available', d.power_save ? 'Battery saver on' : null, d.thermal > 1 ? 'Thermal throttling (' + d.thermal + ')' : 'Cool'].filter(Boolean).join(' · '))));
  }
  tiles.push(el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('phone'), 'Software'),
    el('div', {class: 'v', style: 'font-size:19px'}, app.version ? 'Mai An ' + app.version.split('+')[0] : 'Mai An'),
    el('div', {class: 'd'}, app.version ? 'build ' + (app.version.split('+')[1] || '?') : ''),
    el('div', {class: 'd'}, app.engine ? 'Soulseek engine ' + ver(app.engine) : 'No Soulseek engine')));
  fill('phoneTiles', tiles);
  // library
  const t = (label, v, sub) => el('div', {class: 'tile', style: 'background:var(--card2);border:0'}, el('div', {class: 'l'}, label), el('div', {class: 'v', style: 'font-size:21px'}, v), sub ? el('div', {class: 'd'}, sub) : null);
  const an = lib.tracks ? pctOf(lib.analysed, lib.tracks) : 0;
  fill('libTiles',
    t('Tracks', compact(lib.tracks || 0)), t('Albums', compact(lib.albums || 0)), t('Artists', compact(lib.artists || 0)),
    t('Music', dur(lib.seconds || 0)), t('Playlists', String(lib.playlists || 0)), t('Played this week', compact(lib.plays_7d || 0)),
    el('div', {style: 'grid-column:1/-1'}, el('div', {class: 'row between small'}, el('span', {class: 'strong'}, 'Analysed'), el('span', {class: 'mute num'}, compact(lib.analysed || 0) + ' of ' + compact(lib.tracks || 0) + ' · ' + Math.round(an) + '%')),
      meter([[an, an >= 99 ? 'ok' : '']])));
  $('libAt').textContent = 'as of ' + agoMs(h.at);
  const f = Object.entries(lib.formats || {}).sort((a, b) => b[1] - a[1]);
  const max = f.length ? f[0][1] : 1, total = f.reduce((a, x) => a + x[1], 0);
  fill('formats', f.length ? el('div', {class: 'hbars'}, f.map(([k, n]) => {
    const tr = el('div', {class: 'track'}, el('i', {}));
    tr.firstChild.style.width = pctOf(n, max) + '%';
    return el('div', {class: 'hbar', title: n + ' ' + k.toUpperCase() + ' tracks (' + Math.round(n / total * 100) + '%)'}, el('span', {class: 'k'}, k), tr, el('span', {class: 'n'}, n.toLocaleString() + ' · ' + Math.round(n / total * 100) + '%'));
  })) : empty(null, 'No tracks', ''));
  // charts
  const key = histDays + '|' + s.health.samples;
  if (key !== histKey) { histKey = key; get('/api/health/history?days=' + histDays).then(r => { histData = r.samples; drawCharts(); }); }
  else if (histData) drawCharts();
}
let chartW = 0;
function drawCharts() {
  if (!histData || document.body.dataset.page !== 'phone') return;
  const pts = k => histData.filter(x => x[k] != null).map(x => ({t: x.t, v: x[k]}));
  lineChart($('chTracks'), pts('tracks'), v => Math.round(v).toLocaleString() + ' tracks', {});
  lineChart($('chFree'), pts('free'), v => size(v) + ' free', {axis: v => v <= 0 ? '0' : size(v)});
  lineChart($('chBattery'), pts('battery'), v => Math.round(v) + '%', {min0: true, max: 100, axis: v => Math.round(v) + '%'});
}
window.addEventListener('resize', () => { clearTimeout(chartW); chartW = setTimeout(drawCharts, 150); });
function niceAxis(v) { return v >= 1e4 ? compact(v) : Math.round(v).toLocaleString(); }
function lineChart(box, pts, fmt, opt) {
  box.replaceChildren();
  if (pts.length < 2) { box.append(el('div', {class: 'chart-empty'}, pts.length ? 'One report so far: ' + fmt(pts[0].v) : 'No reports in this range yet')); return; }
  const W = Math.max(200, box.clientWidth), Hh = 150, L = 46, R = 10, T = 12, B = 20;
  let lo = Math.min(...pts.map(p => p.v)), hi = Math.max(...pts.map(p => p.v));
  if (opt.min0) lo = 0;
  if (opt.max != null) hi = Math.max(hi, opt.max);
  if (hi === lo) { hi += 1; lo = Math.max(0, lo - 1); }
  const pad = (hi - lo) * 0.08; if (!opt.min0) lo -= pad; if (opt.max == null) hi += pad;
  const t0 = pts[0].t, t1 = pts[pts.length - 1].t;
  const x = t => L + (W - L - R) * (t1 === t0 ? 0.5 : (t - t0) / (t1 - t0));
  const y = v => T + (Hh - T - B) * (1 - (v - lo) / (hi - lo));
  const s = sv('svg', {viewBox: `0 0 ${W} ${Hh}`, preserveAspectRatio: 'none', role: 'img'});
  s.style.height = Hh + 'px';
  const g = sv('g', {class: 'grid'}), ax = sv('g', {class: 'axis'});
  for (let i = 0; i <= 2; i++) {
    const v = lo + (hi - lo) * i / 2, yy = y(v);
    g.append(sv('line', {x1: L, x2: W - R, y1: yy, y2: yy}));
    const tx = sv('text', {x: L - 8, y: yy + 3, 'text-anchor': 'end'}); tx.textContent = (opt.axis || niceAxis)(v); ax.append(tx);
  }
  for (const [tt, anchor] of [[t0, 'start'], [t1, 'end']]) { const tx = sv('text', {x: x(tt), y: Hh - 4, 'text-anchor': anchor}); tx.textContent = day(tt); ax.append(tx); }
  s.append(g, ax);
  const line = pts.map((p, i) => (i ? 'L' : 'M') + x(p.t).toFixed(1) + ' ' + y(p.v).toFixed(1)).join(' ');
  s.append(sv('path', {class: 'area', d: line + ` L ${x(t1).toFixed(1)} ${Hh - B} L ${x(t0).toFixed(1)} ${Hh - B} Z`}));
  s.append(sv('path', {class: 'line', d: line}));
  const last = pts[pts.length - 1];
  s.append(sv('circle', {class: 'pt', cx: x(last.t), cy: y(last.v), r: 4}));
  const cross = sv('line', {class: 'cross', y1: T, y2: Hh - B, visibility: 'hidden'});
  const dot = sv('circle', {class: 'pt', r: 4.5, visibility: 'hidden'});
  s.append(cross, dot);
  const hit = sv('rect', {x: L, y: 0, width: W - L - R, height: Hh, fill: 'transparent'});
  s.append(hit);
  const tip = el('div', {class: 'tip', hidden: true});
  box.append(s, tip, el('div', {class: 'tiny mute', style: 'margin-top:6px'}, 'Now: ' + fmt(last.v)));
  const show = ev => {
    const r = s.getBoundingClientRect();
    const px = (ev.clientX - r.left) / r.width * W;
    let best = pts[0];
    for (const p of pts) if (Math.abs(x(p.t) - px) < Math.abs(x(best.t) - px)) best = p;
    const cx = x(best.t), cy = y(best.v);
    cross.setAttribute('x1', cx); cross.setAttribute('x2', cx); cross.setAttribute('visibility', 'visible');
    dot.setAttribute('cx', cx); dot.setAttribute('cy', cy); dot.setAttribute('visibility', 'visible');
    tip.hidden = false; tip.replaceChildren(fmt(best.v), el('span', {}, when(best.t)));
    tip.style.left = (cx / W * r.width) + 'px'; tip.style.top = (cy / Hh * r.height) + 'px';
  };
  hit.addEventListener('mousemove', show);
  hit.addEventListener('mouseleave', () => { cross.setAttribute('visibility', 'hidden'); dot.setAttribute('visibility', 'hidden'); tip.hidden = true; });
}
$('range').addEventListener('click', e => {
  const d = e.target.dataset && e.target.dataset.d; if (!d) return;
  histDays = +d; for (const b of $('range').children) b.classList.toggle('on', b === e.target);
  if (S) renderPhone(S);
});
function renderOffload(s) {
  const o = s.offload, out = [];
  if (!o.total) out.push(el('div', {class: 'small mute'}, 'Idle. Start “Offload to Mac” on the phone and the analysis runs here, using every core.'));
  else {
    const pct = Math.min(100, Math.round(o.done / o.total * 100)), done = o.done >= o.total;
    out.push(el('div', {class: 'row between'}, el('span', {class: 'strong', style: 'font-size:20px'}, pct + '%'), el('span', {class: 'small mute'}, o.done + ' of ' + o.total + ' tracks' + (o.active && o.rate ? ' · ' + o.rate.toFixed(1) + '/s' : ''))));
    const b = el('div', {class: 'bar' + (done ? ' ok' : ''), style: 'margin:8px 0'}, el('i', {})); b.firstChild.style.width = pct + '%'; out.push(b);
    if (o.active && o.current) out.push(el('div', {class: 'tiny mono mute ell'}, o.current));
    out.push(el('div', {class: 'grid g3', style: 'gap:8px;margin-top:10px'},
      [['from the Mac\'s cache', o.cached], ['analysed now', o.extracted], ['failed', o.failed]].map(([l, n]) => el('div', {class: 'tile', style: 'background:var(--card2);border:0;padding:9px 12px'}, el('div', {class: 'v', style: 'font-size:18px;margin:0' + (l === 'failed' && n ? ';color:var(--bad)' : '')}, String(n)), el('div', {class: 'd'}, l)))));
  }
  if (!s.ffmpeg) out.push(notice('warn', 'alert', 'ffmpeg is missing: analysis and AAC conversion are off. Install it with: brew install ffmpeg'));
  out.push(el('div', {class: 'tiny mute', style: 'margin-top:10px'}, s.cached_tracks.toLocaleString() + ' tracks analysed on this Mac so far.'));
  fill('offBody', out);
  fill('offRight', o.total ? badge(o.active ? 'Analysing' : o.done >= o.total ? 'Finished' : 'Paused', o.active ? 'acc' : o.done >= o.total ? 'ok' : '') : null);
}
function renderSessions(s) {
  const ss = s.health.sessions;
  $('connWeek').textContent = s.health.connected_7d_ms ? dur(s.health.connected_7d_ms / 1000) + ' this week' : '';
  fill('sessions', ss.length ? el('div', {class: 'list'}, ss.slice(0, 8).map(x => {
    const open = x.end == null, len = ((x.end || x.last || Date.now()) - x.start) / 1000;
    return item(open ? 'ok' : '', 'phone', x.device, when(x.start) + (open ? ' · connected now' : ' · ' + dur(len)), open ? badge('Live', 'ok') : null);
  })) : empty(null, 'No connections yet', 'Each time the phone connects it shows here.'));
}

// ── adding to playlists, from anywhere ──
const nTracks = n => n.toLocaleString() + ' track' + (n === 1 ? '' : 's');
function addToPlaylist(anchor, paths, what) {
  const L = S && S.library;
  paths = [...new Set(paths.filter(Boolean))];
  if (!L || !L.known) { toast('The phone hasn\'t shared its playlists yet'); return; }
  if (!paths.length) return;
  const label = what || nTracks(paths.length);
  openPicker(anchor, {
    placeholder: paths.length === 1 ? 'Add to which playlist?' : 'Add ' + nTracks(paths.length) + ' to…',
    items: L.playlists.filter(p => !p.deleting && !isLive(p.smart)).map(p => ({label: p.name, sub: p.count, swatch: p.color || '#FF9F0A', disabled: p.new, title: p.new ? 'Waiting for the phone to create it' : null,
      run: () => op({op: 'add', playlist: p.id, paths}, label + ' → ' + p.name)})),
    empty: 'No playlists yet',
    create: q => ({label: 'New playlist “' + q + '”', icon: 'plus', run: () => op({op: 'create', name: q, color: SWATCHES[0], paths}, 'Made “' + q + '” with ' + label)}),
    foot: [{label: 'New playlist…', icon: 'plus', run: () => newPlaylistPop(anchor, paths)}],
  });
}
function newPlaylistPop(anchor, paths, then) {
  closeMenu();
  paths = paths || [];
  let color = SWATCHES[0];
  const name = el('input', {type: 'text', placeholder: 'Playlist name', maxlength: '200', 'aria-label': 'Playlist name'});
  const sws = el('div', {class: 'sws'}, SWATCHES.map(c => el('button', {type: 'button', class: c === color ? 'on' : '', title: c, 'aria-label': 'Colour ' + c, style: '--c:' + c, onclick: e => { color = c; for (const x of sws.children) x.classList.toggle('on', x === e.currentTarget); name.focus(); }})));
  const create = async () => {
    const n = name.value.trim(); if (!n) { name.focus(); return; }
    const r = await op({op: 'create', name: n, color, paths}, paths.length ? 'Made “' + n + '” with ' + nTracks(paths.length) : 'Made “' + n + '”');
    if (r._ok) { closeMenu(); if (then) then(r); }
  };
  name.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); create(); } });
  const pop = el('div', {class: 'menu-pop form', role: 'dialog', 'aria-label': 'New playlist'},
    el('div', {class: 'small strong'}, paths.length ? 'New playlist with ' + nTracks(paths.length) : 'New playlist'),
    name, sws,
    el('div', {class: 'btns'}, btn('Create', create, 'primary'), btn('Cancel', () => closeMenu(true), 'ghost')),
    el('div', {class: 'tiny mute'}, 'Made on the phone ' + (S && linked(S) ? 'right away.' : 'when it next checks in.')));
  showPop(pop, anchor, true);
  name.focus();
}

// ── Playlists ──
let plSel = null, plData = null, plKey = '', plFilter = '', plSearch = '', plResults = [], plDrag = null;
const SWATCHES = ['#FF9F0A', '#FF453A', '#FF375F', '#BF5AF2', '#5E5CE6', '#0A84FF', '#40C8E0', '#30D158', '#FFD60A', '#AC8E68'];
function renderPlaylists(s) {
  const L = s.library;
  $('plMain').hidden = !L.known; $('plNew').disabled = !L.known;
  fill('plEmpty', L.known ? null : el('div', {class: 'card'}, empty('list', 'The phone hasn\'t shared its playlists yet',
    live ? live.name + ' runs a Mai An that doesn\'t share playlists. Update it from the Updates page.' : 'When the phone connects it shares its playlists, and you can edit them here.')));
  $('plSub').textContent = L.known ? L.playlists.length + ' playlists · ' + compact(L.tracks) + ' tracks on ' + (L.device || 'the phone') + ' · shared ' + agoMs(L.at) : 'The phone\'s playlists, edited from this Mac.';
  const banners = [];
  // While the phone is live an edit lands in a moment: the row badges say
  // enough. Otherwise say where the edits wait.
  if (L.pending && !linked(s)) banners.push(notice('acc', 'clock', el('span', {}, el('b', {}, L.pending + ' edit' + (L.pending === 1 ? '' : 's') + ' waiting for the phone'), linked(s) ? live.name + ' is live: it applies them right away.' : live ? live.name + ' applies them on its next check, within seconds.' : 'They apply when the phone next connects. Nothing is lost if this Mac restarts.')));
  if (L.failures.length) banners.push(notice('bad', 'alert', el('span', {}, el('b', {}, 'The phone refused ' + (L.failures.length === 1 ? 'an edit' : L.failures.length + ' edits')), L.failures.map(f => f.error).join(' · ')), btn('Dismiss', () => post('/api/library/dismiss'), 'ghost')));
  fill('plBanners', banners);
  if (!L.known) return;
  if (plSel == null && L.playlists.length) plSel = L.playlists[0].id;
  if (plSel != null && !L.playlists.some(p => String(p.id) === String(plSel))) {
    // A new playlist got its real id from the phone: follow it by name.
    const was = plData && L.playlists.find(p => p.name === plData.name);
    plSel = was ? was.id : (L.playlists[0] ? L.playlists[0].id : null);
  }
  const q = plFilter.toLowerCase();
  fill('plRows', L.playlists.filter(p => !q || String(p.name).toLowerCase().includes(q)).map(p => el('div', {class: 'pl-row' + (String(p.id) === String(plSel) ? ' on' : '') + (p.deleting ? ' deleting' : ''), onclick: () => { plSel = p.id; plKey = ''; render(S); }},
    swatch(p.color), el('div', {class: 't'}, el('b', {}, p.name), el('small', {}, (p.smart ? (SMART[p.smart.kind] || 'Smart') + ' · ' : '') + p.count + ' track' + (p.count === 1 ? '' : 's') + (p.seconds ? ' · ' + dur(p.seconds) : ''))),
    p.waiting ? badge(p.new ? 'New' : 'Edited', 'acc') : null)));
  if (!L.playlists.length) { fill('plDetail', empty('list', 'No playlists on the phone', 'Make one here and it appears on the phone.')); return; }
  const key = plSel + '|' + L.rev + '|' + L.at + '|' + L.pending + '|' + L.playlists.length;
  if (key !== plKey && !plDrag) {
    plKey = key;
    get('/api/library/playlist?id=' + encodeURIComponent(plSel)).then(d => { if (d && !d.error) { plData = d; drawPlaylist(); } });
  }
}
function swatch(c) { const e = el('span', {class: 'sw'}); e.style.background = c || '#FF9F0A'; return e; }
function drawPlaylist() {
  const p = plData; if (!p) return;
  // ro: nothing can change yet; fixed: a live smart playlist's songs are its rule's.
  const ro = p.new || p.deleting, sm = p.smart, fixed = ro || isLive(sm);
  const name = el('div', {class: 'pl-name', contenteditable: ro ? null : 'plaintext-only', spellcheck: 'false', title: ro ? '' : 'Click to rename'}, p.name);
  const commit = () => { const n = name.textContent.trim(); if (n && n !== p.name) op({op: 'rename', playlist: p.id, name: n}); else name.textContent = p.name; };
  name.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); name.blur(); } if (e.key === 'Escape') { name.textContent = p.name; name.blur(); } });
  name.addEventListener('blur', () => { if (!ro) commit(); });
  const cover = el('div', {class: 'pl-cover', title: ro ? '' : 'Change the colour'}, icon('note'));
  cover.style.background = p.color || '#FF9F0A';
  if (!ro) { const ci = el('input', {type: 'color', value: (p.color || '#FF9F0A').toLowerCase()}); ci.addEventListener('change', e => op({op: 'color', playlist: p.id, color: e.target.value.toUpperCase()})); cover.append(ci); }
  const tracks = p.tracks || [];
  const head = el('div', {class: 'pl-head'}, cover, el('div', {class: 'grow'}, name,
    el('div', {class: 'small mute'}, tracks.length + ' track' + (tracks.length === 1 ? '' : 's') + (p.seconds ? ' · ' + dur(p.seconds) : '') + (p.created ? ' · made ' + day(p.created * 1000) : '')),
    sm ? el('div', {class: 'small', style: 'margin-top:4px;display:flex;gap:6px;align-items:center'}, icon('spark'), smartLine(sm)) : null,
    p.missing ? el('div', {class: 'tiny mute'}, p.missing + ' song' + (p.missing === 1 ? ' is' : 's are') + ' no longer in the phone\'s library') : null,
    el('div', {class: 'btns', style: 'margin-top:6px'}, p.new ? badge('Waiting for the phone to create it', 'acc') : null, p.deleting ? badge('Being deleted', 'bad') : null, p.waiting && p.waiting.length && !p.new && !p.deleting ? badge(p.waiting.length + ' edit' + (p.waiting.length === 1 ? '' : 's') + ' waiting', 'acc') : null)),
    el('div', {class: 'btns'}, p.waiting && p.waiting.length ? btn('Undo edits', () => undoEdits(p), 'ghost', 'undo') : null,
      canDo('play_paths') && tracks.some(t => !t.missing) ? btn('Play', () => playPaths(tracks.filter(t => !t.missing).map(t => t.p), 0, '“' + p.name + '”'), 'primary', 'play') : null,
      canDo('play_paths') && tracks.some(t => !t.missing) ? btn('Shuffle', () => { const ps = tracks.filter(t => !t.missing).map(t => t.p); for (let i = ps.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [ps[i], ps[j]] = [ps[j], ps[i]]; } playPaths(ps, 0, '“' + p.name + '” shuffled'); }, 'ghost', 'shuffle') : null,
      sm && !ro && sm.kind === 'walk' ? btn('Extend', () => op({op: 'extend', playlist: p.id, count: 10}, 'Walking 10 songs further'), 'ghost', 'arrow') : null,
      more(b => [...queueItems(tracks.filter(t => !t.missing).map(t => t.p), 'the playlist'),
        fixed || tracks.length < 2 ? null : {label: 'Sort by…', icon: 'sort', run: () => openMenu(b, sortItems(p))},
        sm && !ro ? (isLive(sm) ? {label: 'Refresh now', icon: 'refresh', run: () => op({op: 'refresh', playlist: p.id}, 'Refreshing')} : {label: 'Rebuild the walk', icon: 'refresh', run: () => confirm('Walk again from ' + (sm.seed_label || 'the seed') + '? Songs you added, removed or moved are replaced.') && op({op: 'refresh', playlist: p.id}, 'Rebuilding')}) : null,
        sm && !ro ? {label: 'Size: ' + (sm.size || 25) + ' songs…', icon: 'list', run: () => openMenu(b, sizeItems(p))} : null,
        sm && !ro ? {label: 'Make it a plain playlist', icon: 'list', run: () => op({op: 'plain', playlist: p.id}, 'Now a plain playlist')} : null,
        sm ? '-' : null,
        {label: 'Duplicate', icon: 'copy', disabled: ro, run: () => op({op: 'duplicate', playlist: p.id}, 'Duplicating')},
        {label: 'Copy into a new playlist…', icon: 'addpl', disabled: !tracks.length, run: () => newPlaylistPop(b, tracks.filter(t => !t.missing).map(t => t.p))},
        {label: 'Export as M3U', icon: 'file', disabled: !tracks.some(t => !t.missing), run: () => exportM3u(p)},
        p.missing && !ro ? {label: 'Remove ' + p.missing + ' missing song' + (p.missing === 1 ? '' : 's'), icon: 'x', run: () => op({op: 'remove_missing', playlist: p.id}, 'Removing missing songs')} : null, '-',
        ro ? null : {label: 'Delete playlist…', icon: 'trash', danger: true, run: () => confirm('Delete "' + p.name + '" from the phone? The tracks stay in the library.') && op({op: 'delete', playlist: p.id})}], 'Playlist actions')));
  let body;
  if (!tracks.length) body = empty(sm ? 'spark' : 'note', isLive(sm) ? 'Nothing matches this rule yet' : 'This playlist is empty', fixed ? '' : 'Find tracks below to add them.');
  else {
    const tb = el('tbody');
    tracks.forEach((t, i) => {
      const live = tracks.filter(x => !x.missing).map(x => x.p);
      const tr = el('tr', {class: (t.waiting ? 'waiting ' : '') + (t.missing ? 'missing' : '') + (NP && NP.path === t.p ? ' playing' : ''), draggable: fixed ? null : 'true',
        ondblclick: t.missing ? null : () => playPaths(live, Math.max(0, live.indexOf(t.p)), '“' + p.name + '”')},
        el('td', {class: 'i'}, fixed ? String(i + 1) : el('span', {class: 'handle', title: 'Drag to reorder'}, String(i + 1))),
        el('td', {}, el('b', {class: 'ell'}, t.t || (t.p || '').split('/').pop()), el('small', {class: 'ell'}, t.missing ? 'No longer in the library' : (t.a || 'Unknown artist'))),
        el('td', {class: 'mute ell'}, t.al || ''),
        el('td', {class: 'f'}, t.f ? el('span', {class: 'fmt'}, t.f) : null),
        el('td', {class: 'd'}, t.d ? mmss(t.d) : ''),
        el('td', {class: 'x'}, more(b => [t.missing ? null : playFromItem(live, live.indexOf(t.p), '“' + p.name + '”'), ...(t.missing ? [] : queueItems([t.p])),
          t.missing ? null : {label: 'Add to another playlist…', icon: 'addpl', run: () => addToPlaylist(b, [t.p], '“' + (t.t || 'It') + '”')},
          t.missing ? null : {label: 'Seed walk playlist from this…', icon: 'spark', run: () => smartPop(b, t)}, '-',
          fixed ? null : {label: 'Remove from the playlist', icon: 'x', danger: true, run: () => op({op: 'remove', playlist: p.id, path: t.p})}], 'Actions for ' + (t.t || 'this track'))));
      if (!fixed) {
        tr.addEventListener('dragstart', e => { plDrag = i; tr.classList.add('drag'); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/x-maian-row', String(i)); });
        tr.addEventListener('dragend', () => { plDrag = null; tr.classList.remove('drag'); for (const r of tb.children) r.classList.remove('over'); });
        tr.addEventListener('dragover', e => { if (plDrag == null) return; e.preventDefault(); e.stopPropagation(); for (const r of tb.children) r.classList.toggle('over', r === tr); });
        tr.addEventListener('drop', e => {
          if (plDrag == null) return; e.preventDefault(); e.stopPropagation();
          const from = plDrag, to = i; plDrag = null;
          if (from === to) return drawPlaylist();
          const order = tracks.map(x => x.p); const [m] = order.splice(from, 1); order.splice(to, 0, m);
          const [mt] = tracks.splice(from, 1); tracks.splice(to, 0, mt);
          drawPlaylist();
          op({op: 'order', playlist: p.id, paths: order});
        });
      }
      tb.append(tr);
    });
    body = el('table', {class: 'tracks'}, el('thead', {}, el('tr', {}, el('th', {}, '#'), el('th', {}, 'Title'), el('th', {}, 'Album'), el('th', {}, ''), el('th', {style: 'text-align:right'}, 'Time'), el('th', {}))), tb);
  }
  fill('plDetail', head, body, fixed ? null : addBox(p));
}
function addBox(p) {
  const have = new Set((p.tracks || []).map(t => t.p));
  const input = el('input', {type: 'search', placeholder: 'Find tracks in the phone\'s library to add', value: plSearch});
  const res = el('div', {class: 'results'});
  const draw = () => {
    const fresh = plResults.filter(t => !have.has(t.p));
    res.replaceChildren(...(plSearch.trim() && !plResults.length ? [el('div', {class: 'small mute', style: 'padding:8px 4px'}, 'No tracks match.')] : []),
      ...(fresh.length > 1 ? [el('div', {class: 'row between', style: 'padding:4px'}, el('span', {class: 'tiny mute'}, fresh.length + ' found'), btn('Add all ' + fresh.length, () => op({op: 'add', playlist: p.id, paths: fresh.map(t => t.p)}), 'ghost', 'plus'))] : []),
      ...plResults.map(t => item('', 'note', t.t || t.p.split('/').pop(), [t.a, t.al, t.d ? mmss(t.d) : null].filter(Boolean).join(' · '),
        have.has(t.p) ? badge('In the playlist') : btn('Add', () => op({op: 'add', playlist: p.id, paths: [t.p]}), '', 'plus'),
        more(() => queueItems([t.p]), 'Queue ' + (t.t || 'this track')))));
  };
  let tm;
  input.addEventListener('input', () => { plSearch = input.value; clearTimeout(tm); tm = setTimeout(async () => { plResults = plSearch.trim() ? (await get('/api/library/search?q=' + encodeURIComponent(plSearch))).tracks : []; draw(); }, 180); });
  draw();
  setTimeout(() => { if (plSearch && document.activeElement === document.body) { input.focus(); input.setSelectionRange(input.value.length, input.value.length); } }, 0);
  return el('div', {class: 'add'}, el('div', {class: 'small strong', style: 'margin-bottom:8px'}, 'Add tracks'), input, res);
}
async function op(body, done) {
  const r = await post('/api/library/op', body);
  if (r._ok) toast((done ? done + ' · ' : 'Saved: ') + (S && linked(S) ? 'on the phone in a moment' : live ? 'the phone applies it on its next check' : 'the phone applies it when it connects'));
  plKey = '';
  return r;
}
async function undoEdits(p) {
  for (const id of p.waiting) await post('/api/library/cancel', {id});
  plKey = ''; toast('Edits taken back');
}
$('plFilter').addEventListener('input', e => { plFilter = e.target.value; if (S) renderPlaylists(S); });
popper($('plNew'), b => openMenu(b, [
  {label: 'New playlist…', icon: 'plus', run: () => newPlaylistPop(b, [], r => { plSel = r.op.id; plKey = ''; render(S); })},
  {label: 'Smart playlist…', icon: 'spark', run: () => smartPop(b)},
  {label: 'Import M3U…', icon: 'file', run: () => importM3u()},
]));

// ── smart playlists ──
const SMART = {walk: 'Seed walk', mostPlayed: 'Most played', recentlyAdded: 'Recently added', recentlyPlayed: 'Recently played', neverPlayed: 'Never played', genre: 'Genre'};
const SMART_BLURB = {walk: 'Songs that flow on from one song. Made once; edit it freely afterwards.', mostPlayed: 'Your most listened songs. Updates itself.', recentlyAdded: 'The newest songs in the library. Updates itself.', recentlyPlayed: 'What you listened to lately. Updates itself.', neverPlayed: 'Songs not listened to yet. Updates itself.', genre: 'The newest songs of one genre. Updates itself.'};
const isLive = sm => !!(sm && sm.kind && sm.kind !== 'walk');
function smartLine(sm) {
  if (!sm) return '';
  if (sm.kind === 'walk') return 'Seed walk from ' + (sm.seed_label || 'a song') + (sm.focused ? ' · same genre' : '');
  if (sm.kind === 'genre') return (sm.genre || 'Genre') + ' · newest ' + (sm.size || 25) + ' · updates itself';
  return (SMART[sm.kind] || 'Smart') + ' · ' + (sm.size || 25) + ' songs · updates itself';
}
function smartPop(anchor, seed) {
  closeMenu();
  let kind = 'walk', size = 25, seedPath = seed ? seed.p : null, named = false;
  const kindSel = el('select', {'aria-label': 'Fill it with'}, Object.entries(SMART).map(([k, v]) => el('option', {value: k}, v)));
  const sizeSel = el('select', {'aria-label': 'Songs'}, [10, 25, 50, 100].map(n => el('option', {value: String(n), selected: n === 25 ? '' : null}, n + ' songs')));
  const blurb = el('div', {class: 'tiny mute'});
  const seedBox = el('div', {});
  const seedLabel = el('div', {class: 'small'});
  const seedFind = el('input', {type: 'search', placeholder: 'Find the seed song', 'aria-label': 'Seed song'});
  const seedRes = el('div', {class: 'results', style: 'max-height:160px;overflow:auto'});
  const focused = el('input', {type: 'checkbox'});
  const genre = el('input', {type: 'text', placeholder: 'Genre (as the phone names it)', 'aria-label': 'Genre'});
  const name = el('input', {type: 'text', placeholder: 'Playlist name', maxlength: '200', 'aria-label': 'Playlist name'});
  let seedTitle = seed ? (seed.t || seed.p.split('/').pop()) : '';
  const suggest = () => {
    if (named) return;
    name.value = kind === 'walk' ? (seedTitle ? 'Walk from ' + seedTitle : '') : kind === 'genre' ? genre.value.trim() : SMART[kind];
  };
  const draw = () => {
    blurb.textContent = SMART_BLURB[kind];
    seedBox.hidden = kind !== 'walk'; genre.hidden = kind !== 'genre';
    seedLabel.textContent = seedPath ? 'Starts from: ' + seedTitle : 'Choose the song it starts from';
  };
  let tm;
  seedFind.addEventListener('input', () => { clearTimeout(tm); tm = setTimeout(async () => {
    const q = seedFind.value.trim();
    const r = q ? (await get('/api/library/search?q=' + encodeURIComponent(q))).tracks : [];
    seedRes.replaceChildren(...r.slice(0, 30).map(t => el('button', {type: 'button', class: 'mi', onclick: () => { seedPath = t.p; seedTitle = t.t || t.p.split('/').pop(); seedRes.replaceChildren(); seedFind.value = ''; suggest(); draw(); }},
      icon('note'), el('span', {class: 'grow ell'}, (t.t || t.p.split('/').pop()) + (t.a ? ' · ' + t.a : '')))));
  }, 180); });
  kindSel.addEventListener('change', () => { kind = kindSel.value; suggest(); draw(); });
  sizeSel.addEventListener('change', () => { size = +sizeSel.value; });
  genre.addEventListener('input', suggest);
  name.addEventListener('input', () => { named = true; });
  seedBox.append(seedLabel, seedFind, seedRes, el('label', {class: 'small row', style: 'gap:6px;margin-top:4px'}, focused, 'Stay in its genre'));
  const create = async () => {
    const n = name.value.trim(); if (!n) { name.focus(); return; }
    if (kind === 'walk' && !seedPath) { seedFind.focus(); return; }
    if (kind === 'genre' && !genre.value.trim()) { genre.focus(); return; }
    const rule = {kind, size};
    if (kind === 'walk') { rule.seed = seedPath; if (focused.checked) rule.focused = true; }
    if (kind === 'genre') rule.genre = genre.value.trim();
    const r = await op({op: 'smart', name: n, color: SWATCHES[3], rule}, 'Making “' + n + '”');
    if (r._ok) { closeMenu(); plSel = r.op.id; plKey = ''; go('playlists'); render(S); }
  };
  name.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); create(); } });
  const pop = el('div', {class: 'menu-pop form', role: 'dialog', 'aria-label': 'Smart playlist', style: 'width:340px'},
    el('div', {class: 'small strong'}, 'Smart playlist'),
    el('div', {class: 'row', style: 'gap:8px'}, kindSel, sizeSel), blurb, seedBox, genre, name,
    el('div', {class: 'btns'}, btn('Create', create, 'primary'), btn('Cancel', () => closeMenu(true), 'ghost')),
    el('div', {class: 'tiny mute'}, 'The phone fills it from its own library and play history.'));
  draw(); suggest();
  showPop(pop, anchor, true);
  (seed ? name : kindSel).focus();
}
function importM3u() {
  const f = el('input', {type: 'file', accept: '.m3u,.m3u8,audio/x-mpegurl,audio/mpegurl', style: 'display:none'});
  f.addEventListener('change', async () => {
    const file = f.files && f.files[0]; f.remove();
    if (!file) return;
    const r = await post('/api/library/import_m3u', {name: file.name, text: await file.text()});
    if (r._ok) { toast('Imported ' + nTracks(r.matched) + (r.missed ? ', ' + r.missed + ' not on the phone' : '')); plSel = r.op.id; plKey = ''; go('playlists'); render(S); }
  });
  document.body.append(f); f.click();
}
function exportM3u(p) {
  const lines = ['#EXTM3U', '#PLAYLIST:' + p.name];
  for (const t of (p.tracks || []).filter(t => !t.missing)) {
    lines.push('#EXTINF:' + Math.round(t.d || 0) + ',' + (t.a ? t.a + ' - ' : '') + (t.t || t.p.split('/').pop()), t.p);
  }
  const a = el('a', {href: URL.createObjectURL(new Blob([lines.join('\n') + '\n'], {type: 'audio/x-mpegurl'})), download: String(p.name).replace(/[\\/:*?"<>|]/g, '_') + '.m3u8'});
  document.body.append(a); a.click(); setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
}
function sortItems(p) {
  return [['title', 'Title', 'note'], ['artist', 'Artist', 'user'], ['album', 'Album', 'disc'], ['added', 'Date added', 'clock'], ['duration', 'Length', 'clock'], ['reverse', 'Reverse current order', 'sort']]
    .map(([by, label, ic]) => ({label, icon: ic, run: () => op({op: 'sort', playlist: p.id, by}, 'Sorted by ' + label.toLowerCase())}));
}
function sizeItems(p) {
  return [10, 25, 50, 100].map(n => ({label: n + ' songs' + ((p.smart.size || 25) === n ? '  ✓' : ''), icon: 'list', run: () => (p.smart.kind !== 'walk' || confirm('Rebuild the walk at ' + n + ' songs? Your edits to it go.')) && op({op: 'refresh', playlist: p.id, size: n}, 'Resized to ' + n)}));
}

// ── Library: the phone's catalogue on the big screen ──
// Click selects (⌘ adds, ⇧ a range, ⌘A all), double-click plays from that
// row; the bar at the bottom acts on the selection.
const LB = {view: 'tracks', q: '', sort: 'artist', desc: false, artist: null, album: null, days: 30,
  rows: [], total: 0, seconds: 0, key: '', sel: new Set(), anchor: null, groups: {}, groupsAt: 0};
let libReq = 0;
function renderLibrary(s) {
  const L = s.library;
  $('libMain').hidden = !L.known;
  fill('libEmpty', L.known ? null : el('div', {class: 'card'}, empty('search', 'The phone hasn\'t shared its library yet',
    live ? live.name + ' runs a Mai An that doesn\'t share its library. Update it from the Updates page.' : 'When the phone connects it shares its library, and you can browse and play it here.')));
  $('libSub').textContent = L.known ? [compact(L.tracks) + ' tracks on ' + (L.device || 'the phone'), L.plays ? compact(L.plays) + ' plays' : null, 'updated ' + agoMs(L.at)].filter(Boolean).join(' · ') : 'The phone\'s tracks, copied to this Mac.';
  for (const b of $('libTabs').children) b.classList.toggle('on', b.dataset.v === LB.view);
  if (!L.known) return;
  $('libArtist').hidden = $('libAlbum').hidden = LB.view !== 'tracks';
  pill($('libArtist'), LB.artist, 'All artists');
  pill($('libAlbum'), LB.album, 'All albums');
  const key = [LB.view, LB.q, LB.sort, LB.desc, LB.artist, LB.album, LB.days, L.seq, L.rev, L.at, L.plays].join('|');
  if (key !== LB.key) { LB.key = key; libLoad(false); }
  else paintNowRow();
  drawSelbar();
}
function pill(b, v, none) {
  b.classList.toggle('on', !!v);
  b.replaceChildren(el('span', {class: 'ell'}, v || none), v ? el('span', {class: 'clr', title: 'Show all', onclick: e => { e.stopPropagation(); clearFilter(b === $('libArtist') ? 'artist' : 'album'); }}, icon('x')) : el('span', {class: 'chev'}));
}
function clearFilter(k) { LB[k] = null; if (k === 'artist') LB.album = null; LB.sel.clear(); renderLibrary(S); }
function setFilter(k, v) {
  LB.view = 'tracks'; LB.q = ''; $('libQ').value = '';
  LB[k] = v; if (k === 'artist') LB.album = null;
  LB.sel.clear();
  if (document.body.dataset.page !== 'library') go('library'); else renderLibrary(S);
}
async function libLoad(more) {
  const n = ++libReq;
  let d;
  if (LB.view === 'tracks') {
    const qs = new URLSearchParams({q: LB.q, sort: LB.sort, desc: LB.desc ? '1' : '0', artist: LB.artist || '', album: LB.album || '',
      offset: more ? LB.rows.length : 0, limit: more ? 300 : Math.max(300, Math.min(LB.rows.length, 1000))});
    d = await get('/api/library/tracks?' + qs).catch(() => null);
  } else {
    d = await get('/api/library/history?' + (LB.view === 'top' ? 'top=1&days=' + LB.days : '')).catch(() => null);
    if (d) {
      const words = LB.q.toLowerCase().split(/\s+/).filter(Boolean);
      d.rows = d.rows.filter(t => { const h = [t.t, t.a, t.al, t.p].join(' ').toLowerCase(); return words.every(w => h.includes(w)); });
      d.total = d.rows.length; d.seconds = null;
    }
  }
  if (n !== libReq || !d) return;
  LB.rows = more ? LB.rows.concat(d.rows) : d.rows;
  LB.total = d.total; LB.seconds = d.seconds;
  const have = new Set(LB.rows.map(r => r.p));
  for (const p of [...LB.sel]) if (!have.has(p)) LB.sel.delete(p);
  drawLib();
}
function drawLib() {
  const v = LB.view, rows = LB.rows;
  const th = (label, key, cls) => {
    const sortable = v === 'tracks' && key;
    const on = sortable && LB.sort === key;
    return el('th', {class: (cls || '') + (sortable ? ' sort' : '') + (on ? ' on' + (LB.desc ? ' desc' : '') : ''), 'aria-sort': on ? (LB.desc ? 'descending' : 'ascending') : null,
      onclick: sortable ? () => { if (LB.sort === key) LB.desc = !LB.desc; else { LB.sort = key; LB.desc = false; } renderLibrary(S); } : null}, label);
  };
  const third = {tracks: th('', 'format', 'f'), recent: th('Played', null, 'w'), top: th('Plays', null, 'n')}[v];
  const head = el('thead', {}, el('tr', {}, th('#', null, 'i'), th('Title', 'title'), th('Artist', 'artist'), th('Album', 'album'), third, th('Time', 'time', 'd'), el('th', {class: 'x'})));
  const tb = el('tbody');
  rows.forEach((t, i) => {
    const name = t.t || (t.p || '').split('/').pop();
    let extra;
    if (v === 'tracks') extra = el('td', {class: 'f'}, t.f ? el('span', {class: 'fmt'}, t.f) : null);
    else if (v === 'recent') extra = el('td', {class: 'mute w'}, agoMs(t.at), /skip/.test(t.e || '') ? el('span', {class: 'fmt', style: 'margin-left:6px', title: 'Skipped'}, 'skip') : null);
    else extra = el('td', {class: 'n num'}, String(t.n));
    const lnk = (text, k) => text ? el('span', {class: 'lnk', title: 'Show all by ' + text, onclick: e => { e.stopPropagation(); setFilter(k, text); }}, text) : el('span', {class: 'faint'}, '—');
    const tr = el('tr', {'data-i': i, class: (LB.sel.has(t.p) ? 'sel' : '') + (t.missing ? ' missing' : ''),
      onclick: e => libClick(e, i), ondblclick: e => { e.preventDefault(); libPlayFrom(i); }},
      el('td', {class: 'i'}, String(i + 1)),
      el('td', {}, el('b', {class: 'ell'}, name)),
      el('td', {class: 'ell'}, lnk(t.a, 'artist')),
      el('td', {class: 'ell'}, lnk(t.al, 'album')),
      extra,
      el('td', {class: 'd'}, t.d ? mmss(t.d) : ''),
      el('td', {class: 'x'}, more(b => rowMenu(b, i), 'Actions for ' + name)));
    tb.append(tr);
  });
  fill('libTable', head, tb);
  if (!rows.length) fill('libTable', el('tbody', {}, el('tr', {}, el('td', {colspan: 7}, empty(v === 'tracks' ? 'search' : 'clock',
    v === 'tracks' ? 'No tracks match' : 'No plays yet', v === 'tracks' ? 'Try fewer words, or show all artists.' : 'What the phone plays shows here.')))));
  const left = LB.total - rows.length;
  fill('libMore', left > 0 ? el('div', {class: 'more-row'}, btn('Show ' + Math.min(300, left).toLocaleString() + ' more', () => libLoad(true), 'ghost'), el('span', {class: 'tiny mute'}, left.toLocaleString() + ' not shown')) : null);
  libCount();
  paintNowRow();
}
function libCount() {
  const v = LB.view;
  $('libCount').textContent = (v === 'tracks' ? nTracks(LB.total) + (LB.seconds ? ' · ' + dur(LB.seconds) : '') : v === 'recent' ? 'The last ' + nTracks(LB.total) + ' played' : nTracks(LB.total) + ' · last ' + LB.days + ' days')
    + (LB.sel.size ? ' · ' + LB.sel.size.toLocaleString() + ' selected' : '');
}
// The playing track, marked wherever it is in the table.
function paintNowRow() {
  const p = NP && NP.path;
  for (const tr of $('libTable').querySelectorAll('tbody tr[data-i]')) {
    const t = LB.rows[+tr.dataset.i], on = !!p && t && t.p === p;
    if (tr.classList.contains('playing') === on) continue;
    tr.classList.toggle('playing', on);
    const c = tr.firstChild; c.replaceChildren(on ? icon('wave') : String(+tr.dataset.i + 1));
  }
}
function libClick(e, i) {
  if (e.target.closest('button,.lnk')) return;
  const p = LB.rows[i].p;
  if (e.shiftKey && LB.anchor != null) {
    if (!e.metaKey && !e.ctrlKey) LB.sel.clear();
    const [a, b] = [Math.min(LB.anchor, i), Math.max(LB.anchor, i)];
    for (let k = a; k <= b; k++) LB.sel.add(LB.rows[k].p);
    getSelection().removeAllRanges();
  } else if (e.metaKey || e.ctrlKey) { if (LB.sel.has(p)) LB.sel.delete(p); else LB.sel.add(p); LB.anchor = i; }
  else { const only = LB.sel.size === 1 && LB.sel.has(p); LB.sel.clear(); if (!only) LB.sel.add(p); LB.anchor = i; }
  paintSel();
}
function paintSel() {
  for (const tr of $('libTable').querySelectorAll('tbody tr[data-i]')) { const t = LB.rows[+tr.dataset.i]; tr.classList.toggle('sel', !!t && LB.sel.has(t.p)); }
  libCount(); drawSelbar();
}
const selPaths = () => { const seen = new Set(); return LB.rows.filter(r => LB.sel.has(r.p) && !r.missing && !seen.has(r.p) && seen.add(r.p)).map(r => r.p); };
function drawSelbar() {
  const n = LB.sel.size, show = n > 0 && document.body.dataset.page === 'library';
  $('selbar').classList.toggle('show', show);
  if (!show) return;
  $('selN').textContent = n.toLocaleString() + ' selected';
  const why = queueWhy();
  $('selPlay').disabled = !canDo('play_paths'); $('selPlay').title = canDo('play_paths') ? 'Play the selection on the phone, in place of its queue' : (why || 'Update Mai An on the phone to play from here');
  for (const id of ['selNext', 'selLast']) { $(id).disabled = !!why; $(id).title = why || ''; }
}
// Play the table from row i: the rows around it go to the phone (500 at most).
function libPlayFrom(i) {
  const rows = LB.rows.filter(r => !r.missing), paths = rows.map(r => r.p);
  const at = rows.indexOf(LB.rows[i]);
  if (at < 0) return;
  playPaths(paths, at, LB.view === 'tracks' && (LB.album || LB.artist) ? '“' + (LB.album || LB.artist) + '”' : null);
}
function rowMenu(b, i) {
  const t = LB.rows[i];
  // ⋯ on a selected row acts on the whole selection.
  const many = LB.sel.has(t.p) && LB.sel.size > 1;
  const paths = many ? selPaths() : [t.p], what = many ? nTracks(paths.length) : '“' + (t.t || 'It') + '”';
  return [
    many ? {label: 'Play the selection', icon: 'play', disabled: !canDo('play_paths'), run: () => playPaths(paths, 0, what)} : playFromItem(null, i),
    ...queueItems(paths, many ? null : null),
    {label: 'Add to playlist…', icon: 'addpl', run: () => addToPlaylist(b, paths, what)},
    {label: 'New playlist from ' + (many ? 'these' : 'this') + '…', icon: 'plus', run: () => newPlaylistPop(b, paths)},
    many ? null : {label: 'Seed walk playlist from this…', icon: 'spark', run: () => smartPop(b, t)},
    '-',
    !many && t.a ? {label: 'All by ' + t.a, icon: 'user', run: () => setFilter('artist', t.a)} : null,
    !many && t.al ? {label: 'The album ' + t.al, icon: 'disc', run: () => setFilter('album', t.al)} : null,
  ];
}
async function groups(by) {
  const at = S ? S.library.at : 0;
  if (LB.groupsAt !== at) { LB.groups = {}; LB.groupsAt = at; }
  if (!LB.groups[by]) LB.groups[by] = (await get('/api/library/groups?by=' + by)).groups;
  return LB.groups[by];
}
popper($('libArtist'), async b => {
  const gs = await groups('artist');
  openPicker(b, {placeholder: 'Find an artist', empty: 'No artist by that name',
    top: [{label: 'All artists', icon: 'user', on: !LB.artist, run: () => clearFilter('artist')}],
    items: gs.map(g => ({label: g.name, sub: g.count, on: g.name === LB.artist, run: () => setFilter('artist', g.name)}))});
});
popper($('libAlbum'), async b => {
  let gs = await groups('album');
  if (LB.artist) { const mine = gs.filter(g => g.artist === LB.artist); if (mine.length) gs = mine; }
  openPicker(b, {placeholder: 'Find an album', empty: 'No album by that name',
    top: [{label: LB.artist ? 'Every album by ' + LB.artist : 'All albums', icon: 'disc', on: !LB.album, run: () => clearFilter('album')}],
    items: gs.map(g => ({label: g.name, find: g.artist, sub: LB.artist ? g.count : g.artist, on: g.name === LB.album, run: () => { const a = LB.artist; setFilter('album', g.name); LB.artist = a; renderLibrary(S); }}))});
});
let libT;
$('libQ').addEventListener('input', e => { clearTimeout(libT); libT = setTimeout(() => { LB.q = e.target.value; LB.sel.clear(); if (S) renderLibrary(S); }, 180); });
$('libTabs').addEventListener('click', e => { const v = e.target.dataset && e.target.dataset.v; if (!v || v === LB.view) return; LB.view = v; LB.rows = []; LB.sel.clear(); LB.anchor = null; if (S) renderLibrary(S); });
$('selX').addEventListener('click', () => { LB.sel.clear(); paintSel(); });
$('selPlay').addEventListener('click', () => { const p = selPaths(); playPaths(p, 0, nTracks(p.length)); });
$('selNext').addEventListener('click', () => enqueue('queue_next', selPaths()));
$('selLast').addEventListener('click', () => enqueue('queue_last', selPaths()));
popper($('selPl'), b => addToPlaylist(b, selPaths()));
document.addEventListener('keydown', e => {
  if (document.body.dataset.page !== 'library' || menuOpen || qdOpen) return;
  if (e.target.closest && e.target.closest('input,textarea,[contenteditable]')) return;
  if ((e.metaKey || e.ctrlKey) && e.key === 'a') { e.preventDefault(); for (const r of LB.rows) LB.sel.add(r.p); paintSel(); }
  else if (e.key === 'Escape' && LB.sel.size) { LB.sel.clear(); paintSel(); }
  else if (e.key === 'Enter' && LB.sel.size) { const i = LB.rows.findIndex(r => LB.sel.has(r.p)); if (i >= 0) libPlayFrom(i); }
});

// ── Transfers ──
let histTab = 'sent';
function renderTransfers(s) {
  for (const b of $('quality').children) b.classList.toggle('on', b.dataset.q === s.quality);
  $('recvDir').textContent = s.receive_dir;
  const rows = movingItems(s).filter(Boolean);
  for (const t of s.pending) {
    const p = s.streaming[t.id];
    if (p && !p.done) continue;
    rows.push(item('out', p && p.done ? 'check' : 'clock', t.title, [t.artist, qLabel(t.quality), size(t.size)].join(' · '),
      p && p.done ? badge('Downloaded, confirming', 'ok') : badge(live ? 'Next check' : 'Waiting for the phone'),
      more([{label: 'Don\'t send', icon: 'x', danger: true, run: () => post('/api/remove', {id: t.id})}], 'More for ' + t.title)));
  }
  fill('moving', rows.length ? el('div', {class: 'list'}, rows) : empty('send', 'Nothing in flight', 'Drop tracks above to send them; they wait here until the phone takes them.'));
  fill('queueRight', s.pending.length ? el('span', {class: 'small mute'}, s.pending.length + ' waiting') : null, s.prep ? btn('Cancel', () => post('/api/cancel-send'), 'ghost danger') : null, s.pending.length ? btn('Clear all', () => post('/api/clear-queue'), 'ghost danger') : null);
  for (const b of $('histTabs').children) b.classList.toggle('on', b.dataset.h === histTab);
  let list = [];
  if (histTab === 'sent') list = s.sent.map(r => item('ok', 'up', r.title || 'Track', [r.artist, qLabel(r.quality), size(r.size), 'to ' + r.to, agoMs(r.at)].filter(Boolean).join(' · ')));
  const fileMenu = (path, name) => more([{label: 'Show in Finder', icon: 'folder', run: () => post('/api/reveal', {path})}, {label: 'Copy path', icon: 'list', run: () => copyText(path, 'Path copied')}], 'More for ' + name);
  if (histTab === 'received') list = s.received.map(r => item('in', 'down', r.name, [r.from, size(r.size), agoMs(r.at)].join(' · '), fileMenu(r.path, r.name)));
  if (histTab === 'backups') list = s.backups.map(b => item('', 'box', 'Library backup', [b.name, size(b.size), agoMs(b.at)].join(' · '), fileMenu(b.path, b.name)));
  const none = {sent: ['Nothing sent yet', 'Tracks the phone confirms show here.'], received: ['Nothing received yet', 'On the phone, long-press a track → Send to Mac.'], backups: ['No backups', 'The phone uploads them from Companion & Sync → Back up to Mac.']}[histTab];
  fill('history', list.length ? el('div', {class: 'list'}, list) : empty(null, none[0], none[1]));
}
$('histTabs').addEventListener('click', e => { const h = e.target.dataset && e.target.dataset.h; if (h) { histTab = h; if (S) renderTransfers(S); } });

// ── Updates ──
function pipeline(onPhone, offered, offeredSub) {
  return el('div', {class: 'pipe'},
    el('div', {class: 'end'}, el('div', {class: 'l'}, 'On the phone'), el('div', {class: 'v ell'}, onPhone || '—')),
    el('div', {class: 'arrow'}, icon('arrow')),
    el('div', {class: 'end'}, el('div', {class: 'l'}, 'Offered'), el('div', {class: 'v ell'}, offered || 'Nothing'), offeredSub ? el('div', {class: 'tiny mute'}, offeredSub) : null));
}
function stepsFor(st) {
  const installed = st === 'installed', failed = st === 'failed' || st === 'declined';
  const idx = installed ? 3 : st === 'installing' ? 2 : (st === 'downloading' || st === 'downloaded') ? 1 : 0;
  const steps = el('div', {class: 'steps'});
  ['Offered', 'Downloaded', 'Installing', 'Installed'].forEach((l, i) => {
    if (i) steps.append(el('div', {class: 'link'}));
    const cls = failed && i === idx + 1 ? 'fail' : i < idx || (i === idx && installed) ? 'done' : i === idx ? 'now' : '';
    steps.append(el('div', {class: 'step ' + cls}, el('i', {}, i < idx || (installed && i === 3) ? '✓' : failed && i === idx + 1 ? '✕' : String(i + 1)), l));
  });
  return steps;
}
function servedBar(sv_) {
  if (!sv_ || sv_.done || sv_.error) return sv_ && sv_.error ? notice('warn', 'alert', sv_.error) : null;
  const b = el('div', {class: 'bar blue', style: 'margin-top:6px'}, el('i', {})); b.firstChild.style.width = pctOf(sv_.sent, sv_.total) + '%';
  return el('div', {style: 'margin:4px 0 10px'}, el('div', {class: 'row between small'}, el('span', {}, 'Downloading to ' + (sv_.device || 'the phone')), el('span', {class: 'mute num'}, size(sv_.sent) + ' of ' + size(sv_.total))), b);
}
const advKey = 'maian.updates.advanced';
let advForced = false;
$('updAdv').open = localStorage.getItem(advKey) === '1';
$('updAdv').addEventListener('toggle', () => localStorage.setItem(advKey, $('updAdv').open ? '1' : '0'));
function renderUpdates(s) {
  const u = s.update, c = u.current;
  // A build in flight or one that failed is worth seeing.
  if (['running', 'publishing', 'failed'].includes(s.build.phase) && !$('updAdv').open && !advForced) { advForced = true; $('updAdv').open = true; }
  if (!['running', 'publishing', 'failed'].includes(s.build.phase)) advForced = false;
  sw('auto', u.auto);
  $('watchText').textContent = u.watch_error ? 'Could not read the last build: ' + u.watch_error : u.watch_dir ? (u.auto ? 'Watching ' : 'Paused · ') + u.watch_dir : 'Choose the folder flutter build apk writes to';
  const e = s.engine_update;
  $('engWatchText').textContent = e.watch_error ? 'Could not offer the last engine build: ' + e.watch_error : e.watch_dir ? (u.auto ? 'Watching ' : 'Paused · ') + e.watch_dir : 'Choose the engine project';
  const onPhone = live && live.app_version ? ver(live.app_version) : (s.health.latest && s.health.latest.app && s.health.latest.app.version ? ver(s.health.latest.app.version) : null);
  const st = (u.phone && u.phone.state) || '';
  if (!c) {
    fill('updBody', pipeline(onPhone, null), el('div', {class: 'small mute'}, 'No build on offer. New builds in the watched folder are offered on their own; Advanced has the rest.'));
    fill('updRight', btn('Choose APK…', chooseApk, 'ghost'));
  } else {
    let note = linked(s) ? 'The phone is live: it sees it right away and asks before installing.' : 'The phone sees it on its next check (every 15 s while Mai An is open) and asks before installing.';
    if (st === 'installed') note = (u.phone.device || 'The phone') + ' runs this build.';
    else if (st === 'declined') note = 'Declined on the phone. Send again to ask once more.';
    else if (st === 'failed') note = 'Install failed: ' + (u.phone.error || 'unknown error');
    else if (st === 'installing') note = 'Waiting for the install to be confirmed on the phone.';
    if (live && live.app_package && live.app_package !== c.package) note = 'This APK is ' + c.package + ' but the phone runs ' + live.app_package + ': it won\'t be offered.';
    fill('updBody', pipeline(onPhone, c.version_name + ' (' + c.version_code + ')', [c.debuggable ? 'debug' : 'release', size(c.size), agoMs(c.published_at)].join(' · ')),
      stepsFor(st), servedBar(u.served),
      el('div', {class: 'small ' + (st === 'failed' ? '' : 'mute'), style: st === 'failed' ? 'color:var(--bad)' : ''}, note),
      el('dl', {class: 'kv', style: 'margin-top:12px'}, el('dt', {}, 'Package'), el('dd', {class: 'mono'}, c.package), el('dt', {}, 'From'), el('dd', {}, (c.file_name || 'APK') + ' · ' + c.source), el('dt', {}, 'SHA-256'), el('dd', {class: 'mono', title: c.sha256}, c.sha256.slice(0, 20) + '…')));
    fill('updRight', st !== 'installed' ? btn('Send again', () => post('/api/update/resend'), 'ghost', 'down') : null, more([{label: 'Show in Finder', icon: 'folder', run: () => post('/api/update/reveal')}, {label: 'Replace with another APK…', icon: 'box', run: chooseApk}, '-',
      {label: 'Withdraw the offer', icon: 'undo', danger: true, run: () => post('/api/update/withdraw')}], 'More for the app build'));
  }
  renderNotes(s);
  // engine
  const ec = e.current, est = (e.phone && e.phone.state) || '';
  const eOn = live && live.engine_version ? ver(live.engine_version) : (s.health.latest && s.health.latest.app && s.health.latest.app.engine ? ver(s.health.latest.app.engine) : null);
  if (!ec) {
    fill('engBody', pipeline(eOn, null), el('div', {class: 'small mute'}, 'No engine build on offer. It ships with the app: the phone installs both in one update.'));
    fill('engRight');
  } else {
    const keyOk = !e.app_signer || !ec.signer || e.app_signer === ec.signer;
    const installed = est === 'installed' || (live && live.engine_version === ec.version_name + '+' + ec.version_code);
    let note = 'Offered with the app: the phone installs it in the same update. It can\'t update while Soulseek is online.';
    if (installed) note = (e.phone && e.phone.device || 'The phone') + ' runs this engine.';
    else if (est === 'failed') note = 'Install failed: ' + (e.phone.error || 'unknown error');
    else if (est === 'declined') note = 'Declined on the phone.';
    fill('engBody', pipeline(eOn, ec.version_name + ' (' + ec.version_code + ')', [size(ec.size), agoMs(ec.published_at)].join(' · ')),
      stepsFor(installed ? 'installed' : est), servedBar(e.served),
      keyOk ? el('div', {class: 'small mute'}, note) : notice('bad', 'alert', 'Signed with a different key than the app: the phone will refuse it. Rebuild the engine with ~/.android/debug.keystore.'),
      el('dl', {class: 'kv', style: 'margin-top:12px'}, el('dt', {}, 'From'), el('dd', {}, (ec.file_name || 'APK') + ' · ' + ec.source), el('dt', {}, 'Signing key'), el('dd', {class: 'mono', title: ec.signer || ''}, ec.signer ? ec.signer.slice(0, 20) + '…' : 'unsigned')));
    fill('engRight', !installed ? btn('Send again', () => post('/api/update/resend', {target: 'engine'}), 'ghost', 'down') : null, more([{label: 'Show in Finder', icon: 'folder', run: () => post('/api/update/reveal', {target: 'engine'})}, '-',
      {label: 'Withdraw the offer', icon: 'undo', danger: true, run: () => post('/api/update/withdraw', {target: 'engine'})}], 'More for the engine build'));
  }
  renderBuild(s);
  const OUT = {installed: ['ok', 'check', 'Installed'], failed: ['bad', 'x', 'Failed'], declined: ['warn', 'x', 'Declined'], replaced: ['', 'undo', 'Replaced'], withdrawn: ['', 'undo', 'Withdrawn']};
  const hist = s.update_history || [];
  fill('updHistory', hist.length ? hist.map(h => {
    const o = OUT[h.outcome] || ['', 'clock', 'On offer'];
    return item(o[0], h.target === 'engine' ? 'box' : 'phone', (h.target === 'engine' ? 'Soulseek engine ' : 'Mai An ') + h.version_name + ' (' + h.version_code + ')',
      [when(h.at), h.source, size(h.size), h.outcome_at ? o[2].toLowerCase() + ' ' + agoMs(h.outcome_at) : null].filter(Boolean).join(' · ') + (h.notes ? ' — ' + h.notes.split('\n')[0] : ''),
      badge(o[2], o[0] === 'ok' ? 'ok' : o[0] === 'bad' ? 'bad' : o[0] === 'warn' ? 'warn' : h.outcome ? '' : 'acc'),
      more(() => [h.notes ? {label: 'Copy what\'s new', icon: 'list', run: () => copyText(h.notes, 'Notes copied')} : null,
        h.sha256 ? {label: 'Copy SHA-256', icon: 'check', run: () => copyText(h.sha256, 'SHA-256 copied')} : null,
        !h.outcome && h === hist.find(x => !x.outcome && x.target === h.target) ? '-' : null,
        !h.outcome && h === hist.find(x => !x.outcome && x.target === h.target) ? {label: 'Withdraw the offer', icon: 'undo', danger: true, run: () => confirm('Stop offering this build to the phone?') && post('/api/update/withdraw', {target: h.target})} : null], 'More for this build'));
  }) : empty(null, 'No builds offered yet', 'Each build offered to the phone, and what became of it, shows here.'));
}
const saveLater = (fn, ms) => { let t; return v => { clearTimeout(t); t = setTimeout(() => fn(v), ms); }; };
let draftDirty = false, offerDirty = false;
const saveDraft = saveLater(async v => { await post('/api/update/draft-notes', {text: v}); draftDirty = false; }, 600);
const saveOffer = saveLater(async v => { await post('/api/update/notes', {text: v}); offerDirty = false; $('offerNotesState').textContent = 'Saved · the phone sees it on its next check'; }, 800);
function renderNotes(s) {
  const d = $('draftNotes');
  if (!draftDirty && document.activeElement !== d && d.value !== (s.update.draft_notes || '')) d.value = s.update.draft_notes || '';
  const c = s.update.current;
  $('offerNotesBox').hidden = !c;
  const o = $('offerNotes');
  if (c && !offerDirty && document.activeElement !== o && o.value !== (c.notes || '')) o.value = c.notes || '';
}
$('draftNotes').addEventListener('input', e => { draftDirty = true; saveDraft(e.target.value); });
$('offerNotes').addEventListener('input', e => { offerDirty = true; $('offerNotesState').textContent = 'Editing…'; saveOffer(e.target.value); });
$('gitNotes').addEventListener('click', async () => {
  const r = await post('/api/update/git-notes');
  if (r.text == null) return;
  if (!r.text) { toast('No new commits since the last build'); return; }
  const d = $('draftNotes');
  d.value = d.value.trim() ? d.value.trimEnd() + '\n' + r.text : r.text;
  draftDirty = true; saveDraft(d.value);
});
let buildLines = -1, buildFirst = '';
function renderBuild(s) {
  const b = s.build, running = b.phase === 'running' || b.phase === 'publishing';
  $('buildProj').textContent = b.project ? (b.project.split('/').pop() + (b.version ? '  ·  version ' + b.version : '')) : 'No Flutter project chosen';
  $('buildPath').textContent = b.project || 'Choose the folder with the app\'s pubspec.yaml';
  sw('optArm', b.arm64); sw('optBump', b.bump);
  $('optArm').disabled = $('optBump').disabled = $('buildPick').disabled = running;
  $('buildRun').hidden = !running; $('buildBtns').hidden = running;
  $('buildGo').disabled = !b.project;
  $('buildHint').textContent = b.last_ms ? 'Usually takes about ' + clock(b.last_ms) : 'The first build can take a few minutes';
  fill('buildRight', running ? badge(b.phase === 'publishing' ? 'Offering' : 'Building', 'acc') : b.phase === 'done' ? badge('Built', 'ok') : b.phase === 'failed' ? badge('Failed', 'bad') : null);
  tickBuild();
  const took = b.ended_at && b.started_at ? ' in ' + clock(b.ended_at - b.started_at) : '';
  fill('buildResult', b.phase === 'done' ? notice('acc', 'check', 'Built ' + b.built + took + ' and offered to the phone.') : b.phase === 'failed' ? notice('bad', 'alert', b.error || 'The build failed') : b.phase === 'cancelled' ? el('div', {class: 'small mute'}, 'Build cancelled.') : null);
  const first = b.lines[0] || '';
  if (b.lines.length !== buildLines || first !== buildFirst) {
    const L = $('buildLog'), stick = L.scrollTop + L.clientHeight >= L.scrollHeight - 8;
    L.replaceChildren(...(b.lines.length ? b.lines.map(l => el('div', {}, l)) : [el('div', {class: 'faint'}, 'Nothing built yet.')]));
    if (stick) L.scrollTop = L.scrollHeight;
    if (b.phase === 'failed' && buildLines !== -1) $('buildOut').open = true;
    buildLines = b.lines.length; buildFirst = first;
  }
}
function tickBuild() {
  if (!S) return;
  const b = S.build;
  if (b.phase !== 'running' && b.phase !== 'publishing') return;
  const t = Date.now() - b.started_at, bar = $('buildBar');
  if (b.phase === 'running' && b.last_ms) { bar.className = 'bar'; bar.firstChild.style.width = Math.min(95, t / b.last_ms * 100) + '%'; }
  else { bar.className = 'bar indet'; bar.firstChild.style.width = ''; }
  const last = b.lines.length ? b.lines[b.lines.length - 1] : '';
  $('buildText').textContent = (b.phase === 'publishing' ? 'Offering to the phone…' : 'Building ' + clock(t)) + (b.phase === 'running' && last ? '  ·  ' + last.slice(0, 90) : '');
}
setInterval(tickBuild, 1000);

// ── Reports ──
let repOpen = null, repSig = '', repBase = null, repMarking = false, repInView = false;
// Reports count as seen once their card has been on screen.
new IntersectionObserver(es => { repInView = es.some(e => e.isIntersecting); if (repInView && S) renderReportsSeen(S); }, {threshold: 0.25}).observe($('repCard'));
const repText = {};
function renderReportsSeen(s) {
  const R = s.reports, here = document.body.dataset.page === 'home' && repInView && !document.hidden;
  if (!here) repBase = null;
  else if (R.unseen && !repMarking) {
    if (repBase == null) repBase = R.seen_at;
    repMarking = true; post('/api/report/seen').finally(() => repMarking = false);
  }
}
function renderReports(s) {
  const R = s.reports, base = repBase ?? R.seen_at;
  $('repCard').hidden = !R.items.length;
  fill('repRight', R.items.length ? btn('Clear all', () => confirm('Delete all ' + R.total + ' reports?') && post('/api/report/clear'), 'ghost danger') : null);
  const sig = R.items.map(r => r.id).join() + '|' + repOpen + '|' + base + '|' + (repOpen && repText[repOpen] ? 1 : 0);
  if (sig === repSig) return;
  repSig = sig;
  if (!R.items.length) { fill('reports'); return; }
  fill('reports', R.items.map(r => {
    const isNew = r.at > base, open = repOpen === r.id;
    const row = el('div', {class: 'item', style: 'cursor:pointer', onclick: () => toggleReport(r.id)},
      el('div', {class: 'thumb ' + (r.kind === 'error' ? 'bad' : 'warn')}, icon('alert')),
      el('div', {class: 't'}, el('b', {}, r.title), el('small', {}, [(r.kind === 'error' ? 'Caught error' : 'Reported'), r.device, r.app_version, agoMs(r.at), r.count > 1 ? r.count + '×' : null, r.log_lines + ' log lines'].filter(Boolean).join(' · '))),
      isNew ? badge('New', 'bad') : null);
    if (!open) return row;
    return el('div', {}, row, el('pre', {class: 'reptext'}, repText[r.id] || 'Loading…'),
      el('div', {class: 'btns', style: 'margin-bottom:10px'}, btn('Copy report', () => copyReport(r.id), 'primary'),
        more([{label: 'Show in Finder', icon: 'folder', run: () => post('/api/report/reveal', {id: r.id})}, '-',
          {label: 'Delete report', icon: 'trash', danger: true, run: () => { repOpen = null; post('/api/report/delete', {id: r.id}); }}], 'More for this report')));
  }));
}
async function toggleReport(id) {
  repOpen = repOpen === id ? null : id;
  if (repOpen && !repText[id]) { const r = await post('/api/report/text', {id}); if (r.text) repText[id] = r.text; }
  if (S) renderReports(S);
}
async function copyReport(id) {
  const t = repText[id] || (await post('/api/report/text', {id})).text;
  if (!t) return;
  copyText(t, 'Report copied: paste it into an issue or a chat');
}
async function copyText(t, msg) {
  try { await navigator.clipboard.writeText(t); }
  catch (_) { const a = el('textarea', {}); a.value = t; document.body.append(a); a.select(); document.execCommand('copy'); a.remove(); }
  toast(msg || 'Copied');
}

// ── Settings ──
function usbStatus(s) {
  const u = s.services.usb_link || {};
  if (!s.services.phone) return ['', 'Needs the phone connection'];
  if (!s.services.usb) return ['', 'Off: plugging the phone in only charges it'];
  switch (u.state) {
    case 'live': return ['on', 'Connected: ' + (u.phone || 'phone')];
    case 'waiting': case 'switching': return ['busy', u.detail];
    case 'nolib': case 'error': case 'noaoa': return ['', u.detail];
    default: return ['on', 'Ready: plug the phone in'];
  }
}
const SVCS = [
  ['phone', 'Phone connection', 'Lets the phone pair, sync, offload and fetch updates.', s => s.services.listening ? ['on', 'Listening on port ' + s.port] : ['', 'Off: the phone can\'t reach this Mac']],
  ['beacon', 'Discovery', 'Announces this Mac on the network every 2 s so the phone finds it.', s => !s.services.phone ? ['', 'Needs the phone connection'] : s.services.beacon_live ? ['on', 'Announcing'] : ['', 'Off: a phone that paired before still connects']],
  ['usb', 'USB cable', 'Connects a phone plugged into this Mac: no Wi-Fi, no pairing, no USB debugging (Android accessory mode, as wired Android Auto).', usbStatus],
  ['offload', 'Analysis for the phone', 'Analyses tracks the phone offloads (ffmpeg).', s => s.services.offload ? (s.offload.active ? ['busy', 'Analysing now'] : ['on', 'Ready']) : ['', 'Off: the phone analyses on its own']],
  ['gentle', 'Low-power analysis', 'One track at a time instead of one per core: slower, cooler, quieter.', s => [s.services.gentle ? 'on' : '', 'Uses ' + s.services.workers + (s.services.workers === 1 ? ' core' : ' cores')]],
  ['awake', 'Keep the Mac awake during jobs', 'Stops sleep while tracks are analysed or sent.', s => s.services.awake_now ? ['busy', 'Holding the Mac awake now'] : [s.services.awake ? 'on' : '', s.services.awake ? 'Only while a job runs' : 'Off: the Mac may sleep mid-job']],
  ['watch', 'Watch for new builds', 'Checks the build folders every 4 s and offers each new APK.', s => !s.update.watch_dir ? ['', 'No folder chosen'] : [s.services.watch ? 'on' : '', s.services.watch ? 'Watching' : 'Off']],
  ['stop_gradle', 'Stop Gradle after builds', 'Frees 1–2 GB of memory after each build; the next one starts a little slower.', s => [s.services.stop_gradle ? 'on' : '', s.services.stop_gradle ? 'Stops after each build' : 'Gradle stays running']],
];
function renderSettings(s) {
  const box = $('svcs'); let on = 0;
  SVCS.forEach(([id, title, desc, status]) => {
    const v = !!s.services[id]; if (v) on++;
    let tile = box.querySelector('[data-svc="' + id + '"]');
    if (!tile) {
      tile = el('label', {class: 'svc', 'data-svc': id},
        el('div', {class: 'd'}, el('div', {class: 't'}, title), el('div', {class: 'x'}, desc), el('div', {class: 's'}, el('span', {class: 'dot'}), el('span', {}))),
        el('span', {class: 'switch'}, el('input', {type: 'checkbox', onchange: e => setService(id, e.target)}), el('span', {})));
      box.append(tile);
    }
    const input = tile.querySelector('input');
    if (document.activeElement !== input) input.checked = v;
    const [cls, text] = status(s);
    const st = tile.querySelector('.s'); st.className = 's ' + cls; st.lastChild.textContent = text;
    tile.classList.toggle('dis', ((id === 'beacon' || id === 'usb') && !s.services.phone) || (id === 'gentle' && !s.services.offload));
  });
  fill('svcRight', badge(on + ' of ' + SVCS.length + ' on'));
  sw('notify', s.notify); sw('login', s.login_item);
  const addr = s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network';
  fill('pairRight', !s.services.phone ? badge('Off', 'warn') : linked(s) ? badge('Live', 'ok') : live ? badge('Connected', 'ok') : null);
  fill('pairCard', el('div', {class: 'small mute'}, 'A new phone pairs with this PIN (Settings → Companion & Sync → Find Mac):'),
    el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
    el('dl', {class: 'kv', style: 'margin:10px 0 14px'}, el('dt', {}, 'Address'), el('dd', {class: 'mono'}, addr), el('dt', {}, 'Phone'), el('dd', {}, live ? live.name + ' · ' + viaOf(live) : s.last_client ? s.last_client + (s.away ? ' · ' + s.away.title.toLowerCase() : ' (last seen)') : '—')),
    el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), '', 'undo')), qrPair(s));
  renderRemote(s);
  fill('dangerCard', el('div', {class: 'opt', style: 'border-top:0;padding-top:0'},
    el('div', {}, el('div', {class: 't'}, 'Unpair every phone'), el('div', {class: 'x'}, 'Each phone forgets this Mac and needs the PIN again. Transfers waiting for it are kept.')),
    btn('Unpair…', () => confirm('Unpair every phone? They need a new PIN to reconnect.') && post('/api/unpair'), 'danger')));
}
// Remote access (A6): which relay carries the link when no direct path
// exists. Built once, so typing in the field survives each refresh.
let relayUi = null;
function renderRemote(s) {
  const r = s.remote, card = $('remoteCard');
  if (!r || !r.available) {
    relayUi = null; fill('remoteRight');
    fill('remoteCard', el('div', {class: 'small mute'}, 'Not available in this build: libmaian_p2p is missing.'));
    return;
  }
  fill('remoteRight', r.connected ? badge('Connected' + (r.path ? ' · ' + r.path : ''), 'ok') : r.phone ? badge('Phone paired') : badge('No phone yet'));
  if (!relayUi || !card.contains(relayUi.root)) {
    const using = el('dd', {class: 'ell'}), home = el('dd', {class: 'mono ell'}), phone = el('dd', {}), check = el('dd', {}), checkT = el('dt', {}, 'Relay check');
    const input = el('input', {type: 'text', placeholder: 'https://relay.example.com', spellcheck: 'false', autocomplete: 'off', 'aria-label': 'Relay address', style: 'flex:1;min-width:220px'});
    const save = btn('Use this relay', () => setRelay(input.value.trim()), 'ghost');
    const back = btn('Back to n0\'s relays', () => setRelay(''), 'ghost');
    input.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); save.click(); } });
    const root = el('div', {},
      el('div', {class: 'small mute'}, 'When the phone and this Mac can\'t reach each other directly, the link goes through a relay. The link is end-to-end encrypted: the relay\'s operator sees which two devices talk and when, never what they say. n0\'s public relays are the default; run your own iroh-relay to keep even that to yourself.'),
      el('dl', {class: 'kv', style: 'margin:12px 0'}, el('dt', {}, 'Phone'), phone, el('dt', {}, 'Relay'), using, el('dt', {}, 'Connected to'), home, checkT, check),
      el('div', {class: 'btns', style: 'flex-wrap:wrap'}, input, save, back),
      el('div', {class: 'small mute', style: 'margin-top:8px'}, 'A phone connected now is told before the Mac moves. A phone that\'s away and not connected learns the new relay only at its next connection at home or over the cable, or from a new QR code.'));
    relayUi = {root, using, home, phone, check, checkT, input, save, back};
    card.replaceChildren(root);
  }
  const u = relayUi;
  u.using.textContent = r.relay ? r.relay : 'n0\'s public relays (default)';
  u.using.className = r.relay ? 'mono ell' : 'ell';
  u.home.textContent = r.home_relay ? r.home_relay.replace(/\/$/, '') : r.running ? 'connecting…' : 'not running (no phone paired)';
  u.back.hidden = !r.relay;
  u.phone.textContent = r.connected ? 'Connected · ' + (r.path || 'connecting') : !r.phone ? 'None set up yet: it sets itself up the first time the phone connects at home or over the cable' : live ? 'Connected at home (' + viaOf(live) + ')' : s.away ? s.away.title + ' · ' + awaySince(s.away).toLowerCase() : 'Not connected';
  const c = r.relay_check;
  u.check.textContent = !c ? '' : (c.ok ? 'The relay answers' : c.error || 'The relay doesn\'t answer') + ' · checked ' + hhmm(c.at);
  u.check.style.color = c && !c.ok ? 'var(--bad)' : '';
  u.check.hidden = u.checkT.hidden = !c;
}
async function setRelay(url) {
  const r = S && S.remote, u = relayUi;
  if (!u) return;
  if (!url && !r.relay) return;
  if (r.phone && !r.connected && !confirm('The phone isn\'t connected now, so it can\'t be told. If it\'s away, it won\'t reach this Mac until it connects at home or over the cable, or scans a new QR code. Change the relay anyway?')) return;
  const label = u.save.lastChild.textContent;
  u.save.disabled = u.back.disabled = true;
  if (url) u.save.lastChild.textContent = 'Checking the relay…';
  const res = await post('/api/remote/relay', {url});
  u.save.disabled = u.back.disabled = false; u.save.lastChild.textContent = label;
  if (res._ok) { u.input.value = ''; toast(url ? 'Now using the relay at ' + url : 'Back on n0\'s public relays'); }
}
async function setService(id, input) {
  const on = input.checked;
  if (id === 'phone' && !on && !confirm('Turn off the phone connection? The phone disconnects until you turn it back on.')) { input.checked = true; return; }
  await post('/api/service', {name: id, on}); input.blur();
}

// ── routing ──
const PAGES = {home: renderHome, library: renderLibrary, playlists: renderPlaylists, transfers: renderTransfers, phone: renderPhone, updates: renderUpdates, settings: renderSettings};
function showPage(p) {
  if (!PAGES[p]) p = 'home';
  for (const sec of document.querySelectorAll('section.page')) sec.hidden = sec.dataset.page !== p;
  for (const a of $('menu').children) a.classList.toggle('on', a.dataset.page === p);
  document.body.dataset.page = p;
  if (location.hash !== '#' + p) history.replaceState(null, '', '#' + p);
  window.scrollTo(0, 0);
  if (S) { if (p === 'home') repSig = ''; render(S); }
}
// Old bookmarks: #music → Transfers, #app → Updates, #reports → the
// reports on Overview.
const ALIAS = {music: 'transfers', app: 'updates', reports: 'home'};
function route() {
  const h = location.hash.slice(1);
  showPage(ALIAS[h] || h);
  if (h === 'reports') { history.replaceState(null, '', '#home'); setTimeout(() => $('repCard').scrollIntoView({behavior: 'smooth', block: 'start'}), 50); }
}
window.addEventListener('hashchange', route);
window.addEventListener('keydown', e => {
  if (e.metaKey || e.ctrlKey || e.altKey || /INPUT|TEXTAREA|SELECT/.test(document.activeElement.tagName) || document.activeElement.isContentEditable) return;
  const i = '1234567'.indexOf(e.key); if (i >= 0) showPage(Object.keys(PAGES)[i]);
});
$('who').addEventListener('click', () => go('phone'));
route();

// ── actions ──
$('quality').addEventListener('click', e => { const q = e.target.dataset && e.target.dataset.q; if (q) { post('/api/quality', {quality: q}); for (const b of $('quality').children) b.classList.toggle('on', b === e.target); } });
$('openFolder').addEventListener('click', () => post('/api/open-folder'));
$('changeDir').addEventListener('click', () => post('/api/choose-receive-dir'));
$('logBox').open = localStorage.getItem('maian.log') === '1';
$('logBox').addEventListener('toggle', () => localStorage.setItem('maian.log', $('logBox').open ? '1' : '0'));
$('logClear').addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (S && S.log.length) { logSince = S.log[S.log.length - 1].at; logCount = -1; renderLog(S); } });
$('notify').addEventListener('change', e => post('/api/notify', {on: e.target.checked}));
$('login').addEventListener('change', e => post('/api/login-item', {on: e.target.checked}));
$('auto').addEventListener('change', e => post('/api/update/auto', {on: e.target.checked}));
$('watchPick').addEventListener('click', () => post('/api/update/watch-dir'));
$('engWatchPick').addEventListener('click', () => post('/api/update/engine-watch-dir'));
$('buildPick').addEventListener('click', () => post('/api/build/project'));
$('optArm').addEventListener('change', e => post('/api/build/option', {name: 'arm64', on: e.target.checked}));
$('optBump').addEventListener('change', e => post('/api/build/option', {name: 'bump', on: e.target.checked}));
$('buildGo').addEventListener('click', async () => { $('buildGo').disabled = true; $('buildOut').open = false; await post('/api/build/start'); });
$('buildCancel').addEventListener('click', () => post('/api/build/cancel'));
$('apkDrop').addEventListener('click', () => chooseApk());
$('quit').addEventListener('click', async () => {
  if (!confirm('Stop Mai An Companion? The phone loses its connection until you open it again.')) return;
  await post('/api/quit'); stopped();
});
async function chooseApk() {
  const r = await post('/api/update/choose');
  if (r.update) toast(offeredText(r.update));
  else if (r.picked === undefined && !r._ok) $('apkFile').click();
}
$('apkFile').addEventListener('change', e => { handleFiles(e.target.files); e.target.value = ''; });
const offeredText = u => 'Offering ' + (u.target === 'engine' ? 'Soulseek engine ' : '') + u.version_name + ' (' + u.version_code + ') to the phone';

const AUDIO = /\.(flac|mp3|m4a|aac|alac|wav|aiff?|ogg|opus|wv|ape)$/i;
async function handleFiles(files) {
  files = [...files].filter(f => f.size > 0);
  const apks = files.filter(f => /\.apk$/i.test(f.name)), audio = files.filter(f => AUDIO.test(f.name));
  if (apks.length) showPage('updates');
  for (const apk of apks.slice(0, 2)) {
    toast('Reading ' + apk.name + '…');
    const r = await fetch('/api/update/upload?name=' + encodeURIComponent(apk.name), {method: 'POST', headers: H, body: apk});
    const j = await r.json().catch(() => ({}));
    toast(j.update ? offeredText(j.update) : (j.error || 'Could not read the APK'));
  }
  if (!audio.length) { if (!apks.length && files.length) toast('Not audio or an APK'); return; }
  showPage('transfers');
  const paths = [], drop = $('drop'), was = drop.innerHTML;
  try {
    for (let i = 0; i < audio.length; i++) {
      drop.textContent = 'Reading ' + (i + 1) + ' of ' + audio.length + ' · ' + audio[i].name;
      const r = await fetch('/api/upload?name=' + encodeURIComponent(audio[i].name), {method: 'POST', headers: H, body: audio[i]});
      const j = await r.json();
      if (j.path) paths.push(j.path);
    }
    await post('/api/send', {paths, quality: S ? S.quality : 'aac_vbr_max', dsp: $('dsp').checked});
    toast('Preparing ' + paths.length + ' track' + (paths.length === 1 ? '' : 's') + ' for the phone');
  } finally { drop.innerHTML = was; }
}
$('drop').addEventListener('click', async () => {
  // The Mac's own picker gives real paths (no copy); a browser upload is the fallback.
  const r = await post('/api/choose-send', {quality: S ? S.quality : null, dsp: $('dsp').checked});
  if (r.queued) toast('Preparing ' + r.queued + ' track' + (r.queued === 1 ? '' : 's'));
  else if (r.native === false) $('file').click();
});
$('file').addEventListener('change', e => { handleFiles(e.target.files); e.target.value = ''; });
let depth = 0;
const fileDrag = e => e.dataTransfer && [...e.dataTransfer.types].includes('Files');
window.addEventListener('dragenter', e => { if (!fileDrag(e)) return; e.preventDefault(); depth++; document.body.classList.add('dragging'); });
window.addEventListener('dragleave', e => { if (!fileDrag(e)) return; e.preventDefault(); if (--depth <= 0) { depth = 0; document.body.classList.remove('dragging'); } });
window.addEventListener('dragover', e => { if (fileDrag(e)) e.preventDefault(); });
window.addEventListener('drop', e => { if (!fileDrag(e)) return; e.preventDefault(); depth = 0; document.body.classList.remove('dragging'); handleFiles(e.dataTransfer.files); });

// ── now playing on the phone (v3) ──
// The phone sends a frame on every change and a position every few
// seconds; between them the position runs on here.
let NP = null, npBase = 0, npAt = 0, npScrub = false, npWant = null, npArt;
// Shuffle and repeat taps hold their new state until the phone agrees.
const npHold = {};
const canDo = op => !!(S && linked(S) && (S.can || []).includes(op));
const REPEAT_NEXT = {none: 'one', one: 'all', all: 'none'};
const REPEAT_SAYS = {none: 'Repeat is off', one: 'Repeating this track', all: 'Repeating the queue'};
function renderMini(s) {
  const n = s.now, up = !!(n && s.live && s.live.up);
  $('mini').hidden = !up;
  document.body.classList.toggle('has-mini', up);
  if (!up) { NP = null; return; }
  // A tap waits for the phone's answer without flickering back.
  if (npWant && performance.now() < npWant.until && n.playing !== npWant.playing) n.playing = npWant.playing;
  else npWant = null;
  for (const k of ['shuffle', 'repeat']) {
    const h = npHold[k];
    if (h && performance.now() < h.until && n[k] !== h.v) n[k] = h.v; else delete npHold[k];
  }
  const was = NP && NP.path;
  NP = n;
  if (was !== n.path && document.body.dataset.page === 'library') paintNowRow();
  npBase = n.pos + (n.playing ? n.age : 0);
  npAt = performance.now();
  $('miniTitle').textContent = n.title || 'Unknown';
  $('miniTitle').title = n.title || '';
  $('miniSub').textContent = [n.artist, n.album].filter(Boolean).join(' · ');
  if (npArt !== n.art) {
    npArt = n.art;
    fill('miniArt', n.art ? el('img', {src: '/api/now/art?key=' + encodeURIComponent(n.art), alt: ''}) : icon('note'));
  }
  miniPlaying(n.playing);
  paintToggles(n);
  $('miniOn').replaceChildren(el('span', {class: 'dot on'}), 'On ' + n.device);
  $('miniDur').textContent = clock(n.dur);
  tickMini();
}
function miniPlaying(on) {
  $('mini').classList.toggle('paused', !on);
  $('miniPlayIco').toggleAttribute('hidden', on);
  $('miniPauseIco').toggleAttribute('hidden', !on);
  $('miniPlay').title = on ? 'Pause' : 'Play';
  $('miniPlay').setAttribute('aria-label', on ? 'Pause' : 'Play');
}
function npPos() {
  if (!NP) return 0;
  const p = NP.playing ? npBase + (performance.now() - npAt) : npBase;
  return NP.dur ? Math.min(p, NP.dur) : p;
}
function tickMini() {
  if (!NP || npScrub) return;
  const p = npPos(), bar = $('miniBar');
  $('miniPos').textContent = clock(p);
  bar.value = NP.dur ? Math.round(p / NP.dur * 1000) : 0;
  bar.style.setProperty('--p', bar.value / 10 + '%');
}
setInterval(tickMini, 250);
async function nowCmd(op, extra) {
  const r = await post('/api/now/cmd', {op, ...(extra || {})});
  if (!r._ok) npWant = null;
  return r;
}
$('miniPlay').addEventListener('click', () => {
  if (!NP) return;
  npBase = npPos(); npAt = performance.now();
  NP.playing = !NP.playing;
  npWant = {playing: NP.playing, until: performance.now() + 2500};
  miniPlaying(NP.playing);
  nowCmd('toggle');
});
$('miniPrev').addEventListener('click', () => nowCmd('previous'));
function paintToggles(n) {
  $('miniShuf').hidden = !canDo('shuffle'); $('miniRep').hidden = !canDo('repeat');
  $('miniShuf').setAttribute('aria-pressed', String(!!n.shuffle));
  $('miniRep').setAttribute('aria-pressed', String(n.repeat !== 'none'));
  $('miniRep').dataset.mode = n.repeat;
  $('miniRep').title = REPEAT_SAYS[n.repeat] + ' · click: ' + REPEAT_SAYS[REPEAT_NEXT[n.repeat]].toLowerCase();
}
function setShuffle(on) {
  if (!NP) return;
  npHold.shuffle = {v: on, until: performance.now() + 3000};
  NP.shuffle = on; paintToggles(NP); if (qdOpen) drawNP();
  nowCmd('shuffle', {on});
}
function setRepeat(mode) {
  if (!NP) return;
  npHold.repeat = {v: mode, until: performance.now() + 3000};
  NP.repeat = mode; paintToggles(NP); if (qdOpen) drawNP();
  nowCmd('repeat', {mode});
}
$('miniShuf').addEventListener('click', () => NP && setShuffle(!NP.shuffle));
$('miniRep').addEventListener('click', () => NP && setRepeat(REPEAT_NEXT[NP.repeat] || 'none'));
popper($('miniAdd'), b => NP && addToPlaylist(b, [NP.path], '“' + (NP.title || 'It') + '”'));
$('miniOpen').addEventListener('click', () => qdOpen ? closeQueue() : openQueue());
$('miniNext').addEventListener('click', () => nowCmd('next'));
$('miniBar').addEventListener('input', e => {
  if (!NP) return;
  npScrub = true;
  const ms = e.target.value / 1000 * NP.dur;
  $('miniPos').textContent = clock(ms);
  e.target.style.setProperty('--p', e.target.value / 10 + '%');
});
$('miniBar').addEventListener('change', e => {
  npScrub = false;
  if (!NP || !NP.dur) return;
  const ms = Math.round(e.target.value / 1000 * NP.dur);
  npBase = ms; npAt = performance.now();
  nowCmd('seek', {ms});
});
document.addEventListener('keydown', e => {
  // As in a player, unless typing: Space plays and pauses, ← → seek 10 s,
  // ⇧← ⇧→ skip.
  if (!NP || e.metaKey || e.ctrlKey || e.altKey || menuOpen) return;
  if (e.target.closest && e.target.closest('input,textarea,select,[contenteditable]')) return;
  if (e.code === 'Space') {
    if (e.target.closest && e.target.closest('button')) return;
    e.preventDefault(); $('miniPlay').click();
  } else if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
    e.preventDefault();
    const fwd = e.key === 'ArrowRight';
    if (e.shiftKey) { nowCmd(fwd ? 'next' : 'previous'); return; }
    const ms = Math.max(0, Math.min(NP.dur || Infinity, npPos() + (fwd ? 10000 : -10000)));
    npBase = ms; npAt = performance.now(); tickMini();
    nowCmd('seek', {ms: Math.round(ms)});
  }
});

// ── the phone's queue (v3 step 4) ──
// The state carries a summary with the queue's rev; the rows are fetched
// when it moves and the drawer is open. Edits by index carry the rev they
// saw: the phone refuses them if its queue moved on, and we redraw.
let QD = null, qdOpen = false, qdRev = null, qdDrag = null;
function queueWhy() {
  if (!S || !linked(S)) return live ? 'Open Mai An on ' + live.name + ' to use its queue.' : 'The phone is not connected.';
  if (!S.queue) return 'Update Mai An on the phone to use its queue from here.';
  return null;
}
function queueItems(paths, what) {
  const why = queueWhy(), none = !paths.length;
  return [
    {label: 'Play next', icon: 'playnext', disabled: !!why || none, run: () => enqueue('queue_next', paths, what)},
    {label: 'Add to queue', icon: 'queue', disabled: !!why || none, run: () => enqueue('queue_last', paths, what)},
    why ? {note: why} : null,
  ];
}
function playFromItem(paths, i, what) {
  return {label: 'Play from here', icon: 'play', disabled: !canDo('play_paths'),
    run: () => paths ? playPaths(paths, i, what) : libPlayFrom(i)};
}
// The phone's queue becomes these tracks, playing from [start]: 500 at
// most, around it.
async function playPaths(paths, start, what) {
  if (!canDo('play_paths')) { toast(queueWhy() || 'Update Mai An on the phone to play from this Mac'); return; }
  if (!paths.length) return;
  const from = paths.length > 500 ? Math.max(0, Math.min(start - 100, paths.length - 500)) : 0;
  const cut = paths.slice(from, from + 500);
  const r = await post('/api/now/cmd', {op: 'play_paths', paths: cut, start: start - from});
  if (r._ok) toast('Playing ' + (what || (cut.length === 1 ? 'it' : nTracks(cut.length))) + ' on ' + ((S.queue && S.queue.device) || (live && live.name) || 'the phone'));
}
async function enqueue(op, paths, what) {
  const cut = paths.slice(0, 500);
  const r = await post('/api/now/cmd', {op, paths: cut});
  if (!r._ok) return;
  const n = what || (cut.length === 1 ? 'It' : cut.length + ' tracks');
  toast((op === 'queue_next' ? n + ' plays next' : n + ' is in the queue').replace(/^the/, 'The') + ' on ' + (S.queue ? S.queue.device : 'the phone') + (paths.length > cut.length ? ' (the first 500)' : ''));
}
function renderQueue(s) {
  const q = s.queue && s.live && s.live.up ? s.queue : null;
  $('miniQueue').hidden = !q;
  if (!q) { if (qdOpen) closeQueue(); QD = null; qdRev = null; return; }
  const after = Math.max(0, q.total - 1);
  $('miniQueue').title = after ? 'Up next: ' + after.toLocaleString() + ' track' + (after === 1 ? '' : 's') : 'Up next';
  if (qdOpen && q.rev !== qdRev && qdDrag == null) fetchQueue();
}
async function fetchQueue() {
  qdRev = S && S.queue ? S.queue.rev : null;
  const d = await get('/api/now/queue').catch(() => null);
  if (!d || !d.rows || !qdOpen) return;
  QD = d; qdRev = d.rev;
  if (qdDrag == null) drawQueue();
}
function openQueue() {
  if (!S || !S.queue) return;
  qdOpen = true; $('qd').classList.add('open'); $('qdScrim').classList.add('open'); $('miniQueue').setAttribute('aria-pressed', 'true');
  drawNP();
  if (!QD) fill('qdList', el('div', {class: 'empty'}, 'Loading the queue…'));
  fetchQueue();
  setTimeout(() => $('qdClose').focus(), 0);
}
function closeQueue() {
  qdOpen = false; qdDrag = null; $('qd').classList.remove('open'); $('qdScrim').classList.remove('open'); $('miniQueue').setAttribute('aria-pressed', 'false');
  $('qdFind').value = ''; fill('qdFound'); $('qdFound').classList.remove('show');
}
async function queueCmd(op, extra) {
  const r = await post('/api/now/cmd', {op, rev: QD ? QD.rev : null, ...(extra || {})});
  // Refused: the phone's queue moved on; show what it has now.
  if (!r._ok) { qdRev = null; fetchQueue(); }
  return r;
}
function drawQueue() {
  const d = QD; if (!d) return;
  const rows = d.rows, cur = rows[0], rest = rows.slice(1);
  const after = Math.max(0, d.total - 1), canMove = !d.shuffle;
  $('qdSub').textContent = 'On ' + d.device + ' · ' + (after ? nTracks(after) + ' up next' : 'nothing after this');
  fill('qdMore', more(b => [
    {label: 'Save up next as a playlist…', icon: 'addpl', disabled: !rows.length, run: () => newPlaylistPop(b, rows.map(x => x.path))},
    {label: 'Clear up next', icon: 'trash', danger: true, disabled: !rest.length, run: clearUpcoming},
  ], 'Queue actions'));
  const kids = [];
  if (d.shuffle) kids.push(notice('acc', 'shuffle', el('span', {}, el('b', {}, 'Shuffle is on. '), 'This is the order they play in. Turn shuffle off on the phone to reorder.')));
  // The playing row is the panel's header now.
  if (!rest.length) kids.push(empty('list', 'Nothing queued after this', 'Find a track above, or use Play next in the Library.'));
  else {
    const list = el('div', {class: 'qd-rows'});
    // As on the phone: what you queued, then the rest, then auto-play.
    // Under shuffle the order is mixed, so one list.
    const kind = r => d.shuffle ? 'Next' : r.ap ? 'Auto-play' : r.q ? 'Queued by you' : 'Next';
    rest.forEach((r, k) => {
      if (k === 0 || kind(r) !== kind(rest[k - 1])) list.append(el('div', {class: 'qd-label'}, kind(r)));
      list.append(qRow(r, k + 1, canMove, list));
    });
    kids.push(list);
    if (d.total > rows.length) kids.push(el('div', {class: 'tiny mute', style: 'padding:10px 12px'}, '+ ' + (d.total - rows.length).toLocaleString() + ' more on the phone'));
  }
  fill('qdList', kids);
}
function qRow(r, pos, canMove, list) {
  const now = pos === 0, title = r.title || (r.path || '').split('/').pop();
  const row = el('div', {class: 'qrow' + (now ? ' now' : ''), draggable: canMove && !now ? 'true' : null, ondblclick: now ? null : () => queueCmd('play_at', {index: r.i, path: r.path})},
    el('span', {class: 'qi'}, now ? icon('wave') : canMove ? el('span', {class: 'handle', title: 'Drag to reorder'}, String(pos)) : String(pos)),
    el('div', {class: 't'}, el('b', {class: 'ell'}, title), el('small', {class: 'ell'}, r.artist || 'Unknown artist')),
    el('span', {class: 'qd-dur'}, r.dur ? clock(r.dur) : ''),
    now ? el('span', {class: 'qd-gap'}) : more(() => [
      {label: 'Play now', icon: 'play', run: () => queueCmd('play_at', {index: r.i, path: r.path})},
      {label: 'Add to playlist…', icon: 'addpl', run: () => addToPlaylist(row.querySelector('button.more'), [r.path], '“' + title + '”')},
      '-',
      {label: 'Remove from the queue', icon: 'x', danger: true, run: () => {
        // Gone at once; rows after it move up one, as on the phone.
        QD.rows = QD.rows.filter(x => x !== r); QD.total--;
        for (const x of QD.rows) if (x.i > r.i) x.i--;
        drawQueue(); queueCmd('remove', {index: r.i, path: r.path});
      }},
    ], 'Actions for ' + title));
  if (!canMove || now) return row;
  row.addEventListener('dragstart', e => { qdDrag = pos; row.classList.add('drag'); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/x-maian-queue', String(pos)); });
  row.addEventListener('dragend', () => { qdDrag = null; row.classList.remove('drag'); for (const x of list.children) x.classList.remove('over-up', 'over-down'); if (qdRev !== (S && S.queue && S.queue.rev)) fetchQueue(); });
  row.addEventListener('dragover', e => {
    if (qdDrag == null) return; e.preventDefault(); e.stopPropagation();
    for (const x of list.children) x.classList.remove('over-up', 'over-down');
    if (qdDrag !== pos) row.classList.add(qdDrag > pos ? 'over-up' : 'over-down');
  });
  row.addEventListener('drop', e => {
    if (qdDrag == null) return; e.preventDefault(); e.stopPropagation();
    const fromPos = qdDrag; qdDrag = null;
    if (fromPos === pos) return drawQueue();
    const from = QD.rows[fromPos].i, to = r.i, path = QD.rows[fromPos].path;
    // Show it moved now; the phone's next frame confirms (or undoes) it.
    const [m] = QD.rows.splice(fromPos, 1); QD.rows.splice(pos, 0, m);
    QD.rows.forEach((x, k) => { if (k) x.i = QD.rows[0].i + k; });
    drawQueue();
    queueCmd('move', {from, to, path});
  });
  return row;
}
$('miniQueue').addEventListener('click', () => qdOpen ? closeQueue() : openQueue());
$('qdClose').addEventListener('click', closeQueue);
function clearUpcoming() {
  if (!QD) return;
  const n = QD.total - 1;
  if (n > 10 && !confirm('Clear the ' + n.toLocaleString() + ' tracks after this one on ' + QD.device + '?')) return;
  QD.rows = QD.rows.slice(0, 1); QD.total = 1; drawQueue();
  queueCmd('clear_upcoming');
}
$('qdScrim').addEventListener('click', closeQueue);
// The panel's header: the playing track, big, with what you do to it.
let npSig = '';
function drawNP() {
  const n = NP;
  if (!n) { npSig = ''; fill('np'); return; }
  const sig = [n.path, n.art, n.shuffle, n.repeat, canDo('shuffle'), canDo('repeat'), S.library.known].join('|');
  if (sig === npSig) return;
  npSig = sig;
  const tog = (on, ic, label, title, run, extra) => { const b = el('button', {class: 'ib tog', 'aria-pressed': String(!!on), title, 'aria-label': label, onclick: run}, icon(ic), extra || null); return b; };
  const acts = [];
  if (canDo('shuffle')) acts.push(tog(n.shuffle, 'shuffle', 'Shuffle', n.shuffle ? 'Shuffle is on: the whole library, shuffled' : 'Shuffle the whole library, as the phone\'s Shuffle does', () => setShuffle(!n.shuffle)));
  if (canDo('repeat')) { const b = tog(n.repeat !== 'none', 'repeat', 'Repeat', REPEAT_SAYS[n.repeat], () => setRepeat(REPEAT_NEXT[n.repeat] || 'none'), el('i', {class: 'one'}, '1')); b.dataset.mode = n.repeat; acts.push(b); }
  const add = popper(el('button', {class: 'ib', title: 'Add to a playlist', 'aria-label': 'Add to a playlist', 'aria-haspopup': 'listbox'}, icon('addpl')), b => addToPlaylist(b, [n.path], '“' + (n.title || 'It') + '”'));
  acts.push(add);
  const lnk = (text, k) => text ? el('span', {class: 'lnk', title: 'Show in the Library', onclick: () => { closeQueue(); setFilter(k, text); }}, text) : null;
  fill('np', el('div', {class: 'np-art'}, n.art ? el('img', {src: '/api/now/art?key=' + encodeURIComponent(n.art), alt: ''}) : icon('note')),
    el('div', {class: 'np-t'}, el('b', {}, n.title || 'Unknown'), el('div', {class: 'small mute'}, lnk(n.artist, 'artist'), n.artist && n.album ? ' · ' : null, lnk(n.album, 'album')),
      el('div', {class: 'np-acts'}, acts)));
}
// Find a track and queue it, without leaving the panel.
let qdFindT;
$('qdFind').addEventListener('input', e => {
  clearTimeout(qdFindT);
  const q = e.target.value.trim();
  if (!q) { fill('qdFound'); $('qdFound').classList.remove('show'); return; }
  qdFindT = setTimeout(async () => {
    const r = await get('/api/library/search?q=' + encodeURIComponent(q)).catch(() => null);
    if (!r || $('qdFind').value.trim() !== q) return;
    const why = queueWhy();
    fill('qdFound', r.tracks.length ? r.tracks.slice(0, 30).map(t => el('div', {class: 'qf'},
      el('div', {class: 't'}, el('b', {class: 'ell'}, t.t || t.p.split('/').pop()), el('small', {class: 'ell'}, [t.a, t.al].filter(Boolean).join(' · '))),
      el('button', {class: 'ghost icon', title: 'Play next', 'aria-label': 'Play next', disabled: !!why, onclick: () => enqueue('queue_next', [t.p], '“' + (t.t || 'It') + '”')}, icon('playnext')),
      el('button', {class: 'ghost icon', title: 'Add to queue', 'aria-label': 'Add to queue', disabled: !!why, onclick: () => enqueue('queue_last', [t.p], '“' + (t.t || 'It') + '”')}, icon('queue'))))
      : [el('div', {class: 'small mute', style: 'padding:10px 12px'}, 'No tracks match.')]);
    $('qdFound').classList.add('show');
  }, 160);
});
$('qdFind').addEventListener('keydown', e => { if (e.key === 'Escape' && e.target.value) { e.preventDefault(); e.stopPropagation(); e.target.value = ''; fill('qdFound'); $('qdFound').classList.remove('show'); } });
document.addEventListener('keydown', e => {
  if (e.key === 'Escape' && qdOpen && !menuOpen) { e.preventDefault(); closeQueue(); $('miniQueue').focus(); }
});

// ── live state ──
function stopped() {
  document.body.classList.add('stopped');
  $('whoDot').className = 'dot off'; $('whoName').textContent = 'Companion stopped'; $('whoSub').textContent = 'Open Mai An Companion again';
}
fetch('/api/state').then(r => r.json()).then(render).catch(stopped);
function connect() {
  const es = new EventSource('/api/events');
  es.onmessage = e => render(JSON.parse(e.data));
  es.onerror = () => { es.close(); stopped(); setTimeout(connect, 2000); };
}
connect();
setInterval(() => S && renderLog(S), 30000);
''';
