/// Mini-player & phone play queue drawer module (`/js/player.js`).
const uiPlayerJs = r'''
import {app} from '/js/state.js';
import {
  $, post, get, el, icon, clock, nTracks, fill, empty, notice, more, popper,
  getMenuOpen, linked, toast, go,
} from '/js/core.js';
import {rpcCan} from '/js/rpc.js';
import {confirmAction, hasOpenOverlay} from '/js/components.js';

let npBase = 0, npAt = 0, npScrub = false, npWant = null, npArt;
const npHold = {};
const REPEAT_NEXT = {none: 'one', one: 'all', all: 'none'};
const REPEAT_SAYS = {none: 'Repeat is off', one: 'Repeating this track', all: 'Repeating the queue'};

export const canDo = op => !!(app.S && linked(app.S) && (app.S.can || []).includes(op));

export function renderMini(s) {
  const n = s.now, up = !!(n && s.live && s.live.up);
  $('mini').hidden = !up;
  document.body.classList.toggle('has-mini', up);
  if (!up) { app.NP = null; return; }
  if (npWant && performance.now() < npWant.until && n.playing !== npWant.playing) n.playing = npWant.playing;
  else npWant = null;
  for (const k of ['shuffle', 'repeat']) {
    const h = npHold[k];
    if (h && performance.now() < h.until && n[k] !== h.v) n[k] = h.v; else delete npHold[k];
  }
  const was = app.NP && app.NP.path;
  app.NP = n;
  if (was !== n.path && document.body.dataset.page === 'library') app.paintNowRow();
  npBase = n.pos + (n.playing ? n.age : 0);
  npAt = performance.now();
  $('miniTitle').textContent = n.title || 'Unknown';
  $('miniTitle').title = n.title || '';
  $('miniSub').textContent = [n.artist, n.album].filter(Boolean).join(' · ');
  if (npArt !== n.art) {
    npArt = n.art;
    fill('miniArt', n.art ? el('img', {src: '/api/now/art?key=' + encodeURIComponent(n.art), alt: ''}) : icon('note'));
  }
  miniPlaying(n.playing);
  paintToggles(n);
  const ma = $('miniAudio');
  if (ma) ma.hidden = !rpcCan(s, 'dsp.state');
  $('miniOn').replaceChildren(el('span', {class: 'dot on'}), 'On ' + n.device);
  $('miniDur').textContent = clock(n.dur);
  tickMini();
}

function miniPlaying(on) {
  $('mini').classList.toggle('paused', !on);
  $('miniPlayIco').toggleAttribute('hidden', on);
  $('miniPauseIco').toggleAttribute('hidden', !on);
  $('miniPlay').title = on ? 'Pause' : 'Play';
  $('miniPlay').setAttribute('aria-label', on ? 'Pause' : 'Play');
}

function npPos() {
  if (!app.NP) return 0;
  const p = app.NP.playing ? npBase + (performance.now() - npAt) : npBase;
  return app.NP.dur ? Math.min(p, app.NP.dur) : p;
}

function tickMini() {
  if (!app.NP || npScrub) return;
  const p = npPos(), bar = $('miniBar');
  $('miniPos').textContent = clock(p);
  bar.value = app.NP.dur ? Math.round(p / app.NP.dur * 1000) : 0;
  bar.style.setProperty('--p', bar.value / 10 + '%');
}

async function nowCmd(op, extra) {
  const r = await post('/api/now/cmd', {op, ...(extra || {})});
  if (!r._ok) npWant = null;
  return r;
}

function paintToggles(n) {
  $('miniShuf').hidden = !canDo('shuffle'); $('miniRep').hidden = !canDo('repeat');
  $('miniShuf').setAttribute('aria-pressed', String(!!n.shuffle));
  $('miniRep').setAttribute('aria-pressed', String(n.repeat !== 'none'));
  $('miniRep').dataset.mode = n.repeat;
  $('miniRep').title = REPEAT_SAYS[n.repeat] + ' · click: ' + REPEAT_SAYS[REPEAT_NEXT[n.repeat]].toLowerCase();
}

function setShuffle(on) {
  if (!app.NP) return;
  npHold.shuffle = {v: on, until: performance.now() + 3000};
  app.NP.shuffle = on; paintToggles(app.NP); if (app.qdOpen) drawNP();
  nowCmd('shuffle', {on});
}

function setRepeat(mode) {
  if (!app.NP) return;
  npHold.repeat = {v: mode, until: performance.now() + 3000};
  app.NP.repeat = mode; paintToggles(app.NP); if (app.qdOpen) drawNP();
  nowCmd('repeat', {mode});
}

// ── Play queue drawer ──
let QD = null, qdRev = null, qdDrag = null, npSig = '';

export function queueWhy() {
  if (!app.S || !linked(app.S)) return app.live ? 'Open Mai An on ' + app.live.name + ' to use its queue.' : 'The phone is not connected.';
  if (!app.S.queue) return 'Update Mai An on the phone to use its queue from here.';
  return null;
}

export function queueItems(paths, what) {
  const why = queueWhy(), none = !paths.length;
  return [
    {label: 'Play next', icon: 'playnext', disabled: !!why || none, run: () => enqueue('queue_next', paths, what)},
    {label: 'Add to queue', icon: 'queue', disabled: !!why || none, run: () => enqueue('queue_last', paths, what)},
    why ? {note: why} : null,
  ];
}

export function playFromItem(paths, i, what) {
  return {
    label: 'Play from here', icon: 'play', disabled: !canDo('play_paths'),
    run: () => paths ? playPaths(paths, i, what) : app.libPlayFrom(i),
  };
}

export async function playPaths(paths, start, what) {
  if (!canDo('play_paths')) { toast(queueWhy() || 'Update Mai An on the phone to play from this Mac'); return; }
  if (!paths.length) return;
  const from = paths.length > 500 ? Math.max(0, Math.min(start - 100, paths.length - 500)) : 0;
  const cut = paths.slice(from, from + 500);
  const r = await post('/api/now/cmd', {op: 'play_paths', paths: cut, start: start - from});
  if (r._ok) toast('Playing ' + (what || (cut.length === 1 ? 'it' : nTracks(cut.length))) + ' on ' + ((app.S.queue && app.S.queue.device) || (app.live && app.live.name) || 'the phone'));
}

export async function enqueue(op, paths, what) {
  const cut = paths.slice(0, 500);
  const r = await post('/api/now/cmd', {op, paths: cut});
  if (!r._ok) return;
  const n = what || (cut.length === 1 ? 'It' : cut.length + ' tracks');
  toast((op === 'queue_next' ? n + ' plays next' : n + ' is in the queue').replace(/^the/, 'The') + ' on ' + (app.S.queue ? app.S.queue.device : 'the phone') + (paths.length > cut.length ? ' (the first 500)' : ''));
}

export function renderQueue(s) {
  const q = s.queue && s.live && s.live.up ? s.queue : null;
  $('miniQueue').hidden = !q;
  if (!q) { if (app.qdOpen) closeQueue(); QD = null; qdRev = null; return; }
  const after = Math.max(0, q.total - 1);
  $('miniQueue').title = after ? 'Up next: ' + after.toLocaleString() + ' track' + (after === 1 ? '' : 's') : 'Up next';
  if (app.qdOpen && q.rev !== qdRev && qdDrag == null) fetchQueue();
}

async function fetchQueue() {
  qdRev = app.S && app.S.queue ? app.S.queue.rev : null;
  const d = await get('/api/now/queue').catch(() => null);
  if (!d || !d.rows || !app.qdOpen) return;
  QD = d; qdRev = d.rev;
  if (qdDrag == null) drawQueue();
}

export function openQueue() {
  if (!app.S || !app.S.queue) return;
  app.qdOpen = true; $('qd').classList.add('open'); $('qdScrim').classList.add('open'); $('miniQueue').setAttribute('aria-pressed', 'true');
  drawNP();
  if (!QD) fill('qdList', el('div', {class: 'empty'}, 'Loading the queue…'));
  fetchQueue();
  setTimeout(() => $('qdClose').focus(), 0);
}

export function closeQueue() {
  app.qdOpen = false; qdDrag = null; $('qd').classList.remove('open'); $('qdScrim').classList.remove('open'); $('miniQueue').setAttribute('aria-pressed', 'false');
  $('qdFind').value = ''; fill('qdFound'); $('qdFound').classList.remove('show');
}

async function queueCmd(op, extra) {
  const r = await post('/api/now/cmd', {op, rev: QD ? QD.rev : null, ...(extra || {})});
  if (!r._ok) { qdRev = null; fetchQueue(); }
  return r;
}

function drawQueue() {
  const d = QD; if (!d) return;
  const rows = d.rows, rest = rows.slice(1);
  const after = Math.max(0, d.total - 1), canMove = !d.shuffle;
  $('qdSub').textContent = 'On ' + d.device + ' · ' + (after ? nTracks(after) + ' up next' : 'nothing after this');
  fill('qdMore', more(b => [
    {label: 'Save up next as a playlist…', icon: 'addpl', disabled: !rows.length, run: () => app.newPlaylistPop(b, rows.map(x => x.path))},
    {label: 'Clear up next', icon: 'trash', danger: true, disabled: !rest.length, run: clearUpcoming},
  ], 'Queue actions'));
  const kids = [];
  if (d.shuffle) kids.push(notice('acc', 'shuffle', el('span', {}, el('b', {}, 'Shuffle is on. '), 'This is the order they play in. Turn shuffle off on the phone to reorder.')));
  if (!rest.length) kids.push(empty('list', 'Nothing queued after this', 'Find a track above, or use Play next in the Library.'));
  else {
    const list = el('div', {class: 'qd-rows'});
    const kind = r => d.shuffle ? 'Next' : r.ap ? 'Auto-play' : r.q ? 'Queued by you' : 'Next';
    rest.forEach((r, k) => {
      if (k === 0 || kind(r) !== kind(rest[k - 1])) list.append(el('div', {class: 'qd-label'}, kind(r)));
      list.append(qRow(r, k + 1, canMove, list));
    });
    kids.push(list);
    if (d.total > rows.length) kids.push(el('div', {class: 'tiny mute', style: 'padding:10px 12px'}, '+ ' + (d.total - rows.length).toLocaleString() + ' more on the phone'));
  }
  fill('qdList', kids);
}

function qRow(r, pos, canMove, list) {
  const now = pos === 0, title = r.title || (r.path || '').split('/').pop();
  const row = el('div', {class: 'qrow' + (now ? ' now' : ''), draggable: canMove && !now ? 'true' : null, ondblclick: now ? null : () => queueCmd('play_at', {index: r.i, path: r.path})},
    el('span', {class: 'qi'}, now ? icon('wave') : canMove ? el('span', {class: 'handle', title: 'Drag to reorder'}, String(pos)) : String(pos)),
    el('div', {class: 't'}, el('b', {class: 'ell'}, title), el('small', {class: 'ell'}, r.artist || 'Unknown artist')),
    el('span', {class: 'qd-dur'}, r.dur ? clock(r.dur) : ''),
    now ? el('span', {class: 'qd-gap'}) : more(() => [
      {label: 'Play now', icon: 'play', run: () => queueCmd('play_at', {index: r.i, path: r.path})},
      {label: 'Add to playlist…', icon: 'addpl', run: () => app.addToPlaylist(row.querySelector('button.more'), [r.path], '“' + title + '”')},
      '-',
      {label: 'Remove from the queue', icon: 'x', danger: true, run: () => {
        QD.rows = QD.rows.filter(x => x !== r); QD.total--;
        for (const x of QD.rows) if (x.i > r.i) x.i--;
        drawQueue(); queueCmd('remove', {index: r.i, path: r.path});
      }},
    ], 'Actions for ' + title));
  if (!canMove || now) return row;
  row.addEventListener('dragstart', e => { qdDrag = pos; row.classList.add('drag'); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/x-maian-queue', String(pos)); });
  row.addEventListener('dragend', () => { qdDrag = null; row.classList.remove('drag'); for (const x of list.children) x.classList.remove('over-up', 'over-down'); if (qdRev !== (app.S && app.S.queue && app.S.queue.rev)) fetchQueue(); });
  row.addEventListener('dragover', e => {
    if (qdDrag == null) return; e.preventDefault(); e.stopPropagation();
    for (const x of list.children) x.classList.remove('over-up', 'over-down');
    if (qdDrag !== pos) row.classList.add(qdDrag > pos ? 'over-up' : 'over-down');
  });
  row.addEventListener('drop', e => {
    if (qdDrag == null) return; e.preventDefault(); e.stopPropagation();
    const fromPos = qdDrag; qdDrag = null;
    if (fromPos === pos) return drawQueue();
    const from = QD.rows[fromPos].i, to = r.i, path = QD.rows[fromPos].path;
    const [m] = QD.rows.splice(fromPos, 1); QD.rows.splice(pos, 0, m);
    QD.rows.forEach((x, k) => { if (k) x.i = QD.rows[0].i + k; });
    drawQueue();
    queueCmd('move', {from, to, path});
  });
  return row;
}

async function clearUpcoming() {
  if (!QD) return;
  const n = QD.total - 1;
  if (n > 10) {
    const ok = await confirmAction('queue.clear_upcoming', {
      vars: {count: n.toLocaleString(), device: QD.device},
      fallback: {title: 'Clear up next?', message: 'Clear the ' + n.toLocaleString() + ' tracks after this one on ' + QD.device + '?', confirm: 'Clear', cancel: 'Cancel', danger: true},
    });
    if (!ok) return;
  }
  QD.rows = QD.rows.slice(0, 1); QD.total = 1; drawQueue();
  queueCmd('clear_upcoming');
}

export function drawNP() {
  const n = app.NP;
  if (!n) { npSig = ''; fill('np'); return; }
  const sig = [n.path, n.art, n.shuffle, n.repeat, canDo('shuffle'), canDo('repeat'), app.S.library.known].join('|');
  if (sig === npSig) return;
  npSig = sig;
  const tog = (on, ic, label, title, run, extra) => el('button', {class: 'ib tog', 'aria-pressed': String(!!on), title, 'aria-label': label, onclick: run}, icon(ic), extra || null);
  const acts = [];
  if (canDo('shuffle')) acts.push(tog(n.shuffle, 'shuffle', 'Shuffle', n.shuffle ? 'Shuffle is on: the whole library, shuffled' : 'Shuffle the whole library, as the phone\'s Shuffle does', () => setShuffle(!n.shuffle)));
  if (canDo('repeat')) { const b = tog(n.repeat !== 'none', 'repeat', 'Repeat', REPEAT_SAYS[n.repeat], () => setRepeat(REPEAT_NEXT[n.repeat] || 'none'), el('i', {class: 'one'}, '1')); b.dataset.mode = n.repeat; acts.push(b); }
  const add = popper(el('button', {class: 'ib', title: 'Add to a playlist', 'aria-label': 'Add to a playlist', 'aria-haspopup': 'listbox'}, icon('addpl')), b => app.addToPlaylist(b, [n.path], '“' + (n.title || 'It') + '”'));
  acts.push(add);
  const lnk = (text, k) => text ? el('span', {class: 'lnk', title: 'Show in the Library', onclick: () => { closeQueue(); app.setFilter(k, text); }}, text) : null;
  fill('np', el('div', {class: 'np-art'}, n.art ? el('img', {src: '/api/now/art?key=' + encodeURIComponent(n.art), alt: ''}) : icon('note')),
    el('div', {class: 'np-t'}, el('b', {}, n.title || 'Unknown'), el('div', {class: 'small mute'}, lnk(n.artist, 'artist'), n.artist && n.album ? ' · ' : null, lnk(n.album, 'album')),
      el('div', {class: 'np-acts'}, acts)));
}

export function initPlayer() {
  setInterval(tickMini, 250);
  $('miniPlay').addEventListener('click', () => {
    if (!app.NP) return;
    npBase = npPos(); npAt = performance.now();
    app.NP.playing = !app.NP.playing;
    npWant = {playing: app.NP.playing, until: performance.now() + 2500};
    miniPlaying(app.NP.playing);
    nowCmd('toggle');
  });
  $('miniPrev').addEventListener('click', () => nowCmd('previous'));
  $('miniShuf').addEventListener('click', () => app.NP && setShuffle(!app.NP.shuffle));
  $('miniRep').addEventListener('click', () => app.NP && setRepeat(REPEAT_NEXT[app.NP.repeat] || 'none'));
  popper($('miniAdd'), b => app.NP && app.addToPlaylist(b, [app.NP.path], '“' + (app.NP.title || 'It') + '”'));
  if ($('miniAudio')) $('miniAudio').addEventListener('click', () => go('audio'));
  $('miniOpen').addEventListener('click', () => app.qdOpen ? closeQueue() : openQueue());
  $('miniNext').addEventListener('click', () => nowCmd('next'));
  $('miniBar').addEventListener('input', e => {
    if (!app.NP) return;
    npScrub = true;
    const ms = e.target.value / 1000 * app.NP.dur;
    $('miniPos').textContent = clock(ms);
    e.target.style.setProperty('--p', e.target.value / 10 + '%');
  });
  $('miniBar').addEventListener('change', e => {
    npScrub = false;
    if (!app.NP || !app.NP.dur) return;
    const ms = Math.round(e.target.value / 1000 * app.NP.dur);
    npBase = ms; npAt = performance.now();
    nowCmd('seek', {ms});
  });
  document.addEventListener('keydown', e => {
    if (!app.NP || e.metaKey || e.ctrlKey || e.altKey || getMenuOpen() || hasOpenOverlay()) return;
    if (e.target.closest && e.target.closest('input,textarea,select,[contenteditable]')) return;
    if (e.code === 'Space') {
      if (e.target.closest && e.target.closest('button')) return;
      e.preventDefault(); $('miniPlay').click();
    } else if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      e.preventDefault();
      const fwd = e.key === 'ArrowRight';
      if (e.shiftKey) { nowCmd(fwd ? 'next' : 'previous'); return; }
      const ms = Math.max(0, Math.min(app.NP.dur || Infinity, npPos() + (fwd ? 10000 : -10000)));
      npBase = ms; npAt = performance.now(); tickMini();
      nowCmd('seek', {ms: Math.round(ms)});
    }
  });
  $('miniQueue').addEventListener('click', () => app.qdOpen ? closeQueue() : openQueue());
  $('qdClose').addEventListener('click', closeQueue);
  $('qdScrim').addEventListener('click', closeQueue);

  let qdFindT;
  $('qdFind').addEventListener('input', e => {
    clearTimeout(qdFindT);
    const q = e.target.value.trim();
    if (!q) { fill('qdFound'); $('qdFound').classList.remove('show'); return; }
    qdFindT = setTimeout(async () => {
      const r = await get('/api/library/search?q=' + encodeURIComponent(q)).catch(() => null);
      if (!r || $('qdFind').value.trim() !== q) return;
      const why = queueWhy();
      fill('qdFound', r.tracks.length ? r.tracks.slice(0, 30).map(t => el('div', {class: 'qf'},
        el('div', {class: 't'}, el('b', {class: 'ell'}, t.t || t.p.split('/').pop()), el('small', {class: 'ell'}, [t.a, t.al].filter(Boolean).join(' · '))),
        el('button', {class: 'ghost icon', title: 'Play next', 'aria-label': 'Play next', disabled: !!why, onclick: () => enqueue('queue_next', [t.p], '“' + (t.t || 'It') + '”')}, icon('playnext')),
        el('button', {class: 'ghost icon', title: 'Add to queue', 'aria-label': 'Add to queue', disabled: !!why, onclick: () => enqueue('queue_last', [t.p], '“' + (t.t || 'It') + '”')}, icon('queue'))))
        : [el('div', {class: 'small mute', style: 'padding:10px 12px'}, 'No tracks match.')]);
      $('qdFound').classList.add('show');
    }, 160);
  });
  $('qdFind').addEventListener('keydown', e => { if (e.key === 'Escape' && e.target.value) { e.preventDefault(); e.stopPropagation(); e.target.value = ''; fill('qdFound'); $('qdFound').classList.remove('show'); } });
  document.addEventListener('keydown', e => {
    if (e.key === 'Escape' && app.qdOpen && !getMenuOpen() && !hasOpenOverlay()) { e.preventDefault(); closeQueue(); $('miniQueue').focus(); }
  });
}
''';
