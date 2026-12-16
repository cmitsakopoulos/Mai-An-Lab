/// Go-anywhere search (`/js/omni.js`, 4.2.0; inline since 5.1): Home's
/// search field, with its results dropping down under it. ⌘F or / puts the
/// cursor there. Finds library tracks, artists, albums, playlists, pages,
/// settings and a few actions. It never searches online: its last rows open
/// Search (in the library) or Settings with the words already typed.
const uiOmniJs = r'''
import {app} from '/js/state.js';
import {el, get, icon, go, mmss} from '/js/core.js';
import {artistArt} from '/js/covers.js';
import {recentSearches, rememberSearch, forgetSearch, completionFor, matchingRecent, ghostText, recentRow} from '/js/suggest.js';

// Pages and places, with words people might type for them.
const PLACES = [
  ['Home', 'home', 'home', 'start overview listening stats now search'],
  ['Library', 'library', 'list', 'songs tracks music collection'],
  ['Recently played', 'library/recent', 'clock', 'history played last'],
  ['Downloads', 'downloads', 'down', 'downloads queue history qobuz deezer soulseek'],
  ['Playlists', 'library/playlists', 'addpl', 'lists smart mix'],
  ['Tools', 'tools', 'wrench', 'metadata tags review jarvis assistant'],
  ['Jarvis', 'tools/jarvis', 'spark', 'assistant ai chat ask tools'],
  ['Sound', 'audio', 'sliders', 'eq equaliser equalizer dsp dynamism punch'],
  ['Metadata', 'tools/metadata', 'file', 'tags tagging edit covers artwork musicbrainz tools'],
  ['To review', 'tools/review', 'check', 'review inbox proposals duplicates same song tags disagree conflicts matches tools'],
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

let input = null, list = null, rows = [], sel = 0, seq = 0, timer = null, open = false, ghost = null, navigated = false, isEnabled = () => true;

export const omniOpen = () => open;

const fold = s => String(s || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();

function row(kind, ic, label, sub, run, fill) { return {kind, ic, label, sub, run, fill}; }

// Recent searches: picking one puts it in the field and searches it.
function recent(q, n) {
  return matchingRecent(q, recentSearches(), n).map(t => ({...row('Recent', 'clock', t, null, null, t), recent: true}));
}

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
    .map(p => row('Playlist', p.smart ? 'spark' : 'addpl', p.name, (p.count || 0) + ' songs', () => go('library/playlists/' + p.id), p.name));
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
    ...artists.map(a => ({...row('Artist', 'user', a, 'Show in Library', () => app.setFilter('artist', a), a), art: a})),
    ...albums.map(t => row('Album', 'disc', t.al, t.a || '', () => app.setFilter('album', t.al), t.al)),
    ...tracks.slice(0, 6).map(t => row('Song', 'note', t.t || t.p.split('/').pop(),
      [t.a, t.al, t.d ? mmss(t.d) : null].filter(Boolean).join(' · '),
      canPlay ? () => app.playPaths([t.p], 0, '“' + (t.t || 'Track') + '”') : () => app.libSearch(t.t || q), t.t)),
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
    if (r.kind !== last) { kids.push(el('div', {class: 'omni-group'}, r.kind === 'Go to' ? 'Pages' : r.kind === 'Recent' ? 'Recent searches' : r.kind + (['Song', 'Artist', 'Album', 'Playlist'].includes(r.kind) ? 's' : ''))); last = r.kind; }
    if (r.recent) {
      const k = recentRow(r.label, {on: i === sel, id: 'omni-' + i, onPick: () => pick(i), onForget: t => { forgetSearch(t); update(); }});
      k.addEventListener('mousemove', () => { if (sel !== i) { sel = i; paintSel(); } });
      kids.push(k);
      return;
    }
    kids.push(el('button', {class: 'omni-row' + (i === sel ? ' on' : ''), role: 'option', 'aria-selected': String(i === sel), id: 'omni-' + i,
      tabindex: '-1', onmousedown: e => e.preventDefault(),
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

// Enter takes the first result for what is typed; a recent search is
// there for the arrows, Tab or a click.
const firstSel = q => q ? Math.max(0, rows.findIndex(r => !r.recent)) : 0;

async function update() {
  const q = input.value.trim();
  const n = ++seq;
  navigated = false;
  if (ghost) ghost.set(completionFor(input.value, recentSearches()));
  const quick = [...places(q), ...playlists(q)];
  rows = q ? [...recent(q, 3), ...quick, ...tail(q)] : [...recent('', 5), ...quick];
  sel = firstSel(q);
  draw();
  const found = await music(q, n);
  if (found == null || n !== seq || !open) return;
  // Music first when it matched: that is usually what was typed.
  rows = q ? [...recent(q, 3), ...found, ...playlists(q), ...places(q), ...tail(q)] : rows;
  sel = firstSel(q);
  draw();
}

function pick(i) {
  const r = rows[i];
  if (!r) return;
  if (r.recent) { take(r.fill); return; }
  rememberSearch(input.value);
  input.value = '';
  closeOmni();
  input.blur();
  r.run();
}

/// Puts [text] in the field, the cursor at its end, and searches it.
function take(text) {
  input.value = text;
  const end = text.length; input.setSelectionRange(end, end);
  clearTimeout(timer);
  update();
}

function show() {
  if (open || !isEnabled()) return;
  open = true;
  list.hidden = false;
  input.setAttribute('aria-expanded', 'true');
  update();
}

/// Wires Home's search field: its results drop down under it, in place.
export function mountOmni(field, drop, {enabled} = {}) {
  input = field; list = drop;
  if (enabled) isEnabled = enabled;
  ghost = ghostText(input);
  input.addEventListener('focus', () => { if (isEnabled()) show(); });
  input.addEventListener('input', () => {
    if (!isEnabled()) { closeOmni(); return; }
    ghost.set(completionFor(input.value, recentSearches()));
    if (!open) show();
    clearTimeout(timer); timer = setTimeout(update, 90);
  });
  input.addEventListener('keyup', e => { if (isEnabled() && (e.key === 'ArrowLeft' || e.key === 'Home' || e.key === 'End')) ghost.set(completionFor(input.value, recentSearches())); });
  input.addEventListener('blur', () => setTimeout(() => { if (document.activeElement !== input) closeOmni(); }, 120));
  input.addEventListener('keydown', e => {
    if (!isEnabled()) return;
    if (e.key === 'ArrowDown') { e.preventDefault(); if (!open) show(); else if (rows.length) { sel = (sel + 1) % rows.length; navigated = true; paintSel(); } }
    else if (e.key === 'ArrowUp') { e.preventDefault(); if (rows.length) { sel = (sel - 1 + rows.length) % rows.length; navigated = true; paintSel(); } }
    // Tab: the faint completion, else the words of the row the arrows are on.
    else if (e.key === 'Tab' && !e.shiftKey && open && (ghost.rest || (navigated && rows[sel] && rows[sel].fill))) {
      e.preventDefault();
      if (!ghost.accept()) take(rows[sel].fill);
    }
    else if (e.key === 'ArrowRight' && ghost.rest && input.selectionStart === input.value.length) { e.preventDefault(); ghost.accept(); }
    else if (e.key === 'Enter') { e.preventDefault(); clearTimeout(timer); if (open) pick(sel); else show(); }
    else if (e.key === 'Escape') {
      e.preventDefault(); e.stopPropagation();
      if (input.value) { input.value = ''; input.dispatchEvent(new Event('input', {bubbles: true})); } else { closeOmni(); input.blur(); }
    }
  });
}

/// Puts the cursor in the search field, [text] typed.
export function openOmni(text = '') {
  if (!input) return;
  if (text) input.value = text;
  input.focus();
  const end = input.value.length; input.setSelectionRange(end, end);
  show();
}

export function closeOmni() {
  if (!open) return;
  clearTimeout(timer);
  seq++;
  open = false;
  list.hidden = true;
  list.replaceChildren();
  if (ghost) ghost.set('');
  input.setAttribute('aria-expanded', 'false');
  input.removeAttribute('aria-activedescendant');
  rows = [];
}
''';
