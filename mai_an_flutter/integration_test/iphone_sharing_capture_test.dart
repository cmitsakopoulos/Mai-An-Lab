// Simulator captures of iPhone Sharing with synthetic files and a scripted
// Direct engine (no network, no account). Each capture is written as a PNG
// to SHARING_CAPTURE_DIR on the host (the simulator shares its filesystem).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing_page.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import '../test/iphone_sharing_test.dart' show ShareEngine, World, put;
import '../test/support/fake_soulseek_platform.dart';

const _out = String.fromEnvironment(
  'SHARING_CAPTURE_DIR',
  defaultValue: '/tmp/maian-sharing-capture',
);
final _scale = double.parse(
  const String.fromEnvironment('SHARING_TEXT_SCALE', defaultValue: '1'),
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final boundary = GlobalKey();

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    final bytes = await binding.takeScreenshot(name);
    final dir = Directory(_out)..createSync(recursive: true);
    File('${dir.path}/$name.png').writeAsBytesSync(bytes);
    debugPrint('SHARINGCAP:$name');
  }

  final hostState =
      ValueNotifier<({Widget child, Brightness brightness, double dock})>((
        child: const Scaffold(),
        brightness: Brightness.dark,
        dock: 0,
      ));
  var hostMounted = false;

  Future<void> host(
    WidgetTester tester,
    Widget child, {
    Brightness brightness = Brightness.dark,
    double dock = 0,
  }) async {
    hostState.value = (child: child, brightness: brightness, dock: dock);
    if (!hostMounted) {
      hostMounted = true;
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: ValueListenableBuilder(
            valueListenable: hostState,
            builder: (context, s, _) => MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: Tokens.theme(brightness: s.brightness),
              builder: (context, page) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(_scale)),
                child: ShellInsets(bottom: s.dock, child: page!),
              ),
              home: s.child,
            ),
          ),
        ),
      );
    }
    await tester.pumpAndSettle();
  }

  Future<void> reveal(
    WidgetTester tester,
    Finder target,
    Finder scrollable, {
    double delta = 180,
    double alignment = 0.2,
  }) async {
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(target, delta, scrollable: scrollable);
    }
    await tester.runAsync(
      () => Scrollable.ensureVisible(
        tester.element(target),
        alignment: alignment,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> waitLoaded(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty &&
          find.text('Checking library…').evaluate().isEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle();
  }

  testWidgets('sharing captures', (tester) async {
    final w = await tester.runAsync(World.make);
    final engine = ShareEngine();
    final phone = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
      engineFor: (_) => null,
      initialIPhoneMode: IPhoneSoulseekMode.direct,
      iphoneAccount: const _SyntheticAccount(),
      iphoneDirectEngine: () => engine,
    );
    final s = await tester.runAsync(() async {
      // Generated audio-shaped files only; names are invented.
      final share = '${w!.docs.path}/Soulseek Share/Synthetic Artist';
      put('$share/Generated Album/01 - Alpha Tone.flac', 23 * 1024 * 1024);
      put('$share/Generated Album/02 - Beta Tone.flac', 21 * 1024 * 1024);
      put('$share/Generated Album/03 - Gamma Tone.flac', 25 * 1024 * 1024);
      put('$share/Generated Album/cover.jpg', 90 * 1024);
      final s = await w.sharing();
      await s.rescan();
      return s;
    });
    s!.attach(phone);
    s.pickFolder = (_) async => null;
    Widget page({Key? key}) =>
        IPhoneSharingPage(key: key, sharing: s, pickFolder: (_) async => null);
    final suffix = _scale > 1 ? '-largetext' : '';

    // 1. Ready, offline.
    await host(tester, page());
    await shot(tester, '01-offline-ready-dark$suffix');
    await host(tester, page(key: UniqueKey()), brightness: Brightness.light);
    await shot(tester, '02-offline-ready-light$suffix');

    // 2. Online with uploads and history (scrolled to uploads & history in both themes).
    await tester.runAsync(() => phone.goOnline(explicitStart: true));
    await tester.runAsync(() => s.rescan());
    const mb = 1024 * 1024;
    engine.upload(
      3,
      'completed',
      bytes: 23 * mb,
      size: 23 * mb,
      name: '01 - Alpha Tone.flac',
    );
    engine.upload(
      4,
      'cancelled',
      bytes: 6 * mb,
      size: 21 * mb,
      reason: 'revoked',
      name: '04 - Removed Tone.flac',
    );
    engine.upload(
      5,
      'cancelled',
      bytes: 2 * mb,
      size: 25 * mb,
      name: '03 - Gamma Tone.flac',
    );
    engine.upload(
      1,
      'transferring',
      bytes: 9 * mb,
      size: 21 * mb,
      name: '02 - Beta Tone.flac',
    );
    engine.upload(7, 'queued', size: 25 * mb, name: '03 - Gamma Tone.flac');
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    await host(tester, page(key: UniqueKey()));
    await shot(tester, '03-available-dark$suffix');
    await reveal(
      tester,
      find.text('Uploads now'),
      find.byType(Scrollable).first,
      alignment: 0.12,
    );
    await shot(tester, '04-uploads-dark$suffix');
    await reveal(
      tester,
      find.text('Recent uploads'),
      find.byType(Scrollable).first,
      alignment: 0.12,
    );
    await shot(tester, '04c-history-dark$suffix');

    await host(tester, page(key: UniqueKey()), brightness: Brightness.light);
    await reveal(
      tester,
      find.text('Uploads now'),
      find.byType(Scrollable).first,
      alignment: 0.12,
    );
    await shot(tester, '04b-uploads-light$suffix');
    await reveal(
      tester,
      find.text('Recent uploads'),
      find.byType(Scrollable).first,
      alignment: 0.12,
    );
    await shot(tester, '04d-history-light$suffix');

    await host(
      tester,
      page(key: UniqueKey()),
      brightness: Brightness.light,
      dock: 162,
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -4000));
    await shot(tester, '05-bottom-with-dock-clearance-light$suffix');

    // 3. The Soulseek sheet's entry.
    await host(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => showSoulseekSheet(context, phone),
              child: const Text('Open Soulseek'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open Soulseek'));
    await tester.pumpAndSettle();
    await reveal(
      tester,
      find.text('Sharing'),
      find.byType(Scrollable).last,
      delta: 120,
      alignment: 0.5,
    );
    await shot(tester, '06-soulseek-sheet-entry-dark$suffix');
    Navigator.of(tester.element(find.text('Sharing'))).pop();
    await tester.pumpAndSettle();

    // 4. Library opt-in preview: conservative default, local unknown-origin
    //    review, wrapped folders and consent controls in BOTH themes.
    await tester.runAsync(() async {
      w!.lib('Synthetic Artist/Generated Album/01 - Alpha Tone.flac', 9 << 20);
      w.lib('Synthetic Artist/Generated Album/02 - Beta Tone.flac', 8 << 20);
      w.lib('Fixture Ensemble/Test Suite/01 - Sine.flac', 11 << 20);
      w.lib('Soulseek/peer/Downloaded/01 - Dl.flac', 7 << 20);
      w.lib('Fixture Ensemble/Test Suite/notes.txt', 100);
    });

    // Light theme pass for consent folders, local songs list and controls.
    await host(tester, page(key: UniqueKey()), brightness: Brightness.light);
    await reveal(
      tester,
      find.text('Library music'),
      find.byType(Scrollable).first,
      alignment: 0.5,
    );
    await tester.tap(find.text('Library music'));
    await tester.pump();
    await waitLoaded(tester);
    await reveal(
      tester,
      find.text('See 3 songs with unknown origin'),
      find.byType(Scrollable).last,
      alignment: 0.5,
    );
    await tester.tap(find.text('See 3 songs with unknown origin'));
    await tester.pumpAndSettle();
    await shot(tester, '07c-unknown-origin-songs-light$suffix');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await reveal(
      tester,
      find.text('Also share existing music with unknown origin'),
      find.byType(Scrollable).last,
      delta: -180,
      alignment: 0.4,
    );
    await tester.tap(
      find.text('Also share existing music with unknown origin'),
    );
    await tester.pump();
    await waitLoaded(tester);
    await reveal(
      tester,
      find.text('Share your library?'),
      find.byType(Scrollable).last,
      delta: -200,
      alignment: 0.0,
    );
    await shot(tester, '07e-library-consent-folders-light$suffix');
    await reveal(
      tester,
      find.text('I have the right to share this music'),
      find.byType(Scrollable).last,
      alignment: 0.5,
    );
    await tester.tap(find.text('I have the right to share this music'));
    await tester.pumpAndSettle();
    await reveal(
      tester,
      find.text('Cancel'),
      find.byType(Scrollable).last,
      alignment: 1.0,
    );
    await shot(tester, '08b-library-consent-controls-light$suffix');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    // Dark theme pass + confirmation.
    await host(tester, page(key: UniqueKey()));
    await reveal(
      tester,
      find.text('Library music'),
      find.byType(Scrollable).first,
      alignment: 0.5,
    );
    await tester.tap(find.text('Library music'));
    await tester.pump();
    await waitLoaded(tester);
    await shot(tester, '07-library-consent-default-dark$suffix');

    await reveal(
      tester,
      find.text('See 3 songs with unknown origin'),
      find.byType(Scrollable).last,
      alignment: 0.5,
    );
    await tester.tap(find.text('See 3 songs with unknown origin'));
    await tester.pumpAndSettle();
    await shot(tester, '07b-unknown-origin-songs-dark$suffix');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    await reveal(
      tester,
      find.text('Also share existing music with unknown origin'),
      find.byType(Scrollable).last,
      delta: -180,
      alignment: 0.4,
    );
    await tester.tap(
      find.text('Also share existing music with unknown origin'),
    );
    await tester.pump();
    await waitLoaded(tester);
    await reveal(
      tester,
      find.text('Share your library?'),
      find.byType(Scrollable).last,
      delta: -200,
      alignment: 0.0,
    );
    await shot(tester, '07d-library-consent-folders-dark$suffix');

    await reveal(
      tester,
      find.text('I have the right to share this music'),
      find.byType(Scrollable).last,
      alignment: 0.5,
    );
    await tester.tap(find.text('I have the right to share this music'));
    await tester.pumpAndSettle();
    await reveal(
      tester,
      find.text('Cancel'),
      find.byType(Scrollable).last,
      alignment: 1.0,
    );
    await shot(tester, '08-library-consent-controls-dark$suffix');

    final confirm = find.textContaining(RegExp(r'^Share \d'));
    await reveal(tester, confirm, find.byType(Scrollable).last, alignment: 0.5);
    await tester.tap(confirm);
    await tester.pump();
    await waitLoaded(tester);
    await shot(tester, '09-library-sharing-dark$suffix');

    // 5. Fail closed: another account.
    w!.account = 'another-account';
    await tester.runAsync(s.rescan);
    await tester.pumpAndSettle();
    await shot(tester, '10-review-hold-dark$suffix');

    // 6. Stop sharing.
    w.account = 'synthetic-user';
    await tester.runAsync(s.stopSharing);
    await host(tester, page(key: UniqueKey()), brightness: Brightness.light);
    await shot(tester, '11-not-sharing-light$suffix');

    // Unmount the page while keeping MaterialApp mounted so simulator
    // semantics stay consistent before the session goes away.
    await host(tester, const Scaffold());
    await tester.runAsync(() async {
      await phone.goOffline(OfflineReason.user);
      phone.dispose();
      await w.tmp.delete(recursive: true);
    });
  });
}

class _SyntheticAccount extends IPhoneSoulseekAccount {
  const _SyntheticAccount();
  @override
  Future<({String username, String password})?> read() async =>
      (username: 'synthetic-user', password: 'synthetic');
}
