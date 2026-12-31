// Filling in what songs lack on the Companion (5.3): when it works, what it
// says of itself, and what the page and a phone see and undo.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:test/test.dart';

import '../src/facts.dart';
import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/server.dart';

/// Knows every song, and gives it an ISRC.
class _Knows implements SongSource {
  _Knows(this.witness, {this.cover, this.picture});
  final String? cover, picture;
  @override
  final Witness witness;
  @override
  String get name => witness.name;
  @override
  Future<List<Candidate>> find(SongQuery q) async => [
    Candidate(
      source: name,
      witness: witness,
      id: 'id-${q.id}',
      title: q.title,
      artist: q.artist,
      album: q.album,
      seconds: q.seconds,
      isrcs: {'USABC120000${q.id}'},
      cover: cover,
      artistPicture: picture,
    ),
  ];
  @override
  Future<Candidate> complete(Candidate c, SongQuery q) async => c;
  @override
  void close() {}
}

Uint8List _jpeg(int tone) => Uint8List.fromList([
  0xFF, 0xD8, 0xFF, 0xE0, 0, 4, tone, 0, 0xFF, 0xC0, 0, 11, 8, //
  0, 250, 0, 250, 1, 1, 0x11, 0, 0xFF, 0xD9,
]);

const _cover = 'https://a.dzcdn.net/images/cover/ab/1000x1000-0.jpg';
const _picture = 'https://a.dzcdn.net/images/artist/ab/1000x1000-0.jpg';

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late Settings settings;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('facts_test_');
    home = MaiAnHome('${tmp.path}/home');
    settings = Settings.load(home);
    final cat = home.catalogue;
    final loc = cat.ensureLocation(uid: 'l', kind: 'folder', name: 'Music');
    for (var i = 1; i <= 3; i++) {
      cat.addFile(
        loc,
        '$i.flac',
        tags: {'title': 'Song $i', 'artist': 'Ann', 'album': 'Days'},
        facts: const FileFacts(codec: 'flac', duration: 200),
      );
    }
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  FactsService service({
    void Function()? onSwitch,
    String? cover,
    String? picture,
    Ffmpeg? ffmpeg,
    void Function()? onChange,
    bool Function()? onMains,
  }) {
    final f = FactsService(
      home,
      settings,
      version: 'test',
      onSwitch: onSwitch,
      ffmpeg: () => ffmpeg,
      onChange: onChange,
      onMains: onMains,
      matcher: () => SongMatcher(
        first: [
          _Knows(Witness.label, cover: cover, picture: picture),
          _Knows(Witness.community),
        ],
      ),
      art: () => ArtWeb(
        userAgent: 't',
        fetch: (u) async => _jpeg(u.path.contains('/artist/') ? 5 : 2),
      ),
    );
    addTearDown(f.close);
    return f;
  }

  test('nothing is done, or said, until it is switched on', () async {
    var said = 0;
    final f = service(cover: _cover, onSwitch: () => said++);
    await f.filler.run();
    final s = f.act(const {});
    expect((s['on'], s['filled'], s['covers']), (false, 0, 0));
    expect((f.refused, f.wanted, said), (false, false, 0));
    expect(home.catalogue.db.select('SELECT 1 FROM song_revisions'), isEmpty);
    f.setOn(true);
    await f.filler.run();
    expect(f.act(const {})['ids'], 3);
  });

  test('covers and pictures: found, shown by the page, taken back', () async {
    final f = service(cover: _cover, picture: _picture)..setOn(true);
    await f.filler.run();
    final s = f.act(const {});
    expect((s['covers'], s['pictures']), (1, 1));
    final art = (s['art'] as List).cast<Map<String, Object?>>();
    final album = art.singleWhere((a) => a['title'] == 'Days');

    final server = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      deviceName: 'T',
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..notifier = (_, _) {};
    final uid = home.catalogue.song(1)!['uid'];
    expect(
      await server.coversFor([
        'song:1',
        'song:$uid',
        'song:99',
        '/no/such.flac',
      ]),
      {
        'song:1': album['hash'],
        // As the phone names a song it streams.
        'song:$uid': album['hash'],
        'song:99': null,
        '/no/such.flac': null,
      },
    );
    expect(server.nowArt(album['hash'] as String)!.readAsBytesSync(), _jpeg(2));
    expect(server.nowArt('0' * 32), isNull);
    expect(server.showsArtists, isTrue);
    expect(server.picturesFor(['ann', 'Bo']).keys, ['ann']);

    // By kind, as the page's dropdowns ask.
    final none = f.act({'undoAll': 'songs'});
    expect((none['covers'], none['pictures'], none['ids']), (1, 1, 0));
    expect(f.act({'undo': album['uid'], 'of': 'pictures'})['covers'], 0);
    expect(f.act({'undoAll': 'pictures'})['pictures'], 0);
    await f.filler.run();
    expect(f.status()['covers'], 0, reason: 'what was undone stays away');
  });

  test(
    'the files’ own covers stay, small ones too: only gaps are filled',
    () async {
      final ff = await Ffmpeg.find();
      if (ff == null) return markTestSkipped('no ffmpeg here');
      final dir = Directory('${tmp.path}/music')..createSync();
      Future<void> make(String album, int size, {String? folder}) async {
        final d = Directory('${dir.path}/$album')..createSync();
        final img = '${d.path}/${folder ?? 'x.png'}';
        await Process.run(ff.path, [
          '-loglevel', 'error', '-f', 'lavfi', //
          '-i', 'testsrc=size=${size}x$size', '-frames:v', '1', img,
        ]);
        await Process.run(ff.path, [
          '-loglevel', 'error', '-f', 'lavfi', '-i', 'sine=duration=1', //
          if (folder == null) ...['-i', img, '-map', '0', '-map', '1'],
          if (folder == null) ...['-disposition:v', 'attached_pic'],
          '${d.path}/1.flac',
        ]);
      }

      await make('Inside', 600);
      await make('Beside', 120, folder: 'cover.png');
      final cat = home.catalogue;
      final loc = cat.ensureLocation(
        uid: 'real',
        kind: 'folder',
        name: 'Real',
        root: dir.path,
        device: home.sync.deviceUid,
      );
      for (final (i, a) in ['Inside', 'Beside', 'Gone'].indexed) {
        cat.addFile(
          loc,
          '$a/1.flac',
          tags: {'title': a, 'artist': 'Bo', 'album': a},
          facts: FileFacts(codec: 'flac', duration: 100.0 + i),
        );
      }
      final states = <Object?>{};
      late final FactsService f;
      f = service(
        cover: _cover,
        ffmpeg: ff,
        onChange: () => states.add(f.status()['state']),
      );
      f.setOn(true);
      await f.filler.run();
      expect(states, containsAll(['covers', 'working', 'idle']));
      final rows = {
        for (final r in cat.db.select(
          'SELECT al.title, aw.origin, aw.width, aw.size FROM albums al '
          'JOIN artwork aw ON aw.hash = al.artwork',
        ))
          r['title']: (r['origin'], r['width']),
      };
      expect(rows, {
        'Inside': ('file', 600),
        'Beside': ('file', 120),
        'Days': ('web', null),
      });
      expect(f.act(const {})['covers'], 1);
    },
  );

  test('fills in without touching the files, and takes it back', () async {
    final f = service()..setOn(true);
    await f.filler.run();
    expect(home.catalogue.staleCount(), 0, reason: 'no file is rewritten');
    final s = f.act(const {});
    expect(
      (s['on'], s['state'], s['songs'], s['waiting'], s['ids']),
      (true, 'idle', 3, 0, 3),
    );
    final first = (s['recent'] as List).first as Map;
    expect((first['fields'] as Map).keys, {'isrc', 'mb_recording'});
    expect(jsonDecode(jsonEncode(s)), isA<Map<String, Object?>>());
    final u = f.act({'undo': first['uid']});
    expect((u['undone'], u['ids']), (1, 2));
    expect(f.act({'undoAll': true})['ids'], 0);
    await f.filler.run();
    expect(f.status()['ids'], 0, reason: 'what was undone stays empty');
  });

  test('Home asks once, then shows what the first songs brought', () async {
    final cat = home.catalogue;
    final f = service(cover: _cover);
    expect(f.card(), {'ask': 'on', 'songs': 3});
    f.setOn(false);
    expect(f.card(), isNull, reason: 'answered');
    f.setOn(true);
    final first = f.card()!; // on its way: Home shows how far
    expect(
      (first['ask'], first['looked'], first['of'], first['state']),
      ('first', 0, 3, 'idle'),
    );
    expect(first['art'], isEmpty);
    final loc = cat.ensureLocation(uid: 'l', kind: 'folder', name: 'Music');
    for (var i = 4; i <= 40; i++) {
      cat.addFile(
        loc,
        '$i.flac',
        tags: {'title': 'Song $i', 'artist': 'Ann', 'album': 'Days'},
        facts: const FileFacts(codec: 'flac', duration: 200),
      );
    }
    await f.filler.run();
    final c = f.card()!;
    expect((c['ask'], c['ids'], c['covers']), ('look', firstLook, 1));
    expect(c['art'], hasLength(1));
    expect(f.status()['state'], 'review');
    await f.filler.run();
    expect(f.status()['ids'], firstLook, reason: 'it waits');
    // A phone may say so too.
    expect(f.act({'go': true})['state'], 'idle');
    expect(f.card(), isNull);
    await f.filler.run();
    expect(f.status()['ids'], 40);
  });

  test('stopped at the first look, switching it on again is a yes', () async {
    final f = service()..setOn(true);
    for (var i = 0; i < firstLook; i++) {
      home.catalogue.db.execute(
        'INSERT OR REPLACE INTO song_lookups (uid, key, verdict, at) '
        "VALUES (?, '', 'sure', 0)",
        ['u$i'],
      );
    }
    expect(f.reviewing, isTrue);
    f.setOn(false);
    expect(f.card(), isNull);
    f.setOn(true);
    expect((f.reviewing, f.card()), (false, null));
  });

  test('a library smaller than the first look ends without a card', () async {
    final f = service()..setOn(true);
    expect(f.card()!['of'], 3);
    await f.filler.run();
    expect((f.card(), f.status()['waiting']), (null, 0));
  });

  test('what a pass fills in is told once it ends, an edit at once', () async {
    final cat = home.catalogue;
    int own() => home.sync.vector()[home.sync.deviceUid] ?? 0;
    // What the server compares, and what is really there, at every step.
    final told = <int>[], really = <int>[];
    late final FactsService f;
    f = service(
      cover: _cover,
      picture: _picture,
      onChange: () {
        if (!f.filler.busy) return;
        told.add(own() - f.untold);
        really.add(own());
        if (really.length == 2) cat.editSong(3, {'year': '1999'}, author: 'me');
      },
    );
    f.setOn(true);
    final before = own();
    await f.filler.run();
    expect(really.last, greaterThan(really.first));
    expect(told.first, before);
    expect(told.last, greaterThan(before), reason: 'the edit');
    expect(told.toSet(), hasLength(2), reason: 'and nothing else');
    expect(f.untold, 0);
    expect(own(), greaterThan(told.last));
  });

  test('artists: found, listed, taken back', () async {
    final f = service()..setOn(true);
    final db = home.catalogue.db;
    final uid = db
        .select("SELECT uid FROM artists WHERE name = 'Ann'")
        .first[0];
    fillArtist(
      db,
      '$uid',
      const ArtistFacts(
        id: 'm',
        country: 'GB',
        genres: [(name: 'trip hop', count: 3)],
      ),
    );
    final s = f.act(const {});
    expect(s['artists'], 1);
    expect(s['artistFacts'], [
      {
        'uid': uid,
        'artist': 'Ann',
        'genres': ['trip hop'],
        'country': 'GB',
      },
    ]);
    expect(f.act({'undo': uid})['artists'], 0);
  });

  test('on its battery only new songs; the others wait for mains', () async {
    var mains = false;
    final f = service(onMains: () => mains)..setOn(true);
    final cat = home.catalogue;
    final q = songsToFill(cat.db).firstWhere((q) => q.id == 1);
    applyFill(
      cat,
      FillPlan(id: q.id, key: lookupKey(q), verdict: Verdict.later),
      now: DateTime.now().subtract(const Duration(days: 1)),
    );
    expect(f.status()['state'], 'idle', reason: 'new songs are done');
    await f.filler.run();
    final s = f.status();
    expect((s['state'], s['ids'], s['waiting']), ('mains', 2, 1));
    mains = true;
    expect(f.status()['state'], 'idle');
    await f.filler.run();
    final e = f.status();
    expect((e['state'], e['ids'], e['waiting']), ('idle', 3, 0));
    mains = false;
    expect(f.status()['state'], 'idle', reason: 'nothing waits');
  });

  test('given to a phone it stops; given back it goes on', () async {
    final cat = home.catalogue, me = home.sync.deviceUid;
    sayWhoIAm(
      cat,
      uid: me,
      name: 'Desk',
      kind: 'mac',
      role: DeviceRole.companion,
      can: {DeviceCan.factsAble, DeviceCan.facts},
    );
    cat.db.execute(
      'INSERT INTO devices (uid, name, kind, role, created, seen, can) '
      "VALUES ('px', 'Pixel', 'phone', 'phone', 1, 1, ?)",
      [
        jsonEncode([DeviceCan.factsAble, DeviceCan.facts]),
      ],
    );
    final f = service();
    List<Object?> names() => [
      for (final d in (f.status()['who'] as Map)['devices'] as List)
        (d as Map)['name'],
    ];
    expect(names(), ['Desk', 'Pixel']);
    final s = f.act({'who': 'px'});
    expect(
      (s['by'], s['on'], (s['who'] as Map)['pick']),
      ('Pixel', true, 'px'),
    );
    f.setOn(true);
    await f.filler.run();
    expect(f.status()['ids'], 0, reason: 'the phone does it');
    // It was off here: giving it to this computer switches it on, once.
    f.setOn(false);
    expect(f.act({'who': me})['by'], isNull);
    expect(f.on, isTrue);
    await f.filler.run();
    expect(f.status()['ids'], 3);
    f.setOn(false);
    f.settle();
    expect(f.on, isFalse);
    f.act({'who': null});
    expect((f.status()['who'] as Map)['pick'], isNull);
  });

  test('switched off while it works, it stops and writes no more', () async {
    late final FactsService f;
    f = service(
      onChange: () {
        if (f.filler.done == 1) f.setOn(false);
      },
    );
    f.setOn(true);
    await f.filler.run();
    expect(f.act(const {})['ids'], 1);
    expect(f.filler.state, isNot('working'));
  });

  test('switched off it does nothing, and says so to the household', () async {
    var said = 0;
    final f = service(onSwitch: () => said++);
    f.act({'on': true});
    f.act({'on': false});
    expect((said, f.refused), (2, true));
    await f.filler.run();
    expect((f.status()['on'], f.status()['filled']), (false, 0));
    expect(Settings.load(home).get('auto_facts'), false);
  });

  test('a phone follows it live, and says what of the unsure to use', () async {
    final f = service()..setOn(true);
    await f.filler.run();
    final live = f.act({'live': true});
    expect(live.keys, {'live', 'on', 'working', 'done', 'looking', 'last'});
    expect(live['done'], 3);
    expect(live['looking'], isEmpty);
    expect((f.status()['looked'], (f.status()['last'] as List).length), (3, 3));
    final db = home.catalogue.db;
    db.execute('UPDATE song_lookups SET offers = ?', [
      encodeOffers({
        'genre': [
          FactOffer('Pop', ['deezer']),
        ],
      }),
    ]);
    final s = f.act(const {});
    expect((s['unsure'], (s['offers'] as List).length), (3, 3));
    final uids = [
      for (final o in (s['offers'] as List).cast<Map<String, Object?>>())
        '${o['uid']}',
    ];
    f.act({'use': uids[0], 'field': 'genre', 'value': 'Pop'});
    f.act({'use': uids[1], 'field': 'genre', 'value': 'Not offered'});
    final after = f.act({'leave': uids[2], 'field': 'genre'});
    expect(after['unsure'], 1);
    expect(
      db.select("SELECT uid FROM songs WHERE genre = 'Pop'").single[0],
      uids[0],
    );
  });

  test('a phone asks for it, with its key only', () async {
    final server = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      deviceName: 'T',
      trustLoopback: false, // as over Wi-Fi
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..notifier = (_, _) {};
    await server.start();
    addTearDown(server.stop);
    Future<(int, Map)> call(String method, {Object? body, String? key}) async {
      final c = HttpClient();
      final r = await c.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${server.port}/api/v1/facts'),
      );
      r.headers.set('x-link-protocol', '$linkProtocol');
      if (key != null) r.headers.set('authorization', 'Bearer $key');
      if (body != null) r.write(jsonEncode(body));
      final a = await r.close();
      final j = jsonDecode(await utf8.decodeStream(a)) as Map;
      c.close();
      return (a.statusCode, j);
    }

    expect((await call('GET')).$1, 401);
    final (status, j) = await call('GET', key: server.token);
    expect((status, j['on'], j['waiting']), (200, false, 3));
    final yes = await call('POST', key: server.token, body: {'on': true});
    expect(yes.$2['on'], true);
    final off = await call('POST', key: server.token, body: {'on': false});
    expect(off.$2['on'], false);
  });
}
