// Low power (5.3): the computer syncs the library and sends and receives
// songs; analysis, Convert copies, hashing and Mirror at lower res wait.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/addressed_download_runner.dart';
import '../src/download_jobs_page.dart';
import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/server.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('low_power'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<CompanionServer> computer(String name, {Ffmpeg? ffmpeg}) async {
    final home = MaiAnHome('${tmp.path}/$name');
    final s = CompanionServer(
      home: home,
      settings: Settings.load(home)..set('receive_dir', '${tmp.path}/$name-in'),
      port: 0,
      pin: '1111',
      deviceName: name,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      ffmpeg: ffmpeg,
    )..notifier = (_, _) {};
    await s.start();
    addTearDown(s.stop);
    return s;
  }

  Future<(int, Map<String, Object?>, HttpHeaders)> http(
    CompanionServer s,
    String method,
    String path, {
    String? token,
    Object? body,
  }) async {
    final c = HttpClient();
    try {
      final req = await c.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${s.port}$path'),
      );
      req.headers.set('x-link-protocol', '$linkProtocol');
      if (token != null) req.headers.set('authorization', 'Bearer $token');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final r = await req.close();
      final bytes = await r.fold(<int>[], (a, b) => a..addAll(b));
      Object? json;
      try {
        json = jsonDecode(utf8.decode(bytes));
      } on FormatException {
        json = null;
      }
      return (
        r.statusCode,
        json is Map ? json.cast<String, Object?>() : <String, Object?>{},
        r.headers,
      );
    } finally {
      c.close(force: true);
    }
  }

  test('a paired phone switches it; analysis is refused, the ping says so; '
      'no key, no switch', () async {
    final s = await computer('box');
    final key = s.keys.issue(name: 'Pixel');
    Future<int> set(Object? on, {String? token}) async => (await http(
      s,
      'POST',
      '/api/v1/low-power',
      token: token,
      body: {'on': on},
    )).$1;
    expect(await set(true), 401);
    expect(await set('yes', token: key), 400);
    expect(s.lowPower, isFalse);
    expect(await set(true, token: key), 200);
    expect(s.lowPower, isTrue);

    final ping = await http(s, 'GET', '/api/v1/ping', token: key);
    expect(ping.$2['low_power'], isTrue);
    final open = await http(s, 'GET', '/api/v1/ping');
    expect(open.$2.containsKey('low_power'), isFalse);

    final (status, json, _) = await http(
      s,
      'POST',
      '/api/v1/dsp/match',
      token: key,
      body: {'tracks': const []},
    );
    expect(status, 503);
    expect(json['reason'], 'low_power');
    // The phone connection stays: it is how low power is turned off.
    expect(await set(false, token: key), 200);
    expect(s.lowPower, isFalse);
  });

  test(
    'an analysis still queued when it comes on is refused, not failed',
    () async {
      final ff = await Ffmpeg.find();
      if (ff == null) return markTestSkipped('no ffmpeg');
      final s = await computer('box', ffmpeg: ff);
      final key = s.keys.issue(name: 'Pixel');
      s.pool.size = 1;
      final busy = Completer<void>();
      unawaited(s.pool.run(() => busy.future));
      final c = HttpClient();
      addTearDown(() => c.close(force: true));
      final req = await c.postUrl(
        Uri.parse('http://127.0.0.1:${s.port}/api/v1/dsp/extract'),
      );
      req.headers
        ..set('authorization', 'Bearer $key')
        ..set('x-link-protocol', '$linkProtocol')
        ..set('x-track-path', '/a.flac')
        ..set('content-type', 'multipart/form-data; boundary=x');
      req.write(
        '--x\r\nContent-Disposition: form-data; name="file"; '
        'filename="a.flac"\r\n\r\nbytes\r\n--x--\r\n',
      );
      final answer = req.close();
      while (s.offload.current != 'a.flac') {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await s.setService('low_power', true);
      busy.complete();
      final r = await answer;
      expect(r.statusCode, 503);
      expect(await utf8.decodeStream(r), contains('low_power'));
      expect(s.offload.failed, 0);
    },
  );

  test('opened from its icon, it ends with its last page; a reload or a second '
      'page keeps it', () async {
    final s = await computer('box');
    var ended = 0;
    s
      ..pagesGrace = const Duration(milliseconds: 80)
      ..firstPageGrace = const Duration(milliseconds: 80);
    Future<void> wait() =>
        Future<void>.delayed(const Duration(milliseconds: 200));
    s.pageOpened();
    s.pageClosed();
    await wait();
    expect(ended, 0, reason: 'a server started any other way stays');

    s.endWithPages(() => ended++);
    s.pageOpened();
    s.pageOpened();
    s.pageClosed();
    await wait();
    expect(ended, 0, reason: 'one page is still open');
    s.pageClosed();
    s.pageOpened();
    await wait();
    expect(ended, 0, reason: 'a reload');
    s.pageClosed();
    await wait();
    expect(ended, 1);

    // The icon again, while the wait runs: a slow browser gets its time.
    s
      ..firstPageGrace = const Duration(milliseconds: 500)
      ..endWithPages(() => ended++)
      ..pageOpened()
      ..pageClosed()
      ..pageExpected();
    await wait();
    expect(ended, 1);
    s
      ..pageOpened()
      ..pageClosed();
    await wait();
    expect(ended, 2);
    s.firstPageGrace = const Duration(milliseconds: 80);

    // No browser came at all.
    s.endWithPages(() => ended++);
    await wait();
    expect(ended, 3);
  });

  test('another computer switches it and sees it', () async {
    final mac = await computer('mac');
    final box = await computer('box');
    final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    while (p.running || p.lastSync == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(p.toPage()['low_power'], isFalse);
    await mac.peers.setLowPower(p, true);
    expect(box.lowPower, isTrue);
    expect(mac.lowPower, isFalse);
    expect(p.toPage()['low_power'], isTrue);
  });

  test('files wait to be hashed; Mirror at lower res waits, Mirror does '
      'not', () async {
    final s = await computer('box');
    final cat = s.home.catalogue;
    final dir = Directory('${tmp.path}/music')..createSync();
    File('${dir.path}/a.flac').writeAsStringSync('bytes');
    final loc = cat.ensureLocation(
      uid: 'm',
      kind: 'folder',
      name: 'Music',
      root: dir.path,
    );
    cat.addFile(loc, 'a.flac', tags: {'title': 'a'});
    await s.setService('low_power', true);
    expect(await s.hasher.tick(), isFalse);

    s.layout.setChoice('lower');
    expect(s.layout.waiting, isTrue);
    expect(s.layout.toPage()['low_power'], isTrue);
    s.layout.setChoice('mirror');
    expect(s.layout.waiting, isFalse);

    await s.setService('low_power', false);
    expect(await s.hasher.tick(), isTrue);
  });

  test(
    'a song heard is converted; a computer filling itself gets the original',
    () async {
      final ff = await Ffmpeg.find();
      if (ff == null) return markTestSkipped('no ffmpeg');
      final s = await computer('box', ffmpeg: ff);
      final dir = Directory('${tmp.path}/music')..createSync();
      final made = await Process.run(ff.path, [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'anoisesrc=d=2:c=pink:r=96000',
        '${dir.path}/a.flac',
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
      final cat = s.home.catalogue;
      final loc = cat.ensureLocation(
        uid: 'm',
        kind: 'folder',
        name: 'Music',
        root: dir.path,
        device: s.home.sync.deviceUid,
      );
      cat.addFile(
        loc,
        'a.flac',
        tags: {'title': 'a'},
        facts: const FileFacts(
          codec: 'flac',
          bitDepth: 24,
          sampleRate: 96000,
          duration: 2,
        ),
      );
      await s.setService('low_power', true);
      final phone = s.keys.issue(name: 'Pixel');
      final mac = s.keys.issue(name: 'mac', kind: 'computer', uid: 'mac');
      const file = '/api/v1/file?loc=m&path=a.flac';

      // Heard, or kept by the phone: converted, low power or not.
      final heard = await http(s, 'GET', '$file&as=aac256', token: phone);
      expect(heard.$1, anyOf(200, 206));
      expect(heard.$3.value('x-converted'), 'aac256');
      final heardThere = await http(s, 'GET', '$file&as=aac256', token: mac);
      expect(heardThere.$1, anyOf(200, 206));

      final fill = await http(s, 'GET', '$file&as=aac_192k&bg=1', token: mac);
      expect(fill.$1, 409);
      expect(fill.$2['reason'], 'low_power');
      final whole = await http(s, 'GET', '$file&bg=1', token: mac);
      expect(whole.$1, anyOf(200, 206));

      await s.setService('low_power', false);
      final after = await http(s, 'GET', '$file&as=aac_192k&bg=1', token: mac);
      expect(after.$1, anyOf(200, 206));
    },
  );

  test('Convert copies wait, even half done, and other downloads do not wait '
      'behind them', () async {
    final host = Catalogue(sqlite3.openInMemory());
    addTearDown(host.db.close);
    SyncEngine.attach(host, deviceUid: 'mac');
    final jobs = DownloadJobs(host);
    DownloadJob add(String source, String id) => jobs.enqueue(
      source: source,
      tier: source == 'library' ? 'aac_320k' : 'mp3',
      targetDevice: 'mac',
      items: [
        SearchResult(
          source: source,
          kind: SearchKind.track,
          id: id,
          title: id,
          filename: id,
          peer: source == 'soulseek' ? const PeerOffer(username: 'p') : null,
          size: 10,
        ),
      ],
    );
    var low = false;
    final gate = Completer<void>();
    final started = <String>[];
    final runner = AddressedDownloadRunner(
      jobs: jobs,
      device: 'mac',
      onChange: (_) {},
      held: (source) => low && source == 'library',
      workers: {
        'library': (a) async {
          started.add(a.request.items.single.id);
          a.transferring(0);
          await Future.any([gate.future, a.whenStopped]);
          if (!a.stopped) a.complete(0, 'AAC', 'mac');
        },
        'soulseek': (a) async {
          started.add(a.request.items.single.id);
          a.transferring(0);
          a.complete(0, 'MP3', 'mac');
        },
      },
    );
    addTearDown(runner.close);
    Future<void> turn() async {
      runner.tick();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final first = add('library', 'first');
    await turn();
    low = true;
    final second = add('library', 'second');
    add('soulseek', 'song');
    await turn();
    await turn();
    expect(started, ['first', 'song']);
    final page = downloadJobPage(jobs.get(second.uid)!, 'mac', waits: true);
    expect((page['say'] as Map)['line'], 'Waiting: low power is on for mac');

    // Off again: the one set aside ends before the next starts.
    low = false;
    await turn();
    expect(started, ['first', 'song']);
    gate.complete();
    await turn();
    await turn();
    expect(jobs.get(first.uid)!.phase, DownloadJobPhase.done);
    expect(jobs.get(second.uid)!.phase, DownloadJobPhase.done);
    expect(started, ['first', 'song', 'second']);
  });
}
