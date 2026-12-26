// The Edit of the control page (5.3): what it reads for a right-click, and
// what a save changes in the library.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/song_match.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/library_edit.dart';
import '../src/library_link.dart';
import '../src/playback.dart';
import '../src/server.dart';
import '../src/song_page.dart';
import '../src/ui_server.dart';
import 'seed_library.dart';

Uint8List _jpeg(int tone) => Uint8List.fromList([
  0xFF, 0xD8, 0xFF, 0xE0, 0, 4, tone, 0, 0xFF, 0xC0, 0, 11, 8, //
  0, 250, 0, 250, 1, 1, 0x11, 0, 0xFF, 0xD9,
]);

const _online = 'https://a.dzcdn.net/images/cover/ab/1000x1000-0.jpg';

class _Offers implements PictureSource {
  @override
  String get name => 'shop';
  @override
  Future<List<PictureOffer>> pictures(String artist) async => [
    PictureOffer(_online, artist),
  ];
  @override
  Future<List<PictureOffer>> covers(String album, String artist) async =>
      throw const SourceUnavailable('away');
}

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late LibraryEdit edit;
  late SongPage page;
  late List<String> saved;
  var off = 0;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maian_edit_');
    home = MaiAnHome('${tmp.path}/home');
    seedPhone(home, {
      'tracks': [
        for (final (p, t, a, al) in [
          ('/m/1.flac', 'Alpha', 'Ana', 'Hits'),
          ('/m/2.flac', 'Beta', 'Ana', 'Hits'),
          ('/m/3.flac', 'Gamma', 'Ben', 'Hits'),
          ('/m/4.flac', 'Delta', 'Cleo & Dan', 'Two'),
        ])
          {'p': p, 't': t, 'a': a, 'aa': a, 'al': al, 'd': 100, 'g': 'Pop'},
      ],
      'playlists': [
        {
          'id': 1,
          'name': 'Road',
          'paths': ['/m/1.flac', '/m/4.flac'],
        },
      ],
    });
    final playback = MacPlayback(home);
    page = SongPage(home.catalogue, playback);
    saved = [];
    off = 0;
    edit = LibraryEdit(
      home.catalogue,
      songOf: playback.songOf,
      version: 'test',
      onSaved: (refs) => saved = refs,
      onPictureOff: () => off++,
      sources: () => [_Offers()],
      web: () => ArtWeb(userAgent: 't', fetch: (u) async => _jpeg(7)),
    );
    addTearDown(edit.close);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, Object?> item(Map<String, Object?> q) =>
      edit.read(q)['item']! as Map<String, Object?>;
  Matcher refused(String why) =>
      throwsA(isA<EditRefused>().having((e) => '$e', 'why', contains(why)));

  test('a song by its row, and saved: its rows follow', () async {
    final song = item({'kind': 'song', 'ref': '/m/1.flac'});
    expect(
      [song['title'], song['by']],
      [
        'Alpha',
        ['Ana'],
      ],
    );
    expect(edit.read({'kind': 'song', 'ref': '/m/1.flac'})['words'], {
      'artists': containsAll(['Ana', 'Ben']),
    });
    final r = await edit.save({
      'kind': 'song',
      'uid': song['uid'],
      'changes': {
        'title': 'Alpha!',
        'guests': ['Ben'],
      },
    });
    expect((r['item']! as Map)['guests'], ['Ben']);
    expect(saved, contains('/m/1.flac'));
    expect(saved.where((r) => r.startsWith('song:')), hasLength(1));
    expect(() => edit.read({'kind': 'song', 'ref': '/no'}), refused('longer'));
  });

  test('an album by its name asks which one; by a song it knows', () {
    final many = edit.read({'kind': 'album', 'name': 'Hits'});
    final choices = (many['choices']! as List).cast<Map<String, Object?>>();
    expect(
      [for (final c in choices) (c['artist'], c['songs'])],
      [('Ana', 2), ('Ben', 1)],
    );
    final one = item({'kind': 'album', 'uid': choices.last['uid']});
    expect((one['title'], one['artist']), ('Hits', 'Ben'));
    expect(item({'kind': 'album', 'ref': '/m/2.flac'})['artist'], 'Ana');
  });

  test('an artist: the names that may be several, and one taken', () async {
    final read = edit.read({'kind': 'artist', 'name': 'Cleo & Dan'});
    final joint = ((read['item']! as Map)['joint'] as List).single as Map;
    expect(joint['acts'], ['Cleo & Dan']);
    expect(joint['parts'], ['Cleo', 'Dan']);
    final countries = (read['words']! as Map)['countries'] as List;
    expect(
      countries,
      contains(equals({'code': 'GR', 'name': 'Greece', 'here': false})),
    );
    await edit.save({
      'kind': 'artist',
      'uid': (read['item']! as Map)['uid'],
      'changes': {
        'joint': [
          {
            'name': 'Cleo & Dan',
            'acts': ['Cleo', 'Dan'],
          },
        ],
      },
    });
    expect(item({'kind': 'song', 'ref': '/m/4.flac'})['by'], ['Cleo', 'Dan']);
  });

  test('pictures: found, chosen, for the whole album, taken off', () async {
    expect((await edit.pictures({'artist': 'Ana'})).single['url'], _online);
    for (final (from, n) in [('shop', 1), ('another', 0)]) {
      expect(
        await edit.pictures({'artist': 'Ana', 'from': from}),
        hasLength(n),
      );
    }
    await expectLater(
      edit.pictures({'album': 'Hits', 'artist': 'Ana'}),
      refused('reach'),
    );
    final uid = item({'kind': 'song', 'ref': '/m/1.flac'})['uid'];
    Future<Object?> pick(Map<String, Object?> p) => edit.save({
      'kind': 'song',
      'uid': uid,
      'changes': const <String, Object?>{},
      'picture': p,
    });
    await pick({'url': _online});
    expect(saved, containsAll(['/m/1.flac', '/m/2.flac']));
    final cover = item({'kind': 'song', 'ref': '/m/2.flac'})['picture']! as Map;
    expect(cover['chosen'], isTrue);
    await pick({'jpeg': base64Encode(_jpeg(9)), 'song_only': true});
    expect(saved, isNot(contains('/m/2.flac')));
    expect(item({'kind': 'song', 'ref': '/m/1.flac'})['song_only'], isTrue);
    expect(off, 0);
    await pick({'off': true, 'song_only': true});
    expect(off, 1);
    for (final bad in [
      {'jpeg': base64Encode(utf8.encode('no picture'))},
      {'jpeg': '%%'},
    ]) {
      await expectLater(pick(bad), refused('can’t be used'));
    }
  });

  test('a playlist: its cover shows in the list of them', () async {
    final uid = item({'kind': 'playlist', 'id': 1})['uid'];
    await edit.save({
      'kind': 'playlist',
      'uid': uid,
      'changes': {'name': 'Roads', 'color': '#30D158'},
      'picture': {'jpeg': base64Encode(_jpeg(3))},
    });
    final p = (LibraryLink(home).toJson()['playlists']! as List).single as Map;
    expect((p['name'], p['color']), ('Roads', '#30D158'));
    expect(
      p['cover'],
      (item({'kind': 'playlist', 'id': 1})['picture']! as Map)['hash'],
    );
  });

  test('several songs: what they share, in the order asked', () {
    final many = item({
      'kind': 'songs',
      'refs': ['/m/3.flac', '/m/1.flac', '/m/1.flac', '/gone'],
    });
    expect(many['mixed'], ['artist']);
    expect(
      (many['album'], many['genre'], many['artist']),
      ('Hits', 'Pop', null),
    );
    final ids = (many['ids']! as List).cast<int>();
    expect(ids, hasLength(2));
    page.batchEdit(ids, {'genre': 'Rock'}, renumber: true, startTrack: 5);
    final third = item({'kind': 'song', 'ref': '/m/3.flac'});
    expect((third['genre'], '${third['track_no']}'), ('Rock', '5'));
    expect(
      () => item({'kind': 'songs', 'refs': <String>[]}),
      refused('longer'),
    );
  });

  test('Metadata lists albums under the Edit\'s own keys', () {
    final rows = (page.browse(mode: 'albums')['rows']! as List)
        .cast<Map<String, Object?>>();
    expect(rows, hasLength(3));
    for (final r in rows) {
      final a = item({'kind': 'album', 'uid': r['key']});
      expect((a['title'], a['artist']), (r['album'], r['artist']));
    }
  });

  test('over the page: read, save and a refusal in words', () async {
    final srv = CompanionServer(
      home: home,
      settings: Settings.load(home)..set('receive_dir', '${tmp.path}/in'),
      port: 0,
      pin: '4821',
      deviceName: 'Mac',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..notifier = (_, _) {};
    await srv.start();
    addTearDown(srv.stop);
    final ui = UiServer(srv, port: 0);
    await ui.start();
    addTearDown(ui.stop);
    final c = HttpClient();
    addTearDown(() => c.close(force: true));
    Future<(int, Map<String, Object?>)> post(String path, Object body) async {
      final req = await c.postUrl(
        Uri.parse('http://localhost:${ui.port}$path'),
      );
      req.headers
        ..set('x-maian', '1')
        ..contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
      final r = await req.close();
      return (
        r.statusCode,
        jsonDecode(await utf8.decodeStream(r)) as Map<String, Object?>,
      );
    }

    final (code, read) = await post('/api/edit', {
      'kind': 'artist',
      'name': 'Ben',
    });
    expect(code, 200);
    final uid = (read['item']! as Map)['uid'];
    final (no, why) = await post('/api/edit/save', {
      'kind': 'nothing',
      'uid': uid,
    });
    expect((no, why['error']), (400, 'What should be edited?'));
    final (ok, done) = await post('/api/edit/save', {
      'kind': 'artist',
      'uid': uid,
      'changes': {'name': 'Benn'},
    });
    expect((ok, (done['item']! as Map)['name']), (200, 'Benn'));
    final (cov, covers) = await post('/api/covers', {
      'paths': ['/m/1.flac'],
    });
    expect(cov, 200);
    expect(covers['covers'], isA<Map>());
    expect((await post('/api/song/edit', {'id': 1})).$1, 404);
  });
}
