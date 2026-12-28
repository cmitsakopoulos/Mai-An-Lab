// The Companion's page without a browser, for agree_live_test.dart: the
// page's own player scripts, as the running Companion serves them, over a
// document that takes anything and an <audio> that plays silence on time.
// Usage: node page.mjs <port> <folder>. Reads {id, js} lines, runs each,
// answers {id, ok} or {id, error}.
import {mkdirSync, writeFileSync} from 'node:fs';
import {dirname, join} from 'node:path';
import {createInterface} from 'node:readline';
import {pathToFileURL} from 'node:url';

const [port, folder] = process.argv.slice(2);
const base = 'http://127.0.0.1:' + port;

// ── The document: whatever is asked of it is there, and empty ──
function thing() {
  const own = {dataset: {}, hidden: false, textContent: ''};
  return new Proxy(function () {}, {
    get(_, k) {
      if (k in own) return own[k];
      if (k === Symbol.iterator) return function* () {};
      if (k === Symbol.toPrimitive) return () => '';
      if (k === 'then') return undefined;
      if (k === 'length' || k === 'offsetHeight' || k === 'clientHeight') return 0;
      return own[k] = thing();
    },
    set(_, k, v) { own[k] = v; return true; },
    has: () => true,
    apply: () => thing(),
  });
}
const byId = new Map();
const node = thing();
const doc = {
  getElementById(id) { if (!byId.has(id)) byId.set(id, thing()); return byId.get(id); },
  querySelector: () => null,
  querySelectorAll: () => [],
  createElement: () => Object.assign(thing(), {canPlayType: () => 'probably'}),
  createElementNS: () => thing(),
  createTextNode: () => thing(),
  addEventListener() {}, removeEventListener() {},
  body: node, documentElement: thing(), head: thing(), hidden: false, activeElement: null,
};
const store = new Map();
const def = (k, v) => Object.defineProperty(globalThis, k, {value: v, configurable: true, writable: true});
def('document', doc);
def('window', globalThis);
def('location', {hash: '#home', href: base, origin: base, replace() {}});
def('addEventListener', () => {});
def('localStorage', {getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, String(v)), removeItem: k => store.delete(k)});
def('requestAnimationFrame', fn => setTimeout(fn, 16));
def('cancelAnimationFrame', clearTimeout);
def('matchMedia', () => ({matches: false, addEventListener() {}}));
def('Image', class {});
def('getComputedStyle', () => thing());

// ── Sound that isn't: it plays by the clock ──
const LENGTH = 200;
def('Audio', class {
  #src = ''; #at = 0; #since = null; #on = new Map();
  readyState = 0; duration = NaN;
  addEventListener(e, fn) { this.#on.set(e, [...(this.#on.get(e) || []), fn]); }
  #tell(e) { queueMicrotask(() => { for (const fn of this.#on.get(e) || []) fn({}); }); }
  get src() { return this.#src; }
  set src(v) {
    this.#stand(0); this.#src = v; this.readyState = 0; this.duration = NaN;
    if (!v.startsWith('data:')) setTimeout(() => {
      if (this.#src !== v) return;
      this.readyState = 4; this.duration = LENGTH; this.#tell('loadedmetadata');
    }, 5);
  }
  #stand(at) { this.#at = at; this.#since = null; }
  getAttribute() { return this.#src; }
  removeAttribute() { this.src = ''; }
  load() {}
  get paused() { return this.#since === null; }
  get currentTime() { return Math.min(LENGTH, this.#at + (this.#since === null ? 0 : (performance.now() - this.#since) / 1000)); }
  set currentTime(v) { this.#at = v; if (this.#since !== null) this.#since = performance.now(); this.#tell('seeked'); }
  play() { if (this.#since === null) { this.#since = performance.now(); this.#tell('play'); this.#tell('playing'); } return Promise.resolve(); }
  pause() { if (this.#since !== null) { this.#stand(this.currentTime); this.#tell('pause'); } }
  /// The song reached its end by itself.
  finish() { this.#stand(LENGTH); this.#tell('ended'); }
});
let audio = null;
const Real = globalThis.Audio;
def('Audio', class extends Real { constructor() { super(); audio = this; } });

// ── The Companion ──
const said = [];
/// What goes between the page and the phone, for a failed test to show.
const trace = (what, x) => process.stdout.write(`${Date.now() % 1e6} page ${what} ${JSON.stringify(x, (k, v) => k === 'art' || k === 'can' ? undefined : Array.isArray(v) && v.length > 6 ? [...v.slice(0, 6), v.length] : v)}\n`);
const real = globalThis.fetch;
def('fetch', async (path, opts) => {
  // The songs themselves aren't sent: each is there at once.
  if (path === '/api/play/prepare') return new Response(JSON.stringify({url: '/sound'}));
  if (path === '/api/play/now') {
    const {now, queue, refused} = JSON.parse(opts.body);
    trace('tells', {title: now?.title, playing: now?.playing, pos: now && Math.round(now.pos), q: now?.q, refused, queue: queue && {on: queue.on, handed: queue.handed, play: queue.play, rows: queue.rows.map(r => r.title)}});
  }
  if (path === '/api/rpc/call') trace('asks', JSON.parse(opts.body));
  if (path === '/api/notify') said.push(JSON.parse(opts.body).body);
  return real(new URL(path, base), opts);
});
def('EventSource', class {
  constructor(path) { this.on = new Map(); this.stop = new AbortController(); this.#run(path); }
  addEventListener(e, fn) { this.on.set(e, fn); }
  close() { this.stop.abort(); }
  async #run(path) {
    try {
      const r = await real(new URL(path, base), {signal: this.stop.signal});
      let text = '';
      const read = new TextDecoder();
      for await (const part of r.body) {
        text += read.decode(part, {stream: true});
        for (let at; (at = text.indexOf('\n\n')) >= 0; text = text.slice(at + 2)) {
          let name = 'message';
          const data = [];
          for (const l of text.slice(0, at).split('\n')) {
            if (l.startsWith('event:')) name = l.slice(6).trim();
            if (l.startsWith('data:')) data.push(l.slice(5).trim());
          }
          if (!data.length) continue;
          const e = {data: data.join('\n')};
          if (name === 'message') this.onmessage?.(e); else this.on.get(name)?.(e);
        }
      }
    } catch (_) {}
    if (!this.stop.signal.aborted) this.onerror?.();
  }
});

// ── The page's own scripts ──
const have = new Map();
async function bring(path) {
  if (have.has(path)) return;
  have.set(path, true);
  const src = await (await real(new URL(path, base))).text();
  const file = join(folder, path);
  mkdirSync(dirname(file), {recursive: true});
  const uses = [];
  writeFileSync(file, src.replace(/(from\s+|import\s*\(?\s*)'(\/js\/[^']+)'/g, (_, a, p) => { uses.push(p); return a + JSON.stringify(pathToFileURL(join(folder, p)).href); }));
  await Promise.all(uses.map(bring));
}
writeFileSync(join(folder, 'package.json'), '{"type":"module"}');
await bring('/js/player.js');
const load = p => import(pathToFileURL(join(folder, p)).href);
const [{app}, {liveClient}, rpc, player, mac] = await Promise.all(['/js/state.js', '/js/core.js', '/js/rpc.js', '/js/player.js', '/js/macplayer.js'].map(load));

// What /js/app.js does with each state and command, as far as it plays.
const draw = s => {
  app.S = s;
  app.live = liveClient(s);
  player.renderMini(s);
};
mac.onMacChange(() => app.S && draw(app.S));
app.events = rpc.createEventStream({onState: draw, onPlayer: cmd => { trace('hears', cmd); return mac.fromPhone(cmd); }});
app.events.start();

/// What the page shows: who plays, what, and what comes next.
const shows = async () => {
  const here = player.isMac(), n = here ? mac.macNow() : app.S && app.S.now;
  const q = here ? mac.macQueue() : await (await real(new URL('/api/now/queue', base))).json();
  const fork = here ? mac.macFork() : rpc.rpcCan(app.S, 'player.fork') ? await rpc.rpcCall('player.fork') : null;
  return {
    here, path: n?.path ?? null, uid: n?.uid ?? null, playing: !!n?.playing, title: n?.title ?? null,
    // As the seek bar does: on from the last word of it.
    pos: n ? n.pos + (here || !n.playing ? 0 : n.age || 0) : null,
    shuffle: !!n?.shuffle, repeat: n?.repeat ?? null,
    next: (q.rows || []).slice(1).map(r => r.title), on: fork?.on ?? null,
    home: (fork?.home || []).map(s => s.title), left: fork?.left?.label ?? null,
  };
};
const finish = () => audio.finish();

const Async = (async () => {}).constructor;
createInterface({input: process.stdin}).on('line', async line => {
  const {id, js} = JSON.parse(line);
  let out;
  try {
    out = {id, ok: await new Async('app', 'player', 'mac', 'rpc', 'shows', 'finish', 'said', js)(app, player, mac, rpc, shows, finish, said) ?? null};
  } catch (e) { out = {id, error: String((e && e.stack) || e)}; }
  process.stdout.write('@' + JSON.stringify(out) + '\n');
}).on('close', () => process.exit(0));
process.stdout.write('@{"id":0,"ok":true}\n');
