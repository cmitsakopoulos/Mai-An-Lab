/// Punch on this Mac (`/js/punch-worklet.js`, Library 4.0 step 2.9c): the
/// phone's PunchProcessor.kt (a band-split transient expander with a peak
/// limiter) as an AudioWorklet, line for line, so a song punches the same
/// in the browser as on the phone. Settings arrive whole by message
/// (`{params}` in the Kotlin's camelCase names); `{flush: true}` after a
/// seek or a new song starts the levels over, as ExoPlayer's flush does.
const uiPunchWorkletJs = r'''
const MAX_BANDS = 8, BLOCK = 32, FADE_MS = 15, PRIME_MS = 50, TINY = 1e-25;

function clampNum(v, def, lo, hi) {
  return typeof v === 'number' && isFinite(v) ? Math.min(hi, Math.max(lo, v)) : def;
}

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
    memoryMs: clampNum(m.memoryMs, 300, 10, 60000),
    maxBoostDb: clampNum(m.maxBoostDb, 8, 0, 24),
    floorDb: clampNum(m.floorDb, -50, -120, 0),
    smoothMs: clampNum(m.smoothMs, 3, 0.1, 1000),
    outputDb: clampNum(m.outputDb, -1, -24, 12),
    ceilingDb: clampNum(m.ceilingDb, -0.3, -24, 0),
    limiterReleaseMs: clampNum(m.limiterReleaseMs, 80, 1, 5000),
  };
}

class PunchProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.p = fromMap({});
    this.built = null;
    this.channels = 0;
    this.bands = 0;
    this.port.onmessage = e => {
      const d = e.data || {};
      if (d.params) this.p = fromMap(d.params);
      if (d.flush) this.built = null;
    };
  }

  process(inputs, outputs) {
    const inp = inputs[0], out = outputs[0];
    if (!inp || !inp.length) {
      for (const o of out) o.fill(0);
      return true;
    }
    const n = inp[0].length;
    if (inp.length !== this.channels) { this.channels = inp.length; this.built = null; }
    const p = this.p;
    if (!p.enabled && this.built === null) {
      for (let ch = 0; ch < out.length; ch++) out[ch].set(inp[Math.min(ch, inp.length - 1)]);
      return true;
    }
    if (p !== this.built) this.build(p);
    const fadingOut = !p.enabled;
    const nb = this.bands, nc = this.channels, split = this.split, frame = this.frame;
    for (let f = 0; f < n; f++) {
      for (let ch = 0; ch < nc; ch++) {
        let x = inp[ch][f];
        if (!(x >= -8 && x <= 8)) x = 0;
        let rest = x;
        for (let k = 0; k < nb - 1; k++) {
          const low = this.lr4(k, ch, rest);
          split[k * nc + ch] = low;
          rest -= low;
        }
        split[(nb - 1) * nc + ch] = rest;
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
      let peak = 0;
      for (let ch = 0; ch < nc; ch++) {
        let y = 0;
        for (let b = 0; b < nb; b++) y += this.gain[b] * split[b * nc + ch];
        y *= this.outCur;
        frame[ch] = y;
        peak = Math.max(peak, Math.abs(y));
      }
      if (peak * this.limGain > this.ceiling) {
        this.limGain = this.ceiling / peak;
      } else {
        this.limGain += this.aLimRelease * (1 - this.limGain);
        if (this.limGain > 0.99995) this.limGain = 1;
      }
      for (let ch = 0; ch < out.length; ch++) out[ch][f] = frame[Math.min(ch, nc - 1)] * this.limGain;
    }
    if (fadingOut && this.settled()) this.built = null;
    return true;
  }

  settled() {
    if (Math.abs(this.outCur - 1) > 1e-3 || this.limGain < 0.999) return false;
    for (let b = 0; b < this.bands; b++) if (Math.abs(this.gain[b] - 1) > 1e-3) return false;
    return true;
  }

  updateTargets(p, fadingOut) {
    const nb = this.bands;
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
    const cap = Math.max(0, p.maxBoostDb);
    for (let b = 0; b < nb; b++) {
      if (!isFinite(this.fastPow[b])) { this.fresh(); return; }
      if (this.fastPow[b] < TINY) this.fastPow[b] = 0;
      const fastDb = 10 * Math.log10(this.fastPow[b] + 1e-12);
      this.slowDb[b] += this.aMemory * (fastDb - this.slowDb[b]);
      const rise = Math.max(0, fastDb - Math.max(this.slowDb[b], p.floorDb));
      const amount = b < p.amounts.length ? p.amounts[b] : 0;
      const db = fadingOut ? 0 : Math.min(cap, Math.max(-cap, amount * rise));
      this.target[b] = Math.pow(10, db / 20);
    }
    const st = this.state;
    for (let i = 0; i < st.length; i++) if (Math.abs(st[i]) < TINY) st[i] = 0;
  }

  // One Linkwitz-Riley lowpass (two Butterworth biquads, TDF-II).
  lr4(k, ch, x) {
    const c = this.coef, st = this.state, i = k * 5;
    const b0 = c[i], b1 = c[i + 1], b2 = c[i + 2], a1 = c[i + 3], a2 = c[i + 4];
    const s = (k * this.channels + ch) * 4;
    const y1 = b0 * x + st[s];
    st[s] = b1 * x - a1 * y1 + st[s + 1];
    st[s + 1] = b2 * x - a2 * y1;
    const y2 = b0 * y1 + st[s + 2];
    st[s + 2] = b1 * y1 - a1 * y2 + st[s + 3];
    st[s + 3] = b2 * y1 - a2 * y2;
    return y2;
  }

  fresh() {
    const nb = this.bands;
    this.state = new Float64Array((nb - 1) * this.channels * 4);
    this.fastPow = new Float64Array(nb);
    this.slowDb = new Float64Array(nb);
    this.primeSum = new Float64Array(nb);
    this.gain = new Float64Array(nb).fill(1);
    this.target = new Float64Array(nb).fill(1);
    this.primed = false;
    this.primeBlocks = 0;
    this.limGain = 1;
    this.outCur = 1;
    this.blockPos = 0;
  }

  build(p) {
    const rate = sampleRate, nyq = rate / 2;
    const cuts = p.crossoversHz.filter(f => f > 10 && f < nyq * 0.9).slice(0, MAX_BANDS - 1);
    const nb = cuts.length + 1;
    const reshaped = nb !== this.bands || !this.state || this.state.length !== cuts.length * this.channels * 4;
    this.bands = nb;
    this.coef = new Float64Array(cuts.length * 5);
    cuts.forEach((fc, k) => {
      const w0 = 2 * Math.PI * fc / rate, alpha = Math.sin(w0) / (2 * Math.SQRT1_2), cw = Math.cos(w0), a0 = 1 + alpha;
      this.coef.set([(1 - cw) / 2 / a0, (1 - cw) / a0, (1 - cw) / 2 / a0, -2 * cw / a0, (1 - alpha) / a0], k * 5);
    });
    if (reshaped || this.built === null) this.fresh();
    this.frame = new Float64Array(this.channels);
    this.split = new Float64Array(nb * this.channels);
    const coeff = (ms, per, minMs) => 1 - Math.exp(-per / (Math.max(isFinite(ms) ? ms : minMs, minMs) / 1000 * rate));
    this.aAttack = coeff(p.attackMs, 1, 0.05);
    this.aRelease = coeff(p.releaseMs, 1, 0.05);
    this.aMemory = coeff(p.memoryMs, BLOCK, 1);
    this.aSmooth = coeff(p.smoothMs, 1, 0.05);
    this.aFade = coeff(FADE_MS, 1, 1);
    this.aLimRelease = coeff(p.limiterReleaseMs, 1, 0.05);
    const o = Math.pow(10, p.outputDb / 20);
    this.outLin = !p.enabled ? 1 : isFinite(o) ? Math.min(16, Math.max(0, o)) : 1;
    const c = Math.pow(10, p.ceilingDb / 20);
    this.ceiling = isFinite(c) && c > 0.01 ? Math.min(1, c) : 1;
    this.built = p;
  }
}

registerProcessor('maian-punch', PunchProcessor);
''';
