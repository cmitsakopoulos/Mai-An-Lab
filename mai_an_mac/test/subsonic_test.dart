// The library for other music apps (Subsonic): a real Companion with real
// files, asked over HTTP the way those apps ask.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/music_apps.dart';
import '../src/quick_copies.dart';
import '../src/server.dart';
import '../src/subsonic.dart';
import '../src/ui_server.dart';

typedef Got = ({int status, List<int> bytes, HttpHeaders headers});

void main() {
  test('an app has a password of its own, kept from everyone else', () {
    final tmp = Directory.systemTemp.createTempSync('music_apps');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/apps.json');
    var now = DateTime.utc(2026, 12, 31, 12);
    final apps = MusicApps(file, clock: () => now);
    final a = apps.add(' iPad '), b = apps.add('Kitchen');
    expect(a.password, matches(RegExp(r'^[a-z]{16}$')));
    expect(a.password, isNot(b.password));
    expect(apps.list().first, {
      'id': a.id,
      'name': 'iPad',
      'created': '2026-12-31T12:00:00.000Z',
    });
    if (!Platform.isWindows) {
      expect(file.statSync().modeString(), 'rw-------');
    }

    String token(String password, String salt) =>
        md5.convert(utf8.encode('$password$salt')).toString();
    expect(apps.byToken(token(b.password, 'xyz'), 'xyz')!['name'], 'Kitchen');
    expect(apps.byToken(token(b.password, 'xyz'), 'other'), isNull);
    final hex = [
      for (final c in a.password.codeUnits) c.toRadixString(16),
    ].join();
    expect(apps.byPassword('enc:$hex')!['name'], 'iPad');
    expect(apps.byPassword('enc:zz'), isNull);
    expect(apps.byPassword(''), isNull);

    // Heard from is written at most hourly, or when it says a new name.
    apps.heard(apps.byPassword(a.password)!, 'Amperfy');
    final rev = apps.rev;
    now = now.add(const Duration(minutes: 5));
    apps.heard(apps.byPassword(a.password)!, 'Amperfy');
    expect(apps.rev, rev);

    final again = MusicApps(file);
    expect(again.byPassword(a.password)!['client'], 'Amperfy');
    expect(again.remove(a.id), isTrue);
    expect(again.byPassword(a.password), isNull);
    expect(MusicApps(file).list().single['name'], 'Kitchen');
    expect(() => apps.add('  '), throwsFormatException);
  });

  test('only the home network, a VPN of one\'s own and this computer', () {
    for (final a in [
      '127.0.0.1', '192.168.1.9', '10.0.0.2', '172.20.10.3', '100.101.1.1', //
      '169.254.3.4', '::1', 'fe80::1', 'fd7a::1', '::ffff:192.168.1.9',
    ]) {
      expect(isNearAddress(InternetAddress(a)), isTrue, reason: a);
    }
    for (final a in [
      '8.8.8.8', '172.32.0.1', '100.128.0.1', '192.169.0.1', //
      '2001:db8::1', '::ffff:8.8.8.8',
    ]) {
      expect(isNearAddress(InternetAddress(a)), isFalse, reason: a);
    }
  });

  test('XML says what JSON says', () {
    expect(
      subsonicXml({
        'status': 'ok',
        'genres': {
          'genre': [
            {'value': 'R&B', 'songCount': 2},
            {'value': 'Rap\u001f', 'songCount': 1},
          ],
        },
        'song': {
          'title': 'A "b" <c>\nd',
          'isDir': false,
          'isrc': ['X1', 'X2'],
        },
      }),
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<subsonic-response xmlns="http://subsonic.org/restapi" status="ok">'
      '<genres><genre songCount="2">R&amp;B</genre>'
      '<genre songCount="1">Rap</genre></genres>'
      '<song title="A &quot;b&quot; &lt;c&gt;&#10;d" isDir="false">'
      '<isrc>X1</isrc><isrc>X2</isrc></song></subsonic-response>',
    );
  });

  group('a Companion', () {
    late Directory tmp;
    late CompanionServer srv;
    late UiServer ui;
    Ffmpeg? ffmpeg;
    var password = '';

    Future<Got> ask(
      String url, {
      String method = 'GET',
      String? form,
      Object? json,
      Map<String, String> headers = const {},
    }) async {
      final c = HttpClient()..autoUncompress = true;
      try {
        final r = await c.openUrl(method, Uri.parse(url));
        headers.forEach(r.headers.set);
        if (form != null) {
          r.headers.set('content-type', 'application/x-www-form-urlencoded');
          r.write(form);
        }
        if (json != null) {
          r.headers.contentType = ContentType.json;
          r.write(jsonEncode(json));
        }
        final a = await r.close();
        final bytes = await a.fold<List<int>>([], (x, y) => x..addAll(y));
        return (status: a.statusCode, bytes: bytes, headers: a.headers);
      } finally {
        c.close(force: true);
      }
    }

    String rest(String call, [Map<String, String> q = const {}]) =>
        Uri.parse('http://127.0.0.1:${srv.port}/rest/$call')
            .replace(
              queryParameters: {
                'u': 'maian',
                't': md5.convert(utf8.encode('${password}salty')).toString(),
                's': 'salty',
                'v': '1.16.1',
                'c': 'test',
                'f': 'json',
                ...q,
              },
            )
            .toString();

    Map<String, Object?> said(Got g) =>
        (jsonDecode(utf8.decode(g.bytes)) as Map)['subsonic-response']
            as Map<String, Object?>;

    Future<Map<String, dynamic>> call(
      String name, [
      Map<String, String> q = const {},
    ]) async {
      final r = said(await ask(rest(name, q)));
      expect(r['status'], 'ok', reason: '$name: ${r['error']}');
      return r;
    }

    Future<Object?> code(String url) async =>
        (said(await ask(url))['error'] as Map?)?['code'];

    Future<Map<String, Object?>> page(String path, Object json) async =>
        jsonDecode(
              utf8.decode(
                (await ask(
                  'http://127.0.0.1:${ui.port}$path',
                  method: 'POST',
                  json: json,
                  headers: {'x-maian': '1'},
                )).bytes,
              ),
            )
            as Map<String, Object?>;

    Future<void> waitFor(bool Function() ok, String what) async {
      final sw = Stopwatch()..start();
      while (!ok()) {
        if (sw.elapsed > const Duration(seconds: 20)) fail('Never: $what');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    setUpAll(() async {
      ffmpeg = await Ffmpeg.find();
      if (ffmpeg == null) return;
      tmp = Directory.systemTemp.createTempSync('subsonic');
      final drive = Directory('${tmp.path}/drive/Music')
        ..createSync(recursive: true);
      final cover = '${tmp.path}/cover.jpg';
      Future<void> picture(String out, int px) async {
        final r = await Process.run(ffmpeg!.path, [
          ...['-v', 'error', '-f', 'lavfi', '-i', 'testsrc=s=${px}x$px'],
          ...['-frames:v', '1', out],
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      await picture(cover, 900);
      await picture('${tmp.path}/thumb.jpg', 200);
      Future<void> song(
        String file,
        String title,
        String artist,
        String album, {
        int track = 1,
        String genre = 'Pop, Art Pop',
      }) async {
        final flac = file.endsWith('.flac');
        final r = await Process.run(ffmpeg!.path, [
          ...['-v', 'error', '-f', 'lavfi', '-i'],
          'anoisesrc=d=6:c=pink:r=44100:seed=$track',
          if (flac) ...['-i', cover],
          if (flac) ...['-map', '0:a', '-map', '1:v'],
          if (flac) ...['-c:v', 'copy', '-disposition:v', 'attached_pic'],
          ...['-ac', '2'],
          for (final (k, v) in [
            ('title', title),
            ('artist', artist),
            ('album', album),
            ('album_artist', 'Björk'),
            ('track', '$track'),
            ('date', '1995'),
            ('genre', genre),
          ]) ...['-metadata', '$k=$v'],
          ...flac
              ? ['-c:a', 'flac', '-sample_fmt', 's16']
              : ['-c:a', 'libmp3lame', '-b:a', '128k'],
          '${drive.path}/$file',
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      await Future.wait([
        song('army.flac', 'Army of Me', 'Björk', 'Post'),
        song('hyper.mp3', 'Hyperballad', 'Björk', 'Post', track: 2),
        song('venus.mp3', 'Venus as a Boy', 'Björk', 'Debut', genre: 'House'),
      ]);
      final home = MaiAnHome('${tmp.path}/home');
      srv = CompanionServer(
        home: home,
        settings: Settings.load(home)..set('receive_dir', '${tmp.path}/in'),
        port: 0,
        deviceName: 'server',
        trustLoopback: false,
        beaconUdpPort: 0,
        beaconTargets: const [],
        ffmpeg: ffmpeg,
      )..notifier = (_, _) {};
      await srv.start();
      ui = UiServer(srv, port: 0);
      await ui.start();
      final id = srv.locations.add(drive.path, scanNow: false);
      await srv.locations.scan(id);
      srv.home.catalogue.db.execute(
        "UPDATE locations SET kind = 'drive' WHERE id = ?",
        [id],
      );
      // As the search for covers leaves it, from the song's own file.
      final db = srv.home.catalogue.db;
      db.execute(
        'INSERT OR REPLACE INTO artwork (hash, type, size, thumb, origin) '
        "VALUES ('c0ver', 'image/jpeg', 1, ?, 'file')",
        [File('${tmp.path}/thumb.jpg').readAsBytesSync()],
      );
      db.execute("UPDATE albums SET artwork = 'c0ver' WHERE title = 'Post'");
    });
    tearDownAll(() async {
      if (ffmpeg == null) return;
      await ui.stop();
      await srv.stop();
      tmp.deleteSync(recursive: true);
    });

    test(
      'plays, browses and counts for an app that signed in',
      () async {
        if (ffmpeg == null) return markTestSkipped('needs ffmpeg');
        // Nothing answers until it is switched on.
        expect((await ask(rest('ping'))).status, 404);
        expect(srv.musicAppsOn, isFalse);
        expect((await page('/api/music-apps', {'on': true}))['on'], isTrue);
        expect(await code(rest('ping')), 40, reason: 'no password yet');
        final made = await page('/api/music-apps/add', {'name': 'iPad'});
        password = (made['added'] as Map)['password'] as String;
        expect(jsonEncode(made['apps']), isNot(contains(password)));

        // ── signing in ──
        final ping = await call('ping.view');
        expect(ping['openSubsonic'], isTrue);
        expect(ping['type'], 'Mai An');
        final bare = 'http://127.0.0.1:${srv.port}/rest/ping?c=x&f=json';
        expect(await code('$bare&u=x&p=$password'), isNull);
        expect(await code('$bare&apiKey=$password'), isNull);
        expect(await code('$bare&apiKey=nope'), 44);
        expect(await code('$bare&u=x&apiKey=$password'), 43);
        expect(await code('$bare&u=x&p=wrong'), 40);
        expect(await code('$bare&u=x'), 10);
        expect(
          said(
            await ask(
              'http://127.0.0.1:${srv.port}/rest/getSong',
              method: 'POST',
              form: 'u=x&p=$password&f=json',
            ),
          )['error'],
          containsPair('code', 10),
          reason: 'signed in by a form, and the song is missing',
        );
        // The password opens nothing else.
        for (final p in ['/api/v1/player', '/api/v1/file?sha=x']) {
          final r = await ask(
            'http://127.0.0.1:${srv.port}$p',
            headers: {
              'authorization': 'Bearer $password',
              'x-link-protocol': '9',
            },
          );
          expect(r.status, isNot(200), reason: p);
        }

        // ── browsing ──
        final index = (await call('getArtists'))['artists']['index'] as List;
        final artist = index.single['artist'].single;
        expect(index.single['name'], 'B');
        expect(artist['albumCount'], 2);
        final albums =
            (await call('getArtist', {'id': artist['id']}))['artist']['album']
                as List;
        final post = albums.firstWhere((a) => a['name'] == 'Post');
        expect(post['id'], matches(RegExp(r'^al-[0-9a-f]{32}$')));
        final songs =
            (await call('getAlbum', {'id': post['id']}))['album']['song']
                as List;
        expect(
          [for (final s in songs) s['title']],
          ['Army of Me', 'Hyperballad'],
        );
        final army = songs.first as Map<String, dynamic>;
        expect(army, containsPair('suffix', 'flac'));
        expect(army, containsPair('contentType', 'audio/flac'));
        expect(army, containsPair('year', 1995));
        expect(army, containsPair('duration', 6));
        expect(army['path'], 'Björk/Post/army.flac');
        expect(jsonEncode(army), isNot(contains(tmp.path)));
        final xml = utf8.decode(
          (await ask(rest('getAlbum', {'id': post['id'], 'f': 'xml'}))).bytes,
        );
        expect(xml, contains('<song id="${army['id']}"'));

        Future<List> found(String q) async =>
            (await call('search3', {'query': q}))['searchResult3']['song']
                as List;
        expect((await found('bjork HYPER')).single['title'], 'Hyperballad');
        expect(await found('""'), hasLength(3), reason: 'everything, to sync');
        final genres = (await call('getGenres'))['genres']['genre'] as List;
        expect(
          [for (final g in genres) g['value']],
          ['Art Pop', 'House', 'Pop'],
        );
        expect(await code(rest('getAlbum', {'id': 'al-nope'})), 70);
        expect(await code(rest('createPlaylist', {'name': 'x'})), 50);

        // ── covers ──
        final small = await ask(
          rest('getCoverArt', {'id': '${army['coverArt']}', 'size': '200'}),
        );
        final large = await ask(rest('getCoverArt', {'id': '${army['id']}'}));
        expect(small.headers.contentType!.mimeType, 'image/jpeg');
        expect(large.bytes.length, greaterThan(small.bytes.length));
        expect((await ask(rest('getCoverArt', {'id': 'nope'}))).status, 404);

        // ── playing ──
        final file = File(
          '${tmp.path}/drive/Music/army.flac',
        ).readAsBytesSync();
        final whole = await ask(rest('stream', {'id': army['id']}));
        expect(whole.bytes, file);
        expect(whole.headers.contentType!.mimeType, 'audio/flac');
        final part = await ask(
          rest('stream', {'id': army['id']}),
          headers: {'range': 'bytes=100-199'},
        );
        expect(part.status, 206);
        expect(part.bytes, file.sublist(100, 200));
        final less = await ask(
          rest('stream', {'id': army['id'], 'maxBitRate': '192'}),
        );
        expect(less.headers.contentType!.mimeType, 'audio/mp4');
        expect(less.bytes.length, lessThan(file.length));
        expect((await ask(rest('download', {'id': army['id']}))).bytes, file);
        expect((await ask(rest('stream', {'id': 'nope'}))).status, 404);

        // ── heard ──
        final db = srv.home.catalogue.db;
        int plays() => db.select('SELECT 1 FROM plays').length;
        await call('scrobble', {'id': army['id'], 'submission': 'false'});
        expect(plays(), 0);
        final at = DateTime(2026, 10, 1).millisecondsSinceEpoch;
        for (var twice = 0; twice < 2; twice++) {
          await call('scrobble', {'id': army['id'], 'time': '$at'});
        }
        expect(plays(), 1);
        expect(
          (await call('getSong', {'id': army['id']}))['song']['playCount'],
          1,
        );
        final often = await call('getAlbumList2', {'type': 'frequent'});
        expect(often['albumList2']['album'].single['name'], 'Post');

        // ── the drive is away: its quick copy plays ──
        if (ffmpeg!.makes(QuickCopies.format)) {
          await waitFor(
          () => db.select('SELECT 1 FROM files WHERE sha256 IS NULL').isEmpty,
          'the files are hashed',
        );
        srv.setQuickCopies(true);
          await waitFor(() => srv.quick.done == 3, 'the quick copies');
          final drive = Directory('${tmp.path}/drive');
          final away = drive.renameSync('${tmp.path}/unplugged');
          final near = await ask(rest('stream', {'id': army['id']}));
          expect(near.status, 200);
          expect(near.headers.contentType!.mimeType, 'audio/mp4');
          away.renameSync(drive.path);
          expect((await ask(rest('stream', {'id': army['id']}))).bytes, file);
        }

        // ── and out ──
        final app = (srv.musicApps.list().single)['id'];
        final left = await page('/api/music-apps/remove', {'id': app});
        expect(left['apps'], isEmpty);
        expect(await code(rest('ping')), 40);
        await page('/api/music-apps', {'on': false});
        expect((await ask(rest('ping'))).status, 404);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
