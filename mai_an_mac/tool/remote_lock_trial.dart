// The iPhone remote and a lock, end to end on disposable ports and data:
//
//   dart run tool/remote_lock_trial.dart --out DIR [--phone lock|keep]
//       [--ui-port 38971] [--phone-port 38970] [--cdp-port 38972]
//       [--latency-ms 200] [--only mac,phone,boundary,partial,host]
//       [--keep-seconds 30] [--partial-away 90]
//
// Use only on a network-isolated host. The phone server binds all IPv4
// interfaces. The optional host case shuts down both servers and runs last.
//
// A Companion from this source tree runs on its own ports with a temporary
// home. Its control page runs in headless Chrome (the real page module and
// `<audio>` element). A scripted iPhone joins over the real live link and
// HTTP API: it answers `file.range` from generated FLAC files, hands its
// queue over as `ComputerRemote` does, polls the computer's player while
// "awake", and then "locks":
//
// - `--phone lock`: what build 30 does on screen lock. It closes the live
//   link with 1000 `background`, then answers nothing (iOS suspends it).
// - `--phone keep`: the phone keeps its link and answers for the background
//   time iOS grants a running copy ([keepSeconds]), then goes silent.
//
// Every second the page's player is sampled through Chrome DevTools: what
// plays, its position, whether it is moving. After the away period the phone
// "unlocks", reconnects, reads the player as `ComputerRemote` does and
// switches tracks. Writes `trial.jsonl` and `summary.json` under --out.
// Nothing here touches the live Companion, its data or the paired phone.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../src/download_credentials.dart';
import '../src/home.dart';
import '../src/locations.dart';
import '../src/server.dart';
import '../src/ui_server.dart';
import '../test/seed_library.dart';

class _TrialVault implements DownloadCredentialVault {
  final _data = <String, String>{};
  @override
  String? read(String source) => _data[source];
  @override
  void write(String source, String value) => _data[source] = value;
  @override
  void delete(String source) => _data.remove(source);
}

var keepSeconds = 30;

late IOSink _log;
final _t0 = DateTime.now();
void record(String kind, Map<String, Object?> data) {
  final line = jsonEncode({
    't': DateTime.now().difference(_t0).inMilliseconds / 1000,
    'kind': kind,
    ...data,
  });
  _log.writeln(line);
  stdout.writeln(line);
}

Future<void> main(List<String> argv) async {
  final args = <String, String>{};
  for (var i = 0; i + 1 < argv.length; i += 2) {
    args[argv[i].replaceFirst('--', '')] = argv[i + 1];
  }
  final out = Directory(args['out'] ?? 'remote_lock_trial')
    ..createSync(recursive: true);
  _log = File('${out.path}/trial.jsonl').openWrite();
  final phoneMode = args['phone'] ?? 'lock';
  final uiPort = int.parse(args['ui-port'] ?? '38971');
  final phonePort = int.parse(args['phone-port'] ?? '38970');
  final cdpPort = int.parse(args['cdp-port'] ?? '38972');
  final latency = Duration(
    milliseconds: int.parse(args['latency-ms'] ?? '200'),
  );
  final only = (args['only'] ?? 'mac,phone,boundary').split(',');
  keepSeconds = int.parse(args['keep-seconds'] ?? '30');

  final tmp = Directory.systemTemp.createTempSync('maian_lock_trial_');
  record('setup', {
    'phone': phoneMode,
    'ports': [phonePort, uiPort, cdpPort],
    'latency_ms': latency.inMilliseconds,
  });
  Process? chrome;
  CompanionServer? srv;
  UiServer? ui;
  final summary = <String, Object?>{'phone': phoneMode};
  try {
    // ── generated audio: pink noise and a tone, ~1.4 Mb/s like real FLAC ──
    final phoneDir = Directory('${tmp.path}/iphone/Documents/Music')
      ..createSync(recursive: true);
    final macDir = Directory('${tmp.path}/MacMusic/Fixture/Mac Album')
      ..createSync(recursive: true);
    Future<String> gen(
      String path,
      String title,
      String album,
      int secs,
      int hz,
    ) async {
      final r = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'anoisesrc=d=$secs:c=pink:a=0.25:r=44100',
        '-f',
        'lavfi',
        '-i',
        'sine=f=$hz:d=$secs:r=44100',
        '-filter_complex',
        '[0][1]amix=inputs=2,aformat=channel_layouts=stereo',
        '-ar',
        '44100',
        '-sample_fmt',
        's16',
        '-metadata',
        'title=$title',
        '-metadata',
        'artist=Fixture',
        '-metadata',
        'album=$album',
        path,
      ]);
      if (r.exitCode != 0) throw StateError('ffmpeg: ${r.stderr}');
      return path;
    }

    final phoneTracks = <Map<String, Object?>>[];
    for (var k = 1; k <= 6; k++) {
      final p = await gen(
        '${phoneDir.path}/Phone Only $k.flac',
        'Phone Only $k',
        'Phone Album',
        180,
        300 + 100 * k,
      );
      phoneTracks.add({
        'p': p,
        't': 'Phone Only $k',
        'al': 'Phone Album',
        'd': 180,
        'size': File(p).lengthSync(),
      });
    }
    final macTracks = <Map<String, Object?>>[];
    for (var k = 1; k <= 3; k++) {
      final name = 'Mac Copy $k';
      // The phone has it too (its queue names it by its own path); the Mac
      // plays its own copy.
      final onPhone = await gen(
        '${phoneDir.path}/$name.flac',
        name,
        'Mac Album',
        40,
        600 + 100 * k,
      );
      File(onPhone).copySync('${macDir.path}/$name.flac');
      macTracks.add({
        'p': onPhone,
        't': name,
        'al': 'Mac Album',
        'd': 40,
        'size': File(onPhone).lengthSync(),
      });
    }
    record('audio', {
      'phone_only': [
        for (final t in phoneTracks) {'path': t['p'], 'bytes': t['size']},
      ],
      'mac_resident': [
        for (final t in macTracks) {'path': t['p'], 'bytes': t['size']},
      ],
    });

    // ── the Companion's catalogue: the phone's library, then the Mac folder ──
    final home = MaiAnHome('${tmp.path}/home');
    seedPhone(
      home,
      {
        'rev': 'r',
        'epoch': 'e',
        'seq': 1,
        'loc': 'iphone-fixture',
        'playlists': const [],
        'tracks': [
          for (final t in [...phoneTracks, ...macTracks])
            {
              'p': t['p'],
              't': t['t'],
              'a': 'Fixture',
              'al': t['al'],
              'd': t['d'],
              'f': 'flac',
            },
        ],
      },
      device: 'iPhone fixture',
      location: 'iphone-fixture',
    );
    final locs = MacLocations(home, findFp: false);
    final id = locs.add('${tmp.path}/MacMusic');
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/recv')
      ..set('svc_beacon', false)
      ..set('svc_usb', false)
      ..set('companion_update_check', false);
    srv = CompanionServer(
      home: home,
      settings: settings,
      port: phonePort,
      pin: '4821',
      deviceName: 'Fixture Mac',
      downloadCredentialVault: _TrialVault(),
      p2pLibraries: const [],
      beaconUdpPort: 0,
      beaconTargets: const [],
      log: (_) {},
    )..notifier = (t, b) => record('companion.notice', {'title': t, 'body': b});
    await srv.start();
    ui = UiServer(srv, port: uiPort);
    await ui.start();
    final base = 'http://127.0.0.1:${srv.port}';
    record('companion.ready', {});

    final phone = FixturePhone(base, {
      for (final t in [...phoneTracks, ...macTracks])
        t['p'] as String: t['p'] as String,
    }, latency: latency);
    await phone.connect();

    // ── the page in headless Chrome ──
    final chromePath = _chrome();
    chrome = await Process.start(chromePath, [
      '--headless=new',
      '--remote-debugging-port=$cdpPort',
      '--user-data-dir=${tmp.path}/chrome',
      '--autoplay-policy=no-user-gesture-required',
      '--mute-audio',
      '--use-mock-keychain',
      '--password-store=basic',
      '--disable-background-networking',
      '--disable-sync',
      '--disable-component-update',
      '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost',
      '--no-first-run',
      '--no-default-browser-check',
      'about:blank',
    ]);
    chrome.stderr.drain<void>();
    chrome.stdout.drain<void>();
    final page = await Cdp.attach(cdpPort);
    await page.send('Page.enable');
    await page.send('Page.addScriptToEvaluateOnNewDocument', {
      'source': '''
        window.__notes = [];
        // The page's <audio> elements, for what they really do.
        const A = window.Audio;
        window.__audios = [];
        window.Audio = function (...a) {
          const x = new A(...a);
          window.__audios.push(x);
          for (const e of ['pause', 'ended', 'error', 'emptied', 'abort', 'stalled', 'suspend']) {
            x.addEventListener(e, () => (window.__pauses || []).push({at: Date.now(), what: 'event:' + e, t: x.currentTime, err: x.error && x.error.code, ready: x.readyState}));
          }
          return x;
        };
        window.Audio.prototype = A.prototype;
        // Who pauses it, when nobody asked.
        window.__pauses = [];
        const trace = (what, el) => window.__pauses.push({at: Date.now(), what, t: el.currentTime});
        const L = HTMLMediaElement.prototype.load;
        HTMLMediaElement.prototype.load = function () { trace('load()', this); return L.call(this); };
        const d = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
        Object.defineProperty(HTMLMediaElement.prototype, 'src', {get: d.get, set(v) { trace('src=', this); d.set.call(this, v); }, configurable: true});
        const P = HTMLMediaElement.prototype.pause;
        HTMLMediaElement.prototype.pause = function () {
          trace('pause()', this);
          return P.call(this);
        };
        const f = window.fetch;
        window.fetch = (u, o) => {
          if (String(u).startsWith('/api/notify') && o && o.body) {
            try { window.__notes.push('notification'); } catch (_) {}
          }
          return f(u, o);
        };''',
    });
    await page.send('Page.navigate', {'url': '${ui.url}/'});
    for (var i = 0; i < 100 && !srv.pagePlayer.open; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    record('page', {'open': srv.pagePlayer.open});
    if (!srv.pagePlayer.open) throw StateError('The page never opened');

    Future<Map<String, Object?>> sample() async {
      final v = await page.eval('''
        import('/js/macplayer.js').then(m => {
          const n = m.macNow();
          const notes = window.__notes.splice(0);
          return JSON.stringify({now: n && {path: n.path, title: n.title, i: n.i,
            pos: Math.round(n.pos), playing: n.playing, loading: n.loading, stalled: n.stalled,
            from: n.from}, queue: m.macQueue().total, notes, pauses: window.__pauses.splice(0),
            el: window.__audios.filter(a => !String(a.src).startsWith('data:')).map(a => ({
              t: Math.round(a.currentTime * 10) / 10, paused: a.paused, ready: a.readyState,
              net: a.networkState, err: a.error && a.error.code,
              buf: a.buffered.length ? Math.round(a.buffered.end(a.buffered.length - 1)) : 0}))});
        })''');
      return (jsonDecode(v as String) as Map).cast<String, Object?>();
    }

    // Records every second for [secs]; returns the samples.
    Future<List<Map<String, Object?>>> watch(String phase, int secs) async {
      final got = <Map<String, Object?>>[];
      for (var s = 0; s < secs; s++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        final x = await sample();
        final streams = <String, Object?>{};
        final dir = Directory('${home.root.path}/cache/stream');
        for (final f
            in (dir.existsSync() ? dir.listSync() : const <FileSystemEntity>[])
                .whereType<File>()
                .where((f) => f.path.endsWith('.json'))) {
          final j = jsonDecode(f.readAsStringSync()) as Map;
          final have = [
            for (final r in (j['have'] as List? ?? const []))
              ((r as List)[1] as num) - (r[0] as num),
          ].fold<num>(0, (a, b) => a + b);
          streams[f.uri.pathSegments.last.substring(0, 8)] = {
            'held': have,
            'total': j['total'],
            'done': j['done'],
          };
        }
        x['cache'] = streams;
        x['live'] = srv!.live.up;
        got.add(x);
        record('sample', {'phase': phase, ...x});
      }
      return got;
    }

    String? titleOf(Map<String, Object?> s) =>
        (s['now'] as Map?)?['title'] as String?;
    int posOf(Map<String, Object?> s) =>
        ((s['now'] as Map?)?['pos'] as num?)?.toInt() ?? -1;

    /// Whether the audio advanced over the last [n] samples.
    bool moving(List<Map<String, Object?>> xs, int n) {
      if (xs.length < n + 1) return false;
      final a = xs[xs.length - n - 1], b = xs.last;
      if (titleOf(a) != titleOf(b))
        return (b['now'] as Map?)?['playing'] == true;
      return posOf(b) - posOf(a) >= (n - 1) * 900 &&
          (b['now'] as Map?)?['playing'] == true;
    }

    Future<Map<String, Object?>> scenario(
      String name,
      List<Map<String, Object?>> tracks, {
      required double at,
      required int awakeSecs,
      required int awaySecs,
    }) async {
      record('scenario', {'name': name});
      await phone.connect();
      await page.send('Page.reload');
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (srv!.pagePlayer.open) break;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
      final paths = [for (final t in tracks) t['p'] as String];
      // ComputerRemote.handOver.
      final hand = await phone.player({
        'op': 'play_paths',
        'paths': paths,
        'start': 0,
        'at': at,
        'paused': false,
        'from': 'iPhone fixture',
      });
      record('remote.handover', {'status': hand.$1, 'body': hand.$2});
      final awake = await watch('$name.awake', awakeSecs);
      final r = <String, Object?>{
        'before_lock': {
          'title': titleOf(awake.last),
          'pos': posOf(awake.last),
          'moving': moving(awake, 3),
        },
      };
      await phone.lock(phoneMode);
      final away = await watch('$name.away', awaySecs);
      // When the audio stopped moving, if it did.
      int? stalledAt;
      for (var k = 3; k < away.length; k++) {
        if (!moving(away.sublist(0, k + 1), 3)) {
          stalledAt = k - 2;
          break;
        }
      }
      r['away'] = {
        'secs': awaySecs,
        'stalled_after_s': stalledAt,
        'titles': {for (final s in away) titleOf(s)}.toList(),
        'end': {
          'title': titleOf(away.last),
          'pos': posOf(away.last),
          'playing': (away.last['now'] as Map?)?['playing'],
          'moving': moving(away, 3),
        },
        'notes': [for (final s in away) ...?(s['notes'] as List?)],
        'live_up_at_end': away.last['live'],
      };
      // Unlock: the link comes back, the remote reads the player, then the
      // listener switches track from the phone.
      await phone.unlock();
      await Future<void>.delayed(const Duration(seconds: 2));
      final state = await phone.state();
      record('remote.state', state);
      final next = await phone.player({'op': 'next'});
      record('remote.next', {'status': next.$1, 'body': next.$2});
      final after = await watch('$name.unlocked', 8);
      r['unlock'] = {
        'remote_saw': state['now'] is Map
            ? {
                'title': (state['now'] as Map)['title'],
                'i': (state['now'] as Map)['i'],
                'playing': (state['now'] as Map)['playing'],
              }
            : null,
        'open': state['open'],
        'next_status': next.$1,
        'after_next': {
          'title': titleOf(after.last),
          'pos': posOf(after.last),
          'moving': moving(after, 3),
        },
        'notes': [for (final s in after) ...?(s['notes'] as List?)],
      };
      final stop = await phone.player({'op': 'stop'});
      record('remote.stop', {'status': stop.$1});
      record('result', {'name': name, ...r});
      return r;
    }

    if (only.contains('mac')) {
      summary['mac_resident_lock'] = await scenario(
        'mac_resident',
        macTracks,
        at: 22,
        awakeSecs: 4,
        awaySecs: 30,
      );
    }
    if (only.contains('phone')) {
      summary['phone_only_lock_mid_track'] = await scenario(
        'phone_only',
        phoneTracks.sublist(0, 3),
        at: 20,
        awakeSecs: 6,
        awaySecs: 75,
      );
    }
    if (only.contains('boundary')) {
      summary['phone_only_lock_across_boundary'] = await scenario(
        'phone_boundary',
        phoneTracks.sublist(3),
        at: 150,
        awakeSecs: 6,
        awaySecs: 50,
      );
    }
    if (only.contains('partial')) {
      // The phone goes silent while the next song is only partly here
      // (a slow link, iOS granting only a short hold): does the page say
      // it plays while nothing moves?
      summary['phone_only_partly_copied'] = await scenario(
        'partly_copied',
        phoneTracks.sublist(0, 3),
        at: 165,
        awakeSecs: 2,
        awaySecs: int.parse(args['partial-away'] ?? '90'),
      );
    }
    if (only.contains('host')) {
      // The Companion process goes away (its servers stop) while the page
      // plays a Mac-resident queue: what the browser does on its own.
      record('scenario', {'name': 'host_gone'});
      await page.send('Page.reload');
      for (var i = 0; i < 100 && !srv.pagePlayer.open; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await Future<void>.delayed(const Duration(seconds: 1));
      final hand = await phone.player({
        'op': 'play_paths',
        'paths': [for (final t in macTracks) t['p'] as String],
        'start': 0,
        'at': 28,
        'paused': false,
        'from': 'iPhone fixture',
      });
      record('remote.handover', {'status': hand.$1});
      final before = await watch('host_gone.up', 3);
      record('host.stop', {});
      await ui.stop();
      await srv.stop();
      final after = <Map<String, Object?>>[];
      for (var k = 0; k < 40; k++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        final x = await sample();
        after.add(x);
        record('sample', {'phase': 'host_gone.down', ...x});
      }
      summary['host_gone'] = {
        'before': {'title': titleOf(before.last), 'pos': posOf(before.last)},
        'titles': {for (final x in after) titleOf(x)}.toList(),
        'end': after.last['now'],
        'end_element': after.last['el'],
        'notes': [for (final x in after) ...?(x['notes'] as List?)],
      };
      srv = null;
      ui = null;
    }
    await page.close();
  } catch (e) {
    record('error', {'type': e.runtimeType.toString()});
    summary['error'] = e.runtimeType.toString();
  } finally {
    chrome?.kill();
    await ui?.stop();
    await srv?.stop();
    File(
      '${out.path}/summary.json',
    ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(summary));
    await _log.close();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }
  exit(summary['error'] == null ? 0 : 1);
}

String _chrome() {
  final env = Platform.environment['CHROME'];
  if (env != null) return env;
  final root = Directory(
    '${Platform.environment['HOME']}/.cache/puppeteer/chrome',
  );
  for (final d in root.listSync()) {
    final p =
        '${d.path}/chrome-mac-arm64/Google Chrome for Testing.app/'
        'Contents/MacOS/Google Chrome for Testing';
    if (File(p).existsSync()) return p;
  }
  return '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
}

/// The iPhone, as far as the Companion can tell: its live link, its
/// `file.range` answers and the remote's HTTP calls.
class FixturePhone {
  FixturePhone(this.base, this.files, {required this.latency});
  final String base;
  final Map<String, String> files;
  final Duration latency;
  WebSocket? _ws;
  bool _answering = true;
  Timer? _silence;
  int served = 0;

  Map<String, String> get _headers => {
    'x-device-name': 'iPhone%20fixture',
    'x-link-protocol': '$linkProtocol',
    'x-app-version': '5.2.0+30',
    'x-app-package': 'com.mitsakopoulos.maianlab.soulseekpreview',
  };

  Future<void> connect() async {
    if (_ws != null) return;
    _answering = true;
    final ws = _ws = await WebSocket.connect(
      '${base.replaceFirst('http', 'ws')}/api/v1/live',
      headers: _headers,
    );
    ws.add(
      jsonEncode({
        't': 'can',
        'methods': {'file.range': 1},
      }),
    );
    ws.add(
      jsonEncode({
        't': 'now',
        'path': files.keys.first,
        'title': 'In the phone',
        'dur': 180000,
        'pos': 0,
        'playing': false,
        'can': ['shuffle', 'repeat', 'play_paths'],
        'at': DateTime.now().millisecondsSinceEpoch,
      }),
    );
    ws.listen(
      (d) async {
        final f = jsonDecode(d as String) as Map;
        if (f['t'] != 'call') return;
        final reply = await _answer(f);
        if (reply != null && _answering && identical(ws, _ws)) {
          ws.add(jsonEncode(reply));
        }
      },
      onDone: () {
        if (identical(ws, _ws)) _ws = null;
      },
    );
    record('phone.link', {'up': true});
  }

  Future<Map<String, Object?>?> _answer(Map f) async {
    final id = f['id'];
    final p = (f['p'] as Map?) ?? const {};
    if (f['m'] != 'file.range') {
      return {
        't': 'result',
        'id': id,
        'ok': false,
        'err': {'code': 'unavailable', 'message': 'Not in this fixture'},
      };
    }
    await Future<void>.delayed(latency);
    if (!_answering) return null;
    final path = files[p['path']];
    if (path == null) {
      return {
        't': 'result',
        'id': id,
        'ok': false,
        'err': {
          'code': 'not_found',
          'message': 'The phone has no such file now',
        },
      };
    }
    final raf = await File(path).open();
    try {
      final total = await raf.length();
      final start = p['start'] as int, length = p['length'] as int;
      await raf.setPosition(start);
      final bytes = await raf.read(
        [length, 4 << 20, total - start].reduce((a, b) => a < b ? a : b),
      );
      final c = HttpClient();
      final r = await c.postUrl(Uri.parse('$base/api/v1/rpc/blob'));
      _headers.forEach(r.headers.set);
      r.add(bytes);
      final resp = await r.close();
      final j = jsonDecode(await utf8.decodeStream(resp)) as Map;
      c.close();
      if (!_answering) return null;
      served += bytes.length;
      record('phone.range', {
        'path': path.split('/').last,
        'start': start,
        'length': bytes.length,
        'total': total,
        'keep': p['keep'],
      });
      return {
        't': 'result',
        'id': id,
        'ok': true,
        'data': {
          'handle': j['handle'],
          'start': start,
          'length': bytes.length,
          'total': total,
        },
      };
    } finally {
      await raf.close();
    }
  }

  /// The screen locks. Build 30 closes the link on purpose ([mode] `lock`);
  /// with `keep` the link stays while iOS grants background time.
  Future<void> lock(String mode) async {
    record('phone.lock', {'mode': mode});
    if (mode == 'lock') {
      _answering = false;
      final ws = _ws;
      _ws = null;
      await ws?.close(1000, 'background');
      return;
    }
    _silence = Timer(Duration(seconds: keepSeconds), () {
      // iOS suspends the app: no goodbye, nothing answers.
      record('phone.suspended', {'after_s': keepSeconds});
      _answering = false;
      final ws = _ws;
      _ws = null;
      ws?.close();
    });
  }

  Future<void> unlock() async {
    _silence?.cancel();
    record('phone.unlock', {});
    await connect();
  }

  Future<(int, String)> player(Map<String, Object?> cmd) async {
    final c = HttpClient();
    final r = await c.postUrl(Uri.parse('$base/api/v1/player'));
    _headers.forEach(r.headers.set);
    r.headers.contentType = ContentType.json;
    r.write(jsonEncode(cmd));
    final resp = await r.close();
    final body = await utf8.decodeStream(resp);
    c.close();
    return (resp.statusCode, body);
  }

  Future<Map<String, Object?>> state() async {
    final c = HttpClient();
    final r = await c.getUrl(Uri.parse('$base/api/v1/player'));
    _headers.forEach(r.headers.set);
    final resp = await r.close();
    final body = await utf8.decodeStream(resp);
    c.close();
    return (jsonDecode(body) as Map).cast<String, Object?>();
  }
}

/// Just enough of Chrome DevTools: one page, evaluate and navigate.
class Cdp {
  Cdp._(this._ws) {
    _ws.listen((d) {
      final m = jsonDecode(d as String) as Map;
      final id = m['id'];
      if (id is int) _pending.remove(id)?.complete(m);
    });
  }
  final WebSocket _ws;
  final _pending = <int, Completer<Map>>{};
  int _id = 0;

  static Future<Cdp> attach(int port) async {
    for (var i = 0; i < 100; i++) {
      try {
        final c = HttpClient();
        final r = await (await c.getUrl(
          Uri.parse('http://127.0.0.1:$port/json/list'),
        )).close();
        final list = jsonDecode(await utf8.decodeStream(r)) as List;
        c.close();
        final pg = list.cast<Map>().firstWhere((t) => t['type'] == 'page');
        return Cdp._(
          await WebSocket.connect(pg['webSocketDebuggerUrl'] as String),
        );
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    throw StateError('Chrome DevTools never answered');
  }

  Future<Map> send(String method, [Map<String, Object?> params = const {}]) {
    final id = ++_id;
    final c = _pending[id] = Completer<Map>();
    _ws.add(jsonEncode({'id': id, 'method': method, 'params': params}));
    return c.future.timeout(const Duration(seconds: 20));
  }

  Future<Object?> eval(String expr) async {
    final r = await send('Runtime.evaluate', {
      'expression': expr,
      'awaitPromise': true,
      'returnByValue': true,
    });
    final res = r['result'] as Map?;
    if (res?['exceptionDetails'] != null) {
      throw StateError('${res!['exceptionDetails']}');
    }
    return (res?['result'] as Map?)?['value'];
  }

  Future<void> close() => _ws.close();
}
