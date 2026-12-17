// Build 35/36 "connects, then drops before I can search": the normal app
// (startApp, SceneDelegate lifecycle, MaianDirect simulator slice) on one
// disposable simulator against a loopback Soulfind, a one-name resolver and
// an independent Nicotine+-codec peer. Synthetic account only.
//
// E2E_PHASE=a: Start session from the session sheet, dismiss it, settle,
// real keyboard focus on regular Search, submit, verify the peer's answer;
// then route revocation (lo0 removed, then traffic off the tunnel), a real
// second login of the same fixture account and a genuine background event
// (the host opens Settings when Documents/e2e/need-background appears).
// E2E_PHASE=b (after a relaunch): the on-disk journal still holds phase a's
// session events in order, says which cause each end was, and holds nothing
// private.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/main.dart' as app;
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:path_provider/path_provider.dart';

const phase = String.fromEnvironment('E2E_PHASE', defaultValue: 'a');
const port = int.fromEnvironment('FIXTURE_PORT', defaultValue: 40652);
const user = 'SimJournal36';
const pass = 'fixture-only';
const query = 'interop Étude';

Future<File> journalFile() async {
  final support = await getApplicationSupportDirectory();
  return File('${support.path}/data/link_journal.jsonl');
}

List<Map<String, Object?>> readJournal(File f) => [
  for (final l in f.readAsLinesSync())
    if (l.trim().isNotEmpty) (jsonDecode(l) as Map).cast<String, Object?>(),
];

/// What the second Soulseek client sends to log the same account in.
Future<Socket> secondLogin() async {
  final s = await Socket.connect('127.0.0.1', port);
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('session ends are journaled by cause ($phase)', (t) async {
    final journal = await journalFile();
    final before = journal.existsSync() ? readJournal(journal) : const <Map<String, Object?>>[];
    final startSeq = before.isEmpty ? 0 : before.last['seq'] as int;
    final docs = await getApplicationDocumentsDirectory();
    final e2e = Directory('${docs.path}/e2e')..createSync(recursive: true);
    void mark(String step, [Object? v]) {
      debugPrint('E2E ${DateTime.now().toIso8601String()} $step ${v ?? ''}');
      File('${e2e.path}/steps.jsonl').writeAsStringSync(
        '${jsonEncode({'at': DateTime.now().toIso8601String(), 'step': step, 'v': v})}\n',
        mode: FileMode.append,
        flush: true,
      );
    }

    if (phase == 'b') {
      // Relaunched: before startApp adds anything, phase a's file is there.
      final a = readJournal(journal);
      final slsk = [
        for (final e in a)
          if ('${e['kind']}'.startsWith('slsk.')) e,
      ];
      final offs = [
        for (final e in slsk)
          if (e['kind'] == 'slsk.offline') e['data'] as Map,
      ];
      mark('relaunch-read', {
        'lines': a.length,
        'slsk': slsk.length,
        'offline': [
          for (final o in offs)
            {
              'reason': o['reason'],
              'engine': o['engine'],
              'code': o['code'],
              'visible': o['visible'],
            },
        ],
      });
      expect(
        offs.map((o) => (o['reason'], o['engine'], o['code'], o['visible'])),
        containsAllInOrder([
          ('vpnLost', 'network', 'vpnLost', true),
          ('vpnLost', 'network', 'vpnUnverified', true),
          ('kicked', 'kicked', null, true),
          ('appClosed', null, null, false),
        ]),
      );
      final seqs = [for (final e in a) e['seq'] as int];
      expect(seqs, orderedEquals([...seqs]..sort()));
      final text = jsonEncode(slsk);
      for (final secret in [
        user,
        pass,
        'JournalPeer',
        'interop',
        'Étude',
        '.flac',
        '127.0.0.1',
        'Originals',
      ]) {
        expect(text, isNot(contains(secret)), reason: secret);
      }
      await app.startApp(
        simulatorFixture: (host: '127.0.0.1', port: port),
        simulatorFixtureDns: (name: 'server.fixture.test', port: port + 1),
      );
      await t.pump(const Duration(seconds: 2));
      final after = readJournal(journal);
      final start = after.lastWhere((e) => e['kind'] == 'app.start');
      expect(start['seq'] as int, greaterThan(startSeq));
      mark('relaunch-ok', {'appStartSeq': start['seq'], 'lastSeqBefore': startSeq});
      return;
    }

    // ── Phase a ─────────────────────────────────────────────────────────
    final support = await getApplicationSupportDirectory();
    final control = File('${support.path}/Soulseek Queue/fixture-route');
    control.parent.createSync(recursive: true);
    if (control.existsSync()) control.deleteSync();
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
    // Normal navigation to the Search tab.
    await label('Search');
    final ctrl = t.widget<SearchScreen>(find.byType(SearchScreen)).controller!;
    await ctrl.setSource('soulseek');
    await frames();
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);

    List<Map<String, Object?>> mine() => [
      for (final e in readJournal(journal))
        if ((e['seq'] as int) > startSeq && '${e['kind']}'.startsWith('slsk.'))
          e,
    ];
    Map<String, Object?> lastOff() =>
        mine().lastWhere((e) => e['kind'] == 'slsk.offline')['data']! as Map<String, Object?>;
    int offCount() => mine().where((e) => e['kind'] == 'slsk.offline').length;

    /// The session sheet's Start session, then the sheet is dismissed.
    Future<void> startSession() async {
      unawaited(showSoulseekSheet(nav.overlay!.context, s));
      await frames();
      await label('Start session');
      await wait(() => s.isConnected, 'online', seconds: 60);
      await t.binding.handlePopRoute();
      await frames();
      mark('online', s.statusLine);
    }

    final field = find
        .descendant(of: find.byType(SearchScreen), matching: find.byType(TextField))
        .first;

    /// Real focus first (the system keyboard is asked for and hidden), then
    /// the test keyboard types and submits.
    Future<bool> submit(String q) async {
      await t.tap(field);
      await frames();
      await t.pump(const Duration(seconds: 2));
      FocusManager.instance.primaryFocus?.unfocus();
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
      await wait(
        () => !ctrl.soulseekSearching && !ctrl.remotePending,
        'search done',
        seconds: 40,
      );
      final hits = ctrl.iphoneMatches
          .where((m) => '$m'.contains('Étude'))
          .length;
      mark('search', {'online': s.isConnected, 'hits': hits});
      return hits > 0;
    }

    Future<void> afterFloor() async {
      // Production reconnect floor between logins.
      await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 31)));
    }

    // 1. Start, settle with the sheet dismissed, then a foreground search.
    await startSession();
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 12)));
    await frames();
    expect(s.isConnected, isTrue, reason: 'still online after settling');
    expect(await submit(query), isTrue, reason: 'peer answer shown');
    expect(s.isConnected, isTrue, reason: 'a foreground search keeps it');
    expect(offCount(), 0, reason: 'no leave-policy end in the foreground');
    final online = mine();
    expect(
      online.map((e) => (e['data'] as Map)['phase']).whereType<String>(),
      containsAllInOrder(['connecting', 'online']),
    );

    // 2. Route revocation: the tunnel (lo0) disappears.
    control.writeAsStringSync('lost', flush: true);
    await wait(() => s.phase == SoulseekPhase.offline, 'route lost');
    control.deleteSync();
    expect(s.kicked, isFalse);
    expect(lastOff(), containsPair('code', 'vpnLost'));
    expect(await submit(query), isFalse, reason: 'offline: no Soulseek answer');
    mark('route-lost', {'note': s.note, 'off': lastOff()});

    // 3. Route revocation: traffic leaves the tunnel.
    await afterFloor();
    await startSession();
    expect(await submit(query), isTrue);
    control.writeAsStringSync('wifi', flush: true);
    await wait(() => s.phase == SoulseekPhase.offline, 'route unverified');
    control.deleteSync();
    expect(lastOff(), containsPair('code', 'vpnUnverified'));
    mark('route-unverified', {'note': s.note, 'off': lastOff()});

    // 4. A real second login of the same fixture account.
    await afterFloor();
    await startSession();
    final other = await t.runAsync(secondLogin);
    await wait(() => s.phase == SoulseekPhase.offline, 'kicked');
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 3)));
    other!.destroy();
    expect(s.kicked, isTrue);
    expect(lastOff(), containsPair('reason', 'kicked'));
    mark('kicked', {'note': s.note, 'off': lastOff()});
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 8)));
    expect(s.phase, SoulseekPhase.offline, reason: 'no login by itself');

    // 5. A genuine background event: the host opens Settings, then us.
    await afterFloor();
    await startSession();
    expect(await submit(query), isTrue);
    final need = File('${e2e.path}/need-background')..writeAsStringSync('1');
    await wait(
      () => s.phase == SoulseekPhase.offline,
      'left the app',
      seconds: 90,
    );
    await wait(() => s.appVisible, 'back in the app', seconds: 90);
    if (need.existsSync()) need.deleteSync();
    expect(lastOff()['reason'], 'appClosed');
    expect(lastOff()['visible'], isFalse);
    mark('left-app', {'note': s.note, 'off': lastOff()});

    // The order of ends, as the file on disk has them.
    final offs = [
      for (final e in mine())
        if (e['kind'] == 'slsk.offline') (e['data'] as Map)['reason'],
    ];
    mark('journal', {'offline': offs, 'events': mine().length});
    expect(offs, ['vpnLost', 'vpnLost', 'kicked', 'appClosed']);
  }, timeout: const Timeout(Duration(minutes: 12)));
}
