/// Punch on this Mac (`/js/punch-worklet.js`, Library 4.0 step 2.9c): the
/// phone's PunchProcessor.kt (a band-split transient expander with a peak
/// limiter) as an AudioWorklet, step for step, so a song punches the same in
/// the browser as on the phone. Settings arrive whole by message (`{params}`
/// in the Kotlin's camelCase names); `{flush: true}` after a seek or a new
/// song starts the levels over, as ExoPlayer's flush does.
///
/// One difference: a worklet gives back as much as it takes, so the
/// look-ahead is a constant 20 ms delay here, on or off (switching Punch
/// can't jump). The phone holds those 20 ms back and has no delay.
///
/// While on, it posts `{meter}` 20 times a second, for the Sound page.
const uiPunchWorkletJs = r'''
const MAX_BANDS = 8, BLOCK = 32, FADE_MS = 15, PRIME_MS = 50, LOOK_MS = 20, TINY = 1e-25;
const HEAD_FALL_MS = 300, HEAD_KEEP_MS = 20000, EASE_RAMP_DB = 10, EASE_FROM_DB = 1, LEVEL_MS = 50;

function clampNum(v, def, lo, hi) {
  return typeof v === 'number' && isFinite(v) ? Math.min(hi, Math.max(lo, v)) : def;
}
const toDb = x => 20 * Math.log10(Math.max(x, 1e-6));
const toLin = db => Math.pow(10, db / 20);

// Punch.fromMap: every value forced finite and into a safe range.
function fromMap(m) {
  m = m || {};
  const cross = [];
  const raw = Array.isArray(m.crossoversHz) ? m.crossoversHz : [120, 500, 3000];
  for (const c of raw.filter(x => typeof x === 'number' && isFinite(x)).sort((a, b) => a - b)) {
    if (c < 20 || c > 20000 || (cross.length && c < cross[cross.length - 1] * 1.05)) continue;
    if (cross.length < MAX_BANDS - 1) cross.push(c);
  }
  const am = Array.isArray(m.amounts) ? m.amounts : [0.6, 0.3, 0.1, 0];
  return {
    enabled: m.enabled === true,
    crossoversHz: cross,
    amounts: cross.concat([0]).map((_, i) => clampNum(am[i], 0, -4, 4)),
    attackMs: clampNum(m.attackMs, 5, 0.05, 1000),
    releaseMs: clampNum(m.releaseMs, 60, 1, 5000),
    memoryMs: clampNum(m.memoryMs, 400, 10, 60000),
    maxBoostDb: clampNum(m.maxBoostDb, 8, 0, 24),
    floorDb: clampNum(m.floorDb, -50, -120, 0),
    smoothMs: clampNum(m.smoothMs, 3, 0.1, 1000),
    outputDb: clampNum(m.outputDb, -1, -24, 12),
    ceilingDb: clampNum(m.ceilingDb, -0.3, -24, 0),
    limiterReleaseMs: clampNum(m.limiterReleaseMs, 80, 1, 5000),
    headroomDb: clampNum(m.headroomDb, 3, 0, 12),
    ease: clampNum(m.ease, 1, 0, 1),
  };
}

class PunchProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.p = fromMap({});
    this.built = null;
    this.channels = 0;
    this.bands = 0;
    this.look = Math.round(LOOK_MS / 1000 * sampleRate);
    this.at = 0;
    this.need = 0;
    this.port.onmessage = e => {
      const d = e.data || {};
      if (d.params) this.p = fromMap(d.params);
      if (d.flush && this.built) this.freshLevels();
    };
  }

  process(inputs, outputs) {
    const inp = inputs[0], out = outputs[0];
    const n = out[0].length, look = this.look;
    // Nothing plays: silence still runs through, so the last 20 ms come out.
    const nc = inp && inp.length ? inp.length : this.channels || 1;
    if (nc !== this.channels) {
      this.channels = nc;
      this.frame = new Float64Array(nc);
      this.dry = Array.from({length: nc}, () => new Float32Array(look));
      this.built = null;
    }
    const p = this.p;
    if (p !== this.built && (p.enabled || this.built)) this.build(p);
    const on = this.built !== null, fadingOut = !p.enabled;
    const nb = this.bands, split = this.split, frame = this.frame, wetOf = this.wet;
    for (let f = 0; f < n; f++) {
      const at = this.at;
      this.at = at + 1 === look ? 0 : at + 1;
      for (let ch = 0; ch < nc; ch++) {
        let x = inp && inp.length ? inp[ch][f] : 0;
        if (!(x >= -8 && x <= 8)) x = 0;
        frame[ch] = this.dry[ch][at];
        this.dry[ch][at] = x;
        if (on) this.split1(ch, x);
      }
      if (!on) {
        for (let ch = 0; ch < out.length; ch++) out[ch][f] = frame[Math.min(ch, nc - 1)];
        continue;
      }
      for (let b = 0; b < nb; b++) {
        let pw = 0;
        for (let ch = 0; ch < nc; ch++) { const s = split[b * nc + ch]; pw += s * s; }
        pw /= nc;
        const a = pw > this.fastPow[b] ? this.aAttack : this.aRelease;
        this.fastPow[b] += a * (pw - this.fastPow[b]);
      }
      if (++this.blockPos >= BLOCK) {
        this.blockPos = 0;
        this.updateTargets(p, fadingOut);
      }
      for (let b = 0; b < nb; b++) this.gain[b] += this.aSmooth * (this.target[b] - this.gain[b]);
      this.outCur += this.aFade * (this.outLin - this.outCur);
      // Not before the look-ahead holds split sound.
      if (this.fill > 0) this.fill--;
      else this.mix += this.aFade * ((fadingOut ? 0 : 1) - this.mix);
      if (!fadingOut && this.mix > 0.9999) this.mix = 1;
      let peak = 0;
      for (let ch = 0; ch < nc; ch++) {
        let y = 0;
        for (let b = 0; b < nb; b++) {
          const j = (b * nc + ch) * look + at;
          y += this.gain[b] * wetOf[j];
          wetOf[j] = split[b * nc + ch];
        }
        y = (this.mix * y + (1 - this.mix) * frame[ch]) * this.outCur;
        frame[ch] = y;
        peak = Math.max(peak, Math.abs(y));
      }
      if (peak > this.over) this.over = peak;
      peak *= this.head;
      if (peak * this.limGain > this.ceiling) {
        this.limGain = this.ceiling / peak;
      } else {
        this.limGain += this.aLimRelease * (1 - this.limGain);
        if (this.limGain > 0.99995) this.limGain = 1;
        // Rising again must not step over the ceiling.
        if (peak * this.limGain > this.ceiling) this.limGain = this.ceiling / peak;
      }
      const g = this.limGain * this.head;
      for (let ch = 0; ch < out.length; ch++) out[ch][f] = frame[Math.min(ch, nc - 1)] * g;
    }
    if (on) this.report(n);
    if (on && fadingOut && this.settled()) this.built = null;
    return true;
  }

  settled() {
    return this.mix < 1e-3 && Math.abs(this.outCur - 1) < 1e-3 && this.limGain > 0.999 && this.head > 0.999;
  }

  updateTargets(p, fadingOut) {
    const nb = this.bands;
    // How far the peaks pass the ceiling, held for a long while: the output
    // is lowered by that much (up to headroomDb) so the limiter doesn't have
    // to take the boost back at every hit.
    const over = toDb(this.over / this.ceiling);
    this.over = 0;
    this.need = fadingOut ? 0 : Math.min(p.headroomDb, Math.max(over, this.need * (1 - this.aKeep)));
    this.headDb += (fadingOut ? this.aFadeBlock : this.aHead) * (-this.need - this.headDb);
    this.head = toLin(this.headDb);
    this.glideCuts();
    if (!this.primed) {
      const need = Math.max(2, Math.trunc(PRIME_MS / 1000 * sampleRate / BLOCK));
      this.primeBlocks++;
      if (this.primeBlocks > Math.trunc(need / 2)) {
        for (let b = 0; b < nb; b++) this.primeSum[b] += 10 * Math.log10(this.fastPow[b] + 1e-12);
      }
      if (this.primeBlocks < need) return;
      for (let b = 0; b < nb; b++) this.slowDb[b] = this.primeSum[b] / (need - Math.trunc(need / 2));
      this.primed = true;
    }
    const cap = p.maxBoostDb;
    for (let b = 0; b < nb; b++) {
      if (!isFinite(this.fastPow[b])) { this.fresh(); return; }
      if (this.fastPow[b] < TINY) this.fastPow[b] = 0;
      const fastDb = 10 * Math.log10(this.fastPow[b] + 1e-12);
      this.slowDb[b] += this.aMemory * (fastDb - this.slowDb[b]);
      const slow = this.slowDb[b], amount = p.amounts[b] || 0;
      let db = amount * Math.max(0, fastDb - Math.max(slow, p.floorDb));
      // Below its average the band eases down instead, so hits stand out
      // without higher peaks. Not near the floor: quiet music stays as it is.
      const under = fastDb - slow + EASE_FROM_DB;
      if (amount > 0 && under < 0) {
        const heard = Math.min(1, Math.max(0, (slow - p.floorDb) / EASE_RAMP_DB));
        db = Math.max(-cap / 2, amount * p.ease * heard * under);
      }
      db = fadingOut ? 0 : Math.min(cap, Math.max(-cap, db));
      this.target[b] = toLin(db);
      if (Math.abs(db) > Math.abs(this.meter[b])) this.meter[b] = db;
    }
    const st = this.state;
    for (let i = 0; i < st.length; i++) if (Math.abs(st[i]) < TINY) st[i] = 0;
  }

  /// `{meter}` to the page: each band's largest gain since the last one,
  /// its level now and its average (dB), and what the limiter took.
  report(n) {
    this.limMin = Math.min(this.limMin, this.limGain);
    this.since += n;
    if (this.since < LEVEL_MS / 1000 * sampleRate || !this.port.postMessage) return;
    this.since = 0;
    const live = this.p.enabled && this.primed;
    this.port.postMessage({meter: {
      active: live,
      bands: live ? Array.from(this.meter) : [],
      levels: live ? Array.from(this.fastPow, v => 10 * Math.log10(v + 1e-12)) : [],
      averages: live ? Array.from(this.slowDb) : [],
      limiterDb: toDb(this.limMin),
      headroomDb: this.headDb,
    }});
    this.meter.fill(0);
    this.limMin = 1;
  }

  // One sample into its bands (split[b * nc + ch]): at each split a
  // Linkwitz-Riley lowpass, and what is left of the allpass its two halves
  // add up to. The bands below go through that allpass too, so all bands
  // stay in step: boosting one never cancels its neighbour.
  split1(ch, x) {
    const nc = this.channels, cuts = this.bands - 1, c = this.coef, st = this.state, split = this.split;
    let s = ch * this.perChannel, rest = x;
    for (let k = 0; k < cuts; k++) {
      const i = k * 5, b0 = c[i], b1 = c[i + 1], b2 = c[i + 2], a1 = c[i + 3], a2 = c[i + 4];
      const y1 = b0 * rest + st[s];
      st[s] = b1 * rest - a1 * y1 + st[s + 1];
      st[s + 1] = b2 * rest - a2 * y1;
      const low = b0 * y1 + st[s + 2];
      st[s + 2] = b1 * y1 - a1 * low + st[s + 3];
      st[s + 3] = b2 * y1 - a2 * low;
      s += 4;
      for (let b = 0; b <= k; b++) {
        const u = b === k ? rest : split[b * nc + ch];
        const y = a2 * u + st[s];
        st[s] = a1 * u - a1 * y + st[s + 1];
        st[s + 1] = u - a2 * y;
        s += 2;
        if (b === k) rest = y - low; else split[b * nc + ch] = y;
      }
      split[k * nc + ch] = low;
    }
    split[cuts * nc + ch] = rest;
  }

  /// The splits move to where they were dragged over a few blocks, so the
  /// filters never jump.
  glideCuts() {
    for (let k = 0; k < this.cuts.length; k++) {
      if (this.cutNow[k] === this.cuts[k]) continue;
      const r = this.cuts[k] / this.cutNow[k];
      this.cutNow[k] = Math.abs(r - 1) < 1e-3 ? this.cuts[k] : this.cutNow[k] * Math.pow(r, 0.05);
      this.setCut(k);
    }
  }

  setCut(k) {
    const w0 = 2 * Math.PI * this.cutNow[k] / sampleRate, alpha = Math.sin(w0) / (2 * Math.SQRT1_2), cw = Math.cos(w0), a0 = 1 + alpha;
    this.coef.set([(1 - cw) / 2 / a0, (1 - cw) / a0, (1 - cw) / 2 / a0, -2 * cw / a0, (1 - alpha) / a0], k * 5);
  }

  fresh() {
    const nb = this.bands, nc = this.channels;
    this.state = new Float64Array(this.perChannel * nc);
    this.wet = new Float32Array(nb * nc * this.look);
    this.gain = new Float64Array(nb).fill(1);
    this.cutNow = this.cuts.slice();
    this.cuts.forEach((_, k) => this.setCut(k));
    this.limGain = 1;
    this.outCur = 1;
    this.mix = 0;
    this.fill = this.look;
    this.headDb = 0;
    this.head = 1;
    this.need = 0;
    this.freshLevels();
  }

  freshLevels() {
    const nb = this.bands;
    this.fastPow = new Float64Array(nb);
    this.slowDb = new Float64Array(nb);
    this.primeSum = new Float64Array(nb);
    this.target = new Float64Array(nb).fill(1);
    this.meter = new Float64Array(nb);
    this.primed = false;
    this.primeBlocks = 0;
    this.blockPos = 0;
    this.over = 0;
    this.limMin = 1;
    this.since = 0;
  }

  build(p) {
    const rate = sampleRate, nyq = rate / 2;
    const cuts = p.crossoversHz.filter(f => f > 10 && f < nyq * 0.9).slice(0, MAX_BANDS - 1);
    const nb = cuts.length + 1;
    const reshaped = nb !== this.bands || this.built === null;
    this.bands = nb;
    this.cuts = cuts;
    if (reshaped) {
      // Per channel: 4 for each split's lowpass, 2 for each allpass.
      this.perChannel = cuts.length * 4 + cuts.length * (cuts.length + 1);
      this.coef = new Float64Array(cuts.length * 5);
      this.split = new Float64Array(nb * this.channels);
      this.fresh();
    }
    const coeff = (ms, per, minMs) => 1 - Math.exp(-per / (Math.max(ms, minMs) / 1000 * rate));
    this.aAttack = coeff(p.attackMs, 1, 0.05);
    this.aRelease = coeff(p.releaseMs, 1, 0.05);
    this.aMemory = coeff(p.memoryMs, BLOCK, 1);
    this.aSmooth = coeff(p.smoothMs, 1, 0.05);
    this.aFade = coeff(FADE_MS, 1, 1);
    this.aFadeBlock = coeff(FADE_MS, BLOCK, 1);
    this.aHead = coeff(HEAD_FALL_MS, BLOCK, 1);
    this.aKeep = coeff(HEAD_KEEP_MS, BLOCK, 1);
    this.aLimRelease = coeff(p.limiterReleaseMs, 1, 0.05);
    this.outLin = p.enabled ? toLin(p.outputDb) : 1;
    this.ceiling = p.enabled ? toLin(p.ceilingDb) : 1;
    this.built = p;
  }
}

registerProcessor('maian-punch', PunchProcessor);
''';
