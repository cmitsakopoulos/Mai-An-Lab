/// Core DOM, icon, formatting, menu, and status helpers (`/js/core.js`).
const uiCoreJs = r'''
import {app} from '/js/state.js';

export const $ = id => document.getElementById(id);
export const H = {'x-maian': '1'};
/// Opened from another device (5.0 B2), signed in: what only works at the
/// computer itself (Quit, Show in Finder) is left out.
export const remote = !!document.querySelector('meta[name="maian-remote"]');

/// Signed out from elsewhere, or the session ran out: back to the sign-in.
function signedOut(r) { if (remote && r.status === 401) location.replace('/'); }
/// A new-release cover through this Companion, which has the phone fetch it:
/// the page never loads images from Deezer's CDN or Cover Art Archive itself.
export const extCover = url => '/api/ext/cover?u=' + encodeURIComponent(url);

/// The page's messages, as this computer's notifications
/// (PLAN_NOTIFICATIONS.md, M2): the page shows none itself. [kind] is
/// 'confirm' for what a click did (goes away by itself), 'problem' (kept, one per
/// title) or 'done'. The title is the page's name unless given; a click on
/// the notification comes back to where it was posted. A server, or the
/// page opened from another device, drops them.
export function notify(body, {kind = 'confirm', title = '', route = ''} = {}) {
  if (!body) return;
  const p = document.body.dataset.page || 'home';
  const nav = document.querySelector('nav.menu a[data-page="' + p + '"] .l');
  fetch('/api/notify', {
    method: 'POST',
    headers: {...H, 'content-type': 'application/json'},
    body: JSON.stringify({title: title || (nav ? nav.textContent : 'Mai An'), body: String(body), kind, route: route || location.hash}),
  }).catch(() => {});
}

/// [quiet]: the caller shows the error itself.
export async function post(p, body, {quiet = false, keepalive = false} = {}) {
  const r = await fetch(p, {method: 'POST', keepalive, headers: {...H, 'content-type': 'application/json'}, body: JSON.stringify(body || {})});
  signedOut(r);
  const j = await r.json().catch(() => ({}));
  if (!r.ok && j.error && !quiet) notify(j.error, {kind: 'problem'});
  return {...j, _ok: r.ok};
}

export async function get(p) {
  const r = await fetch(p);
  signedOut(r);
  return r.json();
}

/// Listens for [type] on [e] through a slot that /js/morph.js can hand over
/// to an element kept in its place, so a patched node runs the new handler.
export function on(e, type, fn) {
  const h = e.__on || (e.__on = {});
  if (!(type in h)) e.addEventListener(type, function (ev) { const f = e.__on[type]; if (f) return f.call(this, ev); });
  h[type] = fn;
}

export function el(tag, props, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') e.className = v;
    else if (k === 'style') e.style.cssText = v;
    else if (k.startsWith('on')) on(e, k.slice(2), v);
    else e.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat()) if (c != null && c !== false) e.append(c);
  return e;
}

const NS = 'http://www.w3.org/2000/svg';
export function sv(tag, attrs) {
  const e = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs || {})) e.setAttribute(k, v);
  return e;
}

export const ICON = {
  cloud: 'M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z',
  left: 'M15 5l-7 7 7 7',
  // The quality button and where it plays (5.0 D2.7).
  hq: 'M3 6h18v12H3z|M7 9v6|M10 9v6|M7 12h3|M16 9a2 2.5 0 1 0 .01 0|M16.5 13.5 18 15.5',
  speaker: 'M6 3h12v18H6z|M12 11a3 3 0 1 0 .01 0|M12 7h.01',
  lyrics: 'M4 4h16v12H9l-5 4z|M8 8h8|M8 12h5',
  note: 'M9 18V5l12-2v13|M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0|M21 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0',
  box: 'M21 8 12 3 3 8v8l9 5 9-5z|M3 8l9 5 9-5|M12 13v8',
  x: 'M6 6l12 12|M18 6 6 18',
  mac: 'M4 5h16v10H4z|M2 19h20',
  // What a device can be shown as (5.3).
  desktop: 'M3 4h18v12H3z|M12 16v4|M8 20h8',
  tablet: 'M6 3h12a1 1 0 0 1 1 1v16a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z|M11 18h2',
  tv: 'M3 8h18v12H3z|m8 3 4 5 4-5',
  headphones: 'M4 15v-3a8 8 0 0 1 16 0v3|M4 14h3v6H5a1 1 0 0 1-1-1z|M20 14h-3v6h2a1 1 0 0 0 1-1z',
  car: 'm5 11 2-5h10l2 5|M3 11h18v6H3z|M7 14h.01|M17 14h.01|M6 17v2|M18 17v2',
  home: 'm3 11 9-7 9 7|M5 10v10h14V10|M10 20v-5h4v5',
  work: 'M3 8h18v12H3z|M9 8V5h6v3|M3 13h18',
  star: 'm12 3 2.7 5.6 6.1.8-4.5 4.2 1.1 6.1-5.4-2.9-5.4 2.9 1.1-6.1L3.2 9.4l6.1-.8z',
  heart: 'M12 20S4 15 4 9.3A4.3 4.3 0 0 1 12 7a4.3 4.3 0 0 1 8 2.3C20 15 12 20 12 20z',
  moon: 'M20 14.5A8.5 8.5 0 1 1 9.5 4 7 7 0 0 0 20 14.5z',
  phone: 'M8 2.5h8a2 2 0 0 1 2 2v15a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2v-15a2 2 0 0 1 2-2z|M11 18.5h2',
  battery: 'M3 8h15a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1z|M22 11v2',
  bolt: 'M13 2 4 14h7l-1 8 9-12h-7z',
  disk: 'M4 6a8 3 0 1 0 16 0 8 3 0 1 0-16 0|M4 6v12c0 1.7 3.6 3 8 3s8-1.3 8-3V6|M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3',
  chip: 'M6 6h12v12H6z|M9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4',
  up: 'M12 19V5|m5 12 7-7 7 7',
  down: 'M12 5v14|m19 12-7 7-7-7',
  check: 'M20 6 9 17l-5-5',
  pin: 'M12 17v5|M9 3h6l-1 6 3 3v2H7v-2l3-3z',
  alert: 'M12 9v4|M12 17h.01|M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z',
  info: 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z|M12 11v5|M12 8h.01',
  list: 'M3 6h12|M3 12h12|M3 18h8|M19 15V6l3 1.5|M19 17a2 2 0 1 1-4 0 2 2 0 0 1 4 0',
  clock: 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z|M12 7v5l3 2',
  auto: 'M20.5 12a8.5 8.5 0 0 1-15.3 5.2|M3.5 12A8.5 8.5 0 0 1 18.8 6.8|M19.5 3v4h-4|M4.5 21v-4h4|M12 7.8l1.2 3 3 1.2-3 1.2-1.2 3-1.2-3-3-1.2 3-1.2z',
  eq: 'M4 10v4|M8 6v12|M12 3v18|M16 7v10|M20 10v4',
  wave: 'M3 12h3l3-7 4 14 3-7h5',
  plus: 'M12 5v14|M5 12h14',
  people: 'M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2|M9 3a4 4 0 1 0 0 8 4 4 0 0 0 0-8|M22 21v-2a4 4 0 0 0-3-3.87|M16 3.13a4 4 0 0 1 0 7.75',
  chat: 'M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z',
  party: 'M5.8 11.3 2 22l10.7-3.79|M4 3h.01|M22 8h.01|M15 2h.01|M22 20h.01|M22 2l-2.24.75a2.9 2.9 0 0 0-1.96 3.12c.1.86-.57 1.63-1.45 1.63h-.38c-.86 0-1.6.6-1.76 1.44L14 10|M11 13c1.93 1.93 2.83 4.17 2 5-.83.83-3.07-.07-5-2-1.93-1.93-2.83-4.17-2-5 .83-.83 3.07.07 5 2Z',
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
  bot: 'M6 8h12a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2z|M12 8V4|M12 3h.01|M9 13v1|M15 13v1|M9.5 17h5|M2 13v2|M22 13v2',
  spark: 'M12 3l1.8 4.7 4.7 1.8-4.7 1.8L12 16l-1.8-4.7L5.5 9.5l4.7-1.8z|M19 15l.7 1.8 1.8.7-1.8.7L19 20l-.7-1.8-1.8-.7 1.8-.7z',
  bell: 'M6 16v-5a6 6 0 0 1 12 0v5l2 2H4z|M10 20a2 2 0 0 0 4 0',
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
  chev: 'm6 9 6 6 6-6',
  external: 'M14 4h6v6|M20 4l-9 9|M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5',
  user: 'M12 4a4 4 0 1 0 0 8 4 4 0 0 0 0-8z|M4 21a8 8 0 0 1 16 0',
  disc: 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z|M12 10a2 2 0 1 0 0 4 2 2 0 0 0 0-4z',
  lock: 'M5 11h14v10H5z|M8 11V7a4 4 0 0 1 8 0v4',
  sliders: 'M4 21v-7|M4 10V3|M12 21v-9|M12 8V3|M20 21v-5|M20 12V3|M1 14h6|M9 8h6|M17 16h6',
  power: 'M12 2v10|M18.36 6.64a9 9 0 1 1-12.73 0',
  wifi: 'M5 12.55a11 11 0 0 1 14.08 0|M8.53 16.11a6 6 0 0 1 6.95 0|M12 20h.01',
  lan: 'M9 3h6v5H9z|M3 16h6v5H3z|M15 16h6v5h-6z|M12 8v4|M6 16v-4h12v4',
  usb: 'M12 22v-6|M9 12V7h6v5a3 3 0 0 1-6 0z|M10.5 7V4.5|M13.5 7V4.5',
  globe: 'M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20z|M2 12h20|M12 2a14 14 0 0 1 0 20|M12 2a14 14 0 0 0 0 20',
  server: 'M3 5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z|M3 15a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z|M7 7h.01|M7 17h.01',
};

/// A fuel nozzle pumping into a database: the library's catalogue moving
/// between a phone and this computer. Static markup, no data in it.
export const FUEL_SVG = '<svg viewBox="0 0 56 42" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">'
  + '<defs><clipPath id="fpClip"><path d="M5 16v21a12 3.5 0 0 0 24 0V16a12 3.5 0 0 0-24 0z"/></clipPath></defs>'
  + '<g clip-path="url(#fpClip)"><g class="fp-level"><g transform="translate(0 16)"><path class="fp-wave fp-liquid" stroke="none" d="M-19 0q4.5-2 9 0t9 0t9 0t9 0t9 0t9 0t9 0t9 0V30H-19z"/></g></g></g>'
  + '<path d="M5 16v21a12 3.5 0 0 0 24 0V16"/><ellipse cx="17" cy="16" rx="12" ry="3.5"/>'
  + '<path d="M5 23a12 3.5 0 0 0 24 0M5 30a12 3.5 0 0 0 24 0" opacity=".55"/>'
  + '<circle class="fp-drop" cx="21" cy="9" r="1.2" stroke="none"/><circle class="fp-drop d2" cx="21" cy="9" r="1" stroke="none"/><circle class="fp-drop d3" cx="21" cy="9" r="1.2" stroke="none"/>'
  + '<g class="fp-nozzle"><path d="M32 3.6 24 4.6q-3 .4-3 3" stroke-width="2.6"/><path d="M32.5 1.5v4.5"/><path d="M34 1h13a3 3 0 0 1 3 3v3H34z"/><path d="M38 7q1 4 6 4"/></g>'
  + '<path d="M50 5q6 6 3 16t-1 20"/><path class="fp-hose-flow" d="M50 5q6 6 3 16t-1 20" stroke-width="1" opacity=".7"/>'
  + '</svg>';

export function fuelIcon(cls) {
  const d = el('span', {class: cls, title: 'Library changes moving'});
  d.innerHTML = FUEL_SVG;
  return d;
}

/// What is filling up between the phone called [name] and this computer
/// now, in words, or null when nothing is moving.
export function fillingWords(s, name) {
  const f = s.filling && name && s.filling[name];
  if (!f) return null;
  const n = v => compact(v) + ' change' + (v === 1 ? '' : 's');
  const down = f.to_phone || 0, up = f.to_mac || 0;
  if (down && up) return 'Swapping ' + n(down + up) + ' with this computer';
  if (down) return 'Filling up from this computer · ' + n(down);
  if (up) return 'Filling up this computer · ' + n(up);
  return null;
}

export function icon(name) {
  const s = sv('svg', {viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', 'stroke-width': '2', 'stroke-linecap': 'round', 'stroke-linejoin': 'round'});
  for (const d of (ICON[name] || ICON.dot).split('|')) s.append(sv('path', {d}));
  return s;
}

// ── formatting ──
export const size = n => n == null ? '—' : n >= 1e12 ? (n / 1e12).toFixed(2) + ' TB' : n >= 1e9 ? (n / 1e9).toFixed(n >= 1e10 ? 0 : 1) + ' GB' : n >= 1e6 ? (n / 1e6).toFixed(1) + ' MB' : Math.max(1, Math.round(n / 1e3)) + ' kB';
export const compact = n => n == null ? '—' : n >= 1e6 ? (n / 1e6).toFixed(1).replace(/\.0$/, '') + 'M' : n >= 1e4 ? (n / 1e3).toFixed(1).replace(/\.0$/, '') + 'K' : n.toLocaleString();
export function ago(s) {
  if (s == null) return '';
  if (s < 10) return 'just now';
  if (s < 90) return s + ' s ago';
  if (s < 5400) return Math.round(s / 60) + ' min ago';
  if (s < 129600) return Math.round(s / 3600) + ' h ago';
  return Math.round(s / 86400) + ' d ago';
}
export const since = t => Math.max(0, Math.round((Date.now() - t) / 1000));
export const agoMs = t => ago(since(t));
export function dur(sec) {
  sec = Math.round(sec || 0);
  if (sec < 60) return sec + ' s';
  const h = Math.floor(sec / 3600), m = Math.round((sec % 3600) / 60);
  return h ? h + ' h' + (m ? ' ' + m + ' min' : '') : m + ' min';
}
export const clock = ms => { const t = Math.max(0, Math.round(ms / 1000)); return Math.floor(t / 60) + ':' + String(t % 60).padStart(2, '0'); };
export const mmss = s => Math.floor(s / 60) + ':' + String(Math.round(s) % 60).padStart(2, '0');
export const when = t => new Date(t).toLocaleString([], {month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit'});
export const day = t => new Date(t).toLocaleDateString([], {month: 'short', day: 'numeric'});
export const hhmm = t => Date.now() - t < 20 * 3600e3 ? new Date(t).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'}) : when(t);
export const qLabel = q => ({original: 'Original', aac_256k: 'AAC 256', aac_vbr_max: 'AAC best', aac_320k: 'AAC 320', aac_192k: 'AAC 192'}[q] || q);
export const ver = v => v ? v.replace('+', ' (') + ')' : '';
export const nTracks = n => n.toLocaleString() + ' track' + (n === 1 ? '' : 's');
export const pctOf = (a, b) => b ? Math.max(0, Math.min(100, a / b * 100)) : 0;
export const saveLater = (fn, ms) => { let t; return v => { clearTimeout(t); t = setTimeout(() => fn(v), ms); }; };

export function sw(id, v) { const e = $(id); if (document.activeElement !== e) e.checked = !!v; }
export function fill(id, ...kids) { (typeof id === 'string' ? $(id) : id).replaceChildren(...kids.flat().filter(k => k != null && k !== false)); }
export function meter(parts, cls) {
  const m = el('div', {class: 'meter' + (cls ? ' ' + cls : '')});
  for (const [w, c] of parts) { const i = el('i', {class: c || ''}); i.style.width = w + '%'; m.append(i); }
  return m;
}
/// [text] with each of [terms] (lower-case words) wrapped in <mark>, as
/// nodes: safe for anything from the phone.
export function hl(text, terms) {
  text = String(text ?? '');
  terms = (Array.isArray(terms) ? terms : String(terms || '').toLowerCase().split(/\s+/)).filter(Boolean);
  if (!terms.length) return [text];
  const low = text.toLowerCase(), hit = new Array(text.length).fill(false);
  for (const t of terms) for (let i = low.indexOf(t); i >= 0; i = low.indexOf(t, i + 1)) hit.fill(true, i, i + t.length);
  const out = [];
  for (let i = 0; i < text.length;) {
    let j = i;
    while (j < text.length && hit[j] === hit[i]) j++;
    out.push(hit[i] ? el('mark', {}, text.slice(i, j)) : text.slice(i, j));
    i = j;
  }
  return out;
}
export function badge(text, cls) { return el('span', {class: 'badge' + (cls ? ' ' + cls : '')}, text); }
/// A section header (DESIGN.md): title, one-line description, right-side actions.
export function secHead(title, desc, ...actions) {
  return el('div', {class: 'sec-head'}, el('div', {}, el('h2', {}, title), desc ? el('p', {}, desc) : null),
    actions.length ? el('div', {class: 'right'}, ...actions) : null);
}
/// The one empty / loading / offline / error state (DESIGN.md).
/// kind: 'empty' | 'loading' | 'offline' | 'error'; action: a button or null.
export function stateBox(kind, title, text, action) {
  const ic = {loading: 'refresh', offline: 'phone', error: 'alert'}[kind] || 'search';
  return el('div', {class: 'state ' + kind, role: kind === 'error' ? 'alert' : 'status'}, icon(ic), el('b', {}, title), text ? el('div', {}, text) : null,
    action ? el('div', {class: 'btns'}, action) : null);
}
export function empty(ic, title, text) { return el('div', {class: 'empty'}, ic ? icon(ic) : null, el('b', {}, title), text); }
/// A form mistake, under the field it's about (DESIGN.md): [inputs] are
/// marked, [text] goes after [after] (the first input by default), and
/// both clear when any of them is edited.
export function fieldError(inputs, text, after) {
  inputs = [].concat(inputs);
  const at = after || inputs[0];
  const old = at.nextElementSibling;
  if (old && old.classList.contains('field-err')) old.remove();
  const msg = el('div', {class: 'field-err', role: 'alert'}, text);
  at.after(msg);
  for (const i of inputs) {
    i.classList.add('invalid');
    i.setAttribute('aria-invalid', 'true');
    i.addEventListener('input', () => {
      msg.remove();
      for (const j of inputs) { j.classList.remove('invalid'); j.removeAttribute('aria-invalid'); }
    }, {once: true});
  }
  inputs[0].focus();
}

export function notice(cls, ic, body, ...actions) { return el('div', {class: 'notice ' + cls}, icon(ic), el('div', {class: 'grow'}, body), actions.length ? el('div', {class: 'btns'}, ...actions) : null); }
export function item(thumbCls, ic, title, sub, ...end) {
  return el('div', {class: 'item'}, el('div', {class: 'thumb ' + (thumbCls || '')}, icon(ic)),
    el('div', {class: 't'}, el('b', {}, title), sub ? el('small', {}, sub) : null),
    end.length ? el('div', {class: 'end'}, ...end) : null);
}
export function btn(text, onclick, cls, ic) { return el('button', {class: cls || '', onclick}, ic ? icon(ic) : null, text); }
export function go(page) { location.hash = '#' + page; }
export function swatch(c) { const e = el('span', {class: 'sw'}); e.style.background = c || '#FF9F0A'; return e; }
export const SWATCHES = ['#FF9F0A', '#FF453A', '#FF375F', '#BF5AF2', '#5E5CE6', '#0A84FF', '#40C8E0', '#30D158', '#FFD60A', '#AC8E68'];

export async function copyText(t, msg) {
  try { await navigator.clipboard.writeText(t); }
  catch (_) { const a = el('textarea', {}); a.value = t; document.body.append(a); a.select(); document.execCommand('copy'); a.remove(); }
  notify(msg || 'Copied');
}

// The way to a new computer in the phone app, by the names it has there
// (sync_hub.dart). Every page that says how to pair takes it from here.
const ADD_COMPUTER = 'Hub → Devices & Sync → Add a computer';
export const PAIR_BY_PIN = ADD_COMPUTER + ' → Find it nearby';
const PAIR_BY_QR = ADD_COMPUTER + ' → Scan its QR code';

export function qrPair(s) {
  const r = s.remote;
  if (!r || !r.available) return null;
  const p = r.pairing;
  if (!p) return el('div', {class: 'btns', style: 'margin-top:10px'}, btn('Pair with QR code', () => post('/api/remote/pair'), 'ghost', 'phone'));
  const box = el('div', {class: 'qrbox'}); box.innerHTML = p.svg;
  const min = Math.max(1, Math.ceil((p.expires_at - Date.now()) / 60000));
  return el('div', {class: 'qrpair'}, box, el('div', {class: 'grow'},
    el('div', {class: 't'}, 'Scan with the phone'),
    el('div', {class: 'small mute'}, 'On the phone: ' + PAIR_BY_QR + '. It works from anywhere, no Wi-Fi needed. The code pairs one phone and expires in ' + min + ' min.'),
    el('div', {class: 'btns', style: 'margin-top:10px'}, btn('Cancel', () => post('/api/remote/pair/cancel'), 'ghost'))));
}

// ── ⋯ menus & searchable pickers ──
let menuOpen = null;
let subMenu = null;
let subTimer = 0;
export function getMenuOpen() { return menuOpen; }

function closeSub(refocusParent = false) {
  clearTimeout(subTimer);
  subTimer = 0;
  const s = subMenu;
  if (!s) return;
  subMenu = null;
  s.pop.remove();
  if (s.parent && s.parent.isConnected) {
    s.parent.setAttribute('aria-expanded', 'false');
    if (refocusParent) s.parent.focus();
  }
}

export function closeMenu(refocus) {
  closeSub(false);
  const m = menuOpen; if (!m) return;
  menuOpen = null; m.pop.remove(); m.anchor.setAttribute('aria-expanded', 'false');
  if (refocus && m.anchor.isConnected) m.anchor.focus();
}

/// [at] ({x, y}, a right-click) opens the pop at the pointer instead of
/// under [anchor]; [anchor] still owns it for focus and outside clicks.
export function showPop(pop, anchor, form, at) {
  document.body.append(pop);
  const w = pop.offsetWidth, h = pop.offsetHeight, m = 8;
  const r = at ? {left: at.x, right: at.x + w, top: at.y, bottom: at.y, width: w} : anchor.getBoundingClientRect();
  const left = Math.max(m, Math.min(r.right - w, innerWidth - w - m));
  const below = r.bottom + 4 + h <= innerHeight - m;
  // At the pointer the menu stays put and slides up to fit, as on macOS.
  const top = at ? Math.max(m, Math.min(at.y, innerHeight - h - m)) : below ? r.bottom + 4 : Math.max(m, r.top - h - 4);
  pop.style.left = left + 'px'; pop.style.top = top + 'px';
  pop.style.transformOrigin = (below ? 'top ' : 'bottom ') + (left + w / 2 < r.left + r.width / 2 ? 'left' : 'right');
  anchor.setAttribute('aria-expanded', 'true');
  menuOpen = {pop, anchor, form: !!form};
}

function cleanMenuItems(raw) {
  const out = [];
  for (const it of raw || []) {
    if (!it) continue;
    if (it === '-') {
      if (out.length && out[out.length - 1] !== '-') out.push('-');
      continue;
    }
    if (it.children) {
      const kids = cleanMenuItems(it.children);
      if (!kids.some(k => k !== '-' && !k.note)) continue;
      out.push({...it, children: kids});
      continue;
    }
    out.push(it);
  }
  if (out[out.length - 1] === '-') out.pop();
  return out;
}

function openSubMenu(parentBtn, items, focusFirst = false) {
  if (subMenu && subMenu.parent === parentBtn) {
    if (focusFirst) {
      const f = subMenu.pop.querySelector('.mi:not(:disabled)');
      if (f) f.focus();
    }
    return;
  }
  closeSub(false);
  const pop = el('div', {class: 'menu-pop sub', role: 'menu'});
  pop.addEventListener('pointerenter', () => clearTimeout(subTimer));
  populateMenu(pop, items, true);
  document.body.append(pop);
  const pr = parentBtn.getBoundingClientRect();
  const w = pop.offsetWidth, h = pop.offsetHeight, m = 8;
  const fitRight = pr.right + 2 + w <= innerWidth - m;
  const left = fitRight ? pr.right + 2 : Math.max(m, pr.left - w - 2);
  const top = Math.max(m, Math.min(pr.top - 5, innerHeight - h - m));
  pop.style.left = left + 'px';
  pop.style.top = top + 'px';
  pop.style.transformOrigin = 'top ' + (fitRight ? 'left' : 'right');
  parentBtn.setAttribute('aria-expanded', 'true');
  subMenu = {pop, parent: parentBtn};
  if (focusFirst) {
    const f = pop.querySelector('.mi:not(:disabled)');
    if (f) f.focus();
  }
}

/// Choices side by side: an icon over a name and a few words, or beside them
/// when [compact]. The one in use is framed and ticked; one that can't be
/// picked says why in place of its words.
function tileRow({tiles, compact, title}) {
  return el('div', {class: 'tiles' + (compact ? ' compact' : ''), role: 'group', 'aria-label': title || null}, ...tiles.map(t => el('button', {
    class: 'mi mtile' + (t.on ? ' on' : ''),
    role: 'menuitemradio',
    type: 'button',
    'aria-checked': String(!!t.on),
    disabled: !!t.why,
    title: t.why || t.label,
    onclick: () => { closeMenu(true); if (!t.on) t.run(); },
  }, icon(t.icon), el('span', {}, el('b', {}, t.label), t.why || t.sub ? el('small', {}, t.why || (compact ? t.sub : t.sub.replace(' · ', '\n'))) : null), t.on ? icon('check') : null)));
}

function populateMenu(pop, items, isSub = false) {
  for (const it of cleanMenuItems(items)) {
    if (it === '-') { pop.append(el('div', {class: 'sep', role: 'separator'})); continue; }
    if (it.note) { pop.append(el('div', {class: 'note'}, it.note)); continue; }
    if (it.head) { pop.append(el('div', {class: 'head'}, el('small', {}, it.head), it.label ? el('b', {}, it.label) : null, it.sub || it.live ? el('span', {class: it.live ? 'live' : null}, it.sub || '') : null)); continue; }
    if (it.tiles) { pop.append(tileRow(it)); continue; }
    if (it.el) { pop.append(it.el); continue; }
    if (it.children) {
      const chev = icon('chev');
      chev.classList.add('sub-chev');
      const b = el('button', {
        class: 'mi has-sub' + (it.danger ? ' danger' : ''),
        role: 'menuitem',
        type: 'button',
        disabled: !!it.disabled,
        'aria-haspopup': 'menu',
        'aria-expanded': 'false',
        title: it.title || null,
        onclick: e => { e.stopPropagation(); openSubMenu(b, it.children, true); },
        onpointerenter: () => {
          if (it.disabled || isSub) return;
          clearTimeout(subTimer);
          subTimer = setTimeout(() => openSubMenu(b, it.children, false), 85);
        },
      }, it.icon ? icon(it.icon) : el('i'), el('span', {class: 'grow ell'}, it.label), chev);
      b._openSub = focus => openSubMenu(b, it.children, focus);
      pop.append(b);
      continue;
    }
    const b = el('button', {
      class: 'mi' + (it.danger ? ' danger' : '') + (it.sub ? ' two' : '') + (it.on ? ' on' : ''),
      role: 'menuitem',
      type: 'button',
      disabled: !!it.disabled,
      title: it.title || null,
      onclick: () => { closeMenu(true); it.run(); },
      onpointerenter: () => {
        if (isSub) return;
        clearTimeout(subTimer);
        if (subMenu) subTimer = setTimeout(() => closeSub(false), 95);
      },
    }, it.icon ? icon(it.icon) : el('i'), it.sub ? el('span', {}, el('span', {}, it.label), el('small', {}, it.sub)) : el('span', {class: it.count != null ? 'grow ell' : null}, it.label),
      it.count != null ? el('small', {class: 'cnt'}, String(it.count)) : null, it.mark || null, it.on && it.tick ? icon('check') : null);
    if (it.tick) { b.setAttribute('role', 'menuitemradio'); b.setAttribute('aria-checked', String(!!it.on)); }
    pop.append(b);
  }
}

export function openMenu(anchor, items, at) {
  closeMenu();
  const pop = el('div', {class: 'menu-pop', role: 'menu'});
  populateMenu(pop, typeof items === 'function' ? items(anchor) : items, false);
  showPop(pop, anchor, false, at);
  const first = pop.querySelector('.mtile.on') || pop.querySelector('.mi:not(:disabled)'); if (first) first.focus();
}

export function openPicker(anchor, opts) {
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
  const on = list.querySelector('.mi.on'); if (on) on.scrollIntoView({block: 'nearest'});
}

/// "Show in Finder" ("Show in folder" off a Mac) for a ⋯ menu; null on a
/// server, where no window would open on anyone's screen.
export function revealItem(run) {
  const s = app.S;
  return !s || s.headless || remote ? null : {label: 'Show in ' + (s.file_manager || 'folder'), icon: 'folder', run};
}

/// The command that installs [tool] on this computer ("brew install ffmpeg").
export function installHint(tool) {
  return (app.S && app.S.install && app.S.install[tool]) || 'install ' + tool;
}

export function more(items, label) {
  const b = el('button', {class: 'ghost icon more', type: 'button', title: label || 'More', 'aria-label': label || 'More', 'aria-haspopup': 'menu', 'aria-expanded': 'false'}, icon('more'));
  b.addEventListener('click', e => { e.stopPropagation(); if (menuOpen && menuOpen.anchor === b) closeMenu(); else openMenu(b, items); });
  b._menu = items;
  return b;
}

// Right-click on a table row opens its ⋯ menu at the pointer (Library
// handles its own rows first, to select them).
document.addEventListener('contextmenu', e => {
  if (e.defaultPrevented || e.target.closest('input,textarea,[contenteditable],a')) return;
  const tr = e.target.closest('tr');
  const b = tr && [...tr.querySelectorAll('button.more')].pop();
  if (!b || !b._menu || b.disabled) return;
  e.preventDefault();
  openMenu(b, b._menu, {x: e.clientX, y: e.clientY});
});

export function popper(b, open) {
  b.addEventListener('click', e => { e.stopPropagation(); if (menuOpen && menuOpen.anchor === b) closeMenu(); else open(b); });
  return b;
}

// A themed dropdown (Library's pill and chevron). [items] is a function, so
// the menu shows the state at the moment it opens (5.3 fixes T2; shared by
// all of Tools since T4).
export function pillMenu(label, items, {id, aria, disabled, cls} = {}) {
  const b = el('button', {class: 'pill on meta-pill' + (cls ? ' ' + cls : ''), type: 'button', id: id || null, 'aria-haspopup': 'menu', 'aria-label': aria || null, disabled: !!disabled},
    el('span', {class: 'ell'}, label), el('span', {class: 'chev'}));
  return popper(b, a => openMenu(a, items));
}
export function setPill(b, label) {
  const s = b && b.querySelector('.ell');
  if (s && s.textContent !== label) s.textContent = label;
}
/// A menu choice with a check when [on], and a right-aligned [count].
export const pick = (label, on, run, count) => ({label, on, icon: on ? 'check' : null, count: count == null ? null : compact(count), run});

document.addEventListener('pointerdown', e => {
  if (!menuOpen) return;
  if (menuOpen.pop.contains(e.target) || menuOpen.anchor.contains(e.target)) return;
  if (subMenu && subMenu.pop.contains(e.target)) return;
  closeMenu();
}, true);
document.addEventListener('keydown', e => {
  if (!menuOpen) return;
  if (e.key === 'Escape') {
    e.preventDefault(); e.stopImmediatePropagation();
    if (subMenu) closeSub(true);
    else closeMenu(true);
    return;
  }
  if (e.key === 'ArrowRight' && document.activeElement && document.activeElement._openSub) {
    e.preventDefault(); e.stopImmediatePropagation();
    document.activeElement._openSub(true);
    return;
  }
  if (e.key === 'ArrowLeft' && subMenu && subMenu.pop.contains(document.activeElement)) {
    e.preventDefault(); e.stopImmediatePropagation();
    closeSub(true);
    return;
  }
  if (e.key === 'Tab') { if (!menuOpen.form) closeMenu(); return; }
  if (e.target.tagName === 'INPUT' && (e.key === 'Home' || e.key === 'End')) return;
  const activePop = subMenu && subMenu.pop.contains(document.activeElement) ? subMenu.pop : menuOpen.pop;
  const all = [...activePop.querySelectorAll('.mi:not(:disabled)')]; if (!all.length) return;
  const i = all.indexOf(document.activeElement);
  // Tiles are side by side: Left and Right go along them too.
  const tile = document.activeElement && document.activeElement.classList.contains('mtile');
  const key = tile ? {ArrowRight: 'ArrowDown', ArrowLeft: 'ArrowUp'}[e.key] || e.key : e.key;
  const to = {ArrowDown: (i + 1) % all.length, ArrowUp: (i - 1 + all.length) % all.length, Home: 0, End: all.length - 1}[key];
  if (to != null) { e.preventDefault(); e.stopImmediatePropagation(); all[to].focus(); }
}, true);
window.addEventListener('resize', () => closeMenu());
window.addEventListener('scroll', e => { if (menuOpen && !menuOpen.pop.contains(e.target) && !(subMenu && subMenu.pop.contains(e.target))) closeMenu(); }, true);

// ── shared derived state helpers ──
export function liveClient(s) {
  const c = s.clients.find(c => c.ago < 45) || null;
  return !c || (s.away && c.link_ok !== false) ? null : c;
}
export function viaOf(c) {
  if (c.ip === 'remote') { const r = app.S && app.S.remote; return 'Remote · ' + (r && r.path ? r.path : 'connecting'); }
  return (c.ip === '127.0.0.1' || c.ip === '::1') ? 'USB cable' : 'Wi-Fi · ' + c.ip;
}
/// Classifies a client's active transport link for status icons & popovers.
export function transportOf(c, s) {
  if (!c) return {kind: 'off', icon: 'phone', label: 'Offline'};
  if (c.ip === '127.0.0.1' || c.ip === '::1') return {kind: 'usb', icon: 'usb', label: 'USB cable'};
  if (c.ip === 'remote') {
    const r = s && s.remote;
    if (r && r.path === 'direct') return {kind: 'direct', icon: 'globe', label: 'Direct internet'};
    const host = r && r.home_relay ? String(r.home_relay).replace(/^https?:\/\/|\/$/g, '').split('.')[0] : '';
    const place = {use1: 'US East', usw1: 'US West', euc1: 'Frankfurt', aps1: 'Singapore'}[host.replace(/-\d+$/, '')] || host;
    return {kind: 'relay', icon: 'server', label: 'Relay server' + (place ? ' · ' + place : '')};
  }
  return {kind: 'wifi', icon: 'wifi', label: 'Wi-Fi · ' + c.ip};
}
/// Renders a compact animated battery level + charging indicator.
export function batteryBadge(bat, {showPct = false} = {}) {
  if (!bat || bat.level == null) return null;
  const lvl = Math.max(0, Math.min(100, Math.round(bat.level)));
  const tone = bat.charging ? 'charging' : lvl < 15 ? 'bad' : lvl < 25 ? 'warn' : '';
  const body = sv('svg', {viewBox: '0 0 22 12', class: 'bat-svg', 'aria-hidden': 'true'});
  const fillW = Math.max(1.2, 13.8 * lvl / 100).toFixed(1);
  body.append(
    sv('rect', {x: '1', y: '1.5', width: '17', height: '9', rx: '2.5', fill: 'none', stroke: 'currentColor', 'stroke-width': '1.5', opacity: '.65'}),
    sv('rect', {x: '19', y: '4', width: '2', height: '4', rx: '1', fill: 'currentColor', opacity: '.55'}),
    sv('rect', {class: 'bat-fill', x: '2.6', y: '3.1', width: fillW, height: '5.8', rx: '1.2', fill: 'currentColor'}),
    bat.charging ? sv('rect', {class: 'bat-charge', x: '2.6', y: '3.1', width: '13.8', height: '5.8', rx: '1.2', fill: 'currentColor'}) : null,
  );
  return el('span', {class: 'who-bat ' + tone, title: lvl + '%' + (bat.charging ? ' · Charging' : '')},
    body,
    bat.charging ? sv('svg', {viewBox: '0 0 12 12', class: 'bat-bolt', 'aria-hidden': 'true'}, sv('path', {d: 'M7 1 2.8 6.5h3L5 11l4.2-5.5h-3z', fill: 'currentColor'})) : null,
    showPct ? el('span', {class: 'num'}, lvl + '%') : null);
}
export function relayTrouble(s) { const r = s.remote, c = r && r.relay_check; return r && r.phone && c && c.ok === false ? c : null; }
export function waitingFor(s) {
  const out = [], n = s.pending.length, e = s.library.pending;
  if (n) { const b = s.pending.reduce((a, t) => a + (t.size || 0), 0); out.push(n + (n === 1 ? ' track' : ' tracks') + (b ? ' (' + size(b) + ')' : '')); }
  if (e) out.push(e + (e === 1 ? ' playlist edit' : ' playlist edits'));
  const u = s.update.current, st = s.update.phone && s.update.phone.state, c = s.clients[0];
  if (u && st !== 'installed' && !(c && c.app_version === u.version_name + '+' + u.version_code)) out.push('Mai An ' + u.version_name);
  return out;
}
export function awaySince(a) { return (a.code === 'lost' ? 'Last heard from at ' : 'Since ') + hhmm(a.at) + (a.via === 'remote' ? ', away from home' : ''); }
export function awayInfo(s) {
  const a = s.away, rt = relayTrouble(s), w = waitingFor(s);
  if (!a && !rt && !w.length) return null;
  return [
    a ? el('div', {class: 'lede'}, el('b', {}, a.title + '.'), a.detail ? ' ' + a.detail : '') : el('div', {class: 'lede'}, 'Open Mai An on the phone: it finds this computer by itself.'),
    a ? el('div', {class: 'small mute'}, awaySince(a)) : null,
    rt ? notice('warn', 'alert', rt.url ? 'The relay at ' + rt.url + ' doesn\'t answer, so the phone can\'t reach this computer from away. Wi-Fi at home and the cable still work.' : rt.error) : null,
    w.length ? el('div', {class: 'small', style: 'margin-top:8px'}, el('b', {}, 'Waiting for the phone: '), w.join(' · ')) : null,
  ];
}
export const H_ = () => (app.S && app.S.health && app.S.health.latest) || null;
export const linked = s => !!(app.live && s.live && s.live.up && (s.live.devices || []).includes(app.live.name));

/// A page that needs the phone while it is away (5.1 N3): a phone that can
/// be woken is woken (once a minute from here) and the page says so;
/// otherwise [title] and [text] say why it can't.
let wakeAsked = 0;
export function phoneAway(s, title, text, ic = 'phone') {
  const w = (s && s.wake) || {};
  if (w.wakeable && !(s.live && s.live.up)) {
    if (!w.waking && Date.now() - wakeAsked > 60000) {
      wakeAsked = Date.now();
      post('/api/phone/wake', {}).catch(() => {});
    }
    return empty(ic, 'Waking the phone…', 'It was asked to connect; this takes a few seconds. A phone that is switched off or offline can’t answer.');
  }
  return empty(ic, title, text);
}

export function healthWarnings(s) {
  const h = s.health.latest, out = [];
  if (!h) return out;
  const b = h.battery || {}, st = h.storage || {};
  if (st.total && st.free / st.total < 0.08) out.push(['bad', 'disk', 'The phone is almost full', size(st.free) + ' free of ' + size(st.total)]);
  if (b.level != null && b.level < 15 && !b.charging) out.push(['warn', 'battery', 'The phone\'s battery is low', b.level + '% and not charging']);
  if (b.temp != null && b.temp >= 42) out.push(['warn', 'thermo', 'The phone is running hot', 'Battery at ' + b.temp.toFixed(1) + ' °C']);
  return out;
}

export function progressItem(cls, ic, title, sub, pct, indet, ...end) {
  const b = el('div', {class: 'bar blue' + (indet ? ' indet' : ''), style: 'margin-top:6px'}, el('i', {}));
  if (!indet) b.firstChild.style.width = pct + '%';
  const tail = end.flat().filter(Boolean);
  return el('div', {class: 'item'}, el('div', {class: 'thumb ' + cls}, icon(ic)),
    el('div', {class: 't'}, el('b', {}, title), el('small', {}, sub), b),
    tail.length ? el('div', {class: 'end'}, tail) : null);
}

/// Songs on their way between this computer and the phone, right now.
/// [prepStop] is a button for the row of songs being prepared.
export function movingSongs(s, prepStop) {
  const out = [];
  if (s.prep) out.push(progressItem('out', 'note', 'Preparing songs for the phone', s.prep.done + ' of ' + s.prep.total + (s.prep.title ? ' · ' + s.prep.title : ''), pctOf(s.prep.done, s.prep.total), false, prepStop));
  if (s.incoming) { const i = s.incoming; out.push(progressItem('in', 'down', 'Receiving ' + i.name, 'From ' + i.from + ' · ' + size(i.bytes) + (i.total ? ' of ' + size(i.total) : ''), i.total ? pctOf(i.bytes, i.total) : 0, !i.total)); }
  for (const t of s.pending) {
    const p = s.streaming[t.id];
    if (p && !p.done) out.push(progressItem('out', 'up', t.title, 'The phone is downloading · ' + size(p.sent) + ' of ' + size(p.total), pctOf(p.sent, p.total)));
  }
  return out;
}

export function movingItems(s) {
  const out = [];
  const b = s.build;
  if (b.phase === 'running' || b.phase === 'publishing') out.push(progressItem('warn', 'wrench', 'Building Mai An', b.phase === 'publishing' ? 'Offering to the phone…' : 'Building ' + clock(Date.now() - b.started_at), b.last_ms ? Math.min(95, (Date.now() - b.started_at) / b.last_ms * 100) : 0, !b.last_ms || b.phase === 'publishing'));
  const o = s.offload;
  if (o.active) out.push(progressItem('warn', 'wave', 'Analysing for the phone', o.done + ' of ' + o.total + ' songs' + (o.rate ? ' · ' + o.rate.toFixed(1) + '/s' : ''), pctOf(o.done, o.total)));
  out.push(...movingSongs(s));
  for (const [served, name] of [[s.update.served, 'Mai An'], [s.engine_update.served, 'the Soulseek engine']]) {
    if (served && !served.done && !served.error) out.push(progressItem('ok', 'down', 'The phone is downloading ' + name, size(served.got ?? served.sent) + ' of ' + size(served.total), pctOf(served.got ?? served.sent, served.total)));
  }
  return out;
}

export function usbStatus(s) {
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

export const SVCS = [
  ['phone', 'Phone connection', 'Lets the phone pair, sync, offload and fetch updates.', s => s.services.listening ? ['on', 'Listening on port ' + s.port] : ['', 'Off: the phone can\'t reach this computer']],
  ['beacon', 'Discovery', 'Lets the phone find this computer on the network.', s => !s.services.phone ? ['', 'Needs the phone connection'] : s.services.beacon_live ? ['on', 'Announcing'] : ['', 'Off: a phone that paired before still connects']],
  ['usb', 'USB cable', 'Connects a phone that is plugged in, without Wi-Fi or pairing.', usbStatus],
  ['offload', 'Analysis for the phone', 'Works out how the phone’s songs sound, in its place.', s => s.services.offload ? (s.offload.active ? ['busy', 'Analysing now'] : ['on', 'Ready']) : ['', 'Off: the phone analyses on its own']],
  ['awake', 'Keep the computer awake', 'While tracks are analysed, sent or downloaded; on a server on mains power, always.', s => s.services.standby ? ['on', 'Always awake: this is the server'] : s.services.awake_now ? ['busy', 'Holding the computer awake now'] : [s.services.awake ? 'on' : '', s.services.awake ? 'Only while a job runs' : 'Off: the computer may sleep mid-job']],
  ['watch', 'Watch for new builds', 'Offers each new APK from the build folder to the phone.', s => !s.update.watch_dir ? ['', 'No folder chosen'] : [s.services.watch ? 'on' : '', s.services.watch ? 'Watching' : 'Off']],
  ['stop_gradle', 'Stop Gradle after builds', 'Frees 1–2 GB of memory. The next build starts a little slower.', s => [s.services.stop_gradle ? 'on' : '', s.services.stop_gradle ? 'Stops after each build' : 'Gradle stays running']],
];
''';
