// Filling in what songs lack on the phone (5.3): by itself when no computer
// does it, only in sight and off mobile data; the computer's switch, list and
// Undo when one does; the card on Settings → Metadata, and Home's, which asks
// once and after the first songs.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceCan;
import 'package:mai_an_core/song_match.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/metadata/song_facts.dart';
import 'package:mai_an_lab/metadata/song_facts_view.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/ui/tokens.dart';

/// Called while a source is asked.
void Function()? asking;

/// Knows every song and gives it an ISRC, a year and its artist's country.
class _Knows implements SongSource {
  _Knows(this.witness, this.asked);
  @override
  final Witness witness;
  final List<String> asked;
  @override
  String get name => witness.name;
  @override
  Future<List<Candidate>> find(SongQuery q) async {
    asked.add(q.title);
    asking?.call();
    return [
      Candidate(
        source: name,
        witness: witness,
        id: 'id-${q.id}',
        title: q.title,
        artist: q.artist,
        album: q.album,
        seconds: q.seconds,
        isrcs: {'USABC120000${q.id}'},
        albumDate: '1997',
        firstDate: '1997',
      ),
    ];
  }

  @override
  Future<Candidate> complete(Candidate c, SongQuery q) async => c;
  @override
  void close() {}
}

void main() {
  late Directory dir;
  late LibraryRepository repo;
  final asked = <String>[], told = <String>{};
  var on = true,
      sight = true,
      mobile = false,
      saver = false,
      reloads = 0,
      stations = 0;
  CompanionClient? client;

  Future<void> open() async {
    asked.clear();
    told.clear();
    (on, sight, mobile, reloads) = (true, true, false, 0);
    saver = false;
    stations = 0;
    asking = null;
    client = null;
    dir = Directory.systemTemp.createTempSync('song_facts');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
        (
          "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
          const [],
        ),
        for (final i in [1, 2])
          (
            'INSERT INTO tracks (id, album_id, title, track_num, path, '
                "duration, format, added_date) VALUES ($i, 1, 'Song $i', $i, "
                "'/m/$i.flac', 200, 'flac', 100)",
            const [],
          ),
      ],
    );
  }

  Future<void> shut() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  }

  SongFacts make() => SongFacts(
    repository: () => repo,
    companion: () => client,
    enabled: () => on,
    setEnabled: (v) async {
      on = v;
      return true;
    },
    refreshStations: () async => stations++,
    inSight: () => sight,
    metered: () async => mobile,
    saving: () async => saver,
    reloadLibrary: () async => reloads++,
    told: told.contains,
    tell: told.add,
    userAgent: 'test',
    matcher: () => SongMatcher(
      first: [_Knows(Witness.label, asked), _Knows(Witness.community, asked)],
    ),
  );

  /// A computer's record as a sync brings it.
  Future<void> computer({required bool does}) => repo.debugExecute([
    (
      'INSERT OR REPLACE INTO devices (uid, name, kind, role, created, seen, can) '
          "VALUES ('pc', 'Desk', 'mac', 'companion', 1, ?, ?)",
      [
        DateTime.now().millisecondsSinceEpoch / 1000,
        jsonEncode([does ? DeviceCan.facts : DeviceCan.factsOff]),
      ],
    ),
  ]);

  group('the service', () {
    late SongFacts f;
    setUp(() async {
      await open();
      f = make();
    });
    tearDown(() async {
      f.dispose();
      await shut();
    });

    test('with no computer the phone does it, and takes it back', () async {
      await f.filler.run();
      expect(reloads, 1, reason: 'once, not per song');
      await f.refresh();
      expect((f.view!.filled, f.view!.waiting, f.view!.by), (2, 0, null));
      expect(f.view!.recent.first['fields'], containsPair('isrc', isNotNull));
      await f.act({'undo': f.view!.recent.first['uid']});
      expect(f.view!.filled, 1);
      await f.act({'undoAll': true});
      expect(f.view!.filled, 0);
      asked.clear();
      await f.filler.run();
      expect(asked, isEmpty, reason: 'nothing is left to ask about');
      expect(f.filler.filled, 2);
    });

    test(
      'not when off, out of sight, on mobile data, saving or alone',
      () async {
        on = false;
        await f.filler.run();
        (on, sight) = (true, false);
        await f.filler.run();
        (sight, mobile) = (true, true);
        await f.filler.run();
        expect(asked, isEmpty);
        await f.refresh();
        expect(factsLine(f.view!), contains('Wi-Fi'));
        (mobile, saver) = (false, true);
        await f.filler.run();
        expect(asked, isEmpty);
        await f.refresh();
        expect(factsLine(f.view!), contains('battery saver'));
        saver = false;
        await f.filler.run();
        expect(asked, isNotEmpty);
      },
    );

    test('the household is told once a pass ends; an edit at once', () async {
      var told = 0;
      final during = <int>[];
      final sub = repo.companionChanges.listen((_) => told++);
      addTearDown(sub.cancel);
      asking = () => during.add(told);
      await f.filler.run();
      await repo.factsAsk(); // what was sent has arrived
      expect(during.toSet(), {0});
      expect(told, 1);
      // Nothing new, nothing told.
      await f.filler.run();
      await repo.factsAsk();
      expect(told, 1);
      final uid = (await repo.factsStatus())['recent'] as List;
      await repo.applyEdit(EditKind.song, '${(uid.first as Map)['uid']}', {
        'genre': 'Laiko',
      });
      await repo.factsAsk();
      expect(told, 2);
    });

    test('a pass is not counted through again after every song', () async {
      await repo.debugExecute([
        for (var i = 3; i <= 12; i++)
          (
            'INSERT INTO songs (uid, title, artist, album, album_id, duration, '
                "created, updated) SELECT 'u$i', 'Song $i', artist, album, "
                'album_id, 200, created, updated FROM songs LIMIT 1',
            const [],
          ),
      ]);
      final seen = <FactsView?>{};
      f.addListener(() => seen.add(f.view));
      await f.filler.run();
      expect(f.filler.done, 12);
      await f.refresh();
      expect(f.view!.filled, 12, reason: 'the end is always read');
      expect(seen.length, lessThan(6));
    });

    test('songs that only lack an ID are left alone', () async {
      await repo.debugExecute([
        (
          "INSERT INTO artwork (hash, type, size) VALUES ('p', '', 1), ('c', '', 1)",
          const [],
        ),
        ("UPDATE songs SET year = '1997', genre = 'Pop'", const []),
        (
          "UPDATE artists SET country = 'GR', picture = 'p', "
              "genres = '[{\"name\": \"pop\"}]'",
          const [],
        ),
        ("UPDATE albums SET artwork = 'c'", const []),
      ]);
      await f.refresh();
      expect(f.view!.waiting, 0);
      await f.filler.run();
      expect(asked, isEmpty);
    });

    test(
      'switched off in the settings, what is on its way is dropped',
      () async {
        asking = () {
          on = false;
          f.switched();
        };
        await f.filler.run();
        expect(asked, isNotEmpty);
        await f.refresh();
        expect((f.view!.filled, f.view!.ids), (0, 0));
        asking = null;
        on = true;
        f.switched();
        await f.filler.run();
        await f.refresh();
        expect(f.view!.filled, 2);
      },
    );

    test('Auto-Play follows when genres of artists came', () async {
      await f.artistsMoved();
      expect(stations, 0, reason: 'what was there at the start is known');
      await repo.debugExecute([
        (
          'UPDATE artists SET genres = \'[{"name": "rock", "count": 1}]\', '
              "country = 'GR', found = 'country,genres'",
          const [],
        ),
      ]);
      await f.artistsMoved();
      await f.artistsMoved();
      expect(stations, 1);
      await f.refresh();
      expect(
        (f.view!.artists, foundLine(f.view!)),
        (1, 'genre or country of 1 artist'),
      );
      final a = f.view!.artistFacts.single;
      expect(
        [a['artist'], a['country'], a['genres']],
        [
          'Ana',
          'GR',
          ['rock'],
        ],
      );
      await f.act({'undo': a['uid']});
      expect((f.view!.artists, foundLine(f.view!)), (0, ''));
    });

    test('what it says was found, and what it waits for', () {
      FactsView v(Map<String, Object?> j) => FactsView.of({'on': true, ...j});
      expect(
        foundLine(v({'filled': 2, 'covers': 1, 'ids': 9})),
        '2 songs, 1 cover',
      );
      expect(foundLine(v({'ids': 9})), 'only IDs, for 9 songs');
      expect(
        coversLine(
          v({
            'left': 1,
            'leftTo': ['Pixel'],
          }),
        ),
        startsWith('1 cover waits for Pixel'),
      );
      final wait = FactsView.of(const {
        'on': true,
        'songs': 5,
        'waiting': 3,
        'state': 'mains',
      }, by: 'Desk');
      expect(wait.busy, isFalse);
      expect(factsLine(wait), endsWith('Goes on when Desk is plugged in.'));
    });

    test('what nobody was sure of is used only when told', () async {
      await f.filler.run();
      await repo.debugExecute([
        (
          "UPDATE song_lookups SET offers = ? WHERE uid = "
              '(SELECT uid FROM songs WHERE id = 1)',
          [
            jsonEncode({
              'genre': [
                {
                  'value': 'Pop',
                  'from': ['deezer'],
                },
              ],
            }),
          ],
        ),
      ]);
      await f.refresh();
      expect(f.view!.unsure, 1);
      final o = f.view!.offers.single;
      expect(offerWhy(o), 'Only Deezer says so');
      final uid = '${o['uid']}';
      Future<Map<String, Object?>> song() async =>
          (await repo.readEdit(EditKind.song, uid: uid))!;
      expect((await song())['genre'], '');
      await f.act({'use': uid, 'field': 'genre', 'value': 'Pop'});
      expect(f.view!.offers, isEmpty);
      final d = await song();
      expect((d['genre'], d['year']), ('Pop', '1997'));
      expect(d['found'], containsAll(['genre', 'year']));
      // Typed over, it is the user's own; emptied, it stays empty.
      await repo.applyEdit(EditKind.song, uid, {'genre': 'Soul', 'year': ''});
      final e = await song();
      expect((e['genre'], e['year']), ('Soul', ''));
      expect(e['found'], isNot(anyOf(contains('genre'), contains('year'))));
      await f.filler.run();
      expect((await song())['year'], '');
    });

    test('in words: what came of a song, and why it needs a look', () {
      LookLine l(Map<String, Object?> j) => LookLine.of(j);
      expect(
        lookResult(
          l({
            'result': 'found',
            'got': {'year': '1991', 'cover': true},
            'unsure': ['genre'],
          }),
        ),
        'Found year 1991 · cover. Not sure of the genre',
      );
      expect(lookResult(l({'result': 'known'})), 'Nothing new found');
      expect(
        lookResult(l({'result': 'unknown'})),
        'No service knows this song',
      );
      Map<String, Object?> o(String verdict, List<List<String>> from) => {
        'verdict': verdict,
        'fields': {
          'genre': [
            for (final f in from) {'value': 'x', 'from': f},
          ],
        },
      };
      expect(
        offerWhy(
          o('sure', [
            ['deezer'],
            ['musicbrainz'],
          ]),
        ),
        'The services disagree',
      );
      expect(
        offerWhy(
          o('oneWitness', [
            ['deezer'],
          ]),
        ),
        'Only Deezer knows it',
      );
      expect(
        sourcesLine(['deezer', 'musicbrainz', 'itunes']),
        'Deezer, MusicBrainz and iTunes',
      );
    });

    test('Home asks once, unless there is a computer to ask at', () async {
      on = false;
      await f.refreshAsk();
      expect(f.ask, FactsAsk.turnOn);
      await computer(does: false);
      await repo.debugExecute([
        ("UPDATE devices SET can = '[]' WHERE uid = 'pc'", const []),
      ]);
      await f.refreshAsk();
      expect(f.ask, isNull, reason: 'the computer asks');
      await repo.debugExecute([
        ("DELETE FROM devices WHERE uid = 'pc'", const []),
      ]);
      await f.refreshAsk();
      expect(f.ask, FactsAsk.turnOn);
      await f.act({'on': false});
      expect((on, f.ask), (false, null));
      await f.filler.run();
      expect(asked, isEmpty);
    });

    test('while the first songs are looked up, Home shows how far', () async {
      await f.refreshAsk();
      expect(f.ask, FactsAsk.first);
      expect((f.view!.looked, f.view!.firstOf, f.view!.busy), (0, 2, true));
      await f.filler.run();
      await f.refreshAsk();
      expect(f.ask, isNull, reason: 'a small library: nothing left');
    });

    test('after the first songs it waits to be told to go on', () async {
      await f.refresh(); // makes its table
      await repo.debugExecute([
        for (var i = 0; i < firstLook; i++)
          (
            'INSERT INTO song_lookups (uid, key, verdict, at) '
                "VALUES ('u$i', '', 'sure', 0)",
            const [],
          ),
      ]);
      await f.filler.run();
      expect((f.filler.state, asked.length), ('review', 0));
      await f.refreshAsk();
      expect((f.ask, f.view!.state), (FactsAsk.look, 'review'));
      await f.act({'go': true});
      expect(f.ask, isNull);
      expect(f.view!.state, isNot('review'));
      // It goes on by itself.
      for (var i = 0; i < 100 && f.filler.done < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect((asked.isEmpty, f.filler.done), (false, 2));
    });

    test('a computer is asked often for what it looks up now only', () async {
      HttpOverrides.global = null;
      await computer(does: true);
      final got = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final body = await utf8.decodeStream(req);
        got.add(body);
        req.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'live': body.contains('live'),
              'on': true,
              'state': 'working',
              'songs': 10,
              'waiting': 4,
              'done': got.length,
              'looking': [
                {
                  'song': 7,
                  'title': 'T',
                  'artist': 'A',
                  'steps': {'deezer': 'found', 'musicbrainz': 'asking'},
                },
              ],
            }),
          );
        await req.response.close();
      });
      client = CompanionClient('127.0.0.1', port: server.port, authToken: 't');
      await f.refresh();
      expect(f.live.value.looking.single.steps['deezer'], 'found');
      await f.peek();
      await f.peek();
      await f.peek();
      expect(got, ['', '{"live":true}', '{"live":true}', '']);
      expect(f.live.value.done, 4);
      sight = false;
      await f.peek();
      expect(got, hasLength(4));
    });

    test('a computer goes first, also when it is switched off there', () async {
      await computer(does: true);
      await f.filler.run();
      expect(asked, isEmpty);
      await f.refresh();
      expect(
        factsLine(f.view!),
        startsWith('Desk does this for all your devices.'),
      );
      await computer(does: false);
      await f.filler.run();
      expect(asked, isEmpty);
      await f.refresh();
      expect(
        (f.view!.on, factsLine(f.view!)),
        (false, 'Switched off on Desk.'),
      );
      await expectLater(f.act({'on': true}), throwsStateError);
      expect(on, isTrue, reason: 'the phone\'s own switch is left alone');
    });

    test('the computer is away: new songs are looked up here', () async {
      await repo.syncHello('Pixel');
      await computer(does: true);
      on = false; // it was never switched on here
      await repo.debugExecute([('UPDATE songs SET created = 5', const [])]);
      await f.filler.run();
      expect(asked, isEmpty, reason: 'the older ones wait for it');
      await repo.debugExecute([
        (
          'UPDATE songs SET created = ? WHERE id = 1',
          [DateTime.now().millisecondsSinceEpoch / 1000 + 60],
        ),
      ]);
      await f.filler.run();
      expect(asked.toSet(), {'Song 1'});
      await f.refresh();
      expect((f.view!.by, f.view!.standsIn), ('Desk', true));
      expect(factsLine(f.view!), contains('this phone looks up new songs'));
      expect(on, isFalse);
      // Picked by name it is waited for.
      asked.clear();
      await f.act({'who': 'pc'});
      await repo.debugExecute([('DELETE FROM song_lookups', const [])]);
      await f.filler.run();
      expect(asked, isEmpty);
      expect(f.view!.standsIn, isFalse);
    });

    test('given to this phone, it does all of it', () async {
      await repo.syncHello('Pixel');
      await computer(does: true);
      on = false;
      await f.settle();
      await f.act({'who': f.who.self});
      expect(on, isTrue);
      expect(f.who.pick, f.who.self);
      await f.filler.run();
      expect(asked.toSet(), {'Song 1', 'Song 2'});
      await f.refresh();
      expect(f.view!.by, isNull);
      // Switched off afterwards, it stays off.
      await f.act({'on': false});
      await f.settle();
      expect(on, isFalse);
      await f.act({'who': null});
      expect(f.view!.by, 'Desk');
    });

    test('its list, switch and Undo are the computer\'s', () async {
      HttpOverrides.global = null; // the widget test's blocks the network
      await computer(does: true);
      final got = <Object?>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final body = await utf8.decodeStream(req);
        got.add('${req.method} ${req.uri.path} $body');
        req.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'on': !body.contains('false'),
              'state': 'working',
              'songs': 10,
              'waiting': 4,
              'filled': 1,
              'recent': [
                {
                  'uid': 'u1',
                  'title': 'T',
                  'artist': 'A',
                  'fields': {'year': '1997'},
                },
              ],
            }),
          );
        await req.response.close();
      });
      client = CompanionClient('127.0.0.1', port: server.port, authToken: 't');
      await f.refresh();
      expect(factsLine(f.view!), '6 of 10 songs checked on Desk');
      await f.act({'undo': 'u1'});
      await f.act({'on': false});
      expect(f.view!.on, isFalse);
      expect(got, [
        'GET /api/v1/facts ',
        'POST /api/v1/facts {"undo":"u1"}',
        'POST /api/v1/facts {"on":false}',
      ]);
    });
  });

  testWidgets('Home\'s card, on a small phone', (tester) async {
    tester.view.physicalSize = const Size(320 * 3, 700 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.runAsync(open);
    on = false;
    final f = make();
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    if (Platform.environment['FONTS'] case final fonts?) {
      await tester.runAsync(() async {
        final b = File('$fonts/Roboto-Regular.ttf').readAsBytesSync();
        await (FontLoader(
          'Roboto',
        )..addFont(Future.value(ByteData.sublistView(b)))).load();
      });
    }
    final shot = GlobalKey();
    Future<void> save(String name) async {
      final out = Platform.environment['SHOT'];
      if (out == null) return;
      await tester.runAsync(() async {
        final o = shot.currentContext!.findRenderObject()!;
        final img = await (o as RenderRepaintBoundary).toImage(pixelRatio: 2);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    var opened = 0;
    Widget home([Key? key]) => RepaintBoundary(
      key: shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: Tokens.theme(),
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              FactsHomeCard(key: key, facts: f, onOpen: () => opened++),
            ],
          ),
        ),
      ),
    );
    await tester.pumpWidget(home());
    await settle();
    expect(find.text('Fill in missing details?'), findsOneWidget);
    await save('ask');
    await tester.tap(find.text('Turn on'));
    await settle();
    expect(on, isTrue);
    expect(find.text('Fill in missing details?'), findsNothing);
    f.view = FactsView.of({
      'on': true,
      'state': 'working',
      'now': 'Ana – A song with a rather long name that has to be cut',
      'songs': 900,
      'waiting': 893,
      'looked': 7,
      'filled': 4,
    });
    f.ask = FactsAsk.first;
    await tester.pumpWidget(home(const ValueKey('again')));
    await tester.pump();
    expect(find.text('Looking up your first 20 songs'), findsOneWidget);
    expect(find.text('7 of 20 looked up · Found: 4 songs'), findsOneWidget);
    await save('first');
    await tester.pumpWidget(home());
    // Nothing begun on the test's clock is awaited off it: that never ends.
    for (var i = 0; i < 10 && f.filler.done < 2; i++) {
      await settle();
    }
    expect(f.filler.done, 2);
    await tester.runAsync(
      () => repo.debugExecute([
        for (var i = 0; i < firstLook; i++)
          (
            'INSERT INTO song_lookups (uid, key, verdict, at) '
                "VALUES ('u$i', '', 'sure', 0)",
            const [],
          ),
      ]),
    );
    f.refreshAsk().ignore();
    await settle();
    expect(find.text('Does this look right?'), findsOneWidget);
    expect(find.textContaining('2 songs'), findsOneWidget);
    await save('look');
    await tester.tap(find.text('See them'));
    await settle();
    expect(opened, 1);
    await tester.tap(find.text('Keep going'));
    await settle();
    expect(find.text('Does this look right?'), findsNothing);
    expect(on, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    f.dispose();
    await tester.runAsync(shut);
  });
}
