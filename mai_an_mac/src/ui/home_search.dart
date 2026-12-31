/// Home's search of the library (`/js/pages/home_search.js`): the results of
/// "Search the library for …", in place of Home's shelves. Soulseek has its
/// own page since 5.3 (`page_search.dart`).
const uiHomeSearchJs = r'''
import {app} from '/js/state.js';
import {$, get, el, mmss, nTracks, fill, btn, empty, item, go, more} from '/js/core.js';
import {rememberSearch} from '/js/suggest.js';
import {openEdit} from '/js/edit.js';

const HS = {q: '', open: false, rows: []};

export async function searchLibrary(q) {
  HS.q = String(q || '').trim();
  HS.open = !!HS.q;
  HS.rows = [];
  $('homeQ').value = HS.q;
  rememberSearch(HS.q);
  if (document.body.dataset.page !== 'home') go('home');
  await load();
}

async function load() {
  const q = HS.q;
  const r = q ? await get('/api/library/search?q=' + encodeURIComponent(q)).catch(() => null) : null;
  if (HS.q !== q) return;
  HS.rows = (r && r.tracks) || [];
  drawHomeSearch(app.S);
}

export function leaveHomeSearch() {
  HS.open = false;
  HS.q = '';
  HS.rows = [];
  $('homeQ').value = '';
  if (app.S) drawHomeSearch(app.S);
}

export function drawHomeSearch(s) {
  $('homeShelves').hidden = HS.open;
  $('homeSearchBody').hidden = !HS.open;
  if (!HS.open) { fill('homeSearchBody'); return; }
  const back = btn('Back to Home', leaveHomeSearch, 'ghost');
  const online = btn('Search Soulseek', () => app.searchOnline(HS.q), 'ghost', 'search');
  if (!s || !s.library || !s.library.known || !HS.rows.length) {
    const known = s && s.library && s.library.known;
    fill('homeSearchBody', el('div', {class: 'card'},
      known ? empty('search', 'Nothing in your library matches', '') : empty('search', 'The library is empty here', 'Connect the phone once so this computer copies its catalogue.'),
      el('div', {class: 'row', style: 'justify-content:center;padding-bottom:12px'}, back, online)));
    return;
  }
  const paths = HS.rows.map(t => t.p);
  fill('homeSearchBody', el('div', {class: 'card'},
    el('div', {class: 'head'},
      el('h2', {}, nTracks(HS.rows.length) + ' in library'),
      el('div', {class: 'right'}, back, online,
        btn('Show in Library', () => app.libSearch(HS.q), 'ghost', 'list'),
        btn('Play all', () => app.playPaths(paths, 0, 'search results'), 'primary', 'play'))),
    el('div', {class: 'list search-local-list'}, HS.rows.map((t, i) =>
      item('', 'note', t.t || t.p.split('/').pop(),
        [t.a, t.al, t.f ? t.f.toUpperCase() : null, t.d ? mmss(t.d) : null].filter(Boolean).join(' · '),
        btn('Play', () => app.playPaths(paths, i, '“' + (t.t || 'Track') + '”'), 'ghost', 'play'),
        more(b => [
          ...app.queueItems([t.p], '“' + (t.t || 'It') + '”'),
          {label: 'Add to playlist…', icon: 'addpl', run: () => app.addToPlaylist(b, [t.p], '“' + (t.t || 'It') + '”')},
          {label: 'Edit…', icon: 'file', run: () => openEdit('song', {ref: t.p})},
        ], 'More for ' + (t.t || 'track')))))));
}

export function initHomeSearch() {
  let timer = null;
  $('homeQ').addEventListener('input', e => {
    if (!HS.open) return;
    clearTimeout(timer);
    HS.q = e.target.value.trim();
    if (!HS.q) { leaveHomeSearch(); return; }
    timer = setTimeout(load, 140);
  });
}
''';
