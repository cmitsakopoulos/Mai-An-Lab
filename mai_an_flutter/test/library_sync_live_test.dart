// 4.5, link protocol 3: the phone syncs its library with the real Mac program
// (../mai_an_mac) over the real HTTP endpoints. The phone's writes (a play, a
// playlist, a rename) arrive on the Mac, a Mac edit arrives on the phone, and
// a second round with nothing new moves nothing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/companion_library.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  final q = FakeTransferQueue();
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => q;
}

Future<void> _until(
  bool Function() cond, {
  Duration within = const Duration(seconds: 60),
  String? reason,
}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > within) fail(reason ?? 'timed out after $within');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  final canRun = Directory('../mai_an_mac').existsSync();
  late Directory dir;
  late LibraryRepository repo;
  Process? proc;
  late CompanionClient client;
  late int port;
  late LibrarySyncer syncer;
  var changed = 0;
  final out = StringBuffer();

  setUp(() async {
    NotificationBridge.instance = RecordingBridge();
    if (!canRun) return;
    dir = Directory.systemTemp.createTempSync('library_sync_live');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
        (
          "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
          const [],
        ),
        (
          'INSERT INTO tracks (id, album_id, title, track_num, path, '
              "duration, format) VALUES (1, 1, 'Alpha', 1, '/m/a.flac', 200, "
              "'flac')",
          const [],
        ),
      ],
    );
    await repo.createPlaylist('Calm');
    out.clear();
    proc = await Process.start('dart', [
      'run',
      'test/maian_without_keychain.dart',
      'serve',
      '--no-open',
      '--no-notify',
      '--no-announce',
      '--no-usb',
      '--no-trust-loopback',
      '--port',
      '0',
      '--ui-port',
      '0',
      '--udp-port',
      '0',
      '--pin',
      '4821',
      '--home',
      '${dir.path}/mac',
      '--receive-dir',
      '${dir.path}/recv',
      // Not this checkout's app: the state reads android/key.properties.
      '--flutter-project',
      '${dir.path}/app',
    ], workingDirectory: '../mai_an_mac');
    proc!.stdout.transform(utf8.decoder).listen(out.write);
    proc!.stderr.transform(utf8.decoder).listen(out.write);
    await _until(
      () => out.toString().contains('Waiting for the phone'),
      reason: 'maian did not start:\n$out',
    );
    expect('$out', contains('Phone app from  ${dir.path}/app\n'));
    final uiPort = int.parse(
      File('${dir.path}/mac/ui.port').readAsStringSync(),
    );
    final http = HttpClient();
    final req = await http.getUrl(
      Uri.parse('http://127.0.0.1:$uiPort/api/state'),
    );
    final state =
        jsonDecode(await utf8.decodeStream(await req.close()))
            as Map<String, Object?>;
    http.close();
    port = state['port']! as int;
    client = CompanionClient('127.0.0.1', port: port, deviceName: 'Pixel 8');
    await client.pair('4821');
    changed = 0;
    syncer = LibrarySyncer(
      repository: () => repo,
      deviceName: () async => 'Pixel 8',
      onChanged: () async => changed++,
    );
  });

  tearDown(() async {
    if (!canRun) return;
    proc?.kill(ProcessSignal.sigint);
    await proc?.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        proc?.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  /// The Mac's catalogue, read (and written) from here while it runs.
  Database macDb() {
    final db = sqlite3.open('${dir.path}/mac/catalogue.db');
    db.execute('PRAGMA busy_timeout = 5000');
    return db;
  }

  test('the phone\'s library reaches the Mac, a Mac edit reaches the phone, '
      'and a quiet round moves nothing', () async {
    if (!canRun) return;

    // First round: the phone's song, playlist and play go to the Mac.
    await repo.recordPlayback('/m/a.flac', 'played');
    await repo.recordPlayback('/m/a.flac', 'completed');
    final first = await syncer.run(client);
    expect(first, isNotNull, reason: '${syncer.lastError}\n$out');
    expect(first!.complete, isTrue);
    expect(first.pushed, greaterThan(0));
    expect(first.peerName, isNotEmpty);

    final mac = macDb();
    addTearDown(mac.close);
    expect(
      mac.select("SELECT title FROM songs WHERE title = 'Alpha'"),
      hasLength(1),
      reason: 'the phone\'s song is on the Mac',
    );
    expect(
      mac.select("SELECT name FROM playlists WHERE name = 'Calm'"),
      hasLength(1),
      reason: 'the phone\'s playlist is on the Mac',
    );
    final macPlays = mac.select('SELECT count(*) AS n FROM plays').single['n'];
    expect(macPlays, greaterThan(0), reason: 'the phone\'s plays arrived');

    // Each side's own record went over (5.0 D2.2): the household, with
    // no key among it.
    final devs = [
      for (final j in await repo.householdDevices()) DeviceRecord.fromJson(j),
    ];
    expect(devs.where((d) => d.isPhone).single.name, 'Pixel 8');
    expect(devs.where((d) => !d.isPhone), hasLength(1));
    expect(
      mac.select("SELECT role, can FROM devices WHERE kind = 'phone'").single,
      {'role': 'phone', 'can': '["play","send"]'},
    );

    // A quiet round: nothing in either direction.
    final quiet = await syncer.run(client);
    expect(quiet!.pulled, 0);
    expect(quiet.pushed, 0);
    expect(quiet.complete, isTrue);

    // A phone edit travels: a playlist rename.
    final calm = (await repo.allPlaylists('name')).single;
    await repo.updatePlaylist(calm.id, name: 'Evening');
    final second = await syncer.run(client);
    expect(second!.pushed, greaterThan(0));
    expect(
      mac.select("SELECT name FROM playlists WHERE name = 'Evening'"),
      hasLength(1),
    );

    // A Mac edit travels: its own connection writes, the triggers log it.
    final id = mac.select("SELECT id FROM songs WHERE title = 'Alpha'");
    final write = macDb();
    addTearDown(write.close);
    final cat = Catalogue(write);
    SyncEngine.attach(cat, deviceKind: 'mac');
    cat.applySyncedFields(id.single['id'] as int, {
      'title': 'Alpha (2024 remaster)',
    }, author: 'mac');
    changed = 0;
    final third = await syncer.run(client);
    expect(third!.pulled, greaterThan(0), reason: '${syncer.lastError}');
    expect(changed, 1, reason: 'the screens are told once');
    final titles = [for (final t in await repo.allTracks()) t.title];
    expect(titles, contains('Alpha (2024 remaster)'));

    // And a final quiet round: both sides at the same point.
    final end = await syncer.run(client);
    expect(end!.pulled, 0);
    expect(end.pushed, 0);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('the phone unpairs: its key ends and the household forgets it; '
      'paired again, it is back', () async {
    if (!canRun) return;
    expect(await syncer.run(client), isNotNull, reason: '$out');
    final mac = macDb();
    addTearDown(mac.close);
    int phones() =>
        mac
                .select(
                  "SELECT count(*) AS n FROM devices WHERE kind = 'phone'",
                )
                .single['n']
            as int;
    expect(phones(), 1);

    final uid = await syncer.deviceUid();
    await client.unpair(leave: true, device: uid);
    await _until(() => phones() == 0, reason: 'still listed:\n$out');
    expect((await client.ping())['authorized'], isFalse);
    expect(await syncer.run(client), isNull, reason: 'its key ended');

    await client.pair('4821', device: uid);
    expect(await syncer.run(client), isNotNull, reason: '${syncer.lastError}');
    expect(phones(), 1);
  });

  test(
    'with the link up, a change on either side reaches the other by itself',
    () async {
      if (!canRun) return;
      final host = _Host()
        ..prefs['companion_sync_enabled'] = true
        ..prefs['companion_paired_token'] = client.authToken;
      final m = host.manager = CompanionSyncManager(
        host,
        listenerFactory: (f) => FakeListener(f, []),
        deviceName: () async => 'Pixel 8',
        usbPort: port,
        liveBackoff: const [Duration(milliseconds: 50)],
      );
      m.librarySync = syncer;
      m.companionLibrary = RepoCompanionLibrary(
        repository: () => repo,
        onPlaylistsChanged: () {},
        device: () async => {'model': 'Pixel 8'},
      );
      addTearDown(m.dispose);
      await m.start();
      await _until(() => m.isLive, reason: 'no live link:\n$out');

      bool onMac(String sql) {
        final db = macDb();
        try {
          return db.select(sql).isNotEmpty;
        } finally {
          db.close();
        }
      }

      // Coming up is a round: the phone's song and playlist are on the Mac.
      await _until(
        () => onMac("SELECT 1 FROM playlists WHERE name = 'Calm'"),
        within: const Duration(seconds: 10),
        reason: 'the first round did not run:\n$out',
      );

      // A phone edit is noticed and sent, with nobody calling a round.
      final calm = (await repo.allPlaylists('name')).single;
      final sw = Stopwatch()..start();
      await repo.updatePlaylist(calm.id, name: 'Evening');
      await _until(
        () => onMac("SELECT 1 FROM playlists WHERE name = 'Evening'"),
        within: const Duration(seconds: 5),
        reason: 'the rename did not reach the Mac:\n$out',
      );
      expect(sw.elapsedMilliseconds, lessThan(3000));

      // A Mac edit pokes the phone, which comes for it.
      final mac = macDb();
      addTearDown(mac.close);
      final id = mac
          .select("SELECT id FROM songs WHERE title = 'Alpha'")
          .single['id'];
      final cat = Catalogue(mac);
      SyncEngine.attach(cat, deviceKind: 'mac');
      sw.reset();
      cat.applySyncedFields(id as int, {
        'title': 'Alpha (live)',
      }, author: 'mac');
      final seen = Completer<void>();
      Timer.periodic(const Duration(milliseconds: 100), (t) async {
        if ((await repo.allTracks()).any((x) => x.title == 'Alpha (live)')) {
          t.cancel();
          if (!seen.isCompleted) seen.complete();
        }
      });
      await seen.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => fail('the Mac\'s edit did not reach the phone:\n$out'),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 12)));
      // "Sync now" with nothing new, said in words, and played for the Hub
      // though it is over at once.
      final steps = <SyncStep?>[];
      syncer.step.addListener(() => steps.add(syncer.step.value));
      await _until(() => syncer.step.value == null, reason: 'never over');
      steps.clear();
      expect(await m.syncNow(), 'Already in sync', reason: '$out');
      expect(steps.first!.comparing, isTrue);
      await _until(() => steps.last == null, reason: 'never over');
      // The old link's copy and the sync ran side by side: still one song.
      expect(mac.select('SELECT uid FROM songs'), hasLength(1));
      expect((await repo.allTracks()), hasLength(1));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  // 5.0 D2.5: a song only the computer holds streams to the phone, part by
  // part, through the real `GET /api/v1/file`, and is kept whole.
  test(
    'a song only the computer has streams to the phone and is kept',
    () async {
      if (!canRun) return;
      final macUid = '${(await client.ping())['uid']}';
      expect(macUid, isNotEmpty);
      // Its receive folder is one of its library's folders.
      final uiPort = int.parse(
        File('${dir.path}/mac/ui.port').readAsStringSync(),
      );
      Directory('${dir.path}/recv').createSync(recursive: true);
      final http = HttpClient();
      final add = await http.postUrl(
        Uri.parse('http://127.0.0.1:$uiPort/api/locations/add'),
      );
      add.headers.contentType = ContentType.json;
      add.headers.set('x-maian', '1');
      add.write(jsonEncode({'path': '${dir.path}/recv'}));
      final added = await add.close();
      expect(added.statusCode, 200, reason: await utf8.decodeStream(added));
      http.close();
      // A real FLAC, so the computer's scan takes it.
      final bytes = File(
        '../mai_an_core/test/fixtures/tagged.flac',
      ).readAsBytesSync();
      final f = File('${dir.path}/Far Away.flac')..writeAsBytesSync(bytes);
      await client.pushTrack(f.path, {
        'artist': 'Ana',
        'album': 'Two',
        'title': 'Far Away',
        'remaining': 0,
      });
      // The computer files it into its library at its next scan.
      await _until(
        () {
          final db = macDb();
          try {
            return db
                .select(
                  'SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
                  "WHERE l.kind <> 'phone'",
                )
                .isNotEmpty;
          } finally {
            db.close();
          }
        },
        within: const Duration(seconds: 30),
        reason: 'not indexed:\n$out',
      );
      final r = await syncer.run(client);
      expect(r, isNotNull, reason: '${syncer.lastError}\n$out');

      final phone = sqlite3.open('${dir.path}/library.db');
      addTearDown(phone.close);
      final rows = phone.select(
        'SELECT DISTINCT s.uid FROM songs s JOIN files f ON f.song_id = s.id '
        "JOIN locations l ON l.id = f.location_id WHERE l.kind <> 'phone'",
      );
      expect(
        rows,
        hasLength(1),
        reason:
            'the computer\'s song reached the '
            'phone\'s catalogue:\n$out',
      );
      final uid = rows.single['uid'] as String;
      final copies = await repo.songCopies(uid);
      expect(copies.single.here, isFalse);
      expect(copies.single.device, macUid);

      // By its location and path, as the catalogue names it.
      final c = copies.single;
      final part = await client.fileRange(
        loc: c.locationUid,
        path: c.path,
        start: 100,
        length: 50,
      );
      expect(part.total, bytes.length);
      expect(part.bytes, bytes.sublist(100, 150));
      await expectLater(
        client.fileRange(loc: c.locationUid, path: '../x', start: 0, length: 9),
        throwsA(isA<CompanionHttpError>()),
      );

      final cache = StreamCache(Directory('${dir.path}/stream'));
      final plan = planStream(
        copies,
        devices: [
          StreamDevice(
            uid: macUid,
            name: 'Mac',
            connected: true,
            fetch: (c, s, n) => client.fileRange(
              sha: c.sha,
              loc: c.locationUid,
              path: c.path,
              start: s,
              length: n,
            ),
          ),
        ],
      );
      final s = await SongStream.open(
        cache,
        plan.key,
        sources: plan.sources,
        sha: plan.copy!.sha,
        chunk: 1 + bytes.length ~/ 3,
      );
      final got = [for (final b in await s.read(0, s.total).toList()) ...b];
      expect(got, bytes);
      expect(s.done, isTrue);
      expect(await (await cache.finished(plan.key))!.readAsBytes(), bytes);

      // Its play is the song's, though no file of it is here.
      await repo.recordPlayback('song:$uid', 'played');
      expect(
        phone.select(
          'SELECT 1 FROM plays p JOIN songs s ON s.id = p.song_id '
          'WHERE s.uid = ?',
          [uid],
        ),
        hasLength(1),
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
