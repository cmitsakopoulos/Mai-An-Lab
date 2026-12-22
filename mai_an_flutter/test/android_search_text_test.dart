// Soulseek's search-text help on Android: tidied text, "Search as typed",
// "Did you mean" and what a query with nothing to search for does.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/search/soulseek_query.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/ui/glass_search_bar.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'soulseek_test.dart' show ManualEngine;
import 'support/fake_soulseek_platform.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late ConfigController cfg;
  late ManualEngine engine;
  late SoulseekSession session;
  late SearchTabController ctrl;

  Future<void> open({bool on = true}) async {
    dir = Directory.systemTemp.createTempSync('mai_an_text');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: const [
        (
          "INSERT INTO artists (id, name) VALUES (1, 'Radiohead'), (2, 'M')",
          [],
        ),
        (
          "INSERT INTO albums (id, artist_id, title, year) VALUES "
              "(1, 1, 'Kid A', '2000'), (2, 2, 'Pop Muzik', '1979')",
          [],
        ),
        (
          "INSERT INTO tracks (album_id, title, track_num, path, added_date, "
              "duration) VALUES (1, 'Idioteque', 1, '/m/1.flac', 1, 200), "
              "(2, 'Pop Muzik', 1, '/m/2.flac', 2, 200)",
          [],
        ),
      ],
    );
    cfg = await ConfigController.load(ConfigStore(dir.path));
    await cfg.update({
      'soulseek': {
        'enabled': on,
        'username': 'me',
        'password': 'secret',
        'listen_port': 50300,
      },
    });
    engine = ManualEngine();
    session = SoulseekSession(
      platform: FakePlatform(),
      config: () => cfg.config.sources.soulseek,
      engineFor: (_) => engine,
    );
    ctrl = SearchTabController(
      repository: () => repo,
      config: cfg,
      soulseek: session,
      queryMemory: SoulseekQueryMemory(),
    );
  }

  Future<void> close() async {
    ctrl.dispose();
    await session.goOffline(OfflineReason.user);
    session.dispose();
    await repo.close();
    dir.deleteSync(recursive: true);
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 60));

  test(
    'pasted text is tidied, said, and searched as typed on request',
    () async {
      await open();
      addTearDown(close);
      expect(session.isIPhone, isFalse);
      const typed = 'Radiohead — Creep (Official Video)';
      await ctrl.search(typed);
      expect(engine.queries, ['Radiohead Creep']);
      expect(ctrl.typedQuery, typed);
      expect(ctrl.searchedText, 'Radiohead Creep');
      expect(ctrl.offersAsTyped, isTrue);
      await ctrl.searchAsTyped();
      expect(engine.queries.last, typed);
      // Repeating it, or trying again, stays as typed.
      await ctrl.retrySearch();
      expect(engine.queries.last, typed);
    },
  );

  test('plain text is sent untouched and nothing is said', () async {
    await open();
    addTearDown(close);
    await ctrl.search('Burial Untrue live -mp3');
    expect(engine.queries, ['Burial Untrue live -mp3']);
    expect(ctrl.typedQuery, isNull);
  });

  test('a slip in a library name is offered, never searched alone', () async {
    await open();
    addTearDown(close);
    await ctrl.search('Radiohed');
    await settle();
    expect(engine.queries, ['Radiohed']);
    expect(ctrl.didYouMean.map((c) => c.query), ['Radiohead']);
    await ctrl.chooseSpelling(ctrl.didYouMean.first);
    expect(engine.queries, ['Radiohed', 'Radiohead']);
  });

  test('"M": nothing goes to Soulseek, the library still answers', () async {
    await open();
    addTearDown(close);
    await ctrl.search('M');
    expect(engine.queries, isEmpty);
    expect(ctrl.queryProblem, kQueryTooShort);
    expect(ctrl.localMatches.artists.map((a) => a.name), contains('M'));
    expect(ctrl.remotePending, isFalse);
    await ctrl.search('Radiohead');
    expect(ctrl.queryProblem, isNull);
    expect(engine.queries, ['Radiohead']);
  });

  test('Soulseek off: a library search keeps the text as it is', () async {
    await open(on: false);
    addTearDown(close);
    expect(ctrl.tidiesQuery, isFalse);
    await ctrl.search('M');
    expect(ctrl.queryProblem, isNull);
    expect(ctrl.activeQuery, 'M');
    expect(ctrl.localMatches.artists, isNotEmpty);
  });

  testWidgets('the screen shows what was searched; autocorrect is off', (
    tester,
  ) async {
    await tester.runAsync(open);
    final lib = LibraryController(() async => throw UnimplementedError());
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SearchScreen(
            landing: LandingController(lib),
            controller: ctrl,
            onPlayTrack: (_) {},
            onOpenInLibrary: (_, _) {},
          ),
        ),
      ),
    );
    expect(
      tester.widget<GlassSearchBar>(find.byType(GlassSearchBar)).autocorrect,
      isFalse,
    );
    await tester.runAsync(() async {
      await ctrl.search('Radiohed — Creep (Official Video)');
      await settle();
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Searched for'), findsOneWidget);
    expect(find.text('Search as typed'), findsOneWidget);
    expect(find.text('Radiohead Creep'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() => ctrl.search('M'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(kQueryTooShort), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(close);
  });
}
