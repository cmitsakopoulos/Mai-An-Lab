// The Edit of a song, an album, an artist and a playlist, from the long press
// in the Library, on a small phone. SHOT=<folder> and FONTS=<flutter's
// material fonts> save pictures of it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show FontLoader, MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/edit_sheet.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:maian_native/maian_native.dart';

class _Shop implements PictureSource {
  @override
  String get name => 'shop';
  Future<void>? slow;
  final asked = <String>[];
  bool away = false;
  @override
  Future<List<PictureOffer>> pictures(String artist) =>
      _give('picture of $artist', artist);
  @override
  Future<List<PictureOffer>> covers(String album, String artist) =>
      _give('$album by $artist', album);

  Future<List<PictureOffer>> _give(String what, String title) async {
    asked.add(what);
    await slow;
    if (away) throw const SourceUnavailable('deezer');
    return [
      for (final (i, c) in ['teal', 'plum', 'sand'].indexed)
        PictureOffer(
          'https://cdn-images.dzcdn.net/$c.jpg',
          i == 0 ? title : '$title ($c)',
          by: 'Ann',
          year: '199$i',
        ),
    ];
  }
}

const _song = {
  'uid': 's1',
  'title': 'Night Drive',
  'by': ['Ann', 'Bo'],
  'guests': ['Cy'],
  'album': 'Roads',
  'album_artist': '',
  'album_by': 'Ann',
  'year': '1991',
  'genre': 'Rock',
  'track_no': '3',
  'found': ['year'],
  'album_uid': 'b:x',
  'album_songs': 9,
  'picture': null,
  'song_only': false,
};
const _album = {
  'uid': 'b:x',
  'title': 'Roads',
  'artist': 'Ann',
  'year': '1991',
  'songs': 9,
  'picture': null,
};
const _artist = {
  'uid': 'a:ann',
  'name': 'Ann',
  'genres': ['rock', 'laïko'],
  'country': 'GR',
  'found': ['country'],
  'songs': 12,
  'aliases': ['Anna'],
  'joint': [
    {
      'name': 'Ann & Bo',
      'acts': ['Ann', 'Bo'],
      'songs': 4,
    },
    {
      'name': 'Ann & Waves',
      'acts': ['Ann & Waves'],
      'songs': 1,
    },
    {
      'name': 'Ann x Cy',
      'acts': ['Ann', 'Cy'],
      'songs': 1,
    },
  ],
  'picture': null,
};
const _playlist = {
  'uid': 'p1',
  'name': 'Mix',
  'color': '#8C5AFF',
  'songs': 20,
  'picture': null,
};

const EditWords _words = (
  artists: ['Ann', 'Bo', 'Cy', 'Dee', 'Deedee'],
  genres: ['rock', 'pop', 'post-rock'],
  countries: ['GR', 'US'],
);

// 64x64 of one colour each.
final colour = {
  'teal': base64Decode(
    '/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAg+Pkk+SVVVVVVVVWRdZGhoaGRkZGRoaGhwcHCDg4NwcHBoaHBwfHyDg4+Tj4eHg4eTk5ubm7q6srLZ2eD/////xABNAAEBAAAAAAAAAAAAAAAAAAAABgEBAQEAAAAAAAAAAAAAAAAAAAUHEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAQABAAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AmQFVn4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAD/9k=',
  ),
  'plum': base64Decode(
    '/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAg+Pkk+SVVVVVVVVWRdZGhoaGRkZGRoaGhwcHCDg4NwcHBoaHBwfHyDg4+Tj4eHg4eTk5ubm7q6srLZ2eD/////xABNAAEBAAAAAAAAAAAAAAAAAAAABgEBAQEAAAAAAAAAAAAAAAAAAAYHEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAQABAAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AiwEm38AAAAAAAAAAAAAAAAAAAAAAAAAAAAAB/9k=',
  ),
  'sand': base64Decode(
    '/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAg+Pkk+SVVVVVVVVWRdZGhoaGRkZGRoaGhwcHCDg4NwcHBoaHBwfHyDg4+Tj4eHg4eTk5ubm7q6srLZ2eD/////xABNAAEBAAAAAAAAAAAAAAAAAAAABgEBAQEAAAAAAAAAAAAAAAAAAAYHEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAQABAAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8ArQGOroAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB/9k=',
  ),
};

void main() {
  const channel = MethodChannel('com.flet.flet_audio_service/decode');
  final shot = GlobalKey();
  late _Shop shop;
  final saves = <(Map<String, Object?>, PictureChange?)>[];
  String? fails;
  Object? popped;

  setUp(() {
    shop = _Shop();
    saves.clear();
    fails = null;
    popped = 'open';
    LibraryEdits.setUp(
      sources: () => [shop],
      web: () => ArtWeb(
        userAgent: 'test',
        fetch: (u) async => colour[u.pathSegments.last.split('.').first],
      ),
    );
  });
  tearDown(() {
    LibraryEdits.setUp();
    MaianNative.pictureOf = null;
    MaianNative.picturePlatformForTesting = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  Future<void> save(WidgetTester tester, String name) async {
    final out = Platform.environment['SHOT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final o = shot.currentContext!.findRenderObject()!;
      final img = await (o as RenderRepaintBoundary).toImage(pixelRatio: 2);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> open(
    WidgetTester tester,
    EditKind kind,
    Map<String, Object?> item, {
    Widget Function(double)? cover,
  }) async {
    tester.view.physicalSize = const Size(360 * 2, 780 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      if (Platform.environment['FONTS'] case final fonts?) {
        for (final (family, file) in [
          ('Roboto', 'Roboto-Regular.ttf'),
          ('MaterialIcons', 'MaterialIcons-Regular.otf'),
        ]) {
          final b = File('$fonts/$file').readAsBytesSync();
          await (FontLoader(
            family,
          )..addFont(Future.value(ByteData.sublistView(b)))).load();
        }
      }
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: Tokens.theme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async =>
                    popped = await showModalBottomSheet<Set<String>>(
                      context: context,
                      isScrollControlled: true,
                      useSafeArea: true,
                      builder: (_) => EditSheet(
                        kind: kind,
                        item: item,
                        words: _words,
                        cover: cover,
                        onSave: (c, p) async {
                          saves.add((c, p));
                          return fails;
                        },
                      ),
                    ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
  }

  Finder field(String f) => find.descendant(
    of: find.byKey(ValueKey('edit $f')),
    matching: find.byType(EditableText),
  );
  Future<void> show(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await show(tester, f);
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, String f, String text) async {
    await show(tester, field(f));
    await tester.enterText(field(f), text);
    await tester.pump();
  }

  bool canSave(WidgetTester tester) =>
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
          .onPressed !=
      null;
  Future<void> done(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await settle(tester);
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('$platform photo channel, preview and song scope', (
      tester,
    ) async {
      MaianNative.picturePlatformForTesting = platform;
      final messenger = tester.binding.defaultBinaryMessenger;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pickPicture');
        expect(call.arguments, {
          'maxPx': 500,
          'maxBytes': 40000,
          if (platform == TargetPlatform.iOS) 'requestId': isA<int>(),
        });
        calls++;
        if (calls == 1) return null;
        if (calls == 2) {
          throw PlatformException(code: 'unreadable', message: 'Unreadable.');
        }
        return colour['teal'];
      });
      await open(tester, EditKind.song, _song);
      final pick = find.text('Pick a photo');
      await tap(tester, pick);
      expect(canSave(tester), isFalse);
      await tap(tester, pick);
      expect(
        find.text('Unreadable.'),
        platform == TargetPlatform.iOS ? findsOneWidget : findsNothing,
      );
      expect(canSave(tester), isFalse);
      await tap(tester, pick);
      expect(find.text('Unreadable.'), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(saves, isEmpty);
      expect(shop.asked, isEmpty);
      await tap(tester, find.text('Only this song'));
      await done(tester);
      expect(calls, 3);
      expect(saves.single.$2!.songOnly, isTrue);
      expect(saves.single.$2!.picture!.bytes, colour['teal']);
      expect(saves.single.$2!.picture!.url, isNull);
    });
  }

  testWidgets('closing Edit releases only its own pending iPhone photo', (
    tester,
  ) async {
    MaianNative.picturePlatformForTesting = TargetPlatform.iOS;
    final loads = <int, Completer<Uint8List?>>{};
    final cancelled = <int>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'cancelPicture') {
        cancelled.add(call.arguments as int);
        return null;
      }
      expect(call.method, 'pickPicture');
      final id = (call.arguments as Map)['requestId'] as int;
      final load = Completer<Uint8List?>();
      loads[id] = load;
      return load.future;
    });
    await open(tester, EditKind.album, _album);
    await tap(tester, find.text('Pick a photo'));
    await tap(tester, find.byTooltip('Close without saving'));
    expect(cancelled, [loads.keys.single]);
    await open(tester, EditKind.artist, _artist);
    await tap(tester, find.text('Pick a photo'));
    expect(loads, hasLength(2));
    loads.values.first.complete(colour['plum']);
    await settle(tester);
    expect(canSave(tester), isFalse);
    loads.values.last.complete(colour['teal']);
    await settle(tester);
    await done(tester);
    expect(saves.single.$2!.picture!.bytes, colour['teal']);
    expect(cancelled, [loads.keys.first]);
  });

  testWidgets('one pending photo, no early save or late update after close', (
    tester,
  ) async {
    final pending = Completer<Uint8List?>();
    var calls = 0;
    MaianNative.pictureOf = () {
      calls++;
      return pending.future;
    };
    await open(tester, EditKind.artist, _artist);
    await type(tester, 'name', 'Anna');
    expect(canSave(tester), isTrue);
    final pick = find.text('Pick a photo');
    await show(tester, pick);
    await tester.tap(pick);
    await tester.tap(pick);
    await tester.pump();
    expect(calls, 1);
    expect(canSave(tester), isFalse);
    await tap(tester, find.byTooltip('Close without saving'));
    expect(find.byType(EditSheet), findsNothing);
    pending.complete(colour['plum']);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(saves, isEmpty);
  });

  testWidgets('cancel or a bad photo leaves the online choice intact', (
    tester,
  ) async {
    MaianNative.pictureOf = () async => null;
    await open(tester, EditKind.album, _album);
    await tap(tester, find.text('Find one online'));
    await tap(tester, find.bySemanticsLabel(RegExp(r'^Cover of Roads \(plum')));
    await tap(tester, find.text('Pick a photo'));
    expect(canSave(tester), isTrue);
    MaianNative.pictureOf = () async => Uint8List(10);
    await tap(tester, find.text('Pick a photo'));
    expect(find.text('This picture can’t be read.'), findsOneWidget);
    await done(tester);
    expect(saves.single.$2!.picture!.url, contains('plum'));
  });

  testWidgets('a song: only what was changed is saved', (tester) async {
    await open(tester, EditKind.song, _song);
    expect(find.text('Edit song'), findsOneWidget);
    expect(find.text('Found online. Not in your music file'), findsOneWidget);
    expect(canSave(tester), isFalse, reason: 'nothing to save yet');
    await save(tester, 'edit_song');

    await type(tester, 'year', '91');
    expect(find.text('A year has four digits'), findsOneWidget);
    expect(canSave(tester), isFalse);
    await type(tester, 'year', '');
    expect(find.text('Stays empty from now on'), findsOneWidget);
    await type(tester, 'title', '');
    expect(find.text('It needs a title'), findsOneWidget);
    expect(canSave(tester), isFalse);
    await type(tester, 'title', 'Night Drive ');

    // Bo was no artist of it but a guest, and Dee was missing.
    await tap(tester, find.byTooltip('Take Bo off'));
    await type(tester, 'by', 'de');
    expect(find.text('Deedee'), findsOneWidget);
    await tap(tester, find.text('Dee'));
    // Typed and never confirmed: it counts all the same.
    await type(tester, 'guests', 'Bo');
    await save(tester, 'edit_song_names');
    await done(tester);
    expect(saves.single.$1, {
      'year': '',
      'by': ['Ann', 'Dee'],
      'guests': ['Cy', 'Bo'],
    });
    expect(saves.single.$2, isNull);
    expect(popped, {'year', 'by', 'guests'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('a name is typed over with a tap on it', (tester) async {
    await open(tester, EditKind.song, _song);
    await tap(tester, find.widgetWithText(InputChip, 'Cy'));
    expect(tester.widget<EditableText>(field('guests')).controller.text, 'Cy');
    await type(tester, 'guests', 'Cyd');
    await done(tester);
    expect(saves.single.$1, {
      'guests': ['Cyd'],
    });
  });

  testWidgets('it stays open, with what was typed, when saving fails', (
    tester,
  ) async {
    await open(tester, EditKind.playlist, _playlist);
    fails = 'You already have a playlist called “Road”.';
    await type(tester, 'name', 'Road');
    await done(tester);
    expect(find.text(fails!), findsOneWidget);
    expect(popped, 'open');
    expect(canSave(tester), isTrue);
    fails = null;
    await tap(tester, find.byKey(const ValueKey('color #8C5AFF')));
    await done(tester);
    expect(saves.last.$1, {'name': 'Road'});
    expect(popped, {'name'});
  });

  testWidgets('a cover found online, for the album or the one song', (
    tester,
  ) async {
    await open(tester, EditKind.song, _song);
    expect(shop.asked, isEmpty, reason: 'nothing is asked by itself');
    await tap(tester, find.text('Find one online'));
    expect(shop.asked, ['Roads by Ann']);
    await save(tester, 'edit_online');
    await tap(tester, find.bySemanticsLabel(RegExp(r'^Cover of Roads \(plum')));
    await show(tester, find.text('Only this song'));
    expect(find.text('All 9 songs of the album'), findsOneWidget);
    await save(tester, 'edit_online_chosen');
    await tap(tester, find.text('Only this song'));
    await done(tester);
    final (changes, picture) = saves.single;
    expect(changes, isEmpty);
    expect(picture!.songOnly, isTrue);
    expect(picture.picture!.url, contains('plum'));
    expect(popped, {'picture'});
  });

  testWidgets('what the quick one has is there while the slow one is asked', (
    tester,
  ) async {
    final slow = Completer<void>();
    final other = _Shop()..slow = slow.future;
    LibraryEdits.setUp(
      sources: () => [other, shop],
      web: () => ArtWeb(
        userAgent: 'test',
        // Plum's picture isn't there: it isn't offered.
        fetch: (u) async => u.path.contains('plum') ? null : colour['teal'],
      ),
    );
    await open(tester, EditKind.artist, _artist);
    await tap(tester, find.text('Find one online'));
    Finder of(String name) =>
        find.bySemanticsLabel(RegExp('^Picture of $name'));
    expect(of('Ann'), findsNWidgets(2));
    expect(of(r'Ann \(plum'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    slow.complete();
    await settle(tester);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(of('Ann'), findsNWidgets(2), reason: 'the same ones');
  });

  testWidgets('no service can be reached', (tester) async {
    shop.away = true;
    await open(tester, EditKind.artist, _artist);
    await tap(tester, find.text('Find one online'));
    expect(shop.asked, ['picture of Ann']);
    expect(find.textContaining('Couldn’t reach Deezer'), findsOneWidget);
  });

  testWidgets('a photo of one’s own, left as it was, and taken off', (
    tester,
  ) async {
    await open(tester, EditKind.album, {
      ..._album,
      'picture': {'hash': 'a' * 32, 'chosen': false, 'url': 'https://x/y.jpg'},
    });
    expect(find.text('Pick a photo'), findsNothing, reason: 'not on Linux');
    await tap(tester, find.text('Take the cover off'));
    expect(canSave(tester), isTrue);
    await tap(tester, find.text('Leave it as it was'));
    expect(canSave(tester), isFalse);

    MaianNative.pictureOf = () async =>
        throw PlatformException(code: 'x', message: 'That is no picture.');
    await type(tester, 'year', '1992');
    await tap(tester, find.text('Pick a photo'));
    expect(find.text('That is no picture.'), findsOneWidget);
    MaianNative.pictureOf = () async => null;
    await tap(tester, find.text('Pick a photo'));
    expect(find.text('Leave it as it was'), findsNothing);
    MaianNative.pictureOf = () async => colour['sand'];
    await tap(tester, find.text('Pick a photo'));
    expect(find.text('That is no picture.'), findsNothing);
    await save(tester, 'edit_album');
    await done(tester);
    expect(saves.single.$1, {'year': '1992'});
    expect(saves.single.$2!.picture!.bytes, colour['sand']);
    expect(saves.single.$2!.songOnly, isFalse);
  });

  testWidgets('an artist: facts, joint names and other spellings', (
    tester,
  ) async {
    await open(tester, EditKind.artist, _artist);
    await save(tester, 'edit_artist');
    await tap(tester, find.byTooltip('Take laïko off'));
    await tap(tester, find.byKey(const ValueKey('edit country')));
    await save(tester, 'edit_country');
    await tester.tap(find.textContaining('United States').last);
    await settle(tester);

    Finder of(String name, String what) => find.descendant(
      of: find.byKey(ValueKey('joint $name')),
      matching: find.text(what),
    );
    expect(find.byKey(const ValueKey('joint Ann x Cy')), findsNothing);
    await tap(tester, find.text('Show all 3'));
    // One act after all, and one that is several.
    await tap(tester, of('Ann & Bo', 'One act'));
    await tap(tester, of('Ann & Waves', 'Several'));
    await show(tester, find.byKey(const ValueKey('joint Ann & Waves')));
    await save(tester, 'edit_joint');
    await tap(tester, find.text('Somebody else'));
    await done(tester);
    expect(saves.single.$1, {
      'genres': ['rock'],
      'country': 'US',
      'joint': [
        {
          'name': 'Ann & Bo',
          'acts': ['Ann & Bo'],
        },
        {
          'name': 'Ann & Waves',
          'acts': ['Ann', 'Waves'],
        },
      ],
      'part': ['Anna'],
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('a playlist: name, colour and cover', (tester) async {
    await open(
      tester,
      EditKind.playlist,
      _playlist,
      cover: (size) => SizedBox.square(
        dimension: size,
        child: const ColoredBox(color: Colors.indigo),
      ),
    );
    expect(find.text('Take the cover off'), findsNothing);
    await tap(tester, find.byKey(const ValueKey('color #FF5555')));
    await save(tester, 'edit_playlist');
    // A playlist's name says nothing about a cover: it is asked for.
    await tap(tester, find.text('Find one online'));
    expect(shop.asked, isEmpty);
    await done(tester);
    expect(saves.single.$1, {'color': '#FF5555'});
  });

  testWidgets('large letters fit', (tester) async {
    MaianNative.picturePlatformForTesting = TargetPlatform.iOS;
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final (kind, item) in [
      (EditKind.song, _song),
      (EditKind.album, _album),
      (EditKind.artist, _artist),
      (EditKind.playlist, _playlist),
    ]) {
      await open(tester, kind, item);
      await show(tester, find.text('Pick a photo'));
      expect(find.text('Pick a photo').hitTestable(), findsOneWidget);
      await tap(tester, find.text('Find one online'));
      expect(tester.takeException(), isNull, reason: '$kind');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('from a row of the library to the library', (tester) async {
    final dir = Directory.systemTemp.createTempSync('edit_sheet');
    late LibraryRepository repo;
    late LibraryController lib;
    var learnt = 0;
    LibraryEdits.setUp(factsChanged: () => learnt++);
    MaianNative.picturePlatformForTesting = TargetPlatform.iOS;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'pickPicture' ? colour['sand'] : null,
    );
    await tester.runAsync(() async {
      repo = await LibraryRepository.open(
        '${dir.path}/library.db',
        writable: true,
        fletSeed: [
          ("INSERT INTO artists (id, name) VALUES (1, 'Ann & Bo')", const []),
          (
            'INSERT INTO albums (id, artist_id, title) '
                "VALUES (1, 1, 'Roads')",
            const [],
          ),
          (
            'INSERT INTO tracks (id, album_id, title, path, duration, format, '
                "added_date) VALUES (1, 1, 'One', '${dir.path}/1.flac', 200, "
                "'flac', 1)",
            const [],
          ),
        ],
      );
      lib = LibraryController(() async => repo);
      await lib.load();
    });
    final said = <String>[];
    bool? saved;
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final uid = await repo.songUidAt('${dir.path}/1.flac');
              if (!context.mounted) return;
              saved = await editItem(
                context,
                lib,
                EditKind.song,
                uid: uid,
                say: said.add,
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    await settle(tester);
    // Nobody else says that these are two.
    await tap(tester, find.byTooltip('Take Ann & Bo off'));
    await type(tester, 'by', 'Ann');
    await type(tester, 'title', 'Two');
    await tap(tester, find.text('Pick a photo'));
    await done(tester);
    await settle(tester);
    expect(saved, isTrue);
    expect(said, ['Saved One']);
    expect(learnt, 1);
    final t = lib.allTracks.single;
    expect((t.title, t.artist), ('Two', 'Ann'));
    await tester.runAsync(() async {
      final uid = await repo.songUidAt('${dir.path}/1.flac');
      final item = await repo.readEdit(EditKind.song, uid: uid);
      final hash = ArtPicture(colour['sand']!).hash;
      expect(item!['picture'], {'hash': hash, 'chosen': true});
      expect(await repo.artThumb(hash), colour['sand']);
    });
    lib.dispose();
    await tester.runAsync(repo.close);
    dir.deleteSync(recursive: true);
  });
}
