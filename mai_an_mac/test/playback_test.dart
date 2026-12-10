import 'dart:async';
// Playing songs on this Mac (Library 4.0 step 2.9): the best copy here,
// a FLAC copy for formats the browser can't decode, byte ranges.
import 'dart:io';
import 'dart:typed_data';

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
  tearDown(() => tmp.deleteSync(recursive: true));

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
    expect(r[1]['from'], 'phone');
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

    // Dynamism analyses the file that plays: the best copy here.
    expect(pb.sourceOf('/sdcard/Hyperballad.m4a')!.path, endsWith('.flac'));
    expect(pb.sourceOf('/sdcard/Isobel.m4a'), isNull);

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

  test('a song only the phone holds is sent here, once', () async {
    final asked = <Map<String, Object?>>[];
    var answer = 'send';
    late MacPlayback pb;
    pb = MacPlayback(
      home,
      phoneLive: () => true,
      askPhone: (m, p, t) async {
        expect(m, 'play.send');
        asked.add(p);
        switch (answer) {
          case 'ask':
            if (p['confirmed'] != true) {
              return const RpcResult.ok({
                'needsConfirm': true,
                'title': 'Stream from the phone?',
                'message': 'About 30 MB, on mobile data.',
              });
            }
          case 'fail':
            scheduleMicrotask(
              () => pb.receive(
                p['token']! as String,
                const Stream.empty(),
                error: 'disk on fire',
              ),
            );
            return const RpcResult.ok({'started': true});
          case 'refuse':
            return const RpcResult.err('not_found', 'Not in the library');
        }
        scheduleMicrotask(
          () => pb.receive(
            p['token']! as String,
            Stream.fromIterable([
              [1, 2, 3],
              [4, 5],
            ]),
          ),
        );
        return const RpcResult.ok({'started': true, 'bytes': 5});
      },
    );
    final r = pb.resolve(['/sdcard/Isobel.m4a'], {'aac'}).single;
    expect(r['from'], 'phone');
    expect(r['stream'], isTrue);
    expect(r['url'], isNull);

    final got = await pb.fromPhone('/sdcard/Isobel.m4a', can: {'aac'});
    expect(got['url'], startsWith('/api/play/cached?k=phone-'));
    final name = Uri.parse(got['url']! as String).queryParameters['k']!;
    expect(pb.cached(name)!.readAsBytesSync(), [1, 2, 3, 4, 5]);
    expect(pb.cached('../catalogue.db'), isNull);
    expect(pb.cached('.hidden'), isNull);
    // Now it's here: no second ask, and it resolves to the cache.
    await pb.fromPhone('/sdcard/Isobel.m4a', can: {'aac'});
    expect(asked, hasLength(1));
    expect(
      pb.resolve(['/sdcard/Isobel.m4a'], {'aac'}).single['url'],
      got['url'],
    );
    // A token nobody waits on is turned away.
    expect(await pb.receive('nope', Stream.value([1])), isFalse);

    // A costly link asks first; the answer goes back with confirmed.
    File('${pb.cacheDir.path}/$name').deleteSync();
    answer = 'ask';
    final q = await pb.fromPhone('/sdcard/Isobel.m4a');
    expect(q['needsConfirm'], isTrue);
    expect(q['message'], contains('mobile data'));
    answer = 'send';
    final y = await pb.fromPhone('/sdcard/Isobel.m4a', confirmed: true);
    expect(y['url'], isNotNull);
    expect(asked.last['confirmed'], isTrue);

    File('${pb.cacheDir.path}/$name').deleteSync();
    answer = 'fail';
    expect((await pb.fromPhone('/sdcard/Isobel.m4a'))['error'], 'disk on fire');
    answer = 'refuse';
    expect(
      (await pb.fromPhone('/sdcard/Isobel.m4a'))['error'],
      'Not in the library',
    );
    // Without the phone it says so.
    final away = MacPlayback(home, phoneName: () => 'Pixel');
    expect(
      away.resolve(['/sdcard/Hyperballad.m4a'], {'aac'}).single['why'],
      contains('Pixel'),
    );
  });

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
      askPhone: (m, p, t) async {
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
        isA<StateError>().having((e) => e.message, 'm', contains('no such')),
      ),
    );
    expect(asked.last, {
      'loc': 'pixel',
      'path': '/sdcard/x.flac',
      'start': 0,
      'length': 1,
    });
  });
}
