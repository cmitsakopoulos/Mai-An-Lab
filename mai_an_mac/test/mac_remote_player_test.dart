import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/ui/mac_player.dart';
import '../src/ui/player.dart';

// Run the shipped browser module with controllable catalogue responses.
const fixture = r'''
import assert from 'node:assert/strict';
globalThis.app = {S: {role: 'companion'}};
globalThis.localStorage = {getItem: () => null, setItem() {}};
globalThis.window = {};
globalThis.document = {createElement: () => ({canPlayType: () => 'probably'})};
globalThis.Audio = class {
  src = ''; paused = true; currentTime = 0;
  addEventListener() {}
  getAttribute() { return this.src; }
  removeAttribute() { this.src = ''; }
  load() {}
  play() { this.paused = false; return Promise.resolve(); }
  pause() { this.paused = true; }
};
globalThis.rpcCan = () => false;
globalThis.notify = () => {};
globalThis.coverKey = async () => null;
globalThis.setInterval = () => 1;
globalThis.get = async () => ({});
const pending = new Map(), reports = [];
globalThis.post = async (path, body) => {
  if (path === '/api/play/resolve') {
    await new Promise(done => pending.set(body.refs[0], done));
    return {_ok: true, items: body.refs.map(ref => ({ref, uid:'shared-id', url: '/' + ref, title: ref}))};
  }
  if (path === '/api/play/now') reports.push(body.now?.path ?? null);
  return {_ok: true};
};
const player = await import('data:text/javascript,' + encodeURIComponent(SRC));
const hand = (...paths) => player.fromPhone({op: 'play_paths', paths});
''';

void main() {
  final src = uiMacPlayerJs.replaceAll(
    RegExp('^import .*', multiLine: true),
    '',
  );
  void check(String name, String scenario) {
    test(name, () async {
      final ProcessResult result;
      try {
        result = await Process.run('node', [
          '--input-type=module',
          '-e',
          'const SRC = ${jsonEncode(src)};\n$fixture\n$scenario\nprocess.exit(0);',
        ]);
      } on ProcessException {
        return markTestSkipped('node not installed');
      }
      expect(result.exitCode, 0, reason: result.stderr.toString());
    });
  }

  // Exercise the shipping output picker together with the real page player.
  final picker = uiPlayerJs
      .substring(
        uiPlayerJs.indexOf('let switching ='),
        uiPlayerJs.indexOf('function miniPlaying('),
      )
      .replaceFirst('export ', '');
  check(
    'the Mac keeps playing until the phone accepts the exact song',
    picker +
        r'''
const {macTakeOver,stopMac} = player;
let output = 'mac', resolve, reject, delivery;
const isMac = () => output === 'mac';
const setOutput = to => {output = to;};
const shown = [], renderMini = () => { shown.push(moving); }, renderQueue = () => {};
globalThis.rpcCan = (_,method) => method.startsWith('queue.');
const rpcCall = (op, p) => {
  delivery = {op,p};
  return new Promise((yes,no) => {resolve = yes; reject = no;});
};
const playing = hand('song:17','b');
pending.get('song:17')();
await playing;
const denied = switchOutput('phone');
await new Promise(done => setTimeout(done, 20)); // The phone hears of the queue first.
assert.equal(delivery.op, 'queue.take_over');
assert.deepEqual(delivery.p.paths,['song:shared-id','b']);
assert.equal(player.macNow().path, 'song:17');
assert.deepEqual(shown, ['phone']); // Plays on names where it goes.
reject(new Error('phone asleep'));
await denied;
assert.equal(output,'mac');
assert.equal(shown.at(-1), null); // And goes back.
assert.equal(player.macNow().path, 'song:17');
const ok = switchOutput('phone');
await new Promise(done => setTimeout(done, 20));
assert.equal(output,'mac');
resolve({});
await ok;
assert.equal(output,'phone');
assert.equal(player.macNow(),null);
app.S.now = {path:'b'};
app.S.live = {up:true};
const back = switchOutput('mac');
assert.equal(delivery.op,'queue.hand_over');
assert.equal(delivery.p.path,'b');
resolve({});
await new Promise(done => setTimeout(done, 20));
assert.equal(moving, 'mac'); // Until the songs are here.
output = 'mac';
await back;
assert.equal(moving, null);
''',
  );

  // The quality button and the line over the seek bar (5.3).
  final making = uiPlayerJs.substring(
    uiPlayerJs.indexOf('function paintMaking('),
    uiPlayerJs.indexOf('let switching ='),
  );
  check(
    'the quality button shows a copy being made; words are for trouble and '
    'long waits',
    making +
        r'''
const node = () => {
  const on = new Set();
  return {hidden: true, textContent: '', on, classList: {
    add: c => on.add(c), remove: c => on.delete(c), contains: c => on.has(c),
    toggle: (c, v) => v ? on.add(c) : on.delete(c),
  }};
};
const ids = {miniSay: node(), miniSayT: node(), miniGo: node()}, qb = node(), live = node();
globalThis.$ = id => ids[id];
globalThis.document.querySelector = () => live;
globalThis.fromSays = () => 'Streamed from Studio';
let closed = 0;
globalThis.closeMenu = () => { closed++; };
menuSong = 'a';
const later = [];
let clock = 1000;
globalThis.performance = {now: () => clock};
globalThis.setTimeout = (f, ms) => { later.push([f, ms]); return later.length; };
globalThis.clearTimeout = () => {};
const n = {path: 'a', mac: true, optimised: false};
paintMaking(qb, n, true, true, 'ORIGINAL');
assert.deepEqual([...qb.on], ['making']);
paintMaking(qb, {...n, optimised: true}, false, false, 'OPTIMISED');
assert.deepEqual([...qb.on], ['made']); // Its new name comes in.
later.pop()[0]();
assert.deepEqual([...qb.on], []);
paintMaking(qb, n, false, false, 'ORIGINAL'); // Back to the original.
assert.deepEqual([...qb.on], ['made']);
later.pop()[0]();
paintMaking(qb, n, true, true, 'ORIGINAL');
paintMaking(qb, n, false, true, 'ORIGINAL'); // The original after all: no new name.
assert.deepEqual([...qb.on], ['waits']);
paintMaking(qb, n, true, true, 'ORIGINAL');
paintMaking(qb, {...n, path: 'b', optimised: true}, false, false, 'OPTIMISED'); // Another song.
assert.deepEqual([...qb.on], []);

const wait = {...n, stream: {stage: 'waking', words: 'Waking Pixel…'}};
paintSay(wait);
assert.equal(ids.miniSay.hidden, true);
assert.equal(live.textContent, 'Waking Pixel…'); // The open menu says it.
assert.equal(later.pop()[1], 5000);
clock += 5001;
paintSay(wait);
assert.equal(ids.miniSay.hidden, false);
paintSay(n);
assert.equal(ids.miniSay.hidden, true);
assert.equal(live.textContent, 'Streamed from Studio');
paintSay({...n, stream: {stage: 'playing', words: 'Weak', trouble: true, easier: true}});
assert.equal(later.pop()[1], 500);
assert.equal(ids.miniGo.hidden, false);
assert.equal(closed, 0);
paintSay({...n, path: 'b'}); // The next song: its menu goes.
assert.equal(closed, 1);
''',
  );

  // The shipping choice between this computer and the phone.
  final where = uiPlayerJs
      .substring(
        uiPlayerJs.indexOf('const phoneCan ='),
        uiPlayerJs.indexOf('export function renderMini('),
      )
      .replaceAll('export ', '');
  check(
    'the phone\'s song shows while this computer is chosen but silent',
    where +
        r'''
const {MAC_OPS, macActive, stopMac, setOutput, chosenOutput, onServer} = player;
let kept = 'mac';
globalThis.localStorage = {getItem: () => kept, setItem: (_, v) => {kept = v;}};
const linked = () => true;
app.S = {role: 'companion', can: ['play_paths', 'toggle']};
assert.equal(isMac(), true); // Nothing anywhere: this computer, as chosen.
app.S.live = {up: true};
app.S.now = {path: '/phone.flac'};
assert.equal(isMac(), false);
assert.equal(canDo('toggle'), true);
assert.equal(playsHere(), true); // The next song still plays here.
const playing = hand('a');
pending.get('a')();
await playing;
assert.equal(isMac(), true);
stopMac();
assert.equal(isMac(), false);
app.S.live.up = false; // The phone left: nothing of it to show.
assert.equal(isMac(), true);
setOutput('phone');
assert.equal(isMac(), false);
assert.equal(playsHere(), false);
''',
  );

  // Songs streamed from the phone, each prepared when the test says so.
  const streamed = r'''
const asks = new Map(), dropped = [], said = [], sounds = [];
globalThis.notify = m => said.push(m);
globalThis.nTracks = n => n + ' tracks';
globalThis.post = async (path, body) => {
  if (path === '/api/play/resolve') return {_ok: true, items: body.refs.map(ref => ({ref, uid: 'u-' + ref, title: ref, dur: 200, stream: true, from: 'phone', label: 'FLAC 16/44.1', format: 'flac'}))};
  if (path === '/api/play/prepare') return new Promise(done => asks.set(body.ref, r => { asks.delete(body.ref); done({_ok: true, ...r}); }));
  if (path === '/api/play/drop') dropped.push(...body.refs);
  return {_ok: true};
};
const made = [];
globalThis.Audio = class {
  _src = ''; paused = true; currentTime = 0; duration = NaN; readyState = 0; on = {};
  constructor() { made.push(this); }
  get src() { return this._src; }
  set src(v) { this._src = v; this.currentTime = 0; this.duration = NaN; this.readyState = 0; }
  addEventListener(e, fn) { this.on[e] = fn; }
  fire(e) { this.on[e]?.(); }
  getAttribute() { return this._src; }
  removeAttribute() { this.src = ''; }
  load() {}
  play() { this.paused = false; if (!this._src.startsWith('data:')) { sounds.push(this._src); this.readyState = 4; this.duration = 200; this.fire('loadedmetadata'); } return Promise.resolve(); }
  pause() { this.paused = true; }
};
const settle = () => new Promise(done => setTimeout(done, 5));
const {macPlay, macCmd, macNow} = player;
''';

  check(
    'a song still coming shows itself, not the one before; Play, Pause and '
    'seeking are for it',
    streamed +
        r'''
await macPlay(['a', 'b']);
await settle();
asks.get('a')({url: '/a', format: 'aac', lossless: false, label: 'AAC 320'});
await settle();
const audio = made[0];
assert.deepEqual(sounds, ['/a']);
assert.equal(macNow().label, 'AAC 320'); // What comes, not the file.
assert.equal(macNow().uid, 'u-a');
audio.currentTime = 100;
macCmd('next');
assert.equal(macNow().title, 'b');
assert.equal(macNow().pos, 0);
assert.equal(macNow().loading, true);
assert.equal(macNow().playing, true);
macCmd('toggle');
assert.equal(macNow().playing, false);
macCmd('toggle');
assert.equal(audio.src.startsWith('data:'), true);
assert.deepEqual(sounds, ['/a']); // The song before stays silent.
macCmd('seek', {ms: 30000});
assert.equal(macNow().pos, 30000);
asks.get('b')({url: '/b'});
await settle();
assert.deepEqual(sounds, ['/a', '/b']);
assert.equal(audio.currentTime, 30);
audio.readyState = 2; // It waits for more: its time stands still.
assert.equal(macNow().loading, true);
''',
  );

  check(
    'what a streamed song waits for, and what is here of it (5.3)',
    streamed +
        r'''
const paths = [];
let status = {stage: 'waking', words: 'Waking Pixel…'};
globalThis.get = async p => { paths.push(p); return status; };
const later = ms => new Promise(done => setTimeout(done, ms));
await macPlay(['a']);
await later(200);
assert.equal(macNow().stream.words, 'Waking Pixel…');
assert.match(paths[0], /ref=a&at=0&waiting=1/);
asks.get('a')({url: '/a', label: 'Opus 256', optimised: true});
status = {stage: 'playing', until: 0.4};
await later(900);
assert.equal(macNow().stream.until, 0.4);
assert.equal(macNow().stream.words, undefined);
assert.equal(macNow().optimised, true);
status = {stage: 'playing', until: 1}; // All here: not asked again.
await later(1100);
const n = paths.length;
await later(1100);
assert.equal(paths.length, n);
player.stopMac();
assert.equal(macNow(), null);
''',
  );

  check(
    'another quality: the song plays on until the new stream is ready, and '
    'the next one is asked for again',
    streamed +
        r'''
const {macReplan, macCopy, stopMac} = player;
const wait = ms => new Promise(done => setTimeout(done, ms));
await macPlay(['a', 'b']);
await settle();
asks.get('a')({url: '/a.flac', label: 'FLAC 16/44.1'});
await settle();
asks.get('b')({url: '/b.flac', label: 'FLAC 16/44.1'}); // Opened ahead.
await settle();
const audio = made[0];
audio.currentTime = 40;
const turned = macReplan();
await settle();
assert.deepEqual(dropped, ['b']);
assert.equal(macNow().turning, true);
assert.equal(asks.has('b'), false); // The one playing first.
asks.get('a')({url: '/a.opus', label: 'Opus 256', optimised: true});
await settle();
const next = made[1];
assert.equal(next.src, '/a.opus');
assert.equal(next.muted, true);
next.readyState = 1; next.buffered = {length: 0};
await wait(150);
assert.equal(next.currentTime, 40);
next.readyState = 4;
await wait(150);
assert.equal(audio.src, '/a.flac'); // Still the one heard.
assert.equal(macNow().label, 'FLAC 16/44.1');
audio.currentTime = 40.3;
next.buffered = {length: 1, start: () => 39, end: () => 45};
assert.equal(await turned, true);
assert.equal(audio.src, '/a.opus');
assert.equal(audio.currentTime, 40.3);
assert.equal(audio.paused, false);
assert.equal(macNow().label, 'Opus 256');
assert.equal(macNow().turning, false);
assert.equal(next.src, '');
player.macCmd('next'); // The next one, in the new quality.
await settle();
asks.get('b')({url: '/b.opus', label: 'Opus 256', optimised: true});
await settle();
assert.equal(audio.src, '/b.opus');

// Picked twice: only the last counts.
const first = macReplan(), late = asks.get('b');
const second = macReplan(), newer = asks.get('b');
late({url: '/b.old'});
assert.equal(await first, false);
audio.paused = true; // Nothing to keep going: at once.
newer({url: '/b.flac'});
assert.equal(await second, true);
assert.equal(audio.src, '/b.flac');
assert.equal(audio.paused, true);

// It stands still for want of more: the old stream goes first.
audio.fire('loadedmetadata');
audio.paused = false; audio.readyState = 2; audio.currentTime = 12;
dropped.length = 0;
await macReplan();
assert.deepEqual(dropped, ['b']);
assert.equal(macNow().loading, true);
assert.equal(macNow().pos, 12000);
await settle();
asks.get('b')({url: '/b.opus'});
await settle();
assert.equal(audio.src, '/b.opus');
assert.equal(audio.currentTime, 12);

// The listener moved on: nothing of it is left behind.
const gone = macReplan();
stopMac();
asks.get('b')({url: '/late'});
assert.equal(await gone, false);
assert.equal(audio.src, '');
''',
  );

  check(
    'the phone picks the quality, or a copy, of the song playing here',
    streamed +
        r'''
const {fromPhone, stopMac} = player;
await macPlay(['a', 'b']);
await settle();
asks.get('a')({url: '/a.flac', label: 'FLAC 16/44.1'});
await settle();
const audio = made[0];
audio.paused = true; // Changes over at once.
const turned = fromPhone({op: 'quality'});
await settle();
assert.equal(macNow().turning, true);
asks.get('a')({url: '/a.opus', label: 'Opus 256', optimised: true});
await turned;
assert.equal(audio.src, '/a.opus');
assert.equal(macNow().optimised, true);
assert.deepEqual(macNow().can.includes('flac'), true);
const copy = {loc: 'nas', path: '/b.mp3', kind: 'folder', device_name: 'NAS', here: false, format: 'mp3', title: 'MP3 320'};
await fromPhone({op: 'copy', ref: 'gone', copy}); // Another song plays by now.
assert.equal(asks.has('a'), false);
const copied = fromPhone({op: 'copy', ref: 'a', copy});
await settle();
asks.get('a')({url: '/b.mp3'});
await copied;
assert.equal(audio.src, '/b.mp3');
assert.equal(macNow().chosen, true);
assert.equal(macNow().holder, 'NAS');
stopMac();
await fromPhone({op: 'quality'}); // Nothing plays: nothing to do.
await fromPhone({op: 'copy', copy});
assert.equal(asks.has('a'), false);
''',
  );

  check(
    'the queue goes on after a song that can\'t come, three at most',
    streamed +
        r'''
await macPlay(['a', 'b', 'c', 'd', 'e']);
await settle();
asks.get('a')({error: 'No device could send it'});
await settle();
assert.equal(macNow().title, 'b');
asks.get('b')({url: '/b'});
await settle();
assert.deepEqual(sounds, ['/b']);
macCmd('next');
for (const s of ['c', 'd', 'e']) {
  await settle();
  asks.get(s)({error: 'No device could send it'});
  await settle();
}
assert.equal(macNow().title, 'e');
assert.equal(macNow().playing, false);
assert.equal(said.filter(m => m.includes('couldn\'t be streamed')).length, 4);
macCmd('play'); // Asked for again.
await settle();
asks.get('e')({url: '/e'});
await settle();
assert.equal(sounds.at(-1), '/e');
''',
  );

  check(
    'the phone\'s own setting saying no stops there',
    streamed +
        r'''
await macPlay(['a', 'b']);
await settle();
asks.get('a')({error: 'Only on Wi-Fi', refused: true});
await settle();
assert.equal(macNow().title, 'a');
assert.equal(macNow().playing, false);
assert.equal(asks.size, 0);
''',
  );

  check(
    'songs skipped are called off, quietly; the next is asked for when the '
    'queue changes',
    streamed +
        r'''
await macPlay(['a', 'b', 'c', 'd']);
await settle();
const late = asks.get('a');
macCmd('next'); macCmd('next');
await settle();
assert.deepEqual(dropped, ['a', 'b']);
late({error: 'Skipped', dropped: true});
await settle();
assert.equal(macNow().title, 'c');
assert.equal(macNow().loading, true);
assert.deepEqual(said.filter(m => m.includes('streamed')), []);
asks.get('c')({url: '/c'});
await settle();
assert.equal(asks.has('d'), true);
macCmd('remove', {index: 3});
await player.macEnqueue('queue_next', ['x']);
await settle();
assert.equal(asks.has('x'), true);
assert.deepEqual(dropped, ['a', 'b', 'd']);
''',
  );

  check(
    'a stream this computer no longer keeps is opened again, once',
    streamed +
        r'''
await macPlay(['a']);
await settle();
asks.get('a')({url: '/a'});
await settle();
const audio = made[0];
audio.currentTime = 42;
audio.fire('error');
await settle();
asks.get('a')({url: '/a2'});
await settle();
assert.equal(sounds.at(-1), '/a2');
assert.equal(audio.currentTime, 42);
''',
  );

  check('a newer selection wins when the previous lookup finishes later', r'''
const first = hand('a');
const second = hand('b');
pending.get('b')();
await second;
pending.get('a')();
await first;
assert.equal(player.macNow().path, 'b');
''');
  check('Next received during handover moves the new queue and reports it', r'''
const first = hand('a', 'b');
const next = player.fromPhone({op: 'next'});
pending.get('a')();
await Promise.all([first, next]);
assert.equal(player.macNow().path, 'b');
assert.equal(reports.at(-1), 'b');
''');
  check('taking playback back cancels an unresolved handover', r'''
const first = hand('a');
const stop = player.fromPhone({op: 'stop'});
pending.get('a')();
await Promise.all([first, stop]);
assert.equal(player.macNow(), null);
''');
  check('another route waits for the song, and leads back', r'''
globalThis.post = async (path, body) => path === '/api/play/resolve'
  ? {_ok: true, items: body.refs.map(ref => ({ref, url: '/' + ref, title: ref}))}
  : {_ok: true};
const {macPlay, macRoute, macRouteBack, macQueue, macNow, macCmd, macEnqueue} = player;
globalThis.nTracks = n => n + ' tracks';
const paths = () => macQueue().rows.map(r => r.path).join();
await macPlay(['a', 'b', 'c', 'd']);
const now = macNow().path;
assert.equal(await macRoute(['r1', 'r2', 'r3'], 'other'), false);
assert.equal(paths(), 'a,b,c,d');
assert.equal(await macRoute(['r1', 'r2', 'r3'], 'a'), true);
assert.equal(macNow().path, now);
assert.equal(macNow().onRoute, true);
assert.equal(paths(), 'a,r1,r2,r3');
assert.equal(macRouteBack(), true);
assert.equal(paths(), 'a,b,c,d');
assert.equal(macNow().onRoute, false);
assert.equal(macRouteBack(), false);

// Turning twice, a song added, one of the old ones heard on the way.
await macRoute(['b', 'r2'], 'a');
await macCmd('next');
await macEnqueue('queue_next', ['mine']);
await macRoute(['z1'], 'b');
assert.equal(paths(), 'b,z1');
macRouteBack();
assert.equal(paths(), 'b,mine,c,d');

// Another choice forgets the way back.
await macRoute(['r1'], 'b');
await macPlay(['x', 'y']);
assert.equal(macNow().onRoute, false);
''');
  check('it remembers the own queue and the route left, as the phone does', r'''
globalThis.post = async (path, body) => path === '/api/play/resolve'
  ? {_ok: true, items: body.refs.map(ref => ({ref, url: '/' + ref, title: ref}))}
  : {_ok: true};
globalThis.nTracks = n => n + ' tracks';
const {macPlay, macRoute, macRouteBack, macQueue, macCmd, macEnqueue, macFork} = player;
const of = songs => songs && songs.map(x => x.path).join();
await macPlay(['a', 'b', 'c', 'd', 'e']);
assert.deepEqual(macFork(), {turns: 0});
assert.equal(macQueue().turns, 0);
await macRoute(['j1', 'j2'], 'a', 'Jazz');
let f = macFork();
assert.equal(macQueue().turns, 1);
assert.equal(f.on, 'Jazz');
assert.equal(of(f.home), 'b,c,d');
assert.equal(f.left, undefined);

// Songs added on the way come first on the way home.
await macEnqueue('queue_next', ['mine']);
assert.equal(of(macFork().home), 'mine,b,c');

// Straight onto another route: the queue is kept, and so is the one left.
await macRoute(['k1'], 'a', 'Calmer');
f = macFork();
assert.equal(f.on, 'Calmer');
assert.equal(f.left.label, 'Jazz');
assert.equal(of(f.left.songs), 'j1,j2');
assert.equal(of(f.home), 'mine,b,c');

macRouteBack();
f = macFork();
assert.equal(f.turns, 3);
assert.equal(f.on, undefined);
assert.equal(f.left.label, 'Calmer');
assert.equal(of(f.left.songs), 'k1');

// Something else is played: the route is forgotten.
await macPlay(['x', 'y']);
assert.equal(macFork().left, undefined);
''');

  check('a queue from the phone brings its way back', r'''
let broken = false;
globalThis.post = async (path, body) => {
  if (path !== '/api/play/resolve') return {_ok: true};
  if (broken && body.refs[0] === 'b') return {_ok: false, error: 'busy'};
  return {_ok: true, items: body.refs.map(ref => ref === 'gone' ? {ref} : {ref, url: '/' + ref, title: ref})};
};
globalThis.nTracks = n => n + ' tracks';
const {fromPhone, macQueue, macCmd, macFork, macRouteBack} = player;
const of = songs => songs && songs.map(x => x.path).join();
const bring = fork => fromPhone({op: 'play_paths', paths: ['a', 'mine', 'j1', 'j2'], fork});
const fork = {on: 'Jazz', home: ['b', 'gone', 'c'], route: [2, 3], left: {label: 'Calmer', songs: ['k1', 'k2']}};

await bring(fork);
let f = macFork();
assert.equal(f.on, 'Jazz');
assert.equal(of(f.home), 'mine,b,c');
assert.equal(f.left.label, 'Calmer');
assert.equal(of(f.left.songs), 'k1,k2');
assert.equal(macQueue().turns, 1);
await macCmd('next');
macRouteBack();
assert.equal(of(macQueue().rows), 'mine,b,c');
f = macFork();
assert.equal(f.on, undefined);
assert.equal(f.left.label, 'Jazz');
assert.equal(of(f.left.songs), 'j1,j2');

// Its songs can't be looked up: the queue plays all the same.
broken = true;
await bring(fork);
assert.equal(of(macQueue().rows), 'a,mine,j1,j2');
assert.equal(macFork().on, undefined);

// An older phone tells nothing.
broken = false;
await bring(undefined);
assert.equal(macFork().on, undefined);
assert.equal(macFork().left, undefined);
''');

  check('the phone\'s changes, and what the page answers', r'''
const told = [];
let have = null;
globalThis.post = async (path, body) => {
  if (path === '/api/play/now') {
    told.push(body);
    if (body.queue) have = body.queue.rev;
    return {_ok: true, queue: body.now ? have : null};
  }
  if (path !== '/api/play/resolve') return {_ok: true};
  return {_ok: true, items: body.refs.map(ref => ref === 'gone' ? {ref} : {ref, url: '/' + ref, title: ref})};
};
globalThis.nTracks = n => n + ' tracks';
const {fromPhone, macQueue, macCmd, macNow} = player;
const next = () => macQueue().rows.map(x => x.path).join();
const last = () => told.at(-1).now.q;

await fromPhone({op: 'play_paths', paths: ['a', 'gone', 'b', 'c'], key: 'k1'});
assert.equal(last().key, 'k1');
assert.deepEqual(told.at(-1).queue.rows.map(x => x.path), ['a', 'gone', 'b', 'c']); // Nothing lost.

// Taken, and said so.
await fromPhone({op: 'requeue', rev: last().rev, at: 0, edit: 5, paths: ['a', 'gone', 'd', 'b', 'c']});
assert.equal(next(), 'a,d,b,c');
assert.equal(last().edit, 5);

// It plays the song by now that the phone took out: that one stays, and the
// phone hears of the queue again, as another one.
const was = last().rev;
await macCmd('next');
await fromPhone({op: 'requeue', rev: was, at: 0, edit: 6, paths: ['a', 'gone', 'b', 'c']});
assert.equal(macNow().path, 'd');
assert.equal(next(), 'd,b,c');
assert.notEqual(last().rev, was);
assert.equal(last().edit, 6);

// Something else was put on here: a change of the old queue is not taken.
const old = last().rev;
await player.macPlay(['x', 'y'], 0);
await fromPhone({op: 'requeue', rev: old, at: 2, edit: 7, paths: ['d', 'c']});
assert.equal(next(), 'x,y');
assert.equal(last().edit, 7);
assert.notEqual(last().rev, old);

// Buttons: the last one carried out.
await fromPhone({op: 'next', nr: 41});
assert.equal(last().did, 41);

// A stop that names a handover ends only that.
await fromPhone({op: 'stop', key: 'k1'});
assert.equal(macNow().path, 'y');
await fromPhone({op: 'play_paths', paths: ['a'], key: 'k2'});
await fromPhone({op: 'stop', key: 'k1'});
assert.equal(macNow().path, 'a');
await fromPhone({op: 'stop', key: 'k2'});
assert.equal(macNow(), null);

// Nothing of it can play here.
await fromPhone({op: 'play_paths', paths: ['gone'], key: 'k3'});
assert.deepEqual(told.at(-1).refused, {key: 'k3'});
''');
}
