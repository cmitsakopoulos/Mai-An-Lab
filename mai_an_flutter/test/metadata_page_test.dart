// Settings → Metadata on a small phone: what is looked up now, what was
// found, what needs a look and is used only when tapped, and the artists to
// edit by hand. SHOT=<folder> and FONTS=<flutter's material fonts> save
// pictures of it.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/library_pictures.dart';
import 'package:mai_an_lab/library/song_details.dart';
import 'package:mai_an_lab/data/catalogue_sync.dart' show SongDetails;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/metadata/metadata_page.dart';
import 'package:mai_an_lab/metadata/metadata_service.dart';
import 'package:mai_an_lab/metadata/song_facts.dart';
import 'package:mai_an_lab/metadata/workbench_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/ui/tokens.dart';

/// Shows what it is given, and keeps what it is told.
class _Facts extends SongFacts {
  _Facts()
    : super(
        repository: () => null,
        companion: () => null,
        enabled: () => true,
        setEnabled: (_) async => true,
        inSight: () => true,
        reloadLibrary: () async {},
        told: (_) => true,
        tell: (_) {},
        userAgent: 'test',
      );
  final did = <Map<String, Object?>>[];
  void Function(Map<String, Object?> body)? onAct;

  void show(Map<String, Object?> j) {
    view = FactsView.of(j);
    live.value = FactsLive.of(j);
    notifyListeners();
  }

  @override
  Future<void> refresh() async {}
  @override
  Future<void> peek() async {}
  @override
  Future<void> act(Map<String, Object?> body) async {
    did.add(body);
    onAct?.call(body);
  }
}

class _Hand extends WorkbenchController {
  _Hand(MetadataService service, Prefs prefs)
    : super(repository: () => null, service: service, prefs: prefs);
  final accepted = <String>[];
  @override
  Future<void> reload() async {
    await null;
    loaded = true;
    notifyListeners();
  }

  @override
  Future<void> accept(List<String> names) async => accepted.addAll(names);
}

class _Repo implements LibraryRepository {
  Map<String, Object?>? saved;
  @override
  Future<SongDetails?> songDetails(String uid) async => (
    uid: uid,
    title: 'Come As You Are',
    artist: 'Nirvana',
    album: 'Nevermind',
    fields: {'year': '1991', 'genre': '', 'track_no': '3'},
    found: {'year'},
  );
  @override
  Future<bool> editSongDetails(String uid, Map<String, Object?> c) async {
    saved = c;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Map<String, Object?> _song(int i, String title, String artist) => {
  'song': i,
  'uid': 'u$i',
  'title': title,
  'artist': artist,
  'album': 'Album',
};

final _found = [
  {
    ..._song(1, 'Come As You Are', 'Nirvana'),
    'fields': {'year': '1991', 'genre': 'Rock'},
  },
  {
    ..._song(2, 'Teardrop', 'Massive Attack'),
    'fields': {'year': '1998', 'track_no': 3},
  },
  {
    ..._song(3, 'Svefn-g-englar', 'Sigur Rós'),
    'fields': {'genre': 'Post-Rock'},
    'picked': true,
  },
  for (var i = 4; i < 13; i++)
    {
      ..._song(i, 'Another song $i', 'Someone'),
      'fields': {'year': '200${i % 10}'},
    },
];

final _offers = [
  {
    ..._song(21, 'Oi Mayroi', 'Haris Alexiou'),
    'verdict': 'sure',
    'fields': {
      'genre': [
        {
          'value': 'Pop',
          'from': ['deezer', 'itunes'],
        },
        {
          'value': 'laïko',
          'from': ['musicbrainz'],
        },
      ],
    },
  },
  {
    ..._song(22, 'A Rather Long Song Name That Has To Be Cut Off', 'Kasabian'),
    'verdict': 'oneWitness',
    'fields': {
      'year': [
        {
          'value': '2004',
          'from': ['deezer'],
        },
      ],
      'track_no': [
        {
          'value': 7,
          'from': ['deezer'],
        },
      ],
    },
  },
];

const _colours = ['#7a3b2e', '#2e5d7a', '#7a6a2e', '#4b2e7a', '#2e7a55'];
String _hash(int i) => '$i'.padLeft(32, 'a');
final _art = [
  for (var i = 0; i < 5; i++)
    {
      'uid': i.isEven ? 'b:$i' : 'a:$i',
      'hash': _hash(i),
      'title': i.isEven ? 'Album $i' : null,
      'artist': 'Artist $i',
    },
];

Map<String, Object?> _state([Map<String, Object?> more = const {}]) => {
  'on': true,
  'state': 'working',
  'songs': 1238,
  'waiting': 680,
  'looked': 558,
  'filled': 12,
  'ids': 431,
  'covers': 3,
  'pictures': 2,
  'artists': 1,
  'recent': _found,
  'art': _art,
  'artistFacts': [
    {
      'uid': 'a:9',
      'artist': 'Portishead',
      'genres': ['trip hop', 'electronic'],
      'country': 'GB',
    },
  ],
  'offers': _offers,
  'unsure': 2,
  'looking': [
    {
      ..._song(31, 'Glory Box', 'Portishead'),
      'steps': {'deezer': 'found', 'musicbrainz': 'asking'},
    },
    {
      ..._song(32, 'Roads', 'Portishead'),
      'steps': {'deezer': 'none', 'musicbrainz': 'away', 'itunes': 'asking'},
    },
  ],
  ...more,
};

void main() {
  late Directory dir;
  late _Facts facts;
  late _Hand hand;
  late MetadataService svc;
  final shot = GlobalKey();

  setUp(() {
    dir = Directory.systemTemp.createTempSync('metadata_page');
    svc = MetadataService(repository: () => null, reloadLibrary: () async {});
    facts = _Facts();
    hand = _Hand(svc, Prefs(dir.path));
    Map<String, Object?> artist(
      String name,
      int n, {
      List<String> genres = const [],
      String? country,
      String? source,
      List<String> files = const [],
    }) => {
      'artist_name': name,
      'track_count': n,
      'genres': [
        for (final g in genres) {'name': g},
      ],
      'country': country,
      'source': source,
      'source_genres': files,
      'gap_severity': genres.isNotEmpty
          ? 3
          : files.isNotEmpty
          ? 1
          : 0,
    };
    final rows = [
      artist('Haris Alexiou', 42, genres: ['laïko'], country: 'GR'),
      artist(
        'Portishead',
        11,
        genres: ['trip hop'],
        country: 'GB',
        source: 'auto',
      ),
      artist('Kasabian', 9, genres: ['rock'], source: 'manual'),
      artist('Moose', 2),
      artist('Kanye West', 30, files: ['Hip-Hop']),
      artist('Sigur Ros', 1, genres: ['post-rock']),
    ];
    hand
      ..everyone = rows
      ..allGaps = [rows[3], rows[4]]
      ..coverage = {'artists': 6, 'placeable': 5, 'blocking': 1}
      ..reviewRows = [
        {
          ...rows[5],
          'review': [
            {
              'kind': 'dup',
              'text': 'Same artist as Sigur Rós?',
              'alias': 'Sigur Ros',
              'canonical': 'Sigur Rós',
            },
          ],
        },
      ];
    hand.reviewByName = {
      'Sigur Ros': (hand.reviewRows.single['review']! as List)
          .cast<Map<String, Object?>>(),
    };
  });
  tearDown(() {
    LibraryPictures.reset();
    dir.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester, {bool still = false}) async {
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
      for (final (i, c) in _colours.indexed) {
        final rec = ui.PictureRecorder();
        Canvas(rec).drawColor(
          Color(0xFF000000 | int.parse(c.substring(1), radix: 16)),
          BlendMode.src,
        );
        final img = await rec.endRecording().toImage(64, 64);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File(
          '${dir.path}/lib_${_hash(i)}.jpg',
        ).writeAsBytesSync(png!.buffer.asUint8List());
      }
    });
    LibraryPictures.setUp(repository: () => null, folder: () async => dir.path);
    await tester.pumpWidget(
      RepaintBoundary(
        key: shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: Tokens.theme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: still),
            child: child!,
          ),
          home: Scaffold(
            body: MetadataPage(controller: hand, facts: facts),
          ),
        ),
      ),
    );
  }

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

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    facts.dispose();
    hand.dispose();
    svc.dispose();
  }

  Future<void> scrollTo(WidgetTester tester, Finder f) => tester
      .scrollUntilVisible(f, 250, scrollable: find.byType(Scrollable).first);

  testWidgets('now, found, needs a look, by hand: one page', (tester) async {
    facts.show(_state());
    await open(tester);
    await settle(tester);
    expect(find.text('Glory Box – Portishead'), findsOneWidget);
    expect(find.bySemanticsLabel('Deezer knows it'), findsOneWidget);
    expect(find.bySemanticsLabel('MusicBrainz didn’t answer'), findsOneWidget);
    await save(tester, 'now');

    // The first is done: it keeps its row, which now says what came of it.
    facts.show(
      _state({
        'looking': [(_state()['looking']! as List)[1]],
        'last': [
          {
            ..._song(31, 'Glory Box', 'Portishead'),
            'steps': {'deezer': 'found', 'musicbrainz': 'found'},
            'result': 'found',
            'got': {'year': '1994', 'cover': true},
          },
          {..._song(30, 'Numb', 'Portishead'), 'result': 'known'},
        ],
      }),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    await save(tester, 'now_turning');
    await settle(tester);
    expect(find.text('Found year 1994 · cover'), findsOneWidget);
    await save(tester, 'now_done');

    // What was found is shut: only what there is, and nothing to undo.
    final pictures = find.text('3 covers and 2 artist pictures');
    await scrollTo(tester, pictures);
    await tester.ensureVisible(pictures);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 200));
    await settle(tester);
    await save(tester, 'found_shut');
    expect(find.text('Undo'), findsNothing);
    expect(find.text('Album 0, Artist 1 and 3 more'), findsOneWidget);
    await tester.tap(pictures);
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Cover of Album 0, Artist 0'));
    await settle(tester);
    expect(find.text('Album 0'), findsOneWidget);
    await save(tester, 'found_pictures');
    await tester.ensureVisible(pictures);
    await tester.tap(pictures);
    await settle(tester);
    expect(find.text('Album 0'), findsNothing);

    // An artist's songs are in a dropdown of their own.
    await scrollTo(tester, find.text('Details of 12 songs'));
    await tester.tap(find.text('Details of 12 songs'));
    await settle(tester);
    expect(find.text('Teardrop'), findsOneWidget);
    expect(find.text('Another song 12'), findsNothing);
    await tester.tap(find.text('Someone'));
    await settle(tester);
    await tester.ensureVisible(find.text('Details of 12 songs'));
    await settle(tester);
    await save(tester, 'found');
    await scrollTo(tester, find.text('Show all 9'));
    await settle(tester);
    await tester.tap(find.text('Show all 9'));
    await settle(tester);
    await scrollTo(tester, find.text('Another song 12'));
    await scrollTo(tester, find.text('Needs a look'));
    await scrollTo(tester, find.text('Edit by hand'));
    await settle(tester);
    await save(tester, 'look');
    await scrollTo(tester, find.text('Moose'));
    await settle(tester);
    await save(tester, 'hand');
    await close(tester);
  });

  testWidgets('who looks songs up is picked from a dropdown', (tester) async {
    facts.show(_state());
    await open(tester);
    await settle(tester);
    expect(find.text('Looked up by'), findsNothing, reason: 'only this phone');
    void who(String? pick) => facts.who = FactsWho.of({
      'self': 'me',
      'pick': pick,
      'devices': [
        {'uid': 'me', 'name': 'Pixel 8', 'phone': true},
        {'uid': 'pc', 'name': 'christos-Predator-PH317-56', 'phone': false},
      ],
    });
    who(null);
    facts.show(_state());
    await settle(tester);
    await save(tester, 'who');
    expect(find.text('Automatic'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('facts-who')));
    await settle(tester);
    await save(tester, 'who_open');
    await tester.tap(find.text('This phone'));
    await settle(tester);
    expect(facts.did.removeLast(), {'who': 'me'});
    who('pc');
    facts.show(_state());
    await settle(tester);
    await save(tester, 'who_pc');
    await tester.tap(find.byKey(const ValueKey('facts-who')));
    await settle(tester);
    await tester.tap(find.text('Automatic'));
    await settle(tester);
    expect(facts.did.removeLast(), {'who': null});
    expect(tester.takeException(), isNull);
  });

  testWidgets('undone one by one, an artist at a time, or a kind', (
    tester,
  ) async {
    facts.show(_state({'offers': const []}));
    await open(tester, still: true);
    await settle(tester);
    Future<void> tap(String text) async {
      await scrollTo(tester, find.text(text));
      await tester.ensureVisible(find.text(text));
      await settle(tester);
      await tester.tap(find.text(text));
      await settle(tester);
    }

    await tap('Genre or country of 1 artist');
    await tap('Undo');
    expect(facts.did.removeLast(), {'undo': 'a:9', 'of': 'artists'});
    await tap('Genre or country of 1 artist');
    await tap('Details of 12 songs');
    await tap('Someone');
    await tap('Undo these 9');
    expect(facts.did, isEmpty, reason: 'it asks first');
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(facts.did, isEmpty);
    await tap('Undo these 9');
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Undo all'),
      ),
    );
    await settle(tester);
    expect(facts.did.removeLast(), {
      'undo': [for (var i = 4; i < 13; i++) 'u$i'],
      'of': 'songs',
    });
    await tap('Undo all songs');
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Undo all'),
      ),
    );
    await settle(tester);
    expect(facts.did.single, {'undoAll': 'songs'});
    await close(tester);
  });

  testWidgets('"Use" and "Leave blank" are said, done, and fold the row', (
    tester,
  ) async {
    facts.show(_state({'recent': const [], 'art': const [], 'ids': 0}));
    facts.onAct = (_) => facts.show(
      _state({'recent': const [], 'art': const [], 'ids': 0, 'offers': []}),
    );
    await open(tester);
    await settle(tester);
    await scrollTo(tester, find.text('laïko').first);
    await settle(tester);
    expect(find.text('The services disagree'), findsOneWidget);
    await tester.tap(find.text('laïko').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(facts.did, isEmpty, reason: 'said first');
    expect(find.text('Stays blank'), findsNothing);
    await save(tester, 'use');
    await tester.pump(const Duration(milliseconds: 250));
    expect(facts.did, [
      {'use': 'u21', 'field': 'genre', 'value': 'laïko'},
    ]);
    await settle(tester);
    expect(find.text('Oi Mayroi'), findsNothing);
    facts.show(_state({'recent': const [], 'art': const [], 'ids': 0}));
    await settle(tester);
    await tester.tap(find.text('Leave blank').first);
    // Closed at once: it is done all the same.
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(facts.did.last, {'leave': 'u21', 'field': 'genre'});
    await close(tester);
  });

  testWidgets('off: it says what it would do, and by hand still works', (
    tester,
  ) async {
    facts.show({'on': false, 'songs': 1238, 'waiting': 680});
    await open(tester, still: true);
    await settle(tester);
    expect(find.textContaining('MusicBrainz, Deezer and iTunes'), findsOne);
    expect(find.text('Found'), findsNothing);
    await save(tester, 'off');
    await scrollTo(tester, find.text('Use'));
    await tester.tap(find.text('Use'));
    expect(hand.accepted, ['Kanye West']);
    await scrollTo(tester, find.text('Moose'));
    await tester.longPress(find.text('Moose'));
    await settle(tester);
    expect(find.text('1 picked'), findsOneWidget);
    expect(find.text('Edit genres…'), findsOneWidget);
    await save(tester, 'picked');
    await close(tester);
  });

  testWidgets('after the first songs it asks before it goes on', (
    tester,
  ) async {
    facts.show(_state({'state': 'review', 'looked': 20, 'looking': const []}));
    await open(tester);
    await settle(tester);
    expect(find.text('Does it look right?'), findsOneWidget);
    expect(find.textContaining('All of this was blank before'), findsOne);
    await save(tester, 'review');
    await tester.tap(find.text('Keep going'));
    expect(facts.did, [
      {'go': true},
    ]);
    await close(tester);
  });

  testWidgets('from the Library it opens at the artist', (tester) async {
    facts.show(_state());
    hand.search = 'Moose';
    await open(tester, still: true);
    await settle(tester);
    expect(tester.getTopLeft(find.text('Edit by hand')).dy, lessThan(120));
    expect(tester.getTopLeft(find.text('Moose').last).dy, lessThan(500));
    await close(tester);
  });

  testWidgets('a song by hand: what was found says so', (tester) async {
    tester.view.physicalSize = const Size(360 * 2, 780 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    bool? changed;
    await tester.pumpWidget(
      RepaintBoundary(
        key: shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: Tokens.theme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  changed = await showSongDetails(context, repo, 'u1'),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Found online. Not in your music file'), findsOneWidget);
    await save(tester, 'song');
    await tester.enterText(find.byType(TextField).at(1), 'Grunge');
    await tester.enterText(find.byType(TextField).first, '91');
    await tester.pump();
    expect(find.text('A year has four digits'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(changed, isNull);
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(changed, isTrue);
    expect(jsonEncode(repo.saved), '{"year":"","genre":"Grunge"}');
    facts.dispose();
    hand.dispose();
    svc.dispose();
  });
}
