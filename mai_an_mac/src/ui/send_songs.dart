/// Songs sent to the phone by hand (`/js/send.js`): chosen here, or dropped
/// anywhere on the page. What moves, and what moved, is on the Downloads
/// page, as on the phone (5.3; the Transfers page until then).
const uiSendSongsJs = r'''
import {app} from '/js/state.js';
import {$, H, post, notify} from '/js/core.js';
import {choosePath} from '/js/components.js';

const SENDABLE = ['flac', 'mp3', 'm4a', 'aac', 'wav', 'aif', 'aiff', 'ogg', 'opus', 'wv', 'ape'];  // as the server's sendableAudio, and AUDIO below
const AUDIO = /\.(flac|mp3|m4a|aac|alac|wav|aiff?|ogg|opus|wv|ape)$/i;
const offeredText = u => 'Offering ' + (u.target === 'engine' ? 'Soulseek engine ' : '') + u.version_name + ' (' + u.version_code + ') to the phone';

/// Dropped files on their way into the Companion: `{done, total, name}`.
let reading = null;
const nSongs = n => n.toLocaleString() + (n === 1 ? ' song' : ' songs');
let heard = null;
export const readingFiles = () => reading;
/// [fn] runs whenever that changes: the Downloads page draws again.
export const onReading = fn => { heard = fn; };
const read = r => { reading = r; if (heard) heard(); };

export async function handleFiles(files) {
  files = [...files].filter(f => f.size > 0);
  const apks = files.filter(f => /\.apk$/i.test(f.name)), audio = files.filter(f => AUDIO.test(f.name));
  if (apks.length) app.showPage('tools/updates');
  for (const apk of apks.slice(0, 2)) {
    const r = await fetch('/api/update/upload?name=' + encodeURIComponent(apk.name), {method: 'POST', headers: H, body: apk});
    const j = await r.json().catch(() => ({}));
    notify(j.update ? offeredText(j.update) : (j.error || 'Could not read the APK'), {kind: j.update ? 'confirm' : 'problem'});
  }
  if (!audio.length) { if (!apks.length && files.length) notify('Not audio or an APK'); return; }
  app.showPage('downloads');
  const paths = [];
  try {
    for (let i = 0; i < audio.length; i++) {
      read({done: i, total: audio.length, name: audio[i].name});
      const r = await fetch('/api/upload?name=' + encodeURIComponent(audio[i].name), {method: 'POST', headers: H, body: audio[i]});
      const j = await r.json().catch(() => ({}));
      if (j.path) paths.push(j.path);
    }
  } finally { read(null); }
  const lost = audio.length - paths.length;
  if (lost) notify(nSongs(lost) + ' could not be read', {kind: 'problem'});
  if (!paths.length) return;
  const r = await post('/api/send', {paths, quality: app.S ? app.S.quality : 'aac_vbr_max'});
  if (r._ok) notify('Preparing ' + nSongs(paths.length) + ' for the phone');
}

export async function sendSongs() {
  const paths = await choosePath({title: 'Send to the phone', files: true, multiple: true, ext: SENDABLE, confirm: 'Send', memo: 'send'});
  if (!paths) return;
  const r = await post('/api/choose-send', {paths, quality: app.S ? app.S.quality : null});
  if (r.queued) notify('Preparing ' + nSongs(r.queued) + ' for the phone');
}

export function initSend() {
  $('file').addEventListener('change', e => { handleFiles(e.target.files); e.target.value = ''; });
}
''';
