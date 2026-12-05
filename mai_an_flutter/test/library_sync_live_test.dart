// 4.5, link protocol 3: the phone syncs its library with the real Mac program
// (../mai_an_mac) over the real HTTP endpoints. The phone's writes (a play, a
// playlist, a rename) arrive on the Mac, a Mac edit arrives on the phone, and
// a second round with nothing new moves nothing.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:sqlite3/sqlite3.dart';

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
  late LibrarySyncer syncer;
  var changed = 0;
  final out = StringBuffer();

  setUp(() async {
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
      'cli/maian.dart',
      'serve',
      '--no-open',
      '--no-notify',
      '--no-announce',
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
    ], workingDirectory: '../mai_an_mac');
    proc!.stdout.transform(utf8.decoder).listen(out.write);
    proc!.stderr.transform(utf8.decoder).listen(out.write);
    await _until(
      () => out.toString().contains('Waiting for the phone'),
      reason: 'maian did not start:\n$out',
    );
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
    final port = state['port']! as int;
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
}
