// Build 36 handset: a Direct session verified at 22:55:18 was ended 15.7 s
// later by one route sample ("no route to the internet"), then both retries
// met the 30 s login floor. This drives the normal app with the native
// engine and the simulator route fixture (lo0 as the tunnel, bound DNS):
// short route gaps that recover must keep the session; a persistent gap,
// the tunnel leaving, the route moving off it and a real second login must
// still end it; the first retry after the floor re-verifies and searches.
// Synthetic account and peer only.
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

const port = 40652;
const user = 'SimRoute36';
const pass = 'fixture-only';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('route gaps, real losses and the first retry', (t) async {
    final docs = await getApplicationDocumentsDirectory();
    final e2e = Directory('${docs.path}/e2e')..createSync(recursive: true);
    void mark(String step, [Object? v]) {
      final line = jsonEncode({
        't': DateTime.now().millisecondsSinceEpoch / 1000,
        'step': step,
        'v': v,
      });
      debugPrint('E2E $line');
      File('${e2e.path}/steps.jsonl')
          .writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    }

    final support = await getApplicationSupportDirectory();
    final control = File('${support.path}/Soulseek Queue/fixture-route')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('');
    final journal = File('${support.path}/data/link_journal.jsonl');
    final startSeq = journal.existsSync()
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
    await s.iphoneAccount!.save(user, pass);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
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

    List<Map<String, Object?>> mine() => [
      for (final l in journal.readAsLinesSync().skip(startSeq))
        if (l.trim().isNotEmpty)
          if ((jsonDecode(l) as Map).cast<String, Object?>() case final e
              when '${e['kind']}'.startsWith('slsk.'))
            e,
    ];
    int offs() => mine().where((e) => e['kind'] == 'slsk.offline').length;
    Map<String, Object?> lastOff() => mine()
        .lastWhere((e) => e['kind'] == 'slsk.offline')['data']! as Map<String, Object?>;

    /// The session sheet's Start session; true when it went online.
    Future<SoulseekBlockedException?> startSession() async {
      unawaited(showSoulseekSheet(nav.overlay!.context, s));
      await frames();
      SoulseekBlockedException? blocked;
      final before = mine().length;
      await label('Start session');
      await wait(
        () =>
            s.isConnected ||
            mine().skip(before).any((e) => e['kind'] == 'slsk.connect.failed'),
        'online or refused',
      );
      if (!s.isConnected) {
        final f = mine().skip(before).lastWhere(
          (e) => e['kind'] == 'slsk.connect.failed',
        );
        blocked = SoulseekBlockedException(
          SoulseekBlock.values.byName('${(f['data'] as Map)['block']}'),
          s.note ?? '',
        );
      }
      await t.binding.handlePopRoute();
      await frames();
      return blocked;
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

    Future<void> gap(String mode, int samples) async =>
        control.writeAsStringSync('$mode-samples:$samples', flush: true);

    // 1. Online and searching.
    expect(await startSession(), isNull);
    expect(await submit('interop Étude'), greaterThan(0));
    mark('online-search', {'hits': ctrl.iphoneMatches.length});

    // 2. Two samples with no route, then the route is back: kept.
    await gap('noroute', 2);
    await idle(6);
    expect(s.isConnected, isTrue, reason: 'a 2-sample no-route gap is kept');
    expect(offs(), 0);
    expect(await submit('interop Étude'), greaterThan(0));
    mark('noroute-2-kept', {'online': s.isConnected});

    // 3. Two samples whose source the interface list doesn't show: kept.
    await gap('unowned', 2);
    await idle(6);
    expect(s.isConnected, isTrue, reason: 'a 2-sample unlisted-source gap');
    expect(offs(), 0);
    expect(await submit('interop Étude'), greaterThan(0));
    mark('unowned-2-kept', {'online': s.isConnected});

    // 4. A gap that persists: ended, with what is known.
    final t0 = DateTime.now();
    await gap('noroute', 1000);
    await wait(() => s.phase == SoulseekPhase.offline, 'persistent gap ends');
    final off = lastOff();
    mark('noroute-persistent', {
      'afterMs': DateTime.now().difference(t0).inMilliseconds,
      'off': off,
    });
    expect(off['code'], 'vpnUnverified');
    expect(
      '${off['engineMessage']}',
      'Mai-An could not verify the VPN route to Soulseek. Check that your '
          'VPN is connected, then start the session again.',
    );
    expect((off['check'] as Map)['cause'], 'noSource');
    expect((off['check'] as Map)['samples'], 4);
    expect(s.note, contains('could not verify the VPN route to Soulseek'));
    control.writeAsStringSync('', flush: true);

    // 5. Retry at once: the 30 s login floor, before any network work.
    final early = await startSession();
    expect(early?.block, SoulseekBlock.cooldown);
    mark('retry-early', {'block': early?.block.name, 'note': s.note});

    // 6. First retry after the floor: route verified again, login, Search.
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 31)));
    expect(await startSession(), isNull);
    expect(await submit('interop Étude'), greaterThan(0));
    mark('retry-after-floor', {'online': s.isConnected});

    // 7. Negatives: real ends still end at once.
    control.writeAsStringSync('wifi', flush: true);
    final t1 = DateTime.now();
    await wait(() => s.phase == SoulseekPhase.offline, 'route off tunnel');
    mark('wifi', {
      'afterMs': DateTime.now().difference(t1).inMilliseconds,
      'off': lastOff(),
    });
    expect(lastOff()['code'], 'vpnUnverified');
    expect(((lastOff()['check'] as Map?) ?? const {})['samples'], 1);
    control.writeAsStringSync('', flush: true);
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 31)));
    expect(await startSession(), isNull);
    control.writeAsStringSync('lost', flush: true);
    await wait(() => s.phase == SoulseekPhase.offline, 'tunnel gone');
    mark('lost', {'off': lastOff()});
    expect(lastOff()['code'], 'vpnLost');
    expect('${lastOff()['engineMessage']}', isNot(contains('album')));
    control.writeAsStringSync('', flush: true);
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 31)));
    expect(await startSession(), isNull);
    final other = await t.runAsync(secondLogin);
    await wait(() => s.phase == SoulseekPhase.offline, 'kicked');
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    other!.destroy();
    expect(s.kicked, isTrue);
    mark('kicked', {'off': lastOff()});
    await idle(6);
    expect(s.phase, SoulseekPhase.offline, reason: 'no login by itself');
    mark('done', {
      'offline': [
        for (final e in mine())
          if (e['kind'] == 'slsk.offline')
            '${(e['data'] as Map)['reason']}/${(e['data'] as Map)['code']}',
      ],
    });
  }, timeout: const Timeout(Duration(minutes: 15)));
}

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
