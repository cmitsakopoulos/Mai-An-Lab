// iPhone Soulseek search text in both screens: the general Search with
// Soulseek and the dedicated Public Search. Submitted text is tidied under
// one on-device policy, the field keeps the text as typed, "Search as typed"
// is an explicit opt-out, and "Did you mean?" choices come only from names
// on this iPhone. Each valid explicit submission sends exactly one request;
// typing, showing suggestions, switching source, quiet outcomes and
// switching screens send none. Driven through the real NativeSoulseekEngine
// decoder with a wire that records every request. Synthetic account, peers
// and library.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/browse_queries.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/search/soulseek_query.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_search.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_through_mac.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'support/fake_soulseek_platform.dart';

class _Account extends IPhoneSoulseekAccount {
  const _Account();
  @override
  Future<({String username, String password})?> read() async =>
      (username: 'fixture-user', password: 'fixture-pass');
}

/// The iPhone engine's wire: records logins, searches and cancels.
class _Wire implements EngineWire {
  final native = StreamController<Map<String, Object?>>.broadcast();
  int connects = 0;
  final searches = <(int, String)>[];
  final cancels = <(int, String?)>[];

  @override
  Stream<Map<String, Object?>> get events => native.stream;

  @override
  Future<Object?> call(String method, [Map<String, Object?>? a]) async {
    switch (method) {
      case 'soulseekEngineBind':
        return {'apiVersion': NativeSoulseekEngine.apiVersion};
      case 'soulseekEngineConnect':
        connects++;
        return null;
      case 'soulseekEngineCancelSearch':
        cancels.add((a!['id'] as int, a['reason'] as String?));
        return null;
      case 'soulseekEngineSearch':
        searches.add((a!['id'] as int, a['query'] as String));
        return null;
      case 'soulseekEngineInspectQueue':
        return {'state': 'none', 'items': <Object?>[]};
      case 'soulseekEngineCall':
        return switch (a!['method']! as String) {
          'communityInfo' => jsonEncode({'version': 1}),
          'savedDownloads' => jsonEncode({'rows': <Object?>[]}),
          'queueStatus' || 'queueClearFinished' => jsonEncode({
            'version': 1,
            'state': 'finished',
            'items': <Object?>[],
            'policy': 'disconnect',
          }),
          _ => '{}',
        };
    }
    return null;
  }

  /// [peers] answer the newest search with [file], then it ends.
  void answer(String file, {int peers = 1, int locked = 0}) {
    final id = searches.last.$1;
    for (var i = 0; i < peers; i++) {
      native.add({
        'kind': 'searchResponse',
        'id': id,
        'json': jsonEncode({
          'username': 'fixture-peer-$i',
          'hasFreeUploadSlot': true,
          'uploadSpeed': 4096,
          'queueLength': 0,
          'files': [
            {'filename': '@@x\\Fixture\\$file', 'size': 4000, 'bitDepth': 16},
          ],
        }),
      });
    }
    finish({
      'outcome': 'completed',
      'responses': peers,
      'locked': locked,
      'refused': 0,
    });
  }

  /// No replies in the window.
  void quiet() => finish({'outcome': 'completed', 'responses': 0});

  void finish(Map<String, Object?> stats) {
    final id = searches.last.$1;
    native
      ..add({'kind': 'event', 'type': 'searchStats', 'json': jsonEncode(stats)})
      ..add({'kind': 'searchDone', 'id': id, 'error': null, 'stats': stats});
  }
}

/// A synthetic library: only what Search and spelling read.
class _Repo implements LibraryRepository {
  _Repo(this.tracks);
  final List<Track> tracks;
  int reads = 0;

  @override
  Future<List<Track>> allTracks() async {
    reads++;
    return tracks;
  }

  @override
  Future<List<Track>> greyTracks() async => const [];

  @override
  Future<List<AlbumRow>> allAlbums(String sortMode) async => const [];

  @override
  Future<List<ArtistRow>> allArtists(String sortMode) async => const [];

  @override
  Future<Set<(String, String)>> ownedSearchTracks() async => const {};

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

Track _track(int id, String artist, String album, String title) => Track(
  id: id,
  path: '/fixture/$id.flac',
  title: title,
  artist: artist,
  album: album,
  duration: 200,
  format: 'FLAC',
);

final _library = [
  _track(1, 'Radiohead', 'Pablo Honey', 'Creep'),
  _track(2, 'Pink Floyd', 'Wish You Were Here', 'Have a Cigar'),
  _track(3, 'Björk', 'Homogenic', 'Jóga'),
  _track(4, '坂本龍一', 'Merry Christmas', '戦場のメリークリスマス'),
];

Future<void> settle([int turns = 10]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late _Wire wire;
  late SoulseekSession phone;
  late SearchTabController search;
  late SoulseekQueryMemory memory;
  late _Repo repo;

  setUp(() async {
    wire = _Wire();
    memory = SoulseekQueryMemory();
    repo = _Repo(List.of(_library));
    phone = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
      engineFor: (_) => throw StateError('Android engine requested'),
      initialIPhoneMode: IPhoneSoulseekMode.direct,
      iphoneAccount: const _Account(),
      iphoneDirectEngine: () => NativeSoulseekEngine(wire: wire),
      now: () => DateTime(2026, 12, 17, 12),
    );
    search = SearchTabController(
      repository: () => repo,
      soulseek: phone,
      queryMemory: memory,
      searcher: StreamripSearcher(
        readConfig: () async => const SourceConfig(),
        clientFactory: (_, _) => throw StateError('unexpected provider call'),
      ),
    );
    await search.setSource('soulseek');
  });
  tearDown(() {
    search.dispose();
    phone.dispose();
  });

  Future<void> sent(int count) async {
    for (var i = 0; i < 40 && wire.searches.length < count; i++) {
      await settle();
    }
  }

  List<String> queries() => [for (final (_, q) in wire.searches) q];

  group('general Search', () {
    test('cold login: pasted text is tidied, logs in once and sends one '
        'request; the field keeps the text as typed', () async {
      expect(phone.isConnected, isFalse);
      final done = search.search('Radiohead  —  Creep');
      await sent(1);
      expect(wire.connects, 1);
      expect(queries(), ['Radiohead Creep']);
      expect(search.activeQuery, 'Radiohead Creep');
      expect(search.typedQuery, 'Radiohead  —  Creep');
      expect(search.searchedText, 'Radiohead Creep');
      expect(
        search.offersAsTyped,
        isFalse,
        reason: 'the engine drops the lone dash either way',
      );
      wire.answer('Radiohead - Creep.flac', peers: 2);
      await done;
      await settle();
      expect(search.iphoneMatches, hasLength(2));
      expect(queries(), ['Radiohead Creep'], reason: 'one request');
      expect(wire.connects, 1);
    });

    test('video labels, mixed Unicode and editions', () async {
      for (final (typed, expected) in [
        ('Artist – Song (Official Video)', 'Artist Song'),
        (
          '坂本龍一\u00A0—\u00A0Ryuichi\u2003Sakamoto [Official Music Video]',
          '坂本龍一 Ryuichi Sakamoto',
        ),
        ('Björk – Jóga (Live)', 'Björk Jóga (Live)'),
        (
          'Sigur Rós | Ágætis byrjun (Deluxe Edition)',
          'Sigur Rós Ágætis byrjun (Deluxe Edition)',
        ),
        ('AC/DC -live *ighway', 'AC/DC -live *ighway'),
      ]) {
        final n = wire.searches.length;
        final done = search.search(typed);
        await sent(n + 1);
        expect(wire.searches.last.$2, expected, reason: typed);
        expect(
          search.typedQuery,
          expected == typed ? isNull : typed,
          reason: typed,
        );
        wire.answer('x.flac');
        await done;
        await settle();
        expect(wire.searches, hasLength(n + 1), reason: typed);
      }
    });

    test('Search as typed sends the original once and is remembered, also '
        'for the Public Search memory', () async {
      final first = search.search('Radiohead – Creep (Official Video)');
      await sent(1);
      wire.answer('a.flac');
      await first;
      await settle();
      final asTyped = search.searchAsTyped();
      await sent(2);
      expect(queries(), [
        'Radiohead Creep',
        'Radiohead – Creep (Official Video)',
      ]);
      expect(search.activeQuery, 'Radiohead – Creep (Official Video)');
      // The engine still drops the lone dash; the card says so and offers
      // nothing further.
      expect(search.searchedText, 'Radiohead Creep (Official Video)');
      expect(search.typedQuery, 'Radiohead – Creep (Official Video)');
      expect(search.offersAsTyped, isFalse);
      wire.answer('b.flac');
      await asTyped;
      await settle();
      expect(memory.asTyped('Radiohead – Creep (Official Video)'), isTrue);

      // Repeating the same text later stays as typed; a changed text is
      // tidied again.
      final repeat = search.search('Radiohead – Creep (Official Video)');
      await sent(3);
      expect(queries().last, 'Radiohead – Creep (Official Video)');
      wire.answer('c.flac');
      await repeat;
      final changed = search.search(
        'Radiohead – Karma Police (Official Video)',
      );
      await sent(4);
      expect(queries().last, 'Radiohead Karma Police');
      wire.answer('d.flac');
      await changed;
      expect(wire.searches, hasLength(4));
      expect(wire.connects, 1);
    });

    test(
      'text with nothing to look for sends nothing and does not log in',
      () async {
        for (final text in [
          ' — – | ',
          '-live — -remix',
          '\u00A0\u200B',
          'B -live',
          'x — y',
        ]) {
          await search.search(text);
          await settle(20);
          expect(search.queryProblem, isNotNull, reason: text);
          expect(search.remotePending, isFalse);
        }
        expect(wire.connects, 0);
        expect(wire.searches, isEmpty);
        expect(search.queryProblem, kQueryTooShort);
        await search.search(' — ');
        expect(search.queryProblem, kQueryNeedsWord);
        await search.search('-live -remix');
        expect(search.queryProblem, kQueryOnlyExclusions);
        // A valid search afterwards works normally.
        final ok = search.search('Fixture tone');
        await sent(1);
        expect(search.queryProblem, isNull);
        wire.answer('x.flac');
        await ok;
        expect(queries(), ['Fixture tone']);
      },
    );

    test('Did you mean: local evidence only, sends nothing until chosen, '
        'then exactly one request; a chosen spelling that found files is '
        'offered first next time', () async {
      final typo = search.search('Radiohed');
      await sent(1);
      await settle(20);
      expect(queries(), ['Radiohed'], reason: 'never changed by itself');
      expect(search.didYouMean.map((c) => c.query), ['Radiohead']);
      expect(search.didYouMean.single.evidence, SpellingEvidence.artist);
      wire.quiet();
      await typo;
      await settle(20);
      expect(wire.searches, hasLength(1), reason: 'no-hits sends nothing');
      expect(search.didYouMean, isNotEmpty, reason: 'still offered');

      final chosen = search.chooseSpelling(search.didYouMean.single);
      await sent(2);
      expect(queries(), ['Radiohed', 'Radiohead']);
      expect(search.didYouMean, isEmpty);
      wire.answer('Radiohead - Creep.flac');
      await chosen;
      await settle(20);
      expect(wire.searches, hasLength(2));

      // Next time, with an empty library, the earlier choice is offered.
      repo.tracks.clear();
      final again = search.search('radiohed');
      await sent(3);
      await settle(20);
      expect(search.didYouMean.first.evidence, SpellingEvidence.chosen);
      expect(search.didYouMean.first.query, 'Radiohead');
      wire.quiet();
      await again;
      expect(wire.searches, hasLength(3));
    });

    test(
      'correct names, accents and unrelated words get no suggestion',
      () async {
        for (final text in ['Radiohead', 'Bjork Joga', 'Blur', 'Tortoise']) {
          final n = wire.searches.length;
          final done = search.search(text);
          await sent(n + 1);
          await settle(20);
          expect(search.didYouMean, isEmpty, reason: text);
          wire.quiet();
          await done;
          await settle(10);
          expect(search.didYouMean, isEmpty, reason: '$text after no hits');
        }
      },
    );

    test('typing, source switches and quiet send nothing more', () async {
      final done = search.search('Radiohead  —  Creep');
      await sent(1);
      wire.quiet();
      await done;
      await settle();
      expect(search.confirmedEmpty, isTrue);
      await search.setSource('qobuz');
      await search.setSource('soulseek');
      await settle(30);
      await search.editQuery('Radiohead  —  Cree');
      await search.editQuery('Radiohead  —  Creep');
      await settle(30);
      expect(queries(), ['Radiohead Creep']);
      // Retry keeps the text as typed and sends exactly one request.
      final second = search.search('Radiohead  —  Creep');
      await sent(2);
      wire.quiet();
      await second;
      await settle();
      final retry = search.retrySearch();
      await sent(3);
      expect(queries(), [
        'Radiohead Creep',
        'Radiohead Creep',
        'Radiohead Creep',
      ]);
      expect(search.typedQuery, 'Radiohead  —  Creep');
      wire.quiet();
      await retry;
      expect(wire.connects, 1);
    });

    test('switching source keeps finished answers and their summary and '
        'never asks Soulseek again; an unfinished one needs an explicit '
        'search', () async {
      final done = search.search('Radiohead  —  Creep');
      await sent(1);
      wire.answer('Creep.flac', peers: 2, locked: 1);
      await done;
      await settle();
      final summary = search.searchSummary;
      expect(summary?.line, contains('2 people answered'));
      await search.setSource('qobuz');
      await settle(30);
      expect(wire.searches, hasLength(1), reason: 'no supplemental resend');
      expect(search.iphoneMatches, hasLength(2), reason: 'still listed');
      await search.setSource('soulseek');
      await settle(30);
      expect(wire.searches, hasLength(1));
      expect(search.iphoneMatches, hasLength(2));
      expect(search.searchSummary, summary);
      expect(search.lockedHidden, 1);
      expect(search.typedQuery, 'Radiohead  —  Creep');

      // A search interrupted by the switch is not reused or resent.
      final next = search.search('Fixture tone');
      await sent(2);
      await search.setSource('qobuz');
      await search.setSource('soulseek');
      await settle(30);
      expect(wire.searches, hasLength(2));
      expect(search.remoteError, contains('Not searched on Soulseek yet'));
      final retry = search.retrySearch();
      await sent(3);
      expect(queries().last, 'Fixture tone');
      wire.answer('tone.flac');
      await Future.wait([next, retry]);
      expect(wire.searches, hasLength(3));
      expect(wire.connects, 1);
    });

    test('switching to Soulseek while the linked Mac is online never '
        'sends a query until an explicit submission', () async {
      final calls = <String>[];
      search.throughMac = () => SoulseekThroughMac(
        name: 'Fixture',
        pollEvery: Duration.zero,
        call: (method, _) async {
          calls.add(method);
          return switch (method) {
            'state' => {'connected': true},
            'search' => {'searchId': 's1'},
            'poll' => {'responses': [], 'next': 0, 'done': true},
            _ => {},
          };
        },
      );
      await search.setSource('qobuz');
      await search.search('Björk Jóga');
      await search.setSource('soulseek');
      expect(calls, isNot(contains('search')));
      expect(search.remoteError, contains('Not searched on Soulseek yet'));
      await search.retrySearch();
      expect(calls.where((name) => name == 'search'), hasLength(1));
      expect(wire.connects, 0);
      expect(wire.searches, isEmpty);
    });

    test('locked files shown with usable ones are counted', () async {
      final done = search.search('Radiohead Creep');
      await sent(1);
      wire.answer('Creep.flac', locked: 3);
      await done;
      await settle();
      expect(search.lockedHidden, 3);
    });
  });

  group('screens', () {
    Future<void> frames(WidgetTester t) async {
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 100));
        if (i == 2 || i == 5 || i == 8) await t.runAsync(() => settle(6));
      }
    }

    Future<void> mountSearch(
      WidgetTester t, {
      double width = 393,
      double height = 852,
      double scale = 1.0,
      Brightness brightness = Brightness.dark,
    }) async {
      t.view.physicalSize = Size(width * 3, height * 3);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final lib = LibraryController(() async => repo);
      final landing = LandingController(lib);
      addTearDown(lib.dispose);
      addTearDown(landing.dispose);
      await t.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(
            brightness: brightness,
          ).copyWith(platform: TargetPlatform.iOS),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                padding: const EdgeInsets.only(top: 59, bottom: 34),
              ),
              child: Scaffold(
                body: ShellInsets(
                  bottom: 160,
                  child: SearchScreen(
                    landing: landing,
                    controller: search,
                    onPlayTrack: (_) {},
                    onOpenInLibrary: (_, _) {},
                    onOpenSettings: ([p]) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pump();
    }

    Future<void> submitField(WidgetTester t, String text) async {
      await t.enterText(find.byType(TextField).first, text);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await frames(t);
    }

    for (final (label, width, height, scale, brightness) in [
      ('standard dark', 393.0, 852.0, 1.0, Brightness.dark),
      ('standard light', 393.0, 852.0, 1.0, Brightness.light),
      ('narrow large text', 320.0, 568.0, 2.0, Brightness.light),
      ('largest accessibility text', 393.0, 852.0, 3.1, Brightness.dark),
    ]) {
      testWidgets('general Search $label: what was searched, Search as '
          'typed and Did you mean are reachable taps; one request each', (
        t,
      ) async {
        await mountSearch(
          t,
          width: width,
          height: height,
          scale: scale,
          brightness: brightness,
        );
        await submitField(t, 'Radiohed – Creep (Official Video)');
        expect(wire.connects, 1);
        expect(queries(), ['Radiohed Creep']);
        final field = t.widget<TextField>(find.byType(TextField).first);
        expect(field.autocorrect, isFalse);
        expect(field.controller!.text, 'Radiohed – Creep (Official Video)');
        wire.quiet();
        await frames(t);
        // Typing alone sends nothing.
        expect(queries(), ['Radiohed Creep']);
        final scroll = find.byType(CustomScrollView).first;
        t.widget<CustomScrollView>(scroll).controller!.jumpTo(0);
        await frames(t);
        expect(
          find.textContaining('No replies received this time.'),
          findsOneWidget,
        );

        final searched = find.textContaining(
          'Searched for',
          findRichText: true,
        );
        await t.scrollUntilVisible(
          searched,
          120,
          scrollable: find
              .descendant(of: scroll, matching: find.byType(Scrollable))
              .first,
        );
        await frames(t);
        expect(searched.hitTestable(), findsOneWidget);
        final choice = find.byKey(
          const ValueKey('soulseek-did-you-mean-Radiohead Creep'),
        );
        expect(choice, findsOneWidget);
        expect(find.text('Artist in your library'), findsOneWidget);
        expect(wire.searches, hasLength(1), reason: 'shown, not sent');
        expect(t.takeException(), isNull);

        final asTyped = find.byKey(const ValueKey('soulseek-search-as-typed'));
        await t.ensureVisible(asTyped);
        await frames(t);
        expect(t.getSize(asTyped).height, greaterThanOrEqualTo(44));
        await t.tap(asTyped);
        await frames(t);
        expect(queries(), [
          'Radiohed Creep',
          'Radiohed – Creep (Official Video)',
        ]);
        expect(field.controller!.text, 'Radiohed – Creep (Official Video)');
        wire.quiet();
        await frames(t);

        final choiceNow = find.byKey(
          const ValueKey(
            'soulseek-did-you-mean-Radiohead – Creep (Official Video)',
          ),
        );
        // The as-typed search keeps the separators; the word-level choice
        // keeps them too.
        await t.scrollUntilVisible(
          choiceNow,
          120,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView).first,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(choiceNow, findsOneWidget);
        await t.ensureVisible(choiceNow);
        await frames(t);
        expect(t.getSize(choiceNow).height, greaterThanOrEqualTo(44));
        await t.tap(choiceNow);
        await frames(t);
        expect(queries(), [
          'Radiohed Creep',
          'Radiohed – Creep (Official Video)',
          'Radiohead – Creep (Official Video)',
        ]);
        expect(field.controller!.text, 'Radiohead – Creep (Official Video)');
        wire.answer('Radiohead - Creep.flac');
        await frames(t);
        expect(search.iphoneMatches, hasLength(1));
        expect(wire.searches, hasLength(3));
        expect(wire.connects, 1);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('general Search: a separator-only submission says what to '
        'type and sends nothing', (t) async {
      await mountSearch(t);
      await submitField(t, ' — ');
      expect(find.text(kQueryNeedsWord), findsOneWidget);
      expect(wire.connects, 0);
      expect(wire.searches, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
    });

    Future<void> mountPublic(
      WidgetTester t, {
      double width = 393,
      double height = 852,
      double scale = 1.0,
    }) async {
      t.view.physicalSize = Size(width * 3, height * 3);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.runAsync(() => phone.goOnline(explicitStart: true));
      final library = LibraryController(() async => repo);
      addTearDown(library.dispose);
      await t.runAsync(library.load);
      await t.pumpWidget(
        MaterialApp(
          theme: Tokens.theme().copyWith(platform: TargetPlatform.iOS),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: IPhoneDirectSearch(
                session: phone,
                library: library,
                play: (_) {},
                queryMemory: memory,
              ),
            ),
          ),
        ),
      );
      await frames(t);
    }

    for (final (label, width, height, scale) in [
      ('standard', 393.0, 852.0, 1.0),
      ('narrow large text', 320.0, 568.0, 2.0),
    ]) {
      testWidgets('Public Search $label: tidy, Search as typed, Did you mean '
          'and Stop; one request per tap', (t) async {
        await mountPublic(t, width: width, height: height, scale: scale);
        expect(wire.connects, 1);
        await t.enterText(
          find.byType(TextField).first,
          'Radiohed – Creep (Official Video)',
        );
        await frames(t);
        expect(wire.searches, isEmpty, reason: 'typing sends nothing');
        await t.tap(find.text('Search').first);
        await frames(t);
        expect(queries(), ['Radiohed Creep']);
        final field = t.widget<TextField>(find.byType(TextField).first);
        expect(field.autocorrect, isFalse);
        expect(field.controller!.text, 'Radiohed – Creep (Official Video)');
        expect(find.text('Stop'), findsOneWidget);
        wire.quiet();
        await frames(t);
        expect(find.text('Stop'), findsNothing);
        expect(
          find.textContaining('No replies received this time.'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Searched for', findRichText: true),
          findsOneWidget,
        );
        final choice = find.byKey(
          const ValueKey('soulseek-did-you-mean-Radiohead Creep'),
        );
        expect(choice, findsOneWidget);
        expect(wire.searches, hasLength(1));
        expect(t.takeException(), isNull);

        final asTyped = find.byKey(const ValueKey('soulseek-search-as-typed'));
        await t.ensureVisible(asTyped);
        await frames(t);
        await t.tap(asTyped);
        await frames(t);
        expect(queries().last, 'Radiohed – Creep (Official Video)');
        expect(memory.asTyped('Radiohed – Creep (Official Video)'), isTrue);
        wire.quiet();
        await frames(t);

        await t.enterText(find.byType(TextField).first, 'Radiohed Creep');
        await t.ensureVisible(find.text('Try again').first);
        await frames(t);
        await t.tap(find.text('Try again').first);
        await frames(t);
        final pick = find.byKey(
          const ValueKey('soulseek-did-you-mean-Radiohead Creep'),
        );
        await t.ensureVisible(pick);
        await frames(t);
        await t.tap(pick);
        await frames(t);
        expect(queries().last, 'Radiohead Creep');
        expect(
          t.widget<TextField>(find.byType(TextField).first).controller!.text,
          'Radiohead Creep',
        );
        // Stop keeps what already arrived.
        await t.ensureVisible(find.text('Stop'));
        await frames(t);
        await t.tap(find.text('Stop'));
        await frames(t);
        expect(wire.cancels.last.$2, 'stop');
        wire.answer('Radiohead - Creep.flac', peers: 2);
        await frames(t);
        expect(find.textContaining('Search stopped'), findsOneWidget);
        expect(find.textContaining('2 people answered'), findsOneWidget);
        expect(wire.searches, hasLength(4));
        expect(wire.connects, 1);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('Public Search keeps the query, answers, position and chat '
        'across Community, and dismisses the keyboard on submit', (t) async {
      await mountPublic(t, width: 320, height: 568, scale: 2);
      final field = find.byType(TextField).first;
      final community = find.bySemanticsLabel('Community');
      final list = find.byType(ListView).first;
      final chat = phone.chat;
      expect(community.hitTestable(), findsOneWidget);
      expect(find.text('Messages'), findsNothing);
      t.view.viewInsets = const FakeViewPadding(bottom: 600);
      await submitField(t, 'Björk "Jóga" -live');
      expect(t.testTextInput.isVisible, isFalse);
      t.view.resetViewInsets();
      wire.answer('Björk - Jóga.flac', peers: 12);
      await frames(t);
      final rows = find.byType(SearchResultRow);
      expect(rows.first.hitTestable(), findsOneWidget);
      await t.drag(list, const Offset(0, -320));
      await frames(t);
      final offset = t.widget<ListView>(list).controller!.offset;
      expect(offset, greaterThan(0));
      await t.tap(community);
      await frames(t);
      expect(find.text('Messages').hitTestable(), findsOneWidget);
      expect(find.text('Rooms').hitTestable(), findsOneWidget);
      expect(find.text('Wishlist').hitTestable(), findsOneWidget);
      await t.pageBack();
      await frames(t);
      expect(phone.chat, same(chat));
      expect(t.widget<ListView>(list).controller!.offset, offset);
      expect(rows.hitTestable(), findsWidgets);
      t.widget<ListView>(list).controller!.jumpTo(0);
      await frames(t);
      expect(t.widget<TextField>(field).controller!.text, 'Björk "Jóga" -live');
      expect(queries(), ['Björk "Jóga" -live']);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('screen switching: General then Public then General shares '
        'the as-typed choice and sends one request per submission', (t) async {
      await mountSearch(t);
      await submitField(t, 'Fixture – Tone (Official Audio)');
      expect(queries(), ['Fixture Tone']);
      wire.quiet();
      await frames(t);
      await t.tap(find.byKey(const ValueKey('soulseek-search-as-typed')));
      await frames(t);
      wire.quiet();
      await frames(t);
      expect(queries(), ['Fixture Tone', 'Fixture – Tone (Official Audio)']);

      await mountPublic(t);
      expect(wire.searches, hasLength(2), reason: 'opening sends nothing');
      await t.enterText(
        find.byType(TextField).first,
        'Fixture – Tone (Official Audio)',
      );
      await t.tap(find.text('Search').first);
      await frames(t);
      expect(
        queries().last,
        'Fixture – Tone (Official Audio)',
        reason: 'remembered',
      );
      wire.answer('tone.flac');
      await frames(t);

      await mountSearch(t);
      expect(wire.searches, hasLength(3), reason: 'coming back sends nothing');
      await submitField(t, 'Fixture – Other (Official Audio)');
      expect(queries().last, 'Fixture Other');
      wire.answer('other.flac');
      await frames(t);
      expect(wire.searches, hasLength(4));
      expect(wire.connects, 1);
      await t.pumpWidget(const SizedBox.shrink());
    });
  });
}
