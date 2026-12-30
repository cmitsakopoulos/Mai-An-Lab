// The FLACs on the server, smaller copies on the device that plays: two real
// Companions, real files.
import 'dart:io';

import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:test/test.dart';

import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/server.dart';

void main() {
  late Directory tmp;
  Ffmpeg? ffmpeg;
  setUpAll(() async => ffmpeg = await Ffmpeg.find());
  setUp(() => tmp = Directory.systemTemp.createTempSync('flac_server'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<CompanionServer> computer(String name, String choice) async {
    final settings = Settings.load(MaiAnHome('${tmp.path}/$name'))
      ..set('receive_dir', '${tmp.path}/$name-in');
    final s = CompanionServer(
      home: MaiAnHome('${tmp.path}/$name'),
      settings: settings,
      port: 0,
      deviceName: name,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      headless: choice == 'mirror',
      ffmpeg: ffmpeg,
    )..notifier = (_, _) {};
    await s.start();
    s.layout.setChoice(
      'mirror',
      quality: choice == 'mirror'
          ? FormatProfile.original
          : FormatProfile.aac256,
    );
    addTearDown(s.stop);
    return s;
  }

  Future<void> song(
    String who,
    String title, {
    String album = 'Post',
    String? isrc,
  }) async {
    final flac = who == 'server';
    final dir = Directory('${tmp.path}/$who-music')..createSync();
    final path = '${dir.path}/$title.${flac ? 'flac' : 'm4a'}';
    final r = await Process.run(ffmpeg!.path, [
      ...['-v', 'error', '-f', 'lavfi', '-i'],
      'anoisesrc=d=20:c=pink:r=44100:seed=${title.hashCode & 0xffff}',
      ...['-ac', '2'],
      ...flac
          ? ['-c:a', 'flac', '-sample_fmt', 's16']
          : ['-c:a', 'aac', '-b:a', '128k'],
      path,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    await tagFile(
      path,
      TrackMetadata(
        id: title,
        title: title,
        artist: 'Björk',
        album: AlbumMetadata(
          id: album,
          album: album,
          artist: 'Björk',
          year: '1995',
          tracktotal: 11,
          disctotal: 1,
        ),
        tracknumber: 1,
        discnumber: 1,
        isrc: isrc,
      ),
    );
  }

  /// Every file [on] holds, "title: codec, codec".
  Map<String, String> held(CompanionServer s, String on) {
    final out = <String, List<String>>{};
    for (final r in s.home.catalogue.db.select(
      'SELECT s.title, f.codec, d.name FROM files f '
      'JOIN songs s ON s.id = f.song_id '
      'JOIN locations l ON l.id = f.location_id '
      'JOIN devices d ON d.uid = l.device ORDER BY f.codec',
    )) {
      if (r['name'] == on) {
        final codec = '${r['codec']}'.toLowerCase().replaceAll('m4a', 'aac');
        (out[r['title'] as String] ??= []).add(codec);
      }
    }
    return out.map((k, v) => MapEntry(k, v.join(', ')));
  }

  test('a song in both is one song; each device gets what it lacks, in its '
      'own quality', () async {
    if (ffmpeg == null) return markTestSkipped('needs ffmpeg');
    await Future.wait([
      for (final who in ['server', 'player']) ...[
        song(who, 'Army of Me', isrc: 'GBAAA9500001'),
        song(who, 'Hyperballad'),
        // The same recording, from another release.
        song(
          who,
          'Isobel',
          isrc: 'GBAAA9500003',
          album: who == 'server' ? 'Post' : 'Greatest Hits',
        ),
      ],
      song('server', 'Jóga', isrc: 'GBAAA9700001'),
      song('player', 'Hunter', isrc: 'GBAAA9700002'),
    ]);
    final server = await computer('server', 'mirror');
    final player = await computer('player', 'smaller');
    for (final (s, who) in [(server, 'server'), (player, 'player')]) {
      final id = s.locations.add('${tmp.path}/$who-music', scanNow: false);
      await s.locations.scan(id);
      expect(s.locations.scans[id], containsPair('state', 'done'));
    }
    await player.peers.add('127.0.0.1:${server.port}', server.pin);

    const onServer = {
      'Army of Me': 'flac',
      'Hyperballad': 'flac',
      'Isobel': 'flac',
      'Jóga': 'flac',
      'Hunter': 'aac',
    };
    const onPlayer = {
      'Army of Me': 'aac',
      'Hyperballad': 'aac',
      'Isobel': 'aac',
      'Jóga': 'aac',
      'Hunter': 'aac',
    };
    final sw = Stopwatch()..start();
    while ((held(server, 'server').length < 5 ||
            held(player, 'player').length < 5) &&
        sw.elapsed < const Duration(seconds: 25)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await player.peers.syncAll();
      // The minute's round, at the worst moment: before the two agree on
      // which songs are the same.
      await Future.wait([server.layout.fill(), player.layout.fill()]);
    }
    // Whatever else would come has had its time to.
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await player.peers.syncAll();
      await Future.wait([server.layout.fill(), player.layout.fill()]);
    }
    for (final s in [server, player]) {
      expect(
        s.home.catalogue.db.select('SELECT id FROM songs'),
        hasLength(5),
        reason: 'one song each, whoever holds it',
      );
    }
    expect(held(server, 'server'), onServer);
    expect(held(player, 'player'), onPlayer);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
