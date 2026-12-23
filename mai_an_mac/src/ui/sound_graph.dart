/// The sound graph (`/js/sound.js`): the equalizer and Punch on one graph,
/// as the phone's Settings → Audio & DSP draws them (its
/// `settings/sound_graph.dart` and `player/sound_curves.dart`), and the maths
/// behind it that this computer's player shares.
///
/// The line is the EQ. Filled areas are only ever Punch, at the frequencies
/// it is lifting (or, in a second colour, holding down) as you hear them.
/// The thin outline is what each band gets on a typical hit.
const uiSoundGraphJs = r'''
import {el, sv} from '/js/core.js';

// ── The maths ──
export const EQ_CENTRES = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

/// How far a band of amount 1 rises on the graph: what a typical hit, 8 dB
/// above the band's recent level, gets.
export const REACH_DB = 8;

/// The EQ at [hz]: through every band's gain, smooth between, flat outside.
export function eqCurveAt(centres, gains, hz) {
  const n = Math.min(centres.length, gains.length);
  if (!n) return 0;
  if (hz <= centres[0]) return gains[0];
  if (hz >= centres[n - 1]) return gains[n - 1];
  for (let i = 0; i < n - 1; i++) {
    if (hz <= centres[i + 1]) {
      const u = Math.log(hz / centres[i]) / Math.log(centres[i + 1] / centres[i]);
      return gains[i] + (gains[i + 1] - gains[i]) * u * u * (3 - 2 * u);
    }
  }
  return gains[n - 1];
}

/// Each Punch band's share of the sound at [hz]: the splits' 24 dB/octave
/// slopes, which add up to 1 everywhere.
export function bandShares(splits, hz) {
  const out = [];
  let rest = 1;
  for (const fc of splits) {
    const low = 1 / (1 + Math.pow(hz / fc, 4));
    out.push(rest * low);
    rest *= 1 - low;
  }
  out.push(rest);
  return out;
}

/// The gain (dB) where the bands have [shares], with the bands at [gains].
export function gainAt(shares, gains) {
  let sum = 0;
  for (let b = 0; b < shares.length; b++) sum += shares[b] * Math.pow(10, (gains[b] || 0) / 20);
  return 20 * Math.log10(Math.max(sum, 1e-6));
}

/// How much a frequency counts towards loudness (power, 1 at 1 kHz).
function loudnessWeight(hz) {
  const low = hz * hz / (hz * hz + 38 * 38), high = hz * hz / (hz * hz + 1700 * 1700);
  return low * low * (1 + 1.5 * high * high);
}

/// How much louder the EQ makes music (dB), for Compare.
export function eqLoudnessDb(gains) {
  let before = 0, after = 0;
  EQ_CENTRES.forEach((hz, i) => {
    const w = loudnessWeight(hz);
    before += w;
    after += w * Math.pow(10, (gains[i] || 0) / 10);
  });
  return 10 * Math.log10(after / before);
}

/// How much louder Punch makes what plays (dB), from the last few seconds
/// of its meter.
export function punchLoudness() {
  let before = 0, after = 0;
  return {
    add(m, punch) {
      const cuts = punch.crossovers_hz, n = cuts.length + 1;
      if (!m.active || (m.levels || []).length !== n) return;
      const out = (punch.output_db || 0) + (m.headroomDb || 0) + (m.limiterDb || 0);
      let i = 0, o = 0;
      for (let b = 0; b < n; b++) {
        const lo = b ? cuts[b - 1] : 40, hi = b === n - 1 ? 12000 : cuts[b];
        const p = loudnessWeight(Math.sqrt(lo * Math.max(hi, lo))) * Math.pow(10, m.levels[b] / 10);
        i += p;
        o += p * Math.pow(10, ((m.bands[b] || 0) + out) / 10);
      }
      if (i < 1e-8) return; // Silence says nothing.
      before = before * .99 + i;
      after = after * .99 + o;
    },
    clear() { before = after = 0; },
    db: () => before <= 0 ? 0 : 10 * Math.log10(after / before),
  };
}

// ── This computer's EQ ──
/// The ten filters: shelves at the ends, bells between. A shelf only gets
/// halfway at its own frequency, so the ends sit half an octave in.
export const EQ_FILTERS = EQ_CENTRES.map((f, k) => k === 0
  ? {type: 'lowshelf', f: f * Math.SQRT2} : k === EQ_CENTRES.length - 1
    ? {type: 'highshelf', f: f / Math.SQRT2} : {type: 'peaking', f});
export const EQ_Q = 1.41;

/// What Web Audio's biquad [k] at [gain] dB does at [hz] (dB).
export function filterDb(k, gain, hz, rate) {
  const {type, f} = EQ_FILTERS[k];
  const A = Math.pow(10, gain / 40), w0 = 2 * Math.PI * Math.min(f, rate * .49) / rate, c = Math.cos(w0), s = Math.sin(w0);
  let b, a;
  if (type === 'peaking') {
    const q = s / (2 * EQ_Q);
    b = [1 + q * A, -2 * c, 1 - q * A];
    a = [1 + q / A, -2 * c, 1 - q / A];
  } else {
    const q = s * Math.SQRT2 * Math.sqrt(A), d = type === 'lowshelf' ? 1 : -1;
    b = [A * (A + 1 - d * (A - 1) * c + q), d * 2 * A * (A - 1 - d * (A + 1) * c), A * (A + 1 - d * (A - 1) * c - q)];
    a = [A + 1 + d * (A - 1) * c + q, -d * 2 * (A - 1 + d * (A + 1) * c), A + 1 + d * (A - 1) * c - q];
  }
  const w = 2 * Math.PI * Math.min(hz, rate * .49) / rate;
  const mag = v => {
    const re = v[0] + v[1] * Math.cos(w) + v[2] * Math.cos(2 * w), im = v[1] * Math.sin(w) + v[2] * Math.sin(2 * w);
    return re * re + im * im;
  };
  return 10 * Math.log10(mag(b) / mag(a));
}

/// The filters' gains that make the ten together do [gains] at the ten
/// frequencies. Neighbours reach into each other: every band at +6 would
/// otherwise play near +9.
export function filterGains(gains, rate) {
  const want = EQ_CENTRES.map((_, i) => Number(gains[i]) || 0), g = [...want];
  if (want.every(v => v === 0)) return g;
  for (let pass = 0; pass < 12; pass++) {
    const off = EQ_CENTRES.map((hz, i) => want[i] - g.reduce((sum, v, k) => sum + (v ? filterDb(k, v, hz, rate) : 0), 0));
    for (let i = 0; i < g.length; i++) g[i] = Math.max(-24, Math.min(24, g[i] + off[i]));
  }
  return g;
}

// ── Words ──
export function fmtHz(hz) {
  return hz >= 1000 ? (hz / 1000).toFixed(hz % 1000 === 0 ? 0 : 1) + ' kHz' : Math.round(hz) + ' Hz';
}
export function fmtDb(v) {
  const s = (Number(v) || 0).toFixed(1);
  return (s === '-0.0' ? '+0.0' : s.startsWith('-') ? s : '+' + s) + ' dB';
}
export const fmtAmount = v => (v < 0 ? '-' : '+') + Math.abs(v).toFixed(2) + '×';

/// Punch's bands by name when there are the usual four, else by where they
/// lie.
export function bandNames(splits) {
  if (splits.length === 3) return ['Sub', 'Body', 'Mid', 'Air'];
  if (!splits.length) return ['All'];
  return [...splits, 0].map((hz, b) => b === 0 ? '< ' + fmtHz(hz) : b === splits.length ? '> ' + fmtHz(splits[b - 1]) : fmtHz(splits[b - 1]));
}

// ── The graph ──
const H = 300, L = 34, R = 8, T = 34, B = 38, MIN_HZ = 24, MAX_HZ = 20500, RANGE = 14;
const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
const still = () => matchMedia('(prefers-reduced-motion:reduce)').matches;

/// [onMove](handle, value) as a handle moves, [onEnd]() when it is let go,
/// [onTap](handle) when it is clicked and not moved. A handle is `{part:
/// 'gain'|'amount'|'split', i}`. The graph answers `{node, set, meter}`:
/// `set({eq, punch, tool})` with the parts of the phone's `dsp.state`,
/// `meter(m)` with Punch's meter, or null when there is none.
export function soundGraph({onMove, onEnd, onTap}) {
  let W = 0, st = null, cols = null, colsFor = '', held = null, hover = null, shape = '';
  let now = null, goal = null, frame = 0, last = 0, lastSet = 0;
  const live = sv('g', {class: 'sg-live'}), fixed = sv('g', {}), grips = sv('g', {});
  const svg = sv('svg', {class: 'sg', height: H, role: 'group', 'aria-label': 'Equalizer and Punch'});
  svg.append(live, fixed, grips);
  const tip = el('div', {class: 'sg-tip num', hidden: true, 'aria-hidden': 'true'});
  const node = el('div', {class: 'sg-wrap'}, svg, tip);

  const lnMin = Math.log(MIN_HZ), lnMax = Math.log(MAX_HZ), bottom = H - B;
  const right = () => W - R;
  const x = hz => L + (Math.log(clamp(hz, MIN_HZ, MAX_HZ)) - lnMin) / (lnMax - lnMin) * (right() - L);
  const hzAt = px => Math.exp(lnMin + (px - L) / (right() - L) * (lnMax - lnMin));
  const y = db => T + (RANGE - clamp(db, -RANGE, RANGE)) / (2 * RANGE) * (bottom - T);
  const dbAt = py => RANGE - (py - T) / (bottom - T) * 2 * RANGE;

  const centres = () => st.eq.centresHz || EQ_CENTRES;
  const base = () => st.eq.enabled ? st.eq.gains : st.eq.gains.map(() => 0);
  const splits = () => st.punch.crossovers_hz;
  const amounts = () => st.punch.amounts;
  const lims = (key, lo, hi) => (st.punch.ranges || {})[key] || [lo, hi];
  const usable = h => h.part === 'gain' ? st.eq.enabled : st.punch.enabled;
  const mid = b => Math.sqrt((b ? splits()[b - 1] : MIN_HZ) * (b === splits().length ? MAX_HZ : splits()[b]));
  const value = h => h.part === 'gain' ? st.eq.gains[h.i] : h.part === 'amount' ? amounts()[h.i] : splits()[h.i];
  const at = h => h.part === 'gain' ? [x(centres()[h.i]), y(st.eq.gains[h.i])]
    : h.part === 'split' ? [x(splits()[h.i]), bottom - 8]
      : [x(mid(h.i)), y(eqCurveAt(centres(), base(), mid(h.i)) + amounts()[h.i] * REACH_DB)];

  /// [v] made one the handle may have.
  function fit(h, v) {
    if (h.part === 'gain') { const g = Math.round(v * 10) / 10; return clamp(g || 0, st.eq.minDb ?? -12, st.eq.maxDb ?? 12); }
    if (h.part === 'amount') { const [lo, hi] = lims('amounts', -1, 1.5); return clamp(Number(v.toFixed(2)) || 0, lo, hi); }
    const s = splits(), gap = st.punch.crossoverGap || 1.25, [rLo, rHi] = lims('crossovers_hz', 30, 12000);
    const lo = h.i ? s[h.i - 1] * gap : rLo, hi = h.i === s.length - 1 ? rHi : s[h.i + 1] / gap;
    return hi <= lo ? s[h.i] : clamp(Number(v.toPrecision(3)), lo, hi);
  }
  /// The value with the handle dragged to [px], [py]; it catches at 0.
  function dragged(h, px, py) {
    if (h.part === 'split') return fit(h, hzAt(px));
    if (h.part === 'gain') { const g = dbAt(py); return fit(h, Math.abs(g) <= .4 ? 0 : g); }
    return fit(h, Math.round((dbAt(py) - eqCurveAt(centres(), base(), mid(h.i))) / REACH_DB * 20) / 20);
  }
  const step = (h, dir) => fit(h, h.part === 'gain' ? value(h) + dir * .5 : h.part === 'amount' ? value(h) + dir * .05 : value(h) * (dir > 0 ? 1.1 : 1 / 1.1));
  const says = h => h.part === 'gain' ? fmtDb(value(h)) : h.part === 'amount' ? fmtAmount(value(h)) : fmtHz(value(h));
  function names(h) {
    const n = bandNames(splits());
    return h.part === 'gain' ? 'Equalizer, ' + fmtHz(centres()[h.i]) : h.part === 'amount' ? 'Punch, ' + n[h.i] : 'Split between ' + n[h.i] + ' and ' + n[h.i + 1];
  }

  /// The graph's columns, every 4 px, with the EQ and Punch's shares there.
  function columns() {
    const key = W + '|' + base() + '|' + splits();
    if (key === colsFor) return cols;
    colsFor = key;
    cols = [];
    for (let px = L; px < right() + 4; px += 4) {
      const cx = Math.min(px, right()), hz = hzAt(cx);
      cols.push({x: cx, eq: eqCurveAt(centres(), base(), hz), shares: bandShares(splits(), hz)});
    }
    return cols;
  }
  /// The area between the EQ and the EQ plus [gains]: what is above it, or
  /// [below] it. 'M0 0' when there is none.
  function area(gains, below) {
    if (!gains.some(g => below ? g < -.1 : g > .1)) return 'M0 0';
    const c = columns();
    const edge = c.map(p => { const g = gainAt(p.shares, gains); return p.x.toFixed(1) + ' ' + y(p.eq + (below ? Math.min(g, 0) : Math.max(g, 0))).toFixed(1); });
    return 'M' + edge.join('L') + 'L' + [...c].reverse().map(p => p.x.toFixed(1) + ' ' + y(p.eq).toFixed(1)).join('L') + 'Z';
  }
  function outline(gains, below) {
    let d = '', pen = false;
    for (const p of columns()) {
      const g = gainAt(p.shares, gains);
      if (below ? g > -.15 : g < .15) { pen = false; continue; }
      d += (pen ? 'L' : 'M') + p.x.toFixed(1) + ' ' + y(p.eq + g).toFixed(1);
      pen = true;
    }
    return d || 'M0 0';
  }
  const curve = gains => {
    let d = '';
    for (let px = L; px < right() + 2; px += 2) {
      const cx = Math.min(px, right());
      d += (d ? 'L' : 'M') + cx.toFixed(1) + ' ' + y(eqCurveAt(centres(), gains, hzAt(cx))).toFixed(1);
    }
    return d;
  };
  const text = (s, tx, ty, cls, anchor = 'middle') => { const t = sv('text', {x: tx.toFixed(1), y: ty.toFixed(1), class: cls, 'text-anchor': anchor}); t.textContent = s; return t; };

  /// Everything that only changes by hand.
  function draw() {
    if (!st || W < 80) return;
    svg.setAttribute('width', W);
    const onEq = st.tool === 'eq', on = st.punch.enabled, kids = [];
    for (const db of [12, 6, 0, -6, -12]) {
      kids.push(sv('line', {x1: L, x2: right(), y1: y(db), y2: y(db), class: db ? 'grid' : 'zero'}),
        text((db > 0 ? '+' : '') + db, L - 7, y(db) + 3.5, 'ax', 'end'));
    }
    for (const hz of W < 620 ? [31, 125, 500, 2000, 8000] : EQ_CENTRES) kids.push(text(hz >= 1000 ? hz / 1000 + 'k' : String(hz), x(hz), bottom + 15, 'ax'));
    if (on || !onEq) {
      const xs = splits().map(x), n = bandNames(splits());
      for (const sx of xs) kids.push(sv('line', {x1: sx, x2: sx, y1: T - 16, y2: bottom, class: 'edge' + (onEq || !on ? ' far' : '')}));
      amounts().forEach((a, b) => {
        const lo = b ? xs[b - 1] : L, hi = b === xs.length ? right() : xs[b];
        if (hi - lo > n[b].length * 7) kids.push(text(n[b], (lo + hi) / 2, T - 6, 'band' + (!on || a === 0 ? ' idle' : '')));
      });
      const most = st.punch.max_boost_db || 8, reach = amounts().map(a => clamp(a * REACH_DB, -most, most));
      for (const below of [false, true]) {
        const cls = !on ? ' idle' : below ? ' cut' : ' lift';
        kids.push(sv('path', {d: area(reach, below), class: 'reach' + cls}), sv('path', {d: outline(reach, below), class: 'aim' + cls + (onEq ? ' far' : '')}));
      }
    }
    // Off, the EQ plays flat: its line lies on 0 and the curve waits, faint.
    if (!st.eq.enabled && st.eq.gains.some(g => g)) kids.push(sv('path', {d: curve(st.eq.gains), class: 'eq waits'}));
    kids.push(sv('path', {d: curve(base()), class: 'eq' + (st.eq.enabled ? '' : ' off') + (onEq ? '' : ' far')}));
    fixed.replaceChildren(...kids);
    drawGrips();
    drawLive();
  }

  /// The handles. They stay the same nodes while they are used, so a drag
  /// and the keyboard's focus last.
  function drawGrips() {
    const list = st.tool === 'eq' ? st.eq.gains.map((_, i) => ({part: 'gain', i}))
      : [...splits().map((_, i) => ({part: 'split', i})), ...amounts().map((_, i) => ({part: 'amount', i}))];
    const sig = st.tool + list.length;
    if (sig !== shape) {
      shape = sig;
      held = hover = null;
      grips.replaceChildren(...list.map(h => {
        const g = sv('g', {class: 'grip ' + h.part, role: 'slider', tabindex: '0'});
        if (h.part === 'gain') g.append(sv('circle', {r: 17, class: 'hit'}), sv('circle', {r: 6, class: 'knob'}));
        else if (h.part === 'amount') g.append(sv('rect', {x: -30, y: -18, width: 60, height: 36, class: 'hit'}), sv('rect', {x: -14, y: -4, width: 28, height: 8, rx: 4, class: 'knob'}));
        else g.append(sv('rect', {x: -9, y: T - 16 - bottom + 8, width: 18, height: bottom - T + 24, class: 'hit'}), sv('rect', {x: -4, y: -8, width: 8, height: 16, rx: 4, class: 'knob'}));
        g._h = h;
        return g;
      }));
    }
    for (const g of grips.children) {
      const h = g._h, [gx, gy] = at(h), can = usable(h), v = value(h);
      const [lo, hi] = h.part === 'gain' ? [st.eq.minDb ?? -12, st.eq.maxDb ?? 12] : h.part === 'amount' ? lims('amounts', -1, 1.5) : lims('crossovers_hz', 30, 12000);
      g.setAttribute('transform', 'translate(' + gx.toFixed(1) + ' ' + gy.toFixed(1) + ')');
      g.setAttribute('class', 'grip ' + h.part + (can ? '' : ' off') + (held === h ? ' held' : '') + (h.part === 'amount' ? v < 0 ? ' cut' : v > 0 ? ' lift' : '' : ''));
      const aria = {label: names(h), valuemin: lo, valuemax: hi, valuenow: v, valuetext: says(h), disabled: !can, orientation: h.part === 'split' ? 'horizontal' : 'vertical'};
      for (const [k, a] of Object.entries(aria)) g.setAttribute('aria-' + k, a);
    }
    showTip();
  }

  function showTip() {
    const h = held || hover;
    tip.hidden = !h || !usable(h);
    if (tip.hidden) return;
    const [gx, gy] = at(h);
    tip.textContent = (h.part === 'gain' ? fmtHz(centres()[h.i]) + '  ' : h.part === 'amount' ? bandNames(splits())[h.i] + '  ' : '') + says(h);
    const w = tip.offsetWidth, top = gy - 44;
    tip.style.left = clamp(gx - w / 2, 2, W - w - 2) + 'px';
    tip.style.top = (h.part === 'split' ? bottom - 56 : top < 2 ? gy + 18 : top) + 'px';
  }

  // ── What moves with the music ──
  function drawLive() {
    if (!st || W < 80) return;
    if (!st.punch.enabled) { live.replaceChildren(); return; }
    const n = amounts().length, wide = right() - L;
    if (live.childElementCount !== 5 + 3 * n) {
      live.replaceChildren(sv('rect', {class: 'track', y: 7, height: 4}), sv('rect', {class: 'head', y: 7, height: 4}), sv('rect', {class: 'lim', y: 7, height: 4}),
        sv('path', {class: 'fill lift'}), sv('path', {class: 'fill cut'}),
        ...amounts().flatMap(() => [sv('rect', {class: 'track', y: H - 12, height: 4}), sv('rect', {class: 'lvl', y: H - 12, height: 4}), sv('rect', {class: 'avg', y: H - 15, height: 10, width: 2})]));
    }
    const [track, head, lim, lift, cut, ...bars] = live.children;
    const place = (r, from, to) => { r.setAttribute('x', from.toFixed(1)); r.setAttribute('width', Math.max(0, to - from).toFixed(1)); };
    place(track, L, right());
    // What the output takes back, eaten from the right over 12 dB: headroom
    // first, then the limiter.
    const h = now ? clamp(-now.headroomDb / 12, 0, 1) : 0, l = now ? clamp(-now.limiterDb / 12, 0, 1 - h) : 0;
    place(head, right() - wide * h, right());
    place(lim, right() - wide * (h + l), right() - wide * h);
    lift.setAttribute('d', now ? area(now.bands, false) : 'M0 0');
    cut.setAttribute('d', now ? area(now.bands, true) : 'M0 0');
    const levels = now && now.levels.length === n && now.averages.length === n;
    const part = db => clamp((db + 60) / 60, 0, 1);
    for (let b = 0; b < n; b++) {
      const lo = (b ? x(splits()[b - 1]) : L) + 3, hi = (b === n - 1 ? right() : x(splits()[b])) - 3;
      const [bg, lvl, avg] = bars.slice(b * 3, b * 3 + 3);
      place(bg, lo, levels || !now ? hi : lo);
      place(lvl, lo, levels ? lo + (hi - lo) * part(now.levels[b]) : lo);
      lvl.setAttribute('class', 'lvl' + (levels && now.levels[b] > now.averages[b] ? ' over' : ''));
      avg.setAttribute('x', (lo + (hi - lo) * (levels ? part(now.averages[b]) : 0)).toFixed(1));
      avg.setAttribute('visibility', levels ? 'visible' : 'hidden');
    }
  }

  /// Moves what is shown towards the last reading: up nearly at once, so a
  /// hit is seen, and down gently.
  function tick(t) {
    frame = 0;
    if (!goal || !node.isConnected) return;
    const dt = Math.min(100, t - last || 16);
    last = t;
    let moving = false;
    const to = (a, b, up) => {
      const v = b + (a - b) * Math.exp(-dt / (up ? 25 : 110));
      if (Math.abs(v - b) > .03) { moving = true; return v; }
      return b;
    };
    const each = (key, up) => goal[key].map((b, i) => to(now[key][i] ?? b, b, up(now[key][i] ?? b, b)));
    now = {
      bands: each('bands', (a, b) => Math.abs(b) > Math.abs(a)), levels: each('levels', (a, b) => b > a), averages: each('averages', () => false),
      limiterDb: to(now.limiterDb, goal.limiterDb, goal.limiterDb < now.limiterDb), headroomDb: to(now.headroomDb, goal.headroomDb, false),
    };
    drawLive();
    if (moving) frame = requestAnimationFrame(tick);
  }
  function meter(m) {
    if (!m || !m.active) {
      goal = null;
      if (now) { now = null; drawLive(); }
      return;
    }
    const nums = a => (a || []).map(v => Number(v) || 0);
    goal = {bands: nums(m.bands), levels: nums(m.levels), averages: nums(m.averages), limiterDb: Math.min(0, Number(m.limiterDb) || 0), headroomDb: Math.min(0, Number(m.headroomDb) || 0)};
    if (still()) {
      if (now && performance.now() - lastSet < 250) return;
      lastSet = performance.now();
      now = goal;
      drawLive();
      return;
    }
    if (!now) now = {...goal, bands: goal.bands.map(() => 0)};
    if (!frame) { last = performance.now(); frame = requestAnimationFrame(tick); }
  }

  // ── The pointer and the keyboard ──
  const gripOf = e => { const g = e.target.closest && e.target.closest('.grip'); return g ? g._h : null; };
  let grab = [0, 0], from = [0, 0], moved = false;
  const spot = e => { const r = svg.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top]; };
  svg.addEventListener('pointerdown', e => {
    const h = gripOf(e);
    if (!h || held || e.button || !usable(h)) return;
    const p = spot(e), a = at(h);
    grab = [a[0] - p[0], a[1] - p[1]];
    from = p;
    moved = false;
    held = h;
    svg.setPointerCapture(e.pointerId);
    drawGrips();
  });
  svg.addEventListener('pointermove', e => {
    if (!held) { const h = gripOf(e); if (h !== hover) { hover = h; showTip(); } return; }
    const p = spot(e);
    if (!moved && Math.hypot(p[0] - from[0], p[1] - from[1]) < 4) return;
    moved = true;
    const v = dragged(held, p[0] + grab[0], p[1] + grab[1]);
    if (v !== value(held)) onMove(held, v);
  });
  const up = tap => {
    const h = held;
    if (!h) return;
    held = null;
    drawGrips();
    if (moved) onEnd(); else if (tap) onTap(h);
  };
  svg.addEventListener('pointerup', () => up(true));
  svg.addEventListener('pointercancel', () => up(false));
  svg.addEventListener('pointerleave', () => { if (!held && hover) { hover = null; showTip(); } });
  svg.addEventListener('focusin', e => { hover = gripOf(e); showTip(); });
  svg.addEventListener('focusout', () => { hover = null; showTip(); });
  svg.addEventListener('keydown', e => {
    const h = gripOf(e);
    if (!h || !usable(h)) return;
    const dir = {ArrowUp: 1, ArrowRight: 1, ArrowDown: -1, ArrowLeft: -1}[e.key];
    if (dir) {
      e.preventDefault();
      const v = step(h, dir);
      if (v !== value(h)) { onMove(h, v); onEnd(); }
    } else if (e.key === 'Enter') { e.preventDefault(); onTap(h); }
  });

  new ResizeObserver(() => {
    const w = Math.floor(node.clientWidth);
    if (w && w !== W) { W = w; draw(); }
  }).observe(node);

  return {
    node, meter, fit, names, says,
    dragging: () => !!held,
    set(next) { st = next; draw(); },
  };
}
''';
