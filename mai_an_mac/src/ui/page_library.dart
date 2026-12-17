import 'dart:convert';

import 'package:mai_an_core/formats.dart';

/// Library catalogue page module (`/js/pages/library.js`).
final uiPageLibraryJs =
    'const conversionFormats = ${jsonEncode([
      for (final format in FormatProfile.conversionProfiles) {'wire': format.wire, 'label': format.shortLabel, 'subtitle': format.subtitle},
    ])};\n'
    r'''
import {coverArt, artistArt, mosaic, forgetCover} from '/js/covers.js';
import {app} from '/js/state.js';
import {
  $, get, el, icon, compact, agoMs, dur, mmss, day, nTracks, fill, empty, btn, go,
  openPicker, openMenu, more, popper, getMenuOpen, notify, post, notice,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmAction, confirmPrompt, hasOpenOverlay} from '/js/components.js';
import {openSong} from '/js/song.js';
import {addLocation} from '/js/library_files.js';
import {renderPlaylists} from '/js/pages/playlists.js';
import {addToShared, sendToFriend} from '/js/friends.js';

/// The Library with nothing in it: this computer's own folders first (a
/// server may never see a phone), the phone second.
function libEmptyCard(s, live) {
  const c = s.catalogue || {};
  if (c.busy) return el('div', {class: 'card'}, empty('refresh', 'Reading your music folders…', 'Songs appear here as they are scanned.'));
  const phone = live
    ? live.name + ' is connected: its songs appear here once it has synced. If they never do, update it from the Updates page.'
    : 'Or connect the phone: it shares its library, and you can browse and play it here.';
  return el('div', {class: 'card'},
    empty('folder', 'Nothing in the library yet',
      el('div', {}, 'Add a folder or drive of music on this computer. Its songs join the library, and your other devices can play them from here. ', phone)),
    el('div', {class: 'btns', style: 'justify-content:center;padding:0 0 18px'},
      btn('Add a folder or drive…', () => addLocation(), 'primary', 'folder'),
      c.folders ? btn('Folders and drives', () => go('settings/locations'), 'ghost') : null));
}

/// The line under the title: every song, then where they are.
function libSummary(L) {
  const n = L.songs != null ? L.songs : L.tracks;
  return [
    compact(n) + ' song' + (n === 1 ? '' : 's'),
    L.tracks ? compact(L.tracks) + ' on ' + (L.device || 'the phone') : null,
    L.here ? compact(L.here) + ' on this computer' : null,
    L.plays ? compact(L.plays) + ' plays' : null,
    L.at ? 'synced ' + agoMs(L.at) : null,
  ].filter(Boolean).join(' · ');
}

const LB = {
  view: 'overview', from: null, q: '', sort: 'added', desc: true, artist: null, album: null, genre: null, where: null,
  ov: null, ovKey: '', ovSig: '', ovSort: 'default',
  gq: '', gsort: 'tracks', gdesc: true, gSig: '', gLimit: 240,
  rows: [], total: 0, seconds: 0, key: '', sel: new Set(), anchor: null, cursor: null, groups: {}, groupsAt: 0,
};
let libReq = 0, ovReq = 0, grpReq = 0;

const GROUP_SORTS = [
  {v: 'tracks', label: 'Most tracks', desc: true},
  {v: 'name', label: 'Name (A–Z)', desc: false},
  {v: 'seconds', label: 'Longest', desc: true},
  {v: 'plays', label: 'Most played', desc: true},
  {v: 'year', label: 'Year', desc: true, albumOnly: true},
];
const OV_SORTS = [
  {v: 'default', label: 'Collection'},
  {v: 'count', label: 'Most items'},
  {v: 'seconds', label: 'Longest runtime'},
  {v: 'name', label: 'Name (A–Z)'},
];

// The Where filter (2.10): which copies a song has.
const WHERE = [
  {v: 'mac_only', label: 'Missing from the phone', icon: 'mac'},
  {v: 'phone_only', label: 'Only on the phone', icon: 'phone'},
  {v: 'lossless', label: 'Lossless', icon: 'wave'},
  {v: 'stale', label: 'Tags waiting to be written', icon: 'file'},
];

// How the table can be sorted, from the Sort menu (the column headers sort
// too). `desc` is each one's natural direction; picking the active one
// again reverses it.
const SORTS = [
  {v: 'played', label: 'Recently played', desc: true},
  {v: 'added', label: 'Recently added', desc: true},
  {v: 'title', label: 'Title (A–Z)', desc: false},
  {v: 'artist', label: 'Artist (A–Z)', desc: false},
  {v: 'album', label: 'Album (A–Z)', desc: false},
  {v: 'genre', label: 'Genre (A–Z)', desc: false},
  {v: 'year', label: 'Year', desc: true},
  {v: 'time', label: 'Length', desc: true},
  {v: 'format', label: 'Format', desc: false},
  {v: 'quality', label: 'Where it is', desc: true},
];

function fmtBitrate(br) {
  const n = Number(br) || 0;
  if (n <= 0) return '';
  return (n >= 10000 ? Math.round(n / 1000) : n) + 'k';
}

let libSub = '';
const LIB_VIEWS = new Set(['overview', 'tracks', 'albums', 'artists', 'genres', 'playlists']);

function switchLibView(v, opts = {}) {
  LB.view = libSub = app.sub = v;
  LB.from = opts.from || null;
  if (opts.clearFilters) {
    LB.artist = LB.album = LB.genre = LB.where = null;
    LB.q = '';
    if ($('libQ')) $('libQ').value = '';
  }
  history.replaceState(null, '', '#library/' + v);
  LB.rows = []; LB.sel.clear(); LB.anchor = LB.cursor = null;
  if (app.S) renderLibrary(app.S);
}

function libStat(text, cls) {
  return el('span', {class: 'lib-stat' + (cls ? ' ' + cls : '')}, text);
}

function libTile({art, title, sub, stats, badgeText, onOpen, onPlay, index = 0, anim = true}) {
  const artWrap = el('div', {class: 'lib-tile-art'},
    art,
    badgeText ? el('span', {class: 'lib-tile-badge'}, badgeText) : null,
    onPlay ? el('button', {
      type: 'button',
      class: 'lib-tile-play',
      title: 'Play ' + title,
      'aria-label': 'Play ' + title,
      onclick: e => { e.stopPropagation(); onPlay(); },
    }, icon('play')) : null);
  const body = el('div', {class: 'lib-tile-body'},
    el('div', {},
      el('div', {class: 'lib-tile-head'},
        el('div', {class: 'lib-tile-title ell'}, title),
        el('span', {class: 'tiny mute', style: 'flex:none'}, '→')),
      sub ? el('div', {class: 'lib-tile-sub ell'}, sub) : null),
    el('div', {class: 'lib-stats'}, ...(stats || []).filter(Boolean)));
  const card = el('div', {
    class: 'lib-tile' + (anim ? ' anim' : ''),
    tabindex: '0',
    role: 'button',
    onclick: onOpen,
    onkeydown: e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onOpen(); } },
  }, artWrap, body);
  card.style.setProperty('--i', String(index));
  return card;
}

async function fetchOverview(cacheKey) {
  const rId = ++ovReq;
  const d = await get('/api/library/groups?by=overview').catch(() => null);
  if (rId !== ovReq || !d || !d.overview) return;
  LB.ov = d.overview;
  LB.ovKey = cacheKey;
  if (LB.view === 'overview' && app.S) renderOverview(app.S);
}

function renderOverview(s) {
  const L = s.library, cat = s.catalogue || {};
  const cacheKey = [L.at, L.rev, L.tracks, L.plays, L.playlists.length, cat.rev].join('|');
  if (LB.ovKey !== cacheKey) fetchOverview(cacheKey);

  const ov = LB.ov || {
    tracks: {count: L.tracks || 0, seconds: 0, plays: L.plays || 0, lossless_pct: 0, covers: []},
    genres: {count: 0, seconds: 0, top: [], covers: []},
    albums: {count: 0, seconds: 0, covers: []},
    artists: {count: 0, seconds: 0, plays: 0, covers: []},
    playlists: {count: L.playlists ? L.playlists.length : 0, smart: 0, tracks: 0, seconds: 0},
  };
  const plCovers = (L.playlists || []).flatMap(p => (p.art || []).map(a => a.p)).filter(Boolean).slice(0, 4);
  const items = [
    {
      id: 'tracks', title: 'Tracks',
      sub: ov.tracks.lossless_pct ? ov.tracks.lossless_pct + '% lossless catalogue' : 'Every song across devices',
      count: ov.tracks.count || 0, seconds: ov.tracks.seconds || 0,
      covers: ov.tracks.covers || [], glyph: 'note', color: '#FF9F0A',
      stats: [
        libStat(compact(ov.tracks.count || 0) + ' songs', 'acc'),
        ov.tracks.seconds ? libStat(dur(ov.tracks.seconds)) : null,
        ov.tracks.lossless_pct ? libStat(ov.tracks.lossless_pct + '% lossless', 'ok') : null,
      ],
      onPlay: app.canDo('play_paths') && (ov.tracks.count || 0) ? () => playGroup('q', '', 'Library') : null,
    },
    {
      id: 'genres', title: 'Genres',
      sub: ov.genres.top && ov.genres.top.length ? ov.genres.top.join(' · ') : 'Browse collections by genre',
      count: ov.genres.count || 0, seconds: ov.genres.seconds || 0,
      covers: ov.genres.covers || [], glyph: 'spark', color: '#5E5CE6',
      stats: [
        libStat(compact(ov.genres.count || 0) + ' genres', 'acc'),
        ov.genres.top && ov.genres.top[0] ? libStat(ov.genres.top[0]) : null,
      ],
    },
    {
      id: 'albums', title: 'Albums',
      sub: 'Records, EPs & compilations',
      count: ov.albums.count || 0, seconds: ov.albums.seconds || 0,
      covers: ov.albums.covers || [], glyph: 'disc', color: '#0A84FF',
      stats: [
        libStat(compact(ov.albums.count || 0) + ' albums', 'acc'),
        ov.albums.seconds ? libStat(dur(ov.albums.seconds)) : null,
      ],
    },
    {
      id: 'artists', title: 'Artists',
      sub: 'Bands, composers & performers',
      count: ov.artists.count || 0, seconds: ov.artists.seconds || 0,
      covers: ov.artists.covers || [], glyph: 'user', color: '#30D158',
      stats: [
        libStat(compact(ov.artists.count || 0) + ' artists', 'acc'),
        ov.artists.plays ? libStat(compact(ov.artists.plays) + ' plays') : null,
      ],
    },
    {
      id: 'playlists', title: 'Playlists',
      sub: L.known
        ? ((ov.playlists.smart ? ov.playlists.smart + ' smart · ' : '') + (L.pending ? L.pending + ' pending' : 'Synced with phone'))
        : 'Connect phone to edit playlists',
      count: ov.playlists.count || 0, seconds: ov.playlists.seconds || 0,
      covers: plCovers, glyph: 'list', color: '#FF375F',
      stats: [
        libStat(compact(ov.playlists.count || 0) + ' playlists', 'acc'),
        ov.playlists.tracks ? libStat(compact(ov.playlists.tracks) + ' entries') : null,
        L.pending ? libStat(L.pending + ' waiting', 'ok') : null,
      ],
      badgeText: ov.playlists.smart ? ov.playlists.smart + ' smart' : null,
    },
  ];
  if (LB.ovSort === 'count') items.sort((a, b) => b.count - a.count);
  else if (LB.ovSort === 'seconds') items.sort((a, b) => b.seconds - a.seconds);
  else if (LB.ovSort === 'name') items.sort((a, b) => a.title.localeCompare(b.title));

  const ovPill = $('libOvSort');
  if (ovPill) {
    const sDef = OV_SORTS.find(x => x.v === LB.ovSort) || OV_SORTS[0];
    const lbl = 'Sort: ' + sDef.label;
    if (ovPill.dataset.psig !== lbl) {
      ovPill.dataset.psig = lbl;
      ovPill.replaceChildren(el('span', {class: 'ell'}, lbl), el('span', {class: 'chev'}));
    }
  }
  const sig = JSON.stringify([LB.ovKey, LB.ovSort, app.canDo('play_paths'), ov]);
  if (sig === LB.ovSig) return;
  LB.ovSig = sig;
  const grid = $('libOvGrid');
  if (!grid) return;
  grid.replaceChildren(...items.map((it, idx) => libTile({
    art: mosaic((it.covers || []).map(p => ({p})), {color: it.color, glyph: it.glyph}),
    title: it.title,
    sub: it.sub,
    stats: it.stats,
    badgeText: it.badgeText,
    onOpen: () => switchLibView(it.id),
    onPlay: it.onPlay,
    index: idx,
  })));
}

async function playGroup(filterKey, value, label) {
  if (!app.canDo('play_paths')) return;
  const qs = new URLSearchParams({sort: filterKey === 'album' ? 'album' : 'title', desc: '0', limit: '300'});
  if (filterKey !== 'q' && value) qs.set(filterKey, value);
  const d = await get('/api/library/tracks?' + qs).catch(() => null);
  const paths = d && d.rows ? d.rows.map(r => r.p).filter(Boolean) : [];
  if (!paths.length) { notify('No playable songs in “' + (value || label) + '”'); return; }
  app.playPaths(paths, 0, label || value);
}

async function renderBrowser(s) {
  const L = s.library, kind = LB.view; // 'albums' | 'artists' | 'genres'
  const by = kind.slice(0, -1); // 'album' | 'artist' | 'genre'
  const qEl = $('libGroupQ');
  if (qEl && qEl.value !== LB.gq) qEl.value = LB.gq;
  if (qEl) qEl.placeholder = 'Filter ' + kind + '…';
  if (by !== 'album' && LB.gsort === 'year') { LB.gsort = 'tracks'; LB.gdesc = true; }
  const sp = $('libGroupSort');
  if (sp) {
    const sDef = GROUP_SORTS.find(x => x.v === LB.gsort) || GROUP_SORTS[0];
    const lbl = 'Sort: ' + sDef.label + (LB.gdesc ? ' ↓' : ' ↑');
    if (sp.dataset.psig !== lbl) {
      sp.dataset.psig = lbl;
      sp.replaceChildren(el('span', {class: 'ell'}, lbl), el('span', {class: 'chev'}));
    }
  }
  const rId = ++grpReq;
  const gs = await groups(by).catch(() => []);
  if (rId !== grpReq || LB.view !== kind) return;

  const q = LB.gq.trim().toLowerCase();
  const list = gs.filter(g => !q || String(g.name || '').toLowerCase().includes(q) || String(g.artist || '').toLowerCase().includes(q));
  const dir = LB.gdesc ? -1 : 1;
  list.sort((a, b) => {
    if (LB.gsort === 'name') return dir * String(a.name || '').localeCompare(String(b.name || ''));
    if (LB.gsort === 'seconds') return dir * ((a.seconds || 0) - (b.seconds || 0)) || String(a.name || '').localeCompare(String(b.name || ''));
    if (LB.gsort === 'plays') return dir * ((a.plays || 0) - (b.plays || 0)) || ((b.count || 0) - (a.count || 0));
    if (LB.gsort === 'year') return dir * ((a.year || 0) - (b.year || 0)) || String(a.name || '').localeCompare(String(b.name || ''));
    return dir * ((a.count || 0) - (b.count || 0)) || String(a.name || '').localeCompare(String(b.name || ''));
  });
  const countEl = $('libGroupCount');
  if (countEl) countEl.textContent = compact(list.length) + ' ' + (list.length === 1 ? by : kind);

  const sig = JSON.stringify([kind, LB.gsort, LB.gdesc, LB.gq, LB.gLimit, L.at, L.rev, s.artist_pictures, app.canDo('play_paths'), list.length, list[0] && list[0].name]);
  if (sig === LB.gSig) return;
  LB.gSig = sig;
  const grid = $('libGrid');
  if (!grid) return;
  if (!list.length) {
    grid.replaceChildren(el('div', {class: 'card', style: 'grid-column:1/-1'}, empty(by === 'artist' ? 'user' : by === 'genre' ? 'spark' : 'disc', 'No ' + kind + ' match', 'Clear the filter or sync more music to see ' + kind + ' here.')));
    return;
  }
  const canPlay = app.canDo('play_paths');
  const shown = list.slice(0, LB.gLimit);
  const cards = shown.map((g, idx) => {
    let art;
    if (by === 'album') {
      const covs = (g.covers && g.covers.length) ? g.covers : (g.cover ? [g.cover] : []);
      art = covs.length > 1 ? mosaic(covs.map(p => ({p})), {glyph: 'disc'}) : coverArt(covs[0] || '', {seed: g.name + (g.artist || '')});
    } else if (by === 'artist') {
      art = s.artist_pictures ? artistArt(g.name) : mosaic((g.covers || []).map(p => ({p})), {color: '#30D158', glyph: 'user'});
    } else {
      art = mosaic((g.covers || []).map(p => ({p})), {color: '#5E5CE6', glyph: 'spark'});
    }
    const sub = by === 'album'
      ? (g.artist || 'Various Artists')
      : by === 'artist'
        ? ((g.albums || 0) + ' album' + ((g.albums || 0) === 1 ? '' : 's'))
        : ((g.artists || 0) + ' artist' + ((g.artists || 0) === 1 ? '' : 's'));
    const stats = [
      libStat(nTracks(g.count || 0), 'acc'),
      g.seconds ? libStat(dur(g.seconds)) : null,
      g.plays ? libStat(compact(g.plays) + ' plays') : null,
      by === 'album' && g.year ? libStat(String(g.year)) : null,
    ];
    return libTile({
      art,
      title: g.name,
      sub,
      stats,
      onOpen: () => {
        LB.from = kind;
        LB.view = libSub = app.sub = 'tracks';
        LB.q = ''; if ($('libQ')) $('libQ').value = '';
        LB.artist = by === 'artist' ? g.name : null;
        LB.album = by === 'album' ? g.name : null;
        LB.genre = by === 'genre' ? g.name : null;
        LB.where = null;
        if (by === 'album') { LB.sort = 'album'; LB.desc = false; }
        LB.rows = []; LB.sel.clear();
        history.replaceState(null, '', '#library/tracks');
        renderLibrary(app.S);
      },
      onPlay: canPlay ? () => playGroup(by, g.name, g.name) : null,
      index: idx,
    });
  });
  if (list.length > shown.length) {
    cards.push(el('div', {class: 'lib-tile', style: 'justify-content:center;align-items:center;grid-column:1/-1', onclick: () => { LB.gLimit += 240; renderBrowser(app.S); }},
      btn('Show more (' + compact(list.length - shown.length) + ' remaining)', () => { LB.gLimit += 240; renderBrowser(app.S); }, 'ghost')));
  }
  grid.replaceChildren(...cards);
}

export function renderLibrary(s) {
  const live = app.live;
  const L = s.library;
  // `#library/overview|tracks|albums|artists|genres|playlists[/<id>]`, `#library/recent`.
  let plTarget = null;
  if (app.sub !== libSub) {
    libSub = app.sub;
    if (libSub === 'recent') {
      LB.view = libSub = app.sub = 'tracks';
      LB.from = null;
      LB.sort = 'played'; LB.desc = true;
      LB.q = ''; $('libQ').value = '';
      LB.artist = LB.album = LB.genre = LB.where = null;
      history.replaceState(null, '', '#library/tracks');
      LB.rows = []; LB.sel.clear(); LB.anchor = LB.cursor = null;
    } else if (libSub === 'playlists' || libSub.startsWith('playlists/')) {
      LB.view = 'playlists';
      LB.from = null;
      plTarget = libSub.startsWith('playlists/') ? libSub.slice('playlists/'.length) : '';
      LB.rows = []; LB.sel.clear(); LB.anchor = LB.cursor = null;
    } else if (LIB_VIEWS.has(libSub) && libSub !== LB.view) {
      LB.view = libSub;
      LB.from = null;
      LB.gSig = '';
      LB.rows = []; LB.sel.clear(); LB.anchor = LB.cursor = null;
    }
  }
  for (const b of $('libTabs').children) b.classList.toggle('on', b.dataset.v === LB.view);
  const ov = LB.view === 'overview';
  const br = LB.view === 'albums' || LB.view === 'artists' || LB.view === 'genres';
  const tr = LB.view === 'tracks';
  const pls = LB.view === 'playlists';

  $('libOverview').hidden = !ov || !L.known;
  $('libBrowser').hidden = !br || !L.known;
  $('libMain').hidden = !tr || !L.known;
  if ($('libPlaylists')) $('libPlaylists').hidden = !pls;

  if (pls) {
    fill('libEmpty');
    drawSelbar();
    $('libSub').textContent = L.known ? L.playlists.length + ' playlists · ' + compact(L.tracks) + ' tracks' : 'Playlists synced with your phone.';
    renderPlaylists(s, plTarget);
    return;
  }
  fill('libEmpty', L.known ? null : libEmptyCard(s, live));
  $('libSub').textContent = L.known ? libSummary(L) : 'Add a music folder or drive on this computer, or connect a phone, and your songs appear here.';
  if (!L.known) { drawSelbar(); return; }
  if (ov) { drawSelbar(); renderOverview(s); return; }
  if (br) { drawSelbar(); renderBrowser(s); return; }

  const backBtn = $('libBackBtn');
  if (backBtn) {
    backBtn.hidden = !LB.from;
    if (LB.from) {
      const lbl = LB.from.charAt(0).toUpperCase() + LB.from.slice(1);
      backBtn.replaceChildren(el('span', {}, '← All ' + lbl));
    }
  }
  if ($('libClear')) {
    $('libClear').hidden = !(LB.q || LB.artist || LB.album || LB.genre || LB.where);
  }
  pill($('libArtist'), LB.artist, 'All artists');
  pill($('libAlbum'), LB.album, 'All albums');
  if ($('libArtwork')) $('libArtwork').hidden = LB.view !== 'tracks' || !LB.album || !rpcCan(s, 'meta.apply');
  if ($('libGenre')) pill($('libGenre'), LB.genre, 'All genres');
  const wh = WHERE.find(w => w.v === LB.where);
  pill($('libWhere'), wh && wh.label, 'Anywhere');
  sortPill();
  const cat = s.catalogue || {};
  drawFetch(s);
  const key = [(s.fetch || {}).done, (s.household || {}).busy, LB.view, LB.q, LB.sort, LB.desc, LB.artist, LB.album, LB.genre, LB.where, L.seq, L.rev, L.at, L.plays, cat.rev, s.live && s.live.up].join('|');
  if (key !== LB.key) { LB.key = key; libLoad(false); }
  else paintNowRow();
  drawSelbar();
}

function pill(b, v, none) {
  const sig = String(v || '') + '|' + none;
  if (b.dataset.psig === sig) return;
  b.dataset.psig = sig;
  b.classList.toggle('on', !!v);
  const k = b === $('libArtist') ? 'artist' : b === $('libAlbum') ? 'album' : b === $('libWhere') ? 'where' : 'genre';
  b.replaceChildren(el('span', {class: 'ell'}, v || none), v ? el('span', {class: 'clr', title: 'Show all', onclick: e => { e.stopPropagation(); clearFilter(k); }}, icon('x')) : el('span', {class: 'chev'}));
}

function sortPill() {
  const b = $('libSort'), s = SORTS.find(x => x.v === LB.sort);
  const label = 'Sort: ' + (s ? s.label : LB.sort) + (s && s.desc !== LB.desc ? (LB.desc ? ' ↓' : ' ↑') : '');
  if (b.dataset.psig === label) return;
  b.dataset.psig = label;
  b.replaceChildren(el('span', {class: 'ell'}, label), el('span', {class: 'chev'}));
}

function setSort(v, desc) {
  if (LB.sort === v) LB.desc = !LB.desc; else { LB.sort = v; LB.desc = desc; }
  LB.sel.clear();
  renderLibrary(app.S);
}

function clearFilter(k) { LB[k] = null; if (k === 'artist') LB.album = null; LB.sel.clear(); renderLibrary(app.S); }

/// Search's "Show in Library": the Tracks tab filtered by [q].
export function libSearch(q) {
  LB.view = 'tracks'; LB.q = q || ''; $('libQ').value = LB.q;
  LB.artist = LB.album = LB.genre = LB.where = null;
  LB.rows = []; LB.sel.clear(); LB.anchor = LB.cursor = null;
  if (document.body.dataset.page !== 'library') go('library'); else renderLibrary(app.S);
}

export function setFilter(k, v) {
  LB.view = 'tracks'; LB.q = ''; $('libQ').value = '';
  LB[k] = v; if (k === 'artist') LB.album = null;
  LB.sel.clear();
  if (document.body.dataset.page !== 'library') go('library'); else renderLibrary(app.S);
}

async function libLoad(moreRows) {
  const n = ++libReq;
  const qs = new URLSearchParams({
    q: LB.q, sort: LB.sort, desc: LB.desc ? '1' : '0',
    artist: LB.artist || '', album: LB.album || '', genre: LB.genre || '', where: LB.where || '',
    offset: moreRows ? LB.rows.length : 0, limit: moreRows ? 300 : Math.max(300, Math.min(LB.rows.length, 1000)),
  });
  const d = await get('/api/library/tracks?' + qs).catch(() => null);
  if (n !== libReq || !d) return;
  LB.rows = moreRows ? LB.rows.concat(d.rows) : d.rows;
  LB.total = d.total; LB.seconds = d.seconds;
  const have = new Set(LB.rows.map(r => r.p));
  for (const p of [...LB.sel]) if (!have.has(p)) LB.sel.delete(p);
  // The library's rev moves with any write to the catalogue (a play, a
  // sync round, a device seen), most of which change nothing here: the
  // same rows are not drawn again.
  const sig = JSON.stringify([LB.total, LB.seconds, LB.sort, LB.desc, [...LB.sel], LB.rows]);
  if (sig === LB.sig) { paintNowRow(); return; }
  LB.sig = sig;
  drawLib();
}

function drawLib() {
  const rows = LB.rows;
  // One date column, the one the sort is about: when it was last played, or
  // when it was added.
  const byPlayed = LB.sort === 'played';
  const th = (label, key, cls) => {
    const sortable = !!key;
    const on = sortable && LB.sort === key;
    return el('th', {
      class: (cls || '') + (sortable ? ' sort' : '') + (on ? ' on' + (LB.desc ? ' desc' : '') : ''),
      'aria-sort': on ? (LB.desc ? 'descending' : 'ascending') : null,
      onclick: sortable ? () => { if (LB.sort === key) LB.desc = !LB.desc; else { LB.sort = key; LB.desc = key === 'quality'; } renderLibrary(app.S); } : null,
    }, label);
  };
  const head = el('thead', {}, el('tr', {}, th('#', null, 'i'), th('Title', 'title'), th('Artist', 'artist'), th('Album', 'album'), th('Where', 'quality', 'wh'), th(byPlayed ? 'Played' : 'Added', byPlayed ? 'played' : 'added', 'w'), th('Time', 'time', 'd'), el('th', {class: 'x'})));
  const tb = el('tbody');
  rows.forEach((t, i) => {
    const name = t.t || (t.p || '').split('/').pop();
    const br = fmtBitrate(t.br);
    const lnk = (text, k) => text ? el('span', {class: 'lnk', title: 'Show all by ' + text, onclick: e => { e.stopPropagation(); setFilter(k, text); }}, text) : el('span', {class: 'faint'}, '—');
    // Tags can hold a dozen genres: show the first, count the rest.
    const gs = (t.g || '').split(/\s*[;,/|]\s*/).filter(Boolean);
    const subBits = [gs.length ? gs[0] + (gs.length > 1 ? ' +' + (gs.length - 1) : '') : '', t.y].filter(Boolean).join(' · ');
    const tr = el('tr', {
      'data-i': i,
      class: (LB.sel.has(t.p) ? 'sel' : '') + (t.missing ? ' missing' : '') + (t.mac ? ' maconly' : ''),
      onclick: e => libClick(e, i),
      ondblclick: e => { if (e.target.closest('button,.lnk')) return; e.preventDefault(); libPlayFrom(i); },
      oncontextmenu: e => libContext(e, i),
    },
      el('td', {class: 'i'}, String(i + 1)),
      el('td', {}, el('div', {class: 'tcell'}, coverArt(t.p, {seed: (t.al && t.al !== 'Unknown') ? t.al : name, size: 36, round: 7}),
        el('div', {}, el('b', {class: 'ell'}, name), subBits ? el('small', {class: 'ell', title: gs.length > 1 ? gs.join(', ') : null}, subBits) : null))),
      el('td', {class: 'ell'}, lnk(t.a, 'artist')),
      el('td', {class: 'ell'}, lnk(t.al, 'album')),
      whereCell(t, br),
      byPlayed
        ? el('td', {class: 'mute w tiny', title: t.lp ? new Date(t.lp).toLocaleString() : 'Never played'}, t.lp ? agoMs(t.lp) : 'Never')
        : el('td', {class: 'mute w tiny'}, t.ad ? day(t.ad * 1000) : '—'),
      el('td', {class: 'd'}, t.d ? mmss(t.d) : ''),
      el('td', {class: 'x'}, more(b => rowMenu(b, i), 'Actions for ' + name)));
    tb.append(tr);
  });
  // Rows that are still shown keep their cover box, picture and all, so a
  // redraw does not flash every cover back to its placeholder.
  const was = new Map();
  for (const c of $('libTable').querySelectorAll('.cover[data-pic]')) if (!was.has(c.dataset.pic)) was.set(c.dataset.pic, c);
  for (const c of tb.querySelectorAll('.cover[data-pic]')) {
    const o = was.get(c.dataset.pic);
    if (!o) continue;
    was.delete(c.dataset.pic);
    forgetCover(c);
    c.replaceWith(o);
  }
  fill('libTable', head, tb);
  if (!rows.length) fill('libTable', el('tbody', {}, el('tr', {}, el('td', {colspan: 8}, empty('search', 'No tracks match', 'Try fewer words, or clear filters.')))));
  const left = LB.total - rows.length;
  fill('libMore', left > 0 ? el('div', {class: 'more-row'}, btn('Show ' + Math.min(300, left).toLocaleString() + ' more', () => libLoad(true), 'ghost'), el('span', {class: 'tiny mute'}, left.toLocaleString() + ' not shown')) : null);
  libCount();
  paintNowRow();
}

/// Every copy of the song: `Pixel · AAC`, `Music · FLAC`; greyed when that
/// place isn't here now; a dot when its tags are waiting to be written.
function whereCell(t, br) {
  const w = t.w || (t.f ? [{k: 'phone', n: '', f: t.f, on: true}] : []);
  const say = c => [c.n, c.f].filter(Boolean).join(' · ') || '?';
  const tip = w.map(c => say(c) + (c.k === 'computer' ? ', on another computer' : '') + (c.on ? '' : c.k === 'phone' ? ' (not connected)' : c.k === 'computer' ? ' (not reachable now)' : ' (not here now)') + (c.stale ? ', tags waiting to be written' : '')).join('\n')
    + (br ? '\n' + br : '') + ([t.g, t.y].filter(Boolean).length ? '\n' + [t.g, t.y].filter(Boolean).join(' · ') : '');
  const shown = w.slice(0, 2);
  return el('td', {class: 'wh', title: tip},
    ...shown.map(c => el('span', {class: 'where' + (c.on ? '' : ' off') + (c.ll ? ' ll' : '')}, icon(c.k === 'phone' ? 'phone' : 'mac'),
      shown.length > 1 ? null : el('span', {class: 'ell'}, c.n || ''), el('b', {}, c.f || '?'), c.stale ? el('i', {class: 'stale'}) : null)),
    w.length > shown.length ? el('span', {class: 'tiny mute'}, '+' + (w.length - shown.length)) : null);
}

function libCount() {
  $('libCount').textContent = nTracks(LB.total) + (LB.seconds ? ' · ' + dur(LB.seconds) : '')
    + (LB.sel.size ? ' · ' + LB.sel.size.toLocaleString() + ' selected' : '');
}

export function paintNowRow() {
  const p = app.NP && app.NP.path;
  for (const tr of $('libTable').querySelectorAll('tbody tr[data-i]')) {
    const t = LB.rows[+tr.dataset.i], on = !!p && t && t.p === p;
    if (tr.classList.contains('playing') === on) continue;
    tr.classList.toggle('playing', on);
    const c = tr.firstChild; c.replaceChildren(on ? icon('wave') : String(+tr.dataset.i + 1));
  }
}

function libClick(e, i) {
  if (e.target.closest('button,.lnk')) return;
  const p = LB.rows[i].p;
  if (e.shiftKey && LB.anchor != null) {
    if (!e.metaKey && !e.ctrlKey) LB.sel.clear();
    const [a, b] = [Math.min(LB.anchor, i), Math.max(LB.anchor, i)];
    for (let k = a; k <= b; k++) LB.sel.add(LB.rows[k].p);
    getSelection().removeAllRanges();
  } else if (e.metaKey || e.ctrlKey) { if (LB.sel.has(p)) LB.sel.delete(p); else LB.sel.add(p); LB.anchor = i; }
  // A plain click selects the row (it doesn't toggle it off: a double
  // click to play starts with two of these).
  else { LB.sel.clear(); LB.sel.add(p); LB.anchor = i; }
  LB.cursor = i;
  paintSel();
}

/// Right-click: the row's ⋯ menu at the pointer. A row outside the
/// selection becomes the selection first, as in Finder and Music.
function libContext(e, i) {
  const t = LB.rows[i];
  if (!t || e.target.closest('input,textarea')) return;
  e.preventDefault();
  if (!LB.sel.has(t.p)) { LB.sel.clear(); LB.sel.add(t.p); LB.anchor = LB.cursor = i; paintSel(); }
  const tr = e.currentTarget, b = tr.querySelector('td.x button.more');
  if (b) openMenu(b, rowMenu(b, i), {x: e.clientX, y: e.clientY});
}

/// ↑/↓ move the selection; with ⇧ they extend it from the anchor.
function libStep(d, extend) {
  if (!LB.rows.length) return;
  const from = LB.cursor != null ? LB.cursor : LB.anchor != null ? LB.anchor : d > 0 ? -1 : LB.rows.length;
  const i = Math.max(0, Math.min(LB.rows.length - 1, from + d));
  if (extend && LB.anchor != null) {
    LB.sel.clear();
    const [a, b] = [Math.min(LB.anchor, i), Math.max(LB.anchor, i)];
    for (let k = a; k <= b; k++) LB.sel.add(LB.rows[k].p);
  } else { LB.sel.clear(); LB.sel.add(LB.rows[i].p); LB.anchor = i; }
  LB.cursor = i;
  paintSel();
  const tr = $('libTable').querySelector('tbody tr[data-i="' + i + '"]');
  if (tr) tr.scrollIntoView({block: 'nearest'});
}

function paintSel() {
  for (const tr of $('libTable').querySelectorAll('tbody tr[data-i]')) { const t = LB.rows[+tr.dataset.i]; tr.classList.toggle('sel', !!t && LB.sel.has(t.p)); }
  libCount();
  drawSelbar();
}

const selPhone = () => selPaths().filter(p => !p.startsWith('song:'));
const selPaths = () => { const seen = new Set(); return LB.rows.filter(r => LB.sel.has(r.p) && !r.missing && !seen.has(r.p) && seen.add(r.p)).map(r => r.p); };

/// The bar is for acting on several tracks; one selected track has its row
/// (double-click to play, right-click or ⋯ for the rest).
function drawSelbar() {
  const n = LB.sel.size, show = n > 1 && document.body.dataset.page === 'library';
  $('selbar').classList.toggle('show', show);
  if (!show) return;
  $('selN').textContent = n.toLocaleString() + ' selected';
  const why = app.queueWhy();
  $('selPlay').disabled = !app.canDo('play_paths');
  $('selPlay').title = app.canDo('play_paths') ? 'Play the selection on the phone, in place of its queue' : (why || 'Update Mai An on the phone to play from here');
  for (const id of ['selNext', 'selLast']) { $(id).disabled = !!why; $(id).title = why || ''; }
  if ($('selTags')) {
    const canTag = rpcCan(app.S, 'meta.apply');
    $('selTags').disabled = !canTag;
    $('selTags').title = canTag ? 'Edit track tags on the phone' : 'Connect the phone (live link) to edit tags';
  }
  if ($('selPull')) {
    const canPull = rpcCan(app.S, 'library.send_to_mac');
    $('selPull').disabled = !canPull;
    $('selPull').title = canPull ? 'Download the selected songs this computer does not have from the phone' : 'Connect the phone (live link) to download songs';
  }
  if ($('selDel')) {
    const canDel = rpcCan(app.S, 'library.delete_tracks');
    $('selDel').disabled = !canDel;
    $('selDel').title = canDel ? 'Delete selected audio files from the phone' : 'Connect the phone (live link) to delete tracks';
  }
}

/// Whether this Mac holds a file of the song in [row] (a copy in one of its
/// folders or drives, not only the phone's).
const macHas = row => (row.w || []).some(c => c.k !== 'phone' && c.k !== 'computer');
/// Whether another computer in the household holds a file of it (5.0 D.2).
const awayHas = row => (row.w || []).some(c => c.k === 'computer');
const awayNames = rows => [...new Set(rows.flatMap(r => (r.w || []).filter(c => c.k === 'computer').map(c => c.n)))];

/// "Keep on this computer" (5.0 D.3): marked songs come here on their own
/// when this computer keeps what is marked.
function keepItem(paths, many) {
  const rows = paths.map(p => LB.rows.find(x => x.p === p)).filter(Boolean);
  const on = rows.length && rows.every(r => r.kp);
  const L = (app.S && app.S.layout) || {};
  return {label: on ? 'Stop keeping on this computer' : many ? 'Keep ' + nTracks(rows.length) + ' on this computer' : 'Keep on this computer', icon: on ? 'undo' : 'pin',
    title: L.mode === 'picked' ? 'Marked songs come here on their own' : 'Marked songs come here on their own once Settings → How your library works says What I mark',
    run: async () => {
      const r = await post('/api/library/keep', {paths, on: !on});
      if (!r._ok) return;
      notify(on ? 'No longer kept here' : L.mode === 'picked' ? 'Kept here: ' + (r.missing ? 'it comes when a device that has it is reachable' : 'it is here') : 'Marked. Choose What I mark in Settings → How your library works for marked songs to come on their own');
      libraryChanged();
    }};
}

/// Gets songs here from the other computers that hold them (5.0 D.2).
async function getHere(paths, label) {
  const r = await post('/api/library/get_here', {paths});
  if (!r._ok) return;
  if (!r.queued) { notify('Nothing to get: ' + (r.asked === 1 ? 'it is here already, or no computer holds it' : 'they are here already, or no computer holds them'), {kind: 'problem'}); return; }
  notify('Getting ' + (label || nTracks(r.queued)) + ' from ' + (r.queued === 1 ? 'another computer' : 'the other computers'));
}

/// The line under the filters while songs come from other computers.
function drawFetch(s) {
  const f = s.fetch || {};
  fill('libFetch', f.left ? notice('acc', 'down', 'Getting ' + nTracks(f.left) + ' from the other computers' + (f.current ? ': ' + f.current : '') + '…',
      btn('Stop', () => post('/api/library/get_here/cancel'), 'ghost small'))
    : null);
  // A song that couldn't be got is a notification from the server.
}

/// The paths among [paths] whose song this Mac has no file of: what a
/// download would add.
const missingHere = paths => paths.filter(p => {
  const r = LB.rows.find(x => x.p === p);
  return !(r && macHas(r));
});

async function pullToMac(paths, label) {
  if (!paths || !paths.length) return;
  if (!rpcCan(app.S, 'library.send_to_mac')) {
    notify('Connect the phone (live link) to download songs to this computer', {kind: 'problem'});
    return;
  }
  try {
    const res = await rpcCall('library.send_to_mac', {paths}, {timeoutMs: 20000});
    notify('Downloading ' + (label || nTracks(res.queued || paths.length)) + ' to this computer, from the phone — see Transfers');
  } catch (e) {
    notify(e.message || 'Could not download the songs from the phone', {kind: 'problem'});
  }
}

async function pullAlbumToMac(album, artist) {
  if (!album) return;
  const qs = new URLSearchParams({album, artist: artist || '', limit: '200'});
  const d = await get('/api/library/tracks?' + qs).catch(() => null);
  const rows = (d && d.rows ? d.rows : []).filter(r => r.p);
  if (!rows.length) { notify('No tracks found for that album', {kind: 'problem'}); return; }
  const paths = rows.filter(r => !macHas(r)).map(r => r.p);
  if (!paths.length) { notify('This computer already has every song of “' + album + '”'); return; }
  await pullToMac(paths, 'album “' + album + '” (' + nTracks(paths.length) + ')');
}

/// An album's folder; CD1/Disc 2 subfolders count as the album's folder.
function albumFolder(p) {
  const parts = p.split('/');
  parts.pop();
  if (/^(cd|dis[ck])\s*\d+$/i.test(parts[parts.length - 1] || '')) parts.pop();
  return parts.join('/');
}

/// Opens the cover editor for every phone track of [album]. Albums that
/// share a name (two "Greatest Hits") are told apart by folder: the one
/// [refPath] sits in, or else the biggest.
async function changeAlbumArtwork(album, artist, refPath) {
  if (!album) return;
  const qs = new URLSearchParams({album, artist: artist || '', limit: '500'});
  const d = await get('/api/library/tracks?' + qs).catch(() => null);
  const paths = (d && d.rows ? d.rows : []).map(r => r.p).filter(p => p && !p.startsWith('song:'));
  if (!paths.length) { notify('No phone tracks found for that album', {kind: 'problem'}); return; }
  const groups = new Map();
  for (const p of paths) {
    const f = albumFolder(p);
    if (!groups.has(f)) groups.set(f, []);
    groups.get(f).push(p);
  }
  const pick = (refPath && groups.get(albumFolder(refPath))) || [...groups.values()].sort((a, b) => b.length - a.length)[0];
  app.openTrackTagEditor(pick.slice(0, 200), {artworkOnly: true});
}

async function deleteTracksFromPhone(paths) {
  if (!paths || !paths.length) return;
  if (!rpcCan(app.S, 'library.delete_tracks')) {
    notify('Connect the phone (live link) to delete tracks', {kind: 'problem'});
    return;
  }
  const ok = await confirmAction('library.delete_tracks', {
    vars: {count: String(paths.length)},
    fallback: {
      title: 'Delete ' + nTracks(paths.length) + ' from phone?',
      message: 'Deletes the selected file(s) from the phone where another device holds the very same file; the rest stay. The songs stay in your library, greyed out on the phone.',
      confirm: 'Delete',
      cancel: 'Cancel',
      danger: true,
    },
  });
  if (!ok) return;
  try {
    const res = await rpcCall('library.delete_tracks', {paths}, {timeoutMs: 30000});
    const n = (res.deleted || []).length;
    const errs = res.errors || [];
    notify('Deleted ' + nTracks(n) + ' from phone'
      + (errs.length ? ' — ' + nTracks(errs.length) + ' kept: ' + errs[0].error : ''),
      {tone: errs.length ? 'bad' : 'ok', duration: errs.length ? 9000 : 2800});
    LB.sel.clear();
    LB.key = '';
    if (app.S) renderLibrary(app.S);
  } catch (e) {
    notify(e.message || 'Could not delete tracks', {kind: 'problem'});
  }
}

/// Refreshes the page after songs went.
function libraryChanged() {
  LB.sel.clear();
  LB.key = '';
  if (app.S) renderLibrary(app.S);
}

/// Why songs this computer can’t let go of stay (5.0 D.4), from the
/// `kept` of `/api/library/remove_here`: each says which devices have what.
function whyKept(kept) {
  const names = l => l.length > 2 ? l.slice(0, -1).join(', ') + ' and ' + l[l.length - 1] : l.join(' and ');
  if (kept.length === 1) {
    const k = kept[0];
    if (k.only) return 'This computer has the only copy of it anywhere.';
    const parts = [];
    if (k.other.length) parts.push(names(k.other) + (k.other.length === 1 ? ' has' : ' have') + ' a file of it, but not the same one (another version, or its tags were changed there).');
    if (k.unchecked.length) parts.push(names(k.unchecked) + (k.unchecked.length === 1 ? ' has' : ' have') + ' a file of it that hasn’t been checked yet: try again while ' + (k.unchecked.length === 1 ? 'it is' : 'they are') + ' connected.');
    return 'No other device is known to hold this exact file. ' + parts.join(' ');
  }
  const only = kept.filter(k => k.only).length;
  const unchecked = kept.filter(k => !k.only && k.unchecked.length).length;
  const other = kept.length - only - unchecked;
  return [
    only ? (only === 1 ? 'One' : only) + ' of them: this computer has the only copy anywhere.' : '',
    other ? (other === 1 ? 'One' : other) + ': the other devices have a different file (another version, or tags changed there).' : '',
    unchecked ? (unchecked === 1 ? 'One' : unchecked) + ': another device’s file hasn’t been checked yet; try again while it is connected.' : '',
  ].filter(Boolean).join('\n');
}

/// Remove from this computer, under the last-copy rule (5.0 D.4): a file
/// goes only when another device holds the very same bytes. What can go is
/// asked first; a song that can’t is said, with Delete from library
/// offered instead. The phone's own version of this is Remove from this
/// device.
async function removeFromMac(paths, what) {
  const rows = paths.map(p => LB.rows.find(x => x.p === p)).filter(r => r && macHas(r));
  if (!rows.length) { notify('This computer has no file of ' + what, {kind: 'problem'}); return; }
  const mine = rows.map(r => r.p);
  const c = await post('/api/library/remove_here', {paths: mine, check: true});
  if (!c._ok) return;
  const kept = c.kept || [];
  const stay = new Set(kept.map(k => k.p));
  const go = mine.filter(p => !stay.has(p));
  const one = mine.length === 1, it = one ? 'it' : 'them';
  if (!go.length) {
    const del = await confirmPrompt({
      title: (one ? what : 'They') + ' can’t be removed from this computer',
      message: whyKept(kept) + '\n\nRemoving ' + it + ' here would lose ' + it + '. To be rid of ' + it + ', delete ' + it + ' from your library.',
      confirm: 'Delete from library…',
      cancel: 'Keep',
      danger: true,
    });
    if (del) deleteFromLibrary(mine, what);
    return;
  }
  const ok = await confirmPrompt({
    title: 'Remove ' + (kept.length ? nTracks(go.length) : what) + ' from this computer?',
    message: (go.length === 1
      ? 'The file is deleted from this computer to free space; another device holds the very same file, and the song stays in your library.'
      : 'The files are deleted from this computer to free space; another device holds the very same file of each, and the songs stay in your library.')
      + (kept.length ? '\n\n' + nTracks(kept.length) + (kept.length === 1 ? ' stays' : ' stay') + ' here. ' + whyKept(kept) + '\nTo be rid of ' + (kept.length === 1 ? 'it' : 'those') + ', delete ' + (kept.length === 1 ? 'it' : 'them') + ' from your library.' : ''),
    confirm: 'Remove',
    cancel: 'Cancel',
    danger: true,
  });
  if (!ok) return;
  const r = await post('/api/library/remove_here', {paths: go});
  if (!r._ok) return;
  const late = (r.kept || []).length;
  notify('Removed ' + (r.files === 1 ? '1 file' : r.files + ' files') + ' from this computer'
    + (r.failed.length ? ' — ' + r.failed[0] : late ? ' — ' + nTracks(late) + ' kept: no other device holds the same file now' : ''),
    {tone: r.failed.length || late ? 'bad' : 'ok'});
  libraryChanged();
}

/// Delete from library (4.5): the songs go on every linked device, and the
/// files this Mac holds of them are deleted. Other devices keep their files
/// on disk and stop listing them (their scans pass over them).
async function deleteFromLibrary(paths, what) {
  const here = paths.map(p => LB.rows.find(x => x.p === p)).filter(r => r && macHas(r)).length;
  const one = paths.length === 1;
  const ok = await confirmAction('library.delete_songs', {
    fallback: {
      title: 'Delete ' + what + ' from your library?',
      message: (one
        ? 'The song is deleted from your library on every device you have linked, with its play history and its place in playlists.' + (here ? ' Its file on this computer is deleted too.' : '') + '\n\nFiles of it on other devices stay on disk, but those devices stop listing them, so the song does not come back.'
        : 'The songs are deleted from your library on every device you have linked, with their play history and their place in playlists.' + (here ? ' Their files on this computer are deleted too.' : '') + '\n\nFiles of them on other devices stay on disk, but those devices stop listing them, so the songs do not come back.'),
      confirm: 'Delete',
      cancel: 'Cancel',
      danger: true,
    },
  });
  if (!ok) return;
  const r = await post('/api/library/delete_songs', {paths});
  if (!r._ok) return;
  notify('Deleted ' + nTracks(r.songs) + ' from your library' + (r.failed.length ? ' — ' + r.failed[0] : ''), {kind: r.failed.length ? 'problem' : 'confirm'});
  libraryChanged();
}

export function libPlayFrom(i) {
  const rows = LB.rows.filter(r => !r.missing), paths = rows.map(r => r.p);
  const at = rows.indexOf(LB.rows[i]);
  if (at < 0) return;
  app.playPaths(paths, at, LB.view === 'tracks' && (LB.album || LB.artist) ? '“' + (LB.album || LB.artist) + '”' : null);
}

function convertCopies(button, paths) {
  openPicker(button,{placeholder:'Convert to', items: conversionFormats.map(({wire:format,label,subtitle}) => ({
    label, sub:subtitle, run: async () => {
      const check = await post('/api/library/convert', {paths,format});
      if (!check._ok) return;
      const ok = await confirmPrompt({
        title:'Convert ' + nTracks(check.count) + ' to ' + label + '?',
        message:'Replace the files on this computer after checking each conversion.' +
          (check.last ? ' This removes the only lossless copy of ' + nTracks(check.last) + '.' : ''),
        danger:!!check.last, confirm:'Convert',cancel:'Cancel',
      });
      if (!ok) return;
      const result = await post('/api/library/convert',{paths,format,confirm:true,allowLast:check.lastSongs});
      if (result._ok) notify(result.jobId ? 'Conversion queued in Downloads.' : 'The library changed. Review the copies again.');
    }
  }))});
}

async function convertGroup(button, filters) {
  const paths = [];
  let offset = 0;
  while (true) {
    const query = new URLSearchParams({...filters, offset, limit:300});
    const page = await get('/api/library/tracks?' + query);
    if (!page.rows?.length) break;
    paths.push(...page.rows.filter(macHas).map(row => row.p));
    offset += page.rows.length;
    if (offset >= page.total) break;
  }
  if (paths.length) convertCopies(button, paths);
  else notify('There are no copies to convert on this computer.', {kind:'problem'});
}

function rowMenu(b, i) {
  const t = LB.rows[i];
  const many = LB.sel.has(t.p) && LB.sel.size > 1;
  const paths = many ? selPaths() : [t.p], what = many ? nTracks(paths.length) : '“' + (t.t || 'It') + '”';
  // Songs only this Mac holds: what needs the phone's file is off.
  const onPhone = many ? paths.filter(p => !p.startsWith('song:')) : t.mac ? [] : paths;
  const off = onPhone.length ? null : 'Not on the phone';
  const needHere = missingHere(onPhone);
  const rowsOf = ps => ps.map(p => LB.rows.find(x => x.p === p)).filter(Boolean);
  const hasMac = rowsOf(paths).some(macHas);
  const away = rowsOf(paths).filter(r => !macHas(r) && awayHas(r));
  const names = awayNames(away);
  const mainGenre = !many && t.g ? t.g.split(/[,;/]/)[0].trim() : '';

  return [
    many ? {label: 'Play the selection', icon: 'play', disabled: !app.canDo('play_paths'), run: () => app.playPaths(paths, 0, what)} : app.playFromItem(null, i),
    ...app.queueItems(paths, null),
    '-',
    many ? null : {label: 'Song details…', icon: 'info', run: () => openSong(t.p)},
    many || !app.S?.friends?.can_send ? null : {label: 'Send to a friend…', icon: 'send', run: () => sendToFriend(t.p, what)},
    many || !app.S?.friends?.can_add_shared ? null : {label: 'Add to a friend\'s playlist…', icon: 'addpl', run: () => addToShared(t.p, what)},
    {
      label: 'Playlists',
      icon: 'addpl',
      children: [
        {label: 'Add to playlist…', icon: 'addpl', disabled: !!off, title: off, run: () => app.addToPlaylist(b, onPhone, what)},
        {label: 'New playlist from ' + (many ? 'these' : 'this') + '…', icon: 'plus', disabled: !!off, title: off, run: () => app.newPlaylistPop(b, onPhone)},
        many || t.mac ? null : {label: 'Seed walk playlist…', icon: 'spark', run: () => app.smartPop(b, t)},
      ],
    },
    {
      label: 'Tags & artwork',
      icon: 'file',
      children: [
        {label: many ? 'Edit tags for ' + nTracks(onPhone.length) + '…' : 'Edit tags…', icon: 'file', disabled: !!off || !rpcCan(app.S, 'meta.apply'), title: off, run: () => app.openTrackTagEditor(onPhone)},
        !many && t.al && !t.mac ? {label: 'Change album artwork…', icon: 'disc', disabled: !rpcCan(app.S, 'meta.apply'), run: () => changeAlbumArtwork(t.al, '', t.p)} : null,
        {label: 'Open in Metadata Studio', icon: 'sliders', run: () => go('tools/metadata')},
      ],
    },
    !many ? {
      label: 'Go to & Radio',
      icon: 'search',
      children: [
        t.a ? {label: 'Artist: ' + t.a, icon: 'user', run: () => setFilter('artist', t.a)} : null,
        t.al ? {label: 'Album: ' + t.al, icon: 'disc', run: () => setFilter('album', t.al)} : null,
        mainGenre ? {label: 'Genre: ' + mainGenre, icon: 'spark', run: () => setFilter('genre', mainGenre)} : null,
        '-',
        t.mac ? null : {label: 'Start Radio from this track', icon: 'spark', disabled: !rpcCan(app.S, 'player.start_radio'), run: () => app.startRadio(t.p, t.t || 'track')},
        {label: 'Redownload in Search…', icon: 'search', disabled: !rpcCan(app.S, 'search.online') && !(app.S?.online_here?.available && app.S.online_here.qobuz), run: () => app.searchOnline([t.a, t.t].filter(Boolean).join(' '), 'qobuz')},
      ],
    } : null,
    {
      label: 'Files & Convert',
      icon: 'folder',
      children: [
        keepItem(paths, many),
        away.length ? {label: (many ? 'Get ' + nTracks(away.length) + ' here' : 'Get it here') + (names.length === 1 ? ' from ' + names[0] : ''), icon: 'down', title: 'Copy it from another computer in the household; this one does not have a file of it', run: () => getHere(away.map(r => r.p), many ? null : what)} : null,
        needHere.length ? {label: many ? 'Download ' + nTracks(needHere.length) + ' to this computer' : 'Download to this computer', icon: 'down', disabled: !rpcCan(app.S, 'library.send_to_mac'), title: 'Copy it from the phone; this computer does not have a file of it', run: () => pullToMac(needHere, what)} : null,
        !many && t.al && !t.mac ? {label: 'Download album “' + t.al + '” here', icon: 'folder', disabled: !rpcCan(app.S, 'library.send_to_mac'), run: () => pullAlbumToMac(t.al, t.a)} : null,
        '-',
        hasMac ? {label: 'Convert…', icon: 'file', run: () => convertCopies(b, paths)} : null,
        !many && t.al ? {label: 'Convert album…', icon: 'disc', run: () => convertGroup(b, {album: t.al, artist: t.a})} : null,
        !many && t.a ? {label: 'Convert artist…', icon: 'user', run: () => convertGroup(b, {artist: t.a})} : null,
      ],
    },
    '-',
    {
      label: 'Delete',
      icon: 'trash',
      danger: true,
      children: [
        hasMac ? {label: 'Remove from this computer…', icon: 'trash', title: 'Delete the file from this computer; the song stays in your library', run: () => removeFromMac(paths, what)} : null,
        off ? null : {label: many ? 'Delete ' + nTracks(onPhone.length) + ' from phone…' : 'Delete from phone…', icon: 'trash', danger: true, disabled: !rpcCan(app.S, 'library.delete_tracks'), title: 'Delete the file from the phone; the song stays in your library', run: () => deleteTracksFromPhone(onPhone)},
        '-',
        {label: 'Delete from library…', icon: 'trash', danger: true, title: 'Remove the song on every linked device', run: () => deleteFromLibrary(paths, what)},
      ],
    },
  ];
}

async function groups(by) {
  const at = app.S ? app.S.library.at : 0;
  if (LB.groupsAt !== at) { LB.groups = {}; LB.groupsAt = at; }
  if (!LB.groups[by]) LB.groups[by] = (await get('/api/library/groups?by=' + by)).groups;
  return LB.groups[by];
}

export function initLibrary() {
  popper($('libArtist'), async b => {
    const gs = await groups('artist');
    openPicker(b, {
      placeholder: 'Find an artist', empty: 'No artist by that name',
      top: [{label: 'All artists', icon: 'user', on: !LB.artist, run: () => clearFilter('artist')}],
      items: gs.map(g => ({label: g.name, sub: g.count, on: g.name === LB.artist, run: () => setFilter('artist', g.name)})),
    });
  });
  popper($('libAlbum'), async b => {
    let gs = await groups('album');
    if (LB.artist) { const mine = gs.filter(g => g.artist === LB.artist); if (mine.length) gs = mine; }
    openPicker(b, {
      placeholder: 'Find an album', empty: 'No album by that name',
      top: [{label: LB.artist ? 'Every album by ' + LB.artist : 'All albums', icon: 'disc', on: !LB.album, run: () => clearFilter('album')}],
      items: gs.map(g => ({label: g.name, find: g.artist, sub: LB.artist ? g.count : g.artist, on: g.name === LB.album, run: () => { const a = LB.artist; setFilter('album', g.name); LB.artist = a; renderLibrary(app.S); }})),
    });
  });
  if ($('libGenre')) {
    popper($('libGenre'), async b => {
      const gs = await groups('genre');
      openPicker(b, {
        placeholder: 'Find a genre', empty: 'No genres synced yet',
        top: [{label: 'All genres', icon: 'spark', on: !LB.genre, run: () => clearFilter('genre')}],
        items: gs.map(g => ({label: g.name, sub: g.count, on: g.name === LB.genre, run: () => setFilter('genre', g.name)})),
      });
    });
  }
  popper($('libSort'), b => openPicker(b, {
    placeholder: 'Sort by', empty: 'No such sort',
    items: SORTS.map(x => ({label: x.label, icon: LB.sort === x.v ? (LB.desc ? 'down' : 'up') : null, on: LB.sort === x.v, run: () => setSort(x.v, x.desc)})),
  }));
  popper($('libWhere'), b => openPicker(b, {
    placeholder: 'Find', empty: 'Nothing by that name',
    top: [{label: 'Anywhere', icon: 'folder', on: !LB.where, run: () => clearFilter('where')}],
    items: WHERE.map(w => ({label: w.label, icon: w.icon, on: LB.where === w.v, run: () => { LB.where = w.v; LB.sel.clear(); renderLibrary(app.S); }})),
  }));
  let libT, libGT;
  if ($('libOvSort')) {
    popper($('libOvSort'), b => openPicker(b, {
      placeholder: 'Sort collection tiles', empty: 'No such sort',
      items: OV_SORTS.map(x => ({label: x.label, on: LB.ovSort === x.v, run: () => { LB.ovSort = x.v; if (app.S) renderOverview(app.S); }})),
    }));
  }
  if ($('libGroupSort')) {
    popper($('libGroupSort'), b => openPicker(b, {
      placeholder: 'Sort ' + LB.view, empty: 'No such sort',
      items: GROUP_SORTS.filter(x => !x.albumOnly || LB.view === 'albums').map(x => ({
        label: x.label, icon: LB.gsort === x.v ? (LB.gdesc ? 'down' : 'up') : null, on: LB.gsort === x.v,
        run: () => { if (LB.gsort === x.v) LB.gdesc = !LB.gdesc; else { LB.gsort = x.v; LB.gdesc = x.desc; } LB.gLimit = 240; if (app.S) renderBrowser(app.S); },
      })),
    }));
  }
  if ($('libGroupQ')) {
    $('libGroupQ').addEventListener('input', e => {
      clearTimeout(libGT);
      libGT = setTimeout(() => { LB.gq = e.target.value; LB.gLimit = 240; if (app.S) renderBrowser(app.S); }, 150);
    });
  }
  if ($('libBackBtn')) {
    $('libBackBtn').addEventListener('click', () => {
      const dest = LB.from || 'overview';
      switchLibView(dest, {clearFilters: true});
    });
  }
  $('libQ').addEventListener('input', e => { clearTimeout(libT); libT = setTimeout(() => { LB.q = e.target.value; LB.sel.clear(); if (app.S) renderLibrary(app.S); }, 180); });
  $('libTabs').addEventListener('click', e => {
    const t = e.target.closest('[data-v]'), v = t && t.dataset.v;
    if (!v || (v === LB.view && !(v === 'playlists' && app.sub.startsWith('playlists/')))) return;
    LB.gq = ''; if ($('libGroupQ')) $('libGroupQ').value = '';
    LB.gLimit = 240; LB.gSig = '';
    switchLibView(v);
  });
  if ($('libArtwork')) $('libArtwork').addEventListener('click', () => changeAlbumArtwork(LB.album, LB.artist));
  if ($('libClear')) {
    $('libClear').addEventListener('click', () => {
      LB.q = '';
      $('libQ').value = '';
      LB.artist = null;
      LB.album = null;
      LB.genre = null;
      LB.where = null;
      LB.sel.clear();
      if (app.S) renderLibrary(app.S);
    });
  }
  $('selX').addEventListener('click', () => { LB.sel.clear(); paintSel(); });
  $('selPlay').addEventListener('click', () => { const p = selPaths(); app.playPaths(p, 0, nTracks(p.length)); });
  $('selNext').addEventListener('click', () => app.enqueue('queue_next', selPaths()));
  $('selLast').addEventListener('click', () => app.enqueue('queue_last', selPaths()));
  popper($('selPl'), b => app.addToPlaylist(b, selPhone()));
  if ($('selTags')) $('selTags').addEventListener('click', () => app.openTrackTagEditor(selPhone()));
  if ($('selPull')) $('selPull').addEventListener('click', () => pullToMac(missingHere(selPhone())));
  if ($('selDel')) $('selDel').addEventListener('click', () => deleteTracksFromPhone(selPhone()));
  document.addEventListener('keydown', e => {
    if (document.body.dataset.page !== 'library' || LB.view !== 'tracks' || getMenuOpen() || app.qdOpen || hasOpenOverlay()) return;
    if (e.target.closest && e.target.closest('input,textarea,[contenteditable]')) return;
    if ((e.metaKey || e.ctrlKey) && e.key === 'a') { e.preventDefault(); for (const r of LB.rows) LB.sel.add(r.p); paintSel(); }
    else if (e.key === 'Escape' && LB.sel.size) { LB.sel.clear(); LB.cursor = null; paintSel(); }
    else if ((e.key === 'ArrowDown' || e.key === 'ArrowUp') && !e.metaKey && !e.ctrlKey && !e.altKey) {
      e.preventDefault(); libStep(e.key === 'ArrowDown' ? 1 : -1, e.shiftKey);
    }
    else if (e.key === 'Enter' && LB.sel.size) { const i = LB.rows.findIndex(r => LB.sel.has(r.p)); if (i >= 0) libPlayFrom(i); }
  });
}
''';
