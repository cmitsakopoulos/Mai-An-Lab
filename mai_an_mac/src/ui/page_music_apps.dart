/// Settings → Music apps (`/js/music_apps.js`): lets other music apps play
/// this library over Subsonic, each with a password of its own.
const uiMusicAppsJs = r'''
import {$, el, fill, badge, btn, post, get, notify, sw, copyText} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';

let rev = null, info = null, loading = false, fresh = null;

/// Called with every state: fetches again when an app was added or used.
export function renderMusicApps(s) {
  const m = s.music_apps || {on: false, rev: 0};
  const key = m.on + ':' + m.rev;
  if (key !== rev && !loading) load(key);
}

async function load(key) {
  loading = true;
  try { info = await get('/api/music-apps'); rev = key; } catch (_) { /* next state tries again */ } finally { loading = false; draw(); }
}

const when = iso => { const t = Date.parse(iso); return isNaN(t) ? '' : new Date(t).toLocaleDateString([], {month: 'short', day: 'numeric'}); };

const line = (name, value, copied) => el('div', {class: 'row', style: 'gap:10px;padding:5px 0'},
  el('div', {class: 'small mute', style: 'width:84px'}, name),
  el('div', {class: 'grow mono', style: 'overflow-wrap:anywhere;user-select:all'}, value),
  btn('Copy', () => copyText(value, copied), 'ghost small', 'copy'));

function draw() {
  if (!info) return;
  sw('musicAppsOn', info.on);
  fill('musicAppsRight', info.on ? badge('On', 'ok') : badge('Off'));
  if (!info.on) { fresh = null; fill('musicAppsBody'); return; }
  if (fresh) {
    fill('musicAppsBody',
      el('div', {class: 'small', style: 'font-weight:600;padding:12px 0 4px'}, 'Type this in ' + fresh.name),
      line('Server', info.url || '', 'Address copied'),
      line('User', info.user, 'User copied'),
      line('Password', fresh.password, 'Password copied'),
      el('div', {class: 'tiny mute', style: 'padding:4px 0 10px'}, 'The password is only shown now. Choose Subsonic, OpenSubsonic or Navidrome if the app asks.'),
      btn('Done', () => { fresh = null; draw(); }, ''));
    return;
  }
  const name = el('input', {type: 'text', maxlength: '60', placeholder: 'Its name, such as iPad', 'aria-label': 'Name of the app', class: 'grow'});
  const add = async () => {
    if (!name.value.trim()) { name.focus(); return; }
    const r = await post('/api/music-apps/add', {name: name.value.trim()});
    if (!r._ok) return;
    info = r; fresh = {name: r.added.name, password: r.added.password}; draw();
  };
  name.addEventListener('keydown', e => { if (e.key === 'Enter') add(); });
  fill('musicAppsBody',
    ...info.apps.map(a => el('div', {class: 'row', style: 'gap:8px;padding:6px 0'},
      el('div', {class: 'grow'}, el('div', {}, a.name),
        el('div', {class: 'tiny mute'}, a.seen ? [a.client, 'last used ' + when(a.seen)].filter(Boolean).join(' · ') : 'Not connected yet')),
      btn('Remove', () => remove(a), 'ghost small'))),
    el('div', {class: 'row', style: 'gap:8px;padding:8px 0 4px'}, name, btn('Add app', add, '', 'plus')));
}

async function remove(a) {
  if (!await confirmPrompt({title: 'Remove ' + a.name + '?', message: 'It can\'t play your library any more.', confirm: 'Remove', danger: true})) return;
  const r = await post('/api/music-apps/remove', {id: a.id});
  if (r._ok) { info = r; draw(); notify(a.name + ' is removed'); }
}

async function toggle(e) {
  const on = e.target.checked;
  const r = await post('/api/music-apps', {on});
  if (!r._ok) { e.target.checked = !on; return; }
  info = r; draw();
}

export function initMusicApps() {
  $('musicAppsOn').addEventListener('change', toggle);
}
''';
