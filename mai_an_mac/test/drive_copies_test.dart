// Each drive decides what it holds (5.3): real files in temporary folders
// that stand for drives, a real Companion.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:mai_an_core/catalogue.dart';

import '../src/drive_rules.dart';
import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/os/os.dart';
import '../src/os/os_linux.dart';
import '../src/server.dart';

/// A computer whose own disk is [root], with drives mounted in folders of it.
class _Os extends LinuxOs {
  _Os(this.root, this.mounts);
  final String root;
  final Map<String, String> mounts;
  final free = <String, int>{};

  @override
  String? mountOf(String path) {
    for (final m in mounts.keys) {
      if ((path == m || path.startsWith('$m/')) && Directory(m).existsSync()) {
        return m;
      }
    }
    return root;
  }

  @override
  bool isDrivePath(String path) =>
      mounts.keys.any((m) => path == m || path.startsWith('$m/'));
  @override
  String? diskName(String mount) => mounts[mount];
  @override
  String? volumeId(String path) => null;
  @override
  Future<({int free, int total})?> diskSpace(String path) async =>
      (free: free[mountOf(path)] ?? 500000000000, total: 1000000000000);
}

void main() {
  late Directory tmp;
  late _Os os;
  Ffmpeg? ffmpeg;
  late CompanionServer s;
  late Catalogue cat;
  setUpAll(() async => ffmpeg = await Ffmpeg.find());

  String music(String drive) => '${tmp.path}/$drive/Music';

  Future<void> start() async {
    final home = MaiAnHome('${tmp.path}/home', musicDir: '${tmp.path}/own');
    final settings = Settings.load(home)..set('receive_dir', '${tmp.path}/own');
    s = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      deviceName: 'desk',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      ffmpeg: ffmpeg,
    )..notifier = (_, _) {};
    await s.start();
    cat = s.home.catalogue;
  }

  setUp(() async {
    tmp = Directory(
      Directory.systemTemp.createTempSync('drives').resolveSymbolicLinksSync(),
    );
    for (final d in ['one', 'two']) {
      Directory(music(d)).createSync(recursive: true);
    }
    HostOs.current = os = _Os(tmp.path, {
      '${tmp.path}/one': 'One Touch',
      '${tmp.path}/two': 'Stick',
    });
    await start();
  });
  tearDown(() async {
    await s.stop();
    HostOs.current = HostOs.detect();
    tmp.deleteSync(recursive: true);
  });

  Future<File> song(String path, {int seconds = 4, int bits = 16}) async {
    final f = File('${music('one')}/$path')..parent.createSync(recursive: true);
    final name = path.split('/').last;
    final r = await Process.run(ffmpeg!.path, [
      ...['-v', 'error', '-y', '-f', 'lavfi', '-i'],
      'anoisesrc=d=$seconds:c=pink:r=44100:seed=${name.hashCode & 0xffff}',
      ...['-ac', '2', '-metadata', 'title=${name.split('.').first}'],
      ...['-metadata', 'artist=Björk', '-metadata', 'album=Post'],
      ...name.endsWith('flac')
          ? ['-c:a', 'flac', '-sample_fmt', 's$bits']
          : ['-c:a', 'libmp3lame', '-b:a', '128k'],
      f.path,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return f;
  }

  /// Here, not in the Companion's isolate: that one doesn't know these drives.
  void scan(int id) {
    final r = scanLocation(cat, id);
    expect(r.offline, isFalse);
  }

  Future<void> add(String drive) async {
    final id = s.locations.add(music(drive), scanNow: false);
    scan(id);
    // Its name is known from when it was there.
    s.drives.list();
  }

  MusicDrive drive(String? name) =>
      s.drives.list().singleWhere((d) => d.name == name);

  Future<Map<String, Object?>> ask(String? name, Map<String, Object?> b) =>
      s.driveControl.ask({'key': drive(name).key, ...b});

  /// A lookup, `clean` or `check`, to its end.
  Future<Map<String, Object?>> look(String? name, String what) async {
    await ask(name, {'do': 'look', 'what': what});
    while (true) {
      final l = (await ask(name, {'do': 'looked'}))[what]! as Map;
      if (l['running'] != true) return l.cast();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  String place(String name) => KeepRule.place(drive(name).uids.first);
  String uid(String title) =>
      cat.db.select('SELECT uid FROM songs WHERE title = ?', [
            title,
          ]).single['uid']
          as String;

  /// The music on a drive: its path there, and its type in the catalogue.
  Map<String, String> on(String? name, {bool check = true}) {
    final d = drive(name);
    final listed = {
      if (d.ids.isNotEmpty)
        for (final r in cat.db.select(
          'SELECT path, codec FROM files WHERE location_id IN '
          '(${d.ids.join(',')}) ORDER BY path',
        ))
          r['path'] as String: '${r['codec']}'.toUpperCase(),
    };
    final found = {
      for (final root in d.folders)
        if (Directory(root).existsSync())
          for (final f in Directory(root).listSync(recursive: true))
            if (f is File) f.path.substring(root.length + 1),
    };
    if (d.here && check)
      expect(found, listed.keys.toSet(), reason: 'on disk: $name');
    return listed;
  }

  /// Set a rule and let it run to its end.
  Future<void> rule(String? name, Map<String, Object?> r) async {
    await ask(name, {'do': 'rule', ...r});
    await s.copies.run();
  }

  bool ready() {
    if (ffmpeg != null && ffmpeg!.makes(FormatProfile.opus192)) return true;
    markTestSkipped('needs ffmpeg with Opus');
    return false;
  }

  void unplug(String d) =>
      Directory('${tmp.path}/$d').renameSync('${tmp.path}/$d-away');
  void plugIn(String d) =>
      Directory('${tmp.path}/$d-away').renameSync('${tmp.path}/$d');

  test('the own disk mirrors a drive, smaller: normal music files that play '
      'while it is away, in any type asked for', () async {
    if (!ready()) return;
    final flac = await song('Post/Army of Me.flac');
    await song('Hyperballad.mp3');
    await add('one');
    await rule(null, {
      'from': 'same',
      'of': place('One Touch'),
      'format': 'opus_192k',
    });
    expect(on(null), {
      'Post/Army of Me.m4a': 'OPUS',
      // Small already: the very file.
      'Hyperballad.mp3': 'MP3',
    });
    final f = drive(null).folders.single;
    final tags = await Process.run(ffmpeg!.probe!, [
      ...['-v', 'error', '-show_entries', 'format_tags=title,artist'],
      '$f/Post/Army of Me.m4a',
    ]);
    expect('${tags.stdout}', allOf(contains('Army of Me'), contains('Björk')));
    // A scan changes nothing: Opus in an .m4a stays Opus, and no song twice.
    scan(drive(null).ids.single);
    expect(on(null)['Post/Army of Me.m4a'], 'OPUS');
    expect(cat.db.select('SELECT 1 FROM songs'), hasLength(2));
    expect(drive(null).key, MusicDrive.ownKey);
    await s.places.look();
    expect(
      [for (final p in s.places.last) (p['name'], p['rule_label'])],
      [(null, 'Mirror of One Touch'), ('One Touch', 'Independent')],
    );

    unplug('one');
    final page = s.playback
        .resolve(['song:${uid('Army of Me')}'], {'flac', 'opus'})
        .single;
    expect((page['format'], page['from']), ('opus', 'mac'));
    plugIn('one');

    // Other types: what was made is made again, from the lossless file.
    for (final (format, ext, codec) in [
      ('aac_256k', 'm4a', 'AAC'),
      ('mp3_320k', 'mp3', 'MP3'),
      ('opus_256k', 'm4a', 'OPUS'),
      ('original', 'flac', 'FLAC'),
    ]) {
      await rule(null, {'format': format});
      expect(on(null), {
        'Post/Army of Me.$ext': codec,
        'Hyperballad.mp3': 'MP3',
      }, reason: format);
    }
    expect(
      File('$f/Post/Army of Me.flac').readAsBytesSync(),
      flac.readAsBytesSync(),
    );
    // A lossless copy Mai An made too, while the other drive has the song
    // lossless.
    await rule(null, {'format': 'opus_192k'});
    expect(on(null)['Post/Army of Me.m4a'], 'OPUS');
    expect(on(null)['Post/Army of Me.m4a'], 'OPUS');
    expect(flac.existsSync(), isTrue);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('a copy goes only once its song is deleted from the library; files '
      'Mai An did not put there never do', () async {
    if (!ready()) return;
    final first = await song('Army of Me.flac');
    await song('Isobel.flac');
    await add('one');
    await rule(null, {
      'from': 'same',
      'of': place('One Touch'),
      'format': 'opus_192k',
    });
    expect(on(null).keys, ['Army of Me.m4a', 'Isobel.m4a']);

    // Gone from the drive it mirrors, and only from there.
    first.deleteSync();
    scan(drive('One Touch').ids.single);
    await s.copies.run();
    expect(on(null), contains('Army of Me.m4a'));

    // Deleted on another device: a sync takes the song, and the files stay
    // where they are, but for the copy made here.
    final isobel = cat.songIdByUid(uid('Isobel'))!;
    cat.removeSong(isobel, forget: true);
    final own = drive(null).folders.single;
    final mine = File('$own/Mine.txt')..writeAsStringSync('x');
    await s.copies.run();
    expect(File('$own/Isobel.m4a').existsSync(), isFalse);
    expect(File('${music('one')}/Isobel.flac').existsSync(), isTrue);
    expect(mine.existsSync(), isTrue);
    mine.deleteSync();
    expect(on(null).keys, ['Army of Me.m4a']);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('unplugged midway: it waits, says for what, and goes on; a full disk '
      'stops it', () async {
    if (!ready()) return;
    await song('A.flac');
    await song('B.flac');
    await add('one');
    await add('two');
    unplug('one');
    await rule('Stick', {'from': 'same', 'of': place('One Touch')});
    expect(on('Stick'), isEmpty);
    expect(s.copies.work[drive('Stick').key]!.toJson(), {
      'left': 2,
      'waits': "One Touch isn't connected",
    });
    plugIn('one');
    os.free['${tmp.path}/two'] = 1000100000;
    await s.copies.run();
    expect(on('Stick'), isEmpty);
    expect(
      s.copies.work[drive('Stick').key]!.waits,
      startsWith('Stick is nearly full'),
    );
    os.free.clear();
    await s.copies.run();
    expect(on('Stick'), {'A.flac': 'FLAC', 'B.flac': 'FLAC'});
    expect(s.copies.work[drive('Stick').key]!.toJson(), {'left': 0});
    // With the target away nothing is made in its place.
    unplug('two');
    await s.copies.run();
    expect(Directory('${tmp.path}/two').existsSync(), isFalse);
    expect(drive('Stick').here, isFalse);
    plugIn('two');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('copied once: said beforehand, goes on after a restart, and is left '
      'alone by the rule', () async {
    if (!ready()) return;
    for (final t in ['A', 'B', 'C']) {
      await song('$t.flac');
    }
    await add('one');
    await add('two');
    final what = {'what': place('One Touch'), 'format': 'mp3_192k'};
    final plan = await ask('Stick', {'do': 'once', 'check': true, ...what});
    expect((plan['songs'], plan['have'], plan['full']), (3, 0, null));
    expect(plan['bytes'], closeTo(3 * 4 * 24000, 30000));
    expect(s.copies.jobs(), isEmpty);
    await ask('Stick', {'do': 'once', ...what});
    expect(s.copies.jobs().single.title, 'From One Touch');

    await s.stop();
    await start();
    expect(s.copies.jobs().single.songs, hasLength(3));
    await s.copies.run();
    expect(on('Stick'), {'A.mp3': 'MP3', 'B.mp3': 'MP3', 'C.mp3': 'MP3'});
    expect(s.copies.jobs(), isEmpty);
    await expectLater(
      ask('Stick', {'do': 'once', ...what}),
      throwsA(isA<StateError>()),
    );
    // Another song on the drive later isn't copied, and another quality
    // makes nothing again.
    await song('D.flac');
    scan(drive('One Touch').ids.single);
    await rule('Stick', {'format': 'opus_192k'});
    expect(on('Stick'), hasLength(3));
    // Nor does a rule take them for its own.
    await rule('Stick', {'from': 'same', 'of': place('One Touch')});
    expect(on('Stick'), {
      'A.mp3': 'MP3',
      'B.mp3': 'MP3',
      'C.mp3': 'MP3',
      'D.m4a': 'OPUS',
    });
  }, timeout: const Timeout(Duration(seconds: 60)));

  test(
    'a playlist is followed as it changes',
    () async {
      if (!ready()) return;
      for (final t in ['A', 'B', 'C']) {
        await song('$t.mp3');
      }
      await add('one');
      await add('two');
      cat.db.execute(
        "INSERT INTO playlists (uid, name, created) VALUES ('pl', 'Run', 1)",
      );
      void put(String title) => cat.db.execute(
        'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
        'VALUES (?, 1, ?, 1)',
        ['e$title', cat.songIdByUid(uid(title))],
      );
      put('B');
      await rule('Stick', {
        'playlists': ['pl', 'unknown'],
      });
      expect(on('Stick').keys, ['B.mp3']);
      put('C');
      await s.copies.run();
      expect(on('Stick').keys, ['B.mp3', 'C.mp3']);
      // Taken out of the playlist, a song stays until it is cleaned up.
      cat.db.execute("DELETE FROM playlist_entries WHERE uid = 'eB'");
      await s.copies.run();
      expect(on('Stick').keys, ['B.mp3', 'C.mp3']);
      while (await s.hasher.tick()) {}
      final could =
          (await look('Stick', 'clean'))['result']! as Map<String, Object?>;
      expect(could['files'], 1);
      expect(could['where'], {'One Touch': 1});
      await ask('Stick', {'do': 'clean'});
      expect(on('Stick').keys, ['C.mp3']);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test('clean up: never what would come back, nor the last lossless file, '
      'nor while the other drive is away', () async {
    if (!ready()) return;
    await song('A.flac');
    await add('one');
    await add('two');
    await rule('Stick', {
      'from': 'same',
      'of': place('One Touch'),
      'format': 'opus_192k',
    });
    await expectLater(
      ask('Stick', {'do': 'look', 'what': 'clean'}),
      throwsA(isA<StateError>()),
    );
    await rule('Stick', {'from': 'chosen'});
    Future<Object?> found(String drive) async =>
        ((await look(drive, 'clean'))['result']! as Map)['files'];
    // The FLAC stays: what the stick has is a smaller copy of it.
    expect(await found('One Touch'), 0);
    unplug('one');
    expect(await found('Stick'), 0);
    plugIn('one');
    final l = (await look('Stick', 'clean'))['result']! as Map;
    expect(l['files'], 1);
    expect(l['where'], {'One Touch': 1});
    expect(
      (l['songs'] as List).single,
      allOf(containsPair('title', 'A'), containsPair('artist', 'Björk')),
    );
    expect(l.containsKey('ids'), isFalse);
    expect(on('Stick'), hasLength(1), reason: 'looking deletes nothing');
    // The other drive left after the look: nothing goes.
    unplug('one');
    expect((await ask('Stick', {'do': 'clean'}))['files'], 0);
    plugIn('one');
    await expectLater(
      ask('Stick', {'do': 'clean'}),
      throwsA(isA<StateError>()),
      reason: 'only what a look found',
    );
    await look('Stick', 'clean');
    expect((await ask('Stick', {'do': 'clean'}))['files'], 1);
    expect(on('Stick'), isEmpty);
    expect(on('One Touch'), hasLength(1));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a song only another device holds comes straight to the drive that '
      'asks for it; a phone can ask, others cannot', () async {
    if (!ready()) return;
    await song('A.flac');
    await add('two');
    final far = CompanionServer(
      home: MaiAnHome('${tmp.path}/far', musicDir: '${tmp.path}/far-in'),
      settings: Settings.load(MaiAnHome('${tmp.path}/far')),
      port: 0,
      deviceName: 'laptop',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      ffmpeg: ffmpeg,
    )..notifier = (_, _) {};
    await far.start();
    addTearDown(far.stop);
    final at = far.locations.add(music('one'), scanNow: false);
    scanLocation(far.home.catalogue, at);
    far.home.catalogue.db.execute('UPDATE locations SET device = ?', [
      far.home.sync.deviceUid,
    ]);
    while (await far.hasher.tick()) {}
    await s.peers.add('127.0.0.1:${far.port}', far.pin);
    await s.peers.syncAll();
    expect(uid('A'), isNotEmpty);

    final c = HttpClient();
    addTearDown(() => c.close(force: true));
    Future<(int, Map<String, Object?>)> post(
      String token,
      Map<String, Object?> body,
    ) async {
      final q = await c.postUrl(
        Uri.parse('http://127.0.0.1:${s.port}/api/v1/drives'),
      );
      q.headers
        ..set('authorization', 'Bearer $token')
        ..set('x-link-protocol', '$minPhoneLink')
        ..contentType = ContentType.json;
      q.write(jsonEncode(body));
      final r = await q.close();
      return (
        r.statusCode,
        (jsonDecode(await utf8.decodeStream(r)) as Map).cast<String, Object?>(),
      );
    }

    final body = {
      'key': drive('Stick').key,
      'do': 'rule',
      'from': 'same',
      'of': KeepRule.device(far.home.sync.deviceUid),
      'format': 'opus_192k',
    };
    final other = s.keys.issue(name: 'Laptop', uid: 'l', kind: 'computer');
    expect((await post(other, body)).$1, 403);
    expect((await post('nobody', body)).$1, isNot(200));
    final phone = s.keys.issue(name: 'Phone', uid: 'pixel');
    expect((await post(phone, {...body, 'from': 'nothing'})).$1, 400);
    final r = await post(phone, body);
    expect((r.$1, r.$2['rule_label']), (200, 'Mirror of laptop'));
    await s.copies.run();
    final sw = Stopwatch()..start();
    File? came;
    while (came == null && sw.elapsed < const Duration(seconds: 20)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      came = Directory(music('two'))
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.m4a'))
          .firstOrNull;
    }
    expect(came, isNotNull);
    final rel = came!.path.substring(music('two').length + 1);
    expect(
      s.copies.madeAt(drive('Stick').uids.first, rel)?.format,
      FormatProfile.opus192,
    );
    expect(Directory('${tmp.path}/own').existsSync(), isFalse);
    expect(s.copies.fetchTo, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('check this drive: a damaged, a missing, a doubled and a lossy-only '
      'song, and nothing else; each is put right when asked', () async {
    if (!ready()) return;
    for (final t in ['A', 'B', 'C', 'D', 'E']) {
      await song('$t.flac');
    }
    await song('L.mp3');
    await add('one');
    await add('two');
    await rule('Stick', {'from': 'same', 'of': place('One Touch')});
    await rule('Stick', {'from': 'chosen'});
    for (final f in Directory(music('two')).listSync()) {
      // To the second: all that can be put back here.
      if (f is File) f.setLastModifiedSync(DateTime(2026, 5, 4, 3, 2, 1));
    }
    scan(drive('Stick').ids.single);
    while (await s.hasher.tick()) {}
    Map<Object?, Object?> n(Map<String, Object?> l) => {
      for (final e in (l['result']! as Map).entries)
        e.key: e.value is Map ? (e.value as Map)['n'] : e.value,
    };
    expect(n(await look('Stick', 'check')), {'seen': 6, 'lossy': 1});

    File there(String t) => File('${music('two')}/$t.flac');
    final was = there('A').readAsBytesSync(), at = there('A').statSync();
    there('A')
      ..writeAsBytesSync([...was]..[was.length ~/ 2] ^= 0xff)
      ..setLastModifiedSync(at.modified);
    there('B').deleteSync();
    // The song twice, the second as the phone would have it.
    (await song('C.mp3')).renameSync('${music('two')}/C.mp3');
    scan(drive('Stick').ids.single);
    // Scanned: the file that is gone left the library. Here it has not yet.
    final cid = cat.db.select('SELECT song_id FROM files WHERE path = ?', [
      'C.mp3',
    ]).single['song_id'];
    expect(cid, cat.songIdByUid(uid('C')), reason: 'one song, two files');
    there('D').deleteSync();

    final l = await look('Stick', 'check');
    expect(n(l), {
      'seen': 6,
      'damaged': 1,
      'missing': 1,
      'doubles': 1,
      'lossy': 1,
    });
    String name(String what) =>
        '${(((l['result']! as Map)[what] as Map)['songs'] as List).single['title']}';
    expect(
      [for (final t in DriveTrouble.values) name(t.name)],
      ['A', 'D', 'C', 'L'],
    );
    // Kept over a restart; found again the same.
    await s.stop();
    await start();
    s.drives.list();
    expect(
      n(
        (await ask('Stick', {'do': 'looked'}))['check']!
            as Map<String, Object?>,
      ),
      n(l),
    );
    expect(n(await look('Stick', 'check')), n(l));

    expect((await ask('Stick', {'do': 'mend', 'what': 'damaged'}))['done'], 1);
    expect(there('A').readAsBytesSync(), was);
    expect(
      (await ask('Stick', {'do': 'mend', 'what': 'missing'}))['coming'],
      1,
    );
    await s.copies.run();
    expect(there('D').existsSync(), isTrue);
    expect((await ask('Stick', {'do': 'mend', 'what': 'doubles'}))['done'], 1);
    expect(File('${music('two')}/C.mp3').existsSync(), isFalse);
    expect(there('C').existsSync(), isTrue);
    await expectLater(
      ask('Stick', {'do': 'mend', 'what': 'lossy'}),
      throwsA(isA<StateError>()),
    );
    expect(n(await look('Stick', 'check')), {'seen': 5, 'lossy': 1});
    expect(
      on('One Touch'),
      hasLength(6),
      reason: 'the other drive is as it was',
    );

    // Unplugged, nothing is missing.
    unplug('two');
    await expectLater(
      ask('Stick', {'do': 'look', 'what': 'check'}),
      throwsA(isA<StateError>()),
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('Immutable: a drive of FLAC files stays one, whatever is chosen '
      'elsewhere', () async {
    if (!ready()) return;
    final a = await song('A.flac'), b = await song('B.flac');
    final bytes = {
      for (final f in [a, b]) f.path: f.readAsBytesSync(),
    };
    await add('one');
    // One song with no lossless file, on the own disk.
    final own = Directory('${tmp.path}/own')..createSync();
    final lossy = await song('M.mp3');
    lossy
      ..copySync('${own.path}/M.mp3')
      ..deleteSync();
    s.locations.ensureFolder(own.path);
    scan(drive(null).ids.single);
    await ask('One Touch', {'do': 'receive'});
    await ask('One Touch', {'do': 'fixed', 'accepts': 'auto'});
    expect(s.drives.fixedOf(drive('One Touch')), KeepFixed.lossless);
    void same(String why) {
      expect(on('One Touch'), {
        'A.flac': 'FLAC',
        'B.flac': 'FLAC',
      }, reason: why);
      for (final f in bytes.entries) {
        expect(File(f.key).readAsBytesSync(), f.value, reason: why);
      }
    }

    // Every song of the library, but the one that has no FLAC.
    await rule('One Touch', {'from': 'all'});
    same('a mirror of the whole library');
    expect(s.copies.work[drive('One Touch').key]!.toJson(), {
      'left': 0,
      'passed': 1,
    });
    await s.places.look();
    expect(s.places.last.last, containsPair('fixed', 'lossless'));

    // The own disk changes its mind; its copies are made again, these not.
    for (final f in ['opus_192k', 'aac_256k']) {
      await rule(null, {'from': 'same', 'of': place('One Touch'), 'format': f});
      same('the other drive in $f');
    }
    expect(on(null)['A.m4a'], 'AAC');

    // Asked for outright.
    await expectLater(
      ask('One Touch', {'do': 'rule', 'format': 'aac_256k'}),
      throwsA(isA<StateError>()),
    );
    expect(() => s.layout.format = FormatProfile.aac256, throwsStateError);
    expect(s.layout.format, FormatProfile.original);
    await s.copies.run();
    same('another quality for new songs');
    // The song menu converts the copy on the other drive, or nothing.
    final only = drive('One Touch').ids.toSet();
    expect(
      () => s.convertLibrary(
        [uid('A')],
        {'format': 'mp3_320k', 'confirm': true},
        at: only,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'says',
          contains('Immutable'),
        ),
      ),
    );
    final once = await ask('One Touch', {
      'do': 'once',
      'check': true,
      'what': 'loc:${drive(null).uids.single}',
      'format': 'aac_256k',
    });
    expect((once['songs'], once['have'], once['passed']), (0, 2, 1));

    // A FLAC is lost while its small copy stays: that one doesn't come back
    // in its place.
    b.deleteSync();
    scan(drive('One Touch').ids.single);
    await s.copies.run();
    expect(on('One Touch'), {'A.flac': 'FLAC'});
    b.writeAsBytesSync(bytes[b.path]!);
    scan(drive('One Touch').ids.single);

    // What is saved there without being lossless goes to the own disk.
    final came = File('${music('one')}/Björk/New.mp3')
      ..parent.createSync(recursive: true);
    (await song('New.mp3')).renameSync(came.path);
    expect(s.settle(came.path), '${own.path}/Björk/New.mp3');
    expect(File('${own.path}/Björk/New.mp3').existsSync(), isTrue);
    expect(s.settle(a.path), a.path);
    came.parent.deleteSync();
    same('a download that is no FLAC');

    // The own disk keeps the quality it has.
    await expectLater(
      ask(null, {'do': 'fixed', 'accepts': 'lossless'}),
      throwsA(isA<ArgumentError>()),
    );
    await ask(null, {'do': 'fixed', 'accepts': 'quality'});
    expect(s.drives.fixedOf(drive(null)), KeepFixed.quality);
    await expectLater(
      ask(null, {'do': 'rule', 'format': 'opus_192k'}),
      throwsA(isA<StateError>()),
    );
    await s.copies.run();
    expect(on(null, check: false), {
      'A.m4a': 'AAC',
      'B.m4a': 'AAC',
      'M.mp3': 'MP3',
    });
    await ask(null, {'do': 'fixed', 'accepts': null});
    await ask('One Touch', {'do': 'fixed', 'accepts': null});
    expect(s.settle(a.path), a.path);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('a song a drive or a playlist asks for is said to come back when it is '
      'removed here', () async {
    final a = await song('A.mp3'), b = await song('B.mp3');
    expect(a.existsSync() && b.existsSync(), isTrue);
    await add('one');
    final ua = uid('A'), ub = uid('B');
    expect(s.copies.askedOn({ua, ub}), isEmpty);
    cat.db.execute(
      "INSERT INTO playlists (uid, name, created) VALUES ('pl', 'Gym', 1)",
    );
    cat.db.execute(
      'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
      "SELECT 'e', p.id, s.id, 0 FROM playlists p, songs s WHERE s.uid = ?",
      [ua],
    );
    final lists =
        (await s.driveControl.ask({'do': 'lists'}))['playlists']! as List;
    expect(lists.single, containsPair('name', 'Gym'));
    expect(lists.single, containsPair('songs', 1));
    await rule('One Touch', {
      'playlists': ['pl'],
    });
    expect(s.copies.askedOn({ua}), ['One Touch']);
    expect(s.copies.askedOn({ub}), isEmpty);
    await rule(null, {'from': 'same', 'of': place('One Touch')});
    expect(s.copies.askedOn({ub}), ["this computer's own disk"]);
  });

  test('the small copies kept out of sight become music files: the same '
      'sound, with tags and cover, and only where there is none', () async {
    if (!ready()) return;
    final cover = '${tmp.path}/cover.jpg';
    await Process.run(ffmpeg!.path, [
      ...['-v', 'error', '-f', 'lavfi', '-i', 'color=red:s=64x64'],
      ...['-frames:v', '1', cover],
    ]);
    final a = await song('Post/A.flac');
    await Process.run('mv', [a.path, '${a.path}.bare']);
    await Process.run(ffmpeg!.path, [
      ...['-v', 'error', '-f', 'flac', '-i', '${a.path}.bare', '-i', cover],
      ...['-map', '0', '-map', '1', '-c', 'copy'],
      ...['-disposition:v', 'attached_pic', a.path],
    ]);
    File('${a.path}.bare').deleteSync();
    await song('B.mp3');
    final c = await song('C.flac');
    await add('one');
    // C has a file of its own on this disk.
    Directory('${tmp.path}/own').createSync();
    c.copySync('${tmp.path}/own/C.flac');
    scan(s.locations.add('${tmp.path}/own', scanNow: false));
    while (await s.hasher.tick()) {}
    expect(cat.db.select('SELECT 1 FROM songs'), hasLength(3));

    s.setQuickCopies(true);
    await s.quick.run();
    expect(s.quick.done, 3);
    String sound(String path) =>
        '${Process.runSync(ffmpeg!.path, [
          ...['-v', 'error', '-i', path, '-map', '0:a', '-c', 'copy'],
          ...['-f', 'md5', '-'],
        ]).stdout}';
    final before = {
      for (final f in s.quick.dir.listSync().whereType<File>()) sound(f.path),
    };
    Map<String, Object?> facts() =>
        s.driveControl.facts(drive(null), s.drives.list());
    expect(facts(), isNot(contains('hidden')));
    final l = await ask(null, {'do': 'move', 'check': true});
    expect((l['songs'], l['beside'], l['into']), (3, 1, 'One Touch'));
    expect(s.quickMove.running, isFalse);

    // Without the drive there are no tags to give them: they wait, whole.
    unplug('one');
    await ask(null, {'do': 'move'});
    await s.quickMove.run();
    expect(s.quickMove.waits, "One Touch isn't connected");
    expect(s.quick.dir.listSync(), hasLength(2));
    plugIn('one');
    await s.quickMove.run();
    expect(on(null), {'C.flac': 'FLAC', 'B.mp3': 'MP3', 'Post/A.m4a': 'OPUS'});
    final m = '${tmp.path}/own/Post/A.m4a';
    expect(before, containsAll([sound(m), sound('${tmp.path}/own/B.mp3')]));
    final tags = await Process.run(ffmpeg!.probe!, [
      ...['-v', 'error', '-show_entries', 'format_tags=title,artist,album'],
      ...['-show_entries', 'stream=codec_name,duration', m],
    ]);
    expect(
      '${tags.stdout}',
      allOf([
        for (final t in ['title=A', 'Björk', 'Post', 'opus', 'mjpeg'])
          contains(t),
      ]),
    );
    expect(s.quick.dir.existsSync(), isFalse);
    expect(facts(), isNot(contains('hidden')));
    expect(facts()['rule_label'], 'Mirror of One Touch');
    expect(facts()['format_label'], FormatProfile.opus192.shortLabel);
    // New songs stay lossless: they land on the drive this one follows.
    expect(s.drives.receiving(s.drives.list()).name, 'One Touch');
    expect(s.layout.rule.format, FormatProfile.original);
    // Nothing is made again, and no more are kept out of sight.
    final at = File(m).lastModifiedSync();
    await s.copies.run();
    await s.quick.run();
    expect(File(m).lastModifiedSync(), at);
    expect(on(null), hasLength(3));
    expect(s.quick.dir.existsSync(), isFalse);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('mirror exceptions reveal songs on the internal drive not on One Touch '
      'and allow moving or deleting selected songs', () async {
    if (!ready()) return;
    await song('OnOneTouch.flac');
    await add('one');
    // Make One Touch lossless-only Immutable, and own disk an Opus 192 mirror
    // of One Touch.
    await ask('One Touch', {'do': 'fixed', 'accepts': 'lossless'});
    final oneOf = KeepRule.place(drive('One Touch').uids.first);
    await ask(null, {
      'do': 'rule',
      'from': 'same',
      'of': oneOf,
      'format': 'opus_192k',
    });
    await s.copies.run();

    // Add two exception songs onto the internal drive that are NOT on One Touch:
    // one lossless (movable to One Touch) and one lossy (cannot move to lossless-only One Touch).
    Directory('${tmp.path}/own').createSync(recursive: true);
    final ownFlac = await song('OwnOnly.flac');
    ownFlac.renameSync('${tmp.path}/own/OwnOnly.flac');
    final ownMp3 = await song('OwnLossy.mp3');
    ownMp3.renameSync('${tmp.path}/own/OwnLossy.mp3');
    // Ensure own folder is scanned.
    final ownLocs = drive(null).ids;
    if (ownLocs.isEmpty) {
      scan(s.locations.add('${tmp.path}/own', scanNow: false));
    } else {
      for (final id in ownLocs) {
        scan(id);
      }
    }
    while (await s.hasher.tick()) {}

    // Mirror exceptions are reported in facts, driveLooks.allExceptions, and stateOf.
    final ownFacts = s.driveControl.facts(drive(null), s.drives.list());
    expect(ownFacts['exceptions'], 2);
    final allExc = s.driveLooks.allExceptions();
    expect(allExc, hasLength(1));
    final exc = allExc.single;
    expect(exc['n'], 2);
    expect(exc['source_name'], 'One Touch');
    expect(exc['movable'], 1);
    expect(exc['lossy_only'], 1);
    final excSongs = (exc['songs'] as List).cast<Map>();
    final movableSong = excSongs.firstWhere((x) => x['title'] == 'OwnOnly');
    final lossySong = excSongs.firstWhere((x) => x['title'] == 'OwnLossy');
    expect(movableSong['can_move'], isTrue);
    expect(lossySong['can_move'], isFalse);
    expect(lossySong['why'], 'lossy_for_lossless');

    // Move the selected lossless exception song to One Touch.
    final moved = await ask(null, {
      'do': 'send',
      'ids': [movableSong['id']],
      'to': drive('One Touch').key,
      'move': true,
    });
    expect(moved['moved'], 1);
    expect(on('One Touch').keys, contains('OwnOnly.flac'));
    // Only the lossy song remains an exception now.
    expect(s.driveLooks.allExceptions().single['n'], 1);

    // Delete the remaining selected lossy exception from the internal drive.
    final del = await ask(null, {
      'do': 'delete',
      'ids': [lossySong['id']],
    });
    expect(del['done'], 1);
    expect(s.driveLooks.allExceptions(), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a choice made before drives had their own copies nothing between '
      'them, and moves with where new songs go', () async {
    if (!ready()) return;
    await song('A.flac');
    await add('one');
    s.layout.setChoice('mirror', quality: FormatProfile.original);
    await s.copies.run();
    expect(on(null), isEmpty);
    Future<List<(Object?, Object?)>> labels() async {
      await s.places.look();
      return [
        for (final p in s.places.last) (p['rule_label'], p['into'] ?? false),
      ];
    }

    const whole = 'Mirror of the whole library';
    expect(await labels(), [(whole, true), ('Independent', false)]);
    await ask('One Touch', {'do': 'receive'});
    expect(s.receiveDir, music('one'));
    expect(await labels(), [('Independent', false), (whole, true)]);
    await rule(null, {'from': 'same', 'of': place('One Touch')});
    await ask(null, {'do': 'receive'});
    expect(await labels(), [
      ('Mirror of One Touch', true),
      ('Independent', false),
    ]);
    expect(on(null), {'A.flac': 'FLAC'});
    await expectLater(
      ask('One Touch', {
        'do': 'rule',
        'from': 'same',
        'of': place('One Touch'),
      }),
      throwsA(isA<ArgumentError>()),
    );
  }, timeout: const Timeout(Duration(seconds: 60)));
}
