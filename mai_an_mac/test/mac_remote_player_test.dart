import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/ui/mac_player.dart';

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
const pending = new Map(), reports = [];
globalThis.post = async (path, body) => {
  if (path === '/api/play/resolve') {
    await new Promise(done => pending.set(body.refs[0], done));
    return {_ok: true, items: body.refs.map(ref => ({ref, url: '/' + ref, title: ref}))};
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
          'const SRC = ${jsonEncode(src)};\n$fixture\n$scenario',
        ]);
      } on ProcessException {
        return markTestSkipped('node not installed');
      }
      expect(result.exitCode, 0, reason: result.stderr.toString());
    });
  }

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
}
