/// Mini-player & phone play queue drawer module (`/js/player.js`).
const uiPlayerJs = r'''
import {app} from '/js/state.js';
import {
  $, post, get, el, icon, clock, nTracks, fill, empty, notice, more, popper,
  getMenuOpen, closeMenu, linked, notify, go, badge, btn, openMenu,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmAction, hasOpenOverlay} from '/js/components.js';
import {openSong} from '/js/song.js';
import {sendToFriend} from '/js/friends.js';
import {mountLyrics, showLyrics, tickLyrics} from '/js/lyrics.js';
import {
  MAC_OPS, macNow, macQueue, macCmd, macPlay, macEnqueue, macTakeOver, macActive,
  chosenOutput, setOutput, onMacChange, onServer, SERVER_NO_PLAY, stopMac,
  macCopy, macReplan, canPlay as browserPlays,
} from '/js/macplayer.js';

let npBase = 0, npAt = 0, npScrub = false, npWant = null, npArt;
// While playback moves between devices, neither side has it for a moment:
// the bar stays as it was for MINI_HOLD rather than going and coming back.
const MINI_HOLD = 4000;
let miniSeen = 0, miniHoldT = 0;
const npHold = {};
const REPEAT_NEXT = {none: 'one', one: 'all', all: 'none'};
const REPEAT_SAYS = {none: 'Repeat is off', one: 'Repeating this track', all: 'Repeating the queue'};

const phoneCan = op => !!(app.S && linked(app.S) && (app.S.can || []).includes(op));

/// Whether songs play on this Mac (step 2.9): as chosen, else here while
/// something plays here or the phone can't take them.
export function isMac() {
  if (onServer()) return false;
  const c = chosenOutput();
  if (c === 'mac') return true;
  if (c === 'phone') return false;
  return macActive() || !phoneCan('play_paths');
}

export const canDo = op => isMac() ? MAC_OPS.has(op) : phoneCan(op);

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
  if (!up) { app.NP = null; return; }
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
  if (was !== n.path && app.qdOpen && qdMode === 'roadmap') fetchRoadmap();
  if (was !== n.path && app.qdOpen && qdMode === 'lyrics') showLyrics();
  npBase = n.pos + (n.playing ? n.age : 0);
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
      img.src = '/api/now/art?key=' + encodeURIComponent(want);
    }
  }
  miniPlaying(n.playing);
  paintToggles(n);
  const mb = $('miniBoost');
  if (mb) {
    const boost = Number(n.loudnessBoost) || 0;
    mb.hidden = mac || boost <= 0.05;
    if (!mb.hidden) mb.textContent = '⚡ +' + boost.toFixed(1) + ' dB';
  }
  // Quality and Plays on, as the phone's player row has them: a word over
  // the icon. Plays on opens out to name the device on hover, and when it
  // changes.
  // While the player's streaming pick holds (5.3), the label says so, as
  // the phone's does; a song from this computer's own disk isn't streamed.
  const sp = app.S && app.S.stream_prefs, yours = mac && sp && sp.pick_label && (n.from === 'phone' || n.from === 'computer');
  const canQ = mac || rpcCan(app.S, 'player.copies'), qWord = yours ? (sp.pick_label + ' · your choice').toUpperCase() : n.label ? String(n.label).toUpperCase() : 'QUALITY';
  const qb = $('miniQual');
  qb.hidden = !canQ;
  if (canQ && qb.dataset.k !== qWord) {
    qb.dataset.k = qWord;
    qb.replaceChildren(el('small', {}, qWord), icon('hq'));
    qb.title = yours ? 'Streaming at ' + sp.pick_label + ', your choice: which copy plays, and at what quality' : 'Which copy plays' + (n.label ? ': ' + n.label : '');
    qb.setAttribute('aria-label', qb.title);
  }
  const onTitle = (mac ? fromSays(n) + ' · ' : '') + 'Choose where it plays';
  const ob = $('miniOn'), where = mac ? 'This computer' : n.device || 'the phone';
  if (ob.dataset.k !== where + onTitle) {
    const moved = ob.dataset.k != null && !ob.dataset.k.startsWith(where);
    ob.dataset.k = where + onTitle;
    ob.replaceChildren(el('small', {}, mac ? 'COMPUTER' : 'PHONE'),
      el('span', {class: 'dev-row'}, icon(mac ? 'mac' : 'speaker'), el('span', {class: 'dev-name'}, el('span', {}, where))));
    ob.title = onTitle;
    ob.setAttribute('aria-label', 'Plays on ' + where + ': choose where it plays');
    if (moved) { ob.classList.add('show'); clearTimeout(ob._t); ob._t = setTimeout(() => ob.classList.remove('show'), 2600); }
  }
  $('miniDur').textContent = clock(n.dur);
  tickMini();
}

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
  const phonePath = !mac && n.path && !macOnly(n.path);
  return [
    {label: 'Song details…', icon: 'info', disabled: !n.path, run: () => openSong(n.path)},
    {label: 'Add to a playlist…', icon: 'addpl', disabled: !n.path, run: () => app.addToPlaylist(b, [n.path], '“' + (n.title || 'It') + '”')},
    n.path && app.S?.friends?.can_send ? {label: 'Send to a friend…', icon: 'send', run: () => sendToFriend(n.path, '“' + (n.title || 'It') + '”', npPos())} : null,
    phonePath ? {label: 'Edit tags…', icon: 'file', disabled: !rpcCan(app.S, 'meta.apply'), run: () => app.openTrackTagEditor([n.path])} : null,
    !mac && rpcCan(app.S, 'dsp.state') ? {label: 'Sound: EQ and Punch…', icon: 'sliders', run: () => go('audio')} : null,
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
  const phone = (app.live && app.live.name) || (app.S && app.S.queue && app.S.queue.device) || 'the phone';
  const mac = isMac(), can = phoneCan('play_paths');
  return [
    onServer()
      ? {label: 'This computer', icon: 'mac', disabled: true, title: 'Nothing plays on the server'}
      : {label: 'This computer', icon: mac ? 'check' : 'mac', run: () => switchOutput('mac')},
    {label: phone, icon: mac ? 'phone' : 'check', disabled: !can, run: () => switchOutput('phone')},
    can ? null : {note: queueWhyPhone() || 'Update Mai An on the phone to play from here.'},
    // The household's other Companions (5.0 D2.7); a server never plays.
    ...otherCompanions().map(d => ({label: d.name || 'A computer', icon: 'mac', disabled: true, title: 'Playing on another computer isn\'t ready yet'})),
    '-',
    {note: 'What\'s playing moves over, from where it is.'},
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
  const where = c => c.here ? (n.mac ? 'this computer' : 'the phone') : (c.device_name || 'another device');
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
      if (await macReplan()) notify(value == null ? 'Back to your streaming setting' : 'Streaming at ' + title + ', for the songs after this too');
      return;
    }
    try {
      await rpcCall('player.quality', {quality: value}, {timeoutMs: 60000});
      notify(value == null ? 'Back to your streaming setting' : 'Streaming at ' + title + ', for the songs after this too');
    } catch (e) { notify(e.message || String(e), {kind: 'problem'}); }
  };
  openMenu(b, [
    ...(quality ? [
      {note: 'Stream at'},
      ...quality.picks.map(e => ({
        label: e.title, sub: e.detail || null, icon: e.chosen ? 'check' : 'hq',
        run: e.chosen ? () => {} : () => stream(e.value, e.title),
      })),
      quality.yours ? {label: 'Back to the setting', sub: quality.setting, icon: 'refresh', run: () => stream(null)} : null,
      {note: 'Holds for the songs after this too, until the network changes between Wi-Fi and mobile data.'},
      '-',
      {note: 'Play from'},
    ] : []),
    ...list.map(c => ({
      label: c.title, sub: c.why ? c.detail + ' · ' + c.why : c.detail, disabled: !!c.why, title: c.why || null,
      icon: c.chosen ? 'check' : c.kind === 'phone' ? 'phone' : 'mac', run: () => pick(c),
    })),
    '-', {note: 'For this play only.'},
  ]);
}

let switching = false;
export async function switchOutput(to) {
  if (switching) return;
  switching = true;
  try { await moveOutput(to); } finally { switching = false; }
}

async function moveOutput(to) {
  const mac = isMac();
  if ((to === 'mac') === mac) { setOutput(to); return; }
  if (to === 'mac') {
    const n = app.S && app.S.now && app.S.live && app.S.live.up ? app.S.now : null;
    if (n && n.path && rpcCan(app.S, 'queue.hand_over')) {
      try {
        await rpcCall('queue.hand_over', {path: n.path});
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
      if (!ok) setOutput('phone');
    } else notify('Songs play on this computer now');
  } else {
    const h = macTakeOver();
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

function npPos() {
  if (!app.NP) return 0;
  const p = app.NP.playing ? npBase + (performance.now() - npAt) : npBase;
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
}

// ── The seek bar: fill, hover ghost and knob, moved by transform ──

let seekFrame = 0, seekLast = -1;
function paintSeek(f) {
  f = Math.max(0, Math.min(1, f || 0));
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
  if (seekFrame || !app.NP || !app.NP.playing || npScrub || document.hidden) return;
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
    if (app.qdOpen && qdMode === 'roadmap') setTimeout(fetchRoadmap, 400);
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

// ── Play queue drawer & Queue Roadmap ──
let QD = null, qdRev = null, qdDrag = null, npSig = '';
let qdMode = 'list'; // 'list' | 'roadmap' | 'lyrics'
let rmData = null, rmDist = 0.35, rmLoading = false, rmSel = null, rmPreview = [], rmHits = [], rmDistTimer = null;

/// The queue, when there is one to show: the Mac's, or the phone's over a
/// live link.
const hasQueue = () => !!app.S && (isMac() ? macActive() : !!(app.S.queue && app.S.live && app.S.live.up));

function syncQdMode() {
  // The Roadmap is drawn from this computer's catalogue (5.1), whoever plays.
  const canRm = !!app.S, canQ = hasQueue();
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

async function fetchRoadmap() {
  if (!app.qdOpen || qdMode !== 'roadmap') return;
  rmLoading = true;
  if (!rmData) fill('qdRoadmap', empty('spark', 'Loading Queue Roadmap…', 'Reading acoustic coordinates from the library.'));
  try {
    // What plays and what comes next, from whichever player has it.
    const q = isMac() ? macQueue() : await get('/api/now/queue').catch(() => null);
    const rows = (q && q.rows) || [];
    const one = r => ({path: r.path, title: r.title, artist: r.artist, autoplay: !!r.ap});
    const r = await post('/api/roadmap', {
      current: rows.length ? one(rows[0]) : null,
      upcoming: rows.slice(1, 13).map(one),
      distance: rmDist, maxNeighbors: 16, maxClusters: 10,
    });
    if (!r._ok) throw new Error(r.error || 'Could not load Queue Roadmap');
    rmData = r;
    rmSel = null;
    rmPreview = [];
  } catch (e) {
    rmData = {error: e.message || 'Could not load Queue Roadmap'};
  } finally {
    rmLoading = false;
    if (app.qdOpen && qdMode === 'roadmap') drawRoadmap();
  }
}

async function previewRoadmapSeed(path) {
  rmPreview = [];
  if (!path || !rpcCan(app.S, 'stations.walk')) return;
  try {
    const tr = await rpcCall('stations.walk', {seed: path, length: 5}, {timeoutMs: 10000});
    const pts = [];
    if (tr && tr.seed) pts.push(tr.seed.path);
    for (const s of (tr && tr.steps) || []) pts.push(s.path);
    rmPreview = pts;
    if (app.qdOpen && qdMode === 'roadmap') paintRoadmapCanvas();
  } catch (_) {}
}

function drawRoadmap() {
  const host = $('qdRoadmap');
  if (!host) return;
  if (!rmData) {
    fill('qdRoadmap', empty('spark', 'Loading Queue Roadmap…', ''));
    return;
  }
  if (rmData.error) {
    fill('qdRoadmap', notice('bad', 'alert', rmData.error, btn('Retry', fetchRoadmap, 'ghost', 'refresh')));
    return;
  }
  if (!rmData.hasPca) {
    fill('qdRoadmap', empty('wave', 'No acoustic map yet',
      'Analyse tracks on the phone (Phone health → Library upkeep); once the analysis syncs here, the Queue Roadmap draws itself.'));
    return;
  }
  const canvas = el('canvas', {class: 'rm-canvas', id: 'rmCanvas', 'aria-label': 'Live Queue Roadmap'});
  canvas.addEventListener('click', e => {
    const rect = canvas.getBoundingClientRect();
    const x = e.clientX - rect.left;
    const y = e.clientY - rect.top;
    let best = null, bestD = Infinity;
    for (const h of rmHits) {
      const d = Math.hypot(x - h.x, y - h.y);
      if (d <= h.r + 10 && d < bestD) { best = h; bestD = d; }
    }
    rmSel = best;
    rmPreview = [];
    drawRoadmapInfo();
    paintRoadmapCanvas();
    if (best && best.seedPath && best.kind !== 'current') {
      previewRoadmapSeed(best.seedPath);
    }
  });

  const distVal = el('span', {class: 'tiny mute num', style: 'min-width:36px;text-align:right'}, Math.round(rmDist * 100) + '%');
  const distSlider = el('input', {
    type: 'range', min: '0', max: '100', step: '5', value: String(Math.round(rmDist * 100)),
    'aria-label': 'Roadmap distance',
    oninput: e => {
      rmDist = Number(e.target.value) / 100;
      distVal.textContent = Math.round(rmDist * 100) + '%';
      clearTimeout(rmDistTimer);
      rmDistTimer = setTimeout(fetchRoadmap, 180);
    },
  });

  const infoBox = el('div', {id: 'rmInfo'});
  fill('qdRoadmap',
    el('div', {class: 'rm-bar'},
      el('span', {class: 'tiny mute'}, 'Close'),
      distSlider,
      el('span', {class: 'tiny mute'}, 'Far'),
      distVal,
      btn('', fetchRoadmap, 'ghost icon', 'refresh'),
    ),
    el('div', {class: 'rm-wrap'}, canvas),
    el('div', {class: 'legend'},
      el('span', {}, el('i', {style: 'background:var(--accent)'}), 'Now & Up Next'),
      el('span', {}, el('i', {style: 'background:var(--teal)'}), 'Neighbours'),
      el('span', {}, el('i', {style: 'background:var(--violet)'}), 'Clusters'),
    ),
    infoBox,
  );
  drawRoadmapInfo();
  requestAnimationFrame(paintRoadmapCanvas);
}

function drawRoadmapInfo() {
  const box = $('rmInfo');
  if (!box) return;
  if (!rmSel) {
    box.replaceChildren(el('div', {class: 'tiny mute'},
      'Click any neighbour dot or distant genre cluster to preview its trail and reseed Radio from there.'));
    return;
  }
  const s = rmSel;
  const acts = [];
  if (s.seedPath && rpcCan(app.S, 'player.start_radio')) {
    acts.push(btn('Start Radio here', () => startRadio(s.seedPath, s.title), 'primary', 'spark'));
  }
  if (s.seedPath && canDo('play_paths')) {
    acts.push(btn('Play next', () => enqueue('queue_next', [s.seedPath], '“' + s.title + '”'), '', 'playnext'));
    acts.push(btn('Play now', () => playPaths([s.seedPath], 0, '“' + s.title + '”'), 'ghost', 'play'));
  }
  box.replaceChildren(el('div', {class: 'rm-info'},
    el('div', {class: 'row between'},
      el('div', {class: 'grow ell'},
        el('b', {class: 'small ell', style: 'display:block'}, s.title),
        el('div', {class: 'tiny mute ell'}, s.sub),
      ),
      badge(s.tag, s.tone || ''),
    ),
    acts.length ? el('div', {class: 'btns'}, acts) : null,
  ));
}

function paintRoadmapCanvas() {
  const canvas = $('rmCanvas');
  if (!canvas || !rmData || !rmData.hasPca) return;
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const w = canvas.clientWidth || 360;
  const h = canvas.clientHeight || 300;
  canvas.width = Math.round(w * dpr);
  canvas.height = Math.round(h * dpr);
  const ctx = canvas.getContext('2d');
  ctx.scale(dpr, dpr);
  ctx.clearRect(0, 0, w, h);

  const cx = w / 2, cy = h / 2;
  const pad = 28;
  const radius = Math.min(cx, cy) - pad;

  // Gather all coordinates to compute uniform scale.
  let maxR = 0.001;
  const pts = [
    ...(rmData.upcoming || []),
    ...(rmData.neighbors || []),
    ...(rmData.clusters || []),
  ];
  for (const p of pts) {
    if (typeof p.x === 'number' && typeof p.y === 'number') {
      const r = Math.hypot(p.x, p.y);
      if (r > maxR) maxR = r;
    }
  }
  const toScreen = (x, y) => [cx + (x / maxR) * radius, cy - (y / maxR) * radius];

  // Concentric radar rings.
  ctx.strokeStyle = 'rgba(255,255,255,0.07)';
  ctx.lineWidth = 1;
  for (const f of [0.33, 0.66, 1.0]) {
    ctx.beginPath();
    ctx.arc(cx, cy, radius * f, 0, Math.PI * 2);
    ctx.stroke();
  }

  rmHits = [];
  const coordByPath = new Map();
  if (rmData.current && rmData.current.path) coordByPath.set(rmData.current.path, [cx, cy]);

  // Distant clusters.
  for (const c of (rmData.clusters || [])) {
    const [sx, sy] = toScreen(c.x, c.y);
    const r = Math.max(11, Math.min(22, 9 + Math.sqrt(c.count || 1) * 1.8));
    const isSel = rmSel && rmSel.kind === 'cluster' && rmSel.title === c.label;
    ctx.beginPath();
    ctx.arc(sx, sy, r, 0, Math.PI * 2);
    ctx.fillStyle = isSel ? 'rgba(191,90,242,0.42)' : 'rgba(191,90,242,0.18)';
    ctx.fill();
    ctx.strokeStyle = isSel ? '#ffd60a' : 'rgba(191,90,242,0.7)';
    ctx.lineWidth = isSel ? 2 : 1.2;
    ctx.stroke();
    ctx.fillStyle = '#e5e5ea';
    ctx.font = '600 10px -apple-system,system-ui,sans-serif';
    ctx.textAlign = 'center';
    ctx.fillText(String(c.label || '').slice(0, 14), sx, sy + r + 11);
    const rep = c.representative || {};
    if (rep.path) coordByPath.set(rep.path, [sx, sy]);
    rmHits.push({
      kind: 'cluster', x: sx, y: sy, r,
      title: c.label || 'Cluster',
      sub: (c.count || 0) + ' tracks · rep: ' + (rep.title || '') + (rep.artist ? ' — ' + rep.artist : ''),
      tag: (c.count || 0) + ' tracks', tone: 'blue',
      seedPath: rep.path,
    });
  }

  // Immediate neighbours.
  for (const nb of (rmData.neighbors || [])) {
    const [sx, sy] = toScreen(nb.x, nb.y);
    coordByPath.set(nb.path, [sx, sy]);
    const isSel = rmSel && rmSel.seedPath === nb.path;
    ctx.beginPath();
    ctx.arc(sx, sy, isSel ? 6.5 : 4.5, 0, Math.PI * 2);
    ctx.fillStyle = isSel ? '#ffd60a' : '#40c8e0';
    ctx.fill();
    rmHits.push({
      kind: 'neighbor', x: sx, y: sy, r: 7,
      title: nb.title || (nb.path || '').split('/').pop(),
      sub: [nb.artist, nb.genre].filter(Boolean).join(' · '),
      tag: 'Neighbour', tone: '',
      seedPath: nb.path,
    });
  }

  // Upcoming queue path.
  const upCoords = [[cx, cy]];
  for (const u of (rmData.upcoming || [])) {
    if (typeof u.x !== 'number' || typeof u.y !== 'number') continue;
    const [sx, sy] = toScreen(u.x, u.y);
    coordByPath.set(u.path, [sx, sy]);
    upCoords.push([sx, sy]);
  }
  if (upCoords.length > 1) {
    ctx.beginPath();
    ctx.moveTo(upCoords[0][0], upCoords[0][1]);
    for (let i = 1; i < upCoords.length; i++) ctx.lineTo(upCoords[i][0], upCoords[i][1]);
    ctx.strokeStyle = 'rgba(255,214,10,0.65)';
    ctx.lineWidth = 2;
    ctx.stroke();
  }
  for (const u of (rmData.upcoming || [])) {
    if (typeof u.x !== 'number' || typeof u.y !== 'number') continue;
    const [sx, sy] = toScreen(u.x, u.y);
    const isSel = rmSel && rmSel.seedPath === u.path;
    ctx.beginPath();
    ctx.arc(sx, sy, isSel ? 9 : 7.5, 0, Math.PI * 2);
    ctx.fillStyle = '#ffd60a';
    ctx.fill();
    ctx.fillStyle = '#151200';
    ctx.font = '700 9.5px -apple-system,system-ui,sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(String(u.step), sx, sy + 0.5);
    rmHits.push({
      kind: 'upcoming', x: sx, y: sy, r: 9,
      title: u.title || (u.path || '').split('/').pop(),
      sub: [u.artist, u.genre].filter(Boolean).join(' · '),
      tag: u.autoplay ? 'Auto-play #' + u.step : 'Up next #' + u.step, tone: 'acc',
      seedPath: u.path,
    });
  }

  // Preview trajectory if user clicked an off-queue node/cluster.
  if (rmPreview.length > 1) {
    const linePts = rmPreview.map(p => coordByPath.get(p)).filter(Boolean);
    if (linePts.length > 1) {
      ctx.save();
      ctx.setLineDash([4, 4]);
      ctx.beginPath();
      ctx.moveTo(linePts[0][0], linePts[0][1]);
      for (let i = 1; i < linePts.length; i++) ctx.lineTo(linePts[i][0], linePts[i][1]);
      ctx.strokeStyle = '#30d158';
      ctx.lineWidth = 2;
      ctx.stroke();
      ctx.restore();
    }
  }

  // Center node: Now Playing.
  ctx.beginPath();
  ctx.arc(cx, cy, 13, 0, Math.PI * 2);
  ctx.fillStyle = 'rgba(255,214,10,0.22)';
  ctx.fill();
  ctx.beginPath();
  ctx.arc(cx, cy, 7.5, 0, Math.PI * 2);
  ctx.fillStyle = '#ffd60a';
  ctx.fill();
  ctx.strokeStyle = '#151200';
  ctx.lineWidth = 2;
  ctx.stroke();
  if (rmData.current) {
    rmHits.push({
      kind: 'current', x: cx, y: cy, r: 12,
      title: rmData.current.title || 'Now playing',
      sub: [rmData.current.artist, rmData.current.genre].filter(Boolean).join(' · '),
      tag: 'Now playing', tone: 'ok',
      seedPath: rmData.current.path,
    });
  }
}

export function queueWhy() {
  return isMac() ? null : queueWhyPhone();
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
  if (!isMac() && !phoneCan('play_paths') && chosenOutput() === 'phone') {
    // The phone was chosen but can't take them: this Mac can.
    setOutput('mac');
    notify((queueWhyPhone() || 'The phone can\'t play from here.') + ' Playing on this computer.');
  }
  // Songs only this Mac holds (`song:<id>`) can't play on the phone yet.
  if (!isMac() && paths.some(macOnly)) {
    if (macOnly(paths[start])) {
      setOutput('mac');
      notify('That song is only on this computer, so it plays here.');
    } else {
      const keep = paths.filter(p => !macOnly(p));
      start = keep.indexOf(paths[start]);
      paths = keep;
    }
  }
  if (isMac()) { await macPlay(paths, start, what); return; }
  if (!canDo('play_paths')) { notify(queueWhy() || 'Update Mai An on the phone to play from this computer'); return; }
  if (!paths.length) return;
  const from = paths.length > 500 ? Math.max(0, Math.min(start - 100, paths.length - 500)) : 0;
  const cut = paths.slice(from, from + 500);
  const r = await post('/api/now/cmd', {op: 'play_paths', paths: cut, start: start - from});
  if (r._ok) notify('Playing ' + (what || (cut.length === 1 ? 'it' : nTracks(cut.length))) + ' on ' + ((app.S.queue && app.S.queue.device) || (app.live && app.live.name) || 'the phone'));
}

export async function enqueue(op, paths, what) {
  if (isMac()) return macEnqueue(op, paths, what);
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
  $('miniQueueN').textContent = after ? (after > 999 ? '999+' : String(after)) : '';
  if (app.qdOpen && q.rev !== qdRev && qdDrag == null) fetchQueue();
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
  if (qdMode === 'roadmap') {
    fetchRoadmap();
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

function drawQueue() {
  const d = QD; if (!d) return;
  const rows = d.rows, rest = rows.slice(1);
  const mac = isMac(), after = Math.max(0, d.total - 1), canMove = !d.shuffle || mac;
  $('qdSub').textContent = 'On ' + d.device + ' · ' + (after ? nTracks(after) + ' up next' : 'nothing after this');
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
  const boost = Number(n.loudnessBoost) || 0;
  const sig = [
    n.path, n.art, n.shuffle, n.repeat, !!n.autoplay, n.autoplayGenre || '',
    Math.round(boost * 10), canDo('shuffle'), canDo('repeat'),
    rpcCan(app.S, 'player.autoplay'), rpcCan(app.S, 'player.start_radio'),
    app.S.library.known, n.mac ? fromSays(n) : '', n.label || '', rpcCan(app.S, 'player.copies'),
    otherCompanions().length, isMac(), phoneCan('play_paths'),
  ].join('|');
  if (sig === npSig) return;
  npSig = sig;
  const badges = [];
  if (boost > 0.05) {
    badges.push(el('button', {class: 'badge warn mini-boost', title: 'Dynamism active boost — open Audio & DSP', onclick: () => { closeQueue(); go('audio'); }}, '⚡ +' + boost.toFixed(1) + ' dB'));
  }
  if (n.autoplay && n.autoplayGenre) {
    badges.push(badge('Auto-Play · ' + n.autoplayGenre, 'acc'));
  }
  const lnk = (text, k) => text ? el('span', {class: 'lnk', title: 'Show in the Library', onclick: () => { closeQueue(); app.setFilter(k, text); }}, text) : null;
  fill('np', el('div', {class: 'np-art'}, n.art ? el('img', {src: '/api/now/art?key=' + encodeURIComponent(n.art), alt: ''}) : icon('note')),
    el('div', {class: 'np-t'}, el('b', {}, n.title || 'Unknown'), el('div', {class: 'small mute'}, lnk(n.artist, 'artist'), n.artist && n.album ? ' · ' : null, lnk(n.album, 'album')),
      n.mac ? el('div', {class: 'tiny mute', style: 'margin-top:4px'}, fromSays(n)) : null,
      badges.length ? el('div', {class: 'btns', style: 'margin-top:6px'}, badges) : null));
}

export function initPlayer() {
  setInterval(tickMini, 250);
  onMacChange(() => {
    if (!app.S || !isMac()) return;
    renderMini(app.S); renderQueue(app.S);
    if (app.qdOpen) { fetchQueue(); drawNP(); }
  });
  // A second click closes what the first opened.
  const toggle = (b, open) => b.addEventListener('click', e => {
    e.stopPropagation();
    const m = getMenuOpen();
    if (m && m.anchor === b) closeMenu(); else open(b);
  });
  toggle($('miniOn'), b => openMenu(b, outputItems()));
  toggle($('miniQual'), b => app.NP && openQuality(b, app.NP));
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
  if ($('miniBoost')) $('miniBoost').addEventListener('click', () => go('audio'));
  if ($('qdMode')) {
    $('qdMode').addEventListener('click', e => {
      const m = e.target.dataset && e.target.dataset.m;
      if (!m || m === qdMode) return;
      qdMode = m;
      syncQdMode();
      if (qdMode === 'roadmap') fetchRoadmap();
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
