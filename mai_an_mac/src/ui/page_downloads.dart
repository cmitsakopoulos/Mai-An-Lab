/// Downloads page module (`/js/pages/downloads.js`): Now (household jobs +
/// phone's live queue when connected) and History (household-wide synced
/// download records, grouped by day, works with the phone away — C6).
const uiPageDownloadsJs = r'''
import {app} from '/js/state.js';
import {
  $, el, fill, badge, btn, empty, item, more, notify, post, progressItem,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmAction} from '/js/components.js';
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
  const ok = await confirmAction({
    title: 'Clear download history?',
    body: 'This removes every entry from every device in the household.',
    confirmLabel: 'Clear',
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
  const ok = await confirmAction({
    title: 'Remove from history?',
    body: `Remove “${rec.title}” from every device in the household?`,
    confirmLabel: 'Remove',
    danger: true,
  });
  if (!ok) return;
  try {
    await post('/api/downloads/history/remove', {id: rec.id});
  } catch (e) {
    notify(e.message || 'Could not remove entry', {kind: 'problem'});
  }
}

async function retryRecord(rec) {
  const src = rec.source || 'qobuz';
  const req = rec.request;
  if (!req || src === 'soulseek') {
    app.searchOnline(rec.title || '', src);
    return;
  }
  const tier = ['hires', 'cd', 'mp3'].includes((rec.tier || '').toLowerCase())
    ? rec.tier.toLowerCase()
    : 'cd';
  const payload = {
    ...req,
    source: src,
    media_type: rec.kind === 'folder' ? 'album' : (rec.kind || 'track'),
    name: rec.title,
    artist: rec.artist || '',
  };
  const here = app.S?.online_here || {};
  const viaMac = (src === 'qobuz' || src === 'deezer') && here.available && here[src];
  if (!viaMac && !rpcCan(app.S, 'downloads.enqueue')) {
    app.searchOnline(rec.title || '', src);
    return;
  }
  try {
    await rpcCall(
      'downloads.enqueue',
      {items: [payload], qualityTier: tier},
      viaMac ? {timeoutMs: 12000, device: 'this'} : {timeoutMs: 12000},
    );
    notify('Queued “' + (rec.title || 'Download') + '” again');
  } catch (e) {
    notify(e.message || 'Could not retry download', {kind: 'problem'});
  }
}

function historyRow(rec) {
  const failed = rec.outcome === 'failed';
  const meta = [
    rec.artist,
    rec.track_count > 1 ? rec.track_count + ' tracks' : null,
    rec.format,
    rec.device_name,
    failed && rec.reason ? rec.reason : null,
  ].filter(Boolean).join(' · ');
  const menuItems = [
    {label: 'Search again', icon: 'search', run: () => app.searchOnline(rec.title || '', rec.source || 'qobuz')},
    {label: 'Remove', icon: 'x', danger: true, run: () => removeRecord(rec)},
  ];
  const acts = [
    badge((rec.source || '').toUpperCase(), failed ? 'bad' : ''),
    failed
      ? btn('Retry', () => retryRecord(rec), 'primary small', 'refresh')
      : (rec.title ? btn('Open', () => app.libSearch(rec.title), 'ghost small') : null),
    more(menuItems, 'More for ' + (rec.title || 'download')),
  ];
  return item(failed ? 'bad' : 'ok', failed ? 'alert' : 'check', rec.title || 'Download', meta, ...acts);
}

export function renderDownloads(s) {
  refreshPhoneQueue(s);
  const history = s?.download_history || [];
  fill('dlActions', history.length ? btn('Clear history', clearHistory, 'ghost small') : null);

  const addressed = addressedJobs();
  const activeAddressed = addressed.filter(addressedActive);
  const localIds = new Set(addressed.map(j => j.jobId));
  const phoneConnected = rpcCan(s, 'downloads.state');
  const phoneJobs = phoneConnected
    ? (phoneDl?.jobs || []).filter(j => !j.isCompanionTransfer && !localIds.has(j.jobId) && (j.state === 'downloading' || j.state === 'queued'))
    : [];

  const nowRows = [];
  for (const job of activeAddressed) nowRows.push(addressedJobRow(job));
  for (const j of phoneJobs) {
    const sub = [j.artist, j.source ? j.source.toUpperCase() : null, j.qualityLabel, j.status, j.detail].filter(Boolean).join(' · ');
    if (j.state === 'downloading') {
      nowRows.push(progressItem('out', 'down', j.title || 'Download', sub, Math.round(j.percent || 0), !j.percent));
    } else {
      nowRows.push(item('', 'down', j.title || 'Download', sub, badge(j.state, '')));
    }
  }

  const nowCard = el('div', {class: 'card'},
    el('div', {class: 'head'}, el('h2', {}, 'Now')),
    !phoneConnected ? el('p', {class: 'small mute', style: 'margin:0 0 10px'}, 'Phone not connected: its live queue isn\'t shown.') : null,
    nowRows.length ? el('div', {class: 'list'}, nowRows) : el('p', {class: 'small mute', style: 'margin:0'}, 'Nothing downloading'),
  );

  const histChildren = [];
  if (!history.length) {
    histChildren.push(empty('down', 'No download history yet', 'Finished and failed downloads from every device in your household appear here.'));
  } else {
    const now = new Date();
    let lastDay = null;
    for (const rec of history) {
      const day = dayLabel(rec.finished_at || rec.started_at || Date.now(), now);
      if (day !== lastDay) {
        lastDay = day;
        histChildren.push(el('div', {class: 'tiny mute', style: 'font-weight:700;text-transform:uppercase;letter-spacing:.05em;padding:12px 4px 4px'}, day));
      }
      histChildren.push(historyRow(rec));
    }
  }
  const histCard = el('div', {class: 'card', style: 'margin-top:16px'},
    el('div', {class: 'head'}, el('h2', {}, 'History')),
    el('div', {class: 'list'}, histChildren),
  );

  fill('dlBody', nowCard, histCard);
}
''';
