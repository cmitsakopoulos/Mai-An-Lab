/// A stand-in for the `<audio>` element (`/js/pcmaudio.js`), for a web view
/// whose element clicks when it plays through Web Audio (WebKitGTK, the
/// Companion's window on Linux).
///
/// It has the element's properties and events as the player uses them, and
/// gets the song decoded from the computer (`/api/play/pcm`, [PcmFeed]) in
/// pieces of two seconds, which it puts end to end on the audio clock. The
/// next song can be joined on ([join]): it starts on the sample after the
/// last of this one.
const uiPcmAudioJs = r'''
import {post} from '/js/core.js';

/// Whether [ua] is a web view that needs this.
export const needsPcm = ua => /Linux/.test(ua) && /AppleWebKit/.test(ua) && !/Chrom|Android|Edg|OPR/.test(ua);

// Seconds kept ready ahead (a window out of sight gets few turns to add
// more), kept behind for a short way back, and gathered after running dry.
const AHEAD = 20, BEHIND = 10, GATHER = 1, FADE = 0.012;

/// One decoding of [url], from second [at] on. [segs]: its pieces here.
class Feed {
  constructor(url, at, rate, tell) {
    Object.assign(this, {url, rate, tell, first: Math.round(at * rate), segs: [], end: Math.round(at * rate),
      id: null, k: 0, dur: null, done: false, error: null, busy: false, closed: false, known: false});
  }
  /// Fetches until [until] (in samples) is here.
  async fill(until) {
    if (this.busy || this.closed) return;
    this.busy = true;
    try {
      while (!this.closed && !this.done && !this.error && (this.end < until() || !this.known)) {
        if (!this.id) {
          const r = await post('/api/play/pcm', {url: this.url, at: this.end / this.rate, rate: this.rate});
          if (this.closed) { if (r.id) drop(r.id); return; }
          if (!r.id) throw new Error(r.error || 'It couldn\'t be opened');
          this.id = r.id; this.k = 0; this.gain = r.gain || 1;
          if (r.seconds) this.dur = r.seconds;
          this.known = true;
          this.tell(this);
          continue;
        }
        const r = await fetch('/api/play/pcm?' + new URLSearchParams({id: this.id, k: String(this.k)}));
        if (this.closed) return;
        // Left alone too long, as after a long pause: on from here anew.
        if (r.status === 410) { this.id = null; continue; }
        if (!r.ok) throw new Error('The song broke off');
        const x = new Float32Array(await r.arrayBuffer()), n = x.length / 2;
        if (this.closed) return;
        this.k++;
        if (!n) { this.done = true; this.dur = this.end / this.rate; drop(this.id); this.id = null; }
        else {
          const buf = new AudioBuffer({numberOfChannels: 2, length: n, sampleRate: this.rate});
          const l = buf.getChannelData(0), q = buf.getChannelData(1);
          for (let i = 0; i < n; i++) { l[i] = x[2 * i] * this.gain; q[i] = x[2 * i + 1] * this.gain; }
          this.segs.push({pos: this.end, n, buf, node: null});
          this.end += n;
        }
        this.tell(this);
      }
    } catch (e) {
      if (!this.closed) { this.error = e; this.tell(this); }
    } finally { this.busy = false; }
  }
  close() { this.closed = true; if (this.id) drop(this.id); this.id = null; this.segs = []; }
}
const drop = id => { post('/api/play/pcm/close', {id}).catch(() => {}); };

export class PcmAudio extends EventTarget {
  constructor(ctx) {
    super();
    this.ctx = ctx;
    this.output = ctx.createGain();
    this.preload = 'auto';
    this.error = null;
    this.paused = true;
    /// The song set last goes on without a break from the one before.
    this.joined = false;
    /// Where the next [src] starts, so it needn't start twice.
    this.startAt = null;
    this._src = '';
    this._cur = this._next = null;
    // Sample [_pos] of the song sounds at sample [_t] of the clock.
    this._t = 0; this._pos = 0; this._on = false;
    this._ready = 0; this._over = false; this._seeking = false; this._waits = [];
    this._ticks = null;
  }

  // ── The element's face ──
  get src() { return this._src; }
  set src(v) {
    const url = String(v), nx = this._next, was = this._cur;
    this.joined = false;
    this.error = null;
    this._refuse();
    this._src = url;
    if (nx && nx.url === url && !this.startAt) {
      this._next = null;
      const at = this._over ? this._overAt : null;
      if (at != null && nx.segs.some(s => s.node)) {
        // It sounds already.
        this._t = at; this._pos = 0; this.joined = this._on = true;
      } else { this._halt(); this._pos = 0; }
      this._cur = nx;
      this._over = false;
      this._seeking = false;
      if (was) was.close();
      this._ready = nx.known ? 1 : 0;
      if (nx.known) queueMicrotask(() => { if (this._cur === nx) { this._say('loadedmetadata'); this._heard(nx); } });
      this._tick();
      return;
    }
    this._clear();
    const at = this.startAt || 0;
    this.startAt = null;
    if (!url || url.startsWith('data:')) return;
    this._open(url, at);
  }
  getAttribute(n) { return n === 'src' ? this._src || null : null; }
  removeAttribute(n) { if (n === 'src') { this._refuse(); this._clear(); this._src = ''; } }
  load() {}
  get readyState() { return this._ready; }
  get duration() { return this._cur && this._cur.dur || NaN; }
  get ended() { return this._over; }
  get seeking() { return this._seeking; }
  get currentTime() { return this._cur ? this._now() / this.ctx.sampleRate : 0; }
  set currentTime(s) {
    const f = this._cur;
    if (!f) return;
    const to = Math.max(0, Math.round(s * this.ctx.sampleRate));
    if (!this._on && !this._over && to === this._pos) return;
    this._say('seeking');
    this._halt();
    this._over = false;
    this._pos = to;
    if (!f.error && f.segs.length && to >= f.segs[0].pos && to < f.end) {
      this._seeking = true;
      this._heard(f);
    } else {
      // Not known yet: loadedmetadata still comes, as from the element.
      const dur = f.dur, known = this._ready > 0;
      f.close();
      this._open(this._src, to / this.ctx.sampleRate);
      this._cur.dur = dur;
      this._seeking = true;
      this._ready = known ? 1 : 0;
    }
    this._tick();
  }
  play() {
    if (this._src.startsWith('data:')) return this.ctx.resume();
    if (!this._cur) return Promise.reject(new Error('Nothing to play'));
    const was = this.paused;
    this.paused = false;
    if (this.ctx.state === 'suspended') this.ctx.resume();
    if (this._over) this.currentTime = 0;
    if (was) this._say('play');
    if (this._on) { this._say('playing'); return Promise.resolve(); }
    const p = new Promise((ok, no) => this._waits.push({ok, no}));
    this._heard(this._cur);
    if (!this._on && this._ready < 3) this._say('waiting');
    return p;
  }
  pause() {
    if (this.paused) return;
    this.paused = true;
    this._halt();
    this._refuse();
    this._say('pause');
  }

  /// [url] follows this song without a break; null: nothing does.
  join(url) {
    const nx = this._next;
    if ((nx ? nx.url : null) === url) return;
    if (nx) { this._silence(nx); nx.close(); this._next = null; }
    if (url && this._cur) { this._next = new Feed(url, 0, this.ctx.sampleRate, f => this._heard(f)); this._tick(); }
  }

  // ── Within ──
  _say(name) { this.dispatchEvent(new Event(name)); }
  _refuse() { const w = this._waits; this._waits = []; for (const x of w) x.no(new Error('Something else came')); }
  _clock() { return Math.ceil(this.ctx.currentTime * this.ctx.sampleRate); }
  _now() {
    if (!this._on) return this._pos;
    const at = this._pos + this.ctx.currentTime * this.ctx.sampleRate - this._t;
    return Math.max(this._pos, Math.min(at, this._cur.end));
  }
  _open(url, at) {
    const f = this._cur = new Feed(url, at, this.ctx.sampleRate, x => this._heard(x));
    this._pos = f.first;
    this._over = false;
    this._ready = 0;
    this._tick();
  }
  _clear() {
    this._halt();
    for (const f of [this._cur, this._next]) if (f) f.close();
    this._cur = this._next = null;
    this._ready = 0; this._over = this._seeking = false; this._pos = 0;
  }
  _silence(f) { for (const s of f.segs) if (s.node) { s.node.onended = null; try { s.node.stop(); } catch (_) {} s.node.disconnect(); s.node = null; } }

  /// Stops the sound where it is, faded over a few samples so it doesn't click.
  _halt() {
    if (!this._on) return;
    const c = this.ctx, g = this.output.gain, t = c.currentTime;
    this._pos = Math.round(this._now());
    this._on = false;
    g.cancelScheduledValues(t);
    g.setValueAtTime(1, t);
    g.linearRampToValueAtTime(0, t + FADE);
    for (const f of [this._cur, this._next]) for (const s of f ? f.segs : []) if (s.node) {
      s.node.onended = null;
      try { s.node.stop(t + FADE); } catch (_) {}
      s.node = null;
    }
    this._quiet = t + FADE;
  }

  /// Starts at [_pos].
  _start() {
    const rate = this.ctx.sampleRate, g = this.output.gain;
    this._t = Math.ceil(Math.max(this.ctx.currentTime + 0.03, (this._quiet || 0) + 0.003) * rate);
    this._on = true;
    const t = this._t / rate;
    // A fade of what was here before ends first.
    const free = Math.max(this._quiet || 0, this.ctx.currentTime) + 0.001;
    g.cancelScheduledValues(free);
    g.setValueAtTime(this._pos ? 0 : 1, free);
    if (this._pos) { g.setValueAtTime(0, t); g.linearRampToValueAtTime(1, t + 0.005); }
    this._place();
    this._say('playing');
    const w = this._waits; this._waits = [];
    for (const x of w) x.ok();
  }

  /// Puts what is here on the clock, the next song's after the last of this.
  _place() {
    if (!this._on) return;
    const rate = this.ctx.sampleRate, now = this._clock();
    const put = (f, zero) => {
      for (const s of f.segs) {
        const at = zero + s.pos;
        if (s.node || at + s.n <= now || zero + s.pos + s.n <= this._t) continue;
        const from = Math.max(at, this._t, now);
        const node = this.ctx.createBufferSource();
        node.buffer = s.buf;
        node.connect(this.output);
        node.start(from / rate, (from - at) / rate);
        node.onended = () => this._tick();
        s.node = node;
      }
    };
    const zero = this._t - this._pos, f = this._cur;
    put(f, zero);
    if (f.done && this._next) put(this._next, zero + f.end);
  }

  /// A feed has more, knows its length, ended or broke.
  _heard(f) {
    if (f === this._next) {
      if (f.error) { f.close(); this._next = null; return; } // Opened anew when its turn comes.
      this._tick();
      return;
    }
    if (f !== this._cur) return;
    if (f.known && this._ready < 1) { this._ready = 1; this._say('loadedmetadata'); if (f !== this._cur) return; }
    this._tick();
  }

  /// Looks at everything: called by the clock, the pieces and their ends.
  _tick() {
    const f = this._cur, rate = this.ctx.sampleRate;
    if (!f) { clearInterval(this._ticks); this._ticks = null; return; }
    if (!this._ticks) this._ticks = setInterval(() => this._tick(), 250);
    const here = this._now(), left = f.end - here;
    // The last of it sounded.
    if (this._on && f.done && this.ctx.currentTime * rate >= this._t - this._pos + f.end) {
      this._overAt = this._t - this._pos + f.end;
      this._pos = f.end; this._on = false; this._over = true;
      const nx = this._next;
      this._say('ended');
      // Nobody went on to the next one: it doesn't sound either.
      if (this._cur === f && this._over) { if (nx) this._silence(nx); this.paused = true; }
      return;
    }
    if (this._over) return;
    // Past what there is, and no more comes: the last sample.
    if (!this._on && f.done && here >= f.end && !this.paused && f.known) {
      this._seeking = false; this._over = true; this._overAt = null; this.paused = true; this._refuse(); this._say('ended');
      return;
    }
    if (f.error && left < 1) {
      const e = f.error;
      f.error = null;
      this.error = e; this._halt(); this._refuse(); this._say('error');
      return;
    }
    // Ran dry: it waits for a second of it, then goes on.
    if (this._on && !f.done && left <= 0) { this._halt(); this._pos = f.end; this._ready = 2; this._say('waiting'); }
    const enough = f.done ? left > 0 : left >= GATHER * rate;
    if (enough && this._ready < 4) this._ready = 4;
    if (enough && this._seeking) { this._seeking = false; this._say('seeked'); if (f !== this._cur) return; }
    if (!this._on && !this.paused && enough) this._start();
    this._place();
    if (this._on) this._say('timeupdate');
    if (f !== this._cur) return;
    while (f.segs.length && f.segs[0].pos + f.segs[0].n < here - BEHIND * rate) f.segs.shift();
    f.fill(() => this._now() + AHEAD * rate);
    const nx = this._next;
    if (nx && f.done) nx.fill(() => AHEAD * rate - Math.max(0, f.end - this._now()));
  }
}
''';
