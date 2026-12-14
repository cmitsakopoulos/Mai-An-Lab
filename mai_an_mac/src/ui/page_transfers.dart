/// Transfers & file upload module (`/js/pages/transfers.js`): a Devices tab
/// since 4.2.0.
const uiPageTransfersJs = r'''
import {app} from '/js/state.js';
import {
  $, H, post, el, size, agoMs, qLabel, fill, badge, empty, item, btn, more,
  copyText, movingItems, notify, progressItem, pctOf, notice, linked,
} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {choosePath} from '/js/components.js';
import {revealItem, remote} from '/js/core.js';
import {addressedJobRow, addressedJobs} from '/js/download_jobs.js';

const SENDABLE = ['flac', 'mp3', 'm4a', 'aac', 'wav', 'aif', 'aiff', 'ogg', 'opus', 'wv', 'ape'];  // as the server's sendableAudio, and AUDIO below

let histTab = 'sent';
let dlSubId = null;
let dlSubUnsub = null;
let phoneDownloads = null;
const AUDIO = /\.(flac|mp3|m4a|aac|alac|wav|aiff?|ogg|opus|wv|ape)$/i;
// Drawn only while the Devices page shows its Transfers tab.
const onTx = () => document.body.dataset.page === 'devices' && !document.querySelector('.dev-panel[data-tab="transfers"]').hidden;
const offeredText = u => 'Offering ' + (u.target === 'engine' ? 'Soulseek engine ' : '') + u.version_name + ' (' + u.version_code + ') to the phone';

async function startPhoneDownloadsSub() {
  if (dlSubId || !app.events) return;
  try {
    const res = await rpcCall('downloads.subscribe', {}, {timeoutMs: 8000});
    if (!res || !res.sub) return;
    if (res.state) phoneDownloads = res.state;
    if (!onTx()) {
      rpcCancel(res.sub).catch(() => {});
      return;
    }
    dlSubId = res.sub;
    dlSubUnsub = app.events.onRpcEvent(dlSubId, data => {
      phoneDownloads = data;
      if (onTx()) drawPhoneDownloads();
    });
    drawPhoneDownloads();
  } catch (_) {}
}

export function leaveTransfers() {
  const id = dlSubId;
  dlSubId = null;
  if (dlSubUnsub) { dlSubUnsub(); dlSubUnsub = null; }
  if (id) rpcCancel(id).catch(() => {});
}

async function dlAction(params) {
  try {
    const res = await rpcCall('downloads.action', params, {timeoutMs: 10000});
    if (res && res.state) phoneDownloads = res.state;
    drawPhoneDownloads();
  } catch (e) {
    notify(e.message || 'Download action failed', {kind: 'problem'});
  }
}

async function slskTxAction(params) {
  try {
    const res = await rpcCall('soulseek.transfer_action', params, {timeoutMs: 10000});
    if (res && res.soulseek && phoneDownloads) phoneDownloads.soulseek = res.soulseek;
    drawPhoneDownloads();
  } catch (e) {
    notify(e.message || 'Soulseek action failed', {kind: 'problem'});
  }
}

function drawPhoneDownloads() {
  const card = $('phoneDownloadsCard');
  if (!card) return;
  const addressed = addressedJobs();
  const localIds = new Set(addressed.map(job => job.jobId));
  const canDl = rpcCan(app.S, 'downloads.state');
  card.hidden = !canDl && !addressed.length;
  if (card.hidden) return;
  const d = canDl ? phoneDownloads : null;
  const jobs = (d?.jobs || []).filter(j => !j.isCompanionTransfer && !localIds.has(j.jobId));
  const slsk = d?.soulseek || {};
  const slskTxs = slsk.transfers || [];
  const rows = addressed.map(job => addressedJobRow(job));
  if (canDl && !d) rows.push(empty('down', 'Loading phone downloads…', ''));

  if (slsk.connected || slsk.note) {
    rows.push(notice(slsk.connected ? 'acc' : 'warn', slsk.connected ? 'wave' : 'info',
      el('div', {},
        el('b', {}, slsk.connected ? 'Soulseek is ' + slsk.phase + (slsk.platform === 'iphone' ? (slsk.route === 'companion' ? ' via Mac Companion' : ' on your iPhone') : ' through your phone VPN') : 'Soulseek'),
        slsk.note ? el('div', {class: 'tiny mute'}, slsk.note) : null,
      ),
      slsk.connected ? btn('Go offline', async () => {
        try {
          const next = await rpcCall('soulseek.disconnect', {}, {timeoutMs: 12000});
          phoneDownloads.soulseek = next;
          drawPhoneDownloads();
        } catch (e) { notify(e.message || 'Could not disconnect', {kind: 'problem'}); }
      }, 'danger') : null,
    ));
  }

  for (const j of jobs) {
    const sub = [j.artist, j.source ? j.source.toUpperCase() : null, j.qualityLabel, j.status, j.detail].filter(Boolean).join(' · ');
    if (j.state === 'downloading') {
      rows.push(progressItem('out', 'down', j.title || 'Download', sub, Math.round(j.percent || 0), !j.percent,
        btn('Cancel', () => dlAction({action: 'cancel_current'}), 'ghost danger', 'x')));
    } else {
      const tone = j.state === 'done' ? 'ok' : j.state === 'failed' ? 'bad' : j.state === 'cancelled' ? 'warn' : '';
      const acts = [];
      if (j.state === 'failed' || j.state === 'cancelled') acts.push(btn('Retry', () => dlAction({action: 'retry', id: j.id}), 'ghost', 'refresh'));
      if (j.state === 'queued') acts.push(btn('Remove', () => dlAction({action: 'remove', id: j.id}), 'ghost danger', 'x'));
      rows.push(item(tone, j.state === 'done' ? 'check' : 'down', j.title || 'Download', sub, badge(j.state, tone), ...acts));
    }
  }

  for (const t of slskTxs) {
    const pct = t.size ? Math.round(pctOf(t.bytes || 0, t.size)) : 0;
    const sub = ['Soulseek · ' + t.username, size(t.size), t.queuePosition != null ? 'queue #' + t.queuePosition : null, t.message].filter(Boolean).join(' · ');
    if (t.state === 'transferring') {
      rows.push(progressItem('in', 'down', t.basename || t.filename, sub, pct, !t.size,
        rpcCan(app.S, 'soulseek.transfer_action') ? btn('Cancel', () => slskTxAction({action: 'cancel', id: t.id}), 'ghost danger', 'x') : null));
    } else {
      const tone = t.state === 'completed' ? 'ok' : t.state === 'failed' ? 'bad' : t.state === 'paused' || t.state === 'cancelled' ? 'warn' : '';
      const active = t.state === 'requested' || t.state === 'queuedRemotely' || t.state === 'paused';
      rows.push(item(tone, t.state === 'completed' ? 'check' : 'down', t.basename || t.filename, sub,
        badge(t.state, tone),
        active && rpcCan(app.S, 'soulseek.transfer_action') ? btn('Cancel', () => slskTxAction({action: 'cancel', id: t.id}), 'ghost danger', 'x') : null));
    }
  }

  const slskUploads = slsk.uploads || [];
  for (const u of slskUploads) {
    const pct = u.size ? Math.round(pctOf(u.bytes || 0, u.size)) : 0;
    const fname = (u.filename || '').split(/[\\/]/).pop() || u.filename || 'Upload';
    const sub = ['Soulseek upload → ' + u.username, size(u.size)].filter(Boolean).join(' · ');
    const upDone = u.state === 'completed' || u.state === 'failed' || u.state === 'cancelled';
    const cancelUp = !upDone && rpcCan(app.S, 'soulseek.stay_online')
      ? btn('Cancel', () => slskTxAction({action: 'cancel_upload', id: u.id}), 'ghost danger', 'x') : null;
    if (u.state === 'transferring') {
      rows.push(progressItem('out', 'up', fname, sub, pct, !u.size, cancelUp));
    } else {
      const tone = u.state === 'completed' ? 'ok' : u.state === 'failed' ? 'bad' : u.state === 'cancelled' ? 'warn' : '';
      rows.push(item(tone, u.state === 'completed' ? 'check' : 'up', fname, sub, badge('upload · ' + u.state, tone), cancelUp));
    }
  }

  const hasFinished = jobs.some(j => j.state === 'done' || j.state === 'failed' || j.state === 'cancelled') ||
    rpcCan(app.S, 'soulseek.transfer_action') && slskTxs.some(t => t.state === 'completed' || t.state === 'failed' || t.state === 'cancelled');
  const upsFinished = rpcCan(app.S, 'soulseek.stay_online') &&
    slskUploads.some(u => u.state === 'completed' || u.state === 'failed' || u.state === 'cancelled');
  fill('phoneDownloadsRight',
    hasFinished || upsFinished ? btn('Clear finished', () => {
      if (hasFinished) { dlAction({action: 'clear_finished'}); if (rpcCan(app.S, 'soulseek.transfer_action')) slskTxAction({action: 'clear_finished'}); }
      if (upsFinished) slskTxAction({action: 'clear_finished_uploads'});
    }, 'ghost') : null,
  );
  fill('phoneDownloadsBody', rows.length ? el('div', {class: 'list'}, rows) : empty('down', 'No downloads', 'Downloads queued from Search appear here live.'));
}

export function renderTransfers(s) {
  if (rpcCan(s, 'downloads.subscribe') && !dlSubId) startPhoneDownloadsSub();
  else if (!rpcCan(s, 'downloads.subscribe') && dlSubId) leaveTransfers();
  drawPhoneDownloads();
  const live = app.live;
  for (const b of $('quality').children) b.classList.toggle('on', b.dataset.q === s.quality);
  $('recvDir').textContent = s.receive_dir;
  $('openFolder').hidden = !!s.headless || remote;
  const rows = movingItems(s).filter(Boolean);
  for (const t of s.pending) {
    const p = s.streaming[t.id];
    if (p && !p.done) continue;
    rows.push(item('out', p && p.done ? 'check' : 'clock', t.title, [t.artist, qLabel(t.quality), size(t.size), t.conversion_note].filter(Boolean).join(' · '),
      p && p.done ? badge('Downloaded, confirming', 'ok') : badge(linked(s) ? 'Offered on the phone' : live ? 'Next check' : s.wake && s.wake.waking ? 'Waking the phone' : 'Goes when the phone is back'),
      more([{label: 'Don\'t send', icon: 'x', danger: true, run: () => post('/api/remove', {id: t.id})}], 'More for ' + t.title)));
  }
  fill('moving', rows.length ? el('div', {class: 'list'}, rows) : empty('send', 'Nothing in flight', 'Drop tracks above to send them; they wait here until the phone takes them.'));
  fill('queueRight', s.pending.length ? el('span', {class: 'small mute'}, s.pending.length + ' waiting' + (live ? '' : ' for the phone')) : null, s.prep ? btn('Cancel', () => post('/api/cancel-send'), 'ghost danger') : null, s.pending.length ? btn('Clear all', () => post('/api/clear-queue'), 'ghost danger') : null);
  for (const b of $('histTabs').children) b.classList.toggle('on', b.dataset.h === histTab);
  let list = [];
  if (histTab === 'sent') list = s.sent.map(r => item('ok', 'up', r.title || 'Track', [r.artist, qLabel(r.quality), size(r.size), 'to ' + r.to, agoMs(r.at)].filter(Boolean).join(' · ')));
  const fileMenu = (path, name) => more([revealItem(() => post('/api/reveal', {path})), {label: 'Copy path', icon: 'list', run: () => copyText(path, 'Path copied')}], 'More for ' + name);
  if (histTab === 'received') list = s.received.map(r => item('in', 'down', r.name, [r.from, size(r.size), agoMs(r.at)].join(' · '), fileMenu(r.path, r.name)));
  if (histTab === 'backups') list = s.backups.map(b => item('', 'box', 'Library backup', [b.name, size(b.size), agoMs(b.at)].join(' · '), fileMenu(b.path, b.name)));
  const none = {sent: ['Nothing sent yet', 'Tracks the phone confirms show here.'], received: ['Nothing received yet', 'On the phone, long-press a track → Send to the computer.'], backups: ['No backups', 'The phone uploads them from Companion & Sync → Send Backup to the computer.']}[histTab];
  fill('history', list.length ? el('div', {class: 'list'}, list) : empty(null, none[0], none[1]));
}

export async function handleFiles(files) {
  files = [...files].filter(f => f.size > 0);
  const apks = files.filter(f => /\.apk$/i.test(f.name)), audio = files.filter(f => AUDIO.test(f.name));
  if (apks.length) app.showPage('devices/updates');
  for (const apk of apks.slice(0, 2)) {
    const r = await fetch('/api/update/upload?name=' + encodeURIComponent(apk.name), {method: 'POST', headers: H, body: apk});
    const j = await r.json().catch(() => ({}));
    notify(j.update ? offeredText(j.update) : (j.error || 'Could not read the APK'), {kind: j.update ? 'confirm' : 'problem'});
  }
  if (!audio.length) { if (!apks.length && files.length) notify('Not audio or an APK'); return; }
  app.showPage('devices/transfers');
  const paths = [], drop = $('drop'), was = drop.innerHTML;
  try {
    for (let i = 0; i < audio.length; i++) {
      drop.textContent = 'Reading ' + (i + 1) + ' of ' + audio.length + ' · ' + audio[i].name;
      const r = await fetch('/api/upload?name=' + encodeURIComponent(audio[i].name), {method: 'POST', headers: H, body: audio[i]});
      const j = await r.json();
      if (j.path) paths.push(j.path);
    }
    await post('/api/send', {paths, quality: app.S ? app.S.quality : 'aac_vbr_max', dsp: $('dsp').checked});
    notify('Preparing ' + paths.length + ' track' + (paths.length === 1 ? '' : 's') + ' for the phone');
  } finally { drop.innerHTML = was; }
}

export function initTransfers() {
  $('histTabs').addEventListener('click', e => { const h = e.target.dataset && e.target.dataset.h; if (h) { histTab = h; if (app.S) renderTransfers(app.S); } });
  $('quality').addEventListener('click', e => { const q = e.target.dataset && e.target.dataset.q; if (q) { post('/api/quality', {quality: q}); for (const b of $('quality').children) b.classList.toggle('on', b === e.target); } });
  $('openFolder').addEventListener('click', () => post('/api/open-folder'));
  $('changeDir').addEventListener('click', async () => {
    const path = await choosePath({title: 'Save tracks from the phone in', start: app.S && app.S.receive_dir, memo: 'receive'});
    if (path) await post('/api/choose-receive-dir', {path});
  });
  $('drop').addEventListener('click', async () => {
    const paths = await choosePath({title: 'Send to the phone', files: true, multiple: true, ext: SENDABLE, confirm: 'Send', memo: 'send'});
    if (!paths) return;
    const r = await post('/api/choose-send', {paths, quality: app.S ? app.S.quality : null, dsp: $('dsp').checked});
    if (r.queued) notify('Preparing ' + r.queued + ' track' + (r.queued === 1 ? '' : 's'));
  });
  $('file').addEventListener('change', e => { handleFiles(e.target.files); e.target.value = ''; });
}
''';
