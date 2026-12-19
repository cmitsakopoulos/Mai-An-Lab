import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/main.dart' as app;
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'paired iPhone imports the local test tone and plays its indexed Music copy',
    (tester) async {
      const combined = bool.fromEnvironment('LAB_COMBINED_FIXTURE');
      const host = String.fromEnvironment(
        'MAIAN_SOULFIND_HOST',
        defaultValue: '127.0.0.1',
      );
      await app.startApp(
        simulatorFixture: combined ? (host: host, port: 32642) : null,
      );
      Future<void> wait(bool Function() condition, String reason) async {
        final deadline = DateTime.now().add(const Duration(seconds: 60));
        while (!condition() && DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 200));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(condition(), isTrue, reason: reason);
      }

      await wait(
        () => find.byType(app.MaiAnApp).evaluate().isNotEmpty,
        'app mounted',
      );
      final deps = tester
          .widget<app.MaiAnApp>(find.byType(app.MaiAnApp))
          .settings;
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      final session = deps.iphoneSoulseek!;

      Future<void> tap(String label) async {
        await wait(() => find.text(label).evaluate().isNotEmpty, label);
        await tester.pumpAndSettle();
        final target = find.text(label).last;
        await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
        await tester.pumpAndSettle();
        await tester.tap(target.hitTestable());
        await tester.pump();
      }

      await tester.pumpAndSettle();
      if (find.text('GET STARTED').evaluate().isNotEmpty) {
        await tap('GET STARTED');
        await tap('CONTINUE');
        await tap(combined ? 'On this iPhone' : 'Via Mac Companion');
        await tap('CONTINUE');
        await tap('ENTER MAI-AN LAB');
        await wait(
          () => find.text('ENTER MAI-AN LAB').evaluate().isEmpty,
          'onboarding saved',
        );
      }
      if (!nav.mounted) throw StateError('App navigator unavailable');
      final context = nav.overlay!.context;
      if (!context.mounted) throw StateError('App overlay unavailable');
      if (combined) {
        unawaited(openSettings(context, deps, initial: SettingsPage.account));
        await tester.pumpAndSettle();
        final open = find.text('Open Soulseek session');
        if (open.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            open,
            300,
            scrollable: find
                .descendant(
                  of: find.byType(SettingsScreen),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
        }
        await tap('Open Soulseek session');
      } else {
        unawaited(showSoulseekSheet(context, session));
      }
      await tester.pumpAndSettle();
      if (combined) {
        await session.iphoneAccount!.save('direct_combined', 'fixture-only');
        expect(
          await deps.config.update({
            'soulseek': {'enabled': true, 'listen_port': 32644},
          }),
          isTrue,
        );
        await tap('On this iPhone');
        expect(
          find.textContaining('Peers may see the public IP').last,
          findsOneWidget,
        );
        expect(session.phase, SoulseekPhase.offline);
        await tap('Start session');
        await wait(() => session.isConnected, 'direct login: ${session.note}');
        final hits = await (await session.search(
          'Direct fixture tagged',
        )).toList();
        final hit = hits.firstWhere((r) => r.username == 'direct_tagged');
        final file = hit.files.firstWhere(
          (f) => f.basename == 'Direct fixture tagged.flac',
        );
        await session.download(hit.username, file);
        await wait(
          () =>
              session.transfers.any((t) => t.state == TransferState.completed),
          'direct transfer',
        );
        final received = File(session.transfers.first.localPath!);
        expect(
          sha256.convert(await received.readAsBytes()).toString(),
          'd93a3938e2d2d5df14e9fc96c44945471315728174e0d0922117b375615b4ad4',
        );
        debugPrint(
          'Combined fixture: direct login, search and checksum passed.',
        );
      }
      await tap('Via Mac Companion');
      await wait(
        () =>
            session.iphoneMode == IPhoneSoulseekMode.companion &&
            session.phase == SoulseekPhase.offline,
        'previous route disconnected',
      );
      const retryProof = bool.fromEnvironment('LAB_PAIRING_RETRY');
      if (retryProof) {
        expect(companionLabHost, '127.0.0.1');
        final isolated = CompanionLabPairing(
          companionLabHost,
          base64Decode(companionLabCertificate),
        );
        await isolated.forget();
        isolated.dispose();
      }
      await tap('Open Mac Companion');
      await wait(
        () =>
            find.text('Companion PIN').evaluate().isNotEmpty ||
            find.text('Start Mac session').evaluate().isNotEmpty,
        'pair form',
      );
      if (find.text('Companion PIN').evaluate().isNotEmpty) {
        final pinField = find.widgetWithText(TextField, 'Companion PIN');
        const pin = String.fromEnvironment('LAB_TEST_PIN');
        expect(pin.length, 4);
        await tester.pumpAndSettle();
        if (retryProof) {
          await tester.enterText(pinField, '0000');
          await tap('Pair iPhone');
          await wait(
            () => find.textContaining('Code rejected.').evaluate().isNotEmpty,
            'actionable rejection',
          );
          debugPrint('Isolated preview: rejected-code screen ready');
          if (const bool.fromEnvironment('LAB_SCREENSHOT')) {
            await Future<void>.delayed(const Duration(seconds: 6));
          }
        }
        await tester.ensureVisible(pinField);
        await tester.tap(pinField);
        await tester.pumpAndSettle();
        await tester.enterText(pinField, pin);
        await tester.pump();
        expect(
          tester.widget<TextField>(pinField).controller!.text == pin,
          isTrue,
          reason: 'replacement code reached the PIN control',
        );
        await tap('Pair iPhone');
        await wait(
          () =>
              find.text('Start Mac session').evaluate().isNotEmpty ||
              find.textContaining('Code rejected.').evaluate().isNotEmpty,
          'server answered pairing',
        );
        expect(
          find.textContaining('Code rejected.'),
          findsNothing,
          reason: 'server accepted the current isolated code',
        );
      }
      await tap('Start Mac session');
      await wait(
        () => find.text('Search the test share').evaluate().isNotEmpty,
        'logged in',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Search the test share'),
        'Companion tone',
      );
      await tap('Search');
      await wait(
        () => find.text('1 file').evaluate().isNotEmpty,
        'search complete',
      );
      final row = find.byType(SearchResultRow).first;
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pump();
      await tap('Download');
      await wait(
        () => tester
            .widgetList<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .any((bar) => (bar.value ?? 0) > 0 && bar.value! < 1),
        'visible transfer progress',
      );
      await tap('Play imported track');
      await wait(
        () => deps.player.value?.playing == true,
        'real player playing',
      );
      final player = deps.player.value!;
      await wait(
        () => player.backend.position.inMilliseconds > 400,
        'playback advanced',
      );
      final tracks = await deps.library.repository!.allTracks();
      expect(
        tracks.any(
          (t) =>
              t.path.contains('/Music/Soulseek-') && File(t.path).existsSync(),
        ),
        isTrue,
      );
      await tap('Go offline');
      await tap('Start Mac session');
      await wait(
        () => find.text('Go offline').evaluate().isNotEmpty,
        'explicit reconnect',
      );
      // Leave while the Mac session is active, then choose direct routing.
      nav.pop();
      await wait(
        () => find.text('Open Mac Companion').evaluate().isNotEmpty,
        'controller dismissed and shared selector visible',
      );
      expect(session.iphoneMode, IPhoneSoulseekMode.companion);
      expect(session.phase, SoulseekPhase.online);
      if (retryProof) {
        await tap('Open Mac Companion');
        await tap('Go offline');
        await tap('Start Mac session');
        await wait(
          () => find.text('Go offline').evaluate().isNotEmpty,
          'saved Keychain pairing accepted',
        );
        await tap('Go offline');
        nav.pop();
        await tester.pumpAndSettle();
        debugPrint(
          'Isolated preview: retry, transfer, playback and saved identity passed',
        );
      }
      if (combined) {
        await tap('On this iPhone');
        await wait(
          () => session.iphoneMode == IPhoneSoulseekMode.direct,
          'Mac controller released before direct selection',
        );
        expect(session.phase, SoulseekPhase.offline);
        await expectLater(
          session.search('tone'),
          throwsA(isA<SoulseekBlockedException>()),
        );
        debugPrint(
          'Combined fixture: indexed Mac playback, restart and active return to offline direct routing passed.',
        );
      }
    },
    skip: !companionLabConfigured || !const bool.hasEnvironment('LAB_TEST_PIN'),
  );
}
