import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/main.dart' as app;
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_wire.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';

// Isolated simulator and loopback Soulfind with an independently hosted FLAC.
// Real public credentials never enter this test or its fixture Keychain item.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'direct account, regular and dedicated Search, FLAC, and reconnect',
    (t) async {
      const endpoint = (host: '127.0.0.1', port: 33652);
      const term = 'Mai An direct trial';
      const filename = 'Mai An direct trial.flac';
      const checksum = String.fromEnvironment('DIRECT_FIXTURE_SHA256');
      await app.startApp(simulatorFixture: endpoint);
      t.testTextInput.register();
      addTearDown(t.testTextInput.unregister);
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

      Future<void> tap(Finder found) async {
        await wait(() => found.evaluate().isNotEmpty, found.toString());
        final target = found.last;
        await Scrollable.ensureVisible(t.element(target), alignment: .5);
        await frames();
        await t.tap(target);
        await frames();
      }

      Future<void> label(String text) => tap(find.text(text));
      Finder field(String text) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == text,
      );
      Future<void> submit(Finder input, [String query = term]) async {
        await tap(input);
        await t.enterText(input, query);
        await t.testTextInput.receiveAction(TextInputAction.search);
        await frames();
      }

      await wait(
        () => find.byType(app.MaiAnApp).evaluate().isNotEmpty,
        'application mounted',
      );
      final deps = t.widget<app.MaiAnApp>(find.byType(app.MaiAnApp)).settings;
      final session = deps.iphoneSoulseek!;
      // This test can be repeated on the same private simulator install.
      session.setAskBeforeDownloading(true);
      addTearDown(() => session.setAskBeforeDownloading(true));
      await session.iphoneAccount!.forget();
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      await t.pumpAndSettle();
      if (find.text('GET STARTED').evaluate().isNotEmpty) {
        await label('GET STARTED');
        await label('CONTINUE');
        await label('On this iPhone');
        await label('CONTINUE');
        await label('ENTER MAI-AN LAB');
        await t.pumpAndSettle();
      }
      await label('Search');
      if (!nav.mounted) throw StateError('Search navigator unavailable');
      unawaited(showSoulseekSheet(nav.overlay!.context, session));
      await frames();
      await label('On this iPhone');
      await label('Start session');
      expect(session.note, contains('Open Soulseek account'));
      await label('Soulseek account');
      await t.enterText(field('Soulseek username'), 'mai_an_simulator_24');
      final pass = field('Soulseek password');
      expect(t.widget<TextField>(pass).obscureText, isTrue);
      await t.enterText(pass, 'fixture-only');
      await label('Save account');
      await wait(
        () => find.text('Save account').evaluate().isEmpty,
        'Keychain save',
      );
      expect(
        (await session.iphoneAccount!.read())!.username,
        'mai_an_simulator_24',
      );
      expect(
        await deps.config.readText(),
        isNot(contains('mai_an_simulator_24')),
      );
      await label('Start session');
      await wait(() => session.isConnected, 'outbound-only fixture login');
      debugPrint(
        'Fixture: account entered through the UI and read from simulator Keychain; public and Mac keys isolated.',
      );
      await t.binding.handlePopRoute();
      await frames();
      final regular = find.byType(SearchScreen);
      final ctrl = t.widget<SearchScreen>(regular).controller!;
      expect(ctrl.isSoulseek, isFalse);
      await submit(
        find.descendant(of: regular, matching: find.byType(TextField)).first,
      );
      debugPrint(
        'Regular search submitted query=${ctrl.activeQuery}, connected=${session.isConnected}, status=${session.note}, searching=${ctrl.soulseekSearching}',
      );
      await wait(
        () =>
            ctrl.iphoneMatches.any((r) => r['username'] == 'mai_an_fixture_24'),
        'regular Search found the peer',
      );
      debugPrint('Fixture: regular Search found the independent peer.');
      const interop = bool.fromEnvironment('DIRECT_CODEC_FIXTURE');
      const reference = 'MaiAn_Exact_Peer';
      const utf8 = r'Originals\演奏\Mai An Étude #1.flac';
      const latin1 = r'Originals\Café\Mai An Étude #2.flac';
      const withdrawn = r'Originals\withdrawn\Mai An refusal.flac';
      Future<void> referenceDownload(
        String path, {
        bool refused = false,
        bool optOut = false,
      }) async {
        final row = find.byWidgetPredicate(
          (w) =>
              w is SearchResultRow &&
              w.item['username'] == reference &&
              (w.item['slsk_file'] as SoulseekFile?)?.filename == path,
        );
        await tap(row);
        if (optOut) {
          final checkbox = find.widgetWithText(
            CheckboxListTile,
            'Don’t ask again',
          );
          expect(t.widget<CheckboxListTile>(checkbox).value, false);
          await tap(checkbox);
          await label('Download');
        } else {
          expect(find.text('Download from Soulseek?'), findsNothing);
        }
        await wait(
          () => session.transfers.any(
            (f) =>
                f.username == reference &&
                f.file.filename == path &&
                f.state.isFinished,
          ),
          'finished $path',
        );
        final transfer = session.transfers.firstWhere(
          (f) => f.username == reference && f.file.filename == path,
        );
        if (refused) {
          expect(transfer.state, TransferState.failed);
          expect(transfer.message!.toLowerCase(), contains('file not shared'));
          expect(transfer.localPath, isNull);
          expect(transfer.bytes, 0);
        } else {
          expect(
            transfer.state,
            TransferState.completed,
            reason: transfer.message,
          );
          final content = File(transfer.localPath!);
          expect(await content.length(), transfer.file.size);
          expect(
            (await sha256.bind(content.openRead()).first).toString(),
            checksum,
          );
        }
        debugPrint(
          'Reference peer $reference, $path, ${transfer.state.name}, ${transfer.bytes} bytes.',
        );
      }

      if (interop) {
        await submit(
          find.descendant(of: regular, matching: find.byType(TextField)).first,
          'interop',
        );
        await wait(
          () =>
              ctrl.iphoneMatches
                  .where((r) => r['username'] == reference)
                  .length ==
              3,
          'regular Search received three unrestricted files',
        );
        await referenceDownload(utf8, optOut: true);
      }
      if (!nav.mounted) throw StateError('Search navigator unavailable');
      unawaited(showSoulseekSheet(nav.overlay!.context, session));
      await frames();
      await label('Search public Soulseek');
      if (interop) {
        await submit(field('Search public Soulseek'), 'interop');
        await wait(
          () => find.text('3 files found').evaluate().isNotEmpty,
          'dedicated Search showed exactly three unrestricted files',
        );
        await referenceDownload(withdrawn, refused: true);
        await referenceDownload(latin1);
      }
      await submit(field('Search public Soulseek'));
      await tap(
        find.byWidgetPredicate(
          (w) =>
              w is SearchResultRow && w.item['username'] == 'mai_an_fixture_24',
        ),
      );
      if (interop) {
        expect(find.text('Download from Soulseek?'), findsNothing);
      } else {
        await label('Download');
      }
      await wait(
        () =>
            session.transfers.isNotEmpty &&
            session.transfers.first.state.isFinished,
        'file transfer complete',
      );
      final track = session.transfers.first;
      final file = File(track.localPath!);
      expect(track.file.basename, filename);
      expect(await file.length(), track.file.size);
      expect((await sha256.bind(file.openRead()).first).toString(), checksum);
      await tap(
        find.descendant(
          of: find.widgetWithText(ListTile, filename),
          matching: find.text('Play imported track'),
        ),
      );
      await wait(
        () =>
            deps.player.value?.currentPath == file.path &&
            deps.player.value!.backend.position.inMilliseconds > 400,
        'advancing native playback',
      );
      final audio = deps.player.value!.backend;
      expect(audio.duration?.inSeconds, 185);
      expect(deps.library.allTracks.any((f) => f.path == file.path), isTrue);
      debugPrint(
        'Fixture: dedicated Search downloaded ${await file.length()} bytes, SHA-256 $checksum, 185 seconds, indexed; playback ${audio.position.inMilliseconds} ms.',
      );
      await session.goOffline(OfflineReason.user);
      await expectLater(
        session.goOnline(explicitStart: true),
        throwsA(
          isA<SoulseekBlockedException>().having(
            (e) => e.block,
            'block',
            SoulseekBlock.cooldown,
          ),
        ),
      );
      await Future<void>.delayed(
        session.reconnectFloor + const Duration(seconds: 1),
      );
      await session.goOnline(explicitStart: true);
      expect(session.isConnected, isTrue);
      await session.goOffline(OfflineReason.user);
      debugPrint(
        'Fixture: reconnect cooldown, then explicit reconnect with the saved account passed.',
      );
      Future<void> failure(int port, String expected) async {
        final engine = NativeSoulseekEngine(
          wire: IPhoneDirectWire.simulatorFixture(
            music: () async => deps.dataDir,
            fixture: (host: endpoint.host, port: port),
          ),
        );
        try {
          await expectLater(
            engine.connect(
              username: 'mai_an_simulator_24',
              password: 'wrong-test-password',
              listenPort: 0,
              networkId: '',
            ),
            throwsA(predicate((e) => e.toString().contains(expected))),
          );
        } finally {
          await engine.disconnect();
        }
      }

      await failure(endpoint.port, 'Soulseek refused the login');
      await failure(endpoint.port + 1, 'Could not reach the Soulseek server');
      debugPrint(
        'Fixture: invalid password and unreachable server returned distinct actionable messages.',
      );
    },
    skip: !const bool.hasEnvironment('DIRECT_FIXTURE_SHA256'),
  );
}
