// The Edit in every menu: songs, albums, artists and playlists put right by
// hand, here and on every other device, and never undone by what is found.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

ArtPicture pic(int tone) => ArtPicture(
  Uint8List.fromList([
    0xFF, 0xD8, 0xFF, 0xE0, 0, 4, tone, 0, 0xFF, 0xC0, 0, 11, 8, //
    0, 250, 0, 250, 1, 1, 0x11, 0, 0xFF, 0xD9,
  ]),
  url: 'https://x.dzcdn.net/$tone.jpg',
);

void main() {
  late Dev a, b;
  late Edits edits;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
    edits = Edits(a.cat);
  });
  tearDown(() {
    a.close();
    b.close();
  });

  int add(
    String title, {
    String artist = 'Ann',
    String? album = 'Days',
    String? albumArtist,
    Object? year,
  }) => a.addSong('/m/$artist/$album/$title.flac', {
    'title': title,
    'artist': artist,
    'album': ?album,
    'album_artist': ?albumArtist,
    'year': ?year,
  });

  Map<String, Object?> read(EditKind k, String uid, [Dev? on]) =>
      (on == null ? edits : Edits(on.cat)).read(k, uid)!;
  Map<String, Object?> song(int id, [Dev? on]) =>
      read(EditKind.song, a.uidOf(id), on);
  void save(int id, Map<String, Object?> c, {PictureChange? picture}) =>
      edits.apply(EditKind.song, a.uidOf(id), c, picture: picture);
  String says(int id, String f) => '${a.cat.song(id)![f] ?? ''}';
  String albumUid(int id) => song(id)['album_uid'] as String;

  /// Both devices have it all.
  void meet() {
    settle([a, b]);
    expect(dump(b), dump(a));
  }

  group('a song', () {
    test('shows its names apart from its title', () {
      final id = add('Sun (feat. Bo) [Live]', artist: 'Ann & Cy');
      add('Alone', artist: 'Ann');
      final s = song(id);
      expect(s['title'], 'Sun [Live]');
      expect(s['by'], ['Ann', 'Cy']);
      expect(s['guests'], ['Bo']);
      expect(s['album'], 'Days');
    });

    test('guests go into the title, where they were', () {
      final id = add('Sun (feat. Bo) [Live]');
      save(id, {
        'guests': ['Cy', 'Di'],
      });
      expect(says(id, 'title'), 'Sun (feat. Cy & Di) [Live]');
      expect(song(id)['guests'], ['Cy', 'Di']);
      save(id, {'guests': <String>[]});
      expect(says(id, 'title'), 'Sun [Live]');
    });

    test('guests named in the artist move, and its album stays', () {
      final id = add('Sun', artist: 'Ann feat. Bo', albumArtist: 'Ann');
      save(id, {
        'guests': ['Cy'],
      });
      expect(says(id, 'artist'), 'Ann');
      expect(says(id, 'title'), 'Sun (feat. Cy)');
      expect(song(id)['by'], ['Ann']);
    });

    test('a new title keeps its guests', () {
      final id = add('Sun (feat. Bo)');
      save(id, {'title': 'Moon'});
      expect(says(id, 'title'), 'Moon (feat. Bo)');
    });

    test('names are kept exactly as given, whatever they look like', () {
      final id = add('Sun');
      final names = ['Tyler, The Creator', 'Cy & Di', 'Bo'];
      save(id, {'by': names});
      expect(song(id)['by'], names);
      meet();
      expect(song(id, b)['by'], names);
    });

    test('another artist does not take it off its album', () {
      final id = add('Sun'), other = add('Moon');
      save(id, {
        'by': ['Ann', 'Bo'],
      });
      expect(albumUid(id), albumUid(other));
      expect(song(id)['by'], ['Ann', 'Bo']);
    });

    test('someone of its album can be taken off, and put back', () {
      final id = add('Sun', albumArtist: 'Ann, Bo');
      a.cat.entities.setParts('Ann, Bo', ['Ann', 'Bo']);
      expect(song(id)['by'], ['Ann', 'Bo']);
      final album = albumUid(id);
      save(id, {
        'by': ['Ann'],
      });
      expect(song(id)['by'], ['Ann']);
      expect(albumUid(id), album);
      meet();
      expect(song(id, b)['by'], ['Ann']);
      a.cat.entities.linkAll();
      expect(song(id)['by'], ['Ann']);
      save(id, {
        'by': ['Ann', 'Bo'],
      });
      expect(song(id)['by'], ['Ann', 'Bo']);
    });

    test('a song alone on its album takes the cover along', () {
      final id = add('Sun');
      choosePicture(a.cat, albumUid(id), pic(1));
      save(id, {'album': 'Nights'});
      expect((song(id)['picture'] as Map)['hash'], pic(1).hash);
      final two = add('Moon', album: 'Nights');
      save(two, {'album': 'Other'});
      expect(song(two)['picture'], isNull);
    });

    test('nothing changed is no edit', () {
      final id = add('Sun (feat. Bo)', artist: 'Ann & Cy');
      final before = a.cat.song(id)!['meta_rev'];
      final s = song(id);
      save(id, {
        for (final f in ['title', 'by', 'guests', 'album', 'year', 'genre'])
          f: s[f],
      });
      expect(a.cat.song(id)!['meta_rev'], before);
    });
  });

  group('an album', () {
    test('is changed for all its songs, and keeps its cover', () {
      final ids = [
        add('Sun'),
        add('Moon', artist: 'Ann feat. Bo', albumArtist: 'Ann'),
      ];
      choosePicture(a.cat, albumUid(ids.first), pic(1));
      final uid = edits.apply(EditKind.album, albumUid(ids.first), {
        'title': 'Nights',
        'artist': 'Annie',
        'year': '1999',
      })!;
      for (final id in ids) {
        expect(albumUid(id), uid);
        expect(says(id, 'year'), '1999');
        expect(song(id)['by'], ['Annie']);
      }
      expect(says(ids.last, 'artist'), 'Annie feat. Bo');
      final now = read(EditKind.album, uid);
      expect(
        [now['title'], now['artist'], now['year']],
        ['Nights', 'Annie', '1999'],
      );
      expect(now['picture'], containsPair('chosen', true));
      meet();
      expect(read(EditKind.album, uid, b), now);
    });

    test('songs by others on it keep their artist', () {
      final id = add('Sun', artist: 'Bo', albumArtist: 'Various');
      edits.apply(EditKind.album, albumUid(id), {'artist': 'Many'});
      expect(says(id, 'artist'), 'Bo');
      expect(read(EditKind.album, albumUid(id))['artist'], 'Many');
    });

    test('is written as given, also where only the case differs', () {
      final id = add('Sun', album: 'days');
      final uid = edits.apply(EditKind.album, albumUid(id), {'title': 'DAYS'})!;
      expect(read(EditKind.album, uid)['title'], 'DAYS');
      meet();
      expect(read(EditKind.album, uid, b)['title'], 'DAYS');
    });

    test('songs without an album are not one', () {
      final id = add('Sun', album: null);
      expect(song(id)['album_uid'], isNull);
      final uid = a.db.select('SELECT uid FROM albums').first['uid'] as String;
      expect(edits.read(EditKind.album, uid), isNull);
    });
  });

  group('an artist', () {
    test('has another name in every song that names them', () {
      final ids = [
        add('Sun', artist: 'metalica'),
        add('Moon', artist: 'Bo & metalica', album: 'B'),
        add('Sky (feat. metalica) (metalica Mix)', artist: 'Bo', album: 'B'),
      ];
      a.cat.entities.setParts('Bo & metalica', ['Bo', 'metalica']);
      setArtist(a.db, 'metalica', genres: ['Rock'], country: 'US');
      choosePicture(a.cat, 'a:metalica', pic(1));
      choosePicture(a.cat, albumUid(ids.first), pic(2));
      final uid = edits.apply(EditKind.artist, 'a:metalica', {
        'name': 'Metallica',
      })!;
      expect(uid, 'a:metallica');
      expect(says(ids[0], 'artist'), 'Metallica');
      expect(says(ids[1], 'artist'), 'Bo & Metallica');
      expect(says(ids[2], 'title'), 'Sky (feat. Metallica) (metalica Mix)');
      expect(song(ids[1])['by'], ['Bo', 'Metallica']);
      final now = read(EditKind.artist, uid);
      expect(now['name'], 'Metallica');
      expect(
        [now['genres'], now['country'], now['songs']],
        [
          ['Rock'],
          'US',
          3,
        ],
      );
      expect((now['picture'] as Map)['hash'], pic(1).hash);
      expect((song(ids[0])['picture'] as Map)['hash'], pic(2).hash);
      meet();
      expect(read(EditKind.artist, uid, b), now);
      // And back.
      edits.apply(EditKind.artist, uid, {'name': 'metalica'});
      expect(song(ids[1])['by'], ['Bo', 'metalica']);
      expect(read(EditKind.artist, 'a:metalica')['aliases'], ['Metallica']);
      meet();
    });

    test('is written as given, also where only the case differs', () {
      add('Sun', artist: 'ann');
      edits.apply(EditKind.artist, 'a:ann', {'name': 'ANN'});
      expect(read(EditKind.artist, 'a:ann')['name'], 'ANN');
      meet();
      expect(read(EditKind.artist, 'a:ann', b)['name'], 'ANN');
    });

    test('called like another becomes one with them, and comes apart', () {
      final id = add('Sun', artist: 'Annie');
      add('Moon', artist: 'Ann');
      expect(edits.apply(EditKind.artist, 'a:annie', {'name': 'Ann'}), 'a:ann');
      expect(says(id, 'artist'), 'Annie');
      expect(song(id)['by'], ['Ann']);
      expect(read(EditKind.artist, 'a:ann')['aliases'], ['Annie']);
      edits.apply(EditKind.artist, 'a:ann', {
        'part': ['Annie'],
      });
      expect(song(id)['by'], ['Annie']);
    });

    test('says which joint names they are read from, one act or several', () {
      final id = add('Sun', artist: 'Ann & Bo');
      add('Moon', artist: 'Ann');
      expect(read(EditKind.artist, 'a:ann')['joint'], [
        {
          'name': 'Ann & Bo',
          'acts': ['Ann', 'Bo'],
          'songs': 1,
        },
      ]);
      edits.apply(EditKind.artist, 'a:ann', {
        'joint': [
          {
            'name': 'Ann & Bo',
            'acts': ['Ann & Bo'],
          },
        ],
      });
      expect(song(id)['by'], ['Ann & Bo']);
      // What is found later doesn't change it back.
      a.cat.entities.setParts('Ann & Bo', ['Ann', 'Bo'], found: true);
      expect(song(id)['by'], ['Ann & Bo']);
      expect(read(EditKind.artist, 'a:ann & bo')['joint'], hasLength(1));
      meet();
      expect(song(id, b)['by'], ['Ann & Bo']);
    });
  });

  test('a playlist can’t have the name of another', () {
    for (final (i, n) in const ['Road', 'Home'].indexed) {
      a.db.execute('INSERT INTO playlists (uid, name) VALUES (?, ?)', [
        'p$i',
        n,
      ]);
    }
    expect(
      () => edits.apply(EditKind.playlist, 'p1', {'name': 'road'}),
      throwsA(isA<NameTaken>().having((e) => '$e', 'words', contains('road'))),
    );
    expect(edits.read(EditKind.playlist, 'p1')!['name'], 'Home');
    expect(edits.apply(EditKind.playlist, 'p1', {'name': 'HOME'}), 'p1');
  });

  test('the names to pick from come with the most used first', () {
    add('Sun', artist: 'Bo');
    add('Moon', artist: 'Ann');
    add('Rain', artist: 'Ann');
    edits.apply(EditKind.artist, 'a:ann', {
      'genres': ['Rock', 'Pop'],
      'country': 'GR',
    });
    edits.apply(EditKind.artist, 'a:bo', {
      'genres': ['pop'],
      'country': 'gr',
    });
    final w = editWords(a.db);
    expect(w.artists, ['Ann', 'Bo']);
    expect(w.genres.map((g) => g.toLowerCase()), ['pop', 'rock']);
    expect(w.countries, ['GR']);
  });

  group('a chosen picture', () {
    test('stays, whatever the files or the shops show', () {
      final id = add('Sun'), album = albumUid(id);
      choosePicture(a.cat, album, pic(1));
      expect(coversToCheck(a.db), isEmpty);
      expect(
        keepFileCover(a.cat, CoverCheck(album, 'x', const []), pic(2)),
        false,
      );
      expect(undoArt(a.cat), 0);
      expect(foundArt(a.db), isEmpty);
      expect(coverOfSong(a.db, a.uidOf(id))!.origin, kArtChosen);
    });

    test('that was found before is no longer taken back', () {
      final id = add('Sun'), album = albumUid(id);
      applyArt(a.db, ArtWants(open: {album, 'a:ann'}), [
        ArtAnswer(album, pic(1)),
        ArtAnswer('a:ann', pic(2)),
      ]);
      expect(foundArt(a.db), hasLength(2));
      choosePicture(a.cat, album, pic(1));
      choosePicture(a.cat, 'a:ann', pic(2));
      expect(undoArt(a.cat), 0);
      expect(pictureOf(a.db, 'a:ann')!.chosen, isTrue);
    });

    test('of a song only, or of its whole album', () {
      final ids = [add('Sun'), add('Moon')];
      save(ids[0], {}, picture: PictureChange(pic(1), songOnly: true));
      expect(song(ids[0])['song_only'], isTrue);
      expect(song(ids[1])['picture'], isNull);
      save(ids[1], {}, picture: PictureChange(pic(2)));
      for (final id in ids) {
        expect((song(id)['picture'] as Map)['hash'], pic(2).hash);
      }
      expect(artThumb(a.db, pic(1).hash), isNull); // nothing shows it
      meet();
      expect((song(ids[0], b)['picture'] as Map)['hash'], pic(2).hash);
    });

    test('taken away, the file shows its own again', () {
      final id = add('Sun'), album = albumUid(id);
      save(id, {}, picture: PictureChange(pic(1)));
      save(id, {}, picture: const PictureChange(null));
      expect(song(id)['picture'], isNull);
      expect(coversToCheck(a.db).single.uid, album);
      expect(artWants(a.db)[id]?.cover, isNull);
    });

    test('one that is too large is refused', () {
      final id = add('Sun');
      expect(
        () => save(id, {
          'title': 'No',
        }, picture: PictureChange(ArtPicture(Uint8List(50000)))),
        throwsArgumentError,
      );
      expect(says(id, 'title'), 'Sun');
    });
  });

  test('a playlist: name, colour and cover, on every device', () {
    a.db.execute(
      "INSERT INTO playlists (uid, name, color) VALUES ('p1', 'Run', NULL)",
    );
    edits.apply(EditKind.playlist, 'p1', {
      'name': 'Runs',
      'color': '#FF0000',
    }, picture: PictureChange(pic(1)));
    meet();
    final p = read(EditKind.playlist, 'p1', b);
    expect([p['name'], p['color']], ['Runs', '#FF0000']);
    expect((p['picture'] as Map)['hash'], pic(1).hash);
    expect(artThumb(b.db, pic(1).hash), isNotNull);
    edits.apply(EditKind.playlist, 'p1', {
      'color': '',
    }, picture: const PictureChange(null));
    meet();
    expect(read(EditKind.playlist, 'p1', b)['picture'], isNull);
    expect(read(EditKind.playlist, 'p1', b)['color'], isNull);
  });

  test('a device from before the Edit reads what it had relayed', () {
    final id = add('Sun', albumArtist: 'Ann; Bo');
    save(id, {
      'by': ['Ann'],
    });
    meet();
    b.db.execute('UPDATE sync_state SET v = 1 WHERE k = \'applying\'');
    b.db.execute('UPDATE songs SET alone = NULL');
    b.db.execute('UPDATE sync_state SET v = 0 WHERE k = \'applying\'');
    b.db.execute("DELETE FROM sync_state WHERE k = 'edits_read'");
    b.cat.entities.linkAll();
    expect(song(id, b)['by'], ['Ann', 'Bo']);
    SyncEngine.attach(b.cat, deviceUid: b.uid);
    expect(song(id, b)['by'], ['Ann']);
  });

  group('pictures to choose from', () {
    WebFetch web(Map<String, Object?> Function(Uri u) says) =>
        (u, _) async => (status: 200, body: jsonEncode(says(u)));
    DeezerSource deezer(WebFetch f) =>
        DeezerSource(userAgent: 'test', fetch: f, gap: Duration.zero);
    MusicBrainzSource brainz(WebFetch f) =>
        MusicBrainzSource(userAgent: 'test', fetch: f, gap: Duration.zero);

    test('covers of both, the album asked for first', () async {
      final found = await findPictures(
        [
          deezer(
            web(
              (u) => {
                'data': [
                  {
                    'title': 'Nights',
                    'cover_xl': 'https://x.dzcdn.net/images/cover/aa/1.jpg',
                    'artist': {'name': 'Ann'},
                  },
                  {
                    'title': 'Days',
                    'cover_xl': 'https://x.dzcdn.net/images/cover//1.jpg',
                    'artist': {'name': 'Ann'},
                  },
                  {
                    'title': 'Days',
                    'cover_xl': 'https://x.dzcdn.net/images/cover/bb/1.jpg',
                    'artist': {'name': 'Ann'},
                  },
                ],
              },
            ),
          ),
          brainz(
            web(
              (u) => {
                'releases': [
                  for (final id in ['g1', 'g1'])
                    {
                      'title': 'Days',
                      'date': '1999-02-01',
                      'release-group': {'id': id},
                      'artist-credit': [
                        {'name': 'Ann'},
                      ],
                    },
                ],
              },
            ),
          ),
        ],
        artist: 'Ann',
        album: 'Days',
      ).last;
      expect(
        [
          for (final o in found)
            '${o.title} ${o.year} ${Uri.parse(o.url).path}',
        ],
        [
          'Days  /images/cover/bb/1.jpg',
          'Nights  /images/cover/aa/1.jpg',
          'Days 1999 /release-group/g1/front-1200',
        ],
      );
      expect(found.every((o) => isArtHost(Uri.parse(o.url))), isTrue);
    });

    test('of an artist; the one source that is away is no matter', () async {
      final d = deezer(
        web(
          (u) => {
            'data': [
              {
                'name': 'Ann',
                'picture_xl': 'https://x.dzcdn.net/images/artist/aa/1.jpg',
              },
            ],
          },
        ),
      );
      final away = _Away();
      expect(await findPictures([d, away], artist: 'Ann').last, hasLength(1));
      await expectLater(
        findPictures([away], artist: 'Ann'),
        emitsError(isA<SourceUnavailable>()),
      );
    });

    test('the quick one is not held up, and keeps its place', () async {
      final slow = _Slow('b');
      final got = <List<String>>[];
      var over = false;
      findPictures(
        [slow, _Slow('a')..go()],
        artist: 'Ann',
        album: 'Days',
      ).listen(
        (l) => got.add([for (final o in l) o.url]),
        onDone: () => over = true,
      );
      await pumpEventQueue();
      expect(got, [
        ['a'],
      ]);
      expect(over, isFalse);
      slow.go();
      await pumpEventQueue();
      expect(got.last, ['a', 'b']);
      expect(over, isTrue);
    });

    test('one that takes too long is left out', () async {
      const wait = Duration(milliseconds: 20);
      final two = [_Slow('b'), _Slow('a')..go()];
      expect(
        await findPictures(two, artist: 'Ann', album: 'x', patience: wait).last,
        hasLength(1),
      );
      await expectLater(
        findPictures([_Slow('b')], artist: 'Ann', patience: wait),
        emitsError(isA<SourceUnavailable>()),
      );
    });
  });
}

/// Answers when told to.
class _Slow implements PictureSource {
  _Slow(this.name);
  @override
  final String name;
  final _go = Completer<void>();
  void go() => _go.complete();
  @override
  Future<List<PictureOffer>> pictures(String artist) => covers('', artist);
  @override
  Future<List<PictureOffer>> covers(String album, String artist) async {
    await _go.future;
    return [PictureOffer(name, album)];
  }
}

class _Away implements PictureSource {
  @override
  String get name => 'away';
  @override
  Future<List<PictureOffer>> pictures(String artist) async =>
      throw const SourceUnavailable('away');
  @override
  Future<List<PictureOffer>> covers(String album, String artist) async =>
      throw const SourceUnavailable('away');
}
