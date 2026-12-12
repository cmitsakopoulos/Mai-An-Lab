/// Metadata Workbench & Track Tag Editor module (`/js/pages/metadata.js`, Phase B5).
const uiPageMetadataJs = r'''
import {app} from '/js/state.js';
import {
  $, el, icon, fill, badge, btn, empty, notice, notify, nTracks, pctOf, extCover, fieldError,
} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan, uploadRpcBlob} from '/js/rpc.js';
import {confirmAction, openSheet} from '/js/components.js';
import {coverArt, placeholder, forgetCovers} from '/js/covers.js';

const MB = {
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

/// Bigger versions of a search result's cover, best first.
function fullSizes(source, url) {
  if (!url) return [];
  if (source === 'qobuz' && /_\d+\.jpg$/.test(url)) return [url.replace(/_\d+\.jpg$/, '_max.jpg'), url];
  if (source === 'deezer' && /\/\d+x\d+-/.test(url)) return [url.replace(/\/\d+x\d+-/, '/1200x1200-'), url];
  return [url];
}

/// The cover part of the tag editor: what the tracks have now, and the
/// change (a new image, or none) the user has lined up.
function coverSection(tracks, {single, names}) {
  const canRemove = rpcCan(app.S, 'meta.cover_options');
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
  if (!canRemove) Object.assign(removeBtn, {disabled: true, title: 'Update Mai An on the phone to remove covers'});
  const findBtn = btn('Find online…', () => {
    finder.hidden = !finder.hidden;
    if (!finder.hidden) findCovers(finder, names(), useUrl);
  }, 'ghost', 'search');
  if (!canRemove) Object.assign(findBtn, {disabled: true, title: 'Update Mai An on the phone to find covers'});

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
      tile = coverArt(first.path, {seed, lazy: false});
      line.textContent = single ? 'Current cover. Drop or paste an image to replace it.'
        : 'First track’s cover. Drop or paste an image to use it for all ' + nTracks(tracks.length) + '.';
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

/// Cover choices for [album] by [artist]: MusicBrainz / Cover Art Archive
/// always, Qobuz and Deezer only while the phone's VPN is up. Every image
/// comes through the phone.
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
      const r = await rpcCall('meta.cover_options', {album, artist}, {timeoutMs: 25000});
      const opts = (r && r.options) || [];
      mb.msg.textContent = opts.length ? '' : 'Nothing found.';
      for (const o of opts) {
        tile(mb.grid, o.thumb, [o.full, o.thumb], o.title, [o.artist, o.year, o.type].filter(Boolean).join(' · '), 'MusicBrainz');
      }
    } catch (e) {
      mb.msg.textContent = e.message || 'MusicBrainz couldn’t be reached.';
    }
  })()];
  let vpn = false;
  if (rpcCan(app.S, 'search.vpn') && rpcCan(app.S, 'search.online')) {
    try { vpn = !!(await rpcCall('search.vpn', {}, {timeoutMs: 6000})).vpnUp; } catch (_) {}
  }
  if (!vpn) {
    box.append(el('div', {class: 'tiny mute tc-src'}, 'Turn on the VPN on the phone to look on Qobuz and Deezer too.'));
  } else {
    for (const [src, name] of [['qobuz', 'Qobuz'], ['deezer', 'Deezer']]) {
      const sec = section(name);
      jobs.push((async () => {
        try {
          const r = await rpcCall('search.online', {
            query: [artist, album].filter(Boolean).join(' '), source: src,
            mediaTypes: ['album'], limit: 12, record: false,
          }, {timeoutMs: 30000});
          const items = ((r && r.items) || []).filter(i => i.media_type !== 'track' && typeof i.image === 'string' && i.image);
          sec.msg.textContent = items.length ? '' : 'Nothing found.';
          for (const i of items) {
            tile(sec.grid, i.image, fullSizes(src, i.image), i.ui_title || i.name, i.artist, name);
          }
        } catch (e) {
          sec.msg.textContent = e.message || name + ' couldn’t be reached.';
        }
      })());
    }
  }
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

// ── Metadata Workbench (a Library tab since 4.2.0) ──
const onMeta = () => document.body.dataset.page === 'library' && !$('libMeta').hidden;
export function renderMetadata(s) {
  const canWb = rpcCan(s, 'meta.workbench');
  if (canWb && !MB.lastLive) {
    MB.data = null;
    MB.error = null;
  }
  MB.lastLive = canWb;

  if (!canWb) {
    fill('metaHeadRight');
    const why = app.live
      ? app.live.name + ' needs an update to expose the Metadata Workbench over the live link.'
      : 'Connect the phone (or turn on Stay reachable) to audit artists, edit genres/countries, and run lookups.';
    fill('metaBody', el('div', {class: 'card'}, empty('spark', 'Metadata workbench is offline', why)));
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
    if (onMeta()) drawWorkbench();
  }
}

async function runArtistAction(params, msg) {
  try {
    await rpcCall('meta.artist_action', params, {timeoutMs: 15000});
    if (msg) notify(msg);
    MB.sel.clear();
    await loadWorkbench({refresh: true, silent: true});
    return true;
  } catch (e) {
    notify(e.message || 'Metadata action failed', {kind: 'problem'});
    return false;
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
      if (onMeta()) drawWorkbench();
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
    await loadWorkbench({refresh: true, silent: true});
  }
}

function drawWorkbench() {
  if (MB.error) {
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

  const provSel = el('select', {
    class: 'dsp-select',
    'aria-label': 'Sync provider',
    disabled: running,
    onchange: e => runArtistAction({action: 'set_provider', provider: e.target.value}, 'Sync provider: ' + e.target.value),
  },
    el('option', {value: 'musicbrainz', selected: d.syncProvider !== 'qobuz' ? true : null}, 'MusicBrainz'),
    el('option', {value: 'qobuz', selected: d.syncProvider === 'qobuz' ? true : null}, 'Qobuz'),
  );

  fill('metaHeadRight',
    provSel,
    btn('Sync metadata', () => startStreamedJob('sync', 'meta.sync', {provider: d.syncProvider}), 'primary', 'refresh'),
    d.aiReady ? btn('AI Research (' + (counts.research_targets || 0) + ')', () => startStreamedJob('research', 'meta.research', {}), '', 'spark') : null,
    btn('Refresh', () => loadWorkbench({refresh: true}), 'ghost', 'refresh'),
  );
  if (running) {
    for (const b of $('metaHeadRight').querySelectorAll('button')) b.disabled = true;
  }

  const tiles = el('div', {class: 'grid g4'},
    el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('user'), 'Artists'), el('div', {class: 'v num'}, String(totalArtists)), el('div', {class: 'd'}, pct + '% complete')),
    el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('alert'), 'Audit & Review'), el('div', {class: 'v num'}, String(counts.review || 0)), el('div', {class: 'd'}, 'Flags, unsure matches, duplicates')),
    el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('sliders'), 'Metadata gaps'), el('div', {class: 'v num'}, String(counts.gaps || 0)), el('div', {class: 'd'}, 'Missing genre or country')),
    el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('spark'), 'Suggestions'), el('div', {class: 'v num'}, String(counts.suggestions || 0)), el('div', {class: 'd'}, 'AI & file-tag suggestions ready')),
  );

  let runCard = null;
  if (MB.runId && MB.runProgress) {
    const pr = MB.runProgress;
    const p = pr.total ? pctOf(pr.cur || 0, pr.total) : 0;
    const bar = el('div', {class: 'bar blue' + (!pr.total ? ' indet' : ''), style: 'margin-top:8px'}, el('i', {}));
    if (pr.total) bar.firstChild.style.width = p + '%';
    const sub = MB.runKind === 'sync'
      ? (pr.cur || 0) + ' / ' + (pr.total || '?') + ' · ' + (pr.name || '') + ' (' + (pr.ok || 0) + ' matched)'
      : (pr.cur || 0) + ' / ' + (pr.total || '?') + ' · ' + (pr.name || '') + (pr.searching ? ' (searching web…)' : ' (' + (pr.found || 0) + ' found)');
    runCard = el('div', {class: 'card', style: 'margin-top:16px'},
      el('div', {class: 'row between'},
        el('div', {class: 'grow'}, el('b', {}, MB.runKind === 'sync' ? 'Syncing artist metadata…' : 'AI metadata research…'), el('div', {class: 'small mute'}, sub)),
        btn('Cancel', () => rpcCancel(MB.runId), 'ghost danger'),
      ),
      bar,
    );
  }

  // Filter & search bar
  const filterTabs = el('div', {class: 'seg'},
    ...[['all', 'All (' + (counts.all || 0) + ')'], ['review', 'Review (' + (counts.review || 0) + ')'], ['gaps', 'Gaps (' + (counts.gaps || 0) + ')'], ['suggestions', 'Suggestions (' + (counts.suggestions || 0) + ')']].map(([k, lbl]) =>
      el('button', {
        class: MB.filter === k ? 'on' : '',
        onclick: () => { if (MB.filter === k) return; MB.filter = k; MB.offset = 0; MB.sel.clear(); loadWorkbench({silent: true}); },
      }, lbl),
    ),
  );

  const wasQFocused = document.activeElement && document.activeElement.id === 'metaQ';
  const selStart = wasQFocused ? document.activeElement.selectionStart : null;
  const selEnd = wasQFocused ? document.activeElement.selectionEnd : null;

  const qInput = el('input', {
    id: 'metaQ',
    type: 'search',
    value: MB.q,
    placeholder: 'Search artist or genre…',
    style: 'max-width:280px',
    oninput: e => {
      clearTimeout(searchTimer);
      searchTimer = setTimeout(() => { MB.q = e.target.value; MB.offset = 0; loadWorkbench({silent: true}); }, 200);
    },
  });

  const sortBtn = btn(MB.sort === 'least' ? 'Sort: Least sure first' : 'Sort: Most sure first', () => {
    MB.sort = MB.sort === 'least' ? 'most' : 'least';
    MB.offset = 0;
    loadWorkbench({silent: true});
  }, 'ghost', 'sort');

  // Batch toolbar when artists are selected
  const selNames = [...MB.sel];
  let batchBar = null;
  if (selNames.length) {
    batchBar = el('div', {class: 'notice acc', style: 'margin-bottom:12px;align-items:center'},
      icon('check'),
      el('div', {class: 'grow'}, el('b', {}, selNames.length + ' artist' + (selNames.length === 1 ? '' : 's') + ' selected')),
      el('div', {class: 'btns'},
        btn('Edit genres / country…', () => openBatchArtistSheet(selNames, d), 'primary'),
        btn('Accept suggestions', () => runArtistAction({action: 'accept', artists: selNames}, 'Accepted suggestions')),
        btn('Apply fixes', () => runArtistAction({action: 'apply_fixes', artists: selNames}, 'Applied audit fixes')),
        btn('Looks right', () => runArtistAction({action: 'looks_right', artists: selNames}, 'Marked looks right')),
        d.aiReady ? btn('AI Research', () => startStreamedJob('research', 'meta.research', {artists: selNames}), '', 'spark') : null,
        btn('Clear', () => { MB.sel.clear(); drawWorkbench(); }, 'ghost'),
      ),
    );
  }

  // Artist table
  const artists = d.artists || [];
  const allChecked = artists.length > 0 && artists.every(a => MB.sel.has(a.artist_name));
  const table = el('table', {class: 'tracks'},
    el('thead', {}, el('tr', {},
      el('th', {style: 'width:34px'}, el('input', {
        type: 'checkbox',
        checked: allChecked ? true : null,
        'aria-label': 'Select all visible artists',
        onchange: e => {
          if (e.target.checked) artists.forEach(a => MB.sel.add(a.artist_name));
          else MB.sel.clear();
          drawWorkbench();
        },
      })),
      el('th', {}, 'Artist'),
      el('th', {}, 'Genres'),
      el('th', {style: 'width:80px'}, 'Country'),
      el('th', {}, 'Audit / Suggestion'),
      el('th', {style: 'width:70px;text-align:right'}, 'Tracks'),
      el('th', {style: 'width:80px'}),
    )),
    el('tbody', {},
      artists.length ? artists.map(a => {
        const name = a.artist_name;
        const checked = MB.sel.has(name);
        const flags = a.review || [];
        const sug = a.suggestion;
        const statusKids = [];
        if (flags.length) {
          statusKids.push(badge(flags[0].kind === 'dup' ? 'Duplicate' : flags[0].kind === 'mb' ? 'Check match' : 'Audit flag', 'warn'));
          statusKids.push(el('div', {class: 'tiny mute'}, flags[0].text || ''));
        } else if (sug) {
          statusKids.push(badge(sug.origin === 'ai' ? 'AI suggestion' : 'From files', 'blue'));
          statusKids.push(el('div', {class: 'tiny mute'}, (sug.genres || []).join(', ') + (sug.country ? ' · ' + sug.country : '')));
        } else if (a.source === 'manual') {
          statusKids.push(badge('Manual', 'ok'));
        } else if (a.genres && a.genres.length) {
          statusKids.push(badge(a.source || 'Enriched'));
        } else {
          statusKids.push(badge('Missing', 'bad'));
        }
        return el('tr', {
          class: checked ? 'sel' : '',
          onclick: e => {
            if (e.target.closest('input,button')) return;
            openArtistSheet(a, d);
          },
          style: 'cursor:pointer',
        },
          el('td', {}, el('input', {
            type: 'checkbox',
            checked: checked ? true : null,
            'aria-label': 'Select ' + name,
            onchange: e => {
              if (e.target.checked) MB.sel.add(name);
              else MB.sel.delete(name);
              drawWorkbench();
            },
          })),
          el('td', {}, el('b', {class: 'ell'}, name)),
          el('td', {}, a.genres && a.genres.length
            ? el('span', {class: 'small'}, a.genres.slice(0, 4).join(', '))
            : el('span', {class: 'small faint'}, a.source_genres && a.source_genres.length ? 'File tags: ' + a.source_genres.slice(0, 3).join(', ') : '—')),
          el('td', {class: 'small'}, a.country || '—'),
          el('td', {}, ...statusKids),
          el('td', {class: 'num', style: 'text-align:right'}, String(a.track_count || 0)),
          el('td', {style: 'text-align:right'}, btn('Edit', () => openArtistSheet(a, d), 'ghost')),
        );
      }) : [el('tr', {}, el('td', {colspan: 7}, empty('search', 'No artists in this view', 'Try another filter or search term.')))],
    ),
  );

  // Pagination
  const total = d.total || 0;
  const pag = total > MB.limit ? el('div', {class: 'more-row'},
    btn('Previous', () => { MB.offset = Math.max(0, MB.offset - MB.limit); loadWorkbench({silent: true}); }, 'ghost'),
    el('span', {class: 'tiny mute num'}, (MB.offset + 1) + '–' + Math.min(total, MB.offset + artists.length) + ' of ' + total),
    btn('Next', () => { if (MB.offset + MB.limit < total) { MB.offset += MB.limit; loadWorkbench({silent: true}); } }, 'ghost'),
  ) : null;
  if (pag) {
    pag.firstChild.disabled = MB.offset <= 0;
    pag.lastChild.disabled = MB.offset + MB.limit >= total;
  }

  fill('metaBody',
    tiles,
    runCard,
    el('div', {class: 'card', style: 'margin-top:16px'},
      el('div', {class: 'lib-bar'}, filterTabs, qInput, el('span', {class: 'grow'}), sortBtn),
      batchBar,
      table,
      pag,
    ),
  );
  if (wasQFocused) {
    qInput.focus();
    if (selStart != null && selEnd != null) {
      try { qInput.setSelectionRange(selStart, selEnd); } catch (_) {}
    }
  }
}

// ── Per-Artist Editor & Lookup Sheet ──
function openArtistSheet(artist, wbData) {
  const name = artist.artist_name;
  const countries = wbData.countries || {};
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

  const addGenre = g => {
    const cur = genreInput.value.split(',').map(s => s.trim()).filter(Boolean);
    if (!cur.some(x => x.toLowerCase() === g.toLowerCase())) {
      cur.push(g);
      genreInput.value = cur.join(', ');
    }
  };

  // Review / audit section
  const reviewKids = [];
  for (const r of (artist.review || [])) {
    const acts = [];
    if (r.kind === 'dup' && r.canonical) {
      acts.push(btn('Merge into ' + r.canonical, async () => {
        if (await runArtistAction({action: 'merge', alias: name, canonical: r.canonical}, 'Merged into ' + r.canonical)) sheet.close();
      }, 'primary'));
      acts.push(btn('Separate alias', async () => {
        if (await runArtistAction({action: 'separate', alias: name, canonical: r.canonical}, 'Kept ' + name + ' separate')) sheet.close();
      }, 'ghost'));
    }
    if (r.kind === 'audit' && r.suggest_country) {
      acts.push(btn('Apply fix', async () => {
        if (await runArtistAction({action: 'apply_fixes', artists: [name]}, 'Applied audit fix')) sheet.close();
      }, 'primary'));
    }
    if (r.kind === 'mb') {
      acts.push(btn('Reject match', async () => {
        if (await runArtistAction({action: 'reject_match', artist: name}, 'Rejected match')) sheet.close();
      }, 'danger'));
    }
    acts.push(btn('Looks right', async () => {
      if (await runArtistAction({action: 'looks_right', artists: [name]}, 'Kept as is')) sheet.close();
    }, 'ghost'));
    reviewKids.push(notice('warn', 'alert', el('div', {}, el('b', {}, r.text || 'Needs review')), ...acts));
  }
  if (artist.suggestion && artist.suggestion.origin === 'ai') {
    const sug = artist.suggestion;
    reviewKids.push(notice('acc', 'spark',
      el('div', {},
        el('b', {}, 'AI suggestion ready'),
        el('div', {class: 'tiny mute'}, [(sug.genres || []).join(', '), sug.country].filter(Boolean).join(' · ')),
      ),
      btn('Accept', async () => {
        if (await runArtistAction({action: 'accept', artists: [name]}, 'Accepted AI suggestion')) sheet.close();
      }, 'primary'),
      btn('Dismiss AI', async () => {
        if (await runArtistAction({action: 'dismiss_ai', artist: name}, 'Dismissed AI suggestion')) sheet.close();
      }, 'ghost'),
    ));
  }

  // Lookup results container
  const lookupBox = el('div', {class: 'stack', style: 'margin-top:10px'});

  const doLookup = async provider => {
    lookupBox.replaceChildren(el('div', {class: 'small mute'}, 'Looking up on ' + provider + '…'));
    try {
      const res = await rpcCall('meta.lookup', {provider, query: name, artist: name}, {timeoutMs: 30000});
      if (provider === 'musicbrainz') {
        const cands = res.candidates || [];
        if (!cands.length) {
          lookupBox.replaceChildren(notice('', 'info', 'No MusicBrainz matches found for ' + name));
          return;
        }
        lookupBox.replaceChildren(...cands.map(c => el('div', {class: 'item'},
          el('div', {class: 't'},
            el('b', {}, (c.name || name) + (c.country ? ' · ' + c.country : '') + (c.score != null ? ' (' + c.score + '%)' : '')),
            el('small', {}, [c.disambiguation, (c.genres || []).map(g => typeof g === 'string' ? g : g.name).filter(Boolean).join(', ')].filter(Boolean).join(' · ') || 'No genres listed'),
          ),
          btn('Use match', async () => {
            if (await runArtistAction({action: 'use_mb_candidate', artist: name, candidate: c}, 'Matched ' + name)) sheet.close();
          }, 'primary'),
        )));
      } else if (provider === 'qobuz') {
        const r = res.result || {};
        const gs = r.genres || [];
        if (!gs.length) {
          lookupBox.replaceChildren(notice('', 'info', 'Qobuz returned no genres for ' + name));
          return;
        }
        lookupBox.replaceChildren(notice('acc', 'spark',
          el('div', {}, el('b', {}, 'Qobuz genres'), el('div', {class: 'small'}, gs.join(', '))),
          btn('Add genres', () => { gs.forEach(addGenre); notify('Added Qobuz genres — click Save'); }, 'primary'),
        ));
      } else if (provider === 'ai') {
        const r = res.result || {};
        const gs = r.genres || [];
        const cc = r.country || '';
        if (r.status !== 'ok' && !gs.length && !cc) {
          lookupBox.replaceChildren(notice('warn', 'alert', r.reason || 'AI could not find reliable metadata for ' + name));
          return;
        }
        lookupBox.replaceChildren(notice('acc', 'spark',
          el('div', {},
            el('b', {}, 'AI suggestion'),
            el('div', {class: 'small'}, [gs.join(', '), cc].filter(Boolean).join(' · ')),
            r.reasoning ? el('div', {class: 'tiny mute', style: 'margin-top:4px'}, r.reasoning) : null,
          ),
          btn('Fill fields', () => {
            gs.forEach(addGenre);
            if (cc) countrySel.value = cc.toUpperCase();
            notify('Filled from AI — click Save');
          }, 'primary'),
        ));
      }
    } catch (e) {
      lookupBox.replaceChildren(notice('bad', 'alert', e.message || 'Lookup failed'));
    }
  };

  // Quick genre chips from recent / vocab / file tags
  const quickGenres = [...new Set([
    ...(artist.source_genres || []),
    ...(wbData.recentGenres || []),
    ...((wbData.vocab || []).slice(0, 14).map(v => v.name)),
  ])].filter(Boolean).slice(0, 18);

  const sheet = openSheet({
    title: name,
    subtitle: nTracks(artist.track_count || 0) + (artist.source ? ' · source: ' + artist.source : ''),
    width: 'min(540px, 95vw)',
    body: el('div', {class: 'stack'},
      ...reviewKids,
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Genres'), genreInput),
      quickGenres.length ? el('div', {class: 'chips', style: 'margin-top:4px'},
        quickGenres.map(g => el('button', {class: 'pill', type: 'button', onclick: () => addGenre(g)}, '+ ' + g)),
      ) : null,
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Country'), countrySel),
      el('div', {class: 'opt'},
        el('div', {}, el('div', {class: 't'}, 'Online lookups'), el('div', {class: 'x'}, 'Run on the phone against MusicBrainz, Qobuz, or Jarvis AI.')),
      ),
      el('div', {class: 'btns'},
        btn('MusicBrainz', () => doLookup('musicbrainz'), '', 'search'),
        btn('Qobuz', () => doLookup('qobuz'), '', 'search'),
        wbData.aiReady ? btn('AI Research', () => doLookup('ai'), '', 'spark') : null,
      ),
      lookupBox,
    ),
    actions: [
      btn('Cancel', () => sheet.close(), 'ghost'),
      btn('Save artist', async () => {
        const genres = genreInput.value.split(',').map(s => s.trim()).filter(Boolean);
        if (await runArtistAction({action: 'save_artist', artist: name, genres, country: countrySel.value}, 'Saved ' + name)) {
          sheet.close();
        }
      }, 'primary', 'check'),
    ],
  });
}

// ── Batch Artist Genres / Country Sheet ──
function openBatchArtistSheet(names, wbData) {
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
    el('button', {class: 'on', onclick: e => { replace = false; modeSeg.children[0].classList.add('on'); modeSeg.children[1].classList.remove('on'); }}, 'Add to existing'),
    el('button', {onclick: e => { replace = true; modeSeg.children[1].classList.add('on'); modeSeg.children[0].classList.remove('on'); }}, 'Replace genres'),
  );

  const sheet = openSheet({
    title: 'Batch edit ' + names.length + ' artists',
    subtitle: names.slice(0, 5).join(', ') + (names.length > 5 ? '…' : ''),
    body: el('div', {class: 'stack'},
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Mode'), modeSeg),
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Genres'), genreInput),
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Country (optional)'), countrySel),
    ),
    actions: [
      btn('Cancel', () => sheet.close(), 'ghost'),
      btn('Apply to ' + names.length + ' artists', async () => {
        const genres = genreInput.value.split(',').map(s => s.trim()).filter(Boolean);
        const country = countrySel.value || null;
        if (!genres.length && !country && !replace) {
          fieldError(genreInput, 'Enter genres or pick a country');
          return;
        }
        const ok = await runArtistAction({
          action: 'save_genres',
          artists: names,
          genres,
          replace,
          country,
        }, 'Updated ' + names.length + ' artists');
        if (ok) sheet.close();
      }, 'primary', 'check'),
    ],
  });
}

export function initMetadata() {
  // Dynamic page, nothing static to bind.
}
''';
