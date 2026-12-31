/// The library's health (`/js/health.js`): the one database every device
/// shares, apart from the files each device holds. On Home, and under More in
/// Settings → Devices & Sync.
const uiHealthJs = r'''
import {$, el, fill, icon, badge, btn, get, post, go, agoMs, size, notify} from '/js/core.js';
import {syncNow} from '/js/household.js';

let info = null, loading = false, at = 0, open = false, key = '';

const n = (k, one, many) => k.toLocaleString() + ' ' + (k === 1 ? one : many || one + 's');
const songs = k => n(k, 'song');

/// Called with every state: asks again when something it shows changed, and
/// every half a minute while it is looked at.
export function renderHealth(s) {
  const page = document.body.dataset.page;
  if (document.hidden || (page !== 'home' && page !== 'settings')) return;
  const now = [(s.live || {}).up, (s.household || {}).rev, (s.household || {}).busy, (s.backup || {}).rev, (s.library || {}).tracks, s.drive_away].join('|');
  if (!loading && (now !== key || Date.now() - at > 30000)) load(now);
}

async function load(now) {
  loading = true;
  try { info = await get('/api/library/health'); key = now ?? key; } catch (_) { /* the next state asks again */ }
  finally { loading = false; at = Date.now(); draw(); }
}

/// What needs somebody, worst first. Each says what it means for the songs
/// and what to do.
export function healthNeeds(i) {
  const out = [], add = (level, title, text, action) => out.push({level, title, text, action});
  const db = i.db || {}, l = i.library, devs = i.devices || [];
  if (db.last && !db.last.ok) add('bad', 'The library database is damaged', 'Put back a backup, then check again.', ['Backups', 'settings/backup']);
  if (l.nowhere) add('bad', songs(l.nowhere) + (l.nowhere === 1 ? ' has' : ' have') + ' no file on any device', 'The library still lists ' + (l.nowhere === 1 ? 'it' : 'them') + ', but nothing can play ' + (l.nowhere === 1 ? 'it' : 'them') + '.', null);
  if (i.damaged) add('bad', n(i.damaged, 'song file is', 'song files are') + ' damaged on this computer', 'No other device has a good copy.', null);
  if (i.drive_away) add('warn', 'The drive with the music isn’t connected', 'Nothing is lost: its songs stay in the library and come back with it.', null);
  for (const d of devs) {
    // One just connected or playing is a few changes behind for a moment.
    if (!d.here && d.behind && (d.state !== 'up' || Date.now() - (d.synced_at || 0) > 600e3)) add('warn', d.name + ' misses ' + n(d.behind, 'change'), d.state === 'up' ? 'They go over at the next sync.' : 'They go over when it connects.', d.state === 'up' ? ['Sync now', null] : null);
  }
  if (!i.backup.at) add('warn', 'The library database has no backup', 'Playlists, plays and edits are only in it, not in the music files.', ['Set up', 'settings/backup']);
  else if (i.backup.failed) add('warn', 'The last backup failed', i.backup.failed, ['Backups', 'settings/backup']);
  if (l.review) add('info', n(l.review, 'pair') + ' to look at', 'Songs that may be the same one. You decide.', ['Review', 'tools/review']);
  return out;
}

export function healthSays(i) {
  const needs = healthNeeds(i);
  if (needs.some(x => x.level === 'bad')) return ['Needs attention', 'bad'];
  const warn = needs.filter(x => x.level === 'warn').length;
  return warn ? [warn === 1 ? '1 thing to look at' : warn + ' things to look at', 'warn'] : ['Healthy', 'ok'];
}

const inStep = d => d.here ? 'This computer'
  : d.behind ? n(d.behind, 'change') + (d.state === 'up' ? ' on the way' : ' behind')
  : d.behind === 0 ? 'In sync' + (d.synced_at ? ' · ' + agoMs(d.synced_at) : '')
  : d.state === 'up' ? 'Connected' : 'Not seen since this computer started';

function deviceRow(d, total) {
  const h = d.holds || {songs: 0, bytes: 0, lossless: 0}, all = total && h.songs === total;
  return el('div', {style: 'padding:9px 0;border-top:1px solid var(--line)'},
    el('div', {class: 'row', style: 'gap:8px'},
      el('div', {class: 'grow ell'}, el('b', {}, d.name), ' ', d.role === 'server' ? badge('Server') : null),
      el('span', {class: 'small mute', style: ''}, inStep(d))),
    el('div', {class: 'bar', style: 'margin:7px 0 5px'}, el('i', {style: 'width:' + (total ? Math.round(100 * h.songs / total) : 0) + '%'})),
    el('div', {class: 'tiny mute'}, [
      all ? 'Has the files of all songs' : 'Has the files of ' + h.songs.toLocaleString() + ' of ' + songs(total),
      h.lossless ? h.lossless.toLocaleString() + ' lossless' : null, size(h.bytes),
    ].filter(Boolean).join(' · ')));
}

function needRow(x) {
  const [label, to] = x.action || [];
  return el('div', {class: 'item'}, el('div', {class: 'thumb ' + (x.level === 'info' ? '' : x.level)}, icon(x.level === 'info' ? 'info' : 'alert')),
    el('div', {class: 't'}, el('b', {}, x.title), el('small', {}, x.text)),
    label ? el('div', {class: 'end'}, btn(label, () => to ? go(to) : syncNow().then(() => load()), 'ghost')) : null);
}

const fact = (k, v) => el('div', {class: 'opt'}, el('div', {class: 't'}, k), el('div', {class: 'small mute', style: 'text-align:right'}, v));

/// What only one device holds: no alarm, but the reason not to wipe it.
function onlyOn(i) {
  return (i.devices || []).filter(d => d.holds && (d.holds.only || d.holds.only_lossless)).map(d => {
    const h = d.holds;
    return fact('Only on ' + (d.here ? 'this computer' : d.name),
      [h.only ? songs(h.only) : null, h.only_lossless ? 'the lossless file of ' + songs(h.only_lossless) : null].filter(Boolean).join(' · '));
  });
}

const GAPS = {artist: 'artist', album: 'album', year: 'year', genre: 'genre', track_no: 'track number'};

function details(i) {
  const l = i.library, db = i.db || {}, gaps = Object.entries(l.gaps || {}).filter(([, k]) => k);
  return [
    ...onlyOn(i),
    fact('Missing details', gaps.length ? gaps.map(([f, k]) => k.toLocaleString() + ' without ' + (/^[aeiou]/.test(GAPS[f]) ? 'an ' : 'a ') + GAPS[f]).join(' · ') : 'None'),
    fact('Also in the library', n(l.playlists, 'playlist') + ' · ' + n(l.plays, 'play')),
    fact('Last backup', i.backup.at ? agoMs(i.backup.at) : 'Never'),
    el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, 'Database (SQLite)'),
        el('div', {class: 'x'}, [db.bytes ? size(db.bytes) : null, db.checking ? 'checking…' : !db.last ? 'not checked yet' : (db.last.ok ? 'sound' : 'damaged: ' + db.last.said) + ', checked ' + agoMs(db.last.at),
          l.waiting ? n(l.waiting, 'change') + ' waiting for another' : null].filter(Boolean).join(' · '))),
      btn('Check now', async e => {
        e.currentTarget.disabled = true;
        const r = await post('/api/library/health/check');
        if (r._ok) { info = r; draw(); notify(r.db.last && r.db.last.ok ? 'The database is sound' : 'The database check found a problem', {kind: r.db.last && r.db.last.ok ? 'confirm' : 'problem'}); }
        else draw();
      }, 'ghost')),
  ];
}

function body(i) {
  const l = i.library, needs = healthNeeds(i);
  return [
    el('div', {class: 'row', style: 'gap:10px;align-items:baseline;flex-wrap:wrap;padding-bottom:10px'},
      el('div', {style: 'font-size:26px;font-weight:700;letter-spacing:-.02em'}, songs(l.songs)),
      el('div', {class: 'small mute'}, 'One library, the same on every device. Only the files differ.')),
    needs.length ? el('div', {class: 'list', style: 'padding-bottom:6px'}, ...needs.map(needRow)) : null,
    ...(i.devices || []).map(d => deviceRow(d, l.songs)),
    ...(open ? details(i) : []),
    el('div', {style: 'padding-top:8px'}, btn(open ? 'Less' : 'More', () => { open = !open; draw(); }, 'ghost small')),
  ];
}

function draw() {
  if (!info || !info.library) return;
  const [says, cls] = healthSays(info);
  for (const [card, right, at] of [['healthCard', 'healthRight', 'healthBody'], [null, 'healthSetRight', 'healthSetBody']]) {
    if (!$(at)) continue;
    if (card) $(card).hidden = false;
    fill(right, badge(says, cls));
    fill(at, ...body(info));
  }
}
''';
