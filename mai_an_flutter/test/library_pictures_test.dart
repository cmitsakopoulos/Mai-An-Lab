// Covers and artists' pictures the library keeps, on the phone (5.3): only
// once switched on, the files' own left alone, shown for streamed songs and
// in the artists' list.
import 'dart:async';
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
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/edit_sheet.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_pictures.dart';
import 'package:mai_an_lab/library/song_cover.dart';
import 'package:mai_an_lab/metadata/metadata_page.dart';
import 'package:mai_an_lab/metadata/metadata_service.dart';
import 'package:mai_an_lab/metadata/song_facts.dart';
import 'package:mai_an_lab/metadata/song_facts_view.dart' show foundLine;
import 'package:mai_an_lab/metadata/workbench_controller.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:maian_native/maian_native.dart';

// 64x64 of one colour each.
final _red = base64Decode(
  '/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAg+Pkk+SVVVVVVVVWRdZGhoaGRkZGRoaGhwcHCDg4NwcHBoaHBwfHyDg4+Tj4eHg4eTk5ubm7q6srLZ2eD/////xABNAAEBAAAAAAAAAAAAAAAAAAAABgEBAQEAAAAAAAAAAAAAAAAAAAYHEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAQABAAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AiwEm38AAAAAAAAAAAAAAAAAAAAAAAAAAAAAB/9k=',
);
final _teal = base64Decode(
  '/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAg+Pkk+SVVVVVVVVWRdZGhoaGRkZGRoaGhwcHCDg4NwcHBoaHBwfHyDg4+Tj4eHg4eTk5ubm7q6srLZ2eD/////xABNAAEBAAAAAAAAAAAAAAAAAAAABgEBAQEAAAAAAAAAAAAAAAAAAAUHEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAQABAAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AmQFVn4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAD/9k=',
);
final _orange = base64Decode(
  '/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAg+Pkk+SVVVVVVVVWRdZGhoaGRkZGRoaGhwcHCDg4NwcHBoaHBwfHyDg4+Tj4eHg4eTk5ubm7q6srLZ2eD/////xABNAAEBAAAAAAAAAAAAAAAAAAAABgEBAQEAAAAAAAAAAAAAAAAAAAYHEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAQABAAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8ArQGOroAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB/9k=',
);

String _hash(Uint8List b) => ArtPicture(b).hash;

const _cover =
    'https://cdn-images.dzcdn.net/images/cover/ab/1000x1000-000000-80-0-0.jpg';
const _face =
    'https://cdn-images.dzcdn.net/images/artist/cd/1000x1000-000000-80-0-0.jpg';

/// Knows every song, its cover and its artist's picture.
class _Shop implements SongSource {
  _Shop(this.witness, this.asked);
  @override
  final Witness witness;
  final List<String> asked;
  @override
  String get name => witness.name;
  @override
  Future<List<Candidate>> find(SongQuery q) async {
    asked.add(q.title);
    return [
      Candidate(
        source: name,
        witness: witness,
        id: 'id-${q.id}',
        title: q.title,
        artist: q.artist,
        album: q.album,
        seconds: q.seconds,
        cover: _cover,
        artistPicture: _face,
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
  late SongFacts facts;
  late bool on;
  final asked = <String>[], read = <String>[], fetched = <String>[];

  ArtWeb web() => ArtWeb(
    userAgent: 'test',
    fetch: (u) async {
      fetched.add('$u');
      return u.path.contains('/artist/') ? _orange : _teal;
    },
  );

  // Song 1 of album One has a small cover of its own; song 2, of album Two,
  // has none.
  Future<void> open() async {
    on = true;
    for (final l in [asked, read, fetched]) {
      l.clear();
    }
    dir = Directory.systemTemp.createTempSync('library_pictures');
    for (final i in [1, 2]) {
      File('${dir.path}/$i.flac').writeAsStringSync('x');
    }
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        (
          "INSERT INTO artists (id, name) VALUES (1, 'Ana'), (2, 'Bo')",
          const [],
        ),
        (
          'INSERT INTO albums (id, artist_id, title) '
              "VALUES (1, 1, 'One'), (2, 2, 'Two')",
          const [],
        ),
        for (final i in [1, 2])
          (
            'INSERT INTO tracks (id, album_id, title, track_num, path, '
                "duration, format, added_date) VALUES ($i, $i, 'Song $i', 1, "
                "'${dir.path}/$i.flac', 200, 'flac', 100)",
            const [],
          ),
      ],
    );
    LibraryPictures.setUp(
      repository: () => repo,
      folder: () async => '${dir.path}/covers',
      web: web,
      mayFetch: () => facts.mayFetchCover(),
    );
    SongCovers.reset();
    facts = SongFacts(
      repository: () => repo,
      companion: () => null,
      enabled: () => on,
      setEnabled: (v) async {
        on = v;
        return true;
      },
      inSight: () => true,
      reloadLibrary: () async {},
      told: (_) => true,
      tell: (_) {},
      userAgent: 'test',
      matcher: () => SongMatcher(
        first: [_Shop(Witness.label, asked), _Shop(Witness.community, asked)],
      ),
      art: web,
      fileCover: (path) async {
        read.add(path);
        return path.endsWith('1.flac')
            ? ArtPicture(_red, width: 200, height: 200)
            : null;
      },
    );
  }

  Future<void> shut() async {
    facts.dispose();
    LibraryPictures.reset();
    SongCovers.reset();
    await repo.close();
    dir.deleteSync(recursive: true);
  }

  Future<String?> coverOf(String path) async {
    SongCovers.reset();
    final f = await SongCovers.find(path, path);
    return f == null ? null : ArtPicture(File(f).readAsBytesSync()).hash;
  }

  /// A computer's record as a sync brings it.
  Future<void> computer(String can) => repo.debugExecute([
    (
      'INSERT OR REPLACE INTO devices (uid, name, kind, role, created, seen, can) '
          "VALUES ('pc', 'Desk', 'mac', 'companion', 1, ?, ?)",
      [
        DateTime.now().millisecondsSinceEpoch / 1000,
        jsonEncode([can]),
      ],
    ),
  ]);

  test('it is off until switched on', () {
    expect(const AppConfig().fillSongDetails, isFalse);
  });

  group('the library\'s pictures', () {
    setUp(open);
    tearDown(shut);

    test('off: no file is read and nothing asked', () async {
      on = false;
      await facts.filler.run();
      expect([...read, ...asked, ...fetched], isEmpty);
      expect(await facts.mayFetchCover(), isFalse);
    });

    test('a computer does the lookups, the phone reads its files', () async {
      await computer(DeviceCan.factsOff);
      await facts.filler.run();
      expect(read, isEmpty, reason: 'switched off there is off');
      on = false; // the phone's own switch doesn't matter then
      await computer(DeviceCan.facts);
      await facts.filler.run();
      expect(read, hasLength(2));
      expect(asked, isEmpty);
      final uid = await repo.songUidAt('${dir.path}/1.flac');
      expect(await coverOf('song:$uid'), _hash(_red));
    });

    test('found, shown and taken back', () async {
      await facts.filler.run();
      await facts.refresh();
      final v = facts.view!;
      expect((v.covers, v.pictures), (1, 2));
      expect(foundLine(v), contains('1 cover, 2 artist pictures'));

      // Song 2 has the cover found; song 1 keeps its own, streamed too.
      expect(await coverOf('${dir.path}/2.flac'), _hash(_teal));
      final one = await repo.songUidAt('${dir.path}/1.flac');
      expect(await coverOf('song:$one'), _hash(_red));
      await LibraryPictures.refresh();
      expect(
        LibraryPictures.artists.value.values,
        everyElement(_hash(_orange)),
      );
      expect(LibraryPictures.artists.value, hasLength(2));

      // The player gets the whole one, fetched once.
      final art = (await repo.libraryCover('${dir.path}/2.flac'))!;
      fetched.clear();
      expect(await LibraryPictures.whole(art, fetch: false), isNull);
      expect(await LibraryPictures.whole(art, fetch: true), isNotNull);
      expect(await LibraryPictures.whole(art, fetch: true), isNotNull);
      expect(fetched, [_cover]);

      await facts.act({'undoAll': true});
      expect((facts.view!.covers, facts.view!.pictures), (0, 0));
      expect(await coverOf('${dir.path}/2.flac'), isNull);
      await facts.filler.run();
      await facts.refresh();
      expect(facts.view!.covers, 0, reason: 'what is undone stays away');
      expect(
        await coverOf('song:$one'),
        _hash(_red),
        reason: 'the file\'s own',
      );
    });

    test('what the user chose comes before the file\'s own', () async {
      final one = '${dir.path}/1.flac', two = '${dir.path}/2.flac';
      final uid = (await repo.songUidAt(one))!;
      Future<void> choose(EditKind kind, String uid, PictureChange p) async {
        expect(await repo.applyEdit(kind, uid, const {}, picture: p), isTrue);
        await LibraryPictures.refresh();
      }

      await LibraryPictures.refresh();
      final album =
          '${(await repo.readEdit(EditKind.song, uid: uid))!['album_uid']}';
      await choose(EditKind.album, album, PictureChange(ArtPicture(_orange)));
      expect(await coverOf(one), _hash(_orange));
      expect(await coverOf(two), isNull);
      expect(SongCovers.alone, isEmpty);
      // Only this song's.
      await choose(
        EditKind.song,
        uid,
        PictureChange(ArtPicture(_teal), songOnly: true),
      );
      expect(await coverOf(one), _hash(_teal));
      expect(SongCovers.alone, {one, 'song:$uid'});
      // Looking things up later leaves them be.
      await facts.filler.run();
      expect(await coverOf(one), _hash(_teal));
    });

    test('a playlist\'s cover', () async {
      final id = await repo.createPlaylist('Mix');
      final uid = '${(await repo.readEdit(EditKind.playlist, id: id))!['uid']}';
      await repo.applyEdit(
        EditKind.playlist,
        uid,
        const {},
        picture: PictureChange(ArtPicture(_red)),
      );
      await LibraryPictures.refresh();
      expect(LibraryPictures.playlists.value, {id: _hash(_red)});
      await repo.applyEdit(
        EditKind.playlist,
        uid,
        const {},
        picture: const PictureChange(null),
      );
      await LibraryPictures.refresh();
      expect(LibraryPictures.playlists.value, isEmpty);
    });

    test('a hash that isn\'t one names no file', () async {
      expect(await LibraryPictures.file('../../x'), isNull);
    });
  });

  for (final kind in EditKind.values) {
    testWidgets('a local photo survives Save and readback for ${kind.name}', (
      tester,
    ) async {
      await tester.runAsync(open);
      addTearDown(() async {
        MaianNative.pictureOf = null;
        await shut();
      });
      MaianNative.pictureOf = () async => _teal;
      final id = kind == EditKind.playlist
          ? await tester.runAsync(() => repo.createPlaylist('Mix'))
          : 1;
      final item = (await tester.runAsync(() => repo.readEdit(kind, id: id)))!;
      final uid = item['uid']! as String;
      final words = (await tester.runAsync(repo.editWords))!;
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final saved = Completer<String?>();
      late PictureChange picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: const Scaffold(),
          initialRoute: '/edit',
          routes: {
            '/edit': (_) => Scaffold(
              body: EditSheet(
                kind: kind,
                item: item,
                words: words,
                onSave: (changes, photo) {
                  expect(changes, isEmpty);
                  picked = photo!;
                  return saved.future;
                },
              ),
            ),
          },
        ),
      );
      final pick = find.text('Pick a photo');
      expect(pick.hitTestable(), findsOneWidget);
      await tester.tap(pick);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(await tester.runAsync(() => repo.artThumb(_hash(_teal))), isNull);
      await tester.tap(find.text('Save'));
      final applied = await tester.runAsync(
        () => repo.applyEdit(kind, uid, const {}, picture: picked),
      );
      expect(applied, isTrue);
      saved.complete(null);
      await tester.pumpAndSettle();
      final after = await tester.runAsync(() => repo.readEdit(kind, uid: uid));
      expect(after!['picture'], {'hash': _hash(_teal), 'chosen': true});
      expect(await tester.runAsync(() => repo.artThumb(_hash(_teal))), _teal);
      expect(fetched, isEmpty);
    });
  }

  testWidgets('the list, on a small phone', (tester) async {
    tester.view.physicalSize = const Size(360 * 2, 700 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(open);
    await tester.runAsync(() => facts.filler.run());
    Future<void> settle() async {
      for (var i = 0; i < 25; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    if (Platform.environment['FONTS'] case final fonts?) {
      await tester.runAsync(() async {
        for (final (family, file) in [
          ('Roboto', 'Roboto-Regular.ttf'),
          ('MaterialIcons', 'MaterialIcons-Regular.otf'),
        ]) {
          final b = File('$fonts/$file').readAsBytesSync();
          await (FontLoader(
            family,
          )..addFont(Future.value(ByteData.sublistView(b)))).load();
        }
      });
    }
    final shot = GlobalKey();
    final svc = MetadataService(
      repository: () => repo,
      reloadLibrary: () async {},
    );
    final wb = WorkbenchController(repository: () => repo, service: svc);
    final lib = LibraryController(() async => repo);
    await tester.pumpWidget(
      RepaintBoundary(
        key: shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: Tokens.theme(),
          home: Scaffold(
            body: MetadataPage(controller: wb, library: lib, facts: facts),
          ),
        ),
      ),
    );
    await settle();
    Iterable<RawImage> pictures() => tester
        .widgetList<RawImage>(find.byType(RawImage))
        .where((i) => i.image != null);
    // Folded away until it is opened.
    final found = find.text('1 cover and 2 artist pictures');
    expect(pictures(), isEmpty);
    await tester.ensureVisible(found);
    await tester.tap(found);
    await settle();
    // One cover found, two artists.
    expect(pictures(), hasLength(3));
    if (Platform.environment['SHOT'] case final out?) {
      await tester.runAsync(() async {
        final o = shot.currentContext!.findRenderObject()!;
        final img = await (o as RenderRepaintBoundary).toImage(pixelRatio: 2);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$out/list.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    wb.dispose();
    lib.dispose();
    svc.dispose();
    await tester.runAsync(shut);
  });
}
