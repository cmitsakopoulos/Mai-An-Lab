/// Go-anywhere palette (`/js/omni.js`, 4.2.0): ⌘K on any page, or the search
/// field on Home. Finds library tracks, artists, albums, playlists, pages,
/// settings and a few actions. It never searches online: its last rows open
/// Search (in the library) or Settings with the words already typed.
const uiOmniJs = r'''
import {app} from '/js/state.js';
import {el, get, icon, go, mmss} from '/js/core.js';
import {artistArt} from '/js/covers.js';

// Pages and places, with words people might type for them.
const PLACES = [
  ['Home', 'home', 'home', 'start overview listening stats now'],
  ['Library', 'library', 'list', 'songs tracks music collection'],
  ['Recently played', 'library/recent', 'clock', 'history played last'],
  ['Search', 'search', 'search', 'find qobuz deezer soulseek online'],
  ['Playlists', 'playlists', 'addpl', 'lists smart mix'],
  ['Jarvis', 'jarvis', 'spark', 'assistant ai chat ask'],
  ['Sound', 'audio', 'sliders', 'eq equaliser equalizer dsp dynamism punch'],
  ['Metadata', 'library/metadata', 'file', 'tags tagging edit covers artwork musicbrainz'],
  ['To review', 'library/review', 'check', 'review inbox proposals duplicates same song tags disagree conflicts matches'],
  ['Listening', 'home/listening', 'wave', 'stats statistics most played top charts'],
  ['Network', 'devices', 'phone', 'devices household computers phones server online delay'],
  ['Phone health', 'devices/health', 'phone', 'battery storage device'],
  ['Maintenance', 'devices/care', 'wrench', 'backup database upkeep analysis'],
  ['Updates', 'devices/updates', 'up', 'update apk rebuild version install'],
  ['Problem reports', 'devices/reports', 'alert', 'errors bugs crash'],
  ['Activity log', 'devices/activity', 'list', 'log connections'],
  ['Transfers', 'devices/transfers', 'arrow', 'send copy downloads upload sync'],
  ['Settings', 'settings', 'wrench', 'preferences options config'],
];

let box = null, input = null, list = null, rows = [], sel = 0, seq = 0, timer = null, lastFocus = null;

export const omniOpen = () => !!box;

const fold = s => String(s || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();

function row(kind, ic, label, sub, run) { return {kind, ic, label, sub, run}; }

function places(q) {
  const f = fold(q);
  if (!f) return PLACES.slice(0, 8).map(([l, r, ic]) => row('Go to', ic, l, null, () => go(r)));
  return PLACES.filter(([l, , , k]) => fold(l + ' ' + k).includes(f)).slice(0, 5).map(([l, r, ic]) => row('Go to', ic, l, null, () => go(r)));
}

function playlists(q) {
  const L = app.S && app.S.library;
  if (!L || !L.known || !q) return [];
  const f = fold(q);
  return (L.playlists || []).filter(p => !p.deleting && fold(p.name).includes(f)).slice(0, 4)
    .map(p => row('Playlist', p.smart ? 'spark' : 'addpl', p.name, (p.count || 0) + ' songs', () => go('playlists/' + p.id)));
}

async function music(q, n) {
  if (!q || !(app.S && app.S.library && app.S.library.known)) return [];
  const r = await get('/api/library/search?q=' + encodeURIComponent(q)).catch(() => null);
  if (n !== seq) return null;
  const tracks = (r && r.tracks) || [];
  const f = fold(q);
  const artists = [...new Set(tracks.map(t => t.a).filter(a => a && fold(a).includes(f)))].slice(0, 3);
  const albums = [...new Map(tracks.filter(t => t.al && fold(t.al).includes(f)).map(t => [t.al, t])).values()].slice(0, 3);
  const canPlay = app.canDo && app.canDo('play_paths');
  return [
    ...artists.map(a => ({...row('Artist', 'user', a, 'Show in Library', () => app.setFilter('artist', a)), art: a})),
    ...albums.map(t => row('Album', 'disc', t.al, t.a || '', () => app.setFilter('album', t.al))),
    ...tracks.slice(0, 6).map(t => row('Song', 'note', t.t || t.p.split('/').pop(),
      [t.a, t.al, t.d ? mmss(t.d) : null].filter(Boolean).join(' · '),
      canPlay ? () => app.playPaths([t.p], 0, '“' + (t.t || 'Track') + '”') : () => app.libSearch(t.t || q))),
  ];
}

function tail(q) {
  if (!q) return [];
  return [
    row('Search', 'search', 'Search the library for “' + q + '”', 'Online sources are picked on the Search page', () => app.searchOnline(q, 'local')),
    row('Settings', 'wrench', 'Find “' + q + '” in Settings', null, () => {
      go('settings');
      setTimeout(() => { const s = document.getElementById('setQ'); if (s) { s.value = q; s.dispatchEvent(new Event('input')); } }, 60);
    }),
  ];
}

function draw() {
  const kids = [];
  let last = null;
  rows.forEach((r, i) => {
    if (r.kind !== last) { kids.push(el('div', {class: 'omni-group'}, r.kind === 'Go to' ? 'Pages' : r.kind + (['Song', 'Artist', 'Album', 'Playlist'].includes(r.kind) ? 's' : ''))); last = r.kind; }
    kids.push(el('button', {class: 'omni-row' + (i === sel ? ' on' : ''), role: 'option', 'aria-selected': String(i === sel), id: 'omni-' + i,
      onmousemove: () => { if (sel !== i) { sel = i; paintSel(); } }, onclick: () => pick(i)},
      r.art ? artistArt(r.art, {lazy: false}) : icon(r.ic), el('span', {class: 'grow ell'}, r.label), r.sub ? el('small', {class: 'ell'}, r.sub) : null));
  });
  if (!rows.length) kids.push(el('div', {class: 'omni-none'}, 'Nothing here matches.'));
  list.replaceChildren(...kids);
  input.setAttribute('aria-activedescendant', rows.length ? 'omni-' + sel : '');
}

function paintSel() {
  for (const b of list.querySelectorAll('.omni-row')) {
    const on = b.id === 'omni-' + sel;
    b.classList.toggle('on', on);
    b.setAttribute('aria-selected', String(on));
  }
  const cur = document.getElementById('omni-' + sel);
  if (cur) cur.scrollIntoView({block: 'nearest'});
  input.setAttribute('aria-activedescendant', 'omni-' + sel);
}

async function update() {
  const q = input.value.trim();
  const n = ++seq;
  const quick = [...places(q), ...playlists(q)];
  rows = [...quick, ...tail(q)];
  sel = 0;
  draw();
  const found = await music(q, n);
  if (found == null || n !== seq || !box) return;
  // Music first when it matched: that is usually what was typed.
  rows = q ? [...found, ...playlists(q), ...places(q), ...tail(q)] : rows;
  sel = 0;
  draw();
}

function pick(i) {
  const r = rows[i];
  if (!r) return;
  closeOmni();
  r.run();
}

export function openOmni(text = '') {
  if (box) { input.focus(); return; }
  lastFocus = document.activeElement;
  input = el('input', {type: 'search', placeholder: 'Search your library, or jump to a page or setting…', 'aria-label': 'Go anywhere',
    role: 'combobox', 'aria-expanded': 'true', 'aria-controls': 'omniList', autocomplete: 'off', spellcheck: 'false'});
  list = el('div', {class: 'omni-list', id: 'omniList', role: 'listbox'});
  const panel = el('div', {class: 'omni', role: 'dialog', 'aria-modal': 'true', 'aria-label': 'Go anywhere'},
    el('div', {class: 'omni-in'}, icon('search'), input, el('kbd', {}, 'esc')),
    list,
    el('div', {class: 'omni-foot'}, el('span', {}, el('kbd', {}, '↑'), el('kbd', {}, '↓'), ' move'), el('span', {}, el('kbd', {}, '↵'), ' open'), el('span', {class: 'grow'}), el('span', {}, 'Only this computer and the phone: nothing goes online')));
  box = el('div', {class: 'omni-scrim', onclick: e => { if (e.target === box) closeOmni(); }}, panel);
  document.body.append(box);
  input.value = text;
  input.addEventListener('input', () => { clearTimeout(timer); timer = setTimeout(update, 90); });
  input.addEventListener('keydown', e => {
    if (e.key === 'ArrowDown') { e.preventDefault(); if (rows.length) { sel = (sel + 1) % rows.length; paintSel(); } }
    else if (e.key === 'ArrowUp') { e.preventDefault(); if (rows.length) { sel = (sel - 1 + rows.length) % rows.length; paintSel(); } }
    else if (e.key === 'Enter') { e.preventDefault(); clearTimeout(timer); pick(sel); }
    else if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeOmni(true); }
  });
  update();
  input.focus();
  const end = input.value.length; input.setSelectionRange(end, end);
}

export function closeOmni(refocus) {
  if (!box) return;
  clearTimeout(timer);
  seq++;
  box.remove();
  box = input = list = null;
  rows = [];
  if (refocus && lastFocus && lastFocus.isConnected) lastFocus.focus();
}
''';
