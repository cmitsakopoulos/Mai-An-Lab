// The page's player while the song's source is gone (the phone locked):
// what it asks to keep, and what it says when nothing is heard.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/ui/mac_player.dart';

const fixture = r'''
import assert from 'node:assert/strict';
globalThis.app = {S: {role: 'companion'}};
globalThis.localStorage = {getItem: () => null, setItem() {}};
globalThis.window = {};
globalThis.document = {createElement: () => ({canPlayType: () => 'probably'})};
let el = null;
globalThis.Audio = class {
  src = ''; paused = true; currentTime = 0; readyState = 0; duration = NaN; ended = false; on = {};
  constructor() { el = this; }
  addEventListener(e, f) { (this.on[e] ||= []).push(f); }
  fire(e) { for (const f of this.on[e] || []) f(); }
  getAttribute() { return this.src; }
  removeAttribute() { this.src = ''; }
  load() {}
  play() { this.paused = false; return Promise.resolve(); }
  pause() { this.paused = true; }
};
globalThis.rpcCan = () => false;
const notes = [];
globalThis.notify = m => notes.push(m);
globalThis.coverKey = async () => null;
globalThis.setInterval = () => 1;
const timers = [];
const schedule = globalThis.setTimeout;
globalThis.setTimeout = (fn, ms) => ms === 10000 ? timers.push(fn) : schedule(fn, ms);
const keeps = [];
globalThis.post = async (path, body) => {
  if (path === '/api/play/resolve') {
    return {_ok: true, items: body.refs.map(ref => ({ref, title: ref, stream: true, from: 'phone', device: 'iPhone', dur: 180}))};
  }
  if (path === '/api/play/prepare') return {_ok: true, url: '/api/play/stream?k=' + body.ref};
  if (path === '/api/play/keep') keeps.push(body);
  return {_ok: true};
};
const player = await import('data:text/javascript,' + encodeURIComponent(SRC));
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
          'const SRC = ${jsonEncode(src)};\n$fixture\n$scenario',
        ]);
      } on ProcessException {
        return markTestSkipped('node not installed');
      }
      expect(result.exitCode, 0, reason: result.stderr.toString());
    });
  }

  check('a handover mid-song asks to keep it from where it plays', r'''
await player.fromPhone({op: 'play_paths', paths: ['a', 'b'], at: 150});
await new Promise(r => setTimeout(r, 10));
const k = keeps.at(-1);
assert.deepEqual(k.refs, ['a', 'b']);
assert.ok(Math.abs(k.at - 150 / 180) < 0.01, 'at ' + k.at);
''');

  check('unpaused with no data says it is stalled, not just playing', r'''
await player.fromPhone({op: 'play_paths', paths: ['a', 'b'], at: 150});
await new Promise(r => setTimeout(r, 10));
el.readyState = 1;
el.paused = false;
el.fire('waiting');
await new Promise(r => setTimeout(r, 1100));
let n = player.macNow();
assert.equal(n.playing, true);
assert.equal(n.loading, true);
assert.ok(n.stalled >= 1, 'stalled ' + n.stalled);
timers.at(-1)();
assert.match(notes.at(-1), /Waiting for iPhone/);
// Data again: it plays and says so.
el.readyState = 4;
el.currentTime = 151;
el.fire('timeupdate');
n = player.macNow();
assert.equal(n.stalled, 0);
assert.equal(n.loading, false);
''');
  check('metadata from the silent unlock cannot consume a handover seek', r'''
let resume;
const post = globalThis.post;
globalThis.post = async (path, body) => {
  if (path === '/api/play/prepare') await new Promise(r => resume = r);
  return post(path, body);
};
await player.fromPhone({op:'play_paths', paths:['a'], at:150});
el.duration = 0;
el.fire('loadedmetadata');
resume();
await new Promise(r => setTimeout(r, 10));
el.duration = 180;
el.fire('loadedmetadata');
assert.equal(el.currentTime, 150);
''');

  check(
    'after its one pick-up, a failed stream stays selected and Play retries its position',
    r'''
await player.fromPhone({op: 'play_paths', paths: ['a', 'b'], at: 150});
await new Promise(r => setTimeout(r, 10));
el.duration = 180;
el.fire('loadedmetadata');
el.currentTime = 153;
// The first error: the automatic pick-up, where it was.
el.fire('error');
assert.equal(player.macNow().playing, true);
el.fire('loadedmetadata');
assert.equal(el.currentTime, 153);
// It fails again: the song stays chosen and waits for Play.
app.S.remote = {connected: true, weak: true};
el.fire('error');
assert.equal(player.macNow().path, 'a');
assert.equal(player.macNow().playing, false);
assert.match(notes.at(-1), /Play to retry/);
assert.match(notes.at(-1), /connection to the phone is weak/);
el.currentTime = 0;
assert.equal(player.macNow().pos, 153000);
await player.fromPhone({op:'play'});
el.fire('loadedmetadata');
assert.equal(el.currentTime, 153);
assert.equal(player.macNow().playing, true);
await player.fromPhone({op:'next'});
assert.equal(player.macNow().path, 'b');
''',
  );
  check('a failed retry before metadata keeps the handover position', r'''
await player.fromPhone({op:'play_paths', paths:['a', 'b'], at:90});
await new Promise(r => setTimeout(r, 10));
el.fire('error');
el.fire('error');
el.fire('error');
assert.equal(player.macNow().pos, 90000);
const post = globalThis.post;
globalThis.post = async (path, body) =>
  path === '/api/play/prepare' ? {_ok:false, error:'offline'} : post(path, body);
await player.fromPhone({op:'play'});
assert.equal(player.macNow().playing, false);
assert.equal(player.macNow().pos, 90000);
globalThis.post = async (path, body) => {
  if (path === '/api/play/prepare') throw new Error('offline');
  return post(path, body);
};
await player.fromPhone({op:'play'});
assert.equal(player.macNow().loading, false);
assert.equal(player.macNow().pos, 90000);
globalThis.post = post;
await player.fromPhone({op:'play'});
el.fire('loadedmetadata');
assert.equal(el.currentTime, 90);
assert.equal(player.macNow().path, 'a');
''');

  check('a stopped stream hands back the saved position and honours seeks', r'''
await player.fromPhone({op:'play_paths', paths:['a'], at:90});
await new Promise(r => setTimeout(r, 10));
el.fire('error');
el.fire('error');
el.currentTime = 0;
assert.equal(player.macTakeOver().at, 90);
await player.fromPhone({op:'seek', ms:45000});
assert.equal(player.macNow().pos, 45000);
await player.fromPhone({op:'play'});
el.fire('loadedmetadata');
assert.equal(el.currentTime, 45);
''');

  check('selecting a local copy after a stall clears the pending retry', r'''
await player.fromPhone({op:'play_paths', paths:['a','b'], at:90});
await new Promise(r => setTimeout(r, 10));
el.fire('error');
el.fire('error');
el.currentTime = 0;
assert.equal(await player.macCopy({here:true, loc:'local', path:'a'}), true);
el.fire('loadedmetadata');
assert.equal(el.currentTime, 90);
await player.fromPhone({op:'play'});
assert.equal(player.macNow().from, 'mac');
el.fire('error');
assert.equal(player.macNow().path, 'b');
''');

  check('a local track keeps its existing skip behaviour', r'''
const post = globalThis.post;
globalThis.post = async (path, body) => path === '/api/play/resolve' ?
  {_ok:true, items:body.refs.map(ref => ({ref, url:'/' + ref, title:ref}))} : post(path, body);
await player.fromPhone({op:'play_paths', paths:['a', 'b']});
el.fire('waiting');
assert.equal(player.macNow().loading, false);
el.fire('error');
assert.equal(player.macNow().path, 'b');
''');
  const stopped = r'''
await player.fromPhone({op:'play_paths', paths:['a'], at:90});
await new Promise(r => setTimeout(r, 10));
el.duration = 180;
el.fire('loadedmetadata');
el.fire('error');
el.fire('loadedmetadata');
el.fire('error');
el.currentTime = 0;
''';
  check(
    'handback without resuming keeps the stopped playhead paused',
    stopped +
        r'''
const hand = player.macTakeOver();
assert.equal(hand.at, 90);
assert.equal(hand.playing, false);
assert.equal(hand.current(), true);
''',
  );
  check(
    'seek survives a rejected prepare and retries at the selected second',
    stopped +
        r'''
await player.fromPhone({op:'seek', ms:45000});
assert.equal(player.macNow().pos, 45000);
const post = globalThis.post;
globalThis.post = async (p,b) => {
  if (p === '/api/play/prepare') throw new Error('offline');
  return post(p,b);
};
await player.fromPhone({op:'play'});
assert.equal(player.macNow().loading, false);
assert.equal(player.macTakeOver().at, 45);
globalThis.post = post;
await player.fromPhone({op:'play'});
el.fire('loadedmetadata');
assert.equal(el.currentTime, 45);
''',
  );
  check(
    'failed local copy and replan leave the stopped stream recoverable',
    stopped +
        r'''
const post = globalThis.post;
globalThis.post = async (p,b) => {
  if (p === '/api/play/prepare') throw new Error('offline');
  return post(p,b);
};
assert.equal(await player.macCopy({here:true, loc:'here', path:'a'}), false);
assert.equal(await player.macReplan(), false);
assert.equal(player.macTakeOver().at, 90);
globalThis.post = post;
assert.equal(await player.macCopy({here:true, loc:'here', path:'a'}), true);
el.fire('loadedmetadata');
assert.equal(el.paused, true);
assert.equal(el.currentTime, 90);
assert.equal(player.macNow().from, 'mac');
''',
  );
  check(
    'a rejected queue prefetch does not escape or stop the current song',
    r'''
const post = globalThis.post;
let requests = 0;
globalThis.post = async (p,b) => {
  if (p === '/api/play/prepare' && b.ref === 'b' && ++requests === 1) throw new Error('offline');
  return post(p,b);
};
await player.fromPhone({op:'play_paths', paths:['a','b']});
await new Promise(r => setTimeout(r, 20));
assert.equal(requests, 1);
assert.equal(player.macNow().playing, true);
await player.fromPhone({op:'next'});
await new Promise(r => setTimeout(r, 20));
assert.equal(requests, 2);
assert.equal(player.macNow().path, 'b');
''',
  );
}
