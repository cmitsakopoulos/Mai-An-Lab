/// Metadata Workbench & Track Tag Editor module (`/js/pages/metadata.js`, Phase B5).
const uiPageMetadataJs = r'''
import {app} from '/js/state.js';
import {
  $, el, icon, fill, badge, btn, empty, notice, notify, nTracks, pctOf, extCover, fieldError, getMenuOpen,
  get, post, compact, mmss, agoMs, openMenu, popper, pillMenu, setPill, pick,
} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan, uploadRpcBlob} from '/js/rpc.js';
import {confirmAction, confirmPrompt, openSheet, hasOpenOverlay} from '/js/components.js';
import {coverArt, coverUrl, placeholder, forgetAllCovers, forgetCovers} from '/js/covers.js';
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
function mbFilters() {
  const c = (MB.data && MB.data.counts) || {};
  return [['all', 'All', c.all], ['review', 'Review', c.review], ['gaps', 'Gaps', c.gaps], ['suggestions', 'Suggestions', c.suggestions]];
}
function filterLabel(list, k) {
  const f = list.find(x => x[0] === k) || list[0];
  return 'Show: ' + f[1] + (f[0] !== 'all' && f[2] != null ? ' · ' + compact(f[2]) : '');
}

const MB = {
  view: 'tracks', // 'tracks' | 'lyrics' | 'artists'
  filter: 'all', // 'all' | 'review' | 'gaps' | 'suggestions'
  sort: 'least', // 'least' | 'most'
  q: '',
  offset: 0,
  limit: 100,
  data: null,
  loading: false,
  error: null,
  lastLive: false,
  sel: new Set(),
  activeName: null,
  inspectSingle: false,
  lookupByArtist: new Map(),
  // Active long-running sync/research RPC call
  runId: null,
  runKind: null, // 'sync' | 'research'
  runUnsub: null,
  runProgress: null,
};

let searchTimer = null;

function uid(prefix) {
  return prefix + '_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 7);
}

// ── Cover art in the tag editor (4.2.0) ──

const COVER_MAX = 1200;

/// Makes an image the user picked, dropped, pasted or found into a JPEG of at
/// most 1200 px a side, here on the Mac. A JPEG already that small goes as is.
async function prepareCover(blob) {
  if (!blob || !/^image\//.test(blob.type || '')) throw new Error('That isn’t an image');
  let bmp;
  try { bmp = await createImageBitmap(blob); } catch (_) { throw new Error('Couldn’t read that image'); }
  const w = bmp.width, h = bmp.height;
  if (!w || !h) { bmp.close(); throw new Error('Couldn’t read that image'); }
  if (blob.type === 'image/jpeg' && Math.max(w, h) <= COVER_MAX && blob.size <= 1500000) {
    bmp.close();
    return {blob, w, h};
  }
  const k = Math.min(1, COVER_MAX / Math.max(w, h));
  const cw = Math.max(1, Math.round(w * k)), ch = Math.max(1, Math.round(h * k));
  const c = document.createElement('canvas');
  c.width = cw; c.height = ch;
  const g = c.getContext('2d');
  // Transparent PNGs get a white background, as JPEG has no transparency.
  g.fillStyle = '#fff'; g.fillRect(0, 0, cw, ch);
  g.imageSmoothingQuality = 'high';
  g.drawImage(bmp, 0, 0, cw, ch);
  bmp.close();
  const out = await new Promise(res => c.toBlob(res, 'image/jpeg', 0.9));
  if (!out) throw new Error('Couldn’t convert that image');
  return {blob: out, w: cw, h: ch};
}

/// The cover part of the tag editor: what the tracks have now, and the
/// change (a new image, or none) the user has lined up.
function coverSection(tracks, {single, names, alwaysAllowCover = false, onPasteCheck = null}) {
  const canCover = alwaysAllowCover || rpcCan(app.S, 'meta.cover_options');
  const st = {mode: 'keep', blob: null, w: 0, h: 0, from: '', url: null};
  const first = tracks[0];
  const seed = (first.album || '') + ' ' + (first.artist || '');
  const art = el('div', {class: 'tc-art'});
  const line = el('div', {class: 'x'});
  const note = el('div', {class: 'tiny mute tc-note', hidden: true});
  const input = el('input', {type: 'file', accept: 'image/*', hidden: true});
  const finder = el('div', {class: 'tc-find', hidden: true});
  const keepBtn = btn('Keep current', () => set('keep'), 'ghost', 'undo');
  const removeBtn = btn('Remove', () => set('remove'), 'ghost', 'trash');
  if (!canCover) Object.assign(removeBtn, {disabled: true, title: 'Update Mai An on the phone to remove covers'});
  const findBtn = btn('Find online…', () => {
    finder.hidden = !finder.hidden;
    if (!finder.hidden) findCovers(finder, names(), useUrl);
  }, 'ghost', 'search');
  if (!canCover) Object.assign(findBtn, {disabled: true, title: 'Update Mai An on the phone to find covers'});

  const folderNote = tracks.some(t => t.folderCover)
    ? (single ? 'This folder' : 'A folder') + ' also has a cover image file, which the phone shows when a track has no cover of its own.'
    : '';

  function draw() {
    if (st.url) { URL.revokeObjectURL(st.url); st.url = null; }
    let tile;
    if (st.mode === 'new') {
      st.url = URL.createObjectURL(st.blob);
      tile = el('div', {class: 'cover'}, el('img', {src: st.url, alt: ''}));
      line.replaceChildren(el('b', {}, 'New: '), st.w + '×' + st.h + (st.from ? ' · ' + st.from : ''),
        Math.max(st.w, st.h) < 500 ? el('span', {class: 'tc-warn'}, ' · small, may look soft') : '');
    } else if (st.mode === 'remove') {
      tile = el('div', {class: 'cover'}, placeholder(seed, {glyph: 'x'}));
      line.textContent = single ? 'The embedded cover will be removed.' : 'Embedded covers will be removed from ' + nTracks(tracks.length) + '.';
    } else {
      tile = coverArt(first.coverRef || first.path || '', {seed, lazy: false});
      line.textContent = single ? 'Drop, paste, choose, or search online to replace.'
        : 'First track’s cover. Drop or paste to apply to all ' + nTracks(tracks.length) + '.';
    }
    art.replaceChildren(tile);
    keepBtn.hidden = st.mode === 'keep';
    removeBtn.hidden = st.mode === 'remove';
    note.textContent = st.mode === 'remove' && folderNote ? folderNote : '';
    note.hidden = !note.textContent;
  }
  function set(mode) { st.mode = mode; if (mode !== 'new') st.blob = null; draw(); }

  async function useBlob(blob, from) {
    try {
      const c = await prepareCover(blob);
      Object.assign(st, {mode: 'new', blob: c.blob, w: c.w, h: c.h, from});
      draw();
    } catch (e) {
      notify(e.message || 'Couldn’t use that image', {kind: 'problem'});
    }
  }
  async function useUrl(urls, from) {
    for (const u of urls) {
      try {
        const r = await fetch(extCover(u));
        if (!r.ok) continue;
        const b = await r.blob();
        if (!/^image\//.test(b.type)) continue;
        await useBlob(b, from);
        return true;
      } catch (_) {}
    }
    notify('Couldn’t fetch that cover through the phone', {kind: 'problem'});
    return false;
  }

  input.addEventListener('change', () => {
    const f = input.files && input.files[0];
    input.value = '';
    if (f) useBlob(f, f.name);
  });

  const node = el('div', {class: 'tc'},
    el('div', {class: 'tc-row'},
      art,
      el('div', {class: 'grow stack-s'},
        el('div', {class: 't'}, 'Cover art'),
        line,
        note,
        el('div', {class: 'btns'}, input, btn('Choose…', () => input.click(), 'ghost', 'folder'), findBtn, removeBtn, keepBtn),
      ),
    ),
    finder,
  );
  node.addEventListener('dragover', e => {
    if (![...(e.dataTransfer && e.dataTransfer.types || [])].includes('Files')) return;
    e.preventDefault(); e.stopPropagation();
    node.classList.add('drop');
  });
  node.addEventListener('dragleave', e => { if (!node.contains(e.relatedTarget)) node.classList.remove('drop'); });
  node.addEventListener('drop', e => {
    e.preventDefault(); e.stopPropagation();
    node.classList.remove('drop');
    const f = [...(e.dataTransfer.files || [])].find(f => /^image\//.test(f.type));
    if (f) useBlob(f, f.name); else notify('Drop an image file', {kind: 'problem'});
  });
  const onPaste = e => {
    if (onPasteCheck && !onPasteCheck()) return;
    const items = [...((e.clipboardData && e.clipboardData.items) || [])];
    const it = items.find(i => i.kind === 'file' && /^image\//.test(i.type));
    if (!it) return;
    // Text fields keep their own paste unless an image is on the clipboard.
    e.preventDefault();
    const f = it.getAsFile();
    if (f) useBlob(f, 'pasted image');
  };
  document.addEventListener('paste', onPaste);
  draw();
  return {
    node,
    st,
    dispose() {
      document.removeEventListener('paste', onPaste);
      if (st.url) URL.revokeObjectURL(st.url);
    },
  };
}

/// Cover choices for [album] by [artist] from MusicBrainz / Cover Art
/// Archive (Qobuz and Deezer were removed in 5.3).
async function findCovers(box, {album, artist}, use) {
  box.replaceChildren();
  if (!album) {
    box.append(el('div', {class: 'tiny mute'}, 'Fill in the album name to look for covers.'));
    return;
  }
  const section = name => {
    const msg = el('div', {class: 'tiny mute'}, 'Looking…');
    const grid = el('div', {class: 'tc-grid'});
    box.append(el('div', {class: 'tc-src'}, el('div', {class: 'tiny strong'}, name), msg, grid));
    return {msg, grid};
  };
  const tile = (grid, thumb, fulls, title, sub, from) => {
    const im = el('img', {src: extCover(thumb), alt: '', loading: 'lazy', decoding: 'async'});
    const b = el('button', {class: 'tc-opt', type: 'button', title: [title, sub].filter(Boolean).join(' · ')},
      el('div', {class: 'cover'}, im),
      el('div', {class: 'tiny ell'}, title || ''),
      el('div', {class: 'tiny mute ell'}, sub || ''));
    im.addEventListener('error', () => b.remove());
    b.addEventListener('click', async () => {
      for (const o of grid.parentNode.parentNode.querySelectorAll('.tc-opt.on')) o.classList.remove('on');
      b.classList.add('on', 'busy');
      const ok = await use(fulls, from);
      b.classList.remove('busy');
      if (!ok) b.classList.remove('on');
    });
    grid.append(b);
  };
  const mb = section('MusicBrainz · Cover Art Archive');
  const jobs = [(async () => {
    try {
      let opts = [];
      const macRes = await post('/api/meta/covers/search', {album, artist}).catch(() => null);
      if (macRes && macRes._ok && Array.isArray(macRes.options) && macRes.options.length) {
        opts = macRes.options;
      } else if (rpcCan(app.S, 'meta.cover_options')) {
        const r = await rpcCall('meta.cover_options', {album, artist}, {timeoutMs: 25000});
        opts = (r && r.options) || [];
      }
      mb.msg.textContent = opts.length ? '' : 'Nothing found.';
      for (const o of opts) {
        tile(mb.grid, o.thumb, [o.full, o.thumb], o.title, [o.artist, o.year, o.type].filter(Boolean).join(' · '), 'MusicBrainz');
      }
    } catch (e) {
      mb.msg.textContent = e.message || 'MusicBrainz couldn’t be reached.';
    }
  })()];
  await Promise.all(jobs);
}

// ── Track Tag Editor Sheet (called from Library single or batch selection) ──
/// [artworkOnly] shows just the cover part (Library's "Change album artwork…").
export async function openTrackTagEditor(paths, {artworkOnly = false} = {}) {
  if (!paths || !paths.length) return;
  if (!rpcCan(app.S, 'meta.track_tags') || !rpcCan(app.S, 'meta.apply')) {
    notify('Connect the phone (with Mai An updated) to edit track tags', {kind: 'problem'});
    return;
  }
  const single = paths.length === 1;
  let cover = null;
  const sheet = openSheet({
    title: artworkOnly ? 'Change album artwork' : single ? 'Edit track tags' : 'Batch edit ' + nTracks(paths.length),
    subtitle: artworkOnly ? 'The cover is written into ' + (single ? 'the audio file' : 'each of the ' + nTracks(paths.length)) + ' on the phone.'
      : 'Tags are written directly to the audio files on the phone.',
    width: 'min(560px, 95vw)',
    body: el('div', {class: 'empty'}, icon('file'), el('b', {}, 'Loading tags from the phone…')),
    onClose: () => { if (cover) cover.dispose(); },
  });

  let loaded;
  try {
    loaded = await rpcCall('meta.track_tags', {paths: paths.slice(0, 200)}, {timeoutMs: 12000});
  } catch (e) {
    sheet.setBody(notice('bad', 'alert', e.message || 'Could not load tags from the phone'));
    sheet.setActions([btn('Close', () => sheet.close(), 'ghost')]);
    return;
  }

  const tracks = (loaded && loaded.tracks) || [];
  let baseRev = loaded.rev;
  if (!tracks.length) {
    sheet.setBody(notice('warn', 'alert', 'None of the selected tracks were found in the phone library.'));
    sheet.setActions([btn('Close', () => sheet.close(), 'ghost')]);
    return;
  }

  const common = key => {
    const first = tracks[0][key] ?? '';
    return tracks.every(t => String(t[key] ?? '') === String(first)) ? String(first) : '';
  };

  const fields = {};
  const makeInput = (key, label, {type = 'text', placeholder = '', disabled = false} = {}) => {
    const val = single ? String(tracks[0][key] ?? '') : common(key);
    const ph = !single && val === '' ? 'Mixed values — leave blank to keep existing' : placeholder;
    const inp = el('input', {
      type,
      value: val,
      placeholder: ph,
      disabled,
      'aria-label': label,
    });
    fields[key] = {input: inp, initial: val};
    return el('div', {class: 'tag-field'},
      el('label', {class: 'small strong'}, label),
      inp,
    );
  };

  const fieldVal = (k, fallback) => {
    const f = fields[k];
    const v = f ? f.input.value.trim() : '';
    return v || fallback;
  };
  cover = coverSection(tracks, {
    single,
    names: () => ({
      album: fieldVal('album', common('album')),
      artist: fieldVal('albumartist', '') || fieldVal('artist', common('albumartist') || common('artist')),
    }),
  });

  const nonWritable = tracks.filter(t => !t.tagWritable);
  const conflictBox = el('div', {style: 'margin-top:12px'});

  const form = artworkOnly ? el('div', {class: 'stack'},
    el('div', {class: 'small'}, el('b', {}, common('album') || 'Album'), common('albumartist') || common('artist') ? ' · ' + (common('albumartist') || common('artist')) : ''),
    cover.node,
    conflictBox,
  ) : el('div', {class: 'stack'},
    single ? el('div', {class: 'tiny mute mono ell', title: tracks[0].path}, tracks[0].path) : null,
    nonWritable.length ? notice('warn', 'alert',
      nonWritable.length === tracks.length
        ? 'File format is not directly tag-writable or missing on disk; changes will update the library database.'
        : nonWritable.length + ' of ' + tracks.length + ' tracks are not directly tag-writable on disk and will only update the library database.') : null,
    single ? makeInput('title', 'Title') : null,
    makeInput('artist', 'Artist'),
    makeInput('albumartist', 'Album artist'),
    makeInput('album', 'Album'),
    makeInput('genre', 'Genre', {placeholder: 'e.g. Electronic, Ambient'}),
    el('div', {class: 'grid g3'},
      makeInput('year', 'Year', {placeholder: 'YYYY'}),
      single ? makeInput('tracknumber', 'Track #', {type: 'text', placeholder: '1'}) : null,
      single ? makeInput('discnumber', 'Disc #', {type: 'text', placeholder: '1'}) : null,
    ),
    cover.node,
    conflictBox,
  );

  sheet.setBody(form);

  const saveBtn = btn('Apply to phone', async () => {
    const patch = {};
    for (const [k, f] of Object.entries(fields)) {
      const v = f.input.value.trim();
      if (single) {
        if (v !== f.initial.trim()) patch[k] = v;
      } else {
        if (v !== '' && v !== f.initial.trim()) patch[k] = v;
      }
    }
    const cv = cover.st;
    const coverChange = cv.mode === 'new' || cv.mode === 'remove';
    if (!Object.keys(patch).length && !coverChange) {
      notify('No changes to apply');
      return;
    }

    const ok = await confirmAction('metadata.apply_batch', {
      vars: {count: String(tracks.length)},
      fallback: {
        title: 'Write metadata to audio files?',
        message: 'Writes edits for ' + nTracks(tracks.length) + ' to the audio files on the phone and updates the library.',
        confirm: 'Apply',
        cancel: 'Cancel',
      },
    });
    if (!ok) return;

    saveBtn.disabled = true;
    conflictBox.replaceChildren();
    try {
      if (cv.mode === 'new') {
        const up = await uploadRpcBlob(cv.blob, cv.blob.type || 'image/jpeg');
        patch.coverBlob = up.handle;
      } else if (cv.mode === 'remove') {
        patch.coverRemove = true;
      }
      const edits = tracks.map(t => ({
        path: t.path,
        set: {...patch},
        expected: {
          title: t.title,
          artist: t.artist,
          albumartist: t.albumartist,
          album: t.album,
          year: t.year,
          genre: t.genre,
          tracknumber: t.tracknumber,
        },
      }));
      // Rewriting each file to embed a cover takes a while on big albums.
      const timeoutMs = coverChange ? Math.min(300000, 60000 + 4000 * tracks.length) : 60000;
      const res = await rpcCall('meta.apply', {edits, baseRev}, {timeoutMs});
      baseRev = res.rev;
      const conflicts = res.conflicts || [];
      const errors = res.errors || [];
      const applied = res.applied || [];
      if (coverChange) forgetCovers(res.covers || applied);
      if (conflicts.length || errors.length) {
        renderConflicts(conflictBox, conflicts, errors, () => {
          sheet.close();
          openTrackTagEditor(paths);
        });
        if (applied.length) {
          notify('Applied to ' + nTracks(applied.length) + ' · ' + conflicts.length + ' conflict(s) skipped', {kind: 'problem'});
        } else {
          notify('Conflicts found — nothing was overwritten', {kind: 'problem'});
        }
      } else {
        notify((artworkOnly ? 'Changed the cover of ' : 'Updated tags for ') + nTracks(applied.length));
        sheet.close();
      }
    } catch (e) {
      if (e.code === 'conflict') {
        const d = e.details || {};
        renderConflicts(conflictBox, d.conflicts || [], [], () => {
          sheet.close();
          openTrackTagEditor(paths);
        }, 'Metadata changed on the phone since you opened this editor. Reload to review.');
        notify('Metadata changed on the phone', {kind: 'problem'});
      } else {
        notify(e.message || 'Could not write tags', {kind: 'problem'});
      }
    } finally {
      saveBtn.disabled = false;
    }
  }, 'primary', 'check');

  sheet.setActions([
    btn('Cancel', () => sheet.close(), 'ghost'),
    saveBtn,
  ]);
}

function renderConflicts(box, conflicts, errors, onReload, bannerText) {
  const kids = [];
  if (bannerText) {
    kids.push(notice('warn', 'alert', bannerText, btn('Reload from phone', onReload, 'ghost', 'refresh')));
  }
  for (const c of conflicts) {
    const fieldLines = (c.fields || []).map(f =>
      el('div', {class: 'tiny'}, el('b', {}, f.field + ': '), 'The computer saw “' + (f.expected ?? '') + '”, phone now has “' + (f.actual ?? '') + '”'));
    kids.push(notice('warn', 'alert', el('div', {},
      el('b', {}, c.title || c.path),
      el('div', {class: 'tiny mute'}, c.reason || 'Conflict — not overwritten'),
      ...fieldLines,
    )));
  }
  for (const er of errors) {
    kids.push(notice('bad', 'alert', el('div', {}, el('b', {}, er.path), el('div', {class: 'tiny'}, er.error))));
  }
  if (!bannerText && conflicts.length) {
    kids.push(el('div', {class: 'btns', style: 'margin-top:8px'}, btn('Reload tags from phone', onReload, 'ghost', 'refresh')));
  }
  box.replaceChildren(...kids);
}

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
  songCache: new Map(), // songId -> /api/song detail
  mbCache: new Map(), // songId -> MusicBrainz lookup
};

let mtSearchTimer = null;
let activeTrackCover = null;
let activeTrackSave = null;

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
  if (d.by) return ['on', d.by + ' does this for all your devices'];
  if (!d.on) return ['', 'Off. Nothing is looked up, and nothing changes'];
  if (d.state === 'covers') return ['spin', 'First reading the covers in your files' + (d.read > 1 ? ': ' + compact(d.read) + ' so far' : '')];
  if (d.state === 'review') return ['busy', 'The first ' + compact(d.looked) + ' songs are done. Paused until you say to go on'];
  if (d.state === 'waiting') return ['wait', 'The services are busy or out of reach. It tries again by itself'];
  if (d.state === 'working') return ['spin', d.now ? 'Just checked ' + d.now : 'Looking songs up'];
  if (d.waiting > 0) return ['spin', 'Starts in a moment'];
  return ['on', 'All songs checked. New ones are looked up as they arrive'];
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
  const sw = el('input', {type: 'checkbox', checked: d.on, 'aria-label': 'Fill in missing details', onchange: e => loadFacts({on: e.target.checked})});
  morphKids(slot, el('div', {class: 'card facts'},
    el('div', {class: 'facts-top'},
      factsMark(mark),
      el('div', {class: 'facts-t'},
        el('b', {}, 'Fill in missing details'),
        el('div', {class: 'small mute ell', title: words}, words)),
      found ? btn('See what was found', openFacts, 'ghost') : null,
      here && d.state === 'review' ? btn('Keep going', () => loadFacts({go: true}), 'primary') : null,
      el('label', {class: 'switch', title: 'Looks songs up on MusicBrainz, Deezer and iTunes by name, and fills in what is missing when they agree. Covers and artist pictures come from Deezer and the Cover Art Archive. Music files are not changed.'}, sw, el('span', {}))),
    here && d.songs ? factsBar(checked, d.songs, 'Songs checked') : null,
    here && d.songs ? el('div', {class: 'facts-sum small'},
      el('span', {}, compact(checked) + ' of ' + compact(d.songs) + ' songs checked' + (d.waiting && d.state !== 'waiting' ? ' · ' + lookupTime(d.waiting) + (d.state === 'review' ? ' for the rest' : ' left') : '')),
      el('span', {class: 'mute'}, found ? 'Found: ' + found : checked && d.looked ? 'Nothing found yet' : '')) : null));
}

const plural = (n, one) => compact(n) + ' ' + one + (n === 1 ? '' : 's');
/// "12 songs, 3 covers, 1 artist picture", or '' for nothing.
export function foundText(d) {
  return [d.filled ? plural(d.filled, 'song') : '', d.covers ? plural(d.covers, 'cover') : '',
    d.pictures ? plural(d.pictures, 'artist picture') : ''].filter(Boolean).join(', ');
}

/// A picture the library keeps, by its key.
function thumb(key, round) {
  return el('img', {src: coverUrl(key), alt: '', loading: 'lazy', width: 48, height: 48, style: 'object-fit:cover;flex:none;border-radius:' + (round ? '50%' : '6px')});
}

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
    subtitle: 'Only what was missing was filled in. Details need independent sources that agree; a cover or picture needs one exact match. All of it is kept in the library, not in your music files. What you undo stays empty.',
    onClose: () => loadMetaSongs({silent: true}),
  });
  const draw = () => {
    const d = MF.data || {}, rows = d.recent || [], art = d.art || [], any = rows.length || art.length;
    const head = (text, on) => on ? el('h3', {style: 'margin:14px 0 4px'}, text) : null;
    sheet.setBody(any ? [
      head('Covers and artist pictures', art.length),
      ...art.map(a => el('div', {class: 'item'}, thumb(a.hash, !a.title),
        el('div', {class: 't'}, el('b', {}, a.title || a.artist), el('small', {}, a.title ? a.artist : 'Artist')),
        el('div', {class: 'end'}, btn('Undo', () => undone({undo: a.uid}, 'Undone'), 'ghost small', 'undo')))),
      head('Details', rows.length),
      ...rows.map(f => el('div', {class: 'item'},
        el('div', {class: 't'}, el('b', {}, [f.artist, f.title].filter(Boolean).join(' – ')),
          el('small', {}, line(f)), el('small', {class: 'mute'}, agoMs(f.at * 1000))),
        el('div', {class: 'end'}, btn('Undo', () => undone({undo: f.uid}, 'Undone'), 'ghost small', 'undo')))),
      d.filled > rows.length ? el('div', {class: 'tiny mute'}, 'The newest ' + rows.length + ' changes are listed.') : null,
    ] : empty('check', 'Nothing filled in', 'What is found shows here, with an Undo beside it.'));
    sheet.setActions([any ? btn('Undo all', async () => {
      const ok = await confirmPrompt({
        title: 'Undo everything filled in?',
        message: 'What was found goes (' + foundText(d) + ') and isn’t looked up again. Anything you typed yourself stays.',
        confirm: 'Undo all', danger: true,
      });
      if (ok) await undone({undoAll: true}, 'Everything filled in was taken back');
    }, 'ghost danger', 'undo') : null, btn('Close', () => sheet.close(), 'ghost')]);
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
      refreshBtn(() => { MT.songCache.clear(); MT.dirtyReload = true; loadMetaSongs({silent: true}); }),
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
          el('div', {class: 'grow'}, el('b', {}, nTracks(MT.selIds.size) + ' selected for batch tag & artwork edit')),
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
      el('div', {class: 'grow'}, el('b', {}, nTracks(MT.selIds.size) + ' selected for batch tag & artwork edit')),
      btn('Clear', () => { MT.selIds.clear(); drawTracksStudio({forceInsp: true}); }, 'ghost small'),
    ) : null),
    table,
    el('div', {class: 'more-row', id: 'metaTracksPag', hidden: !pagKids.length}, ...pagKids),
  );
  const insp = el('aside', {id: 'metaInsp', class: 'card meta-insp', 'aria-label': 'Tag and artwork inspector'});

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

async function applyArtworkToSongs(songIds, coverState) {
  let blobHandle = null;
  const remove = coverState.mode === 'remove';
  if (coverState.mode === 'new') {
    const up = await uploadRpcBlob(coverState.blob, coverState.blob.type || 'image/jpeg');
    blobHandle = up.handle;
  }
  const res = await post('/api/meta/artwork', {songIds, blobHandle, remove});
  if (!res._ok) return {ok: false};
  if (res.refs && res.refs.length) await forgetCovers(res.refs);
  const msgParts = [];
  if (res.written) msgParts.push(res.written + ' file' + (res.written === 1 ? '' : 's') + ' updated on this computer');
  const pPaths = res.phonePaths || [];
  if (pPaths.length && rpcCan(app.S, 'meta.track_tags') && rpcCan(app.S, 'meta.apply')) {
    try {
      const tags = await rpcCall('meta.track_tags', {paths: pPaths.slice(0, 200)}, {timeoutMs: 15000});
      const edits = (tags.tracks || []).map(t => ({
        path: t.path,
        set: remove ? {coverRemove: true} : {coverBlob: blobHandle},
        expected: {title: t.title, artist: t.artist, album: t.album},
      }));
      if (edits.length) {
        const timeoutMs = Math.min(300000, 60000 + 4000 * edits.length);
        const applied = await rpcCall('meta.apply', {edits, baseRev: tags.rev}, {timeoutMs});
        if (applied.covers) await forgetCovers(applied.covers);
        msgParts.push((applied.applied || []).length + ' synced to phone');
      }
    } catch (e) {
      notify('Computer cover saved; phone sync skipped: ' + (e.message || 'offline'), {kind: 'problem'});
    }
  } else if (pPaths.length && !res.written) {
    msgParts.push('connect phone to write artwork to phone files');
  }
  return {ok: true, summary: msgParts.join(' · ') || 'Artwork updated'};
}

function drawTracksInspector() {
  cleanupInspectors();
  activeTrackSave = null;
  const box = $('metaInsp');
  if (!box || !MT.data) return;
  const rows = MT.data.rows || [];
  const rk = r => MT.mode === 'albums' ? r.key : String(r.id);

  // Determine active tracks being edited: either checked batch selection or focused row (or drilled track inside album)
  let songs = [];
  let titleText = '';
  let subText = '';
  let albumRef = null;
  if (MT.selIds.size > 0) {
    const map = new Map();
    for (const r of rows) {
      for (const t of (MT.mode === 'albums' ? (r.tracks || []) : [r])) {
        if (MT.selIds.has(t.id)) map.set(t.id, t);
      }
    }
    songs = [...map.values()];
    titleText = nTracks(songs.length) + ' selected';
    subText = 'Batch edit across selected songs';
  } else {
    const active = rows.find(r => rk(r) === MT.activeKey) || rows[0];
    if (!active) {
      box.replaceChildren(empty('disc', 'Nothing selected', 'Pick an album or track from the catalogue to edit tags and artwork.'));
      return;
    }
    MT.activeKey = rk(active);
    if (MT.mode === 'albums') {
      albumRef = active;
      const drill = MT.drillTrackId ? (active.tracks || []).find(t => t.id === MT.drillTrackId) : null;
      if (drill) {
        songs = [drill];
        titleText = drill.title || 'Untitled';
        subText = [drill.artist, drill.album].filter(Boolean).join(' · ');
      } else {
        songs = active.tracks || [];
        titleText = active.album || 'Untitled album';
        subText = [active.artist, nTracks(songs.length)].filter(Boolean).join(' · ');
      }
    } else {
      songs = [active];
      titleText = active.title || 'Untitled';
      subText = [active.artist, active.album].filter(Boolean).join(' · ');
    }
  }
  if (!songs.length) {
    box.replaceChildren(empty('disc', 'No tracks loaded'));
    return;
  }

  const single = songs.length === 1;
  const first = songs[0];
  const idx = rows.findIndex(r => rk(r) === MT.activeKey);
  const common = key => {
    const v0 = songs[0][key] ?? '';
    return songs.every(s => String(s[key] ?? '') === String(v0)) ? String(v0) : '';
  };

  const fields = {};
  const makeField = (key, label, {placeholder = '', type = 'text', inputmode = null} = {}) => {
    const val = single ? String(first[key] ?? '') : common(key);
    const ph = !single && val === '' ? 'Mixed — leave blank to keep' : placeholder;
    const inp = el('input', {type, value: val, placeholder: ph, inputmode, 'aria-label': label});
    fields[key] = {input: inp, initial: val};
    return el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, label), inp);
  };

  let renumber = false;
  let startTrack = 1;
  let renumberBox = null;
  if (!single) {
    const chk = el('input', {type: 'checkbox', onchange: e => { renumber = e.target.checked; numInp.disabled = !renumber; }});
    const numInp = el('input', {type: 'number', value: '1', min: '1', style: 'width:72px', disabled: true, oninput: e => { startTrack = Math.max(1, parseInt(e.target.value, 10) || 1); }});
    renumberBox = el('div', {class: 'row', style: 'gap:8px;align-items:center;flex-wrap:wrap'},
      el('label', {class: 'row', style: 'gap:6px;cursor:pointer'}, chk, el('span', {class: 'small'}, 'Renumber tracks sequentially from')),
      numInp,
    );
  }

  const fieldVal = (k, fb) => {
    const f = fields[k];
    const v = f ? f.input.value.trim() : '';
    return v || fb;
  };
  const cover = coverSection(
    songs.map(s => ({path: s.phonePath || '', coverRef: s.coverRef || ('song:' + s.id), album: s.album, artist: s.artist, folderCover: false})),
    {
      single,
      alwaysAllowCover: true,
      onPasteCheck: () => onMeta() && MB.view === 'tracks',
      names: () => ({
        album: fieldVal('album', common('album')),
        artist: fieldVal('album_artist', '') || fieldVal('artist', common('album_artist') || common('artist')),
      }),
    },
  );
  activeTrackCover = cover;

  const extraBox = el('div', {class: 'stack'});
  const mbBox = el('div', {class: 'stack'});

  const doMbLookup = async () => {
    if (!single) return;
    mbBox.replaceChildren(el('div', {class: 'small mute'}, 'Looking up on MusicBrainz…'));
    const r = await post('/api/lookup/musicbrainz', {id: first.id}).catch(() => ({_ok: false}));
    if (!r._ok) { mbBox.replaceChildren(); return; }
    if (!r.match) {
      mbBox.replaceChildren(notice('', 'info', r.why || 'No matching MusicBrainz recording found.'));
      return;
    }
    const m = r.match;
    const boxes = (r.facts || []).map(f => ({f, box: el('input', {type: 'checkbox', checked: f.pick ? true : null})}));
    mbBox.replaceChildren(notice('acc', 'spark',
      el('div', {class: 'stack-s', style: 'width:100%'},
        el('div', {}, el('b', {}, m.title), ' · ', el('span', {class: 'small mute'}, [m.artist, m.year].filter(Boolean).join(' · '))),
        boxes.length
          ? el('div', {class: 'stack-s'},
              ...boxes.map(({f, box: cb}) => el('label', {class: 'row', style: 'gap:6px;font-size:12px'}, cb, el('b', {}, f.field + ': '), el('span', {}, String(f.value)))),
              el('div', {class: 'btns'},
                btn('Apply ticked', async () => {
                  const ch = {};
                  for (const {f, box: cb} of boxes) if (cb.checked) ch[f.field] = f.value;
                  if (!Object.keys(ch).length) return notify('Tick fields to apply');
                  const res = await post('/api/lookup/use', {id: first.id, changes: ch, source: 'musicbrainz'});
                  if (!res._ok) return;
                  notify('Applied MusicBrainz facts');
                  MT.songCache.delete(first.id);
                  MT.dirtyReload = true;
                  await loadMetaSongs({silent: true});
                }, 'primary small', 'check'),
              ),
            )
          : el('div', {class: 'tiny mute'}, 'Recording matched, all fields already match.'),
      ),
    ));
  };

  if (single) {
    const cached = MT.songCache.get(first.id);
    const drawExtra = d => {
      if (!d) return;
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
          el('div', {class: 'meta-sec-h'}, el('h4', {}, 'Recent edits')),
          ...d.history.slice(0, 4).map(h => el('div', {class: 'row', style: 'gap:6px;align-items:center'},
            el('span', {class: 'tiny grow ell'}, agoMs(h.at * 1000) + ' · ' + Object.keys(h.changes || {}).join(', ')),
            btn('Undo', async () => {
              const r = await post('/api/song/undo', {id: first.id, rev: h.rev});
              if (!r._ok) return;
              notify('Undone');
              MT.songCache.delete(first.id);
              MT.dirtyReload = true;
              await loadMetaSongs({silent: true});
            }, 'ghost small', 'undo'),
          )),
        ));
      }
      extraBox.replaceChildren(...kids);
    };
    if (cached) drawExtra(cached);
    else {
      get('/api/song?ref=' + encodeURIComponent('song:' + first.id)).then(d => {
        if (d && d.id) {
          MT.songCache.set(first.id, d);
          if (onMeta() && MB.view === 'tracks' && $('metaInsp') && box.isConnected) drawExtra(d);
        }
      }).catch(() => {});
    }
  }

  const saveAll = async () => {
    const changes = {};
    for (const [k, f] of Object.entries(fields)) {
      const v = f.input.value.trim();
      if (single) {
        if (v !== f.initial.trim()) changes[k] = v;
      } else {
        if (v !== '' && v !== f.initial.trim()) changes[k] = v;
      }
    }
    const cv = cover.st;
    const coverChanged = cv.mode === 'new' || cv.mode === 'remove';
    const hasTagEdit = Object.keys(changes).length > 0 || renumber;
    if (!hasTagEdit && !coverChanged) {
      notify('No changes to save');
      return;
    }

    const ids = songs.map(s => s.id);
    if (hasTagEdit) {
      if (single) {
        const r = await post('/api/song/edit', {id: first.id, changes});
        if (!r._ok) return;
      } else {
        const r = await post('/api/meta/song/batch', {ids, changes, renumber, startTrack});
        if (!r._ok) return;
      }
      for (const id of ids) MT.songCache.delete(id);
    }

    let artMsg = '';
    if (coverChanged) {
      const ar = await applyArtworkToSongs(ids, cv);
      if (!ar.ok) return;
      artMsg = ar.summary;
    }

    notify([hasTagEdit ? 'Saved ' + nTracks(ids.length) : null, artMsg].filter(Boolean).join(' · '));
    MT.dirtyReload = true;
    await loadMetaSongs({silent: true});
  };
  activeTrackSave = saveAll;

  const head = el('div', {class: 'meta-insp-head'},
    el('div', {class: 'grow', style: 'min-width:0'},
      albumRef && MT.drillTrackId
        ? el('div', {style: 'margin-bottom:4px'}, btn('← Back to ' + (albumRef.album || 'album'), () => { MT.drillTrackId = null; drawTracksInspector(); }, 'ghost small'))
        : null,
      el('h3', {class: 'ell', title: titleText}, titleText),
      el('div', {class: 'tiny mute ell'}, subText),
    ),
    !MT.selIds.size ? el('div', {class: 'row', style: 'gap:4px;flex:none'},
      Object.assign(btn('', () => stepTrackItem(-1), 'ghost icon small', 'up'), {disabled: idx <= 0, title: 'Previous (↑)'}),
      Object.assign(btn('', () => stepTrackItem(1), 'ghost icon small', 'down'), {disabled: idx < 0 || idx >= rows.length - 1, title: 'Next (↓)'}),
    ) : null,
  );

  const albumTrackList = albumRef && !MT.drillTrackId && !MT.selIds.size && songs.length > 1
    ? el('div', {class: 'meta-sec'},
        el('div', {class: 'meta-sec-h'}, el('h4', {}, 'Tracks on album (' + songs.length + ')'), el('span', {class: 'tiny mute'}, 'Click a track to inspect')),
        el('div', {class: 'meta-lrc-box', style: 'max-height:170px'},
          ...songs.map(t => el('button', {
            class: 'row between',
            type: 'button',
            style: 'border:0;background:none;padding:4px 6px;border-radius:6px;text-align:left;width:100%',
            onclick: () => { MT.drillTrackId = t.id; drawTracksInspector(); },
          },
            el('span', {class: 'small ell grow'}, (t.track_no ? t.track_no + '. ' : '') + (t.title || 'Untitled')),
            el('span', {class: 'tiny mute num'}, t.duration ? mmss(t.duration) : ''),
          )),
        ),
      )
    : null;

  box.replaceChildren(
    head,
    cover.node,
    single ? makeField('title', 'Title') : null,
    el('div', {class: 'meta-grid2'},
      makeField('artist', 'Artist'),
      makeField('album_artist', 'Album artist'),
    ),
    makeField('album', 'Album'),
    el('div', {class: 'meta-grid2'},
      makeField('genre', 'Genre', {placeholder: 'e.g. Electronic, Ambient'}),
      makeField('year', 'Year', {placeholder: 'YYYY'}),
    ),
    single
      ? el('div', {class: 'meta-grid2'},
          makeField('track_no', 'Track #', {inputmode: 'numeric', placeholder: '1'}),
          makeField('disc_no', 'Disc #', {inputmode: 'numeric', placeholder: '1'}),
        )
      : renumberBox,
    el('div', {class: 'meta-grid2'},
      makeField('composer', 'Composer'),
      makeField('isrc', 'ISRC'),
    ),
    single ? el('div', {class: 'meta-sec'},
      el('div', {class: 'meta-sec-h'}, el('h4', {}, 'MusicBrainz lookup'), btn('Find on MusicBrainz', doMbLookup, 'ghost small', 'search')),
      mbBox,
    ) : null,
    albumTrackList,
    extraBox,
    el('div', {class: 'meta-insp-foot'},
      el('span', {class: 'tiny mute'}, '⌘S to save · Drop or paste cover'),
      btn(single ? 'Save track' : 'Apply to ' + nTracks(songs.length), saveAll, 'primary small', 'check'),
    ),
  );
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

function cleanupInspectors() {
  if (activeTrackCover) {
    activeTrackCover.dispose();
    activeTrackCover = null;
  }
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
  if (MB.view === 'lyrics') {
    if (activeTrackCover) { activeTrackCover.dispose(); activeTrackCover = null; }
    renderLyricsStudio(s);
    return;
  }
  cleanupInspectors();

  const canWb = rpcCan(s, 'meta.workbench');
  if (canWb && !MB.lastLive) {
    MB.data = null;
    MB.error = null;
  }
  MB.lastLive = canWb;

  if (!canWb) {
    fill('metaKpis');
    fill('metaHeadRight');
    const why = app.live
      ? app.live.name + ' needs an update to expose the Artist Workbench over the live link.'
      : 'Connect the phone (or switch to Albums & Tracks / Lyrics) to audit artists, edit genres/countries, and run lookups.';
    fill('metaBody', el('div', {class: 'card'}, empty('spark', 'Artist workbench is offline', why)));
    return;
  }

  if (!MB.data && !MB.loading && !MB.error) {
    loadWorkbench();
    return;
  }
  const ae = document.activeElement;
  if (ae && $('metaBody').contains(ae) && /INPUT|SELECT|TEXTAREA/.test(ae.tagName)) {
    return;
  }
  if (!$('metaBody').children.length) drawWorkbench();
}

async function loadWorkbench({refresh = false, silent = false} = {}) {
  if (MB.loading) return;
  MB.loading = true;
  MB.error = null;
  if (!silent && !MB.data) {
    fill('metaBody', el('div', {class: 'card'}, empty('spark', 'Loading Metadata Workbench…', 'Auditing artist genres, countries, and review items on the phone.')));
  }
  try {
    MB.data = await rpcCall('meta.workbench', {
      filter: MB.filter,
      sort: MB.sort,
      q: MB.q,
      offset: MB.offset,
      limit: MB.limit,
      refresh,
    }, {timeoutMs: 25000});
    const visibleNames = new Set((MB.data.artists || []).map(a => a.artist_name));
    for (const n of [...MB.sel]) if (!visibleNames.has(n)) MB.sel.delete(n);
  } catch (e) {
    // The phone left or changed how it connects mid-read: no error, it's
    // read again once it's back.
    if (e.code !== 'offline') MB.error = e.message || 'Could not load Metadata Workbench';
  } finally {
    MB.loading = false;
    if (onMeta() && MB.view === 'artists') drawWorkbench();
  }
}

async function runArtistAction(params, msg) {
  try {
    await rpcCall('meta.artist_action', params, {timeoutMs: 15000});
    if (msg) notify(msg);
    MB.sel.clear();
    MB.dirtyReload = true;
    await loadWorkbench({refresh: true, silent: true});
    return true;
  } catch (e) {
    notify(e.message || 'Metadata action failed', {kind: 'problem'});
    return false;
  }
}

function paintArtistRunCard() {
  const slot = $('mbRunCard');
  if (!slot) return;
  if (!MB.runId || !MB.runProgress) {
    if (slot.firstChild) slot.replaceChildren();
    return;
  }
  const pr = MB.runProgress;
  const p = pr.total ? pctOf(pr.cur || 0, pr.total) : 0;
  const sub = MB.runKind === 'sync'
    ? (pr.cur || 0) + ' / ' + (pr.total || '?') + ' · ' + (pr.name || '') + ' (' + (pr.ok || 0) + ' matched)'
    : (pr.cur || 0) + ' / ' + (pr.total || '?') + ' · ' + (pr.name || '') + (pr.searching ? ' (searching web…)' : ' (' + (pr.found || 0) + ' found)');
  const titleText = MB.runKind === 'sync' ? 'Syncing artist metadata…' : 'AI metadata research…';
  let card = slot.firstChild;
  if (!card) {
    const bar = el('div', {class: 'bar blue' + (!pr.total ? ' indet' : ''), style: 'margin-top:8px'}, el('i', {}));
    if (pr.total) bar.firstChild.style.width = p + '%';
    card = el('div', {class: 'card', style: 'margin-bottom:14px'},
      el('div', {class: 'row between'},
        el('div', {class: 'grow'}, el('b', {id: 'mbRunTitle'}, titleText), el('div', {class: 'small mute', id: 'mbRunSub'}, sub)),
        btn('Cancel', () => rpcCancel(MB.runId), 'ghost danger'),
      ),
      bar,
    );
    slot.replaceChildren(card);
  } else {
    const tEl = $('mbRunTitle'), sEl = $('mbRunSub'), bEl = card.querySelector('.bar');
    if (tEl && tEl.textContent !== titleText) tEl.textContent = titleText;
    if (sEl && sEl.textContent !== sub) sEl.textContent = sub;
    if (bEl) {
      bEl.className = 'bar blue' + (!pr.total ? ' indet' : '');
      if (pr.total && bEl.firstChild) bEl.firstChild.style.width = p + '%';
    }
  }
}

async function startStreamedJob(kind, method, params) {
  if (MB.runId) return;
  const id = uid(kind);
  MB.runId = id;
  MB.runKind = kind;
  MB.runProgress = {cur: 0, total: 0, name: 'Starting…'};
  if (app.events) {
    MB.runUnsub = app.events.onRpcEvent(id, data => {
      MB.runProgress = data;
      if (onMeta() && MB.view === 'artists') {
        if ($('mbRunCard')) paintArtistRunCard();
        else drawWorkbench();
      }
    });
  }
  drawWorkbench();
  try {
    const res = await rpcCall(method, params, {timeoutMs: 120000, id});
    if (kind === 'sync') {
      notify('Sync done · ' + (res.ok || 0) + ' matched');
    } else {
      notify('AI research done · ' + (res.found || 0) + ' suggestion(s)');
    }
  } catch (e) {
    if (e.code === 'cancelled') notify('Stopped');
    else notify(e.message || (kind + ' failed'), {kind: 'problem'});
  } finally {
    if (MB.runUnsub) { MB.runUnsub(); MB.runUnsub = null; }
    MB.runId = null;
    MB.runKind = null;
    MB.runProgress = null;
    MB.dirtyReload = true;
    await loadWorkbench({refresh: true, silent: true});
  }
}

let activeArtistSave = null;

function setArtistFilter(k) {
  if (MB.filter === k) return;
  MB.filter = k;
  MB.offset = 0;
  MB.sel.clear();
  MB.inspectSingle = false;
  loadWorkbench({silent: true});
}

function drawWorkbench({forceInsp = false} = {}) {
  if (MB.error) {
    fill('metaKpis');
    fill('metaHeadRight');
    fill('metaBody', el('div', {class: 'card'}, empty('alert', 'Could not load Metadata Workbench', MB.error),
      el('div', {class: 'btns', style: 'justify-content:center;margin-top:10px'}, btn('Try again', () => loadWorkbench({refresh: true}), 'primary', 'refresh'))));
    return;
  }
  const d = MB.data;
  if (!d) return;

  const counts = d.counts || {};
  const cov = d.coverage || {};
  const totalArtists = counts.all ?? cov.total_artists ?? cov.total ?? 0;
  const enriched = cov.placeable ?? cov.complete ?? cov.enriched ?? Math.max(0, totalArtists - (counts.gaps || 0));
  const pct = totalArtists ? Math.round((enriched / totalArtists) * 100) : 0;
  const running = !!(MB.runId || d.syncing || d.researching);

  morphKids($('metaKpis'),
    el('span', {class: 'meta-kpi'}, el('b', {}, String(totalArtists)), ' artists · ' + pct + '% complete'),
  );

  const headSig = 'art|' + d.syncProvider + '|' + (running ? '1' : '0') + '|' + (d.aiReady ? counts.research_targets || 0 : '-');
  const hr = $('metaHeadRight');
  if (hr && hr.dataset.sig !== headSig) {
    hr.dataset.sig = headSig;
    fill('metaHeadRight',
      btn('Sync metadata', () => startStreamedJob('sync', 'meta.sync', {provider: 'musicbrainz'}), 'primary', 'refresh'),
      d.aiReady ? btn('AI Research (' + (counts.research_targets || 0) + ')', () => startStreamedJob('research', 'meta.research', {}), '', 'spark') : null,
      refreshBtn(() => { MB.dirtyReload = true; loadWorkbench({refresh: true}); }),
    );
    if (running) {
      for (const b of $('metaHeadRight').querySelectorAll('button')) b.disabled = true;
    }
  }

  const artists = d.artists || [];
  const prevActive = MB.activeName;
  if (artists.length && (!MB.activeName || !artists.some(a => a.artist_name === MB.activeName))) {
    MB.activeName = artists[0].artist_name;
  } else if (!artists.length) {
    MB.activeName = null;
  }

  const selNames = [...MB.sel];
  const allChecked = artists.length > 0 && artists.every(a => MB.sel.has(a.artist_name));
  const rowNodes = artists.length ? artists.map(a => {
    const name = a.artist_name;
    const checked = MB.sel.has(name);
    const active = name === MB.activeName;
    const flags = a.review || [];
    const sug = a.suggestion;
    const statusKids = [];
    if (flags.length) {
      statusKids.push(badge(flags[0].kind === 'dup' ? 'Duplicate' : flags[0].kind === 'mb' ? 'Check match' : 'Audit flag', 'warn'));
      statusKids.push(el('div', {class: 'tiny mute ell'}, flags[0].text || ''));
    } else if (sug) {
      statusKids.push(badge(sug.origin === 'ai' ? 'AI' : 'From files', 'blue'));
      statusKids.push(el('div', {class: 'tiny mute ell'}, (sug.genres || []).join(', ') + (sug.country ? ' · ' + sug.country : '')));
    } else if (a.source === 'manual') {
      statusKids.push(badge('Manual', 'ok'));
    } else if (a.genres && a.genres.length) {
      statusKids.push(badge(a.source || 'Enriched'));
    } else {
      statusKids.push(badge('Missing', 'bad'));
    }
    return el('tr', {
      class: [checked ? 'sel' : '', active ? 'active' : ''].filter(Boolean).join(' '),
      'data-key': 'ar:' + name,
      'data-artist': name,
      onclick: e => {
        if (e.target.closest('input,button')) return;
        MB.activeName = name;
        MB.inspectSingle = true;
        paintActiveArtistRow();
        drawArtistInspector();
      },
    },
      el('td', {}, el('input', {
        type: 'checkbox',
        checked: checked ? true : null,
        'aria-label': 'Select ' + name,
        onchange: e => {
          if (e.target.checked) { MB.sel.add(name); MB.inspectSingle = false; }
          else MB.sel.delete(name);
          drawWorkbench({forceInsp: true});
        },
      })),
      el('td', {}, el('b', {class: 'ell'}, name)),
      el('td', {}, a.genres && a.genres.length
        ? el('span', {class: 'small'}, a.genres.slice(0, 3).join(', '))
        : el('span', {class: 'small faint'}, a.source_genres && a.source_genres.length ? 'Files: ' + a.source_genres.slice(0, 2).join(', ') : '—')),
      el('td', {class: 'small'}, a.country || '—'),
      el('td', {}, ...statusKids),
      el('td', {class: 'num', style: 'text-align:right'}, String(a.track_count || 0)),
    );
  }) : [el('tr', {'data-key': 'ar-empty'}, el('td', {colspan: 6}, empty('search', 'No artists in this view', 'Try another filter or search term.')))];

  const total = d.total || 0;
  const pagKids = total > MB.limit ? [
    Object.assign(btn('Previous', () => { MB.offset = Math.max(0, MB.offset - MB.limit); loadWorkbench({silent: true}); }, 'ghost'), {disabled: MB.offset <= 0}),
    el('span', {class: 'tiny mute num'}, (MB.offset + 1) + '–' + Math.min(total, MB.offset + artists.length) + ' of ' + total),
    Object.assign(btn('Next', () => { if (MB.offset + MB.limit < total) { MB.offset += MB.limit; loadWorkbench({silent: true}); } }, 'ghost'), {disabled: MB.offset + MB.limit >= total}),
  ] : [];

  const filterPill = () => pillMenu(filterLabel(mbFilters(), MB.filter),
    () => mbFilters().map(([k, l, n]) => pick(l, MB.filter === k, () => setArtistFilter(k), n)),
    {id: 'metaArtFilters', aria: 'Show'});

  if ($('metaArtistsSplit')) {
    paintArtistRunCard();
    setPill($('metaArtFilters'), filterLabel(mbFilters(), MB.filter));
    const ab = $('metaArtBatch');
    if (ab) {
      morphKids(ab, selNames.length ? [
        el('div', {class: 'notice acc', style: 'margin:0 0 10px;align-items:center;padding:8px 12px'},
          icon('check'),
          el('div', {class: 'grow'}, el('b', {}, selNames.length + ' selected')),
          el('div', {class: 'btns'},
            btn('Accept', () => runArtistAction({action: 'accept', artists: selNames}, 'Accepted suggestions'), 'small'),
            btn('Fix', () => runArtistAction({action: 'apply_fixes', artists: selNames}, 'Applied audit fixes'), 'small'),
            btn('Looks right', () => runArtistAction({action: 'looks_right', artists: selNames}, 'Marked looks right'), 'small'),
            btn('Clear', () => { MB.sel.clear(); MB.inspectSingle = false; drawWorkbench({forceInsp: true}); }, 'ghost small'),
          ),
        ),
      ] : []);
    }
    const allChk = $('metaArtAllChk');
    if (allChk) allChk.checked = allChecked;
    morphKids($('metaArtistRows'), ...rowNodes);
    const pg = $('metaArtPag');
    if (pg) { pg.hidden = !pagKids.length; morphKids(pg, ...pagKids); }
    if (forceInsp || MB.dirtyReload || prevActive !== MB.activeName) {
      MB.dirtyReload = false;
      drawArtistInspector();
    }
    return;
  }

  MB.dirtyReload = false;
  const wasQFocused = document.activeElement && document.activeElement.id === 'metaQ';
  const selStart = wasQFocused ? document.activeElement.selectionStart : null;
  const selEnd = wasQFocused ? document.activeElement.selectionEnd : null;

  const qInput = el('input', {
    id: 'metaQ',
    type: 'search',
    value: MB.q,
    placeholder: 'Search artist or genre…',
    style: 'max-width:250px',
    oninput: e => {
      clearTimeout(searchTimer);
      searchTimer = setTimeout(() => { MB.q = e.target.value; MB.offset = 0; loadWorkbench({silent: true}); }, 200);
    },
  });

  const sortBtn = btn(MB.sort === 'least' ? 'Least sure' : 'Most sure', () => {
    MB.sort = MB.sort === 'least' ? 'most' : 'least';
    MB.offset = 0;
    loadWorkbench({silent: true});
  }, 'ghost', 'sort');

  const table = el('table', {class: 'tracks meta-table'},
    el('thead', {}, el('tr', {},
      el('th', {style: 'width:32px'}, el('input', {
        id: 'metaArtAllChk',
        type: 'checkbox',
        checked: allChecked ? true : null,
        'aria-label': 'Select all visible artists',
        onchange: e => {
          if (e.target.checked) artists.forEach(a => MB.sel.add(a.artist_name));
          else { MB.sel.clear(); MB.inspectSingle = false; }
          drawWorkbench({forceInsp: true});
        },
      })),
      el('th', {}, 'Artist'),
      el('th', {}, 'Genres'),
      el('th', {style: 'width:58px'}, 'CC'),
      el('th', {}, 'Status'),
      el('th', {style: 'width:58px;text-align:right'}, 'Tracks'),
    )),
    el('tbody', {id: 'metaArtistRows'}, ...rowNodes),
  );

  const leftCard = el('div', {class: 'card meta-list-card'},
    el('div', {class: 'meta-list-head'}, filterPill(), qInput, el('span', {class: 'grow'}), sortBtn),
    el('div', {id: 'metaArtBatch'}),
    table,
    el('div', {class: 'more-row', id: 'metaArtPag', hidden: !pagKids.length}, ...pagKids),
  );
  const insp = el('aside', {id: 'metaInsp', class: 'card meta-insp', 'aria-label': 'Artist inspector'});

  fill('metaBody',
    el('div', {id: 'mbRunCard'}),
    el('div', {class: 'meta-split', id: 'metaArtistsSplit'}, leftCard, insp),
  );
  paintArtistRunCard();
  if (selNames.length) drawWorkbench({forceInsp: true});
  else drawArtistInspector();

  if (wasQFocused) {
    qInput.focus();
    if (selStart != null && selEnd != null) {
      try { qInput.setSelectionRange(selStart, selEnd); } catch (_) {}
    }
  }
}

function paintActiveArtistRow() {
  const tb = $('metaArtistRows');
  if (!tb) return;
  for (const tr of tb.children) {
    tr.classList.toggle('active', tr.dataset.artist === MB.activeName);
  }
}

function stepArtist(delta) {
  const list = (MB.data && MB.data.artists) || [];
  if (!list.length) return;
  const idx = list.findIndex(a => a.artist_name === MB.activeName);
  const next = idx < 0 ? 0 : Math.max(0, Math.min(list.length - 1, idx + delta));
  if (list[next]) {
    MB.activeName = list[next].artist_name;
    MB.inspectSingle = true;
    paintActiveArtistRow();
    const row = $('metaArtistRows')?.children[next];
    if (row) row.scrollIntoView({block: 'nearest'});
    drawArtistInspector();
  }
}

function drawArtistInspector() {
  const box = $('metaInsp');
  if (!box) return;
  activeArtistSave = null;
  const d = MB.data;
  if (!d) return;
  const selNames = [...MB.sel];
  if (selNames.length > 1 && !MB.inspectSingle) {
    drawBatchArtistInspector(box, selNames, d);
    return;
  }
  const artists = d.artists || [];
  const artist = artists.find(a => a.artist_name === MB.activeName) || artists[0];
  if (!artist) {
    box.replaceChildren(empty('user', 'No artist selected', 'Pick an artist from the list to inspect genres, country, or run online lookups.'));
    return;
  }
  MB.activeName = artist.artist_name;
  const name = artist.artist_name;
  const idx = artists.indexOf(artist);
  const countries = d.countries || {};
  const genreInput = el('input', {
    type: 'text',
    value: (artist.genres || []).join(', '),
    placeholder: 'Comma-separated genres (e.g. electronic, ambient)',
  });
  const countrySel = el('select', {class: 'dsp-select', style: 'width:100%'},
    el('option', {value: ''}, '— None —'),
    ...Object.entries(countries).sort((a, b) => a[1].localeCompare(b[1])).map(([cc, label]) =>
      el('option', {value: cc, selected: cc === (artist.country || '').toUpperCase() ? true : null}, label + ' (' + cc + ')'),
    ),
  );

  const chipWrap = el('div', {class: 'meta-chips'});
  const syncChips = () => {
    const cur = new Set(genreInput.value.split(',').map(s => s.trim().toLowerCase()).filter(Boolean));
    for (const b of chipWrap.children) {
      b.classList.toggle('on', cur.has((b.dataset.g || '').toLowerCase()));
    }
  };
  const toggleGenre = g => {
    const cur = genreInput.value.split(',').map(s => s.trim()).filter(Boolean);
    const has = cur.some(x => x.toLowerCase() === g.toLowerCase());
    const next = has ? cur.filter(x => x.toLowerCase() !== g.toLowerCase()) : [...cur, g];
    genreInput.value = next.join(', ');
    syncChips();
  };
  const addGenre = g => {
    const cur = genreInput.value.split(',').map(s => s.trim()).filter(Boolean);
    if (!cur.some(x => x.toLowerCase() === g.toLowerCase())) {
      cur.push(g);
      genreInput.value = cur.join(', ');
      syncChips();
    }
  };
  genreInput.addEventListener('input', syncChips);

  const reviewKids = [];
  for (const r of (artist.review || [])) {
    const acts = [];
    if (r.kind === 'dup' && r.canonical) {
      acts.push(btn('Merge into ' + r.canonical, () => runArtistAction({action: 'merge', alias: name, canonical: r.canonical}, 'Merged into ' + r.canonical), 'primary small'));
      acts.push(btn('Separate alias', () => runArtistAction({action: 'separate', alias: name, canonical: r.canonical}, 'Kept ' + name + ' separate'), 'ghost small'));
    }
    if (r.kind === 'audit' && r.suggest_country) {
      acts.push(btn('Apply fix', () => runArtistAction({action: 'apply_fixes', artists: [name]}, 'Applied audit fix'), 'primary small'));
    }
    if (r.kind === 'mb') {
      acts.push(btn('Reject match', () => runArtistAction({action: 'reject_match', artist: name}, 'Rejected match'), 'danger small'));
    }
    acts.push(btn('Looks right', () => runArtistAction({action: 'looks_right', artists: [name]}, 'Kept as is'), 'ghost small'));
    reviewKids.push(notice('warn', 'alert', el('div', {class: 'stack-s'}, el('b', {}, r.text || 'Needs review'), el('div', {class: 'btns'}, ...acts))));
  }
  if (artist.suggestion && artist.suggestion.origin === 'ai') {
    const sug = artist.suggestion;
    reviewKids.push(notice('acc', 'spark',
      el('div', {class: 'stack-s'},
        el('b', {}, 'AI suggestion ready'),
        el('div', {class: 'tiny mute'}, [(sug.genres || []).join(', '), sug.country].filter(Boolean).join(' · ')),
        el('div', {class: 'btns'},
          btn('Accept', () => runArtistAction({action: 'accept', artists: [name]}, 'Accepted AI suggestion'), 'primary small'),
          btn('Dismiss AI', () => runArtistAction({action: 'dismiss_ai', artist: name}, 'Dismissed AI suggestion'), 'ghost small'),
        ),
      ),
    ));
  }

  const lookupBox = el('div', {class: 'stack'});
  const renderLookupCached = entry => {
    if (!entry) { lookupBox.replaceChildren(); return; }
    if (entry.loading) { lookupBox.replaceChildren(el('div', {class: 'small mute'}, 'Looking up on ' + entry.provider + '…')); return; }
    if (entry.error) { lookupBox.replaceChildren(notice('bad', 'alert', entry.error)); return; }
    const {provider, res} = entry;
    if (provider === 'musicbrainz') {
      const cands = res.candidates || [];
      if (!cands.length) { lookupBox.replaceChildren(notice('', 'info', 'No MusicBrainz matches found for ' + name)); return; }
      lookupBox.replaceChildren(...cands.map(c => el('div', {class: 'item'},
        el('div', {class: 't'},
          el('b', {}, (c.name || name) + (c.country ? ' · ' + c.country : '') + (c.score != null ? ' (' + c.score + '%)' : '')),
          el('small', {}, [c.disambiguation, (c.genres || []).map(g => typeof g === 'string' ? g : g.name).filter(Boolean).join(', ')].filter(Boolean).join(' · ') || 'No genres listed'),
        ),
        btn('Use', () => runArtistAction({action: 'use_mb_candidate', artist: name, candidate: c}, 'Matched ' + name), 'primary small'),
      )));
    } else if (provider === 'ai') {
      const r = res.result || {};
      const gs = r.genres || [];
      const cc = r.country || '';
      if (r.status !== 'ok' && !gs.length && !cc) { lookupBox.replaceChildren(notice('warn', 'alert', r.reason || 'AI could not find reliable metadata for ' + name)); return; }
      lookupBox.replaceChildren(notice('acc', 'spark',
        el('div', {},
          el('b', {}, 'AI suggestion'),
          el('div', {class: 'small'}, [gs.join(', '), cc].filter(Boolean).join(' · ')),
          r.reasoning ? el('div', {class: 'tiny mute', style: 'margin-top:4px'}, r.reasoning) : null,
        ),
        btn('Fill', () => {
          gs.forEach(addGenre);
          if (cc) countrySel.value = cc.toUpperCase();
          notify('Filled from AI — click Save');
        }, 'primary small'),
      ));
    }
  };

  const doLookup = async provider => {
    MB.lookupByArtist.set(name, {loading: true, provider});
    if (MB.activeName === name) renderLookupCached(MB.lookupByArtist.get(name));
    try {
      const res = await rpcCall('meta.lookup', {provider, query: name, artist: name}, {timeoutMs: 30000});
      MB.lookupByArtist.set(name, {provider, res});
    } catch (e) {
      MB.lookupByArtist.set(name, {provider, error: e.message || 'Lookup failed'});
    }
    if (MB.activeName === name && onMeta()) renderLookupCached(MB.lookupByArtist.get(name));
  };

  const quickGenres = [...new Set([
    ...(artist.source_genres || []),
    ...(d.recentGenres || []),
    ...((d.vocab || []).slice(0, 14).map(v => v.name)),
  ])].filter(Boolean).slice(0, 18);
  chipWrap.replaceChildren(...quickGenres.map(g => el('button', {
    class: 'pill', type: 'button', 'data-g': g, onclick: () => toggleGenre(g),
  }, g)));
  syncChips();
  renderLookupCached(MB.lookupByArtist.get(name));

  const saveArtist = async () => {
    const genres = genreInput.value.split(',').map(s => s.trim()).filter(Boolean);
    await runArtistAction({action: 'save_artist', artist: name, genres, country: countrySel.value}, 'Saved ' + name);
  };
  activeArtistSave = saveArtist;

  const head = el('div', {class: 'meta-insp-head'},
    el('div', {class: 'grow', style: 'min-width:0'},
      el('h3', {class: 'ell', title: name}, name),
      el('div', {class: 'tiny mute'}, nTracks(artist.track_count || 0) + (artist.source ? ' · ' + artist.source : '')),
    ),
    el('div', {class: 'row', style: 'gap:4px;flex:none'},
      selNames.length > 1 ? btn('Batch (' + selNames.length + ')', () => { MB.inspectSingle = false; drawArtistInspector(); }, 'ghost small') : null,
      Object.assign(btn('', () => stepArtist(-1), 'ghost icon small', 'up'), {disabled: idx <= 0, title: 'Previous artist (↑)'}),
      Object.assign(btn('', () => stepArtist(1), 'ghost icon small', 'down'), {disabled: idx < 0 || idx >= artists.length - 1, title: 'Next artist (↓)'}),
    ),
  );

  box.replaceChildren(
    head,
    ...reviewKids,
    el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Genres'), genreInput),
    quickGenres.length ? chipWrap : null,
    el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Country'), countrySel),
    el('div', {class: 'meta-sec'},
      el('div', {class: 'meta-sec-h'}, el('h4', {}, 'Online lookup'), el('span', {class: 'tiny mute'}, d.aiReady ? 'MusicBrainz · AI' : 'MusicBrainz')),
      el('div', {class: 'btns'},
        btn('MusicBrainz', () => doLookup('musicbrainz'), 'small', 'search'),
        d.aiReady ? btn('AI Research', () => doLookup('ai'), 'small', 'spark') : null,
      ),
      lookupBox,
    ),
    el('div', {class: 'meta-insp-foot'},
      el('span', {class: 'tiny mute'}, '⌘S to save · ↑↓ to step'),
      el('div', {class: 'row', style: 'gap:8px'},
        btn('Save artist', saveArtist, 'primary small', 'check'),
      ),
    ),
  );
}

function drawBatchArtistInspector(box, names, wbData) {
  let replace = false;
  const genreInput = el('input', {type: 'text', placeholder: 'Comma-separated genres'});
  const countries = wbData.countries || {};
  const countrySel = el('select', {class: 'dsp-select', style: 'width:100%'},
    el('option', {value: ''}, '— Leave country unchanged —'),
    ...Object.entries(countries).sort((a, b) => a[1].localeCompare(b[1])).map(([cc, label]) =>
      el('option', {value: cc}, label + ' (' + cc + ')'),
    ),
  );
  const modeSeg = el('div', {class: 'seg'},
    el('button', {class: 'on', onclick: () => { replace = false; modeSeg.children[0].classList.add('on'); modeSeg.children[1].classList.remove('on'); }}, 'Add to existing'),
    el('button', {onclick: () => { replace = true; modeSeg.children[1].classList.add('on'); modeSeg.children[0].classList.remove('on'); }}, 'Replace genres'),
  );

  const applyBatch = async () => {
    const genres = genreInput.value.split(',').map(s => s.trim()).filter(Boolean);
    const country = countrySel.value || null;
    if (!genres.length && !country && !replace) {
      fieldError(genreInput, 'Enter genres or pick a country');
      return;
    }
    await runArtistAction({
      action: 'save_genres',
      artists: names,
      genres,
      replace,
      country,
    }, 'Updated ' + names.length + ' artists');
  };
  activeArtistSave = applyBatch;

  box.replaceChildren(
    el('div', {class: 'meta-insp-head'},
      el('div', {class: 'grow', style: 'min-width:0'},
        el('h3', {}, names.length + ' artists selected'),
        el('div', {class: 'tiny mute ell'}, names.slice(0, 5).join(', ') + (names.length > 5 ? '…' : '')),
      ),
      btn('Inspect one', () => { MB.inspectSingle = true; drawArtistInspector(); }, 'ghost small'),
    ),
    el('div', {class: 'btns'},
      btn('Accept suggestions', () => runArtistAction({action: 'accept', artists: names}, 'Accepted suggestions'), 'small'),
      btn('Apply fixes', () => runArtistAction({action: 'apply_fixes', artists: names}, 'Applied audit fixes'), 'small'),
      btn('Looks right', () => runArtistAction({action: 'looks_right', artists: names}, 'Marked looks right'), 'small'),
      wbData.aiReady ? btn('AI Research', () => startStreamedJob('research', 'meta.research', {artists: names}), 'small', 'spark') : null,
    ),
    el('div', {class: 'meta-sec'},
      el('div', {class: 'meta-sec-h'}, el('h4', {}, 'Batch edit genres & country')),
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Mode'), modeSeg),
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Genres'), genreInput),
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Country (optional)'), countrySel),
    ),
    el('div', {class: 'meta-insp-foot'},
      btn('Clear selection', () => { MB.sel.clear(); MB.inspectSingle = false; drawWorkbench(); }, 'ghost small'),
      btn('Apply to ' + names.length + ' artists', applyBatch, 'primary small', 'check'),
    ),
  );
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
      if (MB.view === 'artists' && activeArtistSave) {
        e.preventDefault();
        activeArtistSave();
      } else if (MB.view === 'tracks' && activeTrackSave) {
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
    if (MB.view === 'artists' && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) {
      e.preventDefault();
      stepArtist(e.key === 'ArrowDown' ? 1 : -1);
    } else if (MB.view === 'tracks' && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) {
      e.preventDefault();
      stepTrackItem(e.key === 'ArrowDown' ? 1 : -1);
    } else if (MB.view === 'lyrics' && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) {
      e.preventDefault();
      stepLyricsRow(e.key === 'ArrowDown' ? 1 : -1);
    }
  });
}
''';
