// iPhone Direct real-app trial: Android-style automatic Soulseek connection and
// repeated searches under connection pressure, in the normal app (startApp,
// the regular Search screen, the MaianDirect simulator slice) against the
// host fixture soulseek_ios/tests/SearchPressure/sim_fixture.sh: loopback
// Soulfind behind the relay, the resolver, groups of synthetic peers and the
// slow album peer. Synthetic account and peers only; nothing public.
//
// With an initially offline configured Direct account and no Start session:
// one submitted search logs in once and answers; three successive distinct
// searches (separate peer groups) answer; an album download keeps going and
// a Browse answers while a crowded search fills the connections; that
// crowded search reads as incomplete with Try again, and Try again answers;
// a query nobody shares reads as empty; Go offline holds until the next
// submitted search after the floor; an unavailable route is refused once,
// shown, and not retried; a second login elsewhere is not taken back by a
// search. The journal holds counts and codes only.
//
// Defines: FIXTURE_PORT (the relay; resolver +1; Soulfind +10), PEERS and
// CROWD as given to sim_fixture.sh, FD_HARD (this process's descriptor
// limit, as an iPhone app's; 0 leaves it).
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/main.dart' as app;
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:path_provider/path_provider.dart';

const port = int.fromEnvironment('FIXTURE_PORT', defaultValue: 44652);
const peers = int.fromEnvironment('PEERS', defaultValue: 160);
const crowd = String.fromEnvironment('CROWD', defaultValue: '220,30');
const fdHard = int.fromEnvironment('FD_HARD', defaultValue: 256);
const user = 'SimAuto39';
const pass = 'fixture-only';
const albumPeer = 'MaiAn_Exact_Peer';

final class _RLimit extends Struct {
  @Uint64()
  external int cur;
  @Uint64()
  external int max;
}

void setLimit(int hard) {
  final lib = DynamicLibrary.process();
  final set = lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<_RLimit>),
        int Function(int, Pointer<_RLimit>)
      >('setrlimit');
  final l = calloc<_RLimit>()
    ..ref.cur = hard
    ..ref.max = hard;
  try {
    if (set(8, l) != 0) throw StateError('setrlimit');
  } finally {
    calloc.free(l);
  }
}

/// Another client logging the same account in (straight to Soulfind).
Future<Socket> secondLogin() async {
  final s = await Socket.connect('127.0.0.1', port + 10);
  List<int> u32(int v) => [v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255];
  List<int> str(List<int> b) => [...u32(b.length), ...b];
  final u = utf8.encode(user), p = utf8.encode(pass);
  final body = [
    ...str(u),
    ...str(p),
    ...u32(170),
    ...str(utf8.encode(md5.convert([...u, ...p]).toString())),
    ...u32(20261211),
  ];
  s.add([...u32(4 + body.length), ...u32(1), ...body]);
  await s.flush();
  return s;
}

/// peers.py groups, in eighths of PEERS; the crowd after them.
(int, int) group(String query) {
  final c = [for (final v in crowd.split(',')) int.parse(v)];
  if (query.contains('crowded')) return (peers + c[0], peers + c[0] + c[1]);
  for (final (w, lo, hi) in const [
    ('alpha', 0, 4),
    ('beta', 4, 5),
    ('gamma', 5, 6),
    ('delta', 6, 7),
    ('epsilon', 7, 8),
  ]) {
    if (query.contains(w)) return (peers * lo ~/ 8, peers * hi ~/ 8);
  }
  return (0, peers);
}

// An imported synthetic album can trigger unrelated online metadata work.
// Restrict this test process's HTTP client to loopback as well.
class _FixtureHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (uri) {
      if (uri.host == 'localhost' ||
          InternetAddress.tryParse(uri.host)?.isLoopback == true) {
        return 'DIRECT';
      }
      throw const SocketException('Offline synthetic trial');
    };
    return client;
  }
}

void main() {
  HttpOverrides.global = _FixtureHttp();
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'automatic connection and repeated searches',
    (t) async {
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
          File(
            '${e2e.path}/auto.jsonl',
          ).writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
        } on FileSystemException {
          // The console line stands.
        }
      }

      if (fdHard > 0) setLimit(fdHard);
      final support = await getApplicationSupportDirectory();
      final control = File('${support.path}/Soulseek Queue/fixture-route');
      control.parent.createSync(recursive: true);
      if (control.existsSync()) control.deleteSync();
      final journal = File('${support.path}/data/link_journal.jsonl');
      final skip = journal.existsSync()
          ? journal.readAsLinesSync().where((l) => l.trim().isNotEmpty).length
          : 0;
      List<Map<String, Object?>> mine() => [
        for (final l in journal.readAsLinesSync().skip(skip))
          if (l.trim().isNotEmpty)
            if ((jsonDecode(l) as Map).cast<String, Object?>() case final e
                when '${e['kind']}'.startsWith('slsk.'))
              e,
      ];
      int count(String kind, [bool Function(Map<String, Object?>)? where]) =>
          mine()
              .where(
                (e) =>
                    e['kind'] == kind &&
                    (where?.call(e['data']! as Map<String, Object?>) ?? true),
              )
              .length;
      int logins() => count('slsk.phase', (d) => d['phase'] == 'online');

      await app.startApp(
        simulatorFixture: (host: '127.0.0.1', port: port),
        simulatorFixtureDns: (name: 'server.fixture.test', port: port + 1),
      );
      Future<void> wait(
        bool Function() ready,
        String why, {
        int seconds = 45,
      }) async {
        final end = DateTime.now().add(Duration(seconds: seconds));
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

      Future<void> sleep(int seconds) =>
          t.runAsync(() => Future<void>.delayed(Duration(seconds: seconds)));

      await wait(
        () => find.byType(app.MaiAnApp).evaluate().isNotEmpty,
        'app mounted',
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
      await s.iphoneAccount!.save(user, pass);
      if (s.iphoneMode != IPhoneSoulseekMode.direct) {
        await s.chooseIPhoneMode(IPhoneSoulseekMode.direct);
      }
      await label('Search');
      final ctrl = t
          .widget<SearchScreen>(find.byType(SearchScreen))
          .controller!;
      await ctrl.setSource('soulseek');
      await frames();
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      final field = find
          .descendant(
            of: find.byType(SearchScreen),
            matching: find.byType(TextField),
          )
          .first;

      /// Types [q] into the regular Search field and submits it with the
      /// keyboard's search action (real focus first). Waits unless [wait] is
      /// false.
      Future<void> type(String q) async {
        await t.tap(field);
        await frames();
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
      }

      Future<void> settled() => wait(
        () => !ctrl.soulseekSearching && !ctrl.remotePending,
        'search done',
        seconds: 60,
      );

      /// Answers by group: in the query's group, from elsewhere.
      Map<String, Object?> tally(String q) {
        final (lo, hi) = group(q);
        final users = {for (final m in ctrl.iphoneMatches) '${m['username']}'};
        var inGroup = 0, foreign = 0;
        for (final u in users) {
          if (u == albumPeer) continue;
          final i = int.tryParse(u.replaceFirst('ManyPeer', ''));
          if (i != null && i >= lo && i < hi) {
            inGroup++;
          } else {
            foreign++;
          }
        }
        return {
          'group': hi - lo,
          'answered': inGroup,
          'foreign': foreign,
          'failed': ctrl.remoteError != null,
          'incomplete': ctrl.soulseekIncomplete,
          'partial': ctrl.soulseekPartial,
          'logins': logins(),
        };
      }

      Future<Map<String, Object?>> search(String q) async {
        await type(q);
        await settled();
        await frames();
        final r = tally(q);
        mark('search', r);
        return r;
      }

      // 0. Configured, offline, and Search says it connects by itself.
      expect(s.phase, SoulseekPhase.offline);
      expect(ctrl.sourceStatus('soulseek'), (
        text: 'Connects when you search',
        ready: true,
      ));
      expect(find.text('Start session'), findsNothing);
      mark('ready', {'phase': s.phase.name, 'limit': fdHard});

      // 1. On-demand login: one submitted search, no Start session.
      final first = await search('interop alpha');
      expect(s.isConnected, isTrue);
      expect(first['answered'], greaterThan(0));
      expect(first['foreign'], 0);
      expect(logins(), 1, reason: 'one login');
      expect(count('slsk.connect.search'), 1);
      expect(find.textContaining('Étude'), findsWidgets);

      // 2. The album keeps going through everything below.
      final albumRow = ctrl.iphoneMatches.firstWhere(
        (m) =>
            m['username'] == albumPeer &&
            (m['slsk_file'] as SoulseekFile).filename.contains('#1'),
      );
      final added = await s.queueDirectSelection([
        (peer: albumPeer, file: albumRow['slsk_file']! as SoulseekFile),
      ]);
      expect(added, 1);
      mark('album', {'added': added});

      await wait(() => s.directQueue?.active != null, 'active transfer');
      await type('interop beta');
      await wait(
        () => ctrl.soulseekSearching && ctrl.iphoneMatches.isNotEmpty,
        'answers during album',
      );
      await frames();
      await t.tap(find.text('Stop'));
      await settled();
      await frames();
      final stopped = tally('interop beta');
      mark('album-stop', {...stopped, 'active': s.directQueue?.active != null});
      expect(stopped['foreign'], 0);
      expect(stopped['answered'], greaterThan(0));
      expect(ctrl.searchSummary?.line, contains('Search stopped'));
      expect(s.directQueue?.active, isNotNull);
      expect(find.text('Try again').hitTestable(), findsOneWidget);
      expect(count('slsk.search', (d) => d['reason'] == 'stop'), 1);

      // 3. Successive distinct searches, each its own group of peers.
      for (final q in ['interop beta', 'interop gamma', 'interop delta']) {
        final r = await search(q);
        expect(
          r['answered'],
          greaterThan((r['group']! as int) ~/ 2),
          reason: q,
        );
        expect(r['foreign'], 0, reason: q);
        expect(r['incomplete'], isFalse, reason: q);
      }
      expect(logins(), 1, reason: 'still the one login');

      // 4. A crowded search fills the connections; a Browse asked for
      // meanwhile still answers; the search reads as incomplete with Try
      // again (or partial, if a late peer slipped in), and the retry answers.
      await type('interop crowded');
      await sleep(1);
      final browseTarget =
          'ManyPeer${(peers * 4 ~/ 8).toString().padLeft(3, '0')}';
      final asked = DateTime.now();
      final browsed = await t.runAsync(
        () => s.chat
            .browse(browseTarget)
            .first
            .timeout(const Duration(seconds: 20)),
      );
      final browseMs = DateTime.now().difference(asked).inMilliseconds;
      mark('browse', {'files': browsed?.files.length, 'ms': browseMs});
      expect(browsed?.files, isNotEmpty);
      await settled();
      await frames();
      final crowded = tally('interop crowded');
      mark('crowded-first', crowded);
      expect(crowded['answered'], lessThan((crowded['group']! as int) ~/ 2));
      expect(
        crowded['incomplete'] == true || crowded['partial'] == true,
        isTrue,
        reason: 'turned-away replies are said, not "nobody shared"',
      );
      if (crowded['incomplete'] == true) {
        expect(find.textContaining('Replies were incomplete'), findsOneWidget);
        expect(find.textContaining('Save this search to check'), findsNothing);
        // Where the user sees it: the results at the top, the problem line
        // under the header, its action tapped in place.
        await t.fling(
          find.byType(CustomScrollView).first,
          const Offset(0, 800),
          2000,
        );
        await t.pumpAndSettle(const Duration(milliseconds: 100));
        final retry = find.text('Try again');
        expect(retry, findsOneWidget);
        expect(
          t.getRect(retry).top,
          greaterThan(t.getRect(find.byType(TextField).first).bottom),
          reason: 'Try again sits below the search field, not under it',
        );
        await t.tap(retry);
        await frames();
        // The retried search has started (it clears the problem line).
        await wait(() => ctrl.remoteError == null, 'retry started');
      } else {
        expect(find.textContaining('search again for more'), findsOneWidget);
        await type('interop crowded');
      }
      await settled();
      await frames();
      final retry = tally('interop crowded');
      mark('crowded-retry', retry);
      expect(retry['answered'], greaterThan((retry['group']! as int) ~/ 2));
      expect(retry['incomplete'], isFalse);

      // 5. A query nobody shares is empty, not busy.
      final empty = await search('zz nothing shares this');
      expect(empty['incomplete'], isFalse);
      expect(empty['partial'], isFalse);
      expect(ctrl.remoteError, isNull);
      expect(ctrl.searchSummary?.line, contains('No replies received'));
      expect(find.textContaining('Save this search to check'), findsOneWidget);
      expect(find.text('Try again').hitTestable(), findsOneWidget);

      // 6. The album finished without a pause or a retry.
      await wait(
        () => s.directQueue?.state == 'finished',
        'album finished',
        seconds: 150,
      );
      final items = s.directQueue!.items;
      mark('album-done', {
        'states': [for (final i in items) i.queueState],
      });
      expect(items.map((i) => i.queueState), everyElement('completed'));
      final searches = <Map<String, Object?>>[
        for (final e in mine())
          if (e['kind'] == 'slsk.search') e['data']! as Map<String, Object?>,
      ];
      expect(searches, isNotEmpty);
      expect(searches.last['phase'], 'written');
      expect(searches.last['responses'], 0);
      expect(searches.last['reason'], 'completed');
      expect(searches.first['phase'], 'written');
      expect((searches.first['window']! as Map)['peerOffers'], greaterThan(0));
      expect(
        (searches.first['window']! as Map)['pierceWritten'],
        greaterThan(0),
      );
      expect((searches.first['window']! as Map)['delivered'], greaterThan(0));
      expect(count('slsk.route'), 0, reason: 'no busy route episode');
      for (final data in searches) {
        expect(
          data.keys.where(
            (k) => !const {
              'mode',
              'visible',
              'responses',
              'users',
              'files',
              'chunks',
              'locked',
              'lateReclaimed',
              'refused',
              'routeRefused',
              'reclaimed',
              'peak',
              'live',
              'bound',
              'phase',
              'window',
              'outcome',
              'reason',
            }.contains(k),
          ),
          isEmpty,
        );
      }

      for (final data in searches) {
        expect(
          data['phase'],
          isIn(['pending', 'queued', 'writing', 'written', 'writeFailed']),
        );
        final window = data['window']! as Map;
        expect(window['overlap'], isA<bool>());
        expect(window.keys.toSet(), {
          'overlap',
          'serverFrames',
          'peerOffers',
          'invalidOffers',
          'preAdmissionFailed',
          'offerReuse',
          'connected',
          'connectFailed',
          'pierceWritten',
          'pierceFailed',
          'replyFrames',
          'repeatFrames',
          'decodeFailed',
          'unmatched',
          'filtered',
          'delivered',
        });
        for (final k in window.keys.where((k) => k != 'overlap')) {
          expect(window[k], isA<int>());
          expect(window[k], inInclusiveRange(0, 0x7fffffff));
        }
      }
      mark('journal-searches', searches);

      // 7. Go offline holds; the next submitted search after the floor
      // logs in once.
      if (!nav.mounted) fail('The session navigator was disposed');
      unawaited(showSoulseekSheet(nav.overlay!.context, s));
      await frames();
      await label('Go offline');
      await t.binding.handlePopRoute();
      await frames();
      await wait(() => s.phase == SoulseekPhase.offline, 'went offline');
      final before = logins();
      await search('interop epsilon');
      expect(s.isConnected, isFalse);
      expect(ctrl.remoteBlock, SoulseekBlock.cooldown);
      expect(ctrl.remoteError, contains('Try again in'));
      await sleep(10);
      expect(logins(), before, reason: 'nothing signs in by itself');
      await sleep(22);
      final back = await search('interop epsilon');
      expect(logins(), before + 1, reason: 'one login');
      expect(back['answered'], greaterThan(0));

      // 8. The route becomes unavailable: the session ends at once; after
      // the floor a submitted search is refused once and nothing retries.
      control.writeAsStringSync('lost', flush: true);
      await wait(() => s.phase == SoulseekPhase.offline, 'route lost');
      await sleep(31);
      final failed = count('slsk.connect.failed');
      await search('interop beta');
      expect(s.isConnected, isFalse);
      expect(ctrl.remoteBlock, SoulseekBlock.noVpn);
      expect(find.textContaining('VPN'), findsWidgets);
      await sleep(10);
      expect(count('slsk.connect.failed'), failed + 1, reason: 'no loop');
      control.deleteSync();
      // The refused attempt starts the floor too; the first search after
      // it logs in over the restored route.
      await sleep(31);
      final route = await search('interop beta');
      mark('route-back', route);
      expect(s.isConnected, isTrue);

      // 9. A second login elsewhere: a search does not take the account back.
      final other = await t.runAsync(secondLogin);
      await wait(() => s.phase == SoulseekPhase.offline, 'kicked');
      expect(s.kicked, isTrue);
      await sleep(31);
      final kickedLogins = logins();
      await search('interop gamma');
      expect(s.isConnected, isFalse);
      expect(ctrl.remoteBlock, SoulseekBlock.kicked);
      expect(find.text('Open Soulseek'), findsOneWidget);
      await sleep(5);
      expect(logins(), kickedLogins, reason: 'no automatic takeover');
      other!.destroy();

      // The journal holds counts and codes only.
      final text = jsonEncode([for (final e in mine()) e['data']]);
      for (final secret in [
        user,
        pass,
        'ManyPeer',
        albumPeer,
        'interop',
        'Étude',
      ]) {
        expect(text, isNot(contains(secret)), reason: secret);
      }
      mark('PASS', {'logins': logins(), 'searches': searches.length});
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
