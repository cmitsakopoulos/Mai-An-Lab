/// A song's page (`/js/song.js`, Library 4.0 step 2.10b), as a side sheet:
/// every field, every file with its technical facts, how it's been
/// listened to, and its history with undo. Changing it is the Edit's
/// (`/js/edit.js`).
const uiSongSheetJs = r'''
import {app} from '/js/state.js';
import {el, icon, get, post, notify, btn, agoMs, day, mmss, dur, size} from '/js/core.js';
import {coverArt} from '/js/covers.js';
import {openSheet, confirmPrompt} from '/js/components.js';
import {openEdit, fieldName} from '/js/edit.js';

const SHOWN = ['title', 'artist', 'album_artist', 'album', 'track_no', 'disc_no', 'year', 'genre', 'composer', 'isrc', 'lyrics', 'mb_recording'];
const SOURCES = {you: 'You chose it', autoplay: 'Autoplay', playlist: 'A playlist', jarvis: 'Jarvis', station: 'A station', unknown: 'Not recorded'};

let sheet = null;

/// Opens the page for Library row path [ref] (a phone path or `song:<id>`).
export async function openSong(ref) {
  if (sheet) sheet.close();
  sheet = openSheet({title: 'Song', subtitle: 'Loading…', width: 'min(560px,96vw)', onClose: () => { sheet = null; }});
  await load(ref);
}

async function load(ref) {
  const s = sheet;
  const r = await fetch('/api/song?ref=' + encodeURIComponent(ref));
  if (s !== sheet) return;
  if (!r.ok) { s.setSubtitle(''); s.setBody(el('p', {class: 'mute'}, 'This song isn\'t in the library any more.')); return; }
  const d = await r.json();
  const f = d.fields;
  s.setTitle(f.title || 'Untitled');
  s.setSubtitle([f.artist, f.album].filter(Boolean).join(' · '));
  s.setBody([
    head(d),
    fields(d),
    lookUp(d),
    section('Files', d.files.length === 1 ? 'One copy' : d.files.length + ' copies', d.files.map(fileRow)),
    listening(d.plays),
    history(d, ref),
  ]);
  s.setActions([
    btn('Play', () => app.playPaths([d.ref], 0, '“' + (f.title || 'it') + '”'), 'primary', 'play'),
    btn('Edit…', () => { s.close(); openEdit('song', {ref: d.ref || ref}); }, 'ghost', 'file'),
  ]);
}

function head(d) {
  return el('div', {class: 'song-head'},
    coverArt(d.phonePath || d.ref || '', {seed: d.fields.album || d.fields.title || '', size: 96, round: 10}),
    d.duration ? el('div', {class: 'small mute num'}, mmss(d.duration)) : null);
}

function section(title, sub, body) {
  return el('section', {class: 'song-sec'}, el('div', {class: 'song-sec-h'}, el('h3', {}, title), sub ? el('span', {class: 'small mute'}, sub) : null), ...[].concat(body));
}

function fields(d) {
  const rows = SHOWN.filter(k => d.fields[k] != null && d.fields[k] !== '').map(k =>
    [el('dt', {}, fieldName(k)), el('dd', {class: k === 'lyrics' ? 'lyrics' : ''}, String(d.fields[k]))]).flat();
  const sl = d.songLyrics;
  if (sl && (sl.status === 'synced' || sl.status === 'plain' || sl.status === 'instrumental')) {
    const lbl = sl.status === 'synced' ? 'Timed lyrics' : 'Lyrics';
    const val = sl.status === 'instrumental' ? 'Instrumental' : (sl.plain || sl.text || '');
    if (val) rows.push(el('dt', {}, lbl), el('dd', {class: 'lyrics'}, val));
  }
  return section('Details', null, el('dl', {class: 'song-dl'}, ...rows));
}

function fileRow(f) {
  const facts = [
    f.codec,
    f.bit_depth ? f.bit_depth + '-bit' : null,
    f.sample_rate ? (f.sample_rate / 1000).toLocaleString() + ' kHz' : null,
    f.channels === 1 ? 'mono' : null,
    f.bitrate ? Math.round(f.bitrate) + ' kbps' : null,
    f.size ? size(f.size) : null,
    f.duration ? mmss(f.duration) : null,
  ].filter(Boolean).join(' · ');
  const notes = [
    !f.on ? (f.kind === 'phone' ? 'Phone not connected' : 'Not here now') : null,
    f.stale ? 'Tags waiting to be written' : null,
    f.unread ? 'Not read since 4.0' : null,
  ].filter(Boolean);
  // Most folders don't have tags written (the default), so that's a quiet note.
  const quiet = f.tagsOff ? 'Tags aren\'t written in this folder' : null;
  return el('div', {class: 'song-file' + (f.on ? '' : ' off')},
    el('div', {class: 'row', style: 'gap:6px'}, icon(f.kind === 'phone' ? 'phone' : 'mac'), el('b', {}, f.location), f.lossless ? el('span', {class: 'fmt'}, 'lossless') : null),
    el('div', {class: 'small num'}, facts || '—'),
    el('div', {class: 'tiny mute mono ell', title: f.path}, f.path),
    notes.length ? el('div', {class: 'tiny', style: 'color:var(--warn)'}, notes.join(' · ')) : null,
    quiet ? el('div', {class: 'tiny mute'}, quiet) : null);
}

function listening(p) {
  if (!p.listens && !p.skips) return section('Listening', null, el('p', {class: 'small mute'}, 'Not played yet.'));
  const sum = [
    p.listens + (p.listens === 1 ? ' listen' : ' listens'),
    p.skips ? p.skips + ' skipped' : null,
    p.seconds ? dur(p.seconds) + ' heard' : null,
    p.first ? 'first ' + day(p.first * 1000) : null,
    p.last ? 'last ' + agoMs(p.last * 1000) : null,
  ].filter(Boolean).join(' · ');
  // How many each: only where there is more than one to tell apart.
  const split = (m, names) => Object.entries(m).sort((a, b) => b[1] - a[1]).map(([k, n], _, all) =>
    (names ? names[k] || k : k === 'mac' ? 'This computer' : k === 'unknown' ? 'Not recorded' : k) + (all.length > 1 ? ' (' + n + ')' : '')).join(' · ');
  const says = m => Object.keys(m).some(k => k !== 'unknown');
  return section('Listening', null, [
    el('p', {class: 'small'}, sum),
    says(p.byDevice) ? el('p', {class: 'small mute'}, 'Where: ' + split(p.byDevice)) : null,
    says(p.bySource) ? el('p', {class: 'small mute'}, 'Why: ' + split(p.bySource, SOURCES)) : null,
    el('div', {class: 'song-plays'}, ...p.recent.slice(0, 8).map(r => el('div', {class: 'tiny mute row', style: 'gap:8px'},
      el('span', {class: 'num'}, agoMs(r.at * 1000)), el('span', {}, r.event === 'skipped_early' ? 'skipped' : 'listened'),
      el('span', {}, r.device === 'mac' ? 'This computer' : r.device || ''), el('span', {}, SOURCES[r.source] || '')))),
  ]);
}

const AUTHORS = {mac: 'Edited here', undo: 'Undone', auto: 'Found online', picked: 'Found online, picked by you', match: 'Joined with the same song on another device', 'file-tags': 'Read from the file', 'mac (file-tags)': 'Read from the file, picked by you'};
/// Who made a change of the history.
const author = h => AUTHORS[h.author] || (String(h.author).startsWith('sync')
  ? 'Came with sync' + (h.device && h.device !== 'mac' ? ' · ' + h.device : '') : 'Changed by ' + h.author);

function history(d, ref) {
  if (!d.history.length) return section('History', null, el('p', {class: 'small mute'}, 'No changes yet.'));
  // A cover goes by a long code.
  const say = (k, v) => k === 'artwork' ? (v ? 'a cover' : 'none') : k === 'alone' ? (v ? 'yes' : 'no') : v == null || v === '' ? '(empty)' : String(v);
  return section('History', null, d.history.map(h => el('div', {class: 'song-rev'},
    el('div', {class: 'row', style: 'gap:8px'},
      el('b', {class: 'small'}, author(h)),
      el('span', {class: 'tiny mute'}, agoMs(h.at * 1000)),
      el('span', {class: 'grow'}),
      btn('Undo', async () => {
        const ok = await confirmPrompt({title: 'Undo this change?', message: 'Puts back what it replaced. Fields changed again since stay as they are.', confirm: 'Undo'});
        if (!ok) return;
        const r = await post('/api/song/undo', {id: d.id, rev: h.rev});
        if (!r._ok) return;
        notify(r.skipped && r.skipped.length ? 'Undone, except ' + r.skipped.map(fieldName).join(', ') + ' (changed again since)' : 'Undone');
        load(ref);
      }, 'ghost small')),
    ...Object.entries(h.changes).map(([k, [a, b]]) => el('div', {class: 'tiny'}, el('span', {class: 'mute'}, fieldName(k) + ': '), say(k, a) + ' → ' + say(k, b))))));
}
// ── Look it up (4.1, step 3.3) ──

function lookUp(d) {
  const f = d.fields, q = s => encodeURIComponent(s);
  const who = [f.artist, f.title].filter(Boolean).join(' ');
  const link = (label, href, title) => el('a', {class: 'chip', href, target: '_blank', rel: 'noopener noreferrer', title: title || ''}, icon('external'), label);
  const links = [
    f.mb_recording ? link('MusicBrainz', 'https://musicbrainz.org/recording/' + q(f.mb_recording), 'This recording on MusicBrainz')
      : f.title ? link('MusicBrainz', 'https://musicbrainz.org/search?type=recording&query=' + q([f.title, f.artist].filter(Boolean).join(' ')), 'Search MusicBrainz') : null,
    who ? link('Discogs', 'https://www.discogs.com/search/?type=all&q=' + q([f.artist, f.album || f.title].filter(Boolean).join(' ')), 'Search Discogs') : null,
    f.title ? link('Lyrics', 'https://genius.com/search?q=' + q(who), 'Search Genius for the lyrics') : null,
    f.artist ? link(f.artist + ' on MusicBrainz', 'https://musicbrainz.org/search?type=artist&query=' + q(f.artist)) : null,
    f.artist ? link(f.artist + ' on Discogs', 'https://www.discogs.com/search/?type=artist&q=' + q(f.artist)) : null,
  ].filter(Boolean);
  const out = el('div', {class: 'look-out'});
  const find = btn('Find lyrics', async (e) => {
    const b = e.currentTarget; b.disabled = true;
    out.replaceChildren(el('p', {class: 'small mute'}, 'Asking LRCLIB…'));
    // 5.1: lyrics live in the library (song_lyrics), never in the file.
    const r = await post('/api/lyrics', {ref: 'song:' + d.id, fetch: true, force: true});
    b.disabled = false;
    if (!r._ok) { out.replaceChildren(); return; }
    out.replaceChildren(lyricsFound(r));
  }, 'ghost small', 'search');
  return section('Look it up', null, [
    links.length ? el('div', {class: 'chips look-links'}, ...links) : null,
    el('div', {class: 'row', style: 'gap:8px;margin-top:10px;flex-wrap:wrap'},
      find),
    out,
  ]);
}

function lyricsFound(r) {
  const l = r.lyrics;
  if (r.error && (!l || !l.text)) return el('p', {class: 'small mute'}, r.error);
  if (!l || l.status === 'missing') return el('p', {class: 'small mute'}, 'LRCLIB has no lyrics for this song yet. You can add your own from the Lyrics tab of the player.');
  if (l.status === 'instrumental') return el('p', {class: 'small mute'}, 'LRCLIB marks this song as instrumental.');
  const first = (l.plain || '').split('\n').filter(Boolean).slice(0, 3).join(' / ');
  return el('div', {},
    el('p', {class: 'small'}, (l.synced ? 'Timed lyrics' : 'Lyrics') + ' saved to the library' + (l.source === 'manual' ? ' (yours, kept)' : '') + '. They show in the player\'s Lyrics tab and reach your other devices.'),
    first ? el('p', {class: 'tiny mute'}, first + ' …') : null);
}

''';
