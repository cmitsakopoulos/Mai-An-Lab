/// This Mac's part of the library (`/js/library_files.js`, Library 4.0
/// step 2.8): the folders and drives (Settings → Library & Files), and
/// what waits for the listener (unsure matches, tags that disagree), which
/// since the overnight pass of 2026-12-04 is Library → To review.
const uiLibraryFilesJs = r'''
import {app} from '/js/state.js';
import {$, el, icon, fill, badge, btn, post, get, toast, meter, notice, compact} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmPrompt} from '/js/components.js';

const FIELD = {
  title: 'Title', artist: 'Artist', album_artist: 'Album artist', album: 'Album', year: 'Year',
  genre: 'Genre', track_no: 'Track', disc_no: 'Disc', composer: 'Composer', isrc: 'ISRC', lyrics: 'Lyrics',
};

let rev = -1, loading = false, data = null, reviews = [], props = [], err = null;
// The phone's own list (catalogue.inbox), read while it's connected.
let phoneAt = 0, phoneBusy = false;
const busy = new Set();
const module = {get reviews() { return reviews; }, get props() { return props; }}; // proposal / review / location ids being settled

/// Called with every state: fetches again when the catalogue changed.
/// [phone]: also keep the phone's own list fresh (only while it is shown;
/// the tab's count otherwise uses what was last read).
export function renderLibraryFiles(s, {phone = false} = {}) {
  const c = s.catalogue || {rev: 0};
  if (c.rev !== rev && !loading) load(c.rev);
  if (phone && rpcCan(s, 'catalogue.inbox') && !phoneBusy && Date.now() - phoneAt > 30000) loadPhone();
  if (!rpcCan(s, 'catalogue.inbox') && phoneAt) { phoneAt = 0; phoneItems = {reviews: [], proposals: []}; }
  draw();
}

async function load(r) {
  loading = true;
  try {
    const [l, rv, pr] = await Promise.all([get('/api/locations'), get('/api/catalogue/reviews'), get('/api/catalogue/proposals')]);
    data = l; reviews = rv.reviews || []; props = pr.proposals || []; err = null;
    rev = r;
  } catch (e) {
    err = e.message || 'Could not read the library';
  } finally {
    loading = false;
    draw();
  }
}
let phoneItems = {reviews: [], proposals: []};
async function loadPhone() {
  phoneBusy = true;
  try {
    const r = await rpcCall('catalogue.inbox', {}, {timeoutMs: 12000});
    phoneItems = {
      reviews: (r.reviews || []).map(x => ({...x, onPhone: true})),
      proposals: (r.proposals || []).map(x => ({...x, onPhone: true})),
    };
  } catch (_) {
    // Offline or busy: try again with the next state.
  } finally {
    phoneAt = Date.now();
    phoneBusy = false;
    draw();
  }
}
const reload = () => { rev = -1; phoneAt = 0; renderLibraryFiles(app.S || {}); };

const plural = (n, w) => compact(n) + ' ' + w + (n === 1 ? '' : 's');
const where = f => f ? (f.location || '?') + (f.codec ? ' · ' + String(f.codec).toUpperCase() : '') : '';
const len = d => d == null ? '' : Math.floor(d / 60) + ':' + String(Math.round(d) % 60).padStart(2, '0');

function draw() {
  drawInbox();
  if (!$('locList')) return;
  if (err && !data) { fill('locList', notice('bad', 'alert', err, btn('Try again', reload, 'ghost'))); return; }
  if (!data) { fill('locList', el('div', {class: 'lf-note'}, 'Reading the library…')); return; }
  fill('locList', ...data.locations.map(row));
  fill('locFoot', data.fingerprints ? null : el('div', {class: 'lf-note'},
    'The same recording in two formats is matched by its tags and length. With Chromaprint installed (',
    el('code', {}, 'brew install chromaprint'), '), it is recognised by its sound as well.'));
}

function row(l) {
  const phone = l.kind === 'phone';
  const sc = l.scan, scanning = sc && sc.state === 'scanning';
  const bits = [phone ? (l.online ? 'Connected' : 'Not connected') : l.root];
  bits.push(plural(l.songs, 'song'));
  if (l.files !== l.songs) bits.push(plural(l.files, 'file'));
  if (!phone && !l.online) bits.push('not mounted: its files stay listed');
  const sub = [el('div', {}, bits.join(' · '))];
  if (scanning) {
    sub.push(el('div', {}, sc.total ? 'Scanning ' + compact(sc.done) + ' of ' + compact(sc.total) : 'Looking for files…'));
    sub.push(meter([[sc.total ? sc.done / sc.total * 100 : 3, 'acc']], 'thin'));
  } else if (sc && sc.state === 'failed') {
    sub.push(el('div', {class: 'bad'}, 'Scan failed: ' + (sc.error || '')));
  } else if (sc && sc.result) {
    sub.push(el('div', {}, scanSummary(sc.result)));
  }
  if (!phone && l.stale) sub.push(el('div', {}, l.write_tags ? plural(l.stale, 'file') + ' waiting for new tags' :
    plural(l.stale, 'file') + ' whose tags differ from the library (left alone)'));

  const end = [];
  if (l.master) end.push(badge('Master', 'acc'));
  if (!phone) {
    end.push(l.downloads ? badge('Downloads go here', 'acc') :
      btn('Use for downloads', () => act('downloads', l), 'ghost', 'down'));
    if (!l.downloads) end[end.length - 1].title = 'Save songs you download from the phone in ' + l.name;
    end.push(el('label', {class: 'loc-tags', title: 'Keep these files\' tags in step with the library'},
      el('span', {class: 'lf-label'}, 'Write tags'),
      el('span', {class: 'switch'}, el('input', {type: 'checkbox', checked: l.write_tags, onchange: e => setTags(l, e.target)}), el('span', {}))));
    end.push(scanning ? btn('Stop', () => act('cancel', l), 'ghost') :
      btn('Scan', () => act('scan', l), 'ghost', 'refresh'));
    end.push(btn('', () => removeLoc(l), 'ghost icon', 'trash'));
    end[end.length - 1].title = 'Take out of the library';
  }
  return el('div', {class: 'item loc'},
    el('div', {class: 'thumb'}, icon(phone ? 'phone' : l.kind === 'drive' ? 'disk' : 'folder')),
    el('div', {class: 't'}, el('b', {}, l.name), el('small', {}, ...sub)),
    el('div', {class: 'end'}, ...end));
}

function scanSummary(r) {
  if (r.offline) return 'Not found when last scanned';
  const o = r.outcomes || {}, parts = [];
  const read = (r.read || 0) - (o.unreadable || 0), waits = (o.review || 0) + (o.proposed || 0);
  if (read) parts.push(compact(read) + ' read');
  if (waits) parts.push(compact(waits) + ' to review');
  if (r.removed) parts.push(compact(r.removed) + ' gone');
  if (o.unreadable) parts.push(compact(o.unreadable) + ' unreadable');
  if (r.tags && r.tags.written) parts.push(plural(r.tags.written, 'file') + ' retagged');
  if (r.tags && r.tags.failed) parts.push(r.tags.failed + ' couldn\'t be retagged');
  return parts.length ? 'Last scan: ' + parts.join(', ') : 'Up to date';
}

async function act(what, l) {
  await post('/api/locations/' + what, {id: l.id});
  reload();
}

async function setTags(l, input) {
  const on = input.checked;
  if (on) {
    const ok = await confirmPrompt({
      title: 'Write tags into ' + l.name + '?',
      message: 'Files here take the library\'s titles, artists, albums, numbers, genres and years, and keep them in step when you edit a song. Artwork, ReplayGain and other tags stay as they are. Each file is checked after writing; one that can\'t be rewritten safely is left alone.',
      confirm: 'Write tags', cancel: 'Leave the files alone',
    });
    if (!ok) { input.checked = false; return; }
  }
  const r = await post('/api/locations/write_tags', {id: l.id, on});
  if (!r._ok) input.checked = !on;
  reload();
}

async function removeLoc(l) {
  const ok = await confirmPrompt({
    title: 'Take ' + l.name + ' out of the library?',
    message: 'Its ' + plural(l.files, 'file') + ' leave the library; nothing is deleted from the disk. Songs that are only here go too, unless they have plays.',
    confirm: 'Take out', danger: true,
  });
  if (!ok) return;
  await act('remove', l);
}

export async function addLocation() {
  const r = await post('/api/locations/add', {});
  if (!r._ok || r.id == null) return;
  await load(-2);
  const l = data && data.locations.find(x => x.id === r.id);
  if (!l) return;
  toast('Scanning ' + l.name + '…');
  const ok = await confirmPrompt({
    title: 'Keep ' + l.name + '\'s tags in step?',
    message: 'When you edit a song, or the same song on the phone has better tags, files here can be rewritten to match: titles, artists, albums, numbers, genres and years. Artwork and other tags stay. If you leave them alone, the library still knows them and nothing on the disk changes. You can change this later.',
    confirm: 'Keep in step', cancel: 'Leave them alone',
  });
  if (ok) await post('/api/locations/write_tags', {id: l.id, on: true});
  reload();
}

// ── What waits for the listener ──

/// How many decisions wait (this Mac's, plus the phone's as last read).
export function inboxCount() {
  return reviews.length + props.length + phoneItems.reviews.length + phoneItems.proposals.length;
}

// Rebuilt only when what it shows changed: draw() runs with every state.
let inboxSig = '';
function drawInbox() {
  if (!$('inboxList')) return;
  if (!data) {
    inboxSig = '';
    fill('inboxList', err ? notice('bad', 'alert', err, btn('Try again', reload, 'ghost')) : el('div', {class: 'lf-note'}, 'Reading the library…'));
    return;
  }
  const rs = [...reviews, ...phoneItems.reviews], ps = [...props, ...phoneItems.proposals];
  const n = rs.length + ps.length;
  const tab = $('tabReview');
  if (tab) { tab.textContent = n ? compact(n) : ''; tab.className = 'count' + (n ? ' warn' : ''); }
  const sig = JSON.stringify([rs, ps, [...busy]]);
  if (sig === inboxSig) return;
  inboxSig = sig;
  fill('inboxRight', n ? badge(compact(n), 'warn') : null);
  if (!n) {
    fill('inboxList', el('div', {class: 'lf-note'}, 'Nothing waiting. When a scan isn\'t sure two files are the same song, or a file\'s tags say something other than the library, it shows here.'));
    return;
  }
  const kids = [];
  if (rs.length) {
    kids.push(el('h3', {class: 'inbox-h'}, 'The same song?'));
    for (const r of rs.slice(0, 40)) kids.push(reviewRow(r));
    if (rs.length > 40) kids.push(el('div', {class: 'lf-note'}, (rs.length - 40) + ' more after these.'));
  }
  if (ps.length) {
    kids.push(el('h3', {class: 'inbox-h'}, 'Tags that disagree'));
    for (const p of ps.slice(0, 60)) kids.push(propRow(p));
    if (ps.length > 60) kids.push(el('div', {class: 'lf-note'}, (ps.length - 60) + ' more after these.'));
  }
  fill('inboxList', ...kids);
}

function songLine(s) {
  return [s.title || 'Untitled', s.artist, s.album, s.year].filter(Boolean).join(' · ');
}
function filesLine(s) {
  return (s.files || []).map(f => where(f) + (f.duration >= 1 ? ' ' + len(f.duration) : '')).join(', ');
}

function reviewRow(r) {
  const key = (r.onPhone ? 'pr' : 'r') + r.id, b = busy.has(key);
  const decide = async same => {
    busy.add(key); draw();
    try {
      if (r.onPhone) await rpcCall('catalogue.review', {id: r.id, same}, {timeoutMs: 20000});
      else await post('/api/catalogue/review', {id: r.id, same});
    } catch (e) {
      toast(e.message || 'Couldn\'t settle it', {tone: 'bad'});
    }
    busy.delete(key); reload();
  };
  return el('div', {class: 'item inbox'},
    el('div', {class: 't'},
      el('b', {}, songLine(r.song), r.onPhone ? badge('On the phone', 'dev') : null),
      el('small', {}, where(r.file) + ' · ' + (r.file.path || '') + (r.file.duration >= 1 ? ' · ' + len(r.file.duration) : '')),
      el('small', {}, 'might be ', el('b', {class: 'inline'}, songLine(r.candidate)), ' (' + filesLine(r.candidate) + ')'),
      r.reason ? el('small', {class: 'x'}, r.reason) : null),
    el('div', {class: 'end'},
      btn('Same song', () => decide(true), 'primary' + (b ? ' busy' : '')),
      btn('Different', () => decide(false), 'ghost')));
}

function propRow(p) {
  const key = (p.onPhone ? 'pp' : 'p') + p.id, b = busy.has(key);
  const owned = !!p.song.owner;
  const viaEditor = owned || (p.onPhone && p.phone_field);
  const live = rpcCan(app.S, 'meta.apply');
  let why = null;
  if (p.onPhone) why = null;
  else if (owned && !p.phone_field) why = 'The phone can\'t set this field from here; edit it on the phone.';
  else if (owned && !p.phone_path) why = 'The phone\'s file for this song isn\'t known yet.';
  else if (owned && !live) why = 'This song is the phone\'s: connect the phone to accept.';
  const accept = btn('Use it', () => settle(p, true, viaEditor), 'primary' + (b ? ' busy' : ''));
  if (why) { accept.disabled = true; accept.title = why; }
  // A tool's suggestion (4.1, MCP) names the tool; a file's, the file.
  const tool = !p.file && String(p.source || '').startsWith('mcp:') ? p.source.slice(4) : null;
  const looked = !p.file ? {musicbrainz: 'MusicBrainz', lrclib: 'LRCLIB'}[p.source] : null;
  const from = p.file ? where(p.file) + ' · ' + p.file.path : tool ? null : p.source;
  // Lyrics are long: their first line stands in.
  const short = v => { const t = String(v), l = t.split('\n'); return l.length > 1 ? l[0] + ' …' : t; };
  return el('div', {class: 'item inbox'},
    el('div', {class: 't'},
      el('b', {}, songLine(p.song), p.onPhone ? badge('On the phone', 'dev') : null),
      el('small', {}, (FIELD[p.field] || p.field) + ': ',
        el('s', {}, p.current == null || p.current === '' ? 'none' : short(p.current)), ' → ',
        el('b', {class: 'inline'}, short(p.value))),
      el('small', {class: 'x'}, (tool ? 'Suggested by ' + tool + ' (Other apps)' : looked ? 'Found on ' + looked : 'From ' + from) + (owned ? ' · the phone holds this song' : '')),
      why ? el('small', {class: 'x'}, why) : null),
    el('div', {class: 'end'}, accept,
      btn('Keep the library\'s', () => settle(p, false, viaEditor), 'ghost')));
}

async function settle(p, accept, viaEditor) {
  const key = (p.onPhone ? 'pp' : 'p') + p.id;
  busy.add(key); draw();
  try {
    if (accept && viaEditor) {
      // The phone holds this song's truth: its tag editor changes the file
      // and its library together (and closes the proposal there).
      const t = await rpcCall('meta.track_tags', {paths: [p.phone_path]}, {timeoutMs: 12000});
      const r = await rpcCall('meta.apply', {baseRev: t.rev, edits: [{path: p.phone_path, set: {[p.phone_field]: p.value}}]}, {timeoutMs: 20000});
      if (r && r.conflicts && r.conflicts.length) throw new Error(r.conflicts[0].reason || 'Changed on the phone meanwhile');
      if (r && r.errors && r.errors.length) throw new Error(r.errors[0].error || 'The phone couldn\'t write it');
      if (!p.onPhone) await post('/api/catalogue/proposal', {ids: [p.id], accept: true, applied_there: true});
      toast('Changed on the phone');
    } else if (p.onPhone) {
      await rpcCall('catalogue.settle', {ids: [p.id], accept}, {timeoutMs: 20000});
    } else {
      await post('/api/catalogue/proposal', {ids: [p.id], accept});
    }
  } catch (e) {
    toast(e.message || 'Couldn\'t change it', {tone: 'bad'});
  } finally {
    busy.delete(key); reload();
  }
}

export function initLibraryFiles() {
  $('locAdd').addEventListener('click', addLocation);
}
''';
