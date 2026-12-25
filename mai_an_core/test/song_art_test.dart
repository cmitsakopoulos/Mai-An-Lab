// Covers and artists' pictures in the library (5.3): the files' own first,
// then found ones where there is none, on every device, never replaced
// unasked, and taken back for good.
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// A JPEG of this size, as far as [jpegSize] reads, told apart by [tone].
Uint8List jpeg(int tone, {int width = 250, int height = 250, int pad = 0}) =>
    Uint8List.fromList([
      0xFF, 0xD8, 0xFF, 0xE0, 0, 4, tone, 0, 0xFF, 0xC0, 0, 11, 8, //
      height >> 8, height & 255, width >> 8, width & 255, 1, 1, 0x11, 0,
      ...List.filled(pad, 0), 0xFF, 0xD9,
    ]);

ArtPicture pic(int tone, {int? width}) =>
    ArtPicture(jpeg(tone), width: width, url: 'https://x.dzcdn.net/$tone.jpg');

const _deezer =
    'https://cdn-images.dzcdn.net/images/cover/ab/1000x1000-000000-80-0-0.jpg';

class _Shop implements SongSource {
  _Shop(this.witness, {this.cover, this.picture});
  @override
  final Witness witness;
  String? cover, picture;
  var asked = 0;
  @override
  String get name => witness.name;
  @override
  Future<List<Candidate>> find(SongQuery q) async {
    asked++;
    return [
      Candidate(
        source: name,
        witness: witness,
        id: '${q.id}',
        title: q.title,
        artist: q.artist,
        album: q.album,
        seconds: q.seconds,
        cover: cover,
        artistPicture: picture,
      ),
    ];
  }

  @override
  Future<Candidate> complete(Candidate c, SongQuery q) async => c;
  @override
  void close() {}
}

void main() {
  late Dev a, b;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
  });
  tearDown(() {
    a.close();
    b.close();
  });

  String uid(Dev d, int id) => d.cat.song(id)!['uid'] as String;
  int add(Dev d, String title, {String album = 'Days', String artist = 'Ann'}) {
    final id = d.addSong('/m/$album/$title.flac', {
      'title': title,
      'artist': artist,
      if (album.isNotEmpty) 'album': album,
    });
    d.db.execute('UPDATE songs SET duration = 200 WHERE id = ?', [id]);
    return id;
  }

  /// Nothing in this device's files.
  void noneInFiles(Dev d) {
    for (final c in coversToCheck(d.db)) {
      keepFileCover(d.cat, c, null);
    }
  }

  test('a JPEG says how big it is; anything else is not one', () {
    expect(jpegSize(jpeg(1, width: 640, height: 480)), (
      width: 640,
      height: 480,
    ));
    expect(jpegSize([1, 2, 3, 4, 5]), isNull);
    expect(jpegSize([0xFF, 0xD8, 0xFF, 0xE0, 0, 200]), isNull);
    expect(ArtPicture(jpeg(1, pad: kThumbMaxBytes)).fits, isFalse);
  });

  test(
    'small copies are asked for by address, from known hosts only',
    () async {
      expect(smallArtUrl(_deezer), contains('/250x250-000000-80-0-0.jpg'));
      expect(
        smallArtUrl('https://coverartarchive.org/release-group/x/front-1200'),
        endsWith('/front-250'),
      );
      final web = ArtWeb(userAgent: 't', fetch: (u) async => jpeg(1));
      expect((await web.small(_deezer))?.url, _deezer);
      expect(await web.small('https://example.com/1000x1000-a.jpg'), isNull);
      expect(await web.small('http://a.dzcdn.net/1000x1000-a.jpg'), isNull);
      expect(await web.small('https://evildzcdn.net/1000x1000-a.jpg'), isNull);
    },
  );

  group('the files’ own', () {
    test('one for the album, on every device, no song or file touched', () {
      final x = add(a, 'X'), y = add(a, 'Y');
      a.db.execute('UPDATE files SET written_rev = 99');
      final rev = a.cat.song(x)!['meta_rev'];
      final c = coversToCheck(a.db).single;
      expect(c.files, hasLength(2));
      expect(keepFileCover(a.cat, c, pic(1, width: 1200)), isTrue);
      expect(coversToCheck(a.db), isEmpty);
      settle([a, b]);
      for (final d in [a, b]) {
        for (final s in [x, y]) {
          final got = coverOfSong(d.db, uid(a, s))!;
          expect(artThumb(d.db, got.hash), jpeg(1));
          expect(got.origin, kArtFile);
        }
      }
      expect(a.cat.song(x)!['meta_rev'], rev);
      expect(dump(a), dump(b));
    });

    test('a song without an album has its own', () {
      final x = add(a, 'X', album: ''), y = add(a, 'Y', album: '');
      a.db.execute('UPDATE files SET written_rev = 1');
      for (final c in coversToCheck(a.db)) {
        keepFileCover(a.cat, c, c.uid == uid(a, x) ? pic(1) : null);
      }
      settle([a, b]);
      expect(coverOfSong(b.db, uid(a, x)), isNotNull);
      expect(coverOfSong(b.db, uid(a, y)), isNull);
      expect(coversToCheck(a.db), isEmpty);
    });

    test('albums without one are looked at again when a file comes', () {
      add(a, 'X');
      noneInFiles(a);
      expect(coversToCheck(a.db), isEmpty);
      add(a, 'Y');
      expect(coversToCheck(a.db), hasLength(1));
    });

    test('another device’s files are not this one’s to read', () {
      add(a, 'X');
      settle([a, b]);
      expect(coversToCheck(b.db), isEmpty);
    });

    test(
      'the pass skips files that aren’t there, and says when it is done',
      () async {
        final dir = Directory.systemTemp.createTempSync('art_');
        addTearDown(() => dir.deleteSync(recursive: true));
        File('${dir.path}/here.flac').writeAsStringSync('x');
        a.addSong('${dir.path}/here.flac', {
          'title': 'H',
          'artist': 'Ann',
          'album': 'Here',
        });
        add(a, 'Gone', album: 'Gone');
        final read = <String>[];
        final k = CoverKeeper(
          next: (skip) async => coversToCheck(a.db, skip: skip),
          cover: (p) async {
            read.add(p);
            return pic(3);
          },
          keep: (c, p) async => keepFileCover(a.cat, c, p),
          finished: () async => allCoversChecked(a.db),
          allowed: () async => true,
        );
        expect(await k.run(), 1);
        expect(read, ['${dir.path}/here.flac']);
        sayWhoIAm(
          a.cat,
          uid: a.uid,
          name: 'A',
          kind: 'phone',
          role: DeviceRole.phone,
        );
        expect(deviceRecord(a.cat, a.uid)!.can, contains(DeviceCan.covers));
      },
    );
  });

  group('found online', () {
    Future<_Shop> pass(
      Dev d, {
      String? cover = _deezer,
      String? picture,
      Future<Uint8List?> Function(Uri)? fetch,
    }) async {
      final shop = _Shop(Witness.label, cover: cover, picture: picture);
      final f = FactFiller(
        next: (n) async => songsToFill(d.db, limit: n),
        apply: (p) async => applyFill(d.cat, p),
        matcher: () => SongMatcher(first: [shop, _Shop(Witness.community)]),
        art: () => ArtWeb(userAgent: 't', fetch: fetch ?? (u) async => jpeg(2)),
        allowed: () async => true,
      );
      await f.run();
      f.close();
      return shop;
    }

    test(
      'a cover for the album and a picture of the artist, everywhere',
      () async {
        final x = add(a, 'X');
        add(a, 'Y');
        noneInFiles(a);
        var fetched = 0;
        await pass(
          a,
          picture: 'https://a.dzcdn.net/images/artist/cd/1000x1000-0.jpg',
          fetch: (u) async {
            fetched++;
            return jpeg(u.path.contains('/artist/') ? 5 : 2);
          },
        );
        expect(fetched, 2, reason: 'once each, not once a song');
        settle([a, b]);
        final got = coverOfSong(b.db, uid(a, x))!;
        expect((got.origin, got.url), (kArtWeb, _deezer));
        expect(artThumb(b.db, pictureOfArtist(b.db, 'ann')!.hash), jpeg(5));
        expect(fillCounts(a.db)['covers'], 1);
        expect(fillCounts(a.db)['pictures'], 1);
        expect(foundArt(b.db).map((r) => r['title']), {'Days', null});
        expect(dump(a), dump(b));
      },
    );

    test('undone it stays away, on every device; its bytes go', () async {
      final x = add(a, 'X');
      noneInFiles(a);
      await pass(a);
      final hash = coverOfSong(a.db, uid(a, x))!.hash;
      settle([a, b]);
      expect(undoFills(b.cat, uid: foundArt(b.db).single['uid'] as String), 1);
      settle([a, b]);
      for (final d in [a, b]) {
        expect(coverOfSong(d.db, uid(a, x)), isNull);
        expect(artThumb(d.db, hash), isNull);
        expect(artWants(d.db).values.map((w) => w.cover).nonNulls, isEmpty);
      }
      // The file's own is another matter.
      a.db.execute('DELETE FROM art_files');
      keepFileCover(a.cat, coversToCheck(a.db).single, pic(7));
      expect(coverOfSong(a.db, uid(a, x))!.origin, kArtFile);
    });

    test(
      'the file’s own comes before a found one, whenever it turns up',
      () async {
        final x = add(a, 'X');
        noneInFiles(a);
        await pass(a);
        expect(coverOfSong(a.db, uid(a, x))!.origin, kArtWeb);
        add(a, 'Y');
        keepFileCover(a.cat, coversToCheck(a.db).single, pic(7, width: 900));
        expect(coverOfSong(a.db, uid(a, x))!.origin, kArtFile);
        final shop = await pass(a);
        expect(coverOfSong(a.db, uid(a, x))!.origin, kArtFile);
        expect(shop.asked, greaterThan(0));
      },
    );

    test('a cover that is there stays, however small', () async {
      final x = add(a, 'X');
      keepFileCover(a.cat, coversToCheck(a.db).single, pic(1, width: 60));
      final own = coverOfSong(a.db, uid(a, x))!.hash;
      expect(artWants(a.db).values.map((w) => w.cover).nonNulls, isEmpty);
      await pass(a);
      expect(coverOfSong(a.db, uid(a, x))!.hash, own);
      expect(fillCounts(a.db)['covers'], 0);
    });

    test('three songs are tried, then the album rests', () async {
      for (final t in ['A', 'B', 'C', 'D', 'E']) {
        add(a, t);
      }
      a.db.execute(
        "UPDATE songs SET isrc = 'USABC1200001', year = '2000', genre = 'x', "
        "track_no = 1, mb_recording = 'm'",
      );
      noneInFiles(a);
      expect(songsToFill(a.db), hasLength(1));
      final shop = await pass(a, cover: null);
      expect(shop.asked, 3);
      expect(songsToFill(a.db), isEmpty);
      final later = DateTime.now().add(const Duration(days: 61));
      expect(songsToFill(a.db, now: later), hasLength(1));
    });

    test(
      'a picture service that is out of reach is asked again later',
      () async {
        add(a, 'X');
        noneInFiles(a);
        await pass(
          a,
          fetch: (_) async => throw const SourceUnavailable('away'),
        );
        expect(artWants(a.db).values.map((w) => w.cover).nonNulls, isEmpty);
        final later = DateTime.now().add(const Duration(hours: 7));
        expect(
          artWants(a.db, now: later).values.map((w) => w.cover).nonNulls,
          hasLength(1),
        );
      },
    );

    test('nothing for songs without an album, or by several artists', () async {
      add(a, 'X', album: '', artist: 'Ann feat. Bo');
      for (final c in coversToCheck(a.db)) {
        keepFileCover(a.cat, c, null);
      }
      expect(artWants(a.db), isEmpty);
    });

    test('a device whose files may have it goes first, for two days', () {
      final x = add(a, 'X');
      sayWhoIAm(
        a.cat,
        uid: a.uid,
        name: 'A',
        kind: 'phone',
        role: DeviceRole.phone,
      );
      settle([a, b]);
      Set<String?> covers([DateTime? now]) => {
        for (final w in artWants(b.db, now: now).values) ?w.cover,
      };
      expect(covers(), isEmpty);
      expect(covers(DateTime.now().add(const Duration(days: 3))), hasLength(1));
      expect(b.cat.song(1), isNotNull);
      // It looked, and has none.
      noneInFiles(a);
      allCoversChecked(a.db);
      sayWhoIAm(
        a.cat,
        uid: a.uid,
        name: 'A',
        kind: 'phone',
        role: DeviceRole.phone,
      );
      final c = Dev('c', seed: 3);
      addTearDown(c.close);
      settle([a, c]);
      expect(artWants(c.db).values.map((w) => w.cover).nonNulls, hasLength(1));
      expect(coverOfSong(c.db, uid(a, x)), isNull);
    });
  });

  test('pages of covers stay small, and all of them arrive', () {
    for (var i = 0; i < 90; i++) {
      add(a, 'S$i', album: 'Album $i');
    }
    var tone = 0;
    for (final c in coversToCheck(a.db, limit: 100)) {
      final bytes = jpeg(tone++, pad: 20000);
      keepFileCover(a.cat, c, ArtPicture(bytes));
    }
    var pages = 0;
    while (true) {
      final p = syncPageOf(a.engine, b.engine.vector(), 500);
      final size = p.rows.fold(0, (n, r) => n + (r.value?.length ?? 0));
      expect(size, lessThanOrEqualTo(kSyncPageChars));
      b.engine.apply(p.rows);
      pages++;
      if (!p.more) break;
    }
    expect(pages, greaterThan(1));
    expect(
      b.db
          .select('SELECT COUNT(*) FROM artwork WHERE thumb IS NOT NULL')
          .first
          .columnAt(0),
      90,
    );
  });

  test('what an older version only passed on is read after the update', () {
    add(a, 'X');
    final u = a.db.select('SELECT uid FROM artists').first['uid'];
    a.db.execute(
      "INSERT INTO artwork (hash, type, size, thumb, origin) "
      "VALUES ('abcdef0123', 'image/jpeg', 1, x'FFD8', 'web')",
    );
    a.db.execute("UPDATE artists SET picture = 'abcdef0123' WHERE uid = ?", [
      u,
    ]);
    settle([a, b]);
    // As the older version left it: the log has it, the tables don't.
    b.engine.quiet(() {
      b.db.execute('UPDATE artists SET picture = NULL');
      b.db.execute('UPDATE artwork SET origin = NULL');
    });
    b.db.execute("DELETE FROM sync_state WHERE k = 'artwork_read'");
    SyncEngine.attach(b.cat, deviceUid: b.uid);
    expect(pictureOfArtist(b.db, 'Ann')?.origin, 'web');
  });
}
