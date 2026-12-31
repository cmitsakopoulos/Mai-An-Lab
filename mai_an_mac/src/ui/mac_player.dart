/// The player on this Mac (`/js/macplayer.js`, Library 4.0 step 2.9).
///
/// Songs play in the page through Web Audio: an `<audio>` element (where
/// that clicks, `PcmAudio` in its place) feeds
/// Punch (`/js/punch-worklet.js`, the phone's processor), the phone's
/// 10-band EQ (biquads) and a limiter. The sound settings
/// are the phone's (`dsp.state`), kept here for when it's away. The
/// Mac says which file plays (`POST /api/play/resolve`): its own best copy,
/// else streamed from the phone. The queue lives here; the mini-player and
/// the queue drawer show it when the output is this Mac. [macNow] answers
/// in the shape of the phone's `now` frames so they draw it the same way.
const uiMacPlayerJs = r'''
import {app} from '/js/state.js';
import {get, post, notify, nTracks} from '/js/core.js';
import {coverKey} from '/js/covers.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {PcmAudio, needsPcm} from '/js/pcmaudio.js';
import {EQ_FILTERS, EQ_Q, filterGains} from '/js/sound.js';

const OUT_KEY = 'maian.output', SOUND_KEY = 'maian.mac_sound';
const MP = {q: [], base: [], i: -1, repeat: 'none', shuffle: false, rev: 0, fails: 0, started: 0, heard: 0, lastT: 0, source: 'you', art: null, seekTo: null, back: null, left: null, turns: 0, loading: false, want: false, turn: 0, turning: null};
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
const changed = () => { MP.rev++; onChange(); tell(); keepAhead(); prefetchNext(); joinNext(); friendSoon(); partySoon(); watchStream(); };

// ── How a streamed song does (5.3) ──
// Asked of this computer while the song loads or isn't all here: what it
// waits for, in words, and how far it is here for the seek bar.
const SS = {timer: null, busy: false, ref: null, was: null};
const streams = it => !!(it && it.stream && (it.from === 'phone' || it.from === 'computer'));
function watchStream() {
  const it = MP.q[MP.i];
  if (!streams(it)) { clearTimeout(SS.timer); SS.timer = SS.ref = SS.was = null; return; }
  if (SS.ref !== it.ref) { SS.ref = it.ref; SS.was = null; clearTimeout(SS.timer); SS.timer = null; }
  if (!SS.timer && !SS.busy) SS.timer = setTimeout(askStream, 150);
}
async function askStream() {
  const it = MP.q[MP.i];
  SS.timer = null;
  if (!streams(it) || SS.busy) return;
  SS.busy = true;
  const n = macNow();
  try {
    const s = await get('/api/play/status?' + new URLSearchParams({ref: it.ref, at: String(n.pos / 1000), waiting: n.loading || MP.turning ? '1' : ''}));
    if (MP.q[MP.i] === it) {
      const now = s && s.stage ? s : null;
      const said = (SS.was && SS.was.words) !== (now && now.words) || (SS.was && SS.was.easier) !== (now && now.easier);
      SS.was = now;
      onChange();
      if (said) tell();
    }
  } catch (_) {} finally { SS.busy = false; }
  const cur = MP.q[MP.i];
  if (!streams(cur)) return;
  // All of it here, or paused with nothing to wait for: the next change asks.
  const s = SS.ref === cur.ref ? SS.was : null;
  if (cur === it && !MP.loading && !MP.turning && (audio.paused || (s && s.until >= 0.999 && !s.words))) return;
  if (!SS.timer) SS.timer = setTimeout(askStream, MP.loading || MP.turning ? 400 : 1000);
}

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
    case 'seek': seekTo(pos / 1000); break;
    case 'play': seekTo(pos / 1000); playNow(true); break;
    case 'pause': playNow(false); break;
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
  post('/api/play/keep', {refs, can: canPlay()}).catch(() => {});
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
      const now = macNow(), q = now && tellQueue();
      // The queue goes along only when it isn't there yet, as after a
      // restart of the computer's app.
      return post('/api/play/now', {
        now: now && {...now, q: {rev: TQ.rev, key: TQ.key, edit: TQ.edit, did: TQ.did, at: q.at}},
        ...(q && TQ.there !== TQ.rev ? {queue: q} : {}), refused: TQ.refused,
      }).then(r => {
        if (!r._ok) return;
        TQ.there = r.queue ?? null;
        if (now && TQ.there !== TQ.rev && !tellTimer) tellTimer = setTimeout(reportNow, 300);
      });
    }).catch(() => {});
  }
  return reports;
}
function tell() {
  if (tellTimer || onServer()) return;
  tellTimer = setTimeout(reportNow, 300);
}
// Started by the first handover, not on load.
let telling = null, handover = null, selection = 0, edits = Promise.resolve();

// ── The queue, for the phone ──
// Whoever plays has the queue; the phone keeps its own the same as this one.
// Each change gives it a new [rev]. [key]: the phone's last handover, [edit]:
// its last change of what comes next, [did]: its last button carried out.
// [since]: from which number on only the phone changed it. [there]: the rev
// the computer's app has.
const TQ = {tab: Math.random().toString(36).slice(2, 8), n: 0, since: 0, rev: null, was: '', there: null, key: null, edit: 0, did: 0, refused: null};
const TELL_ROWS = 1000;

/// Numeric song ids are local to this computer: the phone gets the song's own.
const refOf = x => x.ref.startsWith('song:') && x.uid ? 'song:' + x.uid : x.ref;
/// The rows with those that can't play here, in their places.
const whole = rows => rows.flatMap(x => [...(x.pre || []), x, ...(x.post || [])]);

function tellQueue(byPhone = false) {
  const all = whole(MP.q), at = all.indexOf(MP.q[MP.i]);
  const from = at < TELL_ROWS / 2 ? 0 : Math.floor((at - 100) / 400) * 400;
  const row = x => ({path: refOf(x), uid: x.uid, title: x.title, artist: x.artist, album: x.album, dur: x.dur, route: !!x.route, own: x.source === 'you'});
  const fork = macFork(), b = MP.back;
  const q = {
    play: selection, handed: !!MP.handed, cleared: !!MP.cleared, from, rows: all.slice(from, from + TELL_ROWS).map(row),
    ...(b ? {on: b.label, home: whole(waiting()).slice(0, TELL_ROWS).map(row)} : {}),
    ...(fork.left ? {left: {label: MP.left.label, songs: whole(MP.left.songs).map(row), at: all.indexOf(MP.left.at)}} : {}),
  };
  const is = JSON.stringify(q);
  if (is !== TQ.was) {
    TQ.was = is;
    TQ.rev = TQ.tab + '.' + ++TQ.n;
    if (!byPhone) TQ.since = TQ.n;
  }
  return {...q, rev: TQ.rev, at};
}

/// What comes after the song playing, as the phone's queue has it now.
/// `cmd.paths` starts with the song at `cmd.at`. A change made here that the
/// phone hadn't seen yet stands: then the phone takes this queue instead.
async function phoneEdited(cmd) {
  const requested = selection, [tab, n] = String(cmd.rev || '').split('.');
  const seen = () => { tellQueue(); return requested === selection && tab === TQ.tab && Number(n) >= TQ.since; };
  if (seen() && MP.q[MP.i]) {
    // The songs to come first: one can be there twice, heard and to come.
    const was = whole(MP.q), f = cmd.fork || {};
    const pool = whole([...was.slice(cmd.at).filter(x => MP.q.includes(x)), ...was.slice(0, cmd.at).filter(x => MP.q.includes(x)), ...(MP.back ? MP.back.later : []), ...(MP.left ? MP.left.songs : [])]);
    const take = async refs => {
      const need = [...new Set(refs)].filter(r => !pool.some(x => refOf(x) === r || x.ref === r));
      const found = need.length ? shaped(await resolve(need), 'phone') : [];
      const have = new Map();
      for (const x of [...pool, ...found]) for (const r of new Set([x.ref, refOf(x)])) have.set(r, [...(have.get(r) || []), x]);
      const used = new Set();
      return refs.map(r => {
        const of = have.get(r) || [], x = of.find(y => !used.has(y)) || (of[0] && {...of[0]});
        if (x) used.add(x);
        return x;
      }).filter(Boolean);
    };
    const rows = await take(cmd.paths || []).catch(() => null);
    const home = rows && f.on != null ? await take(f.home || []).catch(() => []) : [];
    const left = rows && f.left ? await take(f.left.songs || []).catch(() => []) : [];
    if (rows && rows.length === (cmd.paths || []).length && seen() && rows[0] === whole(MP.q)[cmd.at]) {
      const it = MP.q[MP.i], all = whole(MP.q), at = all.indexOf(it), route = new Set(f.route || []);
      // It may play another song by now than the phone knew of.
      const heard = new Set(all.slice(cmd.at, at + 1));
      const later = at >= cmd.at ? rows.filter(x => !heard.has(x)) : [...all.slice(at + 1, cmd.at + 1), ...rows.slice(1)];
      const on = new Set(rows.filter((x, k) => route.has(k)));
      for (const x of rows.slice(1)) x.route = on.has(x);
      const next = seat(later.filter(x => x !== it));
      it.post = next.length ? [] : next.off;
      MP.q = [...MP.q.slice(0, MP.i + 1), ...next];
      MP.base = MP.q.slice();
      MP.back = f.on != null ? {label: f.on, later: seat(home), base: [...MP.q.filter(x => !x.route), ...home], shuffle: false, at: MP.i} : null;
      MP.left = left.length ? {label: f.left.label, songs: seat(left), at: it} : null;
      MP.turns++;
      TQ.edit = cmd.edit;
      // A new rev even with nothing new here: the phone may have dropped the
      // song that just started.
      TQ.was = '';
      tellQueue(true);
      changed();
      return;
    }
  }
  notTaken(cmd);
}

/// This queue stands. Told again, as another one: the phone's differs now.
function notTaken(cmd) {
  TQ.edit = cmd.edit;
  TQ.was = '';
}

/// A command from the phone, as the computer's event stream brings it.
export async function fromPhone(cmd) {
  if (onServer() || !cmd || !cmd.op) return;
  try { await carryOut(cmd); } finally {
    // Done, or not to be done any more: what is told from here on counts.
    if (cmd.nr > TQ.did) TQ.did = cmd.nr;
  }
  await reportNow();
}

async function carryOut(cmd) {
  if (cmd.op === 'play_paths') {
    setOutput('mac');
    telling ??= setInterval(() => { if (macActive()) tell(); }, 2000);
    TQ.refused = null;
    const pending = macPlay(cmd.paths || [], cmd.start || 0, null, {at: cmd.at ?? null, paused: cmd.paused === true, source: 'phone', quiet: true, fork: cmd.fork || null});
    handover = pending;
    try {
      const ok = await pending;
      if (handover !== pending) return;
      // Known by the phone from here on, whether it could play or not.
      TQ.key = cmd.key ?? null;
      if (!ok) { if (ok === false && !macActive()) TQ.refused = {key: TQ.key}; return; }
      // Also after a press of the phone's name while it was on its way.
      setOutput('mac');
      if (!cmd.replaceHandover) notify('Playing here from ' + (cmd.from || 'the phone') + '.');
    } finally {
      if (handover === pending) handover = null;
    }
  } else if (cmd.op === 'stop') {
    // One that names a handover ends only that.
    if (cmd.key) {
      if (handover) await handover;
      if (cmd.key !== TQ.key || !MP.handed) return;
    }
    handover = null;
    stopMac();
    // It plays there from now on: Play here is for the phone again, and
    // doesn't start a second player.
    setOutput('phone');
  } else if (cmd.op === 'requeue') {
    if (handover && !await handover) notTaken(cmd);
    else await (edits = edits.then(() => phoneEdited(cmd)).catch(() => notTaken(cmd)));
  } else if (MAC_OPS.has(cmd.op)) {
    const requested = selection;
    if (handover && (!await handover || selection !== requested)) return;
    await macCmd(cmd.op, cmd);
  } else if (cmd.op === 'quality' || cmd.op === 'copy') {
    // Picked on the phone (5.3); the pick itself is kept by the server.
    const requested = selection;
    if (handover && (!await handover || selection !== requested)) return;
    if (cmd.op === 'quality') await macReplan();
    else if (MP.q[MP.i]?.ref === cmd.ref) await macCopy(cmd.copy);
  }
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
  try { ctx = new (window.AudioContext || window.webkitAudioContext)(); } catch (_) { ctx = null; }
  audio = ctx && app.S && app.S.ffmpeg && needsPcm(navigator.userAgent) ? new PcmAudio(ctx) : new Audio();
  audio.preload = 'auto';
  audio.addEventListener('ended', () => { if (silent()) return; record(true); advance(1, true); });
  audio.addEventListener('error', () => {
    const it = MP.q[MP.i];
    if (!it || !audio.getAttribute('src') || silent()) return;
    // A streamed song over a slow link can stall past the player's patience
    // (a big index at the end of an M4A comes first): once, it picks up
    // where it was instead of skipping. The parts already here are kept.
    // The stream is opened again: this computer keeps only the last few.
    if (it.stream && it.url && !it.retried) {
      it.retried = true;
      const at = MP.seekTo ?? (audio.currentTime || null);
      if (!it.was) { const on = !audio.paused; it.url = null; load(MP.i, on, at, true); return; }
      audio.startAt = MP.seekTo = at;
      audio.src = it.url;
      audio.play().catch(() => changed());
      return;
    }
    MP.fails++;
    notify('“' + (it.title || 'This track') + '” couldn\'t play here' + (it.stream && it.from === 'phone' && app.S?.remote?.connected && app.S.remote.weak ? ': the connection to the phone is weak' : '') + (MP.fails >= 3 ? '; stopped' : ''), {kind: 'problem'});
    if (MP.fails < 3) advance(1, true); else { audio.pause(); changed(); }
  });
  audio.addEventListener('timeupdate', () => {
    const t = audio.currentTime;
    if (!audio.paused && t > MP.lastT && t - MP.lastT < 2) MP.heard += t - MP.lastT;
    MP.lastT = t;
  });
  audio.addEventListener('loadedmetadata', () => {
    if (silent()) return;
    if (MP.seekTo != null) { audio.currentTime = Math.min(MP.seekTo, audio.duration || MP.seekTo); MP.seekTo = null; }
    changed();
  });
  for (const e of ['play', 'pause', 'seeked', 'waiting', 'playing']) audio.addEventListener(e, changed);
  audio.addEventListener('seeking', flushPunch);
  try {
    const src = audio.output || ctx.createMediaElementSource(audio);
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

// The streams asked for and not let go of yet, by reference.
const opened = new Set();

// Counts the qualities picked: what was asked for before one isn't it.
let picked = 0;

/// Opens the stream of [it] here: `{}` once it can play, else what the
/// computer answered. The phone decides by its own Stream songs setting
/// (5.3 H0): it sends or says no, it never asks.
async function openStream(it) {
  if (it.stream) opened.add(it.ref);
  if (it.url) return {};
  if (!asking.has(it.ref)) {
    const ask = post('/api/play/prepare', {ref: it.ref, can: canPlay()});
    asking.set(it.ref, ask);
    const done = () => { if (asking.get(it.ref) === ask) asking.delete(it.ref); };
    ask.then(done, done);
  }
  const at = picked, r = await asking.get(it.ref);
  if (at !== picked) return {error: 'Another quality was picked'};
  if (r.url) { it.url = r.url; says(it, r); return {}; }
  return r;
}

/// What comes may be converted: the player names that, not the file.
function says(it, r) {
  for (const k of ['format', 'lossless', 'label']) if (r[k] != null) it[k] = r[k];
  it.optimised = !!r.optimised;
}

/// Calls off what still comes for songs skipped: on a slow link it holds
/// back the one wanted now.
function letGo() {
  const keep = MP.q.slice(Math.max(0, MP.i), MP.i + 2).map(x => x.ref);
  const refs = [...opened].filter(r => !keep.includes(r));
  if (!refs.length) return;
  for (const r of refs) { opened.delete(r); asking.delete(r); }
  post('/api/play/drop', {refs}).catch(() => {});
}

/// The next song, once this one plays: again when the queue changed, or a
/// while after it couldn't. Not while the one playing changes quality: that
/// comes first.
function prefetchNext() {
  if (!audio || audio.paused || MP.loading || MP.turning || silent() || audio.readyState < 3) return;
  letGo();
  const nx = MP.q[MP.i + 1];
  if (!nx || nx.url || !nx.stream || asking.has(nx.ref) || Date.now() - (nx.asked || 0) < 30000) return;
  nx.asked = Date.now();
  openStream(nx).then(joinNext).catch(() => {});
}

/// The song that follows by itself starts on the last one's heels, where the
/// player can join them (`PcmAudio`).
function joinNext() {
  if (!audio || !audio.join || silent()) return;
  const it = MP.q[MP.i];
  const nx = !it || MP.loading || MP.turning ? null : MP.repeat === 'one' ? it : MP.q[MP.i + 1] || (MP.repeat === 'all' ? MP.q[0] : null);
  audio.join(nx && nx.url || null);
}

/// Plays or pauses. While the song is still fetched, that is how it starts.
function playNow(on) {
  const it = MP.q[MP.i];
  if (!it) return;
  MP.want = on;
  if (MP.loading) { changed(); return; }
  if (!on) { audio.pause(); return; }
  if (!it.url) { load(MP.i, true, MP.seekTo); return; }
  if (ctx && ctx.state === 'suspended') ctx.resume();
  audio.play().catch(() => {});
}

function seekTo(s) {
  const it = MP.q[MP.i];
  if (!it) return;
  s = Math.max(0, s);
  // Nothing of it here yet: it starts there.
  if (MP.loading || !it.url || audio.readyState < 1) MP.seekTo = s;
  if (!MP.loading && it.url) audio.currentTime = s;
  changed();
}

/// Plays song [i] of the queue. [again]: the one playing, opened anew.
async function load(i, play = true, at = null, again = false) {
  graph();
  if (!again) record(false);
  const turn = ++MP.turn;
  MP.i = i;
  const it = MP.q[i];
  // A copy chosen on the quality button held for that play only.
  if (it && it.was) { Object.assign(it, it.was); delete it.was; }
  if (it && !again) delete it.retried; // Each play may pick up once after a stall.
  MP.lastT = 0;
  MP.seekTo = at;
  if (!again) MP.art = null;
  MP.loading = false;
  MP.want = play;
  MP.turning = null;
  letGo();
  if (!it) { audio.pause(); audio.removeAttribute('src'); audio.load(); changed(); return; }
  coverKey(it.ref).then(k => { if (MP.q[MP.i] === it) { MP.art = k; changed(); } });
  if (!it.url) {
    // The song before goes: its time showed under this one's name, and
    // Play started it again.
    audio.pause();
    audio.src = SILENT;
    MP.loading = true;
    changed();
    const r = await openStream(it).catch(e => ({_ok: true, error: String(e.message || e)}));
    if (turn !== MP.turn) return; // Moved on meanwhile.
    MP.loading = false;
    if (!it.url) return cantStream(it, r);
  } else if (it.stream) opened.add(it.ref);
  audio.startAt = MP.seekTo;
  audio.src = it.url;
  if (!audio.joined) flushPunch();
  refreshSound();
  if (MP.want) {
    if (ctx && ctx.state === 'suspended') ctx.resume();
    audio.play().then(() => { MP.fails = 0; prefetchNext(); }).catch(() => changed());
  }
  changed();
}

/// The queue goes on after a song that can't come, but not through all of
/// it, and not when the phone's own setting says no.
function cantStream(it, r) {
  MP.fails++;
  const stop = r.refused || MP.fails >= 3;
  const why = r.error ? ': ' + r.error.charAt(0).toLowerCase() + r.error.slice(1) : '';
  // A refused request was said by post() already.
  if (r._ok || !r.error) notify('“' + (it.title || 'This track') + '” couldn\'t be streamed' + why, {kind: 'problem'});
  if (MP.want && !stop) advance(1, true);
  else { MP.want = false; changed(); }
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

const shaped = (items, what) => items.map(x => ({...x, dur: x.dur ? x.dur * 1000 : 0, source: what}));

/// The [items] this computer can play. Of the phone's, the others are kept
/// beside them ([seat]).
function playable(items, what) {
  return what === 'phone' ? seat(shaped(items, what)) : shaped(items.filter(x => x.url || x.stream), what);
}

/// The [rows] that can play here. One that can't waits at the next that can
/// (`pre`; the last ones at the end, `post`), so the phone gets it back in
/// its place. With none that can, they are the `off` of the answer.
function seat(rows) {
  const out = [];
  let off = [];
  for (const x of rows) {
    if (!x.url && !x.stream) { off.push(x); continue; }
    x.pre = off;
    x.post = [];
    off = [];
    out.push(x);
  }
  if (out.length) out[out.length - 1].post = off; else out.off = off;
  return out;
}

/// Why some of [items] can't play here, said once: '' when all can.
function skipped(items) {
  const bad = items.filter(x => !x.url && !x.stream);
  if (!bad.length) return '';
  const why = bad[0].why || 'Not on this computer';
  return bad.length === items.length ? why : nTracks(bad.length) + ' skipped: ' + why.charAt(0).toLowerCase() + why.slice(1);
}

/// Plays [refs] from [start] on this Mac, in place of its queue. [at]:
/// seconds into the first one (a handover). [fork]: where the listener has
/// been on the phone, to go on from here.
export async function macPlay(refs, start = 0, what = null, opts = {}) {
  if (onServer()) { notify(SERVER_NO_PLAY, {kind: 'problem'}); return false; }
  const requested = ++selection;
  unlock();
  let items, fork;
  try { [items, fork] = await Promise.all([resolve(refs), forkRows(opts.fork)]); } catch (e) {
    if (requested !== selection) return null;
    notify(e.message, {kind: 'problem'});
    return false;
  }
  if (requested !== selection) return null; // Something else was put on.
  // Each keeps its place in [refs], so the phone can follow (D2.9).
  items.forEach((x, k) => { x.n = k; });
  const all = playable(items, opts.source), at = all.findIndex(x => x.n >= start);
  const skip = skipped(items);
  if (at < 0) { notify(skip || 'Nothing to play', {kind: 'problem'}); return false; }
  MP.handed = opts.source === 'phone';
  MP.cleared = false;
  MP.q = all;
  MP.base = MP.q.slice();
  MP.shuffle = false;
  MP.back = MP.left = null;
  if (fork) comeFrom(fork, at);
  load(at, opts.paused !== true, opts.at ?? null);
  if (!opts.quiet || skip) notify((opts.quiet ? '' : 'Playing ' + (what || (all.length - at === 1 ? '“' + (all[at].title || 'it') + '”' : nTracks(all.length - at))) + ' on this computer. ') + (skip ? skip + '.' : ''));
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
  switch (op) {
    case 'toggle': playNow(MP.loading ? !MP.want : audio.paused || silent()); break;
    case 'play': playNow(true); break;
    case 'pause': playNow(false); break;
    case 'next': advance(1, false); break;
    case 'previous': if (audio.currentTime > 3 || MP.i === 0) seekTo(0); else advance(-1, false); break;
    case 'seek': seekTo((x.ms || 0) / 1000); break;
    case 'repeat': MP.repeat = x.mode || 'none'; changed(); break;
    case 'shuffle': shuffle(!!x.on); break;
    case 'play_at': if (x.index >= 0 && x.index < MP.q.length) load(x.index); break;
    case 'remove': if (x.index > MP.i && x.index < MP.q.length) {
      const [gone] = MP.q.splice(x.index, 1), off = [...(gone.pre || []), ...(gone.post || [])];
      const by = MP.q[x.index - 1];
      if (off.length) by.post = [...(by.post || []), ...off];
      changed();
    } break;
    case 'move': {
      const {from, to} = x;
      if (from > MP.i && to > MP.i && from < MP.q.length && to < MP.q.length) { const [m] = MP.q.splice(from, 1); MP.q.splice(to, 0, m); changed(); }
      break;
    }
    case 'clear_upcoming': MP.q.length = MP.i + 1; MP.q[MP.i].post = []; MP.cleared = true; changed(); break;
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
/// [label]: the route in a word or two. The phone's rules (`AutoPlay`).
export async function macRoute(refs, from, label = '') {
  const it = MP.q[MP.i], requested = selection;
  if (!it || it.ref !== from) return false;
  const all = await resolve(refs), items = playable(all, 'you');
  if (requested !== selection || MP.q[MP.i] !== it) return false;
  if (!items.length) { notify(skipped(all) || 'Nothing to play', {kind: 'problem'}); return false; }
  for (const x of items) x.route = true;
  const later = MP.q.slice(MP.i + 1);
  // Turning again keeps the first queue, and songs added since.
  if (MP.back) {
    leaveRoute();
    MP.back.label = label;
    MP.back.later.unshift(...later.filter(x => !x.route));
  } else {
    MP.left = null;
    MP.back = {label, later, base: MP.base.slice(), shuffle: MP.shuffle, at: MP.i};
  }
  MP.turns++;
  MP.q = [...MP.q.slice(0, MP.i + 1), ...items];
  MP.base = MP.q.slice();
  MP.shuffle = false;
  changed();
  if (audio && !audio.paused) prefetchNext();
  return true;
}

/// The songs of a handed over record [f]. The queue plays without them too.
async function forkRows(f) {
  if (!f) return null;
  const home = f.home || [], left = (f.left && f.left.songs) || [];
  const all = home.length + left.length ? await resolve([...home, ...left]).catch(() => null) : [];
  return all && {...f, home: playable(all.slice(0, home.length), 'phone'), songs: playable(all.slice(home.length), 'phone')};
}

/// Goes on from the phone's record: the way back it had, and the route left.
function comeFrom(f, at) {
  if (f.on != null) {
    const route = new Set(f.route || []);
    for (const x of MP.q) if (route.has(x.n)) x.route = true;
    MP.back = {label: f.on, later: f.home, base: [...MP.q.filter(x => !x.route), ...f.home], shuffle: false, at};
  }
  if (f.songs.length) MP.left = {label: f.left.label, songs: f.songs, at: MP.q[at]};
  MP.turns++;
}

/// The rest of the route being followed, kept as it is left.
function leaveRoute() {
  const songs = MP.q.slice(MP.i + 1).filter(x => x.route);
  MP.left = songs.length ? {label: MP.back.label, songs, at: MP.q[MP.i]} : null;
}

/// What [macRouteBack] goes on with: songs added meanwhile, then the queue
/// from before without what was heard since.
function homeRows() {
  return [...MP.q.slice(MP.i + 1).filter(x => !x.route), ...waiting()];
}

/// The queue from before, without what was heard since.
function waiting() {
  const heard = new Set(MP.q.slice(MP.back.at + 1, MP.i + 1).map(x => x.ref));
  return MP.back.later.filter(x => !heard.has(x.ref));
}

/// Where the listener has been, as the phone's `player.fork` says it. The
/// route left last is forgotten once something else is played.
export function macFork() {
  if (MP.left && !MP.q.includes(MP.left.at)) MP.left = null;
  const song = x => ({path: x.ref, title: x.title, artist: x.artist, dur: x.dur});
  return {
    turns: MP.turns,
    ...(MP.back ? {on: MP.back.label, home: homeRows().slice(0, 3).map(song)} : {}),
    ...(MP.left ? {left: {label: MP.left.label, songs: MP.left.songs.map(song)}} : {}),
  };
}

/// Back to the queue from before [macRoute].
export function macRouteBack() {
  const b = MP.back;
  if (!b || !MP.q[MP.i]) return false;
  const later = homeRows();
  leaveRoute();
  MP.back = null;
  MP.turns++;
  MP.q = [...MP.q.slice(0, MP.i + 1), ...later];
  const known = new Set(b.base);
  MP.base = [...b.base, ...MP.q.filter(x => !known.has(x))];
  MP.shuffle = b.shuffle;
  changed();
  if (audio && !audio.paused) prefetchNext();
  return true;
}

/// Snapshot only. The phone must accept the current row before we stop. It
/// is told of the queue first, so that it goes on with all of it.
export async function macTakeOver() {
  if (!MP.q.length || MP.i < 0) return null;
  await reportNow();
  if (!macActive()) return null;
  const requested = selection;
  const refs = whole(MP.q.slice(MP.i)).slice(MP.q[MP.i].pre?.length || 0).slice(0, 500).map(refOf);
  const n = macNow();
  return {refs, at: n.pos / 1000, playing: n.playing,
    // Next, meanwhile, doesn't keep it here: the phone has it by then.
    current: () => requested === selection && MP.i >= 0};
}

export function stopMac() {
  selection++;
  if (!audio) return;
  record(false);
  audio.pause();
  audio.removeAttribute('src');
  audio.load();
  MP.q = []; MP.base = []; MP.i = -1; MP.handed = false; MP.back = MP.left = null;
  MP.turn++; MP.loading = false; MP.want = false; MP.seekTo = null; MP.turning = null;
  letGo();
  changed();
}

/// Plays the song playing here from another of its copies [c] (5.0 D2.7),
/// at the same second; for this play only. True once it plays from it.
export async function macCopy(c) {
  const it = MP.q[MP.i];
  if (!it) return false;
  const keys = ['url', 'from', 'device', 'location', 'loc', 'path', 'format', 'lossless', 'label', 'stream', 'optimised'];
  const remote = c.here !== true;
  return turnTo(it, {loc: c.loc, path: c.path}, 'That copy can\'t play now', r => {
    if (!it.was) it.was = Object.fromEntries(keys.map(k => [k, it[k]]));
    Object.assign(it, {
      from: remote ? (c.kind === 'phone' ? 'phone' : 'computer') : 'mac',
      device: remote ? c.device_name : undefined, location: remote ? undefined : c.location,
      loc: c.loc, path: c.path, format: r.format || c.format, lossless: r.lossless, label: r.label || c.title, optimised: false, stream: remote,
    });
  });
}

/// The song [it] goes over to another stream of it, asked for with [body].
/// What plays goes on until the new one has this second: no silence. [take]
/// notes what it is. False when it didn't come ([wrong] is said) or the
/// listener moved on.
async function turnTo(it, body, wrong, take) {
  const mine = MP.turning = {}, on = () => MP.turning === mine && MP.q[MP.i] === it;
  changed();
  try {
    const r = await post('/api/play/prepare', {ref: it.ref, can: canPlay(), ...body});
    if (!on()) return false;
    if (!r.url) { if (r._ok || !r.error) notify(wrong, {kind: 'problem'}); return false; }
    await ready(r.url, on);
    if (!on()) return false;
    take(r);
    it.url = r.url;
    MP.turning = null;
    playFrom(r.url);
    return true;
  } finally {
    if (MP.turning === mine) { MP.turning = null; changed(); }
  }
}

/// Waits until [url] has the seconds that play next, in an element that is
/// never heard. Not longer than [READY_MS], nor when nothing plays that a
/// wait would keep going.
const READY_MS = 20000, READY_AHEAD = 2;
async function ready(url, on) {
  const sounds = () => on() && !silent() && !audio.paused && audio.readyState >= 3;
  if (!sounds()) return;
  const a = new Audio(), until = Date.now() + READY_MS;
  a.muted = true;
  a.preload = 'auto';
  a.src = url;
  let at = null;
  while (sounds() && !a.error && Date.now() < until) {
    if (a.readyState >= 1) {
      const now = audio.currentTime;
      // From here on; again when the listener moved along the song.
      if (at == null || Math.abs(now - at) > 1.5) a.currentTime = now;
      else if (!a.seeking && a.readyState >= 3 && has(a, now)) break;
      at = now;
    }
    await new Promise(done => setTimeout(done, 100));
  }
  a.removeAttribute('src');
  a.load();
}

/// Whether [a] holds second [s] and the next few.
function has(a, s) {
  const end = Math.min(s + READY_AHEAD, (a.duration || Infinity) - 0.1);
  for (let k = 0; k < a.buffered.length; k++) if (a.buffered.start(k) <= s && a.buffered.end(k) >= end) return true;
  return false;
}

/// The song playing goes on from [url], at the same second.
function playFrom(url) {
  const n = macNow();
  MP.turn++; // One still being fetched isn't waited for.
  MP.loading = false;
  MP.seekTo = n.pos / 1000;
  audio.startAt = MP.seekTo;
  audio.src = url;
  flushPunch();
  refreshSound();
  if (n.playing) audio.play().catch(() => changed());
  changed();
}

/// Plays the song playing again as streaming now plans it, from the same
/// second (5.3: a streaming quality picked), and so the songs after it. A
/// copy chosen for this play is let go.
export async function macReplan() {
  const it = MP.q[MP.i];
  if (!it) return false;
  // What is already open of the songs to come is in the quality before.
  picked++;
  const old = MP.q.filter(x => x !== it && x.stream && (x.url || x.asked) && x.ref !== it.ref);
  for (const x of old) { x.url = null; x.asked = 0; asking.delete(x.ref); opened.delete(x.ref); }
  if (old.length) post('/api/play/drop', {refs: old.map(x => x.ref)}).catch(() => {});
  if (!it.stream) return false;
  const stuck = it.url && !silent() && !audio.paused && audio.readyState < 3;
  if (!it.url || stuck) {
    // Nothing plays: what was asked for goes, so it doesn't hold this back.
    const on = MP.loading ? MP.want : true, at = MP.seekTo ?? (stuck ? audio.currentTime : null);
    if (it.was) { Object.assign(it, it.was); delete it.was; }
    it.url = null;
    MP.turning = null;
    asking.delete(it.ref);
    await post('/api/play/drop', {refs: [it.ref]}).catch(() => {});
    if (MP.q[MP.i] === it && !it.url) load(MP.i, on, at, true);
    return true;
  }
  return turnTo(it, {}, 'It couldn\'t be streamed', r => {
    if (it.was) { Object.assign(it, it.was); delete it.was; }
    says(it, r);
  });
}

export const macActive = () => MP.i >= 0 && !!MP.q[MP.i];

/// The song playing here, as the phone's `now` frame says it.
export function macNow() {
  const it = MP.q[MP.i];
  if (!it) return null;
  const d = audio && !silent() && isFinite(audio.duration) && audio.duration > 0 ? audio.duration * 1000 : it.dur || 0;
  const on = MP.loading ? MP.want : !!(audio && !audio.paused && !silent());
  return {
    // [uid]: the song's own, for the phone; a reference may be this
    // computer's alone.
    path: it.ref, row: it.row, uid: it.uid, title: it.title, artist: it.artist, album: it.album, art: MP.art,
    pos: MP.seekTo != null ? MP.seekTo * 1000 : audio && !silent() ? audio.currentTime * 1000 : 0, age: 0, dur: d,
    // Loading too while it waits for more: its time stands still.
    playing: on, loading: MP.loading || (on && audio.readyState < 3), device: 'This computer',
    shuffle: MP.shuffle, repeat: MP.repeat, autoplay: false, mac: true,
    from: it.from, holder: it.device, format: it.format, location: it.location, lossless: it.lossless,
    copy: it.loc != null ? {loc: it.loc, path: it.path} : null, label: it.label, chosen: !!it.was, can: canPlay(),
    optimised: !!it.optimised, turning: !!MP.turning, stream: SS.ref === it.ref && SS.was ? SS.was : null,
    i: MP.handed ? it.n ?? null : null, onRoute: !!MP.back,
  };
}

/// The queue, as `/api/now/queue` answers.
export function macQueue() {
  return {
    rev: 'mac' + MP.rev, turns: MP.turns, device: 'This computer', shuffle: MP.shuffle, total: Math.max(0, MP.q.length - MP.i),
    rows: MP.q.slice(MP.i).map((x, k) => ({i: MP.i + k, path: x.ref, title: x.title, artist: x.artist, dur: x.dur, q: x.source === 'you'})),
  };
}
''';
