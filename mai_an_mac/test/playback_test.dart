// Playing songs on this Mac (Library 4.0 step 2.9): the best copy here,
// a FLAC copy for formats the browser can't decode, byte ranges.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart'
    show
        PartTimedOut,
        StreamDevice,
        StreamFailed,
        StreamNotNow,
        StreamPlan,
        StreamQuality,
        StreamRefused,
        StreamStage;
import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:test/test.dart';

import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/locations.dart';
import '../src/playback.dart';
import '../src/rpc.dart';
import 'seed_library.dart';

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late String music;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('playback');
    home = MaiAnHome('${tmp.path}/home');
    music = '${tmp.path}/Music';
    Directory('$music/Post').createSync(recursive: true);
    seedPhone(home, {
      'rev': 'r',
      'epoch': 'e',
      'seq': 1,
      'loc': 'pixel',
      'playlists': const [],
      'tracks': [
        {
          'p': '/sdcard/Hyperballad.m4a',
          't': 'Hyperballad',
          'a': 'Björk',
          'd': 0,
          'u': 's1',
        },
        {
          'p': '/sdcard/Isobel.m4a',
          't': 'Isobel',
          'f': 'aac',
          'br': 320,
          'a': 'Björk',
          'd': 0,
          'u': 's2',
        },
      ],
      'songs': [
        {
          'u': 's1',
          'rev': 1,
          'd': 0.4,
          'title': 'Hyperballad',
          'artist': 'Björk',
          'album': 'Post',
        },
        {
          'u': 's2',
          'rev': 1,
          'd': 0.4,
          'title': 'Isobel',
          'artist': 'Björk',
          'album': 'Post',
        },
      ],
    });
  });
  // A play notes in the background when it was: that may still be writing.
  tearDown(() async {
    for (var tries = 1; ; tries++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        if (tries == 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  });

  /// The phone's Isobel is lossless: what a smaller copy is made from.
  void lossless() => home.catalogue.db.execute(
    "UPDATE files SET codec = 'flac', bitrate = NULL, bit_depth = 16, "
    "sample_rate = 44100 WHERE path = '/sdcard/Isobel.m4a'",
  );

  Future<void> scanned() async {
    for (final ext in ['flac', 'm4a']) {
      final p = '$music/Post/Hyperballad.$ext';
      File('../mai_an_core/test/fixtures/tagged.$ext').copySync(p);
      await tagFile(
        p,
        TrackMetadata(
          id: p,
          title: 'Hyperballad',
          artist: 'Björk',
          album: const AlbumMetadata(
            id: 'a',
            album: 'Post',
            artist: 'Björk',
            year: '1995',
            tracktotal: 11,
            disctotal: 1,
          ),
          tracknumber: 4,
          discnumber: 1,
        ),
      );
    }
    final locs = MacLocations(home, findFp: false);
    final id = locs.add(music);
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('the best copy here plays; a phone-only song says why', () async {
    await scanned();
    final pb = MacPlayback(home, phoneName: () => 'Pixel');
    final sid = pb.songOf('/sdcard/Hyperballad.m4a');
    expect(sid, isNotNull);
    // The phone's streamed rows say `song:<uid>` (5.0 D2.9).
    final uid =
        home.catalogue.db.select('SELECT uid FROM songs WHERE id = ?', [
              sid,
            ]).first['uid']
            as String;
    expect(pb.songOf('song:$uid'), sid);
    expect(pb.songOf('song:$sid'), sid);
    expect(pb.songOf('song:'), isNull);
    expect(pb.songOf('song:nobody'), isNull);
    final copies = pb.copies(sid!);
    expect(copies, hasLength(2));
    expect(copies.first.codec, 'FLAC', reason: 'lossless first');

    final r = pb.resolve(
      ['/sdcard/Hyperballad.m4a', '/sdcard/Isobel.m4a', 'song:999', '/nope'],
      {'flac', 'aac', 'mp3'},
    );
    expect(r[0]['from'], 'mac');
    expect(r[0]['format'], 'flac');
    expect(r[0]['url'], '/api/play/file?id=${copies.first.fileId}');
    expect(r[0]['title'], 'Hyperballad');
    expect(r[1]['url'], isNull);
    expect(r[1]['why'], contains('Pixel'));
    expect(r[2]['why'], isNotNull);
    expect(r[3]['why'], isNotNull);

    // A browser without FLAC gets the copy it can play (5.0 D2.3: core's
    // rule), else a converted one, or a reason.
    final noFlac = pb.resolve(['/sdcard/Hyperballad.m4a'], {'aac'}).single;
    expect(noFlac['url'], '/api/play/file?id=${copies[1].fileId}');
    expect(noFlac['format'], 'aac');
    final none = pb.resolve(['/sdcard/Hyperballad.m4a'], {'opus'}).single;
    expect(none['url'], isNull);
    expect(none['why'], contains('ffmpeg'));

    // The file that plays: the best copy here.
    expect(
      (await pb.sourceOf('/sdcard/Hyperballad.m4a'))!.path,
      endsWith('.flac'),
    );
    expect(await pb.sourceOf('/sdcard/Isobel.m4a'), isNull);

    // Only this Mac's files are served.
    expect(await pb.fileFor(copies.first.fileId), isNotNull);
    final phoneFile =
        home.catalogue.db
                .select(
                  "SELECT id FROM files WHERE path = '/sdcard/Isobel.m4a'",
                )
                .first['id']
            as int;
    expect(await pb.fileFor(phoneFile), isNull);
    File('$music/Post/Hyperballad.flac').deleteSync();
    expect(pb.copies(sid).first.codec, isNot('FLAC'));
  });

  test('a format the browser can\'t play is converted once', () async {
    final ff = await Ffmpeg.find();
    if (ff == null) {
      markTestSkipped('ffmpeg not installed');
      return;
    }
    await scanned();
    final pb = MacPlayback(home, ffmpeg: ff);
    final it = pb.resolve(['/sdcard/Hyperballad.m4a'], {'mp3'}).single;
    expect(it['url'], endsWith('&as=flac'));
    final id = it['file'] as int;
    final a = await pb.fileFor(id, asFlac: true);
    expect(a, isNotNull);
    expect(a!.path, endsWith('.flac'));
    expect(a.readAsBytesSync().take(4), 'fLaC'.codeUnits);
    final again = await pb.fileFor(id, asFlac: true);
    expect(again!.path, a.path);
  });

  /// A fake phone holding [data] as its Isobel: `file.range` answers as
  /// the phone does (5.3 H0: it sends or refuses, it never asks).
  MacPlayback phoneWith(
    Uint8List data, {
    required List<Map<String, Object?>> asked,
    bool Function()? live,
    String? refuse,
    bool remote = false,
    bool? sleeps,
    Duration delay = Duration.zero,
    List<StreamDevice> Function()? computers,
    FormatProfile? cap,
    FormatProfile? makes,
    FormatProfile? picked,
    bool convertFails = false,
    void Function(StreamPlan)? onConverted,
  }) {
    final blobs = RpcBlobStore();
    return MacPlayback(
      home,
      phoneCap: () => cap,
      picked: () => picked,
      phoneMakes: () => makes,
      onConverted: onConverted,
      phoneName: () => 'Pixel',
      phoneLive: live ?? () => true,
      phoneRemote: () => remote,
      phoneSleeps: sleeps == null ? null : () => sleeps,
      computers: computers == null
          ? null
          : ({background = false}) => computers(),
      askPhone: (m, p, t, {cancel}) async {
        expect(m, 'file.range');
        asked.add(p);
        if (delay > Duration.zero) await Future<void>.delayed(delay);
        if (convertFails && p['as'] != null) {
          return const RpcResult.err('unavailable', 'The battery is low');
        }
        final start = p['start']! as int, length = p['length']! as int;
        if (start == 0 && refuse != null) {
          return RpcResult.ok({'refused': true, 'message': refuse});
        }
        final end = start + length < data.length ? start + length : data.length;
        final h = blobs.put(
          Uint8List.sublistView(data, start, end),
          contentType: 'application/octet-stream',
        );
        return RpcResult.ok({
          'handle': h.handle,
          'start': start,
          'length': end - start,
          'total': data.length,
        });
      },
      takeBlob: (h) {
        final b = blobs.get(h);
        if (b != null) blobs.remove(h);
        return b;
      },
    );
  }

  Future<(int, String?, List<int>)> fetch(
    HttpServer server,
    String path, [
    String? range,
  ]) async {
    final http = HttpClient();
    try {
      final req = await http.get('127.0.0.1', server.port, path);
      if (range != null) req.headers.set('range', range);
      final res = await req.close();
      final body = <int>[];
      await for (final c in res) {
        body.addAll(c);
      }
      return (res.statusCode, res.headers.value('content-range'), body);
    } finally {
      http.close(force: true);
    }
  }

  test('the fill streams a phone-only song whole, asked as background '
      '(5.3 H3)', () async {
    final data = Uint8List.fromList(List.generate(700000, (i) => i % 251));
    final asked = <Map<String, Object?>>[];
    final pb = phoneWith(data, asked: asked);
    expect(pb.cachedSong('s2'), isFalse);
    expect(await pb.fillSong('s2'), isTrue);
    expect(pb.cachedSong('s2'), isTrue);
    expect(asked, isNotEmpty);
    expect(asked.every((p) => p['bg'] == true), isTrue);
    // Whole already: nothing more is asked.
    final n = asked.length;
    expect(await pb.fillSong('s2'), isTrue);
    expect(asked, hasLength(n));
  });

  test('a smaller quality picked plays, also where the original is here '
      'whole', () async {
    lossless();
    final data = Uint8List.fromList(List.generate(300000, (i) => i % 241));
    final asked = <Map<String, Object?>>[];
    expect(await phoneWith(data, asked: asked).fillSong('s2'), isTrue);
    asked.clear();
    for (final picked in [null, FormatProfile.opus192]) {
      final r = await phoneWith(
        data,
        asked: asked,
        picked: picked,
        cap: picked,
        makes: FormatProfile.opus192,
      ).prepare('/sdcard/Isobel.m4a', can: {'flac', 'opus'});
      expect(asked.lastOrNull?['as'], picked?.wire);
      if (picked != null) expect(r['label'], 'Opus 192');
    }
  });

  test('a phone on mobile data says no to a fill: a refusal, not a failure '
      '(5.3 H3)', () async {
    final data = Uint8List.fromList(List.generate(700000, (i) => i % 251));
    final pb = phoneWith(
      data,
      asked: [],
      refuse: 'The phone is on mobile data: songs go on Wi-Fi.',
    );
    await expectLater(
      pb.fillSong('s2'),
      throwsA(predicate(StreamRefused.by, 'a refusal')),
    );
    // Not reachable at all: not now, quietly.
    final away = phoneWith(data, asked: [], live: () => false);
    await expectLater(
      away.fillSong('s2'),
      throwsA(predicate(StreamNotNow.by, 'not now')),
    );
  });

  test('the phone\'s Stream songs says no on mobile data: one try, its '
      'words, no question (5.3)', () async {
    final data = Uint8List.fromList(List.generate(700000, (i) => i % 251));
    final asked = <Map<String, Object?>>[];
    const no =
        'The phone is on mobile data, and streams there only when its '
        'Stream songs setting is Always.';
    final pb = phoneWith(data, asked: asked, refuse: no);
    final sw = Stopwatch()..start();
    final r = await pb.prepare('/sdcard/Isobel.m4a', can: {'aac'});
    expect('${r['error']}', contains('Stream songs setting is Always'));
    expect(asked, hasLength(1), reason: 'final: not tried again');
    expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('on a metered or relayed path the phone sends its smaller '
      'copy, when it can make one (5.3 stream quality)', () async {
    lossless();
    final data = Uint8List.fromList(List.generate(700000, (i) => i % 251));
    final asked = <Map<String, Object?>>[];
    final pb = phoneWith(
      data,
      asked: asked,
      cap: StreamQuality.optimised,
      makes: FormatProfile.aac256,
    );
    final y = await pb.prepare('/sdcard/Isobel.m4a', can: {'aac', 'flac'});
    expect(y['url'], startsWith('/api/play/stream?k='));
    expect(asked.last['as'], 'aac256');
    // The player names what crosses, not the file.
    expect((y['label'], y['optimised']), ('AAC 256', true));
    expect(y['lossless'], isFalse);
    // A phone that can't convert: the file as it is.
    final older = <Map<String, Object?>>[];
    final pb2 = phoneWith(data, asked: older, cap: StreamQuality.optimised);
    await pb2.prepare('/sdcard/Isobel.m4a', can: {'aac', 'flac'});
    expect(older.last.containsKey('as'), isFalse);
    // One that makes Opus sends that; a browser that can't play it gets the
    // file as it is.
    for (final (can, wire, label) in [
      ({'aac', 'flac', 'opus'}, 'opus_192k', 'Opus 192'),
      ({'aac', 'flac'}, null, null),
    ]) {
      final opus = <Map<String, Object?>>[];
      final p = phoneWith(
        data,
        asked: opus,
        cap: StreamQuality.optimised,
        makes: FormatProfile.opus192,
      );
      final r = await p.prepare('/sdcard/Isobel.m4a', can: can);
      // The file itself is here since the phone before.
      expect(opus.lastOrNull?['as'], wire);
      expect(r['optimised'], label == null ? isNull : isTrue);
      if (label != null) expect((r['label'], r['format']), (label, 'opus'));
    }
  });

  test(
    'a phone that says no to converting (its battery is low): the file as it is (5.3 stream quality)',
    () async {
      lossless();
      final data = Uint8List.fromList(List.generate(700000, (i) => i % 251));
      final low = <Map<String, Object?>>[];
      final told = <StreamPlan>[];
      final pb3 = phoneWith(
        data,
        asked: low,
        cap: StreamQuality.optimised,
        makes: FormatProfile.aac256,
        convertFails: true,
        onConverted: told.add,
      );
      final y3 = await pb3.prepare('/sdcard/Isobel.m4a', can: {'aac', 'flac'});
      expect(y3['url'], startsWith('/api/play/stream?k='));
      expect(low.first['as'], 'aac256');
      expect(low.last.containsKey('as'), isFalse);
      expect(told, isEmpty, reason: 'nothing converted to tell of');
    },
  );

  test('how a streamed song does: its waits by name, then what is here of '
      'it (5.3)', () async {
    lossless();
    final data = Uint8List.fromList(List.generate(300000, (i) => i % 251));
    const ref = '/sdcard/Isobel.m4a';
    for (final (converts, words) in [
      (true, 'Making the Opus 192 copy on Pixel…'),
      (false, 'Getting the song from Pixel…'),
    ]) {
      final pb = phoneWith(
        data,
        asked: [],
        cap: converts ? StreamQuality.optimised : null,
        makes: converts ? FormatProfile.opus192 : null,
        delay: const Duration(milliseconds: 80),
      );
      expect(pb.status(ref), isNull);
      final coming = pb.prepare(ref, can: {'aac', 'flac', 'opus'});
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(pb.status(ref)?.words, words);
      expect((await coming)['url'], isNotNull);
      final s = pb.status(ref);
      expect(s?.stage, StreamStage.playing);
      expect(s?.words, isNull);
      expect(s?.original, !converts);
    }
  });

  test('a skipped song is called off on the phone too, and comes when asked '
      'for again', () async {
    lossless();
    final data = Uint8List.fromList(List.generate(300000, (i) => i % 251));
    final asked = <Map<String, Object?>>[];
    final lines = <String>[];
    var stopped = 0, answers = false;
    final blobs = RpcBlobStore();
    final pb = MacPlayback(
      home,
      phoneName: () => 'Pixel',
      phoneLive: () => true,
      phoneRemote: () => true,
      phoneCap: () => StreamQuality.optimised,
      phoneMakes: () => FormatProfile.aac256,
      log: lines.add,
      askPhone: (m, p, t, {cancel}) async {
        asked.add(p);
        if (!answers) {
          await cancel; // Still converting.
          stopped++;
          return const RpcResult.err('cancelled', 'Cancelled');
        }
        final start = p['start']! as int, length = p['length']! as int;
        final end = (start + length).clamp(0, data.length);
        final h = blobs.put(
          Uint8List.sublistView(data, start, end),
          contentType: 'application/octet-stream',
        );
        return RpcResult.ok({'handle': h.handle, 'total': data.length});
      },
      takeBlob: (h) {
        final b = blobs.get(h);
        if (b != null) blobs.remove(h);
        return b;
      },
    );
    const ref = '/sdcard/Isobel.m4a';
    final first = pb.prepare(ref, can: {'aac', 'flac'});
    while (asked.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    pb.drop([ref]);
    // Wanted again before that was through: asked anew, not refused.
    answers = true;
    final second = pb.prepare(ref, can: {'aac', 'flac'});
    expect((await first)['dropped'], isTrue);
    expect((await second)['url'], startsWith('/api/play/stream?k='));
    expect(stopped, 1);
    expect(asked, hasLength(2), reason: 'not tried again, nor the original');
    expect(asked.every((p) => p['as'] == 'aac256'), isTrue);
    expect(lines.where((l) => l.contains('Couldn')), isEmpty);
  });

  test('a song only the phone holds streams through here (5.0 D2.6)', () async {
    final data = Uint8List.fromList(List.generate(700000, (i) => i % 251));
    final asked = <Map<String, Object?>>[];
    final pb = phoneWith(data, asked: asked);
    final r = pb.resolve(['/sdcard/Isobel.m4a'], {'aac'}).single;
    expect(r['from'], 'phone');
    expect(r['stream'], isTrue);
    expect(r['url'], isNull);
    expect(r['device'], 'Pixel');

    // No question: the phone decides by its Stream songs (5.3 H0).
    final y = await pb.prepare('/sdcard/Isobel.m4a', can: {'aac'});
    expect(y['url'], startsWith('/api/play/stream?k='));
    expect(asked.last.containsKey('confirmed'), isFalse);
    expect(
      asked.last['length'],
      lessThanOrEqualTo(512 << 10),
      reason: 'only the first part, not the whole file',
    );
    final k = Uri.parse(y['url']! as String).queryParameters['k']!;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(
      (req) => pb.serveStream(req, req.uri.queryParameters['k'] ?? ''),
    );
    // A seek past what came: fetched from there.
    final (s1, cr, part) = await fetch(server, '/?k=$k', 'bytes=600000-600009');
    expect(s1, 206);
    expect(cr, 'bytes 600000-600009/700000');
    expect(part, data.sublist(600000, 600010));
    expect(asked.last['start'], 600000);
    final (s0, _, all) = await fetch(server, '/?k=$k');
    expect(s0, 200);
    expect(all, data);
    expect(pb.streamed, greaterThan(0));
    expect((await fetch(server, '/?k=nope')).$1, 404);

    // Now whole in the cache: again plays without the phone.
    final n = asked.length;
    expect(
      (await pb.prepare('/sdcard/Isobel.m4a', can: {'aac'}))['url'],
      y['url'],
    );
    expect(asked, hasLength(n));
    expect((await pb.sourceOf('/sdcard/Isobel.m4a'))!.readAsBytesSync(), data);
    expect(await pb.streamUsage(), 700000);
    await server.close(force: true);

    // Whole here, it plays without the phone too (its screen locked).
    final away = phoneWith(data, asked: [], live: () => false);
    final kept = away.resolve(['/sdcard/Isobel.m4a'], {'aac'}).single;
    expect(kept['why'], isNull);
    expect(kept['kept'], isTrue);
    expect(
      (await away.prepare('/sdcard/Isobel.m4a', can: {'aac'}))['url'],
      y['url'],
    );
    // A song not here, without the phone, says so.
    await away.clearStreams();
    expect(
      away.resolve(['/sdcard/Isobel.m4a'], {'aac'}).single['why'],
      contains('Pixel'),
    );
  });

  test(
    'background copy is temporary, phone-specific and playable offline',
    () async {
      final bytes = Uint8List.fromList(List.generate(300000, (i) => i % 239));
      final pb = phoneWith(bytes, asked: [], live: () => false);
      const path = '/sdcard/Isobel.m4a';
      expect(pb.backgroundCopy(path, 'someone-else', bytes.length), isNull);
      final copy = pb.backgroundCopy(path, 'pixel', bytes.length)!;
      expect(
        await pb.acceptBackgroundCopy(
          copy,
          bytes.length,
          Stream.value(bytes.sublist(0, 4096)),
          () => true,
        ),
        isFalse,
      );
      expect(
        await pb.acceptBackgroundCopy(
          copy,
          bytes.length,
          Stream.value(bytes),
          () => false,
        ),
        isFalse,
      );
      expect(
        await pb.acceptBackgroundCopy(
          copy,
          bytes.length,
          Stream.value(bytes),
          () => true,
        ),
        isTrue,
      );
      final progress = pb.keepStatus['background']! as Map;
      expect(progress['bytesReceived'], bytes.length + 4096);
      expect(progress['completed'], 1);
      expect(pb.backgroundCopy(path, 'pixel', bytes.length), isNull);
      expect(pb.copies(pb.songOf(path)!), isEmpty);
      expect((await pb.sourceOf(path))!.readAsBytesSync(), bytes);
      expect((await pb.prepare(path, can: {'aac'}))['url'], isNotNull);
    },
  );

  test(
    'native upload answers a pending player range during screen lock',
    () async {
      final asked = Completer<void>();
      final sleeping = Completer<RpcResult>();
      final pb = MacPlayback(
        home,
        phoneName: () => 'Pixel',
        phoneLive: () => true,
        askPhone: (method, params, timeout, {cancel}) {
          if (!asked.isCompleted) asked.complete();
          return sleeping.future;
        },
        takeBlob: (_) => null,
      );
      const path = '/sdcard/Isobel.m4a';
      final pending = pb.prepare(path, can: {'aac'});
      await asked.future.timeout(const Duration(seconds: 2));
      final data = Uint8List(500000);
      final copy = pb.backgroundCopy(path, 'pixel', data.length)!;
      expect(
        await pb.acceptBackgroundCopy(
          copy,
          data.length,
          Stream.value(data),
          () => true,
        ),
        isTrue,
      );
      expect(
        (await pending.timeout(const Duration(seconds: 2)))['url'],
        isNotNull,
      );
      sleeping.completeError(StateError('late RPC failure'));
    },
  );

  test('a handed-over queue is kept whole here and plays on once the phone '
      'locks', () async {
    final data = Uint8List.fromList(List.generate(1300000, (i) => i % 241));
    final asked = <Map<String, Object?>>[];
    var live = true;
    final pb = phoneWith(data, asked: asked, live: () => live);
    // Hyperballad is on this Mac too: nothing to keep for it.
    await scanned();
    pb.keepAhead(
      ['/sdcard/Hyperballad.m4a', '/sdcard/Isobel.m4a'],
      can: {'aac', 'flac'},
    );
    for (var i = 0; i < 200 && pb.keepStatus['state'] != 'ready'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(pb.keepStatus['state'], 'ready');
    expect(pb.keepStatus['songs'], 1);
    expect(pb.keepStatus['done'], 1);
    expect(pb.keepStatus['bytes'], data.length);
    // Every part asked as a keep, so the phone holds on with its screen off.
    expect(asked, isNotEmpty);
    expect(asked.every((p) => (p['keep'] as Map?)?['n'] == 1), isTrue);
    expect(
      asked.map((p) => p['length'] as int).fold<int>(0, (a, b) => a + b),
      greaterThanOrEqualTo(data.length),
    );

    // The phone locks: its link is gone. The song still resolves, opens
    // and plays whole, from the cache.
    live = false;
    final n = asked.length;
    final r = pb.resolve(['/sdcard/Isobel.m4a'], {'aac'}).single;
    expect(r['why'], isNull);
    expect(r['stream'], isTrue);
    expect(r['kept'], isTrue);
    final y = await pb.prepare('/sdcard/Isobel.m4a', can: {'aac'});
    expect(y['url'], startsWith('/api/play/stream?k='));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(
      (req) => pb.serveStream(req, req.uri.queryParameters['k'] ?? ''),
    );
    final (s0, _, all) = await fetch(
      server,
      Uri.parse(y['url']! as String).replace(path: '/').toString(),
    );
    expect(s0, 200);
    expect(all, data);
    expect(asked, hasLength(n), reason: 'nothing more asked of the phone');
    await server.close(force: true);

    // The same queue again: nothing fetched twice. An empty one lets go.
    pb.keepAhead(
      ['/sdcard/Hyperballad.m4a', '/sdcard/Isobel.m4a'],
      can: {'aac', 'flac'},
    );
    expect(asked, hasLength(n));
    pb.keepNone();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(pb.keepStatus['state'], 'idle');
  });

  test(
    'over the remote link only the song playing and the next are kept',
    () async {
      final data = Uint8List.fromList(List.generate(600000, (i) => i % 233));
      final queue = [
        '/sdcard/gone1.m4a',
        '/sdcard/gone2.m4a',
        '/sdcard/Isobel.m4a',
      ];
      Future<Map<String, Object?>> keep(bool remote) async {
        final pb = phoneWith(data, asked: [], remote: remote);
        pb.keepAhead(queue, can: {'aac'});
        for (var i = 0; i < 200 && pb.keepStatus['state'] != 'ready'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final st = pb.keepStatus;
        await pb.clearStreams();
        return st;
      }

      expect((await keep(true))['songs'], 0, reason: 'Isobel is third');
      expect((await keep(false))['songs'], 1);
    },
  );

  test('copying ahead gives way while the player waits on the link', () async {
    final data = Uint8List.fromList(List.generate(1600000, (i) => i % 229));
    final asked = <Map<String, Object?>>[];
    final pb = phoneWith(
      data,
      asked: asked,
      delay: const Duration(milliseconds: 300),
    );
    final y = await pb.prepare('/sdcard/Isobel.m4a', can: {'aac'});
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(
      (req) => pb.serveStream(req, req.uri.queryParameters['k'] ?? ''),
    );
    final url = Uri.parse(y['url']! as String).replace(path: '/').toString();
    // The player seeks far ahead; copying is asked for at the same time.
    final playing = fetch(server, url, 'bytes=1200000-1200099');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final keptFrom = asked.length;
    pb.keepAhead(['/sdcard/Isobel.m4a'], can: {'aac'});
    final (code, _, part) = await playing;
    expect(code, 206);
    expect(part, data.sublist(1200000, 1200100));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(
      asked.skip(keptFrom).where((p) => p['keep'] != null),
      isEmpty,
      reason: 'nothing copied while the player was fetching, nor just after',
    );
    for (var i = 0; i < 100 && pb.keepStatus['state'] != 'ready'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(pb.keepStatus['state'], 'ready', reason: 'it carries on after');
    expect(asked.where((p) => p['keep'] != null), isNotEmpty);
    await server.close(force: true);
  });

  test('a phone that answers while locked (Android): nothing copied ahead, '
      'the songs stream (5.3)', () async {
    final data = Uint8List.fromList(List.generate(900000, (i) => i % 239));
    final asked = <Map<String, Object?>>[];
    final pb = phoneWith(data, asked: asked, sleeps: false);
    pb.keepAhead(['/sdcard/Isobel.m4a'], can: {'aac'});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(asked, isEmpty);
    expect(pb.keepStatus['state'], 'idle');
    // An iPhone: copied whole, ahead.
    final ip = phoneWith(data, asked: asked, sleeps: true);
    ip.keepAhead(['/sdcard/Isobel.m4a'], can: {'aac'});
    for (var i = 0; i < 100 && ip.keepStatus['state'] != 'ready'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(ip.keepStatus['state'], 'ready');
    expect(asked.where((p) => p['keep'] != null), isNotEmpty);
    ip.keepNone();
  });

  test('keeping waits, and says so, while the phone is away', () async {
    final data = Uint8List.fromList(List.generate(900000, (i) => i % 239));
    final asked = <Map<String, Object?>>[];
    final pb = phoneWith(data, asked: asked, live: () => false);
    pb.keepAhead(['/sdcard/Isobel.m4a'], can: {'aac'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(pb.keepStatus['state'], 'waiting');
    expect(pb.keepStatus['why'], contains('isn\'t reachable'));
    expect(asked, isEmpty);
  });

  test('a copy on another computer streams; the phone carries on', () async {
    // Studio, another computer, has a FLAC of Isobel with the very same
    // bytes as the phone's file.
    final data = Uint8List.fromList(List.generate(1200000, (i) => i % 241));
    final cat = home.catalogue;
    final song = cat.db
        .select("SELECT song_id FROM files WHERE path = '/sdcard/Isobel.m4a'")
        .first['song_id'];
    final box = cat.ensureLocation(uid: 'box-loc', kind: 'folder', name: 'M');
    cat.db.execute(
      "UPDATE locations SET device = 'studio', root = '/m' WHERE id = ?",
      [box],
    );
    cat.db.execute(
      'INSERT INTO files (song_id, location_id, path, added, sha256, codec) '
      "VALUES (?, ?, 'Isobel.flac', 0, 'cafe', 'flac')",
      [song, box],
    );
    cat.db.execute(
      "UPDATE files SET sha256 = 'cafe' WHERE path = '/sdcard/Isobel.m4a'",
    );
    final from = <String>[];
    var studioUp = true;
    final pb = phoneWith(
      data,
      asked: [],
      computers: () => [
        StreamDevice(
          uid: 'studio',
          name: 'Studio',
          connected: true,
          fetch: (c, start, length) async {
            if (!studioUp) throw const SocketException('gone');
            expect(
              (c.sha, c.locationUid, c.path),
              ('cafe', 'box-loc', 'Isobel.flac'),
            );
            from.add('studio $start');
            final end = start + length < data.length
                ? start + length
                : data.length;
            return (
              bytes: Uint8List.sublistView(data, start, end),
              total: data.length,
            );
          },
        ),
      ],
    );
    final r = pb.resolve(['/sdcard/Isobel.m4a'], {'flac'}).single;
    expect(r['from'], 'computer');
    expect(r['format'], 'flac');
    final y = await pb.prepare('/sdcard/Isobel.m4a', can: {'flac'});
    expect(y['from'], 'Studio');
    final k = Uri.parse(y['url']! as String).queryParameters['k']!;
    expect(k, 'cafe', reason: 'cached by its hash');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) => pb.serveStream(req, k));
    studioUp = false;
    final (s, _, all) = await fetch(server, '/');
    expect(s, 200);
    expect(all, data, reason: 'the phone sent the rest from the same byte');
    expect(from, ['studio 0']);
    await server.close(force: true);
  });

  test('the quality button: copies here and elsewhere, one chosen for this '
      'play (5.0 D2.7)', () async {
    await scanned();
    final data = Uint8List.fromList(List.generate(300000, (i) => i % 239));
    final cat = home.catalogue;
    final song = cat.db
        .select("SELECT song_id FROM files WHERE path = '/sdcard/Isobel.m4a'")
        .first['song_id'];
    final box = cat.ensureLocation(uid: 'box-loc', kind: 'folder', name: 'M');
    cat.db.execute(
      "UPDATE locations SET device = 'studio', root = '/m' WHERE id = ?",
      [box],
    );
    cat.db.execute(
      'INSERT INTO files (song_id, location_id, path, added, sha256, codec, '
      "size) VALUES (?, ?, 'Isobel.flac', 0, 'cafe', 'flac', 31000000)",
      [song, box],
    );
    final asked = <Map<String, Object?>>[];
    var live = true;
    final pb = phoneWith(
      data,
      asked: asked,
      live: () => live,
      computers: () => [
        StreamDevice(
          uid: 'studio',
          name: 'Studio',
          connected: true,
          fetch: (c, start, length) async => (bytes: Uint8List(0), total: 0),
        ),
      ],
    );

    // A song held elsewhere: both copies offered, the best ticked.
    var list = pb.choices('/sdcard/Isobel.m4a', {'flac', 'aac'});
    expect(list.map((c) => c.copy.format), ['flac', 'aac']);
    expect(list.first.chosen, isTrue);
    expect(list.first.detail, '31 MB · M · streams');
    expect(list.every((c) => c.playable), isTrue);
    final phone = list[1].copy;
    // The one playing is ticked.
    list = pb.choices(
      '/sdcard/Isobel.m4a',
      {'flac', 'aac'},
      loc: phone.locationUid,
      path: phone.path,
    );
    expect([for (final c in list) c.chosen], [false, true]);
    expect(list[1].toJson()['kind'], 'phone');

    // Chosen: the phone's copy streams, though Studio's is better.
    final y = await pb.prepare(
      '/sdcard/Isobel.m4a',
      can: {'flac', 'aac'},
      loc: phone.locationUid,
      path: phone.path,
    );
    expect(y['url'], startsWith('/api/play/stream?k='));
    expect(y['format'], 'aac');
    expect(asked.single['path'], '/sdcard/Isobel.m4a');
    expect(
      (await pb.prepare('/sdcard/Isobel.m4a', loc: 'nope', path: 'x'))['error'],
      'That copy is gone',
    );

    // Without the phone its copy is greyed, with why.
    live = false;
    list = pb.choices('/sdcard/Isobel.m4a', {'flac', 'aac'});
    expect(list.last.why, contains('isn\'t reachable'));

    // A song here: this computer's other copy plays from its file.
    list = pb.choices('/sdcard/Hyperballad.m4a', {'flac', 'aac', 'alac'});
    final mine = list.where((c) => c.copy.here).toList();
    expect(mine, hasLength(2));
    expect(mine.first.detail, endsWith('This computer'));
    final other = mine.last.copy;
    final h = await pb.prepare(
      '/sdcard/Hyperballad.m4a',
      can: {'flac', 'aac', 'alac'},
      loc: other.locationUid,
      path: other.path,
    );
    expect(h['url'], '/api/play/file?id=${other.fileId}');
    expect(h['location'], other.location);
    final r = pb.resolve(['/sdcard/Hyperballad.m4a'], {'flac'}).single;
    expect(
      (r['loc'], r['path']),
      (mine.first.copy.locationUid, mine.first.copy.path),
    );
  });

  test(
    'a song streamed from the phone is kept from the cache (5.0 D2.8)',
    () async {
      final data = Uint8List.fromList(List.generate(200000, (i) => i % 233));
      final pb = phoneWith(data, asked: []);
      final y = await pb.prepare('/sdcard/Isobel.m4a', can: {'aac'});
      final k = Uri.parse(y['url']! as String).queryParameters['k']!;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) => pb.serveStream(req, k));
      expect((await fetch(server, '/')).$3, data);
      await server.close(force: true);
      final cat = home.catalogue;
      final uid =
          cat.db
                  .select(
                    'SELECT s.uid FROM songs s JOIN files f ON f.song_id = s.id '
                    "WHERE f.path = '/sdcard/Isobel.m4a'",
                  )
                  .single['uid']
              as String;
      expect(pb.cachedSong(uid), isTrue);
      expect(pb.cachedSong('nope'), isFalse);

      // Played a while ago: no longer in use, so moved, not copied.
      pb.streamCache.busy.clear();
      final root = '${tmp.path}/In';
      final loc = cat.ensureLocation(
        uid: 'in',
        kind: 'folder',
        name: 'In',
        root: root,
      );
      final path = await pb.keepCached(
        uid,
        '$root/Björk/Post',
        (p) => p.startsWith('$root/')
            ? (id: loc, rel: p.substring(root.length + 1))
            : null,
      );
      expect(path, '$root/Björk/Post/Isobel.m4a');
      expect(File(path!).readAsBytesSync(), data);
      expect(pb.cachedSong(uid), isFalse);
      expect(await pb.streamUsage(), 0);
      final row = cat.db.select(
        'SELECT s.uid, f.size FROM files f JOIN songs s ON s.id = f.song_id '
        'WHERE f.location_id = ?',
        [loc],
      ).single;
      expect((row['uid'], row['size']), (uid, 200000));
      expect(pb.copies(cat.songIdByUid(uid)!), hasLength(1));
      // Nothing left to keep.
      expect(await pb.keepCached(uid, '$root/x', (_) => null), isNull);
    },
  );

  test('byte ranges are honoured', () async {
    final f = File('${tmp.path}/x.mp3')
      ..writeAsBytesSync(List.generate(1000, (i) => i % 256));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) => MacPlayback.serve(req, f));
    final http = HttpClient();
    Future<(int, String?, List<int>)> fetch(String? range) async {
      final req = await http.get('127.0.0.1', server.port, '/');
      if (range != null) req.headers.set('range', range);
      final res = await req.close();
      final body = <int>[];
      await for (final c in res) {
        body.addAll(c);
      }
      return (res.statusCode, res.headers.value('content-range'), body);
    }

    final (s0, _, all) = await fetch(null);
    expect(s0, 200);
    expect(all, hasLength(1000));
    final (s1, cr, part) = await fetch('bytes=10-19');
    expect(s1, 206);
    expect(cr, 'bytes 10-19/1000');
    expect(part, List.generate(10, (i) => 10 + i));
    final (s2, cr2, tail) = await fetch('bytes=-5');
    expect(s2, 206);
    expect(cr2, 'bytes 995-999/1000');
    expect(tail, hasLength(5));
    final (s3, _, _) = await fetch('bytes=2000-');
    expect(s3, 416);
    http.close(force: true);
    await server.close(force: true);
  });

  test('a part of a phone file, through its answer (5.0 D2.4)', () async {
    final blobs = RpcBlobStore();
    final asked = <Map<String, Object?>>[];
    var fail = false;
    final pb = MacPlayback(
      home,
      askPhone: (m, p, t, {cancel}) async {
        expect(m, 'file.range');
        asked.add(p);
        if (fail) {
          return const RpcResult.err(
            'not_found',
            'The phone has no such file now',
          );
        }
        final h = blobs.put(
          Uint8List.fromList([1, 2, 3]),
          contentType: 'application/octet-stream',
        );
        return RpcResult.ok({
          'handle': h.handle,
          'start': p['start'],
          'length': 3,
          'total': 40,
          'sha': 'ab',
        });
      },
      takeBlob: (h) {
        final b = blobs.get(h);
        if (b != null) blobs.remove(h);
        return b;
      },
    );
    final r = await pb.phoneRange(sha: 'ab', start: 5, length: 3);
    expect(r.bytes, [1, 2, 3]);
    expect((r.total, r.sha), (40, 'ab'));
    expect(asked.single, {'sha': 'ab', 'start': 5, 'length': 3});
    expect(blobs.count, 0, reason: 'taken, not kept');
    fail = true;
    await expectLater(
      pb.phoneRange(loc: 'pixel', path: '/sdcard/x.flac', start: 0, length: 1),
      throwsA(
        isA<StreamFailed>().having((e) => e.message, 'm', contains('no such')),
      ),
    );
    expect(asked.last, {
      'loc': 'pixel',
      'path': '/sdcard/x.flac',
      'start': 0,
      'length': 1,
    });
  });

  test('5.3: a "no" of the phone is not asked again, a dropped link is, and '
      'how long a part may take', () async {
    var code = 'unavailable', sleeps = false;
    final waits = <int>[];
    final pb = MacPlayback(
      home,
      askPhone: (m, p, t, {cancel}) async {
        waits.add(t.inSeconds);
        return RpcResult.err(code, 'Not this one');
      },
      phoneSleeps: () => sleeps,
      takeBlob: (_) => null,
    );
    Future<Object> says({String? as, int start = 0, bool fill = false}) async {
      try {
        await pb.phoneRange(
          sha: 'ab',
          start: start,
          length: 9,
          as: as,
          background: fill,
        );
        fail('It answered');
      } on TestFailure {
        rethrow;
      } catch (e) {
        return e;
      }
    }

    // It can't convert this song: the original plays at once.
    expect(await says(as: 'opus_192k'), isA<StreamFailed>());
    // Halfway through, or the file as it is: it may come when asked again.
    expect(await says(as: 'opus_192k', start: 9), isA<StateError>());
    expect(await says(), isA<StateError>());
    code = 'offline';
    expect(await says(as: 'opus_192k'), isA<StateError>());
    code = 'not_found';
    expect(await says(), isA<StreamFailed>());
    expect(waits, [30, 30, 20, 30, 20]);

    waits.clear();
    await says(as: 'aac256');
    await says(fill: true);
    sleeps = true;
    await says();
    expect(waits, [120, 30, 30]);
  });

  test('5.3: a phone too slow for a part is asked for a smaller one', () async {
    var sleeps = false;
    final pb = MacPlayback(
      home,
      askPhone: (m, p, t, {cancel}) async =>
          const RpcResult.err('timeout', 'The phone did not answer'),
      phoneSleeps: () => sleeps,
      takeBlob: (_) => null,
    );
    Matcher says<T>() => throwsA(
      isA<T>().having((e) => '$e', 'words', contains('did not answer')),
    );
    await expectLater(
      pb.phoneRange(sha: 'ab', start: 0, length: 9),
      says<PartTimedOut>(),
    );
    // An iPhone with its screen off may only be asleep: not a weak link.
    sleeps = true;
    await expectLater(
      pb.phoneRange(sha: 'ab', start: 0, length: 9),
      says<StateError>(),
    );
  });
}
