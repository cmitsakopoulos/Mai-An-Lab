/// Metadata (`/js/pages/metadata.js`): the automatic lookup and what it found,
/// the songs and albums with their Edit (`/js/edit.js`) beside them, and the
/// lyrics.
const uiPageMetadataJs = r'''
import {app} from '/js/state.js';
import {
  $, el, icon, fill, badge, btn, empty, notice, notify, nTracks, pctOf, getMenuOpen,
  get, post, compact, mmss, agoMs, pillMenu, setPill, pick,
} from '/js/core.js';
import {confirmPrompt, openSheet, hasOpenOverlay} from '/js/components.js';
import {coverArt, coverUrl, placeholder, forgetAllCovers} from '/js/covers.js';
import {editForm, fieldName} from '/js/edit.js';
import {canPlay} from '/js/macplayer.js';
import {morphKids} from '/js/morph.js';

const refreshBtn = run => Object.assign(btn('', run, 'ghost icon', 'refresh'), {title: 'Refresh'});
const MT_SORTS = [['artist', 'Artist'], ['album', 'Album'], ['title', 'Title'], ['year', 'Year'], ['recent', 'Recently added'], ['missing', 'Missing tags first']];
const ML_SORTS = [['artist', 'Artist'], ['title', 'Title'], ['album', 'Album'], ['recent', 'Recently added']];
const sortName = (list, v) => (list.find(x => x[0] === v) || list[0])[1];
function mtFilters() {
  const c = (MT.data && MT.data.counts) || {};
  return [['all', 'All', c.songs], ['missing_genre', 'No genre', c.missingGenre], ['missing_year', 'No year', c.missingYear], ['stale', 'Tags waiting', c.stale]];
}
function mlFilters() {
  const c = (ML.data && ML.data.counts) || {};
  return [['all', 'All', null], ['no_lyrics', 'Missing', c.lyricsMissing], ['plain_lyrics', 'Plain', c.lyricsPlain], ['synced_lyrics', 'Synced', c.lyricsSynced], ['instrumental', 'Instrumental', c.lyricsInstrumental]];
}
function filterLabel(list, k) {
  const f = list.find(x => x[0] === k) || list[0];
  return 'Show: ' + f[1] + (f[0] !== 'all' && f[2] != null ? ' · ' + compact(f[2]) : '');
}

const MB = {view: 'tracks'}; // 'tracks' | 'lyrics'

const MT = {
  mode: 'albums', // 'albums' | 'tracks'
  filter: 'all', // 'all' | 'missing_genre' | 'missing_year' | 'stale'
  sort: 'artist',
  q: '',
  offset: 0,
  limit: 80,
  data: null,
  loading: false,
  error: null,
  revKey: '',
  selIds: new Set(),
  anchorIdx: null,
  activeKey: null, // album key or String(song.id)
  drillTrackId: null, // inside album mode, optional single track drill-down
};

let mtSearchTimer = null;
let activeForm = null; // the Edit beside the list
let activeTrackSave = null;
let inspReq = 0;
const SAVE_KEY = /mac/i.test(navigator.platform || '') ? '⌘S' : 'Ctrl+S';

function renderTracksStudio(s) {
  const c = s && s.catalogue ? s.catalogue.rev : 0;
  const l = s && s.library ? s.library.rev : 0;
  const revKey = c + '|' + l;
  if ((!MT.data && !MT.loading && !MT.error) || (MT.data && MT.revKey !== revKey && !MT.loading)) {
    MT.revKey = revKey;
    loadMetaSongs({silent: !!MT.data});
    return;
  }
  const ae = document.activeElement;
  if (ae && $('metaBody').contains(ae) && /INPUT|SELECT|TEXTAREA/.test(ae.tagName)) {
    return;
  }
  if (!$('metaBody').children.length || !$('metaTrackRows')) drawTracksStudio();
}

async function loadMetaSongs({silent = false} = {}) {
  if (MT.loading) return;
  MT.loading = true;
  MT.error = null;
  if (!silent && !MT.data) {
    cleanupInspectors();
    fill('metaBody', el('div', {class: 'card'}, empty('disc', 'Loading catalogue metadata…', 'Reading songs, albums, file tag states, and lyrics status.')));
  }
  try {
    const qs = new URLSearchParams({
      mode: MT.mode,
      filter: MT.filter,
      sort: MT.sort,
      q: MT.q,
      offset: String(MT.offset),
      limit: String(MT.limit),
    });
    MT.data = await get('/api/meta/songs?' + qs);
  } catch (e) {
    MT.error = e.message || 'Could not load catalogue metadata';
  } finally {
    MT.loading = false;
    if (onMeta() && MB.view === 'tracks') drawTracksStudio();
  }
}

function setTracksFilter(f) {
  if (MT.filter === f) return;
  MT.filter = f;
  MT.offset = 0;
  MT.selIds.clear();
  MT.drillTrackId = null;
  loadMetaSongs({silent: true});
}

function setTracksMode(mode) {
  if (MT.mode === mode) return;
  MT.mode = mode;
  MT.offset = 0;
  MT.selIds.clear();
  MT.activeKey = null;
  MT.drillTrackId = null;
  loadMetaSongs({silent: true});
}

// ── Filling in what songs lack, by itself (5.3) ──

const MF = {data: null, timer: 0, busy: null};
const FACT = {isrc: 'ISRC', mb_recording: 'MusicBrainz ID', year: 'year', track_no: 'track number', genre: 'genre'};

export async function loadFacts(body) {
  clearTimeout(MF.timer);
  MF.timer = 0;
  // A press waits for the look under way; a look needn't start twice.
  while (MF.busy) { if (!body) return null; await MF.busy; }
  let r = null;
  MF.busy = post('/api/facts', body || {}).catch(() => null); // the page says so itself when the app is gone
  r = await MF.busy;
  MF.busy = null;
  if (r && r._ok) MF.data = r;
  drawFacts();
  clearTimeout(MF.timer);
  if (onMeta() && MB.view === 'tracks' && !document.hidden) MF.timer = setTimeout(() => loadFacts(), MF.data && factsBusy(MF.data) ? 4000 : 30000);
  return r;
}

/// On its way, or about to be: worth looking at often.
const factsBusy = d => d.on && !d.by && (d.state === 'covers' || d.state === 'working' || (d.state === 'idle' && d.waiting > 0));

/// "about 40 minutes" for [n] songs to look up.
export function lookupTime(n) {
  const min = n / 10;
  return min < 50 ? 'about ' + Math.max(5, Math.ceil(min / 5) * 5) + ' minutes'
    : min < 90 ? 'about an hour' : 'about ' + Math.round(min / 60) + ' hours';
}

/// What it is doing right now: [mark (a CSS class), words].
export function factsNow(d) {
  if (d.by) return d.on ? ['on', d.by + ' does this for all your devices'] : ['', 'Switched off on ' + d.by];
  if (!d.on) return ['', 'Off. Nothing is looked up, and nothing changes'];
  if (d.state === 'covers') return ['spin', 'First reading the covers in your files' + (d.read > 1 ? ': ' + compact(d.read) + ' so far' : '')];
  if (d.state === 'review') return ['busy', 'The first ' + compact(d.looked) + ' songs are done. Paused until you say to go on'];
  if (d.state === 'waiting') return ['wait', 'The services are busy or out of reach. It tries again by itself'];
  if (d.state === 'mains') return ['wait', 'Goes on when this computer is plugged in. New songs are looked up right away'];
  if (d.state === 'working') return ['spin', d.now ? 'Just checked ' + d.now : 'Looking songs up'];
  if (d.waiting > 0) return ['spin', 'Starts in a moment'];
  return ['on', 'All songs checked. New ones are looked up as they arrive'];
}

/// Who looks songs up: whichever fits, this computer or another device. Only
/// where there is a choice.
function factsWho(d) {
  const w = d.who;
  if (!w || w.devices.length < 2 || !(d.on || d.by)) return null;
  const name = x => x.uid === w.self ? 'This computer' : x.name;
  const at = w.devices.find(x => x.uid === w.pick);
  return pillMenu('Looked up by: ' + (at ? name(at) : 'Automatic'), () => {
    const now = MF.data.who;
    return [[null, 'Automatic'], ...now.devices.map(x => [x.uid, name(x)])]
      .map(([uid, label]) => pick(label, (now.pick || null) === uid, () => loadFacts({who: uid})));
  }, {id: 'factsWho', aria: 'Which device looks songs up'});
}

/// A mark that turns while it works, else a dot in the state's colour.
export const factsMark = cls => cls === 'spin' ? el('span', {class: 'facts-spin'}) : el('span', {class: 'dot' + (cls ? ' ' + cls : '')});

/// How far it is: [n] of [of].
export function factsBar(n, of, label) {
  const i = el('i', {});
  i.style.width = (of ? Math.min(100, Math.max(n ? 1 : 0, n / of * 100)) : 0) + '%';
  return el('div', {class: 'bar', role: 'progressbar', 'aria-valuemin': 0, 'aria-valuemax': of, 'aria-valuenow': n, 'aria-label': label}, i);
}

function drawFacts() {
  const slot = $('metaFacts');
  if (!slot) return;
  const d = MF.data;
  if (MB.view !== 'tracks' || !d) { slot.replaceChildren(); return; }
  const found = foundText(d), [mark, words] = factsNow(d), here = d.on && !d.by;
  const checked = Math.max(0, d.songs - d.waiting);
  const sw = el('input', {type: 'checkbox', checked: d.on, disabled: !!d.by, 'aria-label': 'Fill in missing details', onchange: e => loadFacts({on: e.target.checked})});
  morphKids(slot, el('div', {class: 'card facts'},
    el('div', {class: 'facts-top'},
      factsMark(mark),
      el('div', {class: 'facts-t'},
        el('b', {}, 'Fill in missing details'),
        el('div', {class: 'small mute ell', title: words}, words)),
      found ? btn('See what was found', openFacts, 'ghost') : null,
      here && d.state === 'review' ? btn('Keep going', () => loadFacts({go: true}), 'primary') : null,
      factsWho(d),
      el('label', {class: 'switch', title: d.by ? 'Switch it on or off on ' + d.by : 'Looks songs up on MusicBrainz, Deezer and iTunes by name, and fills in what is missing when they agree. Covers and artist pictures come from Deezer and the Cover Art Archive, artists\' genres and countries from MusicBrainz. Music files are not changed.'}, sw, el('span', {}))),
    here && d.songs ? factsBar(checked, d.songs, 'Songs checked') : null,
    here && d.songs ? el('div', {class: 'facts-sum small'},
      el('span', {}, compact(checked) + ' of ' + compact(d.songs) + ' songs checked' + (d.waiting && d.state !== 'waiting' && d.state !== 'mains' ? ' · ' + lookupTime(d.waiting) + (d.state === 'review' ? ' for the rest' : ' left') : '')),
      el('span', {class: 'mute'}, found ? 'Found: ' + found : checked && d.looked ? 'Nothing found yet' : '')) : null,
    here && d.left ? el('div', {class: 'small mute'}, coversWait(d)) : null));
}

/// Covers that wait for a device whose own files may have them.
export function coversWait(d) {
  const who = (d.leftTo || []).join(' and ');
  return plural(d.left, 'cover') + (d.left === 1 ? ' waits' : ' wait') + ' for ' + who + ': its files may already have them. Open Mai An there once';
}

const plural = (n, one) => compact(n) + ' ' + one + (n === 1 ? '' : 's');
/// "12 songs, 3 covers, 1 artist picture, 4 artists", or '' for nothing. Songs
/// that got only an ID, which nobody sees, count when there is nothing else.
export function foundText(d) {
  const seen = [d.filled ? plural(d.filled, 'song') : '', d.covers ? plural(d.covers, 'cover') : '',
    d.pictures ? plural(d.pictures, 'artist picture') : '',
    d.artists ? 'genre or country of ' + plural(d.artists, 'artist') : ''].filter(Boolean).join(', ');
  return seen || (d.ids ? 'only IDs, for ' + plural(d.ids, 'song') : '');
}

/// A picture the library keeps, by its key.
function thumb(key, round) {
  return el('img', {src: coverUrl(key), alt: '', loading: 'lazy', width: 48, height: 48, style: 'object-fit:cover;flex:none;border-radius:' + (round ? '50%' : '6px')});
}

/// "A, B and 12 more": the first of [names].
const someOf = names => names.slice(0, 2).join(', ') + (names.length > 2 ? ' and ' + compact(names.length - 2) + ' more' : '');

export function openFacts() {
  const line = f => Object.entries(f.fields || {}).map(([k, v]) => (FACT[k] || k) + (k === 'mb_recording' ? '' : ' ' + v)).join(' · ');
  const undone = async (body, msg) => {
    const r = await loadFacts(body);
    if (!r || !r._ok) return;
    notify(msg);
    forgetAllCovers();
    MT.songCache.clear();
    draw();
  };
  const sheet = openSheet({
    title: 'Found for your library',
    subtitle: 'Only what was missing was filled in. Details and genres need two sources that agree; a cover or picture needs one exact match. All of it is kept in the library, not in your music files. What you undo stays empty.',
    onClose: () => loadMetaSongs({silent: true}),
  });
  // The parts that are open: they start closed, and stay as they are when
  // something is undone.
  const open = new Set();
  const part = (name, title, sub, rows) => {
    const body = el('div', {class: 'found-rows'});
    const fillIn = () => { if (!body.childNodes.length) body.append(...rows().filter(Boolean)); };
    if (open.has(name)) fillIn();
    return el('details', {class: 'found', open: open.has(name), ontoggle: e => {
      if (e.target !== e.currentTarget) return;
      if (e.target.open) { open.add(name); fillIn(); } else open.delete(name);
    }}, el('summary', {}, el('span', {class: 't'}, el('b', {}, title), el('small', {class: 'mute ell'}, sub))), body);
  };
  const undoBtn = (uid, of) => el('div', {class: 'end'}, btn('Undo', () => undone({undo: uid, of}, 'Undone'), 'ghost small', 'undo'));
  // Asks first, then undoes everything, all of one kind, or these songs.
  const undoMany = async (body, what) => {
    const ok = await confirmPrompt({
      title: body.undoAll === true ? 'Undo everything filled in?' : 'Undo all of these?',
      message: 'What was found goes (' + what + ') and isn’t looked up again. Anything you picked or typed yourself stays.',
      confirm: 'Undo all', danger: true,
    });
    if (ok) await undone(body, body.undoAll === true ? 'Everything filled in was taken back' : 'Undone: ' + what);
  };
  const undoGroup = (n, text, body, what) => n > 1
    ? el('div', {class: 'btns', style: 'justify-content:flex-end'}, btn('Undo ' + text, () => undoMany(body, what), 'ghost small danger', 'undo')) : null;
  const draw = () => {
    const d = MF.data || {}, all = d.recent || [], art = d.art || [], artists = d.artistFacts || [];
    const seen = f => ['year', 'track_no', 'genre'].some(k => k in (f.fields || {}));
    const rows = all.filter(seen), ids = all.filter(f => !seen(f));
    const any = all.length || art.length || artists.length;
    const song = named => f => el('div', {class: 'item'},
      el('div', {class: 't'}, el('b', {}, (named ? [f.artist, f.title] : [f.title]).filter(Boolean).join(' – ')),
        el('small', {}, line(f) + (f.picked ? ' · picked by you' : '')), el('small', {class: 'mute'}, agoMs(f.at * 1000))),
      undoBtn(f.uid, 'songs'));
    const by = new Map();
    for (const f of rows) by.set(f.artist, [...(by.get(f.artist) || []), f]);
    const pictures = [d.covers ? plural(d.covers, 'cover') : '', d.pictures ? plural(d.pictures, 'artist picture') : ''].filter(Boolean).join(' and ');
    const people = 'genre or country of ' + plural(Math.max(d.artists || 0, artists.length), 'artist');
    const songs = 'details of ' + plural(Math.max(d.filled || 0, rows.length), 'song');
    const big = t => t[0].toUpperCase() + t.slice(1);
    const newest = (shown, of) => of > shown ? el('div', {class: 'tiny mute'}, 'The newest ' + compact(shown) + ' of ' + compact(of) + ' are listed.') : null;
    const top = sheet.bodyEl.scrollTop;
    sheet.setBody(any ? [
      art.length ? part('pictures', pictures, someOf(art.map(a => a.title || a.artist)), () => [
        ...art.map(a => el('div', {class: 'item'}, thumb(a.hash, !a.title),
          el('div', {class: 't'}, el('b', {}, a.title || a.artist), el('small', {}, a.title ? a.artist : 'Artist')),
          undoBtn(a.uid, 'pictures'))),
        newest(art.length, (d.covers || 0) + (d.pictures || 0)),
        undoGroup(art.length, 'all pictures', {undoAll: 'pictures'}, pictures),
      ]) : null,
      artists.length ? part('artists', big(people), someOf(artists.map(a => a.artist)), () => [
        ...artists.map(a => el('div', {class: 'item'},
          el('div', {class: 't'}, el('b', {}, a.artist), el('small', {}, [...(a.genres || []), a.country].filter(Boolean).join(', '))),
          undoBtn(a.uid, 'artists'))),
        newest(artists.length, d.artists || 0),
        undoGroup(artists.length, 'all artists', {undoAll: 'artists'}, people),
      ]) : null,
      rows.length ? part('songs', big(songs), someOf([...by.keys()]), () => [
        // Those of one artist together; what a person picked stays, unless
        // they undo that one itself.
        ...[...by].map(([artist, of]) => {
          if (of.length === 1) return song(true)(of[0]);
          const own = of.filter(f => !f.picked).map(f => f.uid);
          return part('songs of ' + artist, artist, plural(of.length, 'song') + ' · ' + someOf(of.map(f => f.title)), () => [
            ...of.map(song(false)),
            undoGroup(own.length, 'these ' + own.length, {undo: own, of: 'songs'}, 'details of ' + plural(own.length, 'song') + ' by ' + artist),
          ]);
        }),
        newest(rows.length, d.filled || 0),
        undoGroup(rows.length, 'all songs', {undoAll: 'songs'}, songs),
      ]) : null,
      d.ids ? part('ids', plural(d.ids, 'more song') + ' got only an ID', 'It tells the exact recording and shows nowhere', () => ids.map(song(true))) : null,
    ].filter(Boolean) : empty('check', 'Nothing filled in', 'What is found shows here, with an Undo beside it.'));
    sheet.bodyEl.scrollTop = top;
    sheet.setActions([any ? btn('Undo all', () => undoMany({undoAll: true}, foundText(d)), 'ghost danger', 'undo') : null,
      btn('Close', () => sheet.close(), 'ghost')]);
  };
  draw();
}

function drawTracksStudio({forceInsp = false} = {}) {
  if (MT.error) {
    cleanupInspectors();
    fill('metaKpis');
    fill('metaHeadRight');
    fill('metaBody', el('div', {class: 'card'}, empty('alert', 'Could not load catalogue', MT.error),
      el('div', {class: 'btns', style: 'justify-content:center;margin-top:10px'}, btn('Try again', () => loadMetaSongs(), 'primary', 'refresh'))));
    return;
  }
  const d = MT.data;
  if (!d) return;
  const counts = d.counts || {};
  morphKids($('metaKpis'),
    el('span', {class: 'meta-kpi'}, el('b', {}, compact(counts.songs || 0)), ' songs · ', el('b', {}, compact(counts.albums || 0)), ' albums'),
  );

  const headSig = 'trk|' + MT.mode + '|' + MT.sort;
  const hr = $('metaHeadRight');
  if (hr && hr.dataset.sig !== headSig) {
    hr.dataset.sig = headSig;
    const viewPill = pillMenu((MT.mode === 'albums' ? 'Albums' : 'Tracks') + ' · by ' + sortName(MT_SORTS, MT.sort).toLowerCase(), () => [
      {note: 'Show'},
      pick('Albums', MT.mode === 'albums', () => setTracksMode('albums')),
      pick('Tracks', MT.mode === 'tracks', () => setTracksMode('tracks')),
      '-',
      {note: 'Sort by'},
      ...MT_SORTS.map(([v, l]) => pick(l, MT.sort === v, () => { MT.sort = v; MT.offset = 0; loadMetaSongs({silent: true}); })),
    ], {aria: 'Show and sort'});
    fill('metaHeadRight',
      viewPill,
      refreshBtn(() => { MT.dirtyReload = true; loadMetaSongs({silent: true}); }),
    );
  }

  const rows = d.rows || [];
  const rowKey = r => MT.mode === 'albums' ? r.key : String(r.id);
  const rowIds = r => MT.mode === 'albums' ? (r.songIds || []) : [r.id];
  const prevActive = MT.activeKey;
  if (rows.length && (!MT.activeKey || !rows.some(r => rowKey(r) === MT.activeKey))) {
    MT.activeKey = rowKey(rows[0]);
    MT.drillTrackId = null;
  } else if (!rows.length) {
    MT.activeKey = null;
    MT.drillTrackId = null;
  }

  const allRowIds = rows.flatMap(rowIds);
  const allChecked = allRowIds.length > 0 && allRowIds.every(id => MT.selIds.has(id));
  const toggleIds = (ids, on, shiftIdx = null) => {
    if (shiftIdx != null && MT.anchorIdx != null) {
      const a = Math.min(MT.anchorIdx, shiftIdx), b = Math.max(MT.anchorIdx, shiftIdx);
      for (let i = a; i <= b; i++) {
        for (const id of rowIds(rows[i])) on ? MT.selIds.add(id) : MT.selIds.delete(id);
      }
    } else {
      for (const id of ids) on ? MT.selIds.add(id) : MT.selIds.delete(id);
    }
    if (shiftIdx != null) MT.anchorIdx = shiftIdx;
    drawTracksStudio({forceInsp: true});
  };

  const headCols = MT.mode === 'albums'
    ? [
        el('th', {style: 'width:36px'}),
        el('th', {}, 'Album'),
        el('th', {}, 'Genre'),
        el('th', {style: 'width:58px'}, 'Year'),
        el('th', {style: 'width:68px;text-align:right'}, 'Tracks'),
      ]
    : [
        el('th', {style: 'width:36px'}),
        el('th', {}, 'Track'),
        el('th', {}, 'Album'),
        el('th', {}, 'Genre'),
        el('th', {style: 'width:58px'}, 'Year'),
        el('th', {style: 'width:64px'}, 'Fmt'),
      ];

  const rowNodes = rows.length ? rows.map((r, i) => {
    const k = rowKey(r);
    const ids = rowIds(r);
    const checked = ids.length > 0 && ids.every(id => MT.selIds.has(id));
    const active = k === MT.activeKey;
    const artCell = el('td', {style: 'padding:4px 6px'},
      coverArt(r.coverRef || '', {seed: (r.album || r.title || '') + ' ' + (r.artist || ''), size: 32, round: 6}),
    );
    const cols = MT.mode === 'albums'
      ? [
          artCell,
          el('td', {}, el('b', {class: 'ell'}, r.album || 'Untitled album'), el('div', {class: 'tiny mute ell'}, r.artist || 'Unknown artist')),
          el('td', {}, r.genre ? el('span', {class: 'small ell'}, r.genre) : el('span', {class: 'tiny faint'}, '—')),
          el('td', {class: 'small num'}, r.year || '—'),
          el('td', {class: 'num', style: 'text-align:right'},
            String(r.trackCount || 0),
            r.missing ? el('div', {class: 'tiny', style: 'color:var(--warn)'}, r.missing + ' gap' + (r.missing === 1 ? '' : 's')) : null,
          ),
        ]
      : [
          artCell,
          el('td', {},
            el('b', {class: 'ell'}, (r.track_no ? r.track_no + '. ' : '') + (r.title || 'Untitled')),
            el('div', {class: 'tiny mute ell'}, r.artist || 'Unknown artist'),
          ),
          el('td', {class: 'small ell'}, r.album || '—'),
          el('td', {}, r.genre ? el('span', {class: 'small ell'}, r.genre) : el('span', {class: 'tiny faint'}, '—')),
          el('td', {class: 'small num'}, r.year || '—'),
          el('td', {class: 'tiny mute'}, r.format || '—', r.stale ? el('div', {style: 'color:var(--warn)'}, 'stale') : null),
        ];
    return el('tr', {
      class: [checked ? 'sel' : '', active ? 'active' : ''].filter(Boolean).join(' '),
      'data-key': (MT.mode === 'albums' ? 'a:' : 't:') + k,
      'data-mkey': k,
      onclick: e => {
        if (e.target.closest('input,button')) return;
        MT.activeKey = k;
        MT.drillTrackId = null;
        paintActiveTrackRow();
        drawTracksInspector();
      },
    },
      el('td', {}, el('input', {
        type: 'checkbox',
        checked: checked ? true : null,
        'aria-label': 'Select row',
        onclick: e => { e.stopPropagation(); toggleIds(ids, e.target.checked, e.shiftKey ? i : null); },
        onchange: () => {},
      })),
      ...cols,
    );
  }) : [el('tr', {'data-key': 'empty'}, el('td', {colspan: headCols.length + 1}, empty('disc', 'No matching songs in catalogue', 'Try clearing your search or filter.')))];

  const total = d.total || 0;
  const pagKids = total > MT.limit ? [
    Object.assign(btn('Previous', () => { MT.offset = Math.max(0, MT.offset - MT.limit); loadMetaSongs({silent: true}); }, 'ghost'), {disabled: MT.offset <= 0}),
    el('span', {class: 'tiny mute num'}, (MT.offset + 1) + '–' + Math.min(total, MT.offset + rows.length) + ' of ' + total),
    Object.assign(btn('Next', () => { if (MT.offset + MT.limit < total) { MT.offset += MT.limit; loadMetaSongs({silent: true}); } }, 'ghost'), {disabled: MT.offset + MT.limit >= total}),
  ] : [];

  const splitReady = $('metaTracksSplit') && $('metaTracksSplit').dataset.mode === MT.mode;
  if (splitReady) {
    setPill($('metaTracksFilters'), filterLabel(mtFilters(), MT.filter));
    const bb = $('metaTracksBatch');
    if (bb) {
      morphKids(bb, MT.selIds.size > 0 ? [
        el('div', {class: 'notice acc', style: 'margin:0 0 10px;align-items:center;padding:8px 12px'},
          icon('check'),
          el('div', {class: 'grow'}, el('b', {}, nTracks(MT.selIds.size) + ' selected')),
          btn('Clear', () => { MT.selIds.clear(); drawTracksStudio({forceInsp: true}); }, 'ghost small'),
        ),
      ] : []);
    }
    const allChk = $('metaTracksAllChk');
    if (allChk) allChk.checked = allChecked;
    morphKids($('metaTrackRows'), ...rowNodes);
    const pg = $('metaTracksPag');
    if (pg) { pg.hidden = !pagKids.length; morphKids(pg, ...pagKids); }
    if (forceInsp || MT.dirtyReload || prevActive !== MT.activeKey) {
      MT.dirtyReload = false;
      drawTracksInspector();
    }
    return;
  }

  MT.dirtyReload = false;
  const wasQFocused = document.activeElement && document.activeElement.id === 'metaTracksQ';
  const selStart = wasQFocused ? document.activeElement.selectionStart : null;
  const selEnd = wasQFocused ? document.activeElement.selectionEnd : null;

  const filterSeg = pillMenu(filterLabel(mtFilters(), MT.filter),
    () => mtFilters().map(([k, l, n]) => pick(l, MT.filter === k, () => setTracksFilter(k), n)),
    {id: 'metaTracksFilters', aria: 'Show'});
  const qInput = el('input', {
    id: 'metaTracksQ',
    type: 'search',
    value: MT.q,
    placeholder: 'Filter title, artist, album, genre…',
    style: 'max-width:260px',
    oninput: e => {
      clearTimeout(mtSearchTimer);
      mtSearchTimer = setTimeout(() => { MT.q = e.target.value; MT.offset = 0; loadMetaSongs({silent: true}); }, 180);
    },
  });

  const table = el('table', {class: 'tracks meta-table'},
    el('thead', {}, el('tr', {},
      el('th', {style: 'width:32px'}, el('input', {
        id: 'metaTracksAllChk',
        type: 'checkbox',
        checked: allChecked ? true : null,
        'aria-label': 'Select all visible items',
        onchange: e => {
          for (const id of allRowIds) e.target.checked ? MT.selIds.add(id) : MT.selIds.delete(id);
          drawTracksStudio({forceInsp: true});
        },
      })),
      ...headCols,
    )),
    el('tbody', {id: 'metaTrackRows'}, ...rowNodes),
  );

  const leftCard = el('div', {class: 'card meta-list-card'},
    el('div', {class: 'meta-list-head'}, filterSeg, qInput),
    el('div', {id: 'metaTracksBatch'}, MT.selIds.size > 0 ? el('div', {class: 'notice acc', style: 'margin:0 0 10px;align-items:center;padding:8px 12px'},
      icon('check'),
      el('div', {class: 'grow'}, el('b', {}, nTracks(MT.selIds.size) + ' selected')),
      btn('Clear', () => { MT.selIds.clear(); drawTracksStudio({forceInsp: true}); }, 'ghost small'),
    ) : null),
    table,
    el('div', {class: 'more-row', id: 'metaTracksPag', hidden: !pagKids.length}, ...pagKids),
  );
  const insp = el('aside', {id: 'metaInsp', class: 'card meta-insp', 'aria-label': 'Edit'});

  fill('metaBody', el('div', {class: 'meta-split', id: 'metaTracksSplit', 'data-mode': MT.mode}, leftCard, insp));
  drawTracksInspector();

  if (wasQFocused) {
    qInput.focus();
    if (selStart != null && selEnd != null) {
      try { qInput.setSelectionRange(selStart, selEnd); } catch (_) {}
    }
  }
}

function paintActiveTrackRow() {
  const tb = $('metaTrackRows');
  if (!tb) return;
  for (const tr of tb.children) {
    tr.classList.toggle('active', tr.dataset.mkey === MT.activeKey);
  }
}

function stepTrackItem(delta) {
  const rows = (MT.data && MT.data.rows) || [];
  if (!rows.length) return;
  const rk = r => MT.mode === 'albums' ? r.key : String(r.id);
  const idx = rows.findIndex(r => rk(r) === MT.activeKey);
  const next = idx < 0 ? 0 : Math.max(0, Math.min(rows.length - 1, idx + delta));
  if (rows[next]) {
    MT.activeKey = rk(rows[next]);
    MT.drillTrackId = null;
    paintActiveTrackRow();
    const row = $('metaTrackRows')?.children[next];
    if (row) row.scrollIntoView({block: 'nearest'});
    drawTracksInspector();
  }
}

/// The Edit of what the list has picked: the ticked songs together, or the
/// album or song the row stands for (a track of it, once clicked).
async function drawTracksInspector() {
  cleanupInspectors();
  const box = $('metaInsp'), me = ++inspReq;
  if (!box || !MT.data) return;
  const rows = MT.data.rows || [];
  const rk = r => MT.mode === 'albums' ? r.key : String(r.id);
  const active = rows.find(r => rk(r) === MT.activeKey) || rows[0];
  const many = MT.selIds.size > 0;
  if (!many && !active) {
    box.replaceChildren(empty('disc', 'Nothing selected', 'Pick an album or a song from the list to edit it.'));
    return;
  }
  let kind, q, title, sub, album = null, song = null;
  if (many) {
    // In the list's order, those on other pages after them.
    const shown = rows.flatMap(r => MT.mode === 'albums' ? r.songIds || [] : [r.id]).filter(id => MT.selIds.has(id));
    kind = 'songs';
    q = {refs: [...new Set([...shown, ...MT.selIds])].map(id => 'song:' + id)};
    title = nTracks(MT.selIds.size) + ' selected'; sub = 'Blank fields stay as they are';
  } else {
    MT.activeKey = rk(active);
    if (MT.mode === 'albums') album = active;
    song = album ? (album.tracks || []).find(t => t.id === MT.drillTrackId) || (album.trackCount === 1 ? album.tracks[0] : null) : active;
    if (song) {
      kind = 'song'; q = {ref: 'song:' + song.id};
      title = song.title || 'Untitled'; sub = [song.artist, song.album].filter(Boolean).join(' · ');
    } else {
      kind = 'album'; q = {uid: album.key};
      title = album.album || 'Untitled album'; sub = [album.artist, nTracks(album.trackCount || 0)].filter(Boolean).join(' · ');
    }
  }
  const data = await post('/api/edit', {kind, ...q}, {quiet: true}).catch(() => ({error: 'Mai An on the computer didn’t answer'}));
  if (me !== inspReq || !box.isConnected) return;
  const idx = rows.findIndex(r => rk(r) === MT.activeKey);
  const head = el('div', {class: 'meta-insp-head'},
    el('div', {class: 'grow', style: 'min-width:0'},
      album && MT.drillTrackId
        ? el('div', {style: 'margin-bottom:4px'}, btn('← Back to ' + (album.album || 'album'), () => { MT.drillTrackId = null; drawTracksInspector(); }, 'ghost small'))
        : null,
      el('h3', {class: 'ell', title}, title),
      el('div', {class: 'tiny mute ell'}, sub),
    ),
    many ? null : el('div', {class: 'row', style: 'gap:4px;flex:none'},
      Object.assign(btn('', () => stepTrackItem(-1), 'ghost icon small', 'up'), {disabled: idx <= 0, title: 'Previous (↑)'}),
      Object.assign(btn('', () => stepTrackItem(1), 'ghost icon small', 'down'), {disabled: idx < 0 || idx >= rows.length - 1, title: 'Next (↓)'}),
    ),
  );
  if (!data._ok) {
    box.replaceChildren(head, empty('alert', data.error || 'It can’t be edited right now', ''));
    return;
  }
  const save = btn('Save', () => activeTrackSave && activeTrackSave(), 'primary small', 'check');
  const form = activeForm = editForm(kind, data, {onState: ok => { save.disabled = !ok; }});
  activeTrackSave = async () => {
    const r = await form.save();
    if (!r) return;
    // A new name or artist can make it another album.
    if (kind === 'album' && MT.activeKey === data.item.uid) MT.activeKey = r.uid;
    MT.dirtyReload = true;
    await loadMetaSongs({silent: true});
  };
  const more = song ? el('div', {class: 'stack'}) : null;
  if (song) songMore(more, song.id);
  box.replaceChildren(...[head, form.node, album && !song ? albumTracks(album) : null, more,
    el('div', {class: 'meta-insp-foot'}, el('span', {class: 'tiny mute'}, SAVE_KEY + ' saves'), save)].filter(Boolean));
}

/// An album's songs, each to be edited by itself.
function albumTracks(album) {
  const songs = album.tracks || [];
  return el('div', {class: 'meta-sec'},
    el('div', {class: 'meta-sec-h'}, el('h4', {}, 'Songs on it (' + songs.length + ')'), el('span', {class: 'tiny mute'}, 'Click one to edit it')),
    el('div', {class: 'meta-lrc-box', style: 'max-height:170px'},
      ...songs.map(t => el('button', {
        class: 'row between',
        type: 'button',
        style: 'border:0;background:none;padding:4px 6px;border-radius:6px;text-align:left;width:100%',
        onclick: () => { MT.drillTrackId = t.id; drawTracksInspector(); },
      },
        el('span', {class: 'small ell grow'}, (t.track_no ? t.track_no + '. ' : '') + (t.title || 'Untitled')),
        el('span', {class: 'tiny mute num'}, t.duration ? mmss(t.duration) : ''),
      ))));
}

/// Where a song's files are, and what was last changed, with Undo.
async function songMore(box, id) {
  const d = await get('/api/song?ref=' + encodeURIComponent('song:' + id)).catch(() => null);
  if (!d || !d.id) return;
  const kids = [];
  if (d.files && d.files.length) {
    kids.push(el('div', {class: 'meta-sec'},
      el('div', {class: 'meta-sec-h'}, el('h4', {}, 'Copies (' + d.files.length + ')')),
      ...d.files.map(f => el('div', {class: 'tiny row', style: 'gap:6px;flex-wrap:wrap'},
        icon(f.kind === 'phone' ? 'phone' : 'mac'),
        el('b', {}, f.location),
        el('span', {class: 'mute'}, [f.codec, f.bit_depth ? f.bit_depth + '-bit' : null, f.sample_rate ? (f.sample_rate / 1000) + 'kHz' : null].filter(Boolean).join(' · ')),
        f.stale ? badge('Waiting to write', 'warn') : null,
      )),
    ));
  }
  if (d.history && d.history.length) {
    kids.push(el('div', {class: 'meta-sec'},
      el('div', {class: 'meta-sec-h'}, el('h4', {}, 'Recent changes')),
      ...d.history.slice(0, 4).map(h => el('div', {class: 'row', style: 'gap:6px;align-items:center'},
        el('span', {class: 'tiny grow ell'}, agoMs(h.at * 1000) + ' · ' + Object.keys(h.changes || {}).map(fieldName).join(', ')),
        btn('Undo', async () => {
          const r = await post('/api/song/undo', {id, rev: h.rev});
          if (!r._ok) return;
          notify('Undone');
          MT.dirtyReload = true;
          await loadMetaSongs({silent: true});
        }, 'ghost small', 'undo'),
      )),
    ));
  }
  box.replaceChildren(...kids);
}

// ── SQL Timed Lyrics Studio (Phase 3: stored in song_lyrics, synced offline) ──
const ML = {
  filter: 'all', // 'all' | 'no_lyrics' | 'plain_lyrics' | 'synced_lyrics' | 'instrumental'
  sort: 'artist',
  q: '',
  offset: 0,
  limit: 80,
  data: null,
  loading: false,
  error: null,
  revKey: '',
  activeId: null,
  cache: new Map(), // songId -> {song, lyrics}
  batch: null,
  batchTimer: 0,
};

let mlSearchTimer = null;
let activeLyricsStop = null;
let activeLyricsSave = null;
let activeTapStep = null;

function fmtLrcMs(ms) {
  const t = Math.max(0, Math.round(ms));
  const m = Math.floor(t / 60000);
  const s = Math.floor((t % 60000) / 1000);
  const cs = Math.floor((t % 1000) / 10);
  return '[' + String(m).padStart(2, '0') + ':' + String(s).padStart(2, '0') + '.' + String(cs).padStart(2, '0') + ']';
}

function parseLrcClient(text) {
  const stamp = /^\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]/;
  const out = [];
  for (const raw of String(text || '').split(/\r?\n/)) {
    let rest = raw.trim();
    const times = [];
    while (true) {
      const m = stamp.exec(rest);
      if (!m) break;
      const frac = m[3] || '0';
      const ms = frac.length === 1 ? Number(frac) * 100 : frac.length === 2 ? Number(frac) * 10 : Number(frac);
      times.push(Number(m[1]) * 60000 + Number(m[2]) * 1000 + ms);
      rest = rest.slice(m[0].length).trimStart();
    }
    if (!times.length) continue;
    const words = rest.replace(/<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>/g, '').trim();
    for (const ms of times) out.push({ms, text: words});
  }
  out.sort((a, b) => a.ms - b.ms);
  return out;
}

function shiftLrcText(text, deltaMs) {
  return String(text || '').replace(/\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]/g, (_, m, s, f = '0') => {
    const ms = f.length === 1 ? Number(f) * 100 : f.length === 2 ? Number(f) * 10 : Number(f);
    const total = Number(m) * 60000 + Number(s) * 1000 + ms + deltaMs;
    return fmtLrcMs(total);
  });
}

function stripLrcTimestamps(text) {
  return String(text || '')
    .split(/\r?\n/)
    .map(l => l.replace(/\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\]/g, '').replace(/<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>/g, '').trim())
    .filter(l => !/^\[[a-z]+:.*\]$/i.test(l))
    .join('\n')
    .trim();
}

function renderLyricsStudio(s) {
  const c = s && s.catalogue ? s.catalogue.rev : 0;
  const l = s && s.library ? s.library.rev : 0;
  const revKey = c + '|' + l;
  const batchRunning = !!(ML.batch && ML.batch.running);
  if ((!ML.data && !ML.loading && !ML.error) || (!batchRunning && ML.data && ML.revKey !== revKey && !ML.loading)) {
    ML.revKey = revKey;
    loadLyricsSongs({silent: !!ML.data});
    return;
  }
  if (batchRunning) ML.revKey = revKey;
  const ae = document.activeElement;
  if (ae && $('metaBody').contains(ae) && /INPUT|SELECT|TEXTAREA/.test(ae.tagName)) {
    return;
  }
  if (!$('metaBody').children.length || !$('metaLyricsSplit')) drawLyricsStudio();
}

function paintLyricsBatchUi() {
  const b = ML.batch || {};
  const running = !!b.running;
  const fetchBtn = $('mlFetchBtn');
  if (fetchBtn) {
    const label = running
      ? 'Stop LRCLIB (' + (b.done || 0) + '/' + (b.total || '?') + ')'
      : 'Fetch missing (' + compact((ML.data && ML.data.counts && ML.data.counts.lyricsMissing) || 0) + ')';
    const wantCls = running ? 'danger' : 'primary';
    if (fetchBtn.dataset.mode !== wantCls) {
      fetchBtn.dataset.mode = wantCls;
      fetchBtn.className = wantCls;
      fetchBtn.replaceChildren(icon(running ? 'x' : 'search'), label);
      fetchBtn.onclick = () => pollLyricsBatch(!running);
    } else if (fetchBtn.lastChild && fetchBtn.lastChild.nodeType === 3) {
      if (fetchBtn.lastChild.data !== label) fetchBtn.lastChild.data = label;
    }
  }
  if (running && ML.data && ML.data.counts) {
    // Live-update KPI counts in place cleanly from batch status without redrawing rows.
    const counts = ML.data.counts;
    const setKpi = (id, v) => {
      const e = $(id);
      const bEl = e && e.querySelector('b');
      const s = compact(v || 0);
      if (bEl && bEl.textContent !== s) bEl.textContent = s;
    };
    if (b.synced != null) setKpi('mlKpiSynced', b.synced);
    if (b.found != null && b.synced != null) setKpi('mlKpiPlain', Math.max(0, b.found - b.synced));
    if (b.songs != null && b.found != null && b.none != null) setKpi('mlKpiMissing', Math.max(0, b.songs - b.found - b.none));
    if (counts.lyricsInstrumental != null) setKpi('mlKpiInst', counts.lyricsInstrumental);
  }
  const slot = $('mlBatchCard');
  if (!slot) return;
  if (!running && !b.error) {
    if (slot.firstChild) slot.replaceChildren();
    return;
  }
  const p = b.total ? pctOf(b.done || 0, b.total) : 0;
  const subText = running
    ? compact(b.done || 0) + ' of ' + compact(b.total || 0) + ' · ' + compact(b.foundNow || 0) + ' found (saved in SQLite for all devices)'
    : (b.error || '');
  const titleText = running ? 'Fetching missing lyrics from LRCLIB…' : 'LRCLIB batch stopped';
  let card = slot.firstChild;
  if (!card || card.dataset.state !== (running ? 'run' : 'err')) {
    const bar = el('div', {class: 'bar blue' + (!b.total ? ' indet' : ''), style: 'margin-top:8px'}, el('i', {}));
    if (b.total) bar.firstChild.style.width = p + '%';
    card = el('div', {class: 'card', 'data-state': running ? 'run' : 'err', style: 'margin-bottom:14px'},
      el('div', {class: 'row between'},
        el('div', {class: 'grow'},
          el('b', {id: 'mlBatchTitle'}, titleText),
          el('div', {class: 'small mute', id: 'mlBatchSub'}, subText),
        ),
        running ? btn('Stop', () => pollLyricsBatch(false), 'ghost danger') : null,
      ),
      running ? bar : null,
    );
    slot.replaceChildren(card);
  } else {
    const tEl = $('mlBatchTitle'), sEl = $('mlBatchSub'), bEl = card.querySelector('.bar');
    if (tEl && tEl.textContent !== titleText) tEl.textContent = titleText;
    if (sEl && sEl.textContent !== subText) sEl.textContent = subText;
    if (bEl) {
      bEl.className = 'bar blue' + (!b.total ? ' indet' : '');
      if (b.total && bEl.firstChild) bEl.firstChild.style.width = p + '%';
    }
  }
}

async function pollLyricsBatch(run = null) {
  clearTimeout(ML.batchTimer);
  ML.batchTimer = 0;
  const wasRunning = !!(ML.batch && ML.batch.running);
  try {
    const res = await post('/api/lyrics/library', run == null ? {} : {run});
    if (res && res._ok) {
      ML.batch = res;
      if (onMeta() && MB.view === 'lyrics') {
        if (!$('metaLyricsSplit')) drawLyricsStudio();
        else paintLyricsBatchUi();
      }
      if (res.running) {
        if (!document.hidden) ML.batchTimer = setTimeout(() => pollLyricsBatch(null), 2000);
      } else if (run === false || (wasRunning && !res.running)) {
        ML.cache.clear();
        loadLyricsSongs({silent: true});
      }
    }
  } catch (_) {}
}

async function loadLyricsSongs({silent = false} = {}) {
  if (ML.loading) return;
  ML.loading = true;
  ML.error = null;
  if (!silent && !ML.data) {
    cleanupInspectors();
    fill('metaBody', el('div', {class: 'card'}, empty('lyrics', 'Loading Lyrics Studio…', 'Checking stored timed lyrics, tags, and missing tracks in SQLite.')));
  }
  try {
    const qs = new URLSearchParams({
      mode: 'tracks',
      filter: ML.filter,
      sort: ML.sort,
      q: ML.q,
      offset: String(ML.offset),
      limit: String(ML.limit),
    });
    const [songsRes, batchRes] = await Promise.all([
      get('/api/meta/songs?' + qs),
      ML.batch ? Promise.resolve(ML.batch) : post('/api/lyrics/library', {}).catch(() => null),
    ]);
    ML.data = songsRes;
    if (batchRes && batchRes._ok) {
      ML.batch = batchRes;
      if (batchRes.running && !ML.batchTimer && !document.hidden) ML.batchTimer = setTimeout(() => pollLyricsBatch(null), 2000);
    }
  } catch (e) {
    ML.error = e.message || 'Could not load Lyrics Studio';
  } finally {
    ML.loading = false;
    if (onMeta() && MB.view === 'lyrics') drawLyricsStudio();
  }
}

function setLyricsFilter(f) {
  if (ML.filter === f) return;
  ML.filter = f;
  ML.offset = 0;
  loadLyricsSongs({silent: true});
}

function lrcBadge(status) {
  if (status === 'synced') return badge('Synced LRC', 'ok');
  if (status === 'plain') return badge('Plain text', 'blue');
  if (status === 'tags') return badge('From tags', 'warn');
  if (status === 'instrumental') return badge('Instrumental');
  return badge('Missing', 'bad');
}

function drawLyricsStudio({forceInsp = false} = {}) {
  if (ML.error) {
    cleanupInspectors();
    fill('metaKpis');
    fill('metaHeadRight');
    fill('metaBody', el('div', {class: 'card'}, empty('alert', 'Could not load Lyrics Studio', ML.error),
      el('div', {class: 'btns', style: 'justify-content:center;margin-top:10px'}, btn('Try again', () => loadLyricsSongs(), 'primary', 'refresh'))));
    return;
  }
  const d = ML.data;
  if (!d) return;
  const counts = d.counts || {};
  morphKids($('metaKpis'),
    el('span', {class: 'meta-kpi'}, el('span', {id: 'mlKpiSynced'}, el('b', {}, compact(counts.lyricsSynced || 0))), ' synced · ',
      el('span', {id: 'mlKpiMissing'}, el('b', {}, compact(counts.lyricsMissing || 0))), ' missing'),
  );

  const b = ML.batch || {};
  const running = !!b.running;
  const hr = $('metaHeadRight');
  const headSig = 'lrc|' + ML.sort;
  if (hr && hr.dataset.sig !== headSig) {
    hr.dataset.sig = headSig;
    const sortSel = pillMenu('Sort: ' + sortName(ML_SORTS, ML.sort), () =>
      ML_SORTS.map(([v, l]) => pick(l, ML.sort === v, () => { ML.sort = v; ML.offset = 0; loadLyricsSongs({silent: true}); })),
    {aria: 'Sort lyrics list'});
    const fBtn = btn('', () => pollLyricsBatch(!(ML.batch && ML.batch.running)), 'primary', 'search');
    fBtn.id = 'mlFetchBtn';
    fill('metaHeadRight',
      sortSel,
      fBtn,
      refreshBtn(() => { ML.cache.clear(); loadLyricsSongs({silent: true}); }),
    );
  }
  paintLyricsBatchUi();

  const rows = d.rows || [];
  const prevActive = ML.activeId;
  if (rows.length && (!ML.activeId || !rows.some(r => r.id === ML.activeId))) {
    ML.activeId = rows[0].id;
  } else if (!rows.length) {
    ML.activeId = null;
  }

  const rowNodes = rows.length ? rows.map(r => el('tr', {
    class: r.id === ML.activeId ? 'active' : '',
    'data-key': 'l-' + r.id,
    'data-lid': String(r.id),
    onclick: () => {
      ML.activeId = r.id;
      paintActiveLyricsRow();
      drawLyricsInspector();
    },
  },
    el('td', {style: 'padding:4px 6px'},
      coverArt(r.coverRef || '', {seed: (r.album || r.title || '') + ' ' + (r.artist || ''), size: 32, round: 6}),
    ),
    el('td', {}, el('b', {class: 'ell'}, r.title || 'Untitled'), el('div', {class: 'tiny mute ell'}, r.artist || 'Unknown artist')),
    el('td', {class: 'small ell'}, r.album || '—'),
    el('td', {class: 'tiny mute num', style: 'text-align:right'}, r.duration ? mmss(r.duration) : '—'),
    el('td', {}, lrcBadge(r.lyricsStatus), r.lyricsSource ? el('div', {class: 'tiny mute'}, r.lyricsSource) : null),
  )) : [el('tr', {'data-key': 'l-empty'}, el('td', {colspan: 5}, empty('lyrics', 'No songs match this filter', 'Try switching filters or clearing your search.')))];

  const total = d.total || 0;
  const pagKids = total > ML.limit ? [
    Object.assign(btn('Previous', () => { ML.offset = Math.max(0, ML.offset - ML.limit); loadLyricsSongs({silent: true}); }, 'ghost'), {disabled: ML.offset <= 0}),
    el('span', {class: 'tiny mute num'}, (ML.offset + 1) + '–' + Math.min(total, ML.offset + rows.length) + ' of ' + total),
    Object.assign(btn('Next', () => { if (ML.offset + ML.limit < total) { ML.offset += ML.limit; loadLyricsSongs({silent: true}); } }, 'ghost'), {disabled: ML.offset + ML.limit >= total}),
  ] : [];

  if ($('metaLyricsSplit')) {
    setPill($('metaLyricsFilters'), filterLabel(mlFilters(), ML.filter));
    morphKids($('metaLyricsRows'), ...rowNodes);
    const pg = $('metaLyricsPag');
    if (pg) { pg.hidden = !pagKids.length; morphKids(pg, ...pagKids); }
    if (forceInsp || prevActive !== ML.activeId) drawLyricsInspector();
    return;
  }

  const wasQFocused = document.activeElement && document.activeElement.id === 'metaLrcQ';
  const selStart = wasQFocused ? document.activeElement.selectionStart : null;
  const selEnd = wasQFocused ? document.activeElement.selectionEnd : null;

  const filterSeg = pillMenu(filterLabel(mlFilters(), ML.filter),
    () => mlFilters().map(([k, l, n]) => pick(l, ML.filter === k, () => setLyricsFilter(k), n)),
    {id: 'metaLyricsFilters', aria: 'Show'});
  const qInput = el('input', {
    id: 'metaLrcQ',
    type: 'search',
    value: ML.q,
    placeholder: 'Search title, artist, album…',
    style: 'max-width:260px',
    oninput: e => {
      clearTimeout(mlSearchTimer);
      mlSearchTimer = setTimeout(() => { ML.q = e.target.value; ML.offset = 0; loadLyricsSongs({silent: true}); }, 180);
    },
  });

  const table = el('table', {class: 'tracks meta-table'},
    el('thead', {}, el('tr', {},
      el('th', {style: 'width:36px'}),
      el('th', {}, 'Song'),
      el('th', {}, 'Album'),
      el('th', {style: 'width:58px;text-align:right'}, 'Len'),
      el('th', {style: 'width:116px'}, 'SQL Status'),
    )),
    el('tbody', {id: 'metaLyricsRows'}, ...rowNodes),
  );

  const leftCard = el('div', {class: 'card meta-list-card'},
    el('div', {class: 'meta-list-head'}, filterSeg, qInput),
    table,
    el('div', {class: 'more-row', id: 'metaLyricsPag', hidden: !pagKids.length}, ...pagKids),
  );
  const insp = el('aside', {id: 'metaInsp', class: 'card meta-insp', 'aria-label': 'Lyrics studio inspector'});
  const batchSlot = el('div', {id: 'mlBatchCard'});
  fill('metaBody', batchSlot, el('div', {class: 'meta-split', id: 'metaLyricsSplit'}, leftCard, insp));
  paintLyricsBatchUi();
  drawLyricsInspector();

  if (wasQFocused) {
    qInput.focus();
    if (selStart != null && selEnd != null) {
      try { qInput.setSelectionRange(selStart, selEnd); } catch (_) {}
    }
  }
}

function paintActiveLyricsRow() {
  const tb = $('metaLyricsRows');
  if (!tb) return;
  for (const tr of tb.children) {
    tr.classList.toggle('active', tr.dataset.lid === String(ML.activeId));
  }
}

function stepLyricsRow(delta) {
  const rows = (ML.data && ML.data.rows) || [];
  if (!rows.length) return;
  const idx = rows.findIndex(r => r.id === ML.activeId);
  const next = idx < 0 ? 0 : Math.max(0, Math.min(rows.length - 1, idx + delta));
  if (rows[next]) {
    ML.activeId = rows[next].id;
    paintActiveLyricsRow();
    const row = $('metaLyricsRows')?.children[next];
    if (row) row.scrollIntoView({block: 'nearest'});
    drawLyricsInspector();
  }
}

async function drawLyricsInspector() {
  if (activeLyricsStop) { activeLyricsStop(); activeLyricsStop = null; }
  activeLyricsSave = null;
  activeTapStep = null;
  const box = $('metaInsp');
  if (!box || !ML.data) return;
  const rows = ML.data.rows || [];
  const song = rows.find(r => r.id === ML.activeId) || rows[0];
  if (!song) {
    box.replaceChildren(empty('lyrics', 'No song selected', 'Pick a song from the left list to inspect or sync its SQL lyrics.'));
    return;
  }
  ML.activeId = song.id;
  const sid = song.id;
  const idx = rows.indexOf(song);

  let mode = 'edit'; // 'edit' | 'tap'
  let tickTimer = 0;
  let lastCur = -2;
  const audio = el('audio', {class: 'meta-aud', controls: true, preload: 'none'});
  const audioMsg = el('div', {class: 'tiny mute'}, 'Resolving audio preview…');
  let alive = true;
  activeLyricsStop = () => {
    alive = false;
    activeTapStep = null;
    if (tickTimer) { clearInterval(tickTimer); tickTimer = 0; }
    try { audio.pause(); audio.removeAttribute('src'); audio.load(); } catch (_) {}
  };

  let curData = ML.cache.get(sid);
  if (!curData) {
    box.replaceChildren(el('div', {class: 'empty'}, icon('lyrics'), el('b', {}, song.title || 'Loading…'), el('span', {}, 'Loading SQL lyrics…')));
    const r = await post('/api/lyrics', {ref: 'song:' + sid, fetch: false}).catch(() => null);
    if (!alive || ML.activeId !== sid) return;
    curData = (r && r._ok) ? r : {song: {id: sid, title: song.title, artist: song.artist}, lyrics: null};
    ML.cache.set(sid, curData);
  }

  // Resolve playable stream/file URL cleanly
  post('/api/play/resolve', {refs: [song.phonePath || 'song:' + sid], can: canPlay()}).then(r => {
    if (!alive || ML.activeId !== sid) return;
    const it = r && r.items && r.items[0];
    if (it && it.url) {
      audio.src = it.url;
      audioMsg.textContent = it.from === 'mac' ? 'Playing from this computer (click a timed line to seek)' : 'Streaming from connected phone';
    } else {
      audio.hidden = true;
      audioMsg.textContent = (it && it.why) || 'Audio preview offline — connect phone or scan folder to play & tap-sync.';
    }
  }).catch(() => {
    if (alive && ML.activeId === sid) { audio.hidden = true; audioMsg.textContent = 'Audio preview unavailable.'; }
  });

  const lrc = curData.lyrics;
  const ta = el('textarea', {
    class: 'ly-edit',
    rows: 11,
    spellcheck: 'false',
    placeholder: 'Paste plain lyrics, or timed LRC lines like [00:12.40] First line…',
    'aria-label': 'Lyrics text',
  });
  ta.value = lrc && (lrc.status === 'synced' || lrc.status === 'plain') ? (lrc.text || '') : '';

  const previewBox = el('div', {class: 'meta-lrc-box'});
  const editorPane = el('div', {class: 'stack'});
  const tapPane = el('div', {class: 'stack', hidden: true});
  let parsedLines = [];
  let previewLineEls = [];
  let tapLines = [];
  let tapIdx = 0;

  const paintHighlight = () => {
    const ms = Math.round((audio.currentTime || 0) * 1000) + 200;
    let cur = -1;
    for (let i = 0; i < parsedLines.length; i++) {
      if (parsedLines[i].ms <= ms) cur = i; else break;
    }
    if (cur === lastCur) return;
    if (lastCur >= 0 && previewLineEls[lastCur]) previewLineEls[lastCur].classList.remove('cur');
    lastCur = cur;
    if (cur >= 0 && previewLineEls[cur]) previewLineEls[cur].classList.add('cur');
  };

  const stopAudioTick = () => { if (tickTimer) { clearInterval(tickTimer); tickTimer = 0; } };
  const startAudioTick = () => {
    stopAudioTick();
    if (alive && !audio.paused && !audio.ended && !document.hidden) {
      tickTimer = setInterval(paintHighlight, 200);
    }
  };
  audio.addEventListener('play', startAudioTick);
  audio.addEventListener('pause', stopAudioTick);
  audio.addEventListener('ended', stopAudioTick);
  audio.addEventListener('timeupdate', paintHighlight);
  audio.addEventListener('seeked', paintHighlight);

  const rebuildPreview = () => {
    lastCur = -2;
    parsedLines = parseLrcClient(ta.value);
    previewLineEls = [];
    if (!parsedLines.length) {
      previewBox.replaceChildren(el('div', {class: 'tiny mute'},
        ta.value.trim()
          ? 'Plain untimed lyrics — switch to Tap-to-Sync to stamp [mm:ss.xx] timestamps while playing.'
          : 'No timed lines yet. Fetch from LRCLIB, paste LRC, or use Tap-to-Sync.'));
      return;
    }
    previewBox.replaceChildren(...parsedLines.map(ln => {
      const row = el('button', {
        class: 'meta-lrc-line',
        type: 'button',
        style: 'border:0;background:none;text-align:left;width:100%',
        title: 'Seek to ' + fmtLrcMs(ln.ms),
        onclick: () => {
          if (!audio.hidden && audio.src) {
            audio.currentTime = ln.ms / 1000;
            if (audio.paused) audio.play().catch(() => {});
          }
        },
      }, el('span', {class: 'ts'}, fmtLrcMs(ln.ms)), el('span', {class: 'ell'}, ln.text || '♪'));
      previewLineEls.push(row);
      return row;
    }));
    paintHighlight();
  };
  ta.addEventListener('input', rebuildPreview);
  rebuildPreview();

  const buildTapMode = () => {
    const raw = stripLrcTimestamps(ta.value);
    const words = raw ? raw.split('\n').map(s => s.trim()).filter(Boolean) : [];
    tapLines = words.map(text => ({ms: null, text}));
    tapIdx = 0;
    const listWrap = el('div', {class: 'meta-lrc-box', style: 'max-height:230px'});
    const statusLine = el('div', {class: 'tiny mute'});

    const drawTap = () => {
      statusLine.textContent = tapLines.length
        ? (tapIdx < tapLines.length
            ? 'Next line (' + (tapIdx + 1) + '/' + tapLines.length + '): press Space or Stamp at current playhead'
            : 'All ' + tapLines.length + ' lines timed! Click “Apply timestamps” and Save.')
        : 'Paste plain lyrics into Edit mode first, then switch to Tap-to-Sync.';
      listWrap.replaceChildren(...tapLines.map((item, i) => el('div', {
        class: 'meta-lrc-line' + (i === tapIdx ? ' cur' : ''),
        style: 'cursor:pointer',
        onclick: () => { tapIdx = i; drawTap(); },
      },
        el('span', {class: 'ts'}, item.ms == null ? '[--:--.--]' : fmtLrcMs(item.ms)),
        el('span', {class: 'grow'}, item.text),
      )));
      const curEl = listWrap.children[tapIdx];
      if (curEl) curEl.scrollIntoView({block: 'nearest'});
    };

    const stampNext = () => {
      if (!tapLines.length || tapIdx >= tapLines.length) return;
      if (audio.paused && !audio.hidden && audio.src) audio.play().catch(() => {});
      tapLines[tapIdx].ms = Math.round((audio.currentTime || 0) * 1000);
      if (tapIdx < tapLines.length) tapIdx++;
      drawTap();
    };
    activeTapStep = stampNext;

    const applyTap = () => {
      const stamped = tapLines.filter(x => x.ms != null);
      if (!stamped.length) { notify('Stamp at least one line first'); return; }
      ta.value = tapLines.map(x => (x.ms != null ? fmtLrcMs(x.ms) + ' ' : '') + x.text).join('\n');
      rebuildPreview();
      switchMode('edit');
      notify('Applied ' + stamped.length + ' timestamps — click Save to SQL');
    };

    drawTap();
    tapPane.replaceChildren(
      statusLine,
      el('div', {class: 'btns'},
        btn('Stamp line (Space)', stampNext, 'primary small', 'play'),
        btn('Back', () => { if (tapIdx > 0) { tapIdx--; tapLines[tapIdx].ms = null; drawTap(); } }, 'ghost small', 'undo'),
        btn('Reset', () => { tapLines.forEach(x => { x.ms = null; }); tapIdx = 0; drawTap(); }, 'ghost small'),
        btn('Apply timestamps', applyTap, 'small', 'check'),
      ),
      listWrap,
    );
  };

  const modeSeg = el('div', {class: 'seg'});
  const switchMode = next => {
    mode = next;
    modeSeg.children[0].classList.toggle('on', next === 'edit');
    modeSeg.children[1].classList.toggle('on', next === 'tap');
    editorPane.hidden = next !== 'edit';
    tapPane.hidden = next !== 'tap';
    if (next === 'tap') buildTapMode();
    else activeTapStep = null;
  };
  modeSeg.append(
    el('button', {class: 'on', onclick: () => switchMode('edit')}, 'Edit & Offset'),
    el('button', {onclick: () => switchMode('tap')}, 'Tap-to-Sync'),
  );

  const shiftBy = delta => {
    const next = shiftLrcText(ta.value, delta);
    if (next === ta.value) { notify('No [mm:ss.xx] timestamps to shift'); return; }
    ta.value = next;
    rebuildPreview();
    notify('Shifted timestamps by ' + (delta > 0 ? '+' : '') + delta + ' ms (click Save)');
  };

  editorPane.append(
    el('div', {class: 'row between', style: 'gap:6px;flex-wrap:wrap'},
      el('div', {class: 'btns'},
        btn('-500ms', () => shiftBy(-500), 'ghost small'),
        btn('-100ms', () => shiftBy(-100), 'ghost small'),
        btn('+100ms', () => shiftBy(100), 'ghost small'),
        btn('+500ms', () => shiftBy(500), 'ghost small'),
      ),
      btn('Strip times', () => {
        ta.value = stripLrcTimestamps(ta.value);
        rebuildPreview();
      }, 'ghost small'),
    ),
    ta,
    el('div', {class: 'meta-sec-h'}, el('h4', {}, 'Live Timed Preview'), el('span', {class: 'tiny mute'}, parsedLines.length ? parsedLines.length + ' lines' : 'Untimed')),
    previewBox,
  );

  const saveLyrics = async (statusOverride = null) => {
    const r = await post('/api/lyrics/set', statusOverride === 'instrumental'
      ? {id: sid, text: '', status: 'instrumental'}
      : {id: sid, text: ta.value});
    if (!r._ok) return;
    ML.cache.set(sid, {...curData, lyrics: r.lyrics});
    if (r.lyrics && r.lyrics.status === 'instrumental') ta.value = '';
    notify(r.lyrics && r.lyrics.status === 'synced'
      ? 'Timed lyrics saved to SQL (synced for offline playback)'
      : r.lyrics && r.lyrics.status === 'instrumental'
        ? 'Marked instrumental in SQL'
        : 'Lyrics saved to SQL');
    await loadLyricsSongs({silent: true});
  };
  activeLyricsSave = () => saveLyrics();

  const fetchLrclib = async () => {
    const r = await post('/api/lyrics', {ref: 'song:' + sid, fetch: true, force: true});
    if (!r._ok) return;
    ML.cache.set(sid, r);
    const l = r.lyrics;
    if (l && (l.status === 'synced' || l.status === 'plain')) {
      ta.value = l.text || '';
      rebuildPreview();
      notify((l.synced ? 'Timed' : 'Plain') + ' lyrics found & saved in SQL');
    } else if (l && l.status === 'instrumental') {
      ta.value = '';
      rebuildPreview();
      notify('LRCLIB marked this track instrumental');
    } else {
      notify('LRCLIB has no lyrics for this song yet', {kind: 'problem'});
    }
    await loadLyricsSongs({silent: true});
  };

  const head = el('div', {class: 'meta-insp-head'},
    el('div', {class: 'grow', style: 'min-width:0'},
      el('div', {class: 'row', style: 'gap:6px;align-items:center'},
        el('h3', {class: 'ell', title: song.title || ''}, song.title || 'Untitled'),
        lrcBadge(lrc ? lrc.status : song.lyricsStatus),
      ),
      el('div', {class: 'tiny mute ell'}, [song.artist, song.album].filter(Boolean).join(' · ')),
    ),
    el('div', {class: 'row', style: 'gap:4px;flex:none'},
      Object.assign(btn('', () => stepLyricsRow(-1), 'ghost icon small', 'up'), {disabled: idx <= 0, title: 'Previous (↑)'}),
      Object.assign(btn('', () => stepLyricsRow(1), 'ghost icon small', 'down'), {disabled: idx < 0 || idx >= rows.length - 1, title: 'Next (↓)'}),
    ),
  );

  box.replaceChildren(
    head,
    el('div', {class: 'stack-s'}, audio, audioMsg),
    el('div', {class: 'row between', style: 'gap:8px;flex-wrap:wrap'}, modeSeg,
      btn('LRCLIB', fetchLrclib, 'ghost small', 'search'),
    ),
    editorPane,
    tapPane,
    el('div', {class: 'meta-insp-foot'},
      btn('Instrumental', () => saveLyrics('instrumental'), 'ghost small'),
      btn('Save to SQL (⌘S)', () => saveLyrics(), 'primary small', 'check'),
    ),
  );
}

// ── Metadata Studio (a Library tab since 4.2.0; split-pane desktop workspace) ──
const onMeta = () => document.body.dataset.page === 'tools' && !$('libMeta').hidden;

function syncMetaViewTabs() {
  const bar = $('metaViews');
  if (!bar) return;
  for (const b of bar.children) b.classList.toggle('on', b.dataset.mv === MB.view);
}

function dropForm() {
  if (activeForm) activeForm.dispose();
  activeForm = activeTrackSave = null;
}

function cleanupInspectors() {
  dropForm();
  if (activeLyricsStop) {
    activeLyricsStop();
    activeLyricsStop = null;
  }
}

export function renderMetadata(s) {
  syncMetaViewTabs();
  if (MB.view !== 'tracks') drawFacts();
  else if (!MF.timer && !MF.busy) loadFacts();
  if (MB.view === 'tracks') {
    if (activeLyricsStop) { activeLyricsStop(); activeLyricsStop = null; }
    renderTracksStudio(s);
    return;
  }
  dropForm();
  renderLyricsStudio(s);
}

export function initMetadata() {
  const views = $('metaViews');
  if (views) {
    views.addEventListener('click', e => {
      const b = e.target.closest('button[data-mv]');
      if (!b || b.dataset.mv === MB.view) return;
      MB.view = b.dataset.mv;
      if (app.S) renderMetadata(app.S);
    });
  }
  window.addEventListener('hashchange', () => { if (!onMeta()) cleanupInspectors(); });
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && ML.batch && ML.batch.running && !ML.batchTimer) {
      pollLyricsBatch(null);
    }
  });
  const toolsTabs = $('toolsTabs');
  if (toolsTabs) toolsTabs.addEventListener('click', () => setTimeout(() => { if (!onMeta()) cleanupInspectors(); }, 0));
  window.addEventListener('keydown', e => {
    if (!onMeta() || getMenuOpen() || hasOpenOverlay()) return;
    if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 's') {
      if (MB.view === 'tracks' && activeTrackSave) {
        e.preventDefault();
        activeTrackSave();
      } else if (MB.view === 'lyrics' && activeLyricsSave) {
        e.preventDefault();
        activeLyricsSave();
      }
      return;
    }
    if (e.metaKey || e.ctrlKey || e.altKey || /INPUT|TEXTAREA|SELECT/.test((document.activeElement && document.activeElement.tagName) || '')) return;
    if (MB.view === 'lyrics' && e.code === 'Space' && activeTapStep) {
      e.preventDefault();
      activeTapStep();
      return;
    }
    if (MB.view === 'tracks' && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) {
      e.preventDefault();
      stepTrackItem(e.key === 'ArrowDown' ? 1 : -1);
    } else if (MB.view === 'lyrics' && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) {
      e.preventDefault();
      stepLyricsRow(e.key === 'ArrowDown' ? 1 : -1);
    }
  });
}
''';
