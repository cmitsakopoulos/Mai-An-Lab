/// Settings → Library & Files → Backup (`/js/backup.js`, 4.1 step 3.2):
/// where backups go, how often, Back up now, the backups there, and
/// putting one back.
const uiBackupJs = r'''
import {el, fill, badge, btn, post, get, toast, agoMs, size, notice} from '/js/core.js';
import {confirmPrompt, choosePath} from '/js/components.js';

let rev = null, info = null, loading = false, busy = false;
const EVERY = [['off', 'Off'], ['daily', 'Daily'], ['weekly', 'Weekly']];

/// Called with every state: fetches again when a backup changed.
export function renderBackup(s) {
  const b = s.backup || {rev: 0};
  const key = b.rev + ':' + b.running;
  if (key !== rev && !loading) load(key);
}

async function load(key) {
  loading = true;
  try { info = await get('/api/backup'); rev = key; } catch (_) { /* next state */ } finally { loading = false; draw(); }
}

const when = t => new Date(t).toLocaleString([], {dateStyle: 'medium', timeStyle: 'short'});

// What made it: two in the same minute still tell apart.
const made = r => r === 'by hand' ? 'By hand' : r === 'daily' ? 'Daily' : r === 'weekly' ? 'Weekly' : null;

function counts(c) {
  if (!c) return '';
  const p = [];
  if (c.songs != null) p.push(c.songs.toLocaleString() + ' songs');
  if (c.plays != null) p.push(c.plays.toLocaleString() + ' plays');
  if (c.song_revisions != null) p.push(c.song_revisions.toLocaleString() + ' edits');
  return p.join(' · ');
}

function draw() {
  if (!info) return;
  const i = info;
  fill('bkRight', i.running ? badge('Backing up…') : i.every !== 'off' && i.dir ? badge(i.every === 'daily' ? 'Daily' : 'Weekly', 'ok') : null);
  const last = i.last;
  const lastLine = !last ? 'No backup yet.' : last.ok
    ? 'Last backup ' + agoMs(last.at) + (last.size ? ' · ' + size(last.size) : '') + '.'
    : 'The last backup failed ' + agoMs(last.at) + ': ' + last.error;
  const seg = el('div', {class: 'seg', role: 'group', 'aria-label': 'How often'},
    ...EVERY.map(([k, label]) => el('button', {class: i.every === k ? 'on' : '', disabled: !i.dir, onclick: () => set({every: k})}, label)));
  fill('bkBody',
    i.pending ? notice('warn', 'alert',
      el('div', {}, el('b', {}, 'A restore waits for the next start. '), 'Quit Mai An and open it again to put back the backup from ' + when(i.pending.at) + '.'),
      btn('Cancel the restore', cancel, 'ghost')) : null,
    el('div', {class: 'opt', style: 'border-top:0'},
      el('div', {}, el('div', {class: 't'}, 'Where'),
        el('div', {class: 'x mono'}, i.dir || 'Not chosen yet'),
        i.dir && !i.dirThere ? el('div', {class: 'x', style: 'color:var(--warn)'}, 'Not there now (a drive not plugged in?). Backups wait until it is.') : null),
      btn(i.dir ? 'Change…' : 'Choose…', chooseDir, 'ghost')),
    el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, 'Back up on its own'),
        el('div', {class: 'x'}, 'While Mai An runs. The newest ' + i.keep + ' are kept.')),
      seg),
    el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, lastLine),
        el('div', {class: 'x'}, 'The library database (songs, files, edits and their history, plays, suggestions), this computer\'s settings and pairing, and the phone\'s newest backup on this computer. Music files aren\'t copied: they stay where they are.')),
      btn('Back up now', now, 'primary' + (i.running || busy ? ' busy' : ''))),
    i.backups.length ? el('div', {class: 'bk-list'},
      el('b', {class: 'small'}, 'In this folder'),
      ...i.backups.map(b => el('div', {class: 'item'},
        el('div', {class: 't'}, el('b', {}, when(b.at)),
          el('small', {}, [made(b.reason), size(b.size), counts(b.counts), b.phone_state ? 'with the phone\'s backup' : null].filter(Boolean).join(' · '))),
        el('div', {class: 'end'}, btn('Restore…', () => restore(b), 'ghost'))))) : null);
}

async function set(body) {
  const r = await post('/api/backup/settings', body);
  if (r._ok) { info = r; draw(); }
}

async function chooseDir() {
  const dir = await choosePath({title: 'Keep library backups in', start: info.dir, memo: 'backup'});
  if (dir) await set({dir});
}

async function now() {
  if (!info.dir) { await chooseDir(); if (!info.dir) return; }
  busy = true; draw();
  try {
    const r = await post('/api/backup/now', {});
    if (r._ok) toast('Backed up: ' + size(r.size), {tone: 'ok'});
  } finally { busy = false; load(rev); }
}

async function restore(b) {
  const ok = await confirmPrompt({
    title: 'Put back the backup from ' + when(b.at) + '?',
    message: 'At the next start, this computer\'s library database and settings are replaced by the backup\'s: edits, plays and suggestions made since are lost, and the phone\'s songs sync again. What\'s replaced is kept in Mai An\'s state_backups folder. The phone\'s own library isn\'t touched.',
    confirm: 'Restore at next start',
    danger: true,
  });
  if (!ok) return;
  const r = await post('/api/backup/restore', {path: b.path});
  if (r._ok) { toast('Quit Mai An and open it again to finish'); load(rev); }
}

async function cancel() {
  const r = await post('/api/backup/cancel_restore', {});
  if (r._ok) load(rev);
}

''';
