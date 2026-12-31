/// Lyrics (5.1, `/js/lyrics.js`): the drawer's Lyrics tab. The words of
/// the song playing, kept in the catalogue (`song_lyrics`): timed ones
/// follow the song, the line playing lit and brought to the middle, beside a
/// half-disc that gives way as it lands, and a click on a line plays from
/// there. Looked up from LRCLIB by this computer when first
/// opened; never written into the files.
const uiLyricsJs = r'''
import {$, post, el, icon, more, btn, fill, notify} from '/js/core.js';
import {openSheet} from '/js/components.js';

// L: what is shown. {ref, loading} while asking; then {ref, song, lyrics,
// error}. lines: the timed lines (ms, text).
let L = null, lines = [], lineEls = [], cur = -2;
let box = null, hooks = null, followAt = 0, followT = 0, mark = null;

const still = () => matchMedia('(prefers-reduced-motion:reduce)').matches;

/// [h]: {ref() → 'path or song:uid' of the song playing, who() → {title,
/// artist} of it, pos() → ms, seek(ms)}.
export function mountLyrics(container, h) {
  box = container; hooks = h;
  // Scrolling by hand stops the follow for a moment; a button brings it back.
  const pause = () => { followAt = performance.now() + 5000; paintFollow(); };
  box.addEventListener('wheel', pause, {passive: true});
  box.addEventListener('touchmove', pause, {passive: true});
  box.addEventListener('keydown', e => { if (['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', 'Home', 'End'].includes(e.key)) pause(); });
  // Out of sight the words lose their place, and another width wraps them
  // anew: back to the line playing before they are painted.
  new ResizeObserver(() => { if (box.clientHeight && lineEls.length) { tickLyrics(); follow(true); } }).observe(box);
}

/// Opened again on the same song: at the line playing now, wherever the
/// words were left.
function rejoin() { followAt = 0; paintFollow(); tickLyrics(); follow(true); }

/// Shows the lyrics of the song playing, asking for them when it changed
/// (or [force]: LRCLIB again).
export async function showLyrics(force = false) {
  if (!box) return;
  const ref = hooks.ref();
  if (!ref) { L = null; draw(); return; }
  if (!force && L && L.ref === ref && !L.error) {
    if (!lineEls.length) draw(); else rejoin();
    return;
  }
  L = {ref, loading: true};
  draw();
  const who = hooks.who ? hooks.who() : {};
  const r = await post('/api/lyrics', {ref, force, title: who.title, artist: who.artist});
  if (!L || L.ref !== ref) return;
  L = {ref, song: r.song || null, lyrics: r.lyrics || null, error: r.error || (r._ok ? null : 'Couldn’t get the lyrics')};
  if (force && L.lyrics && !L.error) notify(L.lyrics.status === 'synced' || L.lyrics.status === 'plain' ? 'Lyrics looked up again' : 'LRCLIB has none for this song');
  draw();
}

/// Each tick of the player: lights the line playing.
export function tickLyrics() {
  if (!box || !lines.length || !hooks) return;
  // A little ahead: a line lights as it starts to be sung, not after.
  const ms = hooks.pos() + 250;
  let i = -1, lo = 0, hi = lines.length - 1;
  while (lo <= hi) { const m = (lo + hi) >> 1; if (lines[m].ms <= ms) { i = m; lo = m + 1; } else hi = m - 1; }
  if (i === cur) return;
  const was = cur;
  cur = i;
  if (was >= 0 && lineEls[was]) lineEls[was].classList.remove('now');
  for (let k = 0; k < lineEls.length; k++) lineEls[k].classList.toggle('past', k < i);
  if (i >= 0) lineEls[i].classList.add('now');
  const jump = was === -2 || Math.abs(i - was) > 3;
  follow(jump);
  if (!jump) catchLine();
}

/// The half-disc gives way as one line leaves and swells back as the next
/// lands; between lines it stands still.
function catchLine() {
  if (!mark || held() || still()) return;
  mark.firstChild.animate([
    {transform: 'scaleX(1)', easing: 'ease-out'},
    {transform: 'scaleX(.6)', offset: .35, easing: 'cubic-bezier(.2,.8,.2,1)'},
    {transform: 'scaleX(1)'},
  ], 350);
}

/// Scrolled by hand a moment ago: the lines stay where they were put.
const held = () => performance.now() < followAt;

function follow(jump) {
  if (held() || !lineEls.length) return;
  // Before the first line: it waits just below the middle.
  const ln = lineEls[cur];
  const top = ln ? ln.offsetTop + (ln.offsetHeight - box.clientHeight) / 2 : 0;
  box.scrollTo({top: Math.max(0, top), behavior: jump || still() ? 'auto' : 'smooth'});
}

function paintFollow() {
  clearTimeout(followT);
  const f = box && box.querySelector('.ly-follow');
  if (!f) return;
  const on = held();
  f.hidden = !on;
  mark.classList.toggle('aside', on);
  if (on) followT = setTimeout(resume, followAt - performance.now() + 50);
}

/// Back to the line playing.
function resume() { followAt = 0; paintFollow(); follow(false); }

const SOURCE = {lrclib: 'LRCLIB', tags: 'the song’s tags', manual: 'you'};

function draw() {
  if (!box) return;
  lines = []; lineEls = []; cur = -2; mark = null; followAt = 0;
  if (!L) { fill(box, el('div', {class: 'empty'}, icon('lyrics'), el('b', {}, 'Nothing playing'))); return; }
  if (L.loading) { fill(box, el('div', {class: 'ly-wait'}, el('span', {class: 'spin'}), 'Looking up the lyrics…')); return; }
  const l = L.lyrics, id = L.song && L.song.id;
  const menu = more(() => [
    {label: 'Look up again', icon: 'refresh', disabled: !id, run: () => showLyrics(true)},
    {label: l && (l.status === 'synced' || l.status === 'plain') ? 'Edit the lyrics…' : 'Add lyrics…', icon: 'file', disabled: !id, run: () => editLyrics()},
    '-',
    {label: 'Lyrics for the whole library…', icon: 'list', run: () => libraryLyrics()},
    {note: 'Kept in the library, never written into your files.'},
  ], 'More for the lyrics');
  const says = !l ? '' : l.status === 'synced' ? 'Timed lyrics' : l.status === 'plain' ? 'Lyrics, without times' : '';
  const head = el('div', {class: 'ly-head'},
    el('span', {class: 'small mute grow'}, says ? says + (SOURCE[l.source] ? ' · from ' + SOURCE[l.source] : '') : ''), menu);
  const out = [head];
  if (L.error && !(l && (l.status === 'synced' || l.status === 'plain'))) {
    out.push(el('div', {class: 'empty'}, icon('alert'), el('b', {}, 'Couldn’t get the lyrics'), el('span', {}, L.error),
      btn('Try again', () => showLyrics(true), 'ghost')));
  } else if (!l || l.status === 'missing') {
    out.push(el('div', {class: 'empty'}, icon('lyrics'), el('b', {}, 'No lyrics found'),
      el('span', {}, 'LRCLIB doesn’t have this song. You can add them yourself.'),
      id ? btn('Add lyrics…', () => editLyrics(), 'ghost') : null));
  } else if (l.status === 'instrumental') {
    out.push(el('div', {class: 'empty'}, icon('note'), el('b', {}, 'Instrumental'), el('span', {}, 'Nothing to sing along to.')));
  } else if (l.status === 'synced' && l.lines && l.lines.length) {
    lines = l.lines;
    const wrap = el('div', {class: 'ly-lines', role: 'list'});
    lines.forEach((x, i) => {
      const b = x.text
        ? el('button', {class: 'ly-line', type: 'button', role: 'listitem', title: 'Play from here'}, x.text)
        : el('div', {class: 'ly-line gap', 'aria-hidden': 'true'}, '♪');
      if (x.text) b.addEventListener('click', () => { hooks.seek(x.ms); resume(); });
      lineEls.push(b);
      wrap.append(b);
    });
    mark = el('div', {class: 'ly-mark', 'aria-hidden': 'true'}, el('i'));
    out.push(mark, wrap);
    const f = el('button', {class: 'ly-follow', type: 'button', hidden: true}, 'Back to the line playing');
    f.addEventListener('click', resume);
    out.push(f);
  } else {
    out.push(el('div', {class: 'ly-plain'}, l.plain || l.text));
  }
  fill(box, ...out);
  box.scrollTop = 0;
  tickLyrics();
}

function editLyrics() {
  const id = L && L.song && L.song.id;
  if (!id) return;
  const l = L.lyrics;
  const ta = el('textarea', {class: 'ly-edit', rows: 16, spellcheck: 'false', 'aria-label': 'Lyrics'});
  ta.value = l && (l.status === 'synced' || l.status === 'plain') ? l.text : '';
  const sheet = openSheet({
    title: 'Lyrics',
    subtitle: [L.song.title, L.song.artist].filter(Boolean).join(' · '),
    body: [
      el('p', {class: 'small mute'}, 'Plain words, or timed LRC: a time like [01:23.45] before each line. Leave it empty to say this song has none. Kept in the library on every device, not in the files.'),
      ta,
    ],
    actions: [
      btn('Cancel', () => sheet.close(), 'ghost'),
      btn('Save', async () => {
        const r = await post('/api/lyrics/set', {id, text: ta.value});
        if (!r._ok) return;
        sheet.close();
        L = {...L, lyrics: r.lyrics, error: null};
        draw();
        notify('Lyrics saved');
      }, 'primary'),
    ],
    width: 'min(560px, 94vw)',
  });
  setTimeout(() => ta.focus(), 0);
}

function libraryLyrics() {
  let timer = 0;
  const body = el('div', {class: 'ly-lib'});
  let run = null;
  const onVis = () => { if (!document.hidden && sheet.el.isConnected && run) run(null); };
  const sheet = openSheet({
    title: 'Lyrics for the whole library',
    body,
    onClose: () => { clearTimeout(timer); document.removeEventListener('visibilitychange', onVis); },
    width: 'min(480px, 94vw)',
  });
  document.addEventListener('visibilitychange', onVis);
  const n = v => Number(v || 0).toLocaleString();
  const paint = s => {
    const left = Math.max(0, s.songs - s.found - s.none);
    body.replaceChildren(
      el('p', {}, el('b', {}, n(s.found)), ' of ', n(s.songs), ' songs have lyrics (', n(s.synced), ' timed). ',
        s.none ? n(s.none) + ' have none to find. ' : '', left ? n(left) + ' not looked up yet.' : ''),
      s.running
        ? el('div', {class: 'ly-prog'}, el('progress', {max: String(s.total || 1), value: String(s.done)}),
            el('span', {class: 'small mute'}, n(s.done) + ' of ' + n(s.total) + ' · ' + n(s.foundNow) + ' found'))
        : null,
      s.error ? el('p', {class: 'small ly-err'}, 'Stopped: ' + s.error) : null,
      el('p', {class: 'small mute'}, 'This computer asks LRCLIB (lrclib.net) for each song that has none, one a second, sending only its title, artist, album and length. What it finds is kept in the library and reaches the phone by sync.'),
    );
    sheet.setActions([
      s.running
        ? btn('Stop', () => run(false), 'ghost')
        : btn(left ? 'Look up ' + n(left) + ' songs' : 'Nothing to look up', () => run(true), 'primary'),
    ]);
    if (!s.running && !left) sheet.el.querySelector('.sheet-foot button').disabled = true;
    clearTimeout(timer);
    if (s.running && !document.hidden) timer = setTimeout(() => run(null), 2000);
  };
  run = async on => {
    const s = await post('/api/lyrics/library', on == null ? {} : {run: on});
    if (s._ok && sheet.el.isConnected) paint(s);
  };
  run(null);
}
''';
