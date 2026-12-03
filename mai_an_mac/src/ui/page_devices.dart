/// Devices page module (`/js/pages/devices.js`): one card per device (the
/// phone, this Mac; drives join in 4.0), what needs a look, problem reports
/// and the activity log. Phone health and Updates render into their own
/// sections of the same page (phone.js, updates.js).
const uiPageDevicesJs = r'''
import {app} from '/js/state.js';
import {
  $, post, el, icon, size, ago, agoMs, fill, badge, item, btn, go, meter, pctOf,
  viaOf, linked, healthWarnings, H_, ver, copyText, more,
} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';
import {renderPhone} from '/js/pages/phone.js';
import {renderUpdates} from '/js/pages/updates.js';

export function renderDevices(s) {
  renderCards(s);
  renderAttention(s);
  renderPhone(s);
  renderUpdates(s);
  renderReports(s);
  renderLog(s);
}

/// What the phone runs vs. what is on offer: null, or {label, tone}.
export function updateState(s) {
  const live = app.live, u = s.update.current, st = (s.update.phone && s.update.phone.state) || '';
  if (st === 'failed') return {label: 'Update failed', tone: 'bad'};
  if (live && live.link_ok === false) return {label: 'Needs the update', tone: 'bad'};
  if (u && live && live.app_version && live.app_version !== u.version_name + '+' + u.version_code && st !== 'installed') return {label: 'Update ready', tone: 'warn'};
  return null;
}

function stat(ic, label, value, bar) {
  return el('div', {class: 'dev-stat'}, el('div', {class: 'l'}, icon(ic), label), el('div', {class: 'v'}, value), bar || null);
}

function renderCards(s) {
  const live = app.live, h = H_();
  const b = h && h.battery, st = h && h.storage, ap = h && h.app;
  const name = live ? live.name : (h && h.name) || s.last_client || 'Your phone';
  const up = updateState(s);
  const phoneStats = [];
  if (b && b.level != null) phoneStats.push(stat(b.charging ? 'bolt' : 'battery', 'Battery', b.level + '%' + (b.charging ? ' · charging' : ''), meter([[b.level, b.level < 15 ? 'bad' : b.level < 30 ? 'warn' : 'ok']], 'thin')));
  if (st && st.total) { const p = pctOf(st.total - st.free, st.total); phoneStats.push(stat('disk', 'Storage', size(st.free) + ' free', meter([[p, p > 92 ? 'bad' : p > 80 ? 'warn' : '']], 'thin'))); }
  const appV = live && live.app_version ? live.app_version : ap && ap.version;
  if (appV) phoneStats.push(stat('phone', 'Mai An', ver(appV)));
  const phone = el('div', {class: 'card dev'},
    el('div', {class: 'dev-head'},
      el('div', {class: 'dev-ico ' + (live ? 'on' : '')}, icon('phone')),
      el('div', {class: 'grow'}, el('h2', {class: 'ell'}, name),
        el('div', {class: 'small mute ell'}, live ? (linked(s) ? 'Live · ' : '') + viaOf(live) + ' · checked in ' + ago(live.ago) : s.away ? s.away.title : s.last_client ? 'Not connected' : 'Not paired yet')),
      up ? el('button', {class: 'badge ' + up.tone, onclick: () => go('devices/updates')}, up.label) : live ? badge('Connected', 'ok') : badge('Away')),
    phoneStats.length ? el('div', {class: 'dev-stats'}, phoneStats) : el('div', {class: 'small mute'}, live ? 'Waiting for its first health report.' : 'Its battery, storage and version show here once it connects.'),
    el('div', {class: 'btns'}, btn('Health', () => go('devices/health'), 'ghost'), btn('Updates', () => go('devices/updates'), 'ghost'), live ? null : btn('Pair', () => go('settings/sync'), 'ghost')));
  const m = s.mac || {};
  const on = Object.entries(s.services).filter(([k, v]) => v === true && ['phone', 'beacon', 'usb', 'offload'].includes(k)).length;
  const macStats = [];
  if (m.total) { const p = pctOf(m.total - m.free, m.total); macStats.push(stat('disk', 'Disk', size(m.free) + ' free', meter([[p, p > 92 ? 'bad' : p > 80 ? 'warn' : '']], 'thin'))); }
  macStats.push(stat('wave', 'Analysis', s.ffmpeg ? (s.services.offload ? 'Ready' : 'Off') : 'ffmpeg missing'));
  macStats.push(stat('box', 'Companion', 'v' + s.version));
  const mac = el('div', {class: 'card dev'},
    el('div', {class: 'dev-head'},
      el('div', {class: 'dev-ico on mac'}, icon('chip')),
      el('div', {class: 'grow'}, el('h2', {class: 'ell'}, s.name),
        el('div', {class: 'small mute ell'}, ['This Mac', m.os ? 'macOS ' + m.os : null, s.ips.length ? s.ips[0] + ':' + s.port : 'no network'].filter(Boolean).join(' · '))),
      badge(on + ' of 4 services on', on === 4 ? 'ok' : '')),
    el('div', {class: 'dev-stats'}, macStats),
    el('div', {class: 'btns'}, btn('Services', () => go('settings/mac'), 'ghost'), btn('Received tracks', () => go('transfers'), 'ghost')));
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
  if (s.library.failures.length) out.push(item('bad', 'list', 'The phone refused a playlist edit', s.library.failures[s.library.failures.length - 1].error, btn('Playlists', () => go('playlists'), 'ghost')));
  if (!s.ffmpeg) out.push(item('warn', 'wrench', 'ffmpeg is missing', 'Analysis and AAC conversion are off. Install it with: brew install ffmpeg'));
  if (!s.services.phone) out.push(item('warn', 'phone', 'The phone connection is off', 'The phone can\'t reach this Mac', btn('Settings', () => go('settings/mac.phone'), 'ghost')));
  if (s.build.phase === 'failed') out.push(item('bad', 'wrench', 'The last build failed', s.build.error || '', btn('Updates', () => go('devices/updates'), 'ghost')));
  fill('attention', out);
  $('sec-attention').hidden = !out.length;
  return out.length;
}

let logCount = -1, logLast = 0, logSince = 0;
export function renderLog(s) {
  const L = $('log');
  const last = s.log.length ? s.log[s.log.length - 1].at : 0;
  if (s.log.length === logCount && last === logLast) return;
  logCount = s.log.length;
  logLast = last;
  const lines = s.log.filter(l => l.at > logSince);
  const stick = L.scrollTop + L.clientHeight >= L.scrollHeight - 8;
  const fmt = t => new Date(t).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit', second: '2-digit'});
  L.replaceChildren(...lines.map(l => el('div', {}, el('time', {}, fmt(l.at)), l.text)));
  $('logSum').textContent = lines.length ? ' · ' + lines[lines.length - 1].text : ' · nothing yet';
  if (!lines.length) L.append(el('div', {class: 'faint'}, 'Nothing yet.'));
  if (stick) L.scrollTop = L.scrollHeight;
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
  $('sec-reports').hidden = !R.items.length;
  fill('repRight', R.items.length ? btn('Clear all', async () => {
    const ok = await confirmPrompt({
      title: 'Delete all reports?',
      message: 'Delete all ' + R.total + ' problem reports stored on this Mac?',
      confirm: 'Delete all',
      cancel: 'Cancel',
      danger: true,
    });
    if (ok) post('/api/report/clear');
  }, 'ghost danger') : null);
  const sig = R.items.map(r => r.id).join() + '|' + repOpen + '|' + base + '|' + (repOpen && repText[repOpen] ? 1 : 0);
  if (sig === app.repSig) return;
  app.repSig = sig;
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
  if (app.S) renderReports(app.S);
}

async function copyReport(id) {
  const t = repText[id] || (await post('/api/report/text', {id})).text;
  if (!t) return;
  copyText(t, 'Report copied: paste it into an issue or a chat');
}


export function initDevices() {
  $('logBox').open = localStorage.getItem('maian.log') === '1';
  $('logBox').addEventListener('toggle', () => localStorage.setItem('maian.log', $('logBox').open ? '1' : '0'));
  $('logClear').addEventListener('click', e => {
    e.preventDefault(); e.stopPropagation();
    if (app.S && app.S.log.length) {
      logSince = app.S.log[app.S.log.length - 1].at;
      logCount = -1;
      renderLog(app.S);
    }
  });
  new IntersectionObserver(es => {
    repInView = es.some(e => e.isIntersecting);
    if (repInView && app.S) renderReportsSeen(app.S);
  }, {threshold: 0.25}).observe($('repCard'));
  setInterval(() => app.S && renderLog(app.S), 30000);
}
''';
