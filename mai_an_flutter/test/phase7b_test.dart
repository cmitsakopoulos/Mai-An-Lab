import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/assistant/adapters.dart';
import 'package:mai_an_lab/assistant/metadata_tools.dart';
import 'package:mai_an_lab/assistant/runner.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/metadata/metadata_service.dart';
import 'package:mai_an_lab/metadata/workbench_controller.dart';
import 'package:mai_an_lab/metadata/metadata_page.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'phase7a_test.dart' as p7a;

/// Jarvis's metadata write tool against outputs recorded from the Flet app
/// (goldens/phase7a.json, "tools"), and the workbench's plumbing: the
/// coalesced walk refresh, the controller on the 7a fixture, and the
/// Library's entry points.

Object? _j(Object? v) => jsonDecode(jsonEncode(v));

class _NoPlayer implements AssistantPlayer {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mai_an_7b_');
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  group('metadata write tools', () {
    final cases = (p7a.g['tools']! as List<Object?>)
        .cast<Map<String, Object?>>();
    for (final (i, c) in cases.indexed) {
      test('${c['tool']} #$i ${jsonEncode(c['args'])}', () async {
        final repo = await p7a.fixtureRepo(tmp, 'tool_$i');
        addTearDown(repo.close);
        var refreshes = 0;
        final handler = buildMetadataWriteHandler(
          repository: () => repo,
          refreshWalkModels: () async => refreshes++,
        );
        final runner = AssistantRunner(
          library: RepoAssistantLibrary(repo),
          player: _NoPlayer(),
        );
        runner.agentReset();
        final res = await handler(
          c['tool']! as String,
          Map<String, Object?>.of(c['args']! as Map<String, Object?>),
          runner,
        );
        expect(_j(res), c['result']);
        final ir = runner.agentInterrupt;
        if (c['interrupt'] == null) {
          expect(ir, isNull);
          return;
        }
        expect({
          'spoken': ir!.spoken,
          'displayed': ir.displayed,
        }, c['interrupt']);
        final done = await runner.pending!.onYes!();
        expect({
          'spoken': done.spoken,
          'displayed': done.displayed,
        }, c['after']);
        expect(refreshes, c['refreshes']);
        p7a.expectState(await p7a.dump(repo), c['state']);
      });
    }

    test('no writable library', () async {
      final handler = buildMetadataWriteHandler(
        repository: () => null,
        refreshWalkModels: () async => null,
      );
      final runner = AssistantRunner(
        library: _NoLibrary(),
        player: _NoPlayer(),
      );
      expect(await handler('apply_artist_metadata', {}, runner), {
        'success': false,
        'error': 'Library unavailable.',
      });
    });
  });

  group('MetadataService', () {
    MetadataService service(LibraryRepository repo, {List<String>? reloads}) =>
        MetadataService(
          repository: () => repo,
          reloadLibrary: () async => reloads?.add('reload'),
          refreshDebounce: const Duration(milliseconds: 20),
        );

    test('refresh_walk_models: a burst is one rebuild', () async {
      final repo = await p7a.fixtureRepo(tmp, 'refresh');
      addTearDown(repo.close);
      final reloads = <String>[];
      final s = service(repo, reloads: reloads);
      addTearDown(s.dispose);
      final outs = await Future.wait([
        s.refreshWalkModels(),
        s.refreshWalkModels(),
        s.refreshWalkModels(),
      ]);
      expect(reloads, ['reload']);
      expect(
        outs.map((o) => o.keys.toSet()),
        everyElement({'genre_fix', 'model_pairs'}),
      );
      expect(identical(outs[0], outs[2]), isTrue);
    });
  });

  group('WorkbenchController', () {
    late LibraryRepository repo;
    late WorkbenchController wb;
    late MetadataService svc;
    final snacks = <String>[];

    setUp(() async {
      repo = await p7a.fixtureRepo(tmp, 'wb');
      svc = MetadataService(
        repository: () => repo,
        reloadLibrary: () async {},
        refreshDebounce: const Duration(milliseconds: 10),
      );
      wb = WorkbenchController(repository: () => repo, service: svc);
      snacks.clear();
      wb.snacks.listen((s) => snacks.add(s.$1));
    });
    tearDown(() async {
      wb.dispose();
      svc.dispose();
      await repo.close();
    });

    Set<Object?> names(List<Map<String, Object?>> rows) => {
      for (final g in rows) g['artist_name'],
    };

    test('reload: suggestions wait, and artists nothing is known of', () async {
      await wb.reload();
      expect(wb.loaded, isTrue);
      // The files' own genres are suggested where nothing is known.
      final suggested = names(wb.suggestionRows());
      expect(suggested, containsAll(['Kanye West', 'Sigur Rós']));
      expect(suggested, isNot(contains('Kasabian')));
      final unknown = names(wb.unknownRows());
      expect(unknown, isNotEmpty);
      expect(unknown.intersection(suggested), isEmpty);
    });

    test('a doubt is answered once', () async {
      await wb.reload();
      Iterable<(String, Map<String, Object?>)> doubts(String kind) => [
        for (final MapEntry(:key, :value) in wb.reviewByName.entries)
          for (final r in value)
            if (r['kind'] == kind) (key, r),
      ];
      // Right as it is.
      final (name, wrong) = doubts('audit').first;
      await wb.answerReview(name, wrong);
      expect(
        doubts(
          'audit',
        ).where((d) => d.$1 == name && d.$2['rule'] == wrong['rule']),
        isEmpty,
      );
      // One artist under two names.
      final (alias, dup) = doubts('dup').first;
      final to = '${dup['canonical']}';
      await wb.merge('${dup['alias']}', to);
      expect(doubts('dup').where((d) => d.$1 == alias), isEmpty);
      expect(await p7a.aliasesOf(repo, to), contains(dup['alias']));
      await pumpEventQueue();
      expect(snacks.first, startsWith('Merged into $to.'));
    });

    test('concurrent reloads share one pass', () async {
      final a = wb.reload();
      final b = wb.reload();
      expect(identical(a, b), isTrue);
      await a;
    });

    test('accept', () async {
      await wb.reload();
      await wb.accept(['Kanye West']);
      await pumpEventQueue();
      expect(snacks, contains('Accepted 1 suggestion'));
      expect((await repo.artistEnrichment('Kanye West'))?['genres'], [
        {'name': 'hip-hop', 'count': 1},
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(snacks, contains('Auto-Play updated.'));
    });
  });

  testWidgets('The Metadata page lays out on a phone', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final repo = (await tester.runAsync(() => p7a.fixtureRepo(tmp, 'page')))!;
    final svc = MetadataService(
      repository: () => repo,
      reloadLibrary: () async {},
    );
    final wb = WorkbenchController(repository: () => repo, service: svc);
    final lib = LibraryController(() async => repo);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: MetadataPage(controller: wb, library: lib),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(tester.takeException(), isNull);
    // Looking things up is the matcher's (song_facts.dart), not this page's.
    expect(find.textContaining('MusicBrainz'), findsNothing);
    expect(find.textContaining('Research'), findsNothing);
    expect(wb.reviewRows, isNotEmpty);
    expect(find.text('Needs a look'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    wb.dispose();
    lib.dispose();
    svc.dispose();
    await tester.runAsync(repo.close);
  });
}

class _NoLibrary implements AssistantLibrary {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
