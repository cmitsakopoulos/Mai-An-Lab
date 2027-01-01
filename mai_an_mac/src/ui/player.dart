/// Mini-player & phone play queue drawer module (`/js/player.js`).
const uiPlayerJs = r'''
import {app} from '/js/state.js';
import {
  $, post, get, el, icon, clock, nTracks, fill, empty, notice, more, popper,
  getMenuOpen, closeMenu, linked, notify, go, badge, btn, openMenu, size,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmAction, hasOpenOverlay} from '/js/components.js';
import {coverUrl, pictureOr} from '/js/covers.js';
import {openSong} from '/js/song.js';
import {sendToFriend} from '/js/friends.js';
import {openEdit} from '/js/edit.js';
import {mountLyrics, showLyrics, tickLyrics} from '/js/lyrics.js';
import {mountRoad, showRoad, tickRoad} from '/js/road.js';
import {
  MAC_OPS, macNow, macQueue, macCmd, macPlay, macEnqueue, macTakeOver, macActive,
  chosenOutput, setOutput, onMacChange, onServer, SERVER_NO_PLAY, stopMac,
  macCopy, macReplan, macRoute, macRouteBack, macFork, canPlay as browserPlays,
} from '/js/macplayer.js';
import {formatCard} from '/js/format_card.js';
import {DEFAULT_FORMAT} from '/js/formats.js';

let npBase = 0, npAt = 0, npScrub = false, npWant = null, npArt;
// While playback moves between devices, neither side has it for a moment:
// the bar stays as it was for MINI_HOLD rather than going and coming back.
const MINI_HOLD = 4000;
let miniSeen = 0, miniHoldT = 0;
const npHold = {};
const REPEAT_NEXT = {none: 'one', one: 'all', all: 'none'};
const REPEAT_SAYS = {none: 'Repeat is off', one: 'Repeating this track', all: 'Repeating the queue'};

const phoneCan = op => !!(app.S && linked(app.S) && (app.S.can || []).includes(op));

/// Whether the next song plays on this computer (step 2.9): as chosen, else
/// here while something plays here or the phone can't take them.
export function playsHere() {
  if (onServer()) return false;
  const c = chosenOutput();
  if (c === 'mac') return true;
  if (c === 'phone') return false;
  return macActive() || !phoneCan('play_paths');
}

const phoneHasSong = () => !!(app.S && app.S.now && app.S.now.path && app.S.live && app.S.live.up);

/// Whether the player shows this computer. "This computer" stays chosen
/// after a reload, with nothing playing here: the phone's song shows then,
/// or its controls and the way back to it would be gone.
export function isMac() {
  return playsHere() && (macActive() || !phoneHasSong());
}

const STARTS = new Set(['play_paths', 'queue_next', 'queue_last']);
export const canDo = op => (STARTS.has(op) ? playsHere() : isMac()) ? MAC_OPS.has(op) : phoneCan(op);

export function renderMini(s) {
  // Switched to the server while something played here: it stops.
  if (onServer() && macActive()) { stopMac(); notify('This computer is the server now, so nothing plays here'); }
  const mac = isMac();
  const n = mac ? macNow() : s.now, up = mac ? !!n : !!(n && n.path && s.live && s.live.up);
  clearTimeout(miniHoldT);
  if (!up && !$('mini').hidden && performance.now() - miniSeen < MINI_HOLD) {
    miniHoldT = setTimeout(() => app.S && renderMini(app.S), MINI_HOLD - (performance.now() - miniSeen) + 50);
    return;
  }
  $('mini').hidden = !up;
  document.body.classList.toggle('has-mini', up);
  if (!up) { app.NP = null; paintSay(null); return; }
  miniSeen = performance.now();
  if (!mac) {
    if (npWant && performance.now() < npWant.until && n.playing !== npWant.playing) n.playing = npWant.playing;
    else npWant = null;
    for (const k of ['shuffle', 'repeat', 'autoplay']) {
      const h = npHold[k];
      if (h && performance.now() < h.until && n[k] !== h.v) n[k] = h.v; else delete npHold[k];
    }
  }
  const was = app.NP && app.NP.path;
  app.NP = n;
  if (was !== n.path && document.body.dataset.page === 'library') app.paintNowRow();
  if (app.qdOpen && qdMode === 'roadmap') {
    // Another song, or what the road shows of this one changed.
    const road = [n.path, n.repeat, n.shuffle, !!n.autoplay, !!n.onRoute].join('|');
    if (road !== roadSig) { roadSig = road; showRoad(); }
  }
  if (was !== n.path && app.qdOpen && qdMode === 'lyrics') showLyrics();
  npBase = n.pos + (runs(n) ? n.age : 0);
  npAt = performance.now();
  $('miniTitle').textContent = n.title || 'Unknown';
  $('miniTitle').title = (n.title || '') + ' · open Now playing and up next';
  const artist = known(n.artist), album = known(n.album), subKey = artist + '\n' + album;
  if ($('miniSub').dataset.k !== subKey) {
    $('miniSub').dataset.k = subKey;
    $('miniSub').replaceChildren(...subLinks(artist, album));
  }
  if (npArt !== n.art) {
    npArt = n.art;
    if (!n.art) fill('miniArt', icon('note'));
    else {
      // The cover changes once the new one is loaded, not through a blank.
      const want = n.art, img = new Image();
      img.alt = '';
      img.onload = () => { if (npArt === want) fill('miniArt', img); };
      img.onerror = () => { if (npArt === want) fill('miniArt', icon('note')); };
      img.src = coverUrl(want);
    }
  }
  miniPlaying(n.playing);
  paintToggles(n);
  // Quality and Plays on, a pair: what plays ("FLAC 24/96"), and the device
  // it plays on. Their titles say the rest.
  // While the player's streaming pick holds (5.3), the label says so, as
  // the phone's does; a song from this computer's own disk isn't streamed.
  const sp = app.S && app.S.stream_prefs, yours = mac && sp && sp.pick_label && (n.from === 'phone' || n.from === 'computer');
  const canQ = mac || rpcCan(app.S, 'player.copies'), stage = (n.stream && n.stream.stage) || '',
    making = stage === 'converting', waits = making || !!n.turning || stage === 'linking' || stage === 'waking' || stage === 'starting',
    // What was chosen, from the start: the colour says it is still being made.
    into = (making || stage === 'starting') && n.stream.into, small = !!n.optimised || !!into, file = fileSays(n),
    qWord = small ? 'SMALLER' : n.optimised || streamed(n) ? 'ORIGINAL' : 'QUALITY',
    qType = (small ? into || n.label || file : file) || 'Choose';
  const qb = $('miniQual');
  qb.hidden = !canQ;
  const qKey = qWord + '|' + qType;
  if (canQ && qb.dataset.k !== qKey) {
    qb.dataset.k = qKey;
    qb.replaceChildren(el('span', {class: 'q-type'}, qType));
  }
  if (canQ) {
    const t = ((n.stream && n.stream.words) || 'Playing ' + qualitySays(n) + (yours ? ', your choice' : '')).replace(/…$/, '') + '. Click to change the quality';
    if (qb.title !== t) { qb.title = t; qb.setAttribute('aria-label', t); }
  }
  paintMaking(qb, n, making, waits, qWord);
  paintPlace(n, mac);
  $('miniDur').textContent = clock(n.dur);
  paintSay(n);
  tickMini();
}

/// Plays on: the device the music is on, or on its way to while it moves.
function paintPlace(n, mac) {
  const to = moving ? moving === 'mac' : mac, b = $('miniOn');
  const where = to ? 'This computer' : phoneName(n.mac ? null : n.device);
  b.classList.toggle('waits', !!moving);
  const title = moving ? 'Moving to ' + (to ? 'this computer' : where) : (mac ? fromSays(n) + ' · ' : '') + 'Choose where it plays';
  if (b.title !== title) { b.title = title; b.setAttribute('aria-label', moving ? title : 'Plays on ' + where + ': choose where it plays'); }
  const key = to + where;
  if (b.dataset.k === key) return;
  const moved = b.dataset.k != null;
  b.dataset.k = key;
  b.replaceChildren(el('span', {class: 'dev-row' + (moved ? ' new' : '')}, icon(to ? 'mac' : 'phone'), el('span', {class: 'dev-name'}, where)));
}

const phoneName = known => known || (app.live && app.live.name) || (app.S && app.S.queue && app.S.queue.device) || 'The phone';

// Tags say 'Unknown Album' where there is none: show nothing instead.
const known = v => v && !/^unknown( artist| album)?$/i.test(String(v).trim()) ? String(v) : '';

/// Artist and album as links into the Library.
function subLinks(artist, album) {
  const lnk = (text, k) => el('span', {class: 'lnk', role: 'link', tabindex: '0', title: 'Show ' + (k === 'artist' ? 'all by ' : 'the album ') + text + ' in the Library',
    onclick: () => { closeQueue(); app.setFilter(k, text); },
    onkeydown: e => { if (e.key === 'Enter') { e.preventDefault(); closeQueue(); app.setFilter(k, text); } }}, text);
  return [artist ? lnk(artist, 'artist') : null, artist && album ? ' · ' : null, album ? lnk(album, 'album') : null].filter(Boolean);
}

/// The mini-player's ⋯: what's done to the song playing, less often than
/// play, skip or add.
function miniMenu(b) {
  const n = app.NP;
  if (!n) return [];
  const mac = isMac();
  return [
    {label: 'Song details…', icon: 'info', disabled: !n.path, run: () => openSong(n.path)},
    {label: 'Add to a playlist…', icon: 'addpl', disabled: !n.path, run: () => app.addToPlaylist(b, [n.path], '“' + (n.title || 'It') + '”')},
    n.path && app.S?.friends?.can_send ? {label: 'Send to a friend…', icon: 'send', run: () => sendToFriend(n.path, '“' + (n.title || 'It') + '”', npPos())} : null,
    {label: 'Edit…', icon: 'file', disabled: !n.path, run: () => openEdit('song', {ref: n.path})},
    '-',
    {note: 'Space plays or pauses · ← → jump 10 s · ⇧← ⇧→ skip'},
  ];
}

function fromSays(n) {
  if (n.from === 'phone' || n.from === 'computer') return (n.loading ? 'Fetching from ' : 'Streamed from ') + (n.holder || (n.from === 'phone' && app.live && app.live.name) || 'the phone');
  return 'From ' + (n.location || 'this computer') + (n.format ? ' · ' + String(n.format).toUpperCase() : '');
}

// ── Where it plays: this Mac or the phone, the queue handed over ──
function outputItems() {
  const n = app.NP, mac = isMac(), can = phoneCan('play_paths');
  const on = n && n.path ? (n.playing ? 'Playing now' : 'Paused here') : 'Songs play here', other = 'Play here';
  const tile = (label, why, ico, chosen, to) => ({label, sub: chosen ? on : other, why: chosen ? null : why, icon: ico, on: chosen, run: () => switchOutput(to)});
  return [
    tile('This computer', onServer() ? 'Nothing plays on the server' : '', 'mac', mac, 'mac'),
    tile(phoneName(), can ? '' : queueWhyPhone() || 'Update Mai An on it to play from here', 'phone', !mac, 'phone'),
    // The household's other Companions (5.0 D2.7); a server never plays.
    ...otherCompanions().map(d => tile(d.name || 'A computer', 'Not possible from here yet', 'mac', false)),
  ];
}

function otherCompanions() {
  const h = (app.S && app.S.household) || {};
  return (h.devices || []).filter(d => d.uid !== h.me && d.kind === 'computer' && d.role === 'companion');
}

// ── Quality: which copy plays, for this play only (5.0 D2.7), and the
// streaming quality for the songs after (5.3) ──
async function openQuality(b, n) {
  let list, quality;
  try {
    if (n.mac) {
      const c = n.copy || {};
      const q = new URLSearchParams({ref: n.path, loc: c.loc || '', path: c.path || '', can: browserPlays().join(','), from: n.from || '', chosen: n.chosen ? '1' : ''});
      const r = await get('/api/play/copies?' + q);
      list = r.copies || [];
      quality = r.quality;
    } else {
      const r = (await rpcCall('player.copies')) || {};
      list = r.copies || [];
      quality = r.quality;
    }
  } catch (e) { notify('The copies couldn\'t be listed: ' + (e.message || e), {kind: 'problem'}); return; }
  if (!list.length && !quality) { notify('No copy of it is known'); return; }
  const where = c => c.here ? (n.mac ? 'this computer' : phoneName(n.device)) : (c.device_name || 'another device');
  const pick = async c => {
    if (n.mac) {
      if (await macCopy(c)) notify('Playing ' + c.title + ' from ' + where(c));
      return;
    }
    try {
      await rpcCall('player.copy', {loc: c.loc, path: c.path}, {timeoutMs: 60000});
      notify('Playing ' + c.title + ' from ' + where(c));
    } catch (e) { notify(e.message || String(e), {kind: 'problem'}); }
  };
  const stream = async (value, title) => {
    if (n.mac) {
      const r = await post('/api/play/quality', {quality: value});
      if (!r._ok) return;
      if (await macReplan()) notify(value == null ? 'The app chooses the quality again' : title + ' now, and for the next songs');
      return;
    }
    try {
      await rpcCall('player.quality', {quality: value}, {timeoutMs: 60000});
      notify(value == null ? 'The app chooses the quality again' : title + ' now, and for the next songs');
    } catch (e) { notify(e.message || String(e), {kind: 'problem'}); }
  };
  const others = list.length > 1 || list.some(c => !c.chosen), ticked = !!quality && quality.picks.some(e => e.chosen);
  if (!app.NP || app.NP.path !== n.path) return; // The next one plays meanwhile.
  menuSong = n.path;
  openMenu(b, [
    {head: 'Playing now', label: qualitySays(n), sub: howSays(n), live: true},
    ...(quality ? [
      {el: formatCard({
        label: 'Streaming quality', offers: quality.picks.map(e => e.value),
        value: quality.yours ? (quality.picks.find(e => e.chosen) || {}).value : null,
        usual: (quality.picks.find(e => e.default) || {}).value,
        details: Object.fromEntries(quality.picks.map(e => [e.value, e.detail])),
        auto: {label: 'Auto', say: quality.auto ? 'Now ' + quality.auto : ''},
        wait: 700,
        onPick: v => stream(v, (quality.picks.find(e => e.value === v) || {}).title),
      })},
      {note: ticked && quality.yours ? 'For the next songs too, until the network changes.' : quality.setting + '.'},
    ] : []),
    ...(others ? [
      {note: 'Play it from, this time'},
      {title: 'Play it from', compact: list.length < 3, tiles: list.map(c => ({
        label: where(c).charAt(0).toUpperCase() + where(c).slice(1),
        // The one playing says what it plays as.
        sub: c.chosen && n.optimised && n.label ? n.label : c.size > 0 ? c.title + ' · ' + size(c.size).replace('.0 ', ' ') : c.title, why: c.why || null,
        icon: c.kind === 'phone' || (c.here && !n.mac) ? 'phone' : 'mac', on: !!c.chosen, run: () => pick(c),
      }))},
    ] : quality ? [] : [{note: 'It is the only copy of the song.'}]),
  ]);
}

/// Whether the song comes from another device, to here or to the phone.
const streamed = n => !!n.stream || n.from === 'phone' || n.from === 'computer';

/// What the song's own file is: "FLAC 24/96", or "FLAC" when no more is known.
const fileSays = n => (n.stream && n.stream.file) || (n.optimised ? '' : n.label) || (n.format && !n.optimised ? String(n.format).toUpperCase() : '');

/// What plays, in a few words: "Opus 192", "Original · FLAC".
function qualitySays(n) {
  if (n.stream && n.stream.into) return n.stream.into;
  const what = (n.optimised && n.label) || fileSays(n);
  if (n.optimised) return what || 'A smaller copy';
  return (streamed(n) ? 'Original' + (what ? ' · ' : '') : '') + what || 'This song';
}

/// Switches what's streamed to the household's smaller copy, offered when the original is too
/// much for the connection.
async function streamSmaller(b) {
  const n = app.NP, quality = ((app.S && app.S.shared) || {}).smaller_format || DEFAULT_FORMAT;
  if (!n) return;
  b.disabled = true;
  try {
    if (n.mac) { if ((await post('/api/play/quality', {quality}))._ok) await macReplan(); }
    else await rpcCall('player.quality', {quality}, {timeoutMs: 60000});
  } catch (e) { notify(e.message || String(e), {kind: 'problem'}); } finally { b.disabled = false; }
}

/// The quality button while a streamed song gets ready: colour fills it
/// while its smaller copy is made and stays around the middle, as how far
/// the copy is isn't known. While the song is on its way a light fills it
/// from the left, by how much came. Any other wait is a light passing over. When
/// the same song turns from the original into a smaller copy, or back ([word]), one
/// sweep passes over the new name. The words are in the menu.
function paintMaking(qb, n, making, waits, word) {
  const was = qb._shown;
  qb.classList.toggle('making', making);
  const got = !making && waits && n.stream && n.stream.stage === 'starting' ? n.stream.arrived : null;
  qb.classList.toggle('arrives', got != null);
  if (got != null) qb.style.setProperty('--got', Math.round(got * 100) + '%');
  qb.classList.toggle('waits', waits && !making && got == null);
  qb._shown = {path: n.path, word, making};
  if (making) { qb.classList.remove('made'); return; }
  if (!was || was.path !== n.path || (was.word === word && !was.making) || was.word === 'QUALITY') return;
  qb.classList.add('made');
  clearTimeout(qb._t);
  qb._t = setTimeout(() => qb.classList.remove('made'), 900);
}

/// The line over the seek bar, for trouble with a streamed song, or a wait
/// that has become long; the quality button shows an ordinary wait.
const SAY_TROUBLE = 500, SAY_WAIT = 5000;
let sayT = 0, saySince = 0, saySong = null, menuSong = null;
function paintSay(n) {
  const s = (n && n.stream) || null, words = (s && s.words) || '', box = $('miniSay');
  const live = document.querySelector('.menu-pop .head .live');
  // A menu about the song before says nothing about this one.
  if (live && n && n.path === menuSong) live.textContent = howSays(n); else if (live) closeMenu();
  $('miniGo').hidden = !(s && s.easier);
  box.classList.toggle('bad', !!(s && s.trouble));
  clearTimeout(sayT);
  const song = n ? n.path : null;
  if (!words || song !== saySong) { saySong = song; saySince = 0; box.hidden = true; }
  if (!words) return;
  if (!saySince) saySince = performance.now();
  $('miniSayT').textContent = words;
  if (!box.hidden) return;
  const left = (s.trouble ? SAY_TROUBLE : SAY_WAIT) - (performance.now() - saySince);
  if (left <= 0) box.hidden = false; else sayT = setTimeout(() => { box.hidden = false; }, left);
}

/// How the song playing does, for the top of a menu: what it waits for, or
/// where it comes from.
const howSays = n => (n.stream && n.stream.words) || (n.mac ? fromSays(n) : '');

let switching = false;
// Where the music is on its way to, 'mac' or 'phone': Plays on names it
// from the click on, and goes back if it couldn't.
let moving = null;
export async function switchOutput(to) {
  if (switching) return;
  switching = true;
  if (app.S && (to === 'mac') !== isMac()) { moving = to; renderMini(app.S); }
  try { await moveOutput(to); } finally {
    switching = false;
    if (moving) { moving = null; renderMini(app.S); }
  }
}

/// The phone said yes: its songs come with its next message.
async function arrived() {
  for (let k = 0; k < 40 && !isMac(); k++) await new Promise(done => setTimeout(done, 100));
}

async function moveOutput(to) {
  const mac = isMac();
  if ((to === 'mac') === mac) { setOutput(to); return; }
  if (to === 'mac') {
    const n = app.S && app.S.now && app.S.live && app.S.live.up ? app.S.now : null;
    if (n && n.path && rpcCan(app.S, 'queue.hand_over')) {
      try {
        await rpcCall('queue.hand_over', {path: n.path});
        await arrived();
      } catch (e) { notify(e.message, {kind: 'problem'}); }
      return;
    }
    const at = n ? npPos() / 1000 : 0, playing = !!(n && n.playing);
    setOutput('mac');
    if (n && n.path) {
      const d = await get('/api/now/queue').catch(() => null);
      const refs = d && d.rows && d.rows.length ? d.rows.map(r => r.path) : [n.path];
      if (playing) await post('/api/now/cmd', {op: 'pause'});
      const ok = await macPlay(refs, 0, null, {at, paused: !playing, quiet: true, source: 'you'});
      notify(ok ? 'Moved to this computer' : 'Nothing of it can play on this computer', {kind: ok ? 'confirm' : 'problem'});
      if (!ok) {
        setOutput('phone');
        if (playing) await post('/api/now/cmd', {op: 'play'});
      }
    } else notify('Songs play on this computer now');
  } else {
    const h = await macTakeOver();
    const name = (app.live && app.live.name) || 'the phone';
    if (h && h.refs.length) {
      const ms = Math.round(h.at * 1000);
      const modern = rpcCan(app.S, 'queue.take_over');
      if (modern) {
        try {
          await rpcCall('queue.take_over', {paths: h.refs, ms, paused: !h.playing});
        } catch (e) { notify(e.message, {kind: 'problem'}); return; }
      } else {
        // Older phones only understand their own local file paths.
        if (macOnly(h.refs[0])) {
          notify('Update the phone app to stream this song.', {kind: 'problem'});
          return;
        }
        const r = await post('/api/now/cmd', {op: 'play_paths', paths: h.refs.filter(p => !macOnly(p)), start: 0});
        if (!r._ok) return;
      }
      if (!h.current()) return;
      setOutput('phone');
      stopMac();
      if (!modern) {
        if (ms > 0) await post('/api/now/cmd', {op: 'seek', ms});
        if (!h.playing) await post('/api/now/cmd', {op: 'pause'});
      }
      notify('Moved to ' + name);
    } else {
      setOutput('phone');
      notify('Songs play on ' + name + ' now');
    }
  }
  if (app.S) { renderMini(app.S); renderQueue(app.S); if (app.qdOpen) { fetchQueue(); drawNP(); } }
}

function miniPlaying(on) {
  $('mini').classList.toggle('paused', !on);
  $('miniPlayIco').toggleAttribute('hidden', on);
  $('miniPauseIco').toggleAttribute('hidden', !on);
  $('miniPlay').title = on ? 'Pause (Space)' : 'Play (Space)';
  $('miniPlay').setAttribute('aria-label', on ? 'Pause' : 'Play');
}

/// Whether its time moves: not while it waits for more of the song.
const runs = n => !!n.playing && !n.loading;

function npPos() {
  if (!app.NP) return 0;
  const p = runs(app.NP) ? npBase + (performance.now() - npAt) : npBase;
  return app.NP.dur ? Math.min(p, app.NP.dur) : p;
}

function tickMini() {
  if (!app.NP || npScrub) return;
  const p = npPos();
  $('miniPos').textContent = clock(p);
  paintSeek(app.NP.dur ? p / app.NP.dur : 0);
  const bar = $('miniBar');
  bar.setAttribute('aria-valuemax', String(Math.round((app.NP.dur || 0) / 1000)));
  bar.setAttribute('aria-valuenow', String(Math.round(p / 1000)));
  bar.setAttribute('aria-valuetext', clock(p) + ' of ' + clock(app.NP.dur));
  seekLoop();
  if (app.qdOpen && qdMode === 'lyrics') tickLyrics();
  if (app.qdOpen && qdMode === 'roadmap') tickRoad();
}

// ── The seek bar: fill, hover ghost and knob, moved by transform ──

let seekFrame = 0, seekLast = -1, seekGot = 0;
function paintSeek(f) {
  f = Math.max(0, Math.min(1, f || 0));
  // The part of a streamed song that is here, lighter, from where it plays.
  const s = app.NP && app.NP.stream, got = s && s.until != null ? Math.max(f, Math.min(1, s.until)) : 0;
  if (got !== seekGot) { seekGot = got; $('miniBar').querySelector('.seek-got').style.transform = 'scaleX(' + got + ')'; }
  if (Math.abs(f - seekLast) < 0.0005) return;
  seekLast = f;
  const bar = $('miniBar');
  bar.querySelector('.seek-fill').style.transform = 'scaleX(' + f + ')';
  const knob = bar.querySelector('.seek-knob');
  const shown = bar.classList.contains('hov') || bar.classList.contains('drag') || bar.matches(':focus-visible');
  knob.style.transform = 'translateX(' + (f * bar.clientWidth) + 'px) scale(' + (shown ? 1 : 0) + ')';
}
/// While playing and in view, the fill glides every frame; the times
/// beside it still change four times a second.
function seekLoop() {
  if (seekFrame || !app.NP || !runs(app.NP) || npScrub || document.hidden) return;
  seekFrame = requestAnimationFrame(() => {
    seekFrame = 0;
    if (!app.NP || npScrub) return;
    paintSeek(app.NP.dur ? npPos() / app.NP.dur : 0);
    seekLoop();
  });
}

export async function nowCmd(op, extra) {
  if (isMac()) return macCmd(op, extra || {});
  const r = await post('/api/now/cmd', {op, ...(extra || {})});
  if (!r._ok) npWant = null;
  return r;
}

function paintToggles(n) {
  $('miniRep').hidden = !canDo('repeat');
  $('miniRep').setAttribute('aria-pressed', String(n.repeat !== 'none'));
  $('miniRep').dataset.mode = n.repeat;
  $('miniRep').title = REPEAT_SAYS[n.repeat] + ' · click: ' + REPEAT_SAYS[REPEAT_NEXT[n.repeat]].toLowerCase();
  // Shuffle | Auto-Play switch. The phone already keeps them apart (one
  // turns the other off), so it has three states: off, Shuffle, Auto-Play.
  const sw = $('miniMode');
  const canShuf = canDo('shuffle');
  const canAp = !isMac() && rpcCan(app.S, 'player.autoplay');
  sw.hidden = !canShuf && !canAp;
  const on = n.autoplay && canAp ? 'autoplay' : n.shuffle ? 'shuffle' : '';
  sw.dataset.on = on;
  const shuf = sw.querySelector('[data-m=shuffle]'), ap = sw.querySelector('[data-m=autoplay]');
  shuf.hidden = !canShuf; ap.hidden = !canAp;
  if (on) sw.style.setProperty('--x', on === 'autoplay' && canShuf ? '1' : '0');
  shuf.setAttribute('aria-pressed', String(on === 'shuffle'));
  ap.setAttribute('aria-pressed', String(on === 'autoplay'));
  shuf.title = on === 'shuffle'
    ? 'Shuffle is on: the whole library, in random order. Click to go back to your queue.'
    : 'Shuffle: play the whole library in random order' + (canAp ? ' (turns Auto-Play off)' : '');
  ap.title = on === 'autoplay'
    ? 'Auto-Play is on' + (n.autoplayGenre ? ', around ' + n.autoplayGenre : '') + ': similar songs keep coming. Click to go back to your queue.'
    : 'Auto-Play: keep similar songs coming after this one' + (canShuf ? ' (turns Shuffle off)' : '');
}

async function setAutoplay(on) {
  if (!app.NP || !rpcCan(app.S, 'player.autoplay')) return;
  npHold.autoplay = {v: on, until: performance.now() + 3000};
  app.NP.autoplay = on;
  if (on && app.NP.shuffle) { npHold.shuffle = {v: false, until: performance.now() + 3000}; app.NP.shuffle = false; }
  paintToggles(app.NP);
  if (app.qdOpen) drawNP();
  try {
    await rpcCall('player.autoplay', {on}, {timeoutMs: 8000});
  } catch (e) {
    delete npHold.autoplay;
    notify(e.message || 'Could not change Auto-Play', {kind: 'problem'});
  }
}

export async function startRadio(path, label) {
  if (!rpcCan(app.S, 'player.start_radio')) {
    notify('Connect the phone (live link) to start Radio', {kind: 'problem'});
    return;
  }
  try {
    await rpcCall('player.start_radio', {path}, {timeoutMs: 10000});
    notify('Started Radio from ' + (label || 'track'));
  } catch (e) {
    notify(e.message || 'Could not start Radio', {kind: 'problem'});
  }
}

function setShuffle(on) {
  if (!app.NP) return;
  npHold.shuffle = {v: on, until: performance.now() + 3000};
  if (on && app.NP.autoplay) { npHold.autoplay = {v: false, until: performance.now() + 3000}; app.NP.autoplay = false; }
  app.NP.shuffle = on; paintToggles(app.NP); if (app.qdOpen) drawNP();
  nowCmd('shuffle', {on});
}

function setRepeat(mode) {
  if (!app.NP) return;
  npHold.repeat = {v: mode, until: performance.now() + 3000};
  app.NP.repeat = mode; paintToggles(app.NP); if (app.qdOpen) drawNP();
  nowCmd('repeat', {mode});
}

// ── Play queue drawer: the queue, its road and the lyrics ──
let QD = null, qdRev = null, qdDrag = null, npSig = '';
let qdMode = 'list'; // 'list' | 'roadmap' | 'lyrics'
let roadSig = '';

/// The queue, when there is one to show: the Mac's, or the phone's over a
/// live link.
const hasQueue = () => !!app.S && (isMac() ? macActive() : !!(app.S.queue && app.S.live && app.S.live.up));

function syncQdMode() {
  const canQ = hasQueue(), canRm = canQ;
  if (!canRm && qdMode === 'roadmap') qdMode = 'list';
  if (!canQ && qdMode === 'list') qdMode = 'lyrics';
  const wrap = $('qdModeWrap');
  if (wrap) wrap.hidden = false;
  if ($('qdMode')) {
    for (const b of $('qdMode').children) {
      b.classList.toggle('on', b.dataset.m === qdMode);
      b.hidden = b.dataset.m === 'roadmap' ? !canRm : b.dataset.m === 'list' ? !canQ : false;
    }
  }
  if ($('qdFindWrap')) $('qdFindWrap').hidden = qdMode !== 'list';
  if ($('qdList')) $('qdList').hidden = qdMode !== 'list';
  if ($('qdRoadmap')) $('qdRoadmap').hidden = qdMode !== 'roadmap';
  if ($('qdLyrics')) $('qdLyrics').hidden = qdMode !== 'lyrics';
  $('miniLyrics').setAttribute('aria-pressed', String(!!app.qdOpen && qdMode === 'lyrics'));
  $('miniQueue').setAttribute('aria-pressed', String(!!app.qdOpen && qdMode !== 'lyrics'));
}

// ── The road's other ways (`/js/road.js`) ──
// The phone's station engine finds them, whoever plays; an older phone, or
// none connected, leaves the road without forks.
async function findRoutes(n, rows) {
  const mac = isMac(), none = {found: [], fork: mac ? macFork() : null};
  if (!rpcCan(app.S, 'player.routes')) return none;
  let path = n.path;
  if (mac) {
    // The phone's own copy of the song playing here.
    const r = await post('/api/road', {ref: n.path});
    path = r.phone;
    if (!path) return none;
  }
  const seen = mac ? [...rows, ...((none.fork.left || {}).songs || [])] : rows;
  const avoid = seen.map(r => r.path).filter(p => p && !macOnly(p));
  const d = await rpcCall('player.routes', {path, here: mac, avoid}, {timeoutMs: 8000}).catch(() => null);
  return {found: (d && d.routes) || [], fork: mac ? macFork() : (d && d.fork) || null};
}

/// Where the listener has been, as whoever plays keeps it. Null from a phone
/// that doesn't say.
async function roadFork() {
  if (isMac()) return macFork();
  return rpcCan(app.S, 'player.fork') ? rpcCall('player.fork', {}, {timeoutMs: 8000}) : null;
}

/// Takes [way]. Null when that didn't work (said), or else what the phone
/// answered. The road shows the turn: only what it can't show is said.
async function takeRoute(n, way) {
  try {
    if (isMac()) {
      const paths = way.songs.map(s => s.path);
      // Nothing refills a queue here, so a new route gets a longer stretch.
      const more = way.kind === 'left' ? null
        : await rpcCall('stations.walk', {seed: paths[0], length: 15, avoid: paths}, {timeoutMs: 10000}).catch(() => null);
      for (const s of (more && more.steps) || []) if (s.path && !paths.includes(s.path)) paths.push(s.path);
      return await macRoute(paths, n.path, way.label) ? {} : null;
    }
    const d = await rpcCall('player.take_route', {from: n.path, label: way.label, paths: way.songs.map(s => s.path)}, {timeoutMs: 8000});
    if (!d || d.more !== false) notify((d && d.said) || way.label + ' after this song');
    return d || {};
  } catch (e) { notify(e.message || 'That didn\'t work', {kind: 'problem'}); return null; }
}

async function routeBack() {
  if (isMac()) return macRouteBack() ? {} : null;
  try {
    const d = await rpcCall('player.route_back', {}, {timeoutMs: 8000});
    if (d && d.more) notify(d.said);
    return d || {};
  } catch (e) { notify(e.message || 'That didn\'t work', {kind: 'problem'}); return null; }
}

/// What can be done with a song on the road.
function roadMenu(b, r) {
  const what = '“' + (r.title || 'It') + '”', queued = r.i != null;
  openMenu(b, [
    queued ? {label: 'Play now', icon: 'play', run: () => queueCmd('play_at', {index: r.i, path: r.path})}
      : {label: 'Play now', icon: 'play', disabled: !canDo('play_paths'), run: () => playPaths([r.path], 0, what)},
    queued ? null : {label: 'Play next', icon: 'playnext', disabled: !!queueWhy(), run: () => enqueue('queue_next', [r.path], what)},
    {label: 'Start Radio from this song', icon: 'spark', disabled: macOnly(r.path) || !rpcCan(app.S, 'player.start_radio'), run: () => startRadio(r.path, r.title)},
    {label: 'Song details…', icon: 'info', run: () => openSong(r.path)},
    queued ? '-' : null,
    queued ? {label: 'Remove from the queue', icon: 'x', danger: true, run: async () => { await queueCmd('remove', {index: r.i, path: r.path}); showRoad(); }} : null,
  ].filter(Boolean));
}

export function queueWhy() {
  return playsHere() ? null : queueWhyPhone();
}

function queueWhyPhone() {
  // A phone that can be woken is: the queue waits the few seconds.
  if (app.S && !app.live && app.S.wake && app.S.wake.wakeable) return null;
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

const macOnly = p => typeof p === 'string' && p.startsWith('song:');

export async function playPaths(paths, start, what) {
  if (onServer()) {
    if (!phoneCan('play_paths')) { notify(SERVER_NO_PLAY, {kind: 'problem'}); return; }
    // Songs only the server holds can't play on the phone until streaming
    // (D2.5); the rest go to the phone.
    const want = paths[start];
    paths = paths.filter(p => !macOnly(p));
    if (!paths.length) { notify(SERVER_NO_PLAY, {kind: 'problem'}); return; }
    start = Math.max(0, paths.indexOf(want));
  }
  if (!playsHere() && !phoneCan('play_paths') && chosenOutput() === 'phone') {
    // The phone was chosen but can't take them: this Mac can.
    setOutput('mac');
    notify((queueWhyPhone() || 'The phone can\'t play from here.') + ' Playing on this computer.');
  }
  // Songs only this Mac holds (`song:<id>`) can't play on the phone yet.
  if (!playsHere() && paths.some(macOnly)) {
    if (macOnly(paths[start])) {
      setOutput('mac');
      notify('That song is only on this computer, so it plays here.');
    } else {
      const keep = paths.filter(p => !macOnly(p));
      start = keep.indexOf(paths[start]);
      paths = keep;
    }
  }
  if (playsHere()) { await macPlay(paths, start, what); return; }
  if (!canDo('play_paths')) { notify(queueWhy() || 'Update Mai An on the phone to play from this computer'); return; }
  if (!paths.length) return;
  const from = paths.length > 500 ? Math.max(0, Math.min(start - 100, paths.length - 500)) : 0;
  const cut = paths.slice(from, from + 500);
  const r = await post('/api/now/cmd', {op: 'play_paths', paths: cut, start: start - from});
  if (r._ok) notify('Playing ' + (what || (cut.length === 1 ? 'it' : nTracks(cut.length))) + ' on ' + ((app.S.queue && app.S.queue.device) || (app.live && app.live.name) || 'the phone'));
}

export async function enqueue(op, paths, what) {
  if (playsHere()) return macEnqueue(op, paths, what);
  if (paths.some(macOnly)) {
    paths = paths.filter(p => !macOnly(p));
    if (!paths.length) { notify('Only on this computer: choose This computer to play it'); return; }
  }
  const cut = paths.slice(0, 500);
  const r = await post('/api/now/cmd', {op, paths: cut});
  if (!r._ok) return;
  const n = what || (cut.length === 1 ? 'It' : cut.length + ' tracks');
  notify((op === 'queue_next' ? n + ' plays next' : n + ' is in the queue').replace(/^the/, 'The') + ' on ' + (app.S.queue ? app.S.queue.device : 'the phone') + (paths.length > cut.length ? ' (the first 500)' : ''));
}

export function renderQueue(s) {
  const q = isMac() ? (macActive() ? macQueue() : null) : s.queue && s.live && s.live.up ? s.queue : null;
  $('miniQueue').hidden = !q;
  if (!q) {
    QD = null; qdRev = null;
    if (app.qdOpen) { if (qdMode === 'lyrics' && app.NP) syncQdMode(); else closeQueue(); }
    return;
  }
  const after = Math.max(0, q.total - 1);
  $('miniQueue').title = (after ? 'Up next: ' + after.toLocaleString() + ' track' + (after === 1 ? '' : 's') : 'Up next');
  if (app.qdOpen && q.rev !== qdRev && qdDrag == null) { fetchQueue(); if (qdMode === 'roadmap') showRoad(); }
}

async function fetchQueue() {
  if (isMac()) { QD = macQueue(); qdRev = QD.rev; if (qdDrag == null) drawQueue(); return; }
  qdRev = app.S && app.S.queue ? app.S.queue.rev : null;
  const d = await get('/api/now/queue').catch(() => null);
  if (!d || !d.rows || !app.qdOpen) return;
  QD = d; qdRev = d.rev;
  if (qdDrag == null) drawQueue();
}

/// Opens the drawer on [mode] ('list', 'roadmap', 'lyrics'), or as it
/// was left.
export function openQueue(mode) {
  if (!app.S) return;
  if (mode) qdMode = mode;
  else if (qdMode === 'lyrics') qdMode = 'list';
  if (qdMode !== 'lyrics' && !hasQueue()) return;
  app.qdOpen = true; $('qd').classList.add('open'); $('qdScrim').classList.add('open');
  drawNP();
  syncQdMode();
  // Said at once: arriving later it would push what is read down.
  sayNext(!hasQueue() ? null : isMac() ? macQueue() : app.S.queue);
  if (qdMode === 'roadmap') {
    showRoad(true);
  } else if (qdMode === 'lyrics') {
    showLyrics();
  } else {
    if (!QD) fill('qdList', el('div', {class: 'empty'}, 'Loading the queue…'));
    fetchQueue();
  }
  setTimeout(() => $('qdClose').focus(), 0);
}

export function closeQueue() {
  app.qdOpen = false; qdDrag = null; $('qd').classList.remove('open'); $('qdScrim').classList.remove('open');
  $('miniQueue').setAttribute('aria-pressed', 'false'); $('miniLyrics').setAttribute('aria-pressed', 'false');
  $('qdFind').value = ''; fill('qdFound'); $('qdFound').classList.remove('show');
}

async function queueCmd(op, extra) {
  if (isMac()) { await macCmd(op, extra || {}); fetchQueue(); return {_ok: true}; }
  const r = await post('/api/now/cmd', {op, rev: QD ? QD.rev : null, ...(extra || {})});
  if (!r._ok) { qdRev = null; fetchQueue(); }
  return r;
}

/// Under the drawer's title: where the queue is, and what is left of it.
function sayNext(q) {
  const after = q ? Math.max(0, q.total - 1) : 0;
  $('qdSub').textContent = q ? 'On ' + q.device + ' · ' + (after ? nTracks(after) + ' up next' : 'nothing after this') : '';
}

function drawQueue() {
  const d = QD; if (!d) return;
  const rows = d.rows, rest = rows.slice(1);
  const mac = isMac(), after = Math.max(0, d.total - 1), canMove = !d.shuffle || mac;
  sayNext(d);
  fill('qdMore', more(b => [
    {label: 'Save up next as a playlist…', icon: 'addpl', disabled: !rows.length, run: () => app.newPlaylistPop(b, rows.map(x => x.path))},
    {label: 'Clear up next', icon: 'trash', danger: true, disabled: !rest.length, run: clearUpcoming},
  ], 'Queue actions'));
  const kids = [];
  if (d.shuffle && !mac) kids.push(notice('acc', 'shuffle', el('span', {}, el('b', {}, 'Shuffle is on. '), 'This is the order they play in. Turn shuffle off on the phone to reorder.')));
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
  const sig = [
    n.path, n.art, n.shuffle, n.repeat, !!n.autoplay, n.autoplayGenre || '',
    canDo('shuffle'), canDo('repeat'),
    rpcCan(app.S, 'player.autoplay'), rpcCan(app.S, 'player.start_radio'),
    app.S.library.known, n.mac ? fromSays(n) : '', n.label || '', rpcCan(app.S, 'player.copies'),
    otherCompanions().length, isMac(), phoneCan('play_paths'),
  ].join('|');
  if (sig === npSig) return;
  npSig = sig;
  const badges = [];
  if (n.autoplay && n.autoplayGenre) {
    badges.push(badge('Auto-Play · ' + n.autoplayGenre, 'acc'));
  }
  const lnk = (text, k) => text ? el('span', {class: 'lnk', title: 'Show in the Library', onclick: () => { closeQueue(); app.setFilter(k, text); }}, text) : null;
  fill('np', el('div', {class: 'np-art'}, n.art ? pictureOr(coverUrl(n.art), () => icon('note')) : icon('note')),
    el('div', {class: 'np-t'}, el('b', {}, n.title || 'Unknown'), el('div', {class: 'small mute'}, lnk(n.artist, 'artist'), n.artist && n.album ? ' · ' : null, lnk(n.album, 'album')),
      n.mac ? el('div', {class: 'tiny mute', style: 'margin-top:4px'}, fromSays(n)) : null,
      badges.length ? el('div', {class: 'btns', style: 'margin-top:6px'}, badges) : null));
}

export function initPlayer() {
  setInterval(tickMini, 250);
  onMacChange(() => {
    if (!app.S || !playsHere()) return;
    renderMini(app.S); renderQueue(app.S);
    if (app.qdOpen) { fetchQueue(); drawNP(); }
  });
  // A second click closes what the first opened.
  const toggle = (b, open) => b.addEventListener('click', e => {
    e.stopPropagation();
    const m = getMenuOpen();
    if (m && m.anchor === b) closeMenu(); else open(b);
  });
  toggle($('miniOn'), b => {
    const n = app.NP;
    menuSong = n && n.path;
    const live = !!(n && n.stream && n.stream.words);
    openMenu(b, [{head: 'Plays on', sub: live ? howSays(n) : '', live}, {tiles: outputItems(), title: 'Plays on'}]);
  });
  toggle($('miniQual'), b => app.NP && openQuality(b, app.NP));
  $('miniGo').addEventListener('click', e => streamSmaller(e.currentTarget));
  $('miniPlay').addEventListener('click', () => {
    if (!app.NP) return;
    npBase = npPos(); npAt = performance.now();
    app.NP.playing = !app.NP.playing;
    npWant = {playing: app.NP.playing, until: performance.now() + 2500};
    miniPlaying(app.NP.playing);
    nowCmd('toggle');
  });
  $('miniPrev').addEventListener('click', () => nowCmd('previous'));
  $('miniMode').addEventListener('click', e => {
    const b = e.target.closest('button[data-m]');
    if (!b || !app.NP) return;
    if (b.dataset.m === 'shuffle') setShuffle(!app.NP.shuffle);
    else setAutoplay(!app.NP.autoplay);
  });
  $('miniRep').addEventListener('click', () => app.NP && setRepeat(REPEAT_NEXT[app.NP.repeat] || 'none'));
  if ($('qdMode')) {
    $('qdMode').addEventListener('click', e => {
      const m = e.target.dataset && e.target.dataset.m;
      if (!m || m === qdMode) return;
      qdMode = m;
      syncQdMode();
      if (qdMode === 'roadmap') showRoad(true);
      else if (qdMode === 'lyrics') showLyrics();
      else fetchQueue();
    });
  }
  fill('miniMore', more(b => miniMenu(b), 'More for this song'));
  const toggleNP = () => app.qdOpen ? closeQueue() : openQueue(hasQueue() ? undefined : 'lyrics');
  $('miniOpen').addEventListener('click', toggleNP);
  $('miniTitle').addEventListener('click', toggleNP);
  // Hovering the bar shows the time a click would jump to, and a ghost up
  // to there; pressing drags the knob, letting go seeks.
  const bar = $('miniBar'), tip = $('miniTip'), ghost = bar.querySelector('.seek-ghost');
  const at = e => { const r = bar.getBoundingClientRect(); return Math.max(0, Math.min(1, (e.clientX - r.left) / r.width)); };
  let dragF = 0;
  const knobShow = () => { seekLast = -1; paintSeek(npScrub ? dragF : app.NP && app.NP.dur ? npPos() / app.NP.dur : 0); };
  bar.addEventListener('pointermove', e => {
    if (!app.NP || !app.NP.dur) { tip.hidden = true; return; }
    const f = at(e);
    tip.textContent = clock(f * app.NP.dur);
    tip.style.left = (f * bar.clientWidth) + 'px';
    tip.hidden = false;
    ghost.style.transform = 'scaleX(' + f + ')';
    if (npScrub) { dragF = f; $('miniPos').textContent = clock(f * app.NP.dur); seekLast = -1; paintSeek(f); }
  });
  bar.addEventListener('pointerenter', () => { bar.classList.add('hov'); knobShow(); });
  bar.addEventListener('pointerleave', () => { bar.classList.remove('hov'); tip.hidden = true; knobShow(); });
  bar.addEventListener('pointerdown', e => {
    if (e.button !== 0 || !app.NP || !app.NP.dur) return;
    e.preventDefault();
    bar.setPointerCapture(e.pointerId);
    bar.focus({preventScroll: true});
    npScrub = true;
    bar.classList.add('drag');
    dragF = at(e);
    $('miniPos').textContent = clock(dragF * app.NP.dur);
    seekLast = -1; paintSeek(dragF);
  });
  const release = commit => {
    if (!npScrub) return;
    npScrub = false;
    bar.classList.remove('drag');
    if (commit && app.NP && app.NP.dur) {
      const ms = Math.round(dragF * app.NP.dur);
      npBase = ms; npAt = performance.now();
      nowCmd('seek', {ms});
    }
    knobShow();
    tickMini();
  };
  bar.addEventListener('pointerup', () => release(true));
  bar.addEventListener('pointercancel', () => release(false));
  bar.addEventListener('focus', knobShow);
  bar.addEventListener('blur', knobShow);
  document.addEventListener('visibilitychange', () => tickMini());
  $('miniNext').addEventListener('click', () => nowCmd('next'));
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
  $('miniQueue').addEventListener('click', () => app.qdOpen && qdMode !== 'lyrics' ? closeQueue() : openQueue(qdMode === 'lyrics' ? 'list' : undefined));
  $('miniLyrics').addEventListener('click', () => app.qdOpen && qdMode === 'lyrics' ? closeQueue() : openQueue('lyrics'));
  mountLyrics($('qdLyrics'), {
    ref: () => app.NP && app.NP.path ? app.NP.path : '',
    who: () => app.NP ? {title: app.NP.title, artist: app.NP.artist} : {},
    pos: () => npPos(),
    seek: ms => { if (!app.NP) return; npBase = ms; npAt = performance.now(); tickMini(); nowCmd('seek', {ms: Math.round(ms)}); },
  });
  mountRoad($('qdRoadmap'), {
    now: () => app.NP,
    pos: () => npPos(),
    seek: ms => { if (!app.NP) return; npBase = ms; npAt = performance.now(); tickMini(); nowCmd('seek', {ms}); },
    queue: () => isMac() ? Promise.resolve(macQueue()) : get('/api/now/queue'),
    routes: findRoutes, fork: roadFork, take: takeRoute, back: routeBack,
    onRoute: () => !!(app.NP && app.NP.onRoute),
    menu: roadMenu,
  });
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
