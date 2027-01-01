// The control page with made-up data, for working on the UI without a
// phone: `dart run tool/demo.dart [ui-port]`, then open the printed URL.
// Everything lives in a temp folder that is deleted on Ctrl-C.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart' show FriendCells;
import 'package:mai_an_core/releases.dart';
import 'package:mai_an_core/tagger.dart';

import '../src/home.dart';
import '../src/self_update.dart';
import '../src/server.dart';
import '../src/ui_server.dart';
import '../test/seed_library.dart';
import 'demo_drives.dart';
import 'demo_rpc.dart';

Future<void> main(List<String> args) async {
  final tmp = Directory.systemTemp.createTempSync('maian_demo_');
  final home = MaiAnHome('${tmp.path}/home');
  final rnd = Random(7);
  final now = DateTime.now().millisecondsSinceEpoch;

  // A month of health samples, one every couple of hours.
  final samples = StringBuffer();
  var tracks = 4100, free = 61e9;
  for (var t = now - 30 * 864e5.toInt(); t < now; t += 7200000) {
    if (rnd.nextDouble() < .05) tracks += rnd.nextInt(40);
    free -= rnd.nextDouble() * 3e7;
    final h = DateTime.fromMillisecondsSinceEpoch(t).hour;
    samples.writeln(
      jsonEncode({
        't': t,
        'battery': (100 - (h * 3.4) + rnd.nextInt(8)).clamp(8, 100).round(),
        'free': free.round(),
        'total': 128e9.round(),
        'tracks': tracks,
        'analysed': tracks - 300,
      }),
    );
  }
  File('${home.root.path}/health.jsonl').writeAsStringSync('$samples');
  File('${home.root.path}/sessions.json').writeAsStringSync(
    jsonEncode([
      for (var d = 6; d >= 1; d--)
        {
          'device': 'Pixel 8',
          'start': now - d * 864e5.toInt(),
          'last': now - d * 864e5.toInt() + 3600000 * (1 + d % 3),
          'end': now - d * 864e5.toInt() + 3600000 * (1 + d % 3),
        },
    ]),
  );
  File('${home.root.path}/sent.json').writeAsStringSync(
    jsonEncode([
      for (var i = 0; i < 6; i++)
        {
          'id': 's$i',
          'title': [
            'Teardrop',
            'Avril 14th',
            'Roygbiv',
            'Svefn-g-englar',
            'Nude',
            'Halcyon',
          ][i],
          'artist': [
            'Massive Attack',
            'Aphex Twin',
            'Boards of Canada',
            'Sigur Rós',
            'Radiohead',
            'Orbital',
          ][i],
          'quality': i.isEven ? 'aac_vbr_max' : 'original',
          'size': 8e6.round() + i * 3e6.round(),
          'to': 'Pixel 8',
          'at': now - i * 9e6.round(),
        },
    ]),
  );

  final settings = Settings.load(home)
    ..set('receive_dir', '${tmp.path}/recv')
    ..set('backup_dir', (Directory('${tmp.path}/Backups')..createSync()).path);
  final srv = CompanionServer(
    home: home,
    settings: settings,
    port: 0,
    pin: '4821',
    deviceName: 'Studio Mac',
    beaconUdpPort: 0,
    beaconTargets: const [],
  )..notifier = (_, _) {};
  await srv.start();
  // A Companion update waiting (nothing is fetched: no daily check here).
  srv.selfUpdate =
      SelfUpdate(
          home: home,
          settings: settings..set('companion_update_check', false),
          version: '4.2.0',
          bundle: Directory('/Applications/Mai An Companion.app'),
          onChange: srv.changed,
        )
        ..latest = Release.fromJson({
          'tag_name': 'v4.3.0',
          'name': 'Mai An 4.3.0',
          'body':
              '- Updates from GitHub, on the phone and here\n- The Soulseek engine installs from the app',
          'html_url':
              'https://github.com/cmitsakopoulos/Mai-An-Lab/releases/tag/v4.3.0',
          'published_at': '2026-12-10T10:00:00Z',
          'assets': [
            {
              'name': companionZipName('4.3.0'),
              'size': 31457280,
              'browser_download_url': 'https://github.com/x/y/z.zip',
              'digest': 'sha256:${'a' * 64}',
            },
          ],
        });
  final ui = UiServer(srv, port: args.isEmpty ? 8960 : int.parse(args.first));
  await ui.start();
  final base = 'http://127.0.0.1:${srv.port}';
  Future<Map> call(String m, String p, [Object? body]) async {
    final c = HttpClient();
    final r = await c.openUrl(m, Uri.parse('$base$p'));
    r.headers.set('x-device-name', 'Pixel%208');
    r.headers.set('x-link-protocol', '$linkProtocol');
    r.headers.set('x-app-version', '3.0.0+5');
    r.headers.set('x-app-package', 'com.mitsakopoulos.maianlab.mai_an_lab');
    r.headers.set('x-engine-version', '1.0.0+4');
    if (body != null) {
      r.headers.contentType = ContentType.json;
      r.write(jsonEncode(body));
    }
    final resp = await r.close();
    final t = await utf8.decodeStream(resp);
    c.close();
    return t.startsWith('{') ? jsonDecode(t) as Map : {};
  }

  // Loopback is trusted, so the "phone" needs no token.
  await call('GET', '/api/v1/ping');
  // Two more devices, each with a setting or two of its own.
  for (final (uid, name, role) in [
    ('demo-phone', 'Pixel 8', DeviceRole.phone),
    ('demo-laptop', 'Laptop', DeviceRole.companion),
  ]) {
    sayWhoIAm(
      home.catalogue,
      uid: uid,
      name: name,
      kind: role == DeviceRole.phone ? 'phone' : 'mac',
      role: role,
      keepFormat: FormatProfile.opus192,
    );
  }
  for (final (key, value) in [
    ('demo-phone/accent', '#2EC4B6'),
    ('demo-phone/smaller_format', 'mp3_256k'),
    ('demo-phone/stream_metered', 'opus_128k'),
    ('demo-laptop/library_sort', 'album'),
  ]) {
    FriendCells(home.catalogue).write('device_setting', key, {'v': value});
  }
  await call('POST', '/api/v1/phone/health', {
    'device': {
      'model': 'Pixel 8',
      'manufacturer': 'Google',
      'android': '16',
      'sdk': 36,
      'mem_total': 8e9.round(),
      'mem_free': 2.9e9.round(),
      'power_save': false,
      'thermal': 0,
    },
    'battery': {
      'level': 72,
      'charging': true,
      'plugged': 'usb',
      'temp': 31.4,
      'health': 'good',
      'cycles': 212,
    },
    'storage': {'free': free.round(), 'total': 128e9.round()},
    'library': {
      'tracks': tracks,
      'albums': 388,
      'artists': 214,
      'playlists': 5,
      'seconds': tracks * 251,
      'formats': {'flac': 2911, 'mp3': 1032, 'm4a': 280, 'opus': 41},
      'analysed': tracks - 300,
      'plays_7d': 163,
    },
    'app': {'version': '3.0.0+5', 'engine': '1.0.0+4'},
  });
  final cat = [
    for (var i = 0; i < 60; i++)
      {
        'p': '/storage/emulated/0/Music/a$i.flac',
        't': 'Track ${String.fromCharCode(65 + i % 26)}${i ~/ 26 + 1}',
        'a': [
          'Massive Attack',
          'Boards of Canada',
          'Aphex Twin',
          'Bonobo',
        ][i % 4],
        'al': ['Mezzanine', 'Geogaddi', 'Drukqs', 'Migration'][i % 4],
        'd': 180 + i * 7,
        'f': i % 5 == 0 ? 'mp3' : (i % 9 == 4 ? 'm4a' : 'flac'),
        'br': i % 5 == 0 ? 320 : (i % 9 == 4 ? 256 : (i % 7 == 3 ? 2304 : 950)),
        'g': [
          'Trip hop',
          'Electronic; Ambient',
          'IDM; Electronic',
          // As tags from some stores come: a dozen genres in one field.
          'Downtempo;Trip Hop;Electronic;Ambient;Chillout;Dub;Breakbeat;Acid Jazz;Nu Jazz;Lounge;Experimental;Electronica',
        ][i % 4],
        'ad': now ~/ 1000 - (i * 37 % 60) * 86400 * 9,
        'u': 'demo-song-$i',
      },
    // A song the Mac also holds (its Music folder, below): it plays from
    // the Mac's FLAC when the output is this Mac.
    {
      'p': '/storage/emulated/0/Music/Björk/Post/04 Hyperballad.m4a',
      't': 'Hyperballad',
      'a': 'Björk',
      'al': 'Post',
      'd': 0,
      'f': 'm4a',
      'br': 256,
      'g': 'Trip hop',
      'ad': now ~/ 1000 - 86400,
      'u': 'demo-hyperballad',
    },
  ];
  // The phone's library as sync leaves it in the catalogue (4.5: there is no
  // snapshot route any more).
  seedPhone(srv.home, device: 'Pixel 8', location: 'pixel-demo', {
    'rev': 'demo',
    'loc': 'pixel-demo',
    'songs': [
      for (final t in cat)
        {
          'u': t['u'],
          'rev': 1,
          'd': t['u'] == 'demo-hyperballad' ? 0.4 : t['d'],
          'title': t['t'],
          'artist': t['a'],
          'album': t['al'],
          'genre': t['g'],
        },
    ],
    'playlists': [
      {
        'id': 1,
        'name': 'Late night',
        'color': '#5E5CE6',
        'created': now ~/ 1000 - 900000,
        'paths': [for (var i = 0; i < 14; i++) cat[i * 3]['p']],
      },
      {
        'id': 2,
        'name': 'Running',
        'color': '#30D158',
        'paths': [for (var i = 0; i < 8; i++) cat[i * 2 + 1]['p']],
      },
      {
        'id': 3,
        'name': 'Sunday morning',
        'color': '#FF9F0A',
        'paths': [for (var i = 0; i < 5; i++) cat[i + 40]['p']],
      },
      {'id': 4, 'name': 'Focus', 'color': '#40C8E0', 'paths': <String>[]},
      {
        'id': 5,
        'name': 'Recently added',
        'color': '#FF375F',
        'smart': {'kind': 'recentlyAdded', 'size': 10},
        'paths': [for (var i = 0; i < 10; i++) cat[i * 5 + 2]['p']],
      },
      {
        'id': 6,
        'name': 'Walk from Track C1',
        'color': '#BF5AF2',
        'smart': {
          'kind': 'walk',
          'size': 10,
          'seed': cat[2]['p'],
          'seed_label': 'Track C1 · Aphex Twin',
        },
        'paths': [for (var i = 0; i < 10; i++) cat[i * 3 + 2]['p']],
      },
    ],
    'tracks': cat,
    // Four months of plays, more in the evenings, a few skipped, so
    // Listening has something to draw.
    'plays': [
      for (var i = 0; i < 400; i++)
        {
          'id': i + 1,
          'p': cat[(i * i * 7 + i) % 37]['p'],
          'at':
              now ~/ 1000 -
              (i * 0.3).floor() * 86400 -
              [3600, 7200, 10800, 30000, 50000, 5400][i % 6] -
              (i * 613) % 1800,
          'e': i % 6 == 2 ? 'skipped' : 'completed',
          if (i % 6 == 2) 's': 25,
        },
    ],
  });
  srv.library.enqueue({'op': 'rename', 'playlist': 2, 'name': 'Running 5k'});
  // Timed lyrics (5.1) for the first catalogue track, words made up.
  final a0 = songIdForRef(srv.home.catalogue.db, '${cat[0]['p']}');
  if (a0 != null) {
    storeLyrics(
      srv.home.catalogue.db,
      a0,
      SongLyrics.fromText(
        [
          for (final (i, l) in [
            'Streetlights hum a quiet tune',
            'Paper boats beneath the moon',
            '',
            'Every window holds a light',
            'Every corner keeps the night',
            'Slow down, slow down',
            'The city turns around',
            '',
            'Footsteps fading into rain',
            'Echoes calling out a name',
            'Slow down, slow down',
            'The city turns around',
            'And I am homeward bound',
          ].indexed)
            '[0${(i * 4 + 2) ~/ 60}' +
                ':${((i * 4 + 2) % 60).toString().padLeft(2, '0')}.00]$l',
        ].join('\n'),
        source: 'lrclib',
      ),
    );
  }
  final song = File('${tmp.path}/song.flac')
    ..writeAsBytesSync(List.filled(4000000, 1));
  await srv.queueTracks(
    [
      {
        'path': song.path,
        'title': 'Unfinished Sympathy',
        'artist': 'Massive Attack',
      },
    ],
    quality: 'original',
    precomputeDsp: false,
  );
  // Two problem reports for the Overview's reports card.
  srv.reports.add({
    'kind': 'bug',
    'text': 'The queue jumped back to the first track after a skip.',
    'logs': ['12:01:02 player: skip → 4', '12:01:03 player: index 0'],
  }, device: 'Pixel 8');
  srv.reports.add({
    'kind': 'error',
    'error': 'StateError: Bad state: No element',
    'logs': ['12:04:00 search: no results'],
  }, device: 'Pixel 8');
  // The Mac's own music (4.0): a folder whose scan leaves an unsure match
  // and a tag that disagrees, for Settings → Library & Files.
  final music = Directory('${tmp.path}/Music')..createSync();
  Future<void> put(String rel, String title, String album, String genre) async {
    final p = '${music.path}/$rel';
    File(p).parent.createSync(recursive: true);
    File(
      '../mai_an_core/test/fixtures/tagged.${rel.split('.').last}',
    ).copySync(p);
    await tagFile(
      p,
      trackFromSong({
        'title': title,
        'artist': 'Björk',
        'album': album,
        'genre': genre,
        'year': '1995',
        'track_no': 4,
      }),
    );
  }

  await put('Post/04 Hyperballad.flac', 'Hyperballad', 'Post', 'Trip hop');
  await put('Post/04 Hyperballad.m4a', 'Hyperballad', 'Post', 'Electronic');
  await put(
    'Live/Hyperballad.flac',
    'Hyperballad',
    'Live at Shepherds Bush',
    'Trip hop',
  );
  srv.locations.add(music.path);
  // A drive, and this computer's own disk.
  Map<String, Object?> disk(
    String? name,
    bool here,
    String folder,
    int songs,
    double gb,
    Map<String, int> types, {
    required double free,
    required double total,
  }) => {
    'name': ?name,
    'drive': name != null,
    'here': here,
    'folders': [folder],
    'songs': songs,
    'bytes': (gb * 1e9).round(),
    'types': types,
    if (here) 'free': (free * 1e9).round(),
    if (here) 'total': (total * 1e9).round(),
  };
  srv.places.made = [
    {
      ...disk(
        null,
        true,
        '/home/sam/Music/MaiAn',
        9,
        .36,
        const {'FLAC': 9, 'M4A': 4, 'MP3': 2},
        free: 64,
        total: 124,
      ),
      'copies': {'songs': 1271, 'bytes': 6950000000, 'as': 'Opus 192'},
      'streamed': 1100000000,
    },
    disk(
      'One Touch',
      Platform.environment['AWAY'] == null,
      '/mnt/onetouch/Music',
      1256,
      57.66,
      const {'FLAC': 1278},
      free: 870,
      total: 931,
    ),
  ];
  demoDrives(srv, one: Platform.environment['ONE'] != null);

  // A live phone playing something, answering the mini-player.
  await _livePhone(base, tmp, cat);

  // Keep the phone "connected".
  Timer.periodic(
    const Duration(seconds: 15),
    (_) => call('GET', '/api/v1/ping'),
  );

  print('Demo page: ${ui.url}');
  ProcessSignal.sigint.watch().listen((_) async {
    await ui.stop();
    await srv.stop();
    tmp.deleteSync(recursive: true);
    exit(0);
  });
}

/// The phone's live link, faked: a `now` frame with a cover, and the
/// mini-player's commands applied to it.
Future<void> _livePhone(
  String base,
  Directory tmp,
  List<Map<String, Object>> cat,
) async {
  final ws = await WebSocket.connect(
    '${base.replaceFirst('http', 'ws')}/api/v1/live',
    headers: {'x-device-name': 'Pixel%208', 'x-link-protocol': '$linkProtocol'},
  );
  Map<String, Object?> row(String t, String a, String al, int d, [String? p]) =>
      {
        'path': p ?? '/storage/emulated/0/Music/$t.flac',
        'title': t,
        'artist': a,
        'album': al,
        'dur': d,
      };
  final tracks = [
    row('Teardrop', 'Massive Attack', 'Mezzanine', 330000),
    row(
      'Roygbiv',
      'Boards of Canada',
      'Music Has the Right to Children',
      151000,
    ),
    {...row('Kiara', 'Bonobo', 'Black Sands', 220000), 'q': true},
    for (final c in cat.take(24))
      {
        ...row(
          '${c['t']}',
          '${c['a']}',
          '${c['al']}',
          (c['d'] as int) * 1000,
          '${c['p']}',
        ),
        if (cat.indexOf(c) >= 14) 'ap': true,
      },
  ];
  var i = 0, playing = true, pos = 84000, rev = 1;
  var shuffle = false, repeat = 'none', autoplay = true;
  var at = DateTime.now();
  // Where the listener has been on the drawer's road, as a phone keeps it.
  List<Map<String, Object?>>? before, left;
  var onRoute = '', leftRoute = '', turns = 0;
  int posNow() =>
      pos + (playing ? DateTime.now().difference(at).inMilliseconds : 0);
  void sendQueue() {
    ws.add(
      jsonEncode({
        't': 'queue',
        'rev': ++rev,
        'current': i,
        'shuffle': false,
        'turns': turns,
        'total': tracks.length - i,
        'rows': [
          for (var k = i; k < tracks.length; k++)
            {
              'i': k,
              'path': tracks[k]['path'],
              'title': tracks[k]['title'],
              'artist': tracks[k]['artist'],
              'dur': tracks[k]['dur'],
              if (tracks[k]['q'] == true) 'q': true,
              if (tracks[k]['ap'] == true) 'ap': true,
            },
        ],
      }),
    );
  }

  // The second song streams as Opus 192, once its copy is made; the third
  // as the original, on a link too slow for it: what the player shows of
  // each can be looked at.
  var picked = '', since = DateTime.now(), on = 0;
  bool original() => picked.isEmpty ? i == 2 : picked == 'original';
  StreamStatus streamed() {
    const from = 'Studio Mac';
    final s = DateTime.now().difference(since).inMilliseconds / 1000;
    if (original()) {
      return StreamStatus(
        stage: s < 1 ? StreamStage.starting : StreamStage.playing,
        from: from,
        ahead: 6,
        until: .12,
        behind: true,
        original: true,
        file: 'FLAC 24/96',
      );
    }
    return StreamStatus(
      stage: s < 4
          ? StreamStage.converting
          : s < 8
          ? StreamStage.starting
          : StreamStage.playing,
      into: 'Opus 192',
      arrived: s < 4 || s >= 8 ? null : (s - 4) / 4,
      from: from,
      ahead: 60,
      until: min(1, s / 20),
      file: 'FLAC 24/96',
    );
  }

  void send() {
    if (on != i) since = DateTime.now();
    on = i;
    final t = tracks[i];
    final title = t['title'], artist = t['artist'], album = t['album'];
    final dur = t['dur'] as int;
    pos = posNow().clamp(0, dur);
    at = DateTime.now();
    ws.add(
      jsonEncode({
        't': 'now',
        'path': t['path'],
        'title': title,
        'artist': artist,
        'album': album,
        'dur': dur,
        'pos': pos,
        'playing': playing,
        'shuffle': shuffle,
        'repeat': repeat,
        'autoplay': autoplay,
        'autoplayGenre': 'Trip-Hop',
        'format': 'flac',
        if (before != null) 'onRoute': true,
        if (i == 1 || i == 2) ...{
          'stream': streamed().toJson(),
          'loading': streamed().stage != StreamStage.playing,
          if (!original()) 'optimised': true,
          'label': original() ? 'FLAC 24/96' : 'Opus 192',
        },
        'art': i == 0 ? 'dec0de00c0fe' : null,
        'can': ['shuffle', 'repeat', 'play_paths'],
        'at': at.millisecondsSinceEpoch,
      }),
    );
  }

  // A cover: a gradient BMP, made a JPEG by the upload's own sips.
  const w = 96;
  final px = BytesBuilder();
  for (var y = w - 1; y >= 0; y--) {
    for (var x = 0; x < w; x++) {
      px.add([
        (40 + x * 1.6).round(), // b
        (20 + y * .8).round(), // g
        (90 + (x + y) * .8).round(), // r
      ]);
    }
  }
  final data = px.takeBytes();
  final bmp = BytesBuilder()
    ..add([0x42, 0x4D])
    ..add(_le32(54 + data.length))
    ..add(_le32(0))
    ..add(_le32(54))
    ..add(_le32(40))
    ..add(_le32(w))
    ..add(_le32(w))
    ..add([1, 0, 24, 0])
    ..add(_le32(0))
    ..add(_le32(data.length))
    ..add(_le32(2835))
    ..add(_le32(2835))
    ..add(_le32(0))
    ..add(_le32(0))
    ..add(data);
  final src = File('${tmp.path}/cover.bmp')..writeAsBytesSync(bmp.takeBytes());
  final jpg = '${tmp.path}/cover.jpg';
  await _toJpeg(src.path, jpg);
  final c = HttpClient();
  final r = await c.postUrl(Uri.parse('$base/api/v1/now/art?key=dec0de00c0fe'));
  r.add(File(jpg).readAsBytesSync());
  await (await r.close()).drain<void>();
  c.close();

  // Album covers for `art.covers`: three albums have one, Drukqs has none
  // (its tiles show the generated placeholder).
  final albumArt = <String, String>{};
  final artBytes = <String, List<int>>{};
  for (final (i, (album, a, b)) in [
    ('Mezzanine', [20, 20, 24], [120, 110, 100]),
    ('Geogaddi', [200, 120, 40], [40, 120, 90]),
    ('Migration', [30, 60, 140], [210, 170, 200]),
  ].indexed) {
    final key = 'a1b0c0de0000000000${i}0';
    final c2 = HttpClient();
    final r2 = await c2.postUrl(Uri.parse('$base/api/v1/now/art?key=$key'));
    final jpeg = await _gradientJpeg(tmp.path, album, a, b);
    artBytes[key] = jpeg;
    r2.add(jpeg);
    await (await r2.close()).drain<void>();
    c2.close();
    albumArt[album] = key;
  }
  final rpc = DemoRpc(
    artBytes: (k) => artBytes[k],
    trackOf: (p) {
      for (final c in cat) {
        if (c['p'] == p) return c.cast<String, Object?>();
      }
      return null;
    },
    coverOf: (p) {
      for (final c in cat) {
        if (c['p'] == p) return albumArt['${c['al']}'];
      }
      return null;
    },
  );
  Timer.periodic(const Duration(milliseconds: 500), (_) {
    if (i == 1 || i == 2) send();
  });
  rpc
    ..copies = () {
      final small = !original();
      return {
        'copies': [
          {
            'title': 'FLAC 24/96',
            'size': 112000000,
            'device_name': 'Studio Mac',
            'chosen': true,
          },
          if (i == 2)
            {
              'title': 'MP3 320',
              'size': 9000000,
              'here': true,
              'kind': 'phone',
              'chosen': false,
            },
        ],
        if (i == 1 || i == 2)
          'quality': {
            'picks': [
              for (final f in [
                FormatProfile.original,
                ...FormatProfile.smallerFormats,
              ])
                {
                  'value': f.wire,
                  'title': f.shortLabel,
                  'detail': f == FormatProfile.original
                      ? 'FLAC 24/96 · 4480 kbps · 112 MB'
                      : '~${f.bitrateKbps! ~/ 40} MB',
                  'chosen': small
                      ? f == FormatProfile.opus192
                      : f == FormatProfile.original,
                  'default': f == FormatProfile.opus192,
                },
            ],
            // The third song plays as the original: a pick of one's own.
            'yours': picked.isNotEmpty || i == 2,
            'auto': 'Opus 192',
            'setting': 'Opus 192: your setting for mobile data',
          },
      };
    }
    ..onQuality = (q) {
      picked = q ?? '';
      since = DateTime.now();
      send();
    }
    ..onAutoplay = (on) {
      autoplay = on;
      send();
    }
    ..onRadio = (_) {
      autoplay = true;
      send();
    }
    ..routes = () {
      Map<String, Object?> way(String label, int from) => {
        'label': label,
        'songs': [
          for (final c in cat.skip(from).take(5))
            {
              'path': c['p'],
              'title': c['t'],
              'artist': c['a'],
              'dur': (c['d'] as int) * 1000,
            },
        ],
      };
      return [way('Jazz', 26), way('Calmer', 33)];
    }
    ..fork = () {
      return {
        'turns': turns,
        if (before != null) ...{
          'on': onRoute,
          'home': before!.take(3).toList(),
        },
        if (left != null) 'left': {'label': leftRoute, 'songs': left},
      };
    }
    ..onRoute = (label, paths) {
      final ahead = tracks.sublist(i + 1);
      left = before == null ? null : ahead;
      leftRoute = onRoute;
      before ??= ahead;
      onRoute = label;
      turns++;
      tracks
        ..removeRange(i + 1, tracks.length)
        ..addAll([
          for (final p in paths)
            for (final c in cat)
              if (c['p'] == p)
                {
                  ...row(
                    '${c['t']}',
                    '${c['a']}',
                    '${c['al']}',
                    (c['d'] as int) * 1000,
                    p,
                  ),
                  'ap': true,
                },
        ]);
      send();
      sendQueue();
    }
    ..onRouteBack = () {
      left = tracks.sublist(i + 1);
      leftRoute = onRoute;
      turns++;
      tracks
        ..removeRange(i + 1, tracks.length)
        ..addAll(before ?? const []);
      before = null;
      send();
      sendQueue();
    };
  rpc.push = ws.add;
  ws.add(jsonEncode({'t': 'can', 'methods': DemoRpc.can}));
  ws.listen((d) {
    final f = jsonDecode(d as String) as Map;
    if (f['t'] == 'call') {
      // A beat of latency, as over Wi-Fi, so loading states show.
      Future.delayed(
        const Duration(milliseconds: 250),
        () => rpc.frames(f).forEach(ws.add),
      );
      return;
    }
    if (f['t'] == 'cancel') return rpc.sound.cancel('${f['id']}');
    if (f['t'] != 'cmd') return;
    final was = i;
    var queueChanged = false;
    switch (f['op']) {
      case 'queue_next' || 'queue_last':
        final add = [
          for (final p in f['paths'] as List)
            for (final c in cat)
              if (c['p'] == p)
                {
                  ...row(
                    '${c['t']}',
                    '${c['a']}',
                    '${c['al']}',
                    (c['d'] as int) * 1000,
                    '${c['p']}',
                  ),
                  'q': true,
                },
        ];
        var at = i + 1;
        if (f['op'] == 'queue_last') {
          while (at < tracks.length && tracks[at]['q'] == true) {
            at++;
          }
        }
        tracks.insertAll(at, add);
        queueChanged = true;
      case 'shuffle':
        shuffle = f['on'] as bool? ?? !shuffle;
      case 'repeat':
        repeat = f['mode'] as String? ?? 'none';
      case 'play_paths':
        tracks
          ..clear()
          ..addAll([
            for (final p in f['paths'] as List)
              for (final c in cat)
                if (c['p'] == p)
                  row(
                    '${c['t']}',
                    '${c['a']}',
                    '${c['al']}',
                    (c['d'] as int) * 1000,
                    '${c['p']}',
                  ),
          ]);
        i = (f['start'] as int? ?? 0).clamp(0, tracks.length - 1);
        pos = 0;
        at = DateTime.now();
        queueChanged = true;
      case 'move':
        tracks.insert(f['to'] as int, tracks.removeAt(f['from'] as int));
        queueChanged = true;
      case 'remove':
        tracks.removeAt(f['index'] as int);
        queueChanged = true;
      case 'play_at':
        i = f['index'] as int;
        pos = 0;
        at = DateTime.now();
      case 'clear_upcoming':
        tracks.removeRange(i + 1, tracks.length);
        queueChanged = true;
      case 'toggle':
        pos = posNow();
        at = DateTime.now();
        playing = !playing;
      case 'play':
        playing = true;
      case 'pause':
        pos = posNow();
        playing = false;
      case 'next':
        i = (i + 1) % tracks.length;
        pos = 0;
        at = DateTime.now();
      case 'previous':
        i = (i + tracks.length - 1) % tracks.length;
        pos = 0;
        at = DateTime.now();
      case 'seek':
        pos = (f['ms'] as num).toInt();
        at = DateTime.now();
    }
    ws.add(jsonEncode({'t': 'ack', 'id': f['id'], 'ok': true}));
    send();
    if (queueChanged || i != was) sendQueue();
  });
  send();
  sendQueue();
  Timer.periodic(const Duration(seconds: 5), (_) {
    if (playing) send();
  });
}

/// A diagonal gradient from [a] to [b] (RGB) as a JPEG, through sips.
Future<List<int>> _gradientJpeg(
  String dir,
  String name,
  List<int> a,
  List<int> b,
) async {
  const w = 96;
  final px = BytesBuilder();
  for (var y = w - 1; y >= 0; y--) {
    for (var x = 0; x < w; x++) {
      final t = (x + y) / (2 * w);
      int mix(int i) => (a[i] + (b[i] - a[i]) * t).round();
      px.add([mix(2), mix(1), mix(0)]);
    }
  }
  final data = px.takeBytes();
  final bmp = BytesBuilder()
    ..add([0x42, 0x4D])
    ..add(_le32(54 + data.length))
    ..add(_le32(0))
    ..add(_le32(54))
    ..add(_le32(40))
    ..add(_le32(w))
    ..add(_le32(w))
    ..add([1, 0, 24, 0])
    ..add(_le32(0))
    ..add(_le32(data.length))
    ..add(_le32(2835))
    ..add(_le32(2835))
    ..add(_le32(0))
    ..add(_le32(0))
    ..add(data);
  final src = File('$dir/$name.bmp')..writeAsBytesSync(bmp.takeBytes());
  final jpg = '$dir/$name.jpg';
  await _toJpeg(src.path, jpg);
  return File(jpg).readAsBytesSync();
}

/// macOS has sips; elsewhere ffmpeg does it.
Future<void> _toJpeg(String from, String to) => Platform.isMacOS
    ? Process.run('/usr/bin/sips', [
        ...['-s', 'format', 'jpeg', from, '--out', to],
      ])
    : Process.run('ffmpeg', ['-loglevel', 'error', '-y', '-i', from, to]);

List<int> _le32(int v) => [v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255];
