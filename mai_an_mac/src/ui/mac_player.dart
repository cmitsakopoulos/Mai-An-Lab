/// The player on this Mac (`/js/macplayer.js`, Library 4.0 step 2.9).
///
/// Songs play in the page through Web Audio: an `<audio>` element feeds
/// Punch (`/js/punch-worklet.js`, the phone's processor), the phone's
/// 10-band EQ (biquads) and a limiter. The sound settings
/// are the phone's (`dsp.state`), kept here for when it's away. The
/// Mac says which file plays (`POST /api/play/resolve`): its own best copy,
/// else streamed from the phone. The queue lives here; the mini-player and
/// the queue drawer show it when the output is this Mac. [macNow] answers
/// in the shape of the phone's `now` frames so they draw it the same way.
const uiMacPlayerJs = r'''
import {app} from '/js/state.js';
import {post, notify, nTracks} from '/js/core.js';
import {coverKey} from '/js/covers.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {EQ_FILTERS, EQ_Q, filterGains} from '/js/sound.js';

const OUT_KEY = 'maian.output', SOUND_KEY = 'maian.mac_sound';
const MP = {q: [], base: [], i: -1, repeat: 'none', shuffle: false, rev: 0, fails: 0, started: 0, heard: 0, lastT: 0, source: 'you', art: null, seekTo: null, back: null};
let audio = null, ctx = null, chain = null, onChange = () => {};
// A 0-sample WAV, played inside the click: WebKit then lets the song start
// after the Mac (or the phone) answers.
const SILENT = 'data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=';
const silent = () => !!audio && audio.src.startsWith('data:');

function unlock() {
  graph();
  if (ctx && ctx.state === 'suspended') ctx.resume();
  if (audio.paused && !audio.getAttribute('src')) { audio.src = SILENT; audio.play().catch(() => {}); }
}

export const MAC_OPS = new Set(['play', 'pause', 'toggle', 'next', 'previous', 'seek', 'shuffle', 'repeat',
  'play_paths', 'queue_next', 'queue_last', 'play_at', 'remove', 'move', 'clear_upcoming']);

export function onMacChange(fn) { onChange = fn; }
const changed = () => { MP.rev++; onChange(); tell(); keepAhead(); friendSoon(); partySoon(); };

// ── Friends: now playing and listening along (F4) ──
// What plays here goes to the Companion, which tells friends who may see
// it and, while following someone, answers with what to do to stay with
// them. Only song references and times; the server works out the rest.
const FL = {timer: null, soon: null, busy: false, again: false, wake: -1, sent: ''};
function friendSoon() {
  if (FL.soon || !(app.S && app.S.friends && app.S.friends.listen_on)) return;
  FL.soon = setTimeout(() => { FL.soon = null; friendReport(); }, 300);
}
/// The state stream says the Companion wants a report now.
export function friendWake(f) {
  if (!f || f.listen_wake === FL.wake) return;
  const first = FL.wake < 0;
  FL.wake = f.listen_wake;
  if (!first || f.listen_on) friendReport();
}
async function friendReport() {
  if (onServer() || !(app.S && app.S.friends && app.S.friends.listen_on)) { clearTimeout(FL.timer); FL.timer = null; return; }
  if (FL.busy) { FL.again = true; return; }
  FL.busy = true;
  let every = null;
  try {
    const it = MP.q[MP.i];
    const t0 = performance.now();
    const r = await post('/api/friends/player', it ? {ref: it.ref, pos: audio ? audio.currentTime * 1000 : 0, playing: !!(audio && !audio.paused)} : {});
    every = r && r.every_ms || null;
    if (r && r.order) await friendObey(r.order, (performance.now() - t0) / 2);
  } catch (_) {} finally { FL.busy = false; }
  clearTimeout(FL.timer);
  FL.timer = every ? setTimeout(friendReport, every) : null;
  if (FL.again) { FL.again = false; friendReport(); }
}
async function friendObey(o, lag) {
  const pos = o.pos + (o.playing ? lag : 0);
  switch (o.op) {
    case 'load':
      if (o.ref) await macPlay([o.ref], 0, null, {at: pos / 1000, paused: !o.playing, quiet: true, source: 'friend'});
      break;
    case 'seek': if (audio) audio.currentTime = Math.max(0, pos / 1000); break;
    case 'play': if (audio) { audio.currentTime = Math.max(0, pos / 1000); audio.play().catch(() => {}); } break;
    case 'pause': if (audio) audio.pause(); break;
  }
}

// ── Party queue (F5) ──
// While a party is on, this player tells the Companion what plays and
// what's queued; the answer has the guests' songs, which play next here in
// turn, and whether they voted to skip.
const PQ = {timer: null, soon: null, busy: false, again: false, rev: -1};
const partyOn = () => !onServer() && !!(app.S && app.S.party && app.S.party.on);
function partySoon() {
  if (PQ.soon || !partyOn()) return;
  PQ.soon = setTimeout(() => { PQ.soon = null; partyReport(); }, 300);
}
/// The state stream: a party started or ended, or a guest did something.
export function partyWake(p) {
  if (!p) return;
  if (!p.on) { clearTimeout(PQ.timer); PQ.timer = null; PQ.rev = -1; return; }
  if (p.rev !== PQ.rev) { PQ.rev = p.rev; partySoon(); }
}
async function partyReport() {
  if (!partyOn()) { clearTimeout(PQ.timer); PQ.timer = null; return; }
  if (PQ.busy) { PQ.again = true; return; }
  PQ.busy = true;
  try {
    const it = MP.q[MP.i];
    const d = audio && isFinite(audio.duration) && audio.duration > 0 ? audio.duration * 1000 : it ? it.dur || 0 : 0;
    const r = await post('/api/party/player', {
      ref: it ? it.ref : null, pos: audio && it ? audio.currentTime * 1000 : 0, dur: d || null,
      playing: !!(it && audio && !audio.paused), next: MP.q.slice(MP.i + 1, MP.i + 201).map(x => x.ref),
    });
    for (const a of (r && r.add) || []) await macEnqueue('queue_guest', [a.ref], 'A song from ' + (a.by || 'a guest'));
    if (r && r.skip && MP.q[MP.i]) { advance(1, false); notify('Skipped: the guests voted'); }
  } catch (_) {} finally { PQ.busy = false; }
  clearTimeout(PQ.timer);
  PQ.timer = partyOn() ? setTimeout(partyReport, 2000) : null;
  if (PQ.again) { PQ.again = false; partyReport(); }
}

// ── Kept ahead: songs only the phone holds come whole while it answers ──
// An iPhone stops answering soon after its screen locks; the queue from the
// song playing on is fetched into this computer's cache first, so it plays
// on without the phone (`/api/play/keep`).
let keepSent = '';
function keepAhead() {
  if (onServer()) return;
  const refs = MP.i < 0 ? [] : MP.q.slice(MP.i).filter(x => x.stream).map(x => x.ref);
  const key = JSON.stringify(refs);
  if (key === keepSent) return;
  keepSent = key;
  // Where the song plays now: its copy starts there (a handover lands mid-song).
  const it = MP.q[MP.i], sec = MP.seekTo ?? (MP.loading || !audio ? 0 : audio.currentTime);
  const dur = (it && it.dur / 1000) || (audio && isFinite(audio.duration) && audio.duration) || 0;
  post('/api/play/keep', {refs, can: canPlay(), at: it && it.stream && dur > 0 ? sec / dur : 0}).catch(() => {});
}

// ── The phone's Plays on (5.0 D2.9) ──
// The phone hands its queue here, or works the songs it handed over; the
// computer tells it what plays, so it can show it and take it back.
let tellTimer = null, reports = Promise.resolve(), reportPending = false;
function reportNow() {
  clearTimeout(tellTimer);
  tellTimer = null;
  // Keep at most one update behind an in-flight report. An older HTTP
  // request mustn't put the previous title back after the next command.
  if (!reportPending && !onServer()) {
    reportPending = true;
    reports = reports.then(() => {
      reportPending = false;
      return post('/api/play/now', {now: macNow()});
    }).catch(() => {});
  }
  return reports;
}
function tell() {
  if (tellTimer || onServer()) return;
  tellTimer = setTimeout(reportNow, 300);
}
// Started by the first handover, not on load.
let telling = null, handover = null, selection = 0;

/// A command from the phone, as the computer's event stream brings it.
export async function fromPhone(cmd) {
  if (onServer() || !cmd || !cmd.op) return;
  if (cmd.op === 'play_paths') {
    setOutput('mac');
    telling ??= setInterval(() => { if (MP.handed && macActive()) tell(); }, 2000);
    const pending = macPlay(cmd.paths || [], cmd.start || 0, null, {at: cmd.at ?? null, paused: cmd.paused === true, source: 'phone', quiet: true});
    handover = pending;
    try {
      if (!await pending || handover !== pending) return;
      if (!cmd.replaceHandover) notify('Playing here from ' + (cmd.from || 'the phone') + '.');
    } finally {
      if (handover === pending) handover = null;
    }
  } else if (cmd.op === 'stop') {
    handover = null;
    stopMac();
  } else if (MAC_OPS.has(cmd.op)) {
    const requested = selection;
    if (handover && (!await handover || selection !== requested)) return;
    await macCmd(cmd.op, cmd);
  }
  await reportNow();
}

// ── Output: where the next song plays ──
// 5.0 D2.1: nothing plays on the server; its page only reaches the phone.
export const onServer = () => !!(app.S && app.S.role === 'server');
export const SERVER_NO_PLAY = 'Nothing plays on the server. Play on your phone or a Companion; they can stream songs from here.';
export function chosenOutput() { return onServer() ? 'phone' : localStorage.getItem(OUT_KEY); }
export function setOutput(o) { if (!onServer()) localStorage.setItem(OUT_KEY, o); }

// ── What this browser decodes ──
let CAN = null;
export function canPlay() {
  if (CAN) return CAN;
  const a = document.createElement('audio');
  const ok = t => a.canPlayType(t) !== '';
  CAN = [
    ['flac', 'audio/flac'], ['mp3', 'audio/mpeg'], ['aac', 'audio/mp4; codecs="mp4a.40.2"'],
    ['alac', 'audio/mp4; codecs="alac"'], ['ogg', 'audio/ogg; codecs="vorbis"'],
    ['opus', 'audio/ogg; codecs="opus"'], ['wav', 'audio/wav'], ['aiff', 'audio/aiff'],
  ].filter(([, t]) => ok(t)).map(([k]) => k);
  return CAN;
}

async function resolve(refs) {
  const out = [];
  for (let k = 0; k < refs.length; k += 1000) {
    const r = await post('/api/play/resolve', {refs: refs.slice(k, k + 1000), can: canPlay()});
    if (!r._ok) throw new Error(r.error || 'The computer couldn\'t find these');
    out.push(...r.items);
  }
  return out;
}

// ── The audio graph ──
function graph() {
  if (audio) return;
  audio = new Audio();
  audio.preload = 'auto';
  audio.addEventListener('ended', () => { if (silent()) return; record(true); advance(1, true); });
  audio.addEventListener('error', () => {
    const it = MP.q[MP.i];
    if (!it || it.retryAt != null || MP.loading || !audio.getAttribute('src') || silent()) return;
    // A streamed song over a slow link can stall past the player's patience
    // (a big index at the end of an M4A comes first): once, it picks up
    // where it was instead of skipping. The parts already here are kept.
    if (it.stream && it.url && !it.retried) {
      it.retried = true;
      MP.seekTo = MP.seekTo ?? audio.currentTime;
      audio.src = it.url;
      audio.play().catch(() => changed());
      return;
    }
    // Missing remote bytes are not the end of the track: it stays chosen
    // and Play resolves a fresh stream once the device is back.
    if (it.stream) {
      it.retryAt = MP.seekTo ?? audio.currentTime;
      delete it.url;
      audio.pause();
      MP.waitSince = 0;
      const weak = it.from === 'phone' && app.S?.remote?.connected && app.S.remote.weak;
      notify('“' + (it.title || 'This track') + '” stopped streaming' + (weak ? ': the connection to the phone is weak' : '') + '. Check the connection and press Play to retry.', {kind: 'problem'});
      changed();
      return;
    }
    MP.fails++;
    notify('“' + (it.title || 'This track') + '” couldn\'t play here' + (MP.fails >= 3 ? '; stopped' : ''), {kind: 'problem'});
    if (MP.fails < 3) advance(1, true); else { audio.pause(); changed(); }
  });
  // Unpaused with no data at the playhead: it says so (`loading`, `stalled`)
  // rather than "playing" while nothing is heard.
  audio.addEventListener('waiting', () => { if (markWaiting()) changed(); });
  audio.addEventListener('seeking', () => { if (markWaiting()) changed(); });
  audio.addEventListener('playing', () => { if (MP.waitSince) { MP.waitSince = 0; changed(); } });
  audio.addEventListener('timeupdate', () => {
    const t = audio.currentTime;
    if (MP.waitSince && t > MP.lastT && audio.readyState >= 3) { MP.waitSince = 0; changed(); }
    if (!audio.paused && t > MP.lastT && t - MP.lastT < 2) MP.heard += t - MP.lastT;
    MP.lastT = t;
  });
  audio.addEventListener('loadedmetadata', () => {
    if (silent() || MP.loading) return;
    if (MP.seekTo != null) { audio.currentTime = Math.min(MP.seekTo, audio.duration || MP.seekTo); MP.seekTo = null; }
    changed();
  });
  audio.addEventListener('pause', () => { MP.waitSince = 0; });
  for (const e of ['play', 'pause', 'seeked']) audio.addEventListener(e, changed);
  audio.addEventListener('seeking', flushPunch);
  try {
    ctx = new (window.AudioContext || window.webkitAudioContext)();
    const src = ctx.createMediaElementSource(audio);
    const bands = EQ_FILTERS.map(({type, f}) => {
      const b = ctx.createBiquadFilter();
      b.type = type;
      b.frequency.value = f;
      b.Q.value = EQ_Q; // one octave, as the phone's bands are
      b.gain.value = 0;
      return b;
    });
    const gain = ctx.createGain();
    // A boosted band never clips.
    const lim = ctx.createDynamicsCompressor();
    lim.threshold.value = -1; lim.knee.value = 0; lim.ratio.value = 20;
    lim.attack.value = 0.002; lim.release.value = 0.08;
    let n = src;
    for (const b of bands) { n.connect(b); n = b; }
    n.connect(gain); gain.connect(lim); lim.connect(ctx.destination);
    chain = {bands, gain, punch: null};
    applySound();
    // Punch goes in first once its worklet loads (needs a secure page:
    // localhost is). Without it the rest still plays.
    if (ctx.audioWorklet) {
      ctx.audioWorklet.addModule('/js/punch-worklet.js').then(() => {
        const node = new AudioWorkletNode(ctx, 'maian-punch');
        src.disconnect();
        src.connect(node);
        node.connect(bands[0]);
        node.port.onmessage = e => { if (onMeter && e.data.meter) onMeter(e.data.meter); };
        chain.punch = node;
        applySound();
      }).catch(() => {});
    }
  } catch (_) {
    chain = null; // Plays without EQ.
  }
}

// Starts the stall clock (once) when it should play but has no data; after
// 10 s a song that comes from another device says what it waits for.
function markWaiting() {
  if (!MP.q[MP.i]?.stream || MP.loading || !audio || audio.paused || silent() || audio.ended || audio.readyState >= 3 || MP.waitSince) return false;
  const since = MP.waitSince = Date.now(), it = MP.q[MP.i];
  setTimeout(() => {
    if (audio.paused || MP.waitSince !== since || MP.q[MP.i] !== it || !it || !it.stream || audio.readyState >= 3) return;
    notify('Waiting for ' + (it.device || 'the phone') + ': the rest of “' + (it.title || 'this song') + '” isn\'t on this computer yet', {kind: 'problem'});
  }, 10000);
  return true;
}

// ── Sound: the phone's EQ and Punch (2.9c) ──
// Kept here so they apply while the phone is away: `{eq: {enabled, gains},
// punch}` (punch in PunchProcessor's names).
let sound = loadSound(), soundAt = 0, soundAsking = null, onMeter = null, plainAt = null;

function loadSound() {
  try { return JSON.parse(localStorage.getItem(SOUND_KEY)) || null; } catch (_) { return null; }
}

/// Takes the phone's `dsp.state` answer (from here or the Sound page).
export function soundFromPhone(dsp) {
  if (!dsp || !dsp.eq) return;
  const pu = dsp.punch || {};
  sound = {
    eq: {enabled: !!dsp.eq.enabled, gains: (dsp.eq.gains || []).map(Number)},
    punch: {
      enabled: pu.enabled === true, crossoversHz: pu.crossovers_hz, amounts: pu.amounts,
      attackMs: pu.attack_ms, releaseMs: pu.release_ms, memoryMs: pu.memory_ms,
      maxBoostDb: pu.max_boost_db, floorDb: pu.floor_db, smoothMs: pu.smooth_ms,
      outputDb: pu.output_db, ceilingDb: pu.ceiling_db, limiterReleaseMs: pu.limiter_release_ms,
      headroomDb: pu.headroom_db, ease: pu.ease,
    },
  };
  soundAt = Date.now();
  try { localStorage.setItem(SOUND_KEY, JSON.stringify(sound)); } catch (_) {}
  applySound();
}

/// Asks the phone for its settings, at most once a minute.
function refreshSound() {
  if (soundAsking || Date.now() - soundAt < 60000 || !rpcCan(null, 'dsp.state')) return;
  soundAsking = rpcCall('dsp.state', {}, {timeoutMs: 8000}).then(soundFromPhone).catch(() => {}).finally(() => { soundAsking = null; });
}

function applySound() {
  if (!chain) return;
  const plain = plainAt != null, eq = sound && sound.eq, on = !plain && !!(eq && eq.enabled);
  const t = ctx.currentTime;
  filterGains(on ? eq.gains : [], ctx.sampleRate).forEach((g, k) => chain.bands[k].gain.setTargetAtTime(g, t, 0.05));
  chain.gain.gain.setTargetAtTime(Math.pow(10, (plainAt || 0) / 20), t, 0.05);
  const punch = (sound && sound.punch) || {enabled: false};
  if (chain.punch) chain.punch.port.postMessage({params: plain ? {...punch, enabled: false} : punch});
}

/// Punch's meter here, while [fn] is set (the Sound page).
export function onMacMeter(fn) { onMeter = fn; }

/// Compare: the plain song, [db] louder so it is as loud as it was with its
/// effects; null puts them back.
export function macPlain(db) {
  plainAt = db == null ? null : Math.max(-12, Math.min(12, db));
  applySound();
}

function flushPunch() { if (chain && chain.punch) chain.punch.port.postMessage({flush: true}); }

// ── Plays: a listen counts as on the phone (30 s, or half a short song) ──
function record(ended) {
  const it = MP.q[MP.i];
  if (!it || MP.heard < 1) { MP.heard = 0; return; }
  const secs = MP.heard;
  MP.heard = 0;
  post('/api/play/played', {ref: it.ref, seconds: Math.round(secs * 10) / 10, dur: it.dur || (audio.duration * 1000) || 0, ended: !!ended, source: it.source || 'you'}).catch(() => {});
}

// ── The queue ──
// ── Songs held elsewhere (the phone, another computer): this computer
// streams them, part by part, through its cache (5.0 D2.6) ──
const asking = new Map();

// A transport failure has no HTTP result. Handle it like an unsuccessful
// prepare for every caller, including the unattended next-song prefetch.
async function prepareCopy(body) {
  try { return await post('/api/play/prepare', body); }
  catch (_) { return {_ok: false}; }
}

/// Opens the stream of [it] here; true once it can play. [quiet]: a
/// prefetch, which says nothing when it can't. The phone decides by its
/// own Stream songs setting (5.3 H0): it sends or says no, it never asks.
async function openStream(it, quiet) {
  if (it.url) return true;
  if (!asking.has(it.ref)) {
    asking.set(it.ref, prepareCopy({ref: it.ref, can: canPlay()}).finally(() => asking.delete(it.ref)));
  }
  const r = await asking.get(it.ref);
  if (r.url) { it.url = r.url; return true; }
  // A refused request was said by post() already.
  if (!quiet && (r._ok || !r.error)) notify(r.error ? 'It couldn\'t be streamed: ' + r.error.charAt(0).toLowerCase() + r.error.slice(1) : 'It couldn\'t be streamed', {kind: 'problem'});
  return false;
}

function prefetchNext() {
  const nx = MP.q[MP.i + 1];
  if (nx && !nx.url && nx.stream) openStream(nx, true);
}

async function load(i, play = true, at = null) {
  graph();
  record(false);
  MP.i = i;
  const it = MP.q[i];
  // A copy chosen on the quality button held for that play only.
  if (it && it.was) { Object.assign(it, it.was); delete it.was; }
  if (it) delete it.retried; // Each play may pick up once after a stall.
  if (it) delete it.retryAt;
  keepSent = '';
  MP.lastT = 0;
  MP.waitSince = 0;
  MP.seekTo = at;
  MP.art = null;
  MP.loading = false;
  if (!it) { audio.pause(); audio.removeAttribute('src'); audio.load(); changed(); return; }
  coverKey(it.ref).then(k => { if (MP.q[MP.i] === it) { MP.art = k; changed(); } });
  if (!it.url) {
    audio.pause();
    MP.loading = true;
    changed();
    const ok = await openStream(it, false);
    if (MP.q[MP.i] !== it) return; // Moved on meanwhile.
    MP.loading = false;
    if (!ok) { it.retryAt = at ?? 0; changed(); return; }
  }
  audio.src = it.url;
  flushPunch();
  refreshSound();
  if (play) {
    if (ctx && ctx.state === 'suspended') ctx.resume();
    audio.play().then(() => { MP.fails = 0; prefetchNext(); }).catch(() => changed());
  }
  changed();
}

function advance(step, auto) {
  if (!MP.q.length) return;
  if (auto && MP.repeat === 'one') return load(MP.i);
  let j = MP.i + step;
  if (j >= MP.q.length) {
    if (MP.repeat === 'all' || !auto) j = 0;
    else { record(false); audio.pause(); MP.i = MP.q.length - 1; audio.currentTime = 0; changed(); return; }
  }
  if (j < 0) j = 0;
  load(j);
}

function playable(items, what) {
  return items.filter(x => x.url || x.stream).map(x => ({...x, dur: x.dur ? x.dur * 1000 : 0, source: what}));
}

/// Why some of [items] can't play here, said once: '' when all can.
function skipped(items) {
  const bad = items.filter(x => !x.url && !x.stream);
  if (!bad.length) return '';
  const why = bad[0].why || 'Not on this computer';
  return bad.length === items.length ? why : nTracks(bad.length) + ' skipped: ' + why.charAt(0).toLowerCase() + why.slice(1);
}

/// Plays [refs] from [start] on this Mac, in place of its queue. [at]:
/// seconds into the first one (a handover).
export async function macPlay(refs, start = 0, what = null, opts = {}) {
  if (onServer()) { notify(SERVER_NO_PLAY, {kind: 'problem'}); return false; }
  const requested = ++selection;
  unlock();
  let items;
  try { items = await resolve(refs); } catch (e) {
    if (requested === selection) notify(e.message, {kind: 'problem'});
    return false;
  }
  if (requested !== selection) return false;
  // Each keeps its place in [refs], so the phone can follow (D2.9).
  items.forEach((x, k) => { x.n = k; });
  MP.handed = opts.source === 'phone';
  const before = playable(items.slice(0, start), opts.source);
  const rest = playable(items.slice(start), opts.source);
  const skip = skipped(items);
  if (!rest.length) { notify(skip || 'Nothing to play', {kind: 'problem'}); return false; }
  MP.q = [...before, ...rest];
  MP.base = MP.q.slice();
  MP.shuffle = false;
  MP.back = null;
  load(before.length, opts.paused !== true, opts.at ?? null);
  if (!opts.quiet || skip) notify((opts.quiet ? '' : 'Playing ' + (what || (rest.length === 1 ? '“' + (rest[0].title || 'it') + '”' : nTracks(rest.length))) + ' on this computer. ') + (skip ? skip + '.' : ''));
  return true;
}

export async function macEnqueue(op, refs, what) {
  if (onServer()) { notify(SERVER_NO_PLAY, {kind: 'problem'}); return; }
  unlock();
  let items;
  let skip = '';
  try { const all = await resolve(refs.slice(0, 500)); skip = skipped(all); items = playable(all, 'you'); } catch (e) { notify(e.message, {kind: 'problem'}); return; }
  if (!items.length) { notify(skip || 'Nothing to add', {kind: 'problem'}); return; }
  if (!MP.q.length) { MP.q = items; MP.base = items.slice(); load(0); return; }
  let at = op === 'queue_last' ? MP.q.length : MP.i + 1;
  if (op === 'queue_guest') { while (at < MP.q.length && MP.q[at].guest) at++; for (const x of items) x.guest = true; }
  MP.q.splice(at, 0, ...items);
  MP.base.push(...items);
  changed();
  const n = what || (items.length === 1 ? 'It' : nTracks(items.length));
  notify((op === 'queue_next' ? n + ' plays next on this computer.' : n + ' is in the queue on this computer.') + (skip ? ' ' + skip + '.' : ''));
}

export function macCmd(op, x = {}) {
  unlock();
  const it = MP.q[MP.i];
  if (it && it.retryAt != null && (op === 'play' || op === 'toggle')) {
    return load(MP.i, true, it.retryAt);
  }
  if (it?.retryAt != null && (op === 'seek' || op === 'previous')) {
    if (op === 'previous' && it.retryAt <= 3 && MP.i > 0) return advance(-1, false);
    it.retryAt = op === 'seek' ? Math.max(0, (x.ms || 0) / 1000) : 0;
    changed();
    return;
  }
  switch (op) {
    case 'toggle': if (!it) break; if (audio.paused) { if (ctx && ctx.state === 'suspended') ctx.resume(); audio.play().catch(() => {}); } else audio.pause(); break;
    case 'play': if (it) audio.play().catch(() => {}); break;
    case 'pause': audio.pause(); break;
    case 'next': advance(1, false); break;
    case 'previous': if (audio.currentTime > 3 || MP.i === 0) { audio.currentTime = 0; } else advance(-1, false); break;
    case 'seek': if (it) audio.currentTime = Math.max(0, (x.ms || 0) / 1000); break;
    case 'repeat': MP.repeat = x.mode || 'none'; changed(); break;
    case 'shuffle': shuffle(!!x.on); break;
    case 'play_at': if (x.index >= 0 && x.index < MP.q.length) load(x.index); break;
    case 'remove': if (x.index > MP.i && x.index < MP.q.length) { MP.q.splice(x.index, 1); changed(); } break;
    case 'move': {
      const {from, to} = x;
      if (from > MP.i && to > MP.i && from < MP.q.length && to < MP.q.length) { const [m] = MP.q.splice(from, 1); MP.q.splice(to, 0, m); changed(); }
      break;
    }
    case 'clear_upcoming': MP.q.length = MP.i + 1; changed(); break;
    case 'play_paths': return macPlay(x.paths || [], x.start || 0);
    case 'queue_next': case 'queue_last': return macEnqueue(op, x.paths || []);
  }
  return Promise.resolve({_ok: true});
}

function shuffle(on) {
  MP.shuffle = on;
  const cur = MP.q[MP.i], later = MP.q.slice(MP.i + 1);
  if (on) {
    for (let k = later.length - 1; k > 0; k--) { const j = Math.floor(Math.random() * (k + 1)); [later[k], later[j]] = [later[j], later[k]]; }
  } else {
    // Back to the order they were added in, from the current song on.
    const left = new Set(later);
    later.length = 0;
    const from = MP.base.indexOf(cur);
    for (const x of [...MP.base.slice(from + 1), ...MP.base.slice(0, Math.max(0, from))]) if (left.has(x)) { later.push(x); left.delete(x); }
    later.push(...left);
  }
  MP.q = [...MP.q.slice(0, MP.i + 1), ...later];
  changed();
}

/// Goes on with [refs] after the song playing ([from]), which plays on.
/// What was to come waits for [macRouteBack]. False when it moved on.
export async function macRoute(refs, from) {
  const it = MP.q[MP.i], requested = selection;
  if (!it || it.ref !== from) return false;
  const all = await resolve(refs), items = playable(all, 'you');
  if (requested !== selection || MP.q[MP.i] !== it) return false;
  if (!items.length) { notify(skipped(all) || 'Nothing to play', {kind: 'problem'}); return false; }
  for (const x of items) x.route = true;
  const later = MP.q.slice(MP.i + 1);
  // Turning again keeps the first queue, and songs added since.
  if (MP.back) MP.back.later.unshift(...later.filter(x => !x.route));
  else MP.back = {later, base: MP.base.slice(), shuffle: MP.shuffle, at: MP.i};
  MP.q = [...MP.q.slice(0, MP.i + 1), ...items];
  MP.base = MP.q.slice();
  MP.shuffle = false;
  changed();
  if (audio && !audio.paused) prefetchNext();
  return true;
}

/// Back to the queue from before [macRoute], without what was heard since.
export function macRouteBack() {
  const b = MP.back;
  if (!b || !MP.q[MP.i]) return false;
  MP.back = null;
  const heard = new Set(MP.q.slice(b.at + 1, MP.i + 1).map(x => x.ref));
  const added = MP.q.slice(MP.i + 1).filter(x => !x.route);
  const later = [...added, ...b.later.filter(x => !heard.has(x.ref))];
  MP.q = [...MP.q.slice(0, MP.i + 1), ...later];
  const known = new Set(b.base);
  MP.base = [...b.base, ...MP.q.filter(x => !known.has(x))];
  MP.shuffle = b.shuffle;
  changed();
  if (audio && !audio.paused) prefetchNext();
  return true;
}

/// Snapshot only. The phone must accept the current row before we stop.
/// Numeric song ids are local to this computer, so send the shared uid.
export function macTakeOver() {
  if (!MP.q.length || MP.i < 0) return null;
  const current = MP.q[MP.i], requested = selection;
  const refs = MP.q.slice(MP.i, MP.i + 500).map(x =>
    x.ref.startsWith('song:') && x.uid ? 'song:' + x.uid : x.ref);
  return {refs, at: current.retryAt ?? MP.seekTo ?? (audio ? audio.currentTime : 0), playing: !!(audio && !audio.paused),
    current: () => requested === selection && MP.q[MP.i] === current};
}

export function stopMac() {
  selection++;
  if (!audio) return;
  record(false);
  audio.pause();
  audio.removeAttribute('src');
  audio.load();
  MP.q = []; MP.base = []; MP.i = -1; MP.handed = false; MP.back = null;
  changed();
}

// A failed media element can already have reset its clock. A newly
// prepared copy replaces the pending retry but keeps its position.
function switchSource(it, url) {
  const playing = !audio.paused;
  MP.seekTo = it.retryAt ?? MP.seekTo ?? audio.currentTime;
  delete it.retryAt;
  delete it.retried;
  MP.waitSince = 0;
  audio.src = url;
  flushPunch();
  refreshSound();
  if (playing) audio.play().catch(() => changed());
  changed();
  return true;
}

/// Plays the song playing here from another of its copies [c] (5.0 D2.7),
/// at the same second; for this play only. True once it plays from it.
export async function macCopy(c) {
  const it = MP.q[MP.i];
  if (!it) return false;
  const r = await prepareCopy({ref: it.ref, can: canPlay(), loc: c.loc, path: c.path});
  if (!r.url) { if (r._ok || !r.error) notify('That copy can\'t play now', {kind: 'problem'}); return false; }
  if (MP.q[MP.i] !== it) return false; // Moved on meanwhile.
  const keys = ['url', 'from', 'device', 'location', 'loc', 'path', 'format', 'lossless', 'label', 'stream'];
  if (!it.was) it.was = Object.fromEntries(keys.map(k => [k, it[k]]));
  const remote = c.here !== true;
  Object.assign(it, {
    url: r.url, stream: remote, from: remote ? (c.kind === 'phone' ? 'phone' : 'computer') : 'mac',
    device: remote ? c.device_name : undefined, location: remote ? undefined : c.location,
    loc: c.loc, path: c.path, format: r.format || c.format, lossless: r.lossless, label: r.label || c.title,
  });
  return switchSource(it, r.url);
}

/// Plays the song playing again as streaming now plans it, from the same
/// second (5.3: a streaming quality picked). A copy chosen for this play
/// is let go.
export async function macReplan() {
  const it = MP.q[MP.i];
  if (!it || !it.stream) return false;
  const r = await prepareCopy({ref: it.ref, can: canPlay()});
  if (!r.url) { if (r._ok || !r.error) notify('It couldn\'t be streamed', {kind: 'problem'}); return false; }
  if (MP.q[MP.i] !== it) return false;
  if (it.was) { Object.assign(it, it.was); delete it.was; }
  it.url = r.url;
  return switchSource(it, r.url);
}

export const macActive = () => MP.i >= 0 && !!MP.q[MP.i];

/// The song playing here, as the phone's `now` frame says it.
export function macNow() {
  const it = MP.q[MP.i];
  if (!it) return null;
  const d = audio && isFinite(audio.duration) && audio.duration > 0 ? audio.duration * 1000 : it.dur || 0;
  // Seconds without data at the playhead, while it should be playing (the
  // browser doesn't always say "waiting" after a seek).
  markWaiting();
  const stalled = MP.waitSince && audio && !audio.paused && audio.readyState < 3 ? Math.max(1, Math.round((Date.now() - MP.waitSince) / 1000)) : 0;
  return {
    path: it.ref, title: it.title, artist: it.artist, album: it.album, art: MP.art,
    pos: (it.retryAt ?? MP.seekTo ?? (audio ? audio.currentTime : 0)) * 1000, age: 0, dur: d,
    playing: !!(audio && !audio.paused), loading: !!MP.loading || stalled > 0, device: 'This computer',
    stalled,
    shuffle: MP.shuffle, repeat: MP.repeat, autoplay: false, mac: true,
    from: it.from, holder: it.device, format: it.format, location: it.location, lossless: it.lossless,
    copy: it.loc != null ? {loc: it.loc, path: it.path} : null, label: it.label, chosen: !!it.was,
    i: MP.handed ? it.n ?? null : null, onRoute: !!MP.back,
  };
}

/// The queue, as `/api/now/queue` answers.
export function macQueue() {
  return {
    rev: 'mac' + MP.rev, device: 'This computer', shuffle: MP.shuffle, total: Math.max(0, MP.q.length - MP.i),
    rows: MP.q.slice(MP.i).map((x, k) => ({i: MP.i + k, path: x.ref, title: x.title, artist: x.artist, dur: x.dur, q: x.source === 'you'})),
  };
}
''';
