/// Transfers & file upload module (`/js/pages/transfers.js`): a Devices tab
/// since 4.2.0.
const uiPageTransfersJs = r'''
import {app} from '/js/state.js';
import {
  $, H, post, el, size, agoMs, qLabel, fill, badge, empty, item, btn, more,
  copyText, movingItems, notify, linked, revealItem, remote,
} from '/js/core.js';
import {choosePath} from '/js/components.js';

const SENDABLE = ['flac', 'mp3', 'm4a', 'aac', 'wav', 'aif', 'aiff', 'ogg', 'opus', 'wv', 'ape'];  // as the server's sendableAudio, and AUDIO below

let histTab = 'sent';
const AUDIO = /\.(flac|mp3|m4a|aac|alac|wav|aiff?|ogg|opus|wv|ape)$/i;
const offeredText = u => 'Offering ' + (u.target === 'engine' ? 'Soulseek engine ' : '') + u.version_name + ' (' + u.version_code + ') to the phone';

export function renderTransfers(s) {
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
  const none = {sent: ['Nothing sent yet', 'Tracks the phone confirms show here.'], received: ['Nothing received yet', 'On the phone, long-press a track → Send to the computer.'], backups: ['No backups', 'The phone uploads them from Hub → Devices & Sync → Send Backup to the computer.']}[histTab];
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
