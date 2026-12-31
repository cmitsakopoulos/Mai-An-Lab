/// Downloads page module (`/js/pages/downloads.js`), laid out as the phone's
/// (5.3): Between your devices (songs moving or waiting to, only while there
/// are any), Now (household jobs + the phone's live queue when connected) and
/// History (household-wide synced download records and what was sent by hand,
/// grouped by day, works with the phone away — C6).
const uiPageDownloadsJs = r'''
import {app} from '/js/state.js';
import {
  $, el, fill, badge, btn, empty, item, more, notify, post, progressItem, movingSongs,
  qLabel, size, linked, revealItem, copyText,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmPrompt, openSheet} from '/js/components.js';
import {cancelComing} from '/js/pages/library.js';
import {sendSongs, readingFiles, onReading} from '/js/send.js';
import {addressedActive, addressedJobRow, addressedJobs} from '/js/download_jobs.js';

let phoneDl = null;
let lastFetch = 0;

async function refreshPhoneQueue(s) {
  if (!rpcCan(s, 'downloads.state')) { phoneDl = null; return; }
  if (Date.now() - lastFetch < 2500) return;
  lastFetch = Date.now();
  try {
    phoneDl = await rpcCall('downloads.state', {}, {timeoutMs: 8000});
    if (document.body.dataset.page === 'downloads' && app.S) renderDownloads(app.S);
  } catch (_) {}
}

function dayLabel(ms, now) {
  const dt = new Date(ms);
  const startToday = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const startDay = new Date(dt.getFullYear(), dt.getMonth(), dt.getDate());
  const diff = Math.round((startToday - startDay) / 86400000);
  if (diff === 0) return 'Today';
  if (diff === 1) return 'Yesterday';
  return dt.toLocaleDateString(undefined, {day: 'numeric', month: 'short', year: dt.getFullYear() === now.getFullYear() ? undefined : 'numeric'});
}

async function clearHistory() {
  const ok = await confirmPrompt({
    title: 'Clear download history?',
    message: 'This removes every entry from every device in the household. No song is deleted.',
    confirm: 'Clear',
    danger: true,
  });
  if (!ok) return;
  try {
    await post('/api/downloads/history/clear', {});
  } catch (e) {
    notify(e.message || 'Could not clear history', {kind: 'problem'});
  }
}

async function removeRecord(rec) {
  const ok = await confirmPrompt({
    title: 'Remove from history?',
    message: `Remove “${rec.title}” from every device in the household?`,
    confirm: 'Remove',
    danger: true,
  });
  if (!ok) return;
  try {
    await post('/api/downloads/history/remove', {id: rec.id});
  } catch (e) {
    notify(e.message || 'Could not remove entry', {kind: 'problem'});
  }
}

// Searches again: since 5.3 Soulseek is the one source (old Qobuz and
// Deezer records are searched there too).
function retryRecord(rec) {
  app.searchOnline(rec.title || '');
}

function historyRow(rec) {
  const failed = rec.outcome === 'failed';
  // A batch of songs between the household's own devices: nothing to look up.
  const batch = rec.kind === 'songs';
  const meta = [
    rec.artist,
    rec.track_count > 1 && !batch ? rec.track_count + ' tracks' : null,
    rec.format,
    rec.device_name,
    failed && rec.reason ? rec.reason : null,
  ].filter(Boolean).join(' · ');
  const menuItems = [
    batch ? null : {label: 'Search again', icon: 'search', run: () => app.searchOnline(rec.title || '')},
    {label: 'Remove', icon: 'x', danger: true, run: () => removeRecord(rec)},
  ].filter(Boolean);
  const acts = [
    badge(batch ? 'DEVICES' : (rec.source || '').toUpperCase(), failed ? 'bad' : ''),
    failed
      ? btn('Retry', () => retryRecord(rec), 'primary small', 'refresh')
      : (rec.title && !batch ? btn('Open', () => app.libSearch(rec.title), 'ghost small') : null),
    more(menuItems, 'More for ' + (rec.title || 'download')),
  ];
  return item(failed ? 'bad' : 'ok', failed ? 'alert' : 'check', rec.title || 'Download', meta, ...acts);
}

// ── Between your devices ──

const nSongs = n => n.toLocaleString() + (n === 1 ? ' song' : ' songs');

/// Songs on their way or waiting to be: dropped files being read, the ones
/// sent to the phone, and the ones this computer fetches.
function deviceRows(s) {
  const rows = [];
  const r = readingFiles();
  if (r) rows.push(progressItem('out', 'note', 'Reading ' + nSongs(r.total), r.name, r.done / r.total * 100));
  rows.push(...movingSongs(s, s.prep && btn('Cancel', () => post('/api/cancel-send'), 'ghost small')));
  const f = s.fetch || {};
  if (f.left) {
    // A mirror brings every song: nothing to cancel there.
    const stop = (s.layout || {}).mode === 'all' ? null : btn('Cancel', cancelComing, 'ghost small');
    const title = nSongs(f.left) + ' coming to this computer', all = (f.done || 0) + f.left;
    rows.push(f.waiting ? item('warn', 'disk', title, 'Waiting: ' + f.waiting, ...[stop].filter(Boolean))
      : progressItem('in', 'down', title, f.current || 'Starting…', all ? (f.done || 0) / all * 100 : 0, !f.done, stop));
  }
  for (const t of s.pending || []) {
    const p = (s.streaming || {})[t.id];
    if (p && !p.done) continue;
    rows.push(item('out', p ? 'check' : 'clock', t.title, [t.artist, qLabel(t.quality), size(t.size), t.conversion_note].filter(Boolean).join(' · '),
      p ? badge('Downloaded, confirming', 'ok') : badge(linked(s) ? 'Offered on the phone' : app.live ? 'Next check' : s.wake && s.wake.waking ? 'Waking the phone' : 'Goes when the phone is back'),
      more([{label: 'Don\'t send', icon: 'x', danger: true, run: () => post('/api/remove', {id: t.id})}], 'More for ' + t.title)));
  }
  return rows;
}

async function dropWaiting(n) {
  const ok = await confirmPrompt({title: 'Don\'t send the waiting songs?', confirm: 'Don\'t send', danger: true,
    message: nSongs(n) + (n === 1 ? ' waits' : ' wait') + ' for the phone. The files here stay.'});
  if (ok) await post('/api/clear-queue');
}

function devicesCard(s) {
  const rows = deviceRows(s), waiting = (s.pending || []).length;
  if (!rows.length) return null;
  return el('div', {class: 'card'},
    el('div', {class: 'head'}, el('h2', {}, 'Between your devices'), waiting > 1 ? el('div', {class: 'right'}, btn('Don\'t send any…', () => dropWaiting(waiting), 'ghost small')) : null),
    el('div', {class: 'list'}, rows));
}

// ── Songs sent by hand, in the history ──

const BATCH_MS = 3600000;
/// One line for the songs that went the same way within the hour, as the
/// phone counts them.
function batches(list, who) {
  const out = [];
  for (const r of list || []) {
    const last = out[out.length - 1];
    if (last && last.who === r[who] && last.end - r.at < BATCH_MS) { last.songs.push(r); last.end = r.at; }
    else out.push({who: r[who], at: r.at, end: r.at, songs: [r]});
  }
  return out;
}

const fileMenu = r => [revealItem(() => post('/api/reveal', {path: r.path})),
  {label: 'Copy path', icon: 'list', run: () => copyText(r.path, 'Path copied')}];

function movedRow(b, came) {
  const one = b.songs.length === 1 ? b.songs[0] : null;
  const name = r => came ? r.name : (r.title || 'Track');
  const bytes = b.songs.reduce((n, r) => n + (r.size || 0), 0);
  const formats = came ? [] : [...new Set(b.songs.map(r => qLabel(r.quality)).filter(Boolean))];
  const sub = [one && one.artist, (came ? 'From ' : 'To ') + (b.who || 'the phone'), formats.length === 1 ? formats[0] : null, bytes ? size(bytes) : null].filter(Boolean).join(' · ');
  const songs = () => openSheet({title: nSongs(b.songs.length), subtitle: (came ? 'From ' : 'To ') + (b.who || 'the phone'),
    body: el('div', {class: 'list'}, b.songs.map(r => item('ok', 'check', name(r), [r.artist, size(r.size)].filter(Boolean).join(' · '),
      ...(came ? [more(fileMenu(r), 'More for ' + name(r))] : []))))});
  return item('ok', 'check', one ? name(one) : nSongs(b.songs.length), sub, badge('DEVICES'),
    one ? (came ? more(fileMenu(one), 'More for ' + name(one)) : null) : btn('Songs', songs, 'ghost small'));
}

export function initDownloads() {
  onReading(() => { if (app.S && document.body.dataset.page === 'downloads') renderDownloads(app.S); });
}

export function renderDownloads(s) {
  refreshPhoneQueue(s);
  // Paused until Resume: with what is under way, not among what ended.
  const listed = new Set((s?.download_history || []).map(rec => rec.id));
  const pausedJobs = addressedJobs().filter(job => job.say?.action === 'resume' && listed.has(job.jobId));
  const paused = new Set(pausedJobs.map(job => job.jobId));
  const history = [
    ...(s?.download_history || []).filter(rec => !paused.has(rec.id)).map(rec => ({at: rec.finished_at || rec.started_at || Date.now(), row: () => historyRow(rec)})),
    ...batches(s?.sent, 'to').map(b => ({at: b.at, row: () => movedRow(b, false)})),
    ...batches(s?.received, 'from').map(b => ({at: b.at, row: () => movedRow(b, true)})),
  ].sort((a, b) => b.at - a.at);
  fill('dlActions', history.length ? btn('Clear history', clearHistory, 'ghost small') : null,
    btn('Send songs to the phone…', sendSongs, 'ghost small', 'up'));

  const addressed = addressedJobs();
  const activeAddressed = addressed.filter(addressedActive);
  const localIds = new Set(addressed.map(j => j.jobId));
  const phoneConnected = rpcCan(s, 'downloads.state');
  const phoneJobs = phoneConnected
    ? (phoneDl?.jobs || []).filter(j => !j.isCompanionTransfer && !localIds.has(j.jobId) && (j.state === 'downloading' || j.state === 'queued'))
    : [];

  const nowRows = [];
  for (const job of [...activeAddressed, ...pausedJobs]) nowRows.push(addressedJobRow(job));
  for (const j of phoneJobs) {
    const sub = [j.artist, j.source ? j.source.toUpperCase() : null, j.qualityLabel, j.status, j.detail].filter(Boolean).join(' · ');
    if (j.state === 'downloading') {
      nowRows.push(progressItem('out', 'down', j.title || 'Download', sub, Math.round(j.percent || 0), !j.percent));
    } else {
      nowRows.push(item('', 'down', j.title || 'Download', sub, badge(j.state, '')));
    }
  }

  const between = devicesCard(s);
  const nowCard = el('div', {class: 'card', style: between ? 'margin-top:16px' : null},
    el('div', {class: 'head'}, el('h2', {}, 'Now')),
    !phoneConnected ? el('p', {class: 'small mute', style: 'margin:0 0 10px'}, 'Phone not connected: its live queue isn\'t shown.') : null,
    nowRows.length ? el('div', {class: 'list'}, nowRows) : el('p', {class: 'small mute', style: 'margin:0'}, 'Nothing downloading'),
  );

  const histChildren = [];
  if (!history.length) {
    histChildren.push(empty('down', 'No download history yet', 'Finished and failed downloads from every device appear here, and the songs you send.'));
  } else {
    const now = new Date();
    let lastDay = null;
    for (const rec of history) {
      const day = dayLabel(rec.at, now);
      if (day !== lastDay) {
        lastDay = day;
        histChildren.push(el('div', {class: 'tiny mute', style: 'font-weight:700;text-transform:uppercase;letter-spacing:.05em;padding:12px 4px 4px'}, day));
      }
      histChildren.push(rec.row());
    }
  }
  const histCard = el('div', {class: 'card', style: 'margin-top:16px'},
    el('div', {class: 'head'}, el('h2', {}, 'History')),
    el('div', {class: 'list'}, histChildren),
  );

  fill('dlBody', between, nowCard, histCard);
}
''';
