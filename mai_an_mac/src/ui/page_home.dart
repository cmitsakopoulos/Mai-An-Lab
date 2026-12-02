/// Overview & Problem Reports page module (`/js/pages/home.js`).
const uiPageHomeJs = r'''
import {app} from '/js/state.js';
import {
  $, post, el, icon, size, compact, ago, agoMs, dur, fill, badge, item, btn, go,
  qrPair, viaOf, awayInfo, linked, healthWarnings, H_, movingItems, ver, copyText, more,
} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';

function greeting() {
  const h = new Date().getHours();
  return h < 5 ? 'Good night' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
}

export function renderHome(s) {
  const live = app.live;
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
  renderNow(s);
  renderAttention(s);
  renderLog(s);
}

function quiet() {
  const none = $('nowCard').hidden && $('attCard').hidden;
  $('statusGrid').hidden = none;
  $('quiet').hidden = !none;
}

function renderNow(s) {
  const live = app.live;
  const items = movingItems(s);
  const waitingN = s.pending.filter(t => !s.streaming[t.id]).length;
  if (waitingN) items.push(item('out', 'clock', waitingN + ' track' + (waitingN === 1 ? '' : 's') + ' waiting for the phone', linked(s) ? 'On their way to the phone now' : live ? 'It picks them up on its next check' : 'Sent when the phone connects', btn('View', () => go('transfers'), 'ghost')));
  if (s.library.pending && !linked(s)) items.push(item('', 'list', s.library.pending + ' playlist edit' + (s.library.pending === 1 ? '' : 's') + ' waiting', linked(s) ? 'Reaching the phone now' : live ? 'Applied on the phone\'s next check' : 'Applied when the phone connects', btn('View', () => go('playlists'), 'ghost')));
  fill('now', el('div', {class: 'list'}, items));
  $('nowCard').hidden = !items.length;
  quiet();
}

function renderAttention(s) {
  const live = app.live;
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
  const R = s.reports, here = document.body.dataset.page === 'home' && repInView && !document.hidden;
  if (!here) repBase = null;
  else if (R.unseen && !repMarking) {
    if (repBase == null) repBase = R.seen_at;
    repMarking = true;
    post('/api/report/seen').finally(() => { repMarking = false; });
  }
}

export function renderReports(s) {
  const R = s.reports, base = repBase ?? R.seen_at;
  $('repCard').hidden = !R.items.length;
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

export function initHome() {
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
