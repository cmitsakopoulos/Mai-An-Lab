/// The Sound page (`/js/pages/audio.js`): the phone's equalizer and Punch on
/// one graph (`/js/sound.js`), their presets, Compare, and Punch's fine
/// tuning, as its own Settings → Audio & DSP has them.
///
/// Moves are heard as they happen (`dsp.set` with `persist: false`, and at
/// once in this computer's player) and saved when the handle is let go. The
/// meter is this computer's Punch while songs play here, else the phone's.
const uiPageAudioJs = r'''
import {app} from '/js/state.js';
import {$, el, fill, badge, btn, empty, notify} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {confirmAction, askText} from '/js/components.js';
import {soundFromPhone, onMacMeter, macPlain, macActive} from '/js/macplayer.js';
import {isMac} from '/js/player.js';
import {soundGraph, fmtDb, eqLoudnessDb, punchLoudness} from '/js/sound.js';

let dsp = null, loading = false, loadError = null, whose = null, shown = false;
let tool = 'eq';   // What the pointer moves: 'eq' | 'punch'.
let ui = null;     // The page's parts, built once per phone and kept.
let tuning = false; // A fine-tuning slider is held.

export function renderAudio(s) {
  const can = rpcCan(s, 'dsp.state');
  // Read again when the phone comes back and when the page is opened: it
  // may have been changed on the phone meanwhile.
  const who = can ? (app.live && (app.live.uid || app.live.name)) || 'phone' : null;
  if (who && who !== whose) { dsp = null; loadError = null; shown = false; }
  whose = who;
  if (!can) {
    stopMeter();
    release();
    ui = null;
    shown = false;
    $('audioHeadRight').replaceChildren();
    fill('audioBody', el('div', {class: 'card'}, empty('sliders', 'Sound is offline', app.live
      ? app.live.name + ' needs an update before its equalizer and Punch can be changed from here.'
      : 'Connect the phone (or turn on Stay reachable) to change its equalizer and Punch.')));
    return;
  }
  if (!shown) { shown = true; if (!loading) load(); return; }
  syncMeter();
}

export function leaveAudio() {
  shown = false;
  stopMeter();
  release();
}

async function load() {
  loading = true;
  loadError = null;
  if (!dsp) { ui = null; fill('audioBody', el('div', {class: 'card'}, empty('sliders', 'Loading…', 'Reading the phone’s equalizer and Punch.'))); }
  const first = !dsp;
  try {
    const next = await rpcCall('dsp.state', {}, {timeoutMs: 8000});
    if (!busy()) take(next);
    if (first) tool = !dsp.eq.enabled && dsp.punch.enabled ? 'punch' : 'eq';
  } catch (e) {
    // The phone left or changed how it connects mid-read: no error, it's
    // read again once it's back.
    if (e.code !== 'offline') loadError = e.message || 'The phone did not answer';
  } finally {
    loading = false;
    if (shown) paint();
  }
}

// ── Changes, on their way to the phone ──
const busy = () => tuning || !!(ui && ui.graph.dragging());
let asked = 0;
function take(next) { dsp = next; soundFromPhone(dsp); }

/// Saves a change. What is on screen is already as asked; the answer is
/// what the phone made of it, unless something newer is on its way.
async function send(method, params, says = '') {
  dropLive();
  const mine = ++asked;
  try {
    const next = await rpcCall(method, params, {timeoutMs: 8000});
    if (mine === asked && !busy()) take(next);
    if (says) notify(says);
    return true;
  } catch (e) {
    notify(e.message || 'The phone did not take that change', {kind: 'problem'});
    // Back to what the phone has.
    if (mine === asked) load();
    return false;
  } finally { if (shown) paint(); }
}
const save = patch => send('dsp.set', {...patch, persist: true});
const preset = (target, action, name, extra = {}, says = '') => send('dsp.preset', {target, action, name, ...extra}, says);

/// A drag, heard as it goes: the newest values every 60 ms, one request at a
/// time, so a slow link never falls behind.
const live = {timer: null, patch: null, out: false};
function hear(patch) {
  live.patch = {...live.patch, ...patch};
  if (!live.timer && !live.out) live.timer = setTimeout(sendLive, 60);
}
async function sendLive() {
  live.timer = null;
  const patch = live.patch;
  if (!patch) return;
  live.patch = null;
  live.out = true;
  soundFromPhone(dsp);
  try { await rpcCall('dsp.set', {...patch, persist: false}, {timeoutMs: 8000}); } catch (_) {}
  live.out = false;
  if (live.patch) hear({});
}
function dropLive() { clearTimeout(live.timer); live.timer = null; live.patch = null; }

// ── The graph's handles ──
function move(h, v) {
  if (h.part === 'gain') {
    dsp.eq.gains[h.i] = v;
    dsp.eq.activePreset = 'Custom';
    hear({eq: {gains: [...dsp.eq.gains]}});
  } else {
    const key = h.part === 'amount' ? 'amounts' : 'crossovers_hz';
    dsp.punch[key][h.i] = v;
    dsp.punch.preset = 'Custom';
    hear({punch: {[key]: [...dsp.punch[key]]}});
  }
  loudness.clear();
  paint();
}
function dropped() {
  soundFromPhone(dsp);
  save(tool === 'eq' ? {eq: {gains: [...dsp.eq.gains]}} : {punch: {amounts: [...dsp.punch.amounts], crossovers_hz: [...dsp.punch.crossovers_hz]}});
}
async function typeValue(h) {
  const v = h.part === 'gain' ? dsp.eq.gains[h.i] : dsp.punch[h.part === 'amount' ? 'amounts' : 'crossovers_hz'][h.i];
  const unit = {gain: 'dB', amount: 'dB added for each dB the band rises', split: 'Hz'}[h.part];
  const range = [ui.graph.fit(h, -1e9), ui.graph.fit(h, 1e9)];
  const typed = await askText({title: ui.graph.names(h), value: String(v), number: true, ok: 'Set', note: unit + ', from ' + range[0] + ' to ' + range[1]});
  if (typed == null || !dsp || !shown) return;
  // "2.3 dB" and "2,3" are numbers too.
  const n = Number(typed.replace(/\s*(db|hz|×|x)\s*$/i, '').replace(',', '.').trim() || NaN);
  if (!isFinite(n)) return notify('That isn’t a number.', {kind: 'problem'});
  move(h, ui.graph.fit(h, n));
  dropped();
}

// ── The meter ──
let sub = null, unsub = null, asking = false, source = null, said = '', saidAt = 0;
const loudness = punchLoudness();
const here = () => isMac() && macActive();

function syncMeter() {
  const want = !shown || !dsp || !dsp.punch.enabled || document.hidden ? null
    : here() ? 'here' : rpcCan(app.S, 'dsp.meter_sub') ? 'phone' : null;
  if (want === source) return;
  stopMeter();
  source = want;
  if (want === 'here') onMacMeter(heard);
  else if (want === 'phone') askMeter();
  if (want !== 'here') release();
  if (ui) paintFoot();
}
async function askMeter() {
  if (asking || !app.events) { source = null; return; }
  asking = true;
  try {
    const r = await rpcCall('dsp.meter_sub', {}, {timeoutMs: 6000});
    if (!r || !r.sub) return;
    if (source !== 'phone') { rpcCancel(r.sub).catch(() => {}); return; }
    sub = r.sub;
    unsub = app.events.onRpcEvent(sub, heard);
  } catch (_) { source = null; } finally { asking = false; }
}
function stopMeter() {
  source = null;
  said = '';
  onMacMeter(null);
  if (unsub) { unsub(); unsub = null; }
  if (sub) { rpcCancel(sub).catch(() => {}); sub = null; }
  if (ui) ui.graph.meter(null);
}
function heard(m) {
  if (!ui || !dsp) return;
  ui.graph.meter(m);
  if (source === 'here' && !comparing) loudness.add(m, dsp.punch);
  // Words a few times a second, or they can't be read.
  if (performance.now() - saidAt < 300) return;
  saidAt = performance.now();
  const head = Number(m.headroomDb) || 0, lim = Number(m.limiterDb) || 0;
  said = !m.active ? 'Play something to see it work.'
    : [source === 'here' ? 'Playing on this computer' : 'Playing on the phone', head < -.05 ? 'turned down ' + (-head).toFixed(1) + ' dB for headroom' : '',
      lim < -.05 ? 'limiter ' + lim.toFixed(1) + ' dB' : 'limiter idle'].filter(Boolean).join(' · ');
  paintFoot();
}

// ── Compare: the plain song while the button is held, as loud as it is
// with its effects, or the louder one would always seem the better one ──
let comparing = false;
function compare(on) {
  if (on === comparing) return;
  comparing = on;
  macPlain(on ? (dsp.eq.enabled ? eqLoudnessDb(dsp.eq.gains) : 0) + (dsp.punch.enabled ? loudness.db() : 0) : null);
  if (ui) paintFoot();
}
function release() { if (comparing) compare(false); }

// ── The page ──
const toggle = (label, onchange) => {
  const box = el('input', {type: 'checkbox', onchange: e => onchange(e.target.checked)});
  return {box, node: el('label', {class: 'snd-sw'}, el('span', {class: 'switch'}, box, el('span', {})), label)};
};

function build() {
  const graph = soundGraph({onMove: move, onEnd: dropped, onTap: typeValue});
  const eqOn = toggle('10-band equalizer', v => { dsp.eq.enabled = v; if (v) tool = 'eq'; soundFromPhone(dsp); paint(); save({eq: {enabled: v}}); });
  const punchOn = toggle('Punch', v => { dsp.punch.enabled = v; if (v) tool = 'punch'; loudness.clear(); soundFromPhone(dsp); paint(); save({punch: {enabled: v}}); });
  const tools = {eq: 'Move the EQ', punch: 'Move Punch'};
  const seg = el('div', {class: 'seg', role: 'group', 'aria-label': 'What the graph’s handles are'},
    Object.entries(tools).map(([k, l]) => el('button', {'data-tool': k, onclick: () => { if (busy()) return; tool = k; paint(); }}, l)));
  const foot = el('span', {class: 'small mute'});
  const cmp = el('button', {class: 'ghost', title: 'Hear the song without them, just as loud',
    onpointerdown: e => { if (!e.button) { e.currentTarget.setPointerCapture(e.pointerId); compare(true); } },
    onpointerup: () => compare(false), onpointercancel: () => compare(false), onblur: () => compare(false),
    onkeydown: e => { if (e.key === ' ' || e.key === 'Enter') { e.preventDefault(); compare(true); } }, onkeyup: () => compare(false)}, 'Hold to compare');
  const presets = {eq: presetRow('eq', 'EQ'), punch: presetRow('punch', 'Punch')};
  const auto = el('input', {type: 'checkbox', onchange: e => save({dynamism: {auto_analyse: e.target.checked}})});
  const tune = tuneRows();
  fill('audioBody',
    el('div', {class: 'card'},
      el('div', {class: 'snd-top'}, eqOn.node, punchOn.node, seg),
      graph.node,
      el('div', {class: 'snd-foot'}, foot, cmp),
      el('div', {class: 'snd-presets'}, presets.eq.node, presets.punch.node)),
    el('details', {class: 'adv'},
      el('summary', {}, el('span', {class: 'chev'}), 'Punch fine tuning', el('span', {class: 'mute'}, 'Timing, headroom and the limiter')),
      el('div', {class: 'card'}, el('div', {class: 'snd-tune'}, tune.map(t => t.node)))),
    el('div', {class: 'card', style: 'margin-top:16px'},
      el('label', {class: 'opt', style: 'cursor:pointer;border-top:0;padding:0'},
        el('div', {}, el('div', {class: 't'}, 'Auto-analyse new tracks'),
          el('div', {class: 'x'}, 'The phone works out what new songs sound like after scans and downloads, for Auto-Play and the Acoustic Network.')),
        el('span', {class: 'switch'}, auto, el('span', {})))));
  return {graph, eqOn, punchOn, seg, foot, cmp, presets, auto, tune, for: shape()};
}
/// What the parts were built for: another phone or version may have other
/// bands and settings.
const shape = () => [dsp.eq.gains.length, dsp.punch.amounts.length, TUNE.filter(t => t[0] in dsp.punch).length].join();

function paint() {
  if (loadError && !dsp) {
    ui = null;
    fill('audioHeadRight');
    fill('audioBody', el('div', {class: 'card'}, empty('alert', 'Could not read the phone’s sound settings', loadError),
      el('div', {class: 'btns', style: 'justify-content:center;margin-top:10px'}, btn('Try again', () => load(), 'primary', 'refresh'))));
    return;
  }
  if (!dsp) { shown = false; return; }
  if (!ui || ui.for !== shape() || !ui.graph.node.isConnected) { ui = build(); source = null; }
  const {eq, punch} = dsp;
  ui.eqOn.box.checked = !!eq.enabled;
  ui.punchOn.box.checked = !!punch.enabled;
  for (const b of ui.seg.children) { b.className = b.dataset.tool === tool ? 'on' : ''; b.setAttribute('aria-pressed', b.dataset.tool === tool); }
  ui.graph.set({eq, punch, tool});
  ui.presets.eq.paint();
  ui.presets.punch.paint();
  ui.auto.checked = !!(dsp.dynamism && dsp.dynamism.autoAnalyse);
  for (const t of ui.tune) t.paint();
  paintFoot();
  fill('audioHeadRight', eq.enabled ? badge('EQ: ' + eq.activePreset, 'acc') : null, punch.enabled ? badge('Punch: ' + punch.preset, 'blue') : null);
  syncMeter();
}

function paintFoot() {
  if (!ui || !dsp) return;
  const on = tool === 'eq' ? dsp.eq.enabled : dsp.punch.enabled;
  const words = comparing ? 'Without effects' : !on ? 'Turn on ' + (tool === 'eq' ? 'the equalizer' : 'Punch') + ' to change it here.'
    : dsp.punch.enabled && said ? said : 'Drag a point, or click it to type a value.';
  if (ui.foot.textContent !== words) ui.foot.textContent = words;
  ui.cmp.hidden = !comparing && !(here() && (dsp.punch.enabled || dsp.eq.enabled && dsp.eq.gains.some(g => Math.abs(g) >= .05)));
  ui.cmp.classList.toggle('held', comparing);
}

// ── Presets ──
/// One list, the app's own first and yours below, with Save and Delete.
function presetRow(target, label) {
  const eq = target === 'eq', part = () => dsp[target];
  const own = () => Object.keys(part().customPresets || {}).filter(n => n !== 'Custom').sort();
  const stock = () => eq ? part().systemPresetOrder || ['Flat'] : part().presets || [];
  const current = () => { const n = eq ? part().activePreset : part().preset; return stock().includes(n) || own().includes(n) ? n : 'Custom'; };
  const id = 'snd-preset-' + target;
  const pick = el('select', {class: 'dsp-select', id, onchange: e => {
    if (e.target.value === current()) return;
    loudness.clear();
    preset(target, 'apply', e.target.value);
  }});
  const keep = btn('Save…', async () => {
    const name = ((await askText({title: eq ? 'Save EQ preset' : 'Save Punch preset', hint: 'Name'})) ?? '').trim();
    if (name) preset(target, 'save', name, eq ? {gains: [...part().gains]} : {}, 'Preset “' + name + '” saved.');
  }, 'ghost');
  const drop = btn('Delete', async () => {
    const name = current();
    const ok = await confirmAction('dsp.delete_preset', {vars: {name}, fallback: {title: 'Delete “' + name + '”?', message: 'This preset will be removed.', confirm: 'Delete', cancel: 'Cancel', danger: true}});
    if (ok) preset(target, 'delete', name, {}, 'Preset “' + name + '” deleted.');
  }, 'ghost danger');
  let sig = '';
  return {
    node: el('div', {class: 'snd-preset'}, el('label', {for: id}, label), pick, drop, keep),
    paint() {
      const mine = own(), now = current();
      // The last curve made by hand can be gone back to; Punch keeps none.
      const custom = now === 'Custom' || eq && 'Custom' in (part().customPresets || {});
      const s = JSON.stringify([stock(), mine, custom]);
      if (s !== sig) {
        sig = s;
        const opts = list => list.map(n => el('option', {value: n}, n));
        fill(pick, opts(stock()), mine.length ? el('optgroup', {label: 'Yours'}, opts(mine)) : null, custom ? el('option', {value: 'Custom'}, 'Custom') : null);
      }
      pick.value = now;
      // A phone from before can't keep Punch presets.
      keep.hidden = !eq && !part().customPresets;
      drop.hidden = !mine.includes(now);
    },
  };
}

// ── Punch fine tuning ──
const ms = v => v >= 1000 ? (v / 1000).toFixed(2) + ' s' : v.toFixed(v < 10 ? 1 : 0) + ' ms';
/// Key, name, what it does, step (null: a logarithmic slider), its words.
const TUNE = [
  ['max_boost_db', 'Most boost', 'The furthest a hit is lifted', .5, fmtDb],
  ['headroom_db', 'Headroom', 'How far a loud song may be turned down to make room for its hits', .5, v => v ? v.toFixed(1) + ' dB' : 'Off'],
  ['ease', 'Between hits', 'How far a boosted band dips between hits, so they stand out more', .05, v => v ? Math.round(v * 100) + '%' : 'Off'],
  ['memory_ms', 'Memory', 'What a hit is measured against: short for single hits, long for whole sections', null, ms],
  ['attack_ms', 'Attack', 'How fast a rise counts as a hit', null, ms],
  ['release_ms', 'Release', 'How long the lift lasts after a hit', null, ms],
  ['smooth_ms', 'Smoothing', 'How gently the gain moves; too short can sound rough in the bass', null, ms],
  ['floor_db', 'Floor', 'Anything quieter than this is left alone', 1, fmtDb],
  ['output_db', 'Output', 'Louder or quieter overall', .5, fmtDb],
  ['ceiling_db', 'Ceiling', 'The limiter lets nothing past this', .1, fmtDb],
  ['limiter_release_ms', 'Limiter release', 'How fast the limiter lets go', null, ms],
];
/// A slider for each the phone has.
function tuneRows() {
  return TUNE.filter(([key]) => key in dsp.punch).map(([key, name, what, step, words]) => {
    const [lo, hi] = (dsp.punch.ranges || {})[key] || [0, 1];
    const toPos = v => step == null ? Math.log(v / lo) / Math.log(hi / lo) : (v - lo) / (hi - lo);
    const fromPos = p => {
      const v = step == null ? Number((lo * Math.pow(hi / lo, p)).toPrecision(3)) : Number((Math.round((lo + p * (hi - lo)) / step) * step).toFixed(3));
      return Math.min(hi, Math.max(lo, v));
    };
    const val = el('span', {class: 'dsp-val num'});
    const done = () => {
      if (!tuning) return;
      tuning = false;
      soundFromPhone(dsp);
      save({punch: {[key]: dsp.punch[key]}});
    };
    const range = el('input', {type: 'range', min: '0', max: '1000', step: step == null ? '1' : String(1000 * step / (hi - lo)), 'aria-label': name,
      oninput: e => {
        tuning = true;
        dsp.punch[key] = fromPos(e.target.value / 1000);
        dsp.punch.preset = 'Custom';
        hear({punch: {[key]: dsp.punch[key]}});
        paint();
      },
      // `change` says nothing when a slider ends where it started.
      onchange: done, onpointerup: done, onblur: done});
    return {
      node: el('div', {class: 'dsp-row'}, el('span', {class: 'dsp-lbl'}, name), val, el('span', {class: 'x'}, what), range),
      paint() {
        const v = Number(dsp.punch[key]);
        val.textContent = words(v);
        range.setAttribute('aria-valuetext', words(v));
        if (!tuning) range.value = String(1000 * toPos(Math.min(hi, Math.max(lo, v))));
      },
    };
  });
}

export function initAudio() {
  document.addEventListener('visibilitychange', () => { if (shown) syncMeter(); });
  // Where songs play can change without the phone saying a word.
  setInterval(() => { if (shown && ui) syncMeter(); }, 1000);
}
''';
