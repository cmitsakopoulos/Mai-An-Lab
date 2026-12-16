// Build 37 on the handset: Direct online, then 12.6 s later the route check
// failed four times (noSource) and Search showed nothing. Normal peer
// activity is one socket per answering peer. This drives the normal app's
// regular Search against hundreds of synthetic peers (tools: many_peers.py)
// on the simulator route fixture and records whether the session survives,
// what Search shows and, if it ends, the quiet route diagnostics.
// EXPECT_ONLINE=true asserts the session stays and results arrive.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/main.dart' as app;
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:path_provider/path_provider.dart';

const port = 40652;
const expectOnline = bool.fromEnvironment('EXPECT_ONLINE');
const minHits = int.fromEnvironment('MIN_HITS', defaultValue: 100);

/// Simulator only: this process's descriptor limits before the app starts,
/// to stand in for an iPhone app's (soft 256 by default). 0 leaves them.
const fdSoft = int.fromEnvironment('FD_SOFT');
const fdHard = int.fromEnvironment('FD_HARD');

final class _RLimit extends Struct {
  @Uint64()
  external int cur;
  @Uint64()
  external int max;
}

({int soft, int hard}) limits({int? soft, int? hard}) {
  final lib = DynamicLibrary.process();
  final get = lib.lookupFunction<
    Int32 Function(Int32, Pointer<_RLimit>),
    int Function(int, Pointer<_RLimit>)
  >('getrlimit');
  final set = lib.lookupFunction<
    Int32 Function(Int32, Pointer<_RLimit>),
    int Function(int, Pointer<_RLimit>)
  >('setrlimit');
  final l = calloc<_RLimit>();
  try {
    get(8, l);
    if (soft != null || hard != null) {
      if (hard != null) l.ref.max = hard;
      if (soft != null) l.ref.cur = soft;
      if (set(8, l) != 0) throw StateError('setrlimit');
      get(8, l);
    }
    return (soft: l.ref.cur, hard: l.ref.max);
  } finally {
    calloc.free(l);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('regular Search answered by many peers', (t) async {
    final docs = await getApplicationDocumentsDirectory();
    final e2e = Directory('${docs.path}/e2e')..createSync(recursive: true);
    void mark(String step, [Object? v]) {
      final line = jsonEncode({
        't': DateTime.now().millisecondsSinceEpoch / 1000,
        'step': step,
        'v': v,
      });
      debugPrint('E2E $line');
      try {
        File('${e2e.path}/steps.jsonl')
            .writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
      } on FileSystemException catch (e) {
        // The descriptor table may be full: the console line stands.
        debugPrint('E2E-file-unwritten ${e.osError?.errorCode}');
      }
    }

    final before = limits();
    final now = limits(
      soft: fdSoft == 0 ? null : fdSoft,
      hard: fdHard == 0 ? null : fdHard,
    );
    mark('limits', {
      'before': [before.soft, before.hard],
      'set': [now.soft, now.hard],
    });
    final support = await getApplicationSupportDirectory();
    File('${support.path}/Soulseek Queue/fixture-route')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('');
    final journal = File('${support.path}/data/link_journal.jsonl');
    final skip = journal.existsSync()
        ? journal.readAsLinesSync().where((l) => l.trim().isNotEmpty).length
        : 0;
    await app.startApp(
      simulatorFixture: (host: '127.0.0.1', port: port),
      simulatorFixtureDns: (name: 'server.fixture.test', port: port + 1),
    );
    Future<void> wait(bool Function() ready, String why, {int s = 60}) async {
      final end = DateTime.now().add(Duration(seconds: s));
      while (!ready() && DateTime.now().isBefore(end)) {
        await t.pump(const Duration(milliseconds: 150));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue, reason: why);
    }

    Future<void> frames() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
    }

    Future<void> label(String text) async {
      final f = find.text(text);
      await wait(() => f.evaluate().isNotEmpty, text);
      await Scrollable.ensureVisible(t.element(f.last), alignment: .5);
      await frames();
      await t.tap(f.last);
      await frames();
    }

    await wait(
      () => find.byType(app.MaiAnApp).evaluate().isNotEmpty,
      'mounted',
    );
    await t.pumpAndSettle();
    if (find.text('GET STARTED').evaluate().isNotEmpty) {
      await label('GET STARTED');
      await label('CONTINUE');
      await label('On this iPhone');
      await label('CONTINUE');
      await label('ENTER MAI-AN LAB');
      await t.pumpAndSettle();
    }
    final deps = t.widget<app.MaiAnApp>(find.byType(app.MaiAnApp)).settings;
    final s = deps.iphoneSoulseek!;
    await s.iphoneAccount!.save('SimMany37', 'fixture-only');
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    await label('Search');
    final ctrl = t.widget<SearchScreen>(find.byType(SearchScreen)).controller!;
    await ctrl.setSource('soulseek');
    await frames();
    unawaited(showSoulseekSheet(nav.overlay!.context, s));
    await frames();
    await label('Start session');
    await wait(() => s.isConnected, 'online');
    await t.binding.handlePopRoute();
    await frames();
    mark('online');

    final field = find
        .descendant(
          of: find.byType(SearchScreen),
          matching: find.byType(TextField),
        )
        .first;
    t.testTextInput.register();
    await t.tap(field);
    await frames();
    await t.enterText(field, 'interop Étude');
    await frames();
    await t.testTextInput.receiveAction(TextInputAction.search);
    await frames();
    t.testTextInput.unregister();
    mark('submitted');
    final end = DateTime.now().add(const Duration(seconds: 30));
    var maxHits = 0;
    while (DateTime.now().isBefore(end)) {
      await t.pump(const Duration(milliseconds: 500));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      final hits = ctrl.iphoneMatches.length;
      if (hits > maxHits) maxHits = hits;
    }
    final routes = [
      for (final l in journal.readAsLinesSync().skip(skip))
        if (l.trim().isNotEmpty)
          if ((jsonDecode(l) as Map).cast<String, Object?>() case final e
              when e['kind'] == 'slsk.route')
            e['data'],
    ];
    final offs = [
      for (final l in journal.readAsLinesSync().skip(skip))
        if (l.trim().isNotEmpty)
          if ((jsonDecode(l) as Map).cast<String, Object?>() case final e
              when e['kind'] == 'slsk.offline')
            e['data'],
    ];
    final after = limits();
    mark('result', {
      'limitsAfter': [after.soft, after.hard],
      'online': s.isConnected,
      'phase': s.phase.name,
      'maxHits': maxHits,
      'shownHits': ctrl.iphoneMatches.length,
      'note': s.note,
      'offline': offs,
      'route': routes,
    });
    if (expectOnline) {
      expect(s.isConnected, isTrue, reason: 'the session survives the search');
      expect(offs, isEmpty);
      expect(maxHits, greaterThanOrEqualTo(minHits));
    }
  }, timeout: const Timeout(Duration(minutes: 8)));
}
