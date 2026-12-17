// Does a Direct login search for every song of a saved album? The normal app
// on a disposable simulator against loopback Soulfind behind a counting proxy
// (message codes only), a one-name resolver and an independent peer.
// Synthetic account, peer and media only.
//
// SEARCH_PHASE=setup: a populated wishlist, one manual regular Search, an
// album Get of the peer's seven files (one batch), then Go offline while the
// album is mid-way, leaving a saved paused album with pending tracks.
// SEARCH_PHASE=measure (after a relaunch): normal startup with that album,
// the previous query in history and the wishlist; Start session; settle with
// no input; one manual query; Resume album. Each step is marked with a time
// in Documents/e2e/steps.jsonl; the host counts messages between marks.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/main.dart' as app;
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:path_provider/path_provider.dart';

const phase = String.fromEnvironment('SEARCH_PHASE', defaultValue: 'setup');
const port = 40652;
const settleSeconds = int.fromEnvironment('SETTLE_SECONDS', defaultValue: 90);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('album login search ($phase)', (t) async {
    final docs = await getApplicationDocumentsDirectory();
    final e2e = Directory('${docs.path}/e2e')..createSync(recursive: true);
    void mark(String step, [Object? v]) {
      final line = jsonEncode({
        't': DateTime.now().millisecondsSinceEpoch / 1000,
        'phase': phase,
        'step': step,
        'v': v,
      });
      debugPrint('E2E $line');
      File('${e2e.path}/steps.jsonl')
          .writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    }

    final support = await getApplicationSupportDirectory();
    File('${support.path}/Soulseek Queue/fixture-route')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('');
    mark('startApp');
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

    Future<void> idle(int seconds) async {
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (DateTime.now().isBefore(end)) {
        await t.pump(const Duration(milliseconds: 500));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 500)),
        );
      }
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
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    mark('ready', {'phase': s.phase.name, 'album': _album(s)});

    await label('Search');
    final ctrl = t.widget<SearchScreen>(find.byType(SearchScreen)).controller!;
    await ctrl.setSource('soulseek');
    await frames();
    final field = find
        .descendant(
          of: find.byType(SearchScreen),
          matching: find.byType(TextField),
        )
        .first;

    Future<void> startSession() async {
      unawaited(showSoulseekSheet(nav.overlay!.context, s));
      await frames();
      await label('Start session');
      await wait(() => s.isConnected, 'online');
      await t.binding.handlePopRoute();
      await frames();
    }

    Future<int> submit(String q) async {
      t.testTextInput.register();
      try {
        await t.tap(field);
        await frames();
        await t.enterText(field, q);
        await frames();
        await t.testTextInput.receiveAction(TextInputAction.search);
        await frames();
      } finally {
        t.testTextInput.unregister();
      }
      await wait(
        () => !ctrl.soulseekSearching && !ctrl.remotePending,
        'search done',
      );
      return ctrl.iphoneMatches.length;
    }

    if (phase == 'setup') {
      await s.iphoneAccount!.save('SimAlbum36', 'fixture-only');
      for (final term in ['interop wish alpha', 'interop wish beta']) {
        await s.chat.addWishlist(term);
      }
      mark('wishlist', s.chat.store.wishlist.length);
      await startSession();
      mark('online');
      final hits = await submit('interop Étude');
      mark('manual-search', hits);
      final files = [
        for (final m in ctrl.iphoneMatches)
          if (m['username'] == 'JournalPeer') m,
      ];
      expect(files, hasLength(7));
      mark('get-album', files.length);
      await ctrl.downloadSoulseek(files, confirmedFolder: true);
      await wait(() => s.directQueue?.running == true, 'album running');
      // Mid-way: the first file is in, the next is moving.
      await wait(
        () =>
            (s.directQueue?.items.where((i) => i.state.isFinished).length ??
                0) >=
            2,
        'first files done',
        s: 120,
      );
      mark('album-mid', _album(s));
      await s.goOffline(OfflineReason.user);
      await idle(3);
      mark('offline-saved', _album(s));
      expect(s.directQueue?.paused, isTrue);
      return;
    }

    // ── measure (after a relaunch) ──────────────────────────────────────
    await idle(10);
    mark('startup-idle', {'phase': s.phase.name, 'album': _album(s)});
    expect(s.phase, SoulseekPhase.offline, reason: 'nothing logs in alone');
    await startSession();
    mark('online', _album(s));
    await idle(settleSeconds);
    mark('settled', {'online': s.isConnected, 'album': _album(s)});
    final hits = await submit('interop Étude');
    mark('manual-search', {'hits': hits, 'online': s.isConnected});
    await idle(5);
    mark('before-resume', _album(s));
    unawaited(showSoulseekSheet(nav.overlay!.context, s));
    await frames();
    await t.pump(const Duration(seconds: 1));
    final resume = find.textContaining('Resume album (');
    if (resume.evaluate().isNotEmpty) {
      await Scrollable.ensureVisible(t.element(resume.first), alignment: .5);
      await t.pump(const Duration(seconds: 1));
      await t.tap(resume.first, warnIfMissed: false);
      await frames();
      await frames();
      if (s.directQueue?.running != true) {
        // The button was covered: the same action, called directly.
        await s.resumeDirectQueue();
        mark('resume-tapped', 'session.resumeDirectQueue after covered tap');
      } else {
        mark('resume-tapped', 'sheet button');
      }
    } else {
      await s.resumeDirectQueue();
      mark('resume-tapped', 'session.resumeDirectQueue');
    }
    await t.binding.handlePopRoute();
    await frames();
    await wait(() => s.directQueue?.running == true, 'album resumed');
    // The fixture peer queues track 06 on its first request (position 3):
    // the album then legitimately waits in that peer's queue.
    await wait(
      () =>
          s.directQueue?.running == false ||
          s.directQueue?.wait?.phase == 'queuedRemotely',
      'album done, paused or waiting in the peer queue',
      s: 240,
    );
    await idle(3);
    mark('album-end', _album(s));
  }, timeout: const Timeout(Duration(minutes: 15)));
}

Map<String, Object?> _album(SoulseekSession s) {
  final q = s.directQueue;
  return {
    'state': q?.state,
    'left': q?.remaining,
    'items': [
      for (final i in q?.items ?? const [])
        '${i.file.basename.substring(0, 2)}:${i.state}',
    ],
  };
}
