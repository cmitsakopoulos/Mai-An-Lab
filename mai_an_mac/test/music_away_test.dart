// A server with its music on an external drive: an Opus copy of each song on
// its own disk plays while the drive is away, and songs that come meanwhile
// wait for it. Two real Companions, real files.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:mai_an_core/shared_settings.dart';

import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/peers.dart';
import '../src/server.dart';
import '../src/waiting_songs.dart';

void main() {
  late Directory tmp, drive;
  Ffmpeg? ffmpeg;
  setUpAll(() async => ffmpeg = await Ffmpeg.find());
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('music_away');
    drive = Directory('${tmp.path}/drive/Music')..createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<CompanionServer> computer(String name, {String? receive}) async {
    final settings = Settings.load(MaiAnHome('${tmp.path}/$name'))
      ..set('receive_dir', receive ?? '${tmp.path}/$name-in');
    final s = CompanionServer(
      home: MaiAnHome('${tmp.path}/$name'),
      settings: settings,
      port: 0,
      deviceName: name,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      headless: receive != null,
      ffmpeg: ffmpeg,
    )..notifier = (_, _) {};
    await s.start();
    s.layout.setChoice('independent', quality: FormatProfile.original);
    addTearDown(s.stop);
    return s;
  }

  Future<File> song(String name, {String? dir}) async {
    final path = '${dir ?? drive.path}/$name';
    final r = await Process.run(ffmpeg!.path, [
      ...['-v', 'error', '-f', 'lavfi', '-i'],
      'anoisesrc=d=8:c=pink:r=44100:seed=${name.hashCode & 0xffff}',
      ...['-ac', '2', '-metadata', 'title=${name.split('.').first}'],
      ...['-metadata', 'artist=Björk', '-metadata', 'album=Post'],
      ...name.endsWith('flac')
          ? ['-c:a', 'flac', '-sample_fmt', 's16']
          : ['-c:a', 'libmp3lame', '-b:a', '128k'],
      path,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return File(path);
  }

  Future<void> waitFor(bool Function() ok, String what) async {
    final sw = Stopwatch()..start();
    while (!ok()) {
      if (sw.elapsed > const Duration(seconds: 15)) fail('Never: $what');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// Makes the scanned music folder of [s] a drive that can be unplugged.
  void onDrive(CompanionServer s) => s.home.catalogue.db.execute(
    "UPDATE locations SET kind = 'drive' WHERE root = ?",
    [drive.path],
  );
  void unplug() => drive.parent.renameSync('${tmp.path}/unplugged');
  void plugIn() =>
      Directory('${tmp.path}/unplugged').renameSync('${tmp.path}/drive');

  test(
    'songs play from the quick copies while the drive is away',
    () async {
      if (ffmpeg == null || !ffmpeg!.makes(FormatProfile.opus192)) {
        return markTestSkipped('needs ffmpeg with Opus');
      }
      await song('Army of Me.flac');
      final mp3 = await song('Hyperballad.mp3');
      final mp3Size = mp3.lengthSync();
      final server = await computer('server', receive: drive.path);
      final player = await computer('player');
      final id = server.locations.add(drive.path, scanNow: false);
      await server.locations.scan(id);
      final db = server.home.catalogue.db;
      await waitFor(
        () => db
            .select(
              'SELECT 1 FROM files WHERE sha256 IS NULL AND location_id=$id',
            )
            .isEmpty,
        'the files are hashed',
      );
      onDrive(server);
      server.setQuickCopies(true);
      await waitFor(
        () => server.quick.done == 2 && server.quick.waits == null,
        'both copies',
      );
      expect(server.quick.toPage(), containsPair('songs', 2));

      final p = await player.peers.add('127.0.0.1:${server.port}', server.pin);
      await player.peers.syncAll();
      final peer = player.peers.all.single;
      expect(p, isNotNull);
      String uid(String title) =>
          player.home.catalogue.db.select(
                'SELECT uid FROM songs WHERE title = ?',
                [title],
              ).single['uid']
              as String;
      ({String? sha, String path}) of(String title) {
        final r = db.select(
          'SELECT f.sha256, f.path FROM files f JOIN songs s ON s.id = f.song_id '
          'WHERE s.title = ?',
          [title],
        ).single;
        return (sha: r['sha256'] as String?, path: r['path'] as String);
      }

      Future<({List<int> bytes, int total, String? sha})> ask(
        String title, {
        String? as,
        bool background = false,
      }) => player.peers.fetchRange(
        peer,
        sha: of(title).sha,
        path: of(title).path,
        start: 0,
        end: 999,
        as: as,
        background: background,
      );
      final away = isA<PeerError>().having((e) => e.status, 'status', 423);

      // With the drive there, the original is sent.
      expect((await ask('Army of Me')).sha, of('Army of Me').sha);

      // The page and the phone are told of each disk; with the drive away it
      // still says what is on it, and only that one is away.
      await server.places.look();
      expect(server.places.last.single['songs'], 2);

      unplug();
      await server.places.look();
      final disks = server.places.last;
      final gone = disks.singleWhere((d) => d['here'] == false);
      expect((gone['drive'], gone['songs']), (true, 2));
      expect(gone['types'], {'FLAC': 1, 'MP3': 1});
      expect(gone, isNot(contains('free')));
      final own = disks.singleWhere((d) => !d.containsKey('name'));
      expect((own['here'], own['songs']), (true, 0));
      expect(own, isNot(contains('copies')));
      expect(own['total'], greaterThan(0));
      await expectLater(ask('Army of Me'), throwsA(away));
      // What a device keeps is made from the original only.
      await expectLater(
        ask('Army of Me', as: 'opus_192k', background: true),
        throwsA(away),
      );
      final opus = await ask('Army of Me', as: 'opus_192k');
      expect(ascii.decode(opus.bytes.sublist(4, 8)), 'ftyp');
      expect(opus.total, closeTo(8 * 24000, 8000));
      // The MP3 is small already: its copy is the very file.
      final same = await ask('Hyperballad');
      expect((same.total, same.sha), (mp3Size, of('Hyperballad').sha));

      // The player gets the smaller copy without being told anything.
      final r = await player.playback.prepare(
        'song:${uid('Army of Me')}',
        can: {'flac', 'opus', 'mp3'},
      );
      expect(r['error'], isNull);
      expect((r['format'], r['optimised']), ('opus', true), reason: '$r');

      // And the server's own page plays it from there.
      final page = server.playback
          .resolve(['song:${uid('Army of Me')}'], {'flac', 'opus'})
          .single;
      expect((page['format'], page['from']), ('opus', 'mac'));
      expect(
        (await server.playback.fileFor(page['file']! as int))!.path,
        startsWith(server.quick.dir.path),
      );
      // A round while it is away keeps them, also when the household wants
      // another format now: it can't be made without the drive.
      server.shareSetting(SharedSetting.smallerFormat, 'mp3_192k');
      await server.quick.run();
      expect((await ask('Army of Me', as: 'opus_192k')).total, opus.total);
      final mp3Away = await ask('Army of Me', as: 'mp3_192k');
      expect(mp3Away.total, closeTo(8 * 24000, 8000));

      plugIn();
      await server.quick.run();
      expect((server.quick.done, server.quick.waits), (2, null));
      final small = [
        for (final f in server.quick.dir.listSync())
          if (f is File) f.path.split('.').last,
      ];
      expect(small..sort(), ['mp3', 'mp3']);
      expect((await ask('Army of Me')).sha, of('Army of Me').sha);
      server.setQuickCopies(false);
      await server.quick.run();
      expect(server.quick.dir.existsSync(), isFalse);
      expect(mp3.existsSync(), isTrue);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'a song sent while the drive is away waits, then moves to it',
    () async {
      if (ffmpeg == null) return markTestSkipped('needs ffmpeg');
      await song('Army of Me.flac');
      final sent = await song('Isobel.flac', dir: tmp.path);
      final server = await computer('server', receive: drive.path);
      final id = server.locations.add(drive.path, scanNow: false);
      await server.locations.scan(id);
      onDrive(server);
      unplug();
      final token = server.keys.issue(name: 'Phone', uid: 'pixel');
      final c = HttpClient();
      addTearDown(() => c.close(force: true));
      Future<Map<String, Object?>> send() async {
        final q = await c.postUrl(
          Uri.parse('http://127.0.0.1:${server.port}/api/v1/tracks/receive'),
        );
        q.headers
          ..set('authorization', 'Bearer $token')
          ..set('x-link-protocol', '$minPhoneLink')
          ..set('content-type', 'multipart/form-data; boundary=x');
        final meta = {
          'artist': 'Björk',
          'album': 'Post',
          'size': sent.lengthSync(),
        };
        q
          ..add(
            utf8.encode(
              '--x\r\nContent-Disposition: form-data; name="meta"\r\n\r\n'
              '${jsonEncode(meta)}\r\n--x\r\nContent-Disposition: form-data; '
              'name="file"; filename="Isobel.flac"\r\n\r\n',
            ),
          )
          ..add(sent.readAsBytesSync())
          ..add(utf8.encode('\r\n--x--\r\n'));
        final r = await q.close();
        final body = await utf8.decodeStream(r);
        expect(r.statusCode, 200, reason: body);
        return jsonDecode(body) as Map<String, Object?>;
      }

      final first = await send();
      expect(first['path'], startsWith(server.waiting.dir.path));
      expect((await send())['duplicate'], isTrue);
      expect(server.waiting.length, 1);
      expect(await server.waiting.settle(), 0);
      expect(drive.existsSync(), isFalse, reason: 'nothing made in its place');

      plugIn();
      await server.waiting.settle();
      await waitFor(() => server.waiting.length == 0, 'it moved');
      final at = File('${drive.path}/Björk/Post/Isobel.flac');
      expect(at.readAsBytesSync(), sent.readAsBytesSync());
      expect(server.waiting.dir.existsSync(), isFalse);
      await waitFor(
        () => server.home.catalogue.db
            .select("SELECT 1 FROM songs WHERE title = 'Isobel'")
            .isNotEmpty,
        'it is in the library',
      );
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'waiting songs: a name taken on the drive is never written over',
    () async {
      var gone = true;
      var kept = <Object?>[];
      final landed = <(String, String?)>[];
      final w = WaitingSongs(
        Directory('${tmp.path}/waiting'),
        away: () => gone,
        to: () => drive.path,
        landed: (path, uid) => landed.add((path, uid)),
        load: () => kept,
        save: (all) => kept = all,
      );
      void come(String name, String bytes) {
        final f = File('${w.root}/$name')
          ..createSync(recursive: true)
          ..writeAsStringSync(bytes);
        expect(w.add(f.path, uid: name), isTrue);
      }

      come('a.flac', 'new');
      come('b.flac', 'same');
      File('${drive.path}/a.flac').writeAsStringSync('old');
      File('${drive.path}/b.flac').writeAsStringSync('same');
      expect(w.add('${drive.path}/a.flac'), isFalse);
      gone = false;
      expect(w.root, drive.path);
      expect(await w.settle(), 2);
      expect(File('${drive.path}/a.flac').readAsStringSync(), 'old');
      expect(File('${drive.path}/a (2).flac').readAsStringSync(), 'new');
      expect(landed, [
        ('${drive.path}/a (2).flac', 'a.flac'),
        ('${drive.path}/b.flac', 'b.flac'),
      ]);
      expect(kept, isEmpty);
    },
  );
}
