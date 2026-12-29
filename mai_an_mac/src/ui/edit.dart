/// The Edit (`/js/edit.js`, 5.3): a song, an album, an artist or a playlist
/// put right by hand, the same as a long press on the phone. [openEdit] shows
/// it from a right-click menu; Metadata puts [editForm] beside its list.
/// The words and rules are the core's (`Edits`), through `/api/edit`.
const uiEditJs = r'''
import {app} from '/js/state.js';
import {el, btn, icon, post, notify, nTracks, extCover, empty, SWATCHES} from '/js/core.js';
import {openSheet} from '/js/components.js';
import {coverArt, artistArt, coverUrl, pictureOr, placeholder, mosaic, picturesChanged} from '/js/covers.js';

const LABELS = {
  title: 'Title', name: 'Name', album: 'Album', album_artist: 'Album artist', artist: 'Artist', year: 'Year',
  track_no: 'Track number', disc_no: 'Disc number', genre: 'Genre', genres: 'Genres', by: 'Artists', guests: 'Guests',
  country: 'Country', composer: 'Composer',
};
/// How the page names a song's [field].
export const fieldName = field => ({...LABELS, artist: 'Artist', track_no: 'Track', disc_no: 'Disc', isrc: 'ISRC', lyrics: 'Lyrics',
  mb_recording: 'MusicBrainz recording', artwork: 'Cover', alone: 'On its album without the others'})[field] || field;
const TITLES = {song: 'Edit song', album: 'Edit album', artist: 'Edit artist', playlist: 'Edit playlist'};
const songs = n => n === 1 ? '1 song' : Number(n || 0).toLocaleString() + ' songs';
const eq = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]);
const low = s => s.toLowerCase();
let seq = 0;

/// Opens the Edit of [q]: `{uid}`, a song's `{ref}`, an album's `{ref}` or
/// `{name}`, an artist's `{name}`, a playlist's `{id}`, or for several songs
/// (kind `songs`) their `{refs}`.
export async function openEdit(kind, q) {
  let form = null;
  const sheet = openSheet({
    title: kind === 'songs' ? 'Edit ' + songs(q.refs.length) : TITLES[kind],
    width: 'min(520px,96vw)',
    body: empty(null, 'Loading…', ''),
    onClose: () => { if (form) form.dispose(); form = null; },
  });
  const load = async q => {
    const r = await post('/api/edit', {kind, ...q}, {quiet: true});
    if (!sheet.el.isConnected) return;
    if (!r._ok) { sheet.setBody(empty('alert', r.error || 'It can’t be edited right now', '')); return; }
    if (r.choices) {
      // Two albums with one name.
      sheet.setBody([el('p', {class: 'small mute'}, 'Which one?'), ...r.choices.map(c =>
        el('button', {class: 'edit-choice', type: 'button', onclick: () => load({uid: c.uid})},
          el('b', {class: 'ell'}, c.name), el('small', {class: 'mute ell'}, c.artist + ' · ' + songs(c.songs))))]);
      return;
    }
    const save = btn('Save', async () => { if (await form.save()) sheet.close(); }, 'primary', 'check');
    form = editForm(kind, r, {id: q.id, onState: ok => { save.disabled = !ok; }});
    sheet.setSubtitle(form.about);
    sheet.setBody(form.node);
    sheet.setActions([btn('Cancel', sheet.close, 'ghost'), save]);
    save.disabled = true;
    form.focus();
    form.node.addEventListener('keydown', e => {
      if ((e.ctrlKey || e.metaKey) && !e.shiftKey && !e.altKey && low(e.key) === 's') { e.preventDefault(); save.click(); }
    });
  };
  await load(q);
}

/// The fields of what `/api/edit` answered ([data]), and saving them.
/// [onState] hears whether there is something to save; [id] is a playlist's.
export function editForm(kind, data, {id = null, onState = null} = {}) {
  const item = data.item, many = kind === 'songs', words = data.words || {};
  const was = f => String(item[f] ?? '').trim();
  const found = f => (item.found || []).includes(f);
  const inputs = {}, lists = {}, drawn = [];
  const joint = (item.joint || []).map(j => ({...j, several: j.acts.length > 1}));
  const part = new Set();
  let country = was('country'), color = was('color') || SWATCHES[0], renumber = false, saving = false, gone = false;
  const error = el('div', {class: 'edit-error', role: 'alert', hidden: true});
  const say = t => { error.textContent = t || ''; error.hidden = !t; };

  // ── what changed ──
  const now = f => inputs[f].value.trim();
  const wrong = f => f === 'year' && now(f) && now(f) !== was(f) && !/^\d{4}$/.test(now(f)) ? 'A year has four digits'
    : /_no$/.test(f) && now(f) && !/^\d+$/.test(now(f)) ? 'Digits only'
    : !now(f) && !many && (f === 'title' || f === 'name') ? 'It needs a ' + f : null;
  const actsOf = j => j.several && j.list.all().length ? j.list.all() : [j.name];
  const changes = () => {
    const c = {};
    for (const f of Object.keys(inputs)) if (many ? now(f) && now(f) !== was(f) : now(f) !== was(f)) c[f] = now(f);
    for (const [f, l] of Object.entries(lists)) if (!eq(l.all(), item[f] || [])) c[f] = l.all();
    if (country !== was('country')) c.country = country;
    if (kind === 'playlist' && color !== (was('color') || SWATCHES[0])) c.color = color;
    const js = joint.filter(j => !eq(actsOf(j), j.acts)).map(j => ({name: j.name, acts: actsOf(j)}));
    if (js.length) c.joint = js;
    if (part.size) c.part = [...part];
    return c;
  };
  const ready = () => !saving && !gone && !Object.keys(inputs).some(wrong)
    && (!!(pic && pic.change()) || renumber || Object.keys(changes()).length > 0);
  const touch = () => { for (const d of drawn) d(); if (onState) onState(ready()); };

  // ── the fields ──
  const wrap = (f, label, body, hint) => {
    const note = el('div', {class: 'edit-note tiny mute', hidden: true});
    const box = el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, label), body, note);
    drawn.push(() => {
      const bad = inputs[f] && wrong(f), same = f === 'country' ? country === was(f) : lists[f] ? eq(lists[f].all(), item[f] || []) : inputs[f] && now(f) === was(f);
      const text = bad ? bad : !found(f) ? hint : same ? (kind === 'song' ? 'Found online. Not in your music file.' : 'Found online.')
        : inputs[f] && !now(f) ? 'Stays empty from now on.' : null;
      note.replaceChildren(text || '');
      if (!bad && found(f) && same && inputs[f]) note.append(' ', el('button', {type: 'button', class: 'linkish', onclick: () => { inputs[f].value = ''; touch(); inputs[f].focus(); }}, 'Undo'));
      note.classList.toggle('bad', !!bad);
      note.hidden = !text;
    });
    return box;
  };
  const text = (f, {hint = null, placeholder = null, known = null} = {}) => {
    const mixed = many && (item.mixed || []).includes(f);
    const input = inputs[f] = el('input', {type: 'text', value: was(f), placeholder: mixed ? 'Different ones: blank keeps them' : placeholder, inputmode: f === 'year' || /_no$/.test(f) ? 'numeric' : null,
      'aria-label': LABELS[f], autocomplete: 'off', list: known, oninput: touch});
    return wrap(f, LABELS[f], input, hint);
  };
  const datalist = names => { const d = el('datalist', {id: 'edit-known-' + (++seq)}, ...(names || []).map(n => el('option', {value: n}))); node.append(d); return d.id; };
  const list = (f, known, add) => { lists[f] = nameList(item[f] || [], known, add, touch); return wrap(f, LABELS[f], lists[f].node); };

  const node = el('div', {class: 'edit-form'}, error);
  const pic = many ? null : pictureBox(kind, data, {id, color: () => color, touch, say});
  if (pic) node.append(pic.node);
  const two = (...k) => el('div', {class: 'meta-grid2'}, ...k);

  if (kind === 'song') {
    const artists = datalist(words.artists);
    node.append(text('title'), list('by', artists, 'Add an artist'), list('guests', artists, 'Add a guest (feat.)'),
      two(text('album'), text('album_artist', {placeholder: was('album_by'), known: artists})),
      two(text('year'), text('track_no')), text('genre'));
  } else if (kind === 'album') {
    node.append(text('title'), two(text('artist'), text('year')));
  } else if (kind === 'playlist') {
    node.append(text('name'), colours());
  } else if (kind === 'artist') {
    node.append(text('name'), list('genres', datalist(words.genres), 'Add a genre'), countries());
    if (joint.length) node.append(jointPart(datalist(words.artists)));
    if ((item.aliases || []).length) node.append(aliases());
  } else {
    node.append(two(text('artist'), text('album_artist')), text('album'), two(text('genre'), text('year')),
      two(text('disc_no'), text('composer')), item.ids.length > 1 ? numbering() : '');
  }
  node.append(el('p', {class: 'tiny mute edit-foot'}, {
    song: 'What you type goes to all your devices and into your music files. A cover you choose stays in your library.',
    album: 'Changes ' + songs(item.songs) + ', on all your devices and in your music files. A cover you choose stays in your library.',
    artist: 'A new name goes into your music files. Everything else stays in your library, on all your devices.',
    playlist: 'Changes it on all your devices.',
    songs: 'Changes only the fields you fill in, for all ' + songs((item.ids || []).length) + ', on all your devices and in your music files.',
  }[kind]));

  function countries() {
    const opt = c => el('option', {value: c.code, selected: c.code === country.toUpperCase()}, c.name);
    const all = words.countries || [], here = all.filter(c => c.here), rest = all.filter(c => !c.here);
    const select = el('select', {'aria-label': 'Country', onchange: e => { country = e.target.value; touch(); }}, el('option', {value: ''}, 'None'),
      here.length ? el('optgroup', {label: 'In your library'}, ...here.map(opt)) : null,
      el('optgroup', {label: 'All'}, ...rest.map(opt)));
    if (country) country = item.country = select.value || country;
    return wrap('country', 'Country', select);
  }

  function colours() {
    const own = [...new Set([...SWATCHES, color])];
    const sws = el('div', {class: 'sws'}, own.map(c => el('button', {type: 'button', class: c === color ? 'on' : '', title: c, 'aria-label': 'Colour ' + c, style: '--c:' + c, onclick: () => {
      color = c;
      own.forEach((x, i) => sws.children[i].classList.toggle('on', x === c));
      pic.redraw(); touch();
    }})));
    return el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Colour'), sws);
  }

  function numbering() {
    const from = el('input', {type: 'number', value: '1', min: '1', style: 'width:76px', disabled: true, 'aria-label': 'First number', oninput: () => { if (renumber) renumber = Math.max(1, parseInt(from.value, 10) || 1); }});
    return el('div', {class: 'row', style: 'gap:8px;align-items:center'},
      el('label', {class: 'row small', style: 'gap:6px;cursor:pointer'}, el('input', {type: 'checkbox', onchange: e => { renumber = e.target.checked ? Math.max(1, parseInt(from.value, 10) || 1) : false; from.disabled = !renumber; touch(); }}), 'Number the songs in this order, from'), from);
  }

  function jointPart(known) {
    const box = el('div', {class: 'edit-part'});
    let all = false;
    for (const j of joint) j.list = nameList(j.acts.length > 1 ? j.acts : j.parts || [], known, 'Add an artist', touch);
    const draw = () => box.replaceChildren(el('h4', {}, 'One act or several?'),
      ...(all ? joint : joint.slice(0, 2)).map(j => el('div', {class: 'edit-joint'},
        el('div', {class: 'row between'}, el('span', {class: 'small ell', title: j.name}, '“' + j.name + '” · ' + songs(j.songs)),
          choice(['One act', 'Several'], j.several ? 1 : 0, i => { j.several = i === 1; draw(); touch(); })),
        j.several ? j.list.node : null)),
      ...(joint.length > 2 ? [btn(all ? 'Show less' : 'Show all ' + joint.length, () => { all = !all; draw(); }, 'ghost small')] : []));
    draw();
    return box;
  }

  function aliases() {
    const box = el('div', {class: 'edit-part'});
    const draw = () => box.replaceChildren(el('h4', {}, 'Also written as'), ...item.aliases.map(a => el('div', {class: 'row between'},
      el('span', {class: 'small ell' + (part.has(a) ? ' faint' : '')}, a),
      btn(part.has(a) ? 'Keep together' : 'Somebody else', () => { part.has(a) ? part.delete(a) : part.add(a); draw(); touch(); }, 'ghost small'))));
    draw();
    return box;
  }

  /// Saves; whether that worked. What was typed stays when it didn't.
  async function save() {
    if (!ready()) return false;
    const c = changes(), picture = pic && pic.change();
    saving = true; say(''); touch();
    const r = await (many
      ? post('/api/meta/song/batch', {ids: item.ids, changes: c, renumber: !!renumber, startTrack: renumber || 1}, {quiet: true})
      : post('/api/edit/save', {kind, uid: item.uid, changes: c, picture}, {quiet: true})).catch(() => ({error: 'Mai An on the computer didn’t answer'}));
    saving = false;
    if (!r._ok) { say(r.error || 'Couldn’t save it'); touch(); return false; }
    gone = true;
    picturesChanged(many ? [...r.phonePaths, ...r.songIds.map(i => 'song:' + i)] : r.refs, kind === 'artist' ? [item.name, r.item && r.item.name] : []);
    notify(many ? 'Saved ' + nTracks(r.updated) : 'Saved “' + ((r.item && (r.item.title || r.item.name)) || item.title || item.name) + '”');
    return r;
  }

  touch();
  return {
    node, save, ready,
    about: many ? 'Blank fields stay as they are' : kind === 'song' ? [(item.by || []).join(', '), item.album].filter(Boolean).join(' · ')
      : kind === 'album' ? item.artist : kind === 'artist' ? songs(item.songs) : songs(item.songs),
    dispose: () => { gone = true; if (pic) pic.dispose(); },
    focus: () => { const i = node.querySelector('.tag-field input'); if (i) setTimeout(() => i.focus(), 0); },
  };
}

/// One of [labels].
function choice(labels, on, pick) {
  const box = el('div', {class: 'seg edit-seg'}, labels.map((l, i) => el('button', {type: 'button', class: i === on ? 'on' : '', 'aria-pressed': String(i === on), onclick: () => {
    labels.forEach((_, k) => { box.children[k].classList.toggle('on', k === i); box.children[k].setAttribute('aria-pressed', String(k === i)); });
    pick(i);
  }}, l)));
  return box;
}

/// Several names in one field: each a chip that goes with its ✕ and is typed
/// over with a click, and room to type another (Enter). [known] is the id of
/// the datalist offered while typing.
function nameList(names, known, add, onChange) {
  const list = [...names];
  const input = el('input', {type: 'text', placeholder: add, 'aria-label': add, list: known, autocomplete: 'off', oninput: onChange, onkeydown: e => {
    if (e.key === 'Enter') { e.preventDefault(); e.stopPropagation(); take(); draw(); onChange(); }
    else if (e.key === 'Backspace' && !input.value && list.length) { e.preventDefault(); edit(list.length - 1); }
  }});
  const has = n => list.some(x => low(x) === low(n));
  const take = () => { const t = input.value.trim(); if (t && !has(t)) list.push(t); input.value = ''; };
  const edit = i => { const n = list[i]; take(); list.splice(list.indexOf(n), 1); input.value = n; draw(); onChange(); input.focus(); };
  const node = el('div', {class: 'edit-names', onclick: e => { if (e.target === node) input.focus(); }});
  const draw = () => node.replaceChildren(...list.map((n, i) => el('span', {class: 'chip'},
    el('button', {type: 'button', class: 'edit-name', title: 'Change', onclick: () => edit(i)}, n),
    el('button', {type: 'button', class: 'edit-x', title: 'Take off ' + n, 'aria-label': 'Take off ' + n, onclick: () => { list.splice(i, 1); draw(); onChange(); }}, icon('x')))), input);
  draw();
  return {node, all: () => { const t = input.value.trim(); return t && !has(t) ? [...list, t] : [...list]; }};
}

// ── the picture ──

const MAX_PX = 500, MAX_BYTES = 40000; // core kThumbMaxBytes

/// [blob] as the library keeps pictures: a small JPEG. One that is that
/// already goes as it is.
async function smallJpeg(blob) {
  if (!blob || !/^image\//.test(blob.type || '')) throw new Error('That isn’t a picture');
  let bmp;
  try { bmp = await createImageBitmap(blob); } catch (_) { throw new Error('Couldn’t read that picture'); }
  try {
    const most = Math.max(bmp.width, bmp.height);
    if (!most) throw new Error('Couldn’t read that picture');
    if (blob.type === 'image/jpeg' && most <= MAX_PX && blob.size <= MAX_BYTES) return blob;
    for (const px of [MAX_PX, 400, 300, 200]) {
      const k = Math.min(1, px / most), c = document.createElement('canvas');
      c.width = Math.max(1, Math.round(bmp.width * k)); c.height = Math.max(1, Math.round(bmp.height * k));
      const g = c.getContext('2d');
      // JPEG has no transparency: white behind it.
      g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height);
      g.imageSmoothingQuality = 'high';
      g.drawImage(bmp, 0, 0, c.width, c.height);
      for (const q of [0.9, 0.8, 0.7, 0.6, 0.5]) {
        const out = await new Promise(res => c.toBlob(res, 'image/jpeg', q));
        if (out && out.type === 'image/jpeg' && out.size <= MAX_BYTES) return out;
      }
    }
  } finally { bmp.close(); }
  throw new Error('Couldn’t make that picture small enough');
}

const base64 = blob => new Promise((res, rej) => {
  const r = new FileReader();
  r.onload = () => res(String(r.result).split(',')[1] || '');
  r.onerror = () => rej(r.error);
  r.readAsDataURL(blob);
});

/// The picture now and the one lined up: found online, chosen, dropped or
/// pasted, or none.
function pictureBox(kind, data, {id, color, touch, say}) {
  const item = data.item, has = item.picture, artist = kind === 'artist';
  const album = kind === 'song' ? item.album_songs || 0 : 0;
  const seed = (item.album || item.title || item.name || '') + (item.artist || (item.by || [])[0] || '');
  let next = null, only = item.song_only === true; // next: {url, src} | {jpeg, src} | {off: true}
  const art = el('div', {class: 'edit-art' + (artist ? ' round' : '')});
  const buttons = el('div', {class: 'edit-pic-btns'}), online = el('div', {class: 'edit-online', hidden: true}), whose = el('div', {hidden: true});
  const file = el('input', {type: 'file', accept: 'image/*', hidden: true, onchange: () => { const f = file.files && file.files[0]; file.value = ''; if (f) own(f); }});
  const image = src => el('div', {class: 'cover' + (artist ? ' artist' : '')}, pictureOr(src, () => placeholder(seed)));
  const free = () => { if (next && next.jpeg) URL.revokeObjectURL(next.src); };

  const shown = () => next && next.src ? image(next.src)
    : !next && has ? image(coverUrl(has.hash))
    : kind === 'playlist' ? mosaic(((app.S.library.playlists || []).find(p => String(p.id) === String(id)) || {}).art || [], {color: color()})
    : artist ? (next ? el('div', {class: 'cover artist'}, placeholder(item.name)) : artistArt(item.name, {lazy: false}))
    : next ? el('div', {class: 'cover'}, placeholder(seed)) : coverArt((data.refs || [])[0] || '', {seed, lazy: false});

  function draw() {
    art.replaceChildren(shown());
    const removable = (next && next.src) || (!next && has && (has.chosen || has.url));
    buttons.replaceChildren(...[
      btn('Find online', () => { online.hidden = !online.hidden; if (!online.hidden && !online.children.length) finder(); }, 'ghost', 'search'),
      btn('Choose…', () => file.click(), 'ghost', 'folder'),
      removable ? btn('Take off', () => set(has ? {off: true} : null), 'ghost', 'trash') : null,
      next ? btn('Leave as it was', () => set(null), 'ghost', 'undo') : null,
    ].filter(Boolean));
    whose.hidden = !next || album < 2;
  }
  function set(p) {
    free(); next = p; say(''); draw(); touch();
    if (!p) for (const o of online.querySelectorAll('.tc-opt.on')) o.classList.remove('on');
  }
  async function own(blob) {
    try {
      const jpeg = await smallJpeg(blob);
      online.hidden = true;
      set({jpeg: await base64(jpeg), src: URL.createObjectURL(jpeg)});
    } catch (e) { say(e.message || 'Couldn’t use that picture'); }
  }

  function finder() {
    const words = el('input', {type: 'search', value: kind === 'song' ? (album ? item.album : item.title) : kind === 'album' ? item.title : artist ? item.name : '',
      placeholder: artist ? 'Artist' : kind === 'playlist' ? 'An album whose cover you like' : 'Album', 'aria-label': 'What to look for',
      onkeydown: e => { if (e.key === 'Enter') { e.preventDefault(); look(); } }});
    const msg = el('div', {class: 'tiny mute'}), grid = el('div', {class: 'tc-grid' + (artist ? ' round' : '')});
    let asked = 0;
    const look = async () => {
      const w = words.value.trim(), me = ++asked;
      if (!w) return;
      msg.textContent = 'Looking…'; grid.replaceChildren();
      const by = kind === 'song' ? item.album_artist || item.album_by || (item.by || []).join(' ') : kind === 'album' ? item.artist : '';
      const seen = new Set();
      let ok = false, why = '';
      // Each on its own: what the quick one has is there at once, the rest
      // comes after it.
      await Promise.all((data.sources || ['']).map(async from => {
        const r = await post('/api/edit/pictures', {...(artist ? {artist: w} : {album: w, artist: by}), from}, {quiet: true}).catch(() => ({}));
        if (me !== asked) return;
        if (r._ok) ok = true; else why = r.error || why;
        grid.append(...(r.offers || []).filter(o => !seen.has(o.url) && seen.add(o.url)).map(offer));
        if (seen.size) msg.textContent = 'Looking for more…';
      }));
      if (me !== asked) return;
      msg.textContent = !ok ? why || 'Couldn’t look for pictures' : seen.size ? '' : 'Nothing found. Try other words.';
    };
    const offer = o => {
      const src = extCover(o.thumb), under = [o.by, o.year].filter(Boolean).join(' · ');
      const im = el('img', {src, alt: '', loading: 'lazy', decoding: 'async', onerror: () => b.remove()});
      const b = el('button', {class: 'tc-opt', type: 'button', title: [o.title, under].filter(Boolean).join(' · '), onclick: () => {
        for (const x of grid.children) x.classList.toggle('on', x === b);
        set({url: o.url, src});
      }}, el('div', {class: 'cover' + (artist ? ' artist' : '')}, im), el('div', {class: 'tiny ell'}, o.title), under ? el('div', {class: 'tiny mute ell'}, under) : null);
      return b;
    };
    online.append(el('div', {class: 'row', style: 'gap:8px'}, words, btn('Look', look, '', 'search')), msg, grid);
    if (words.value) look(); else words.focus();
  }

  if (album > 1) whose.append(choice(['All ' + album + ' songs of the album', 'Only this song'], only ? 1 : 0, i => { only = i === 1; }));
  const node = el('div', {class: 'edit-pic'}, el('div', {class: 'row', style: 'gap:14px;align-items:center'}, art, buttons, file), online, whose);
  node.addEventListener('dragover', e => {
    if (![...((e.dataTransfer && e.dataTransfer.types) || [])].includes('Files')) return;
    e.preventDefault(); e.stopPropagation(); node.classList.add('drop');
  });
  node.addEventListener('dragleave', e => { if (!node.contains(e.relatedTarget)) node.classList.remove('drop'); });
  node.addEventListener('drop', e => {
    e.preventDefault(); e.stopPropagation(); node.classList.remove('drop');
    const f = [...(e.dataTransfer.files || [])].find(f => /^image\//.test(f.type));
    if (f) own(f); else say('Drop a picture here');
  });
  const paste = e => {
    if (!node.isConnected) return;
    const it = [...((e.clipboardData && e.clipboardData.items) || [])].find(i => i.kind === 'file' && /^image\//.test(i.type));
    const f = it && it.getAsFile();
    if (f) { e.preventDefault(); own(f); }
  };
  document.addEventListener('paste', paste);
  draw();
  return {
    node,
    redraw: draw,
    change: () => next && {...(next.off ? {off: true} : next.url ? {url: next.url} : {jpeg: next.jpeg}), song_only: only && album > 1},
    dispose: () => { document.removeEventListener('paste', paste); free(); },
  };
}
''';
