import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/main.dart' as app;
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'regular Search imports and plays from each selected iPhone route',
    (t) async {
      // A disposable simulator Keychain entry for the loopback public-mode controller.
      expect(companionLabHost, '127.0.0.1');
      final pairing = CompanionLabPairing(
        companionLabHost,
        base64Decode(companionLabCertificate),
        pairedDeviceKey: const String.fromEnvironment(
          'REGULAR_SEARCH_TEST_KEY',
        ),
      );
      await pairing.remember();
      pairing.dispose();
      await app.startApp(
        simulatorFixture: (
          host: const String.fromEnvironment(
            'MAIAN_SOULFIND_HOST',
            defaultValue: '127.0.0.1',
          ),
          port: const int.fromEnvironment(
            'MAIAN_SOULFIND_PORT',
            defaultValue: 32642,
          ),
        ),
      );
      t.testTextInput.register();
      addTearDown(t.testTextInput.unregister);
      Future<void> wait(bool Function() ready, String why) async {
        final end = DateTime.now().add(const Duration(seconds: 45));
        while (!ready() && DateTime.now().isBefore(end)) {
          await t.pump(const Duration(milliseconds: 150));
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
        expect(ready(), isTrue, reason: why);
      }

      Future<void> frames() async {
        await t.pump();
        await t.pump(const Duration(milliseconds: 450));
      }

      Future<void> tap(Finder finder) async {
        await wait(() => finder.evaluate().isNotEmpty, finder.toString());
        final target = finder.last;
        await Scrollable.ensureVisible(t.element(target), alignment: .5);
        await frames();
        await t.tap(target);
        await frames();
      }

      Future<void> label(String label) => tap(find.text(label));
      Future<void> back() async {
        await t.binding.handlePopRoute();
        await frames();
      }

      await wait(
        () => find.byType(app.MaiAnApp).evaluate().isNotEmpty,
        'app ready',
      );
      await t.pumpAndSettle();
      if (find.text('GET STARTED').evaluate().isNotEmpty) {
        await label('GET STARTED');
        await label('CONTINUE');
        await label('Via Mac Companion');
        await label('CONTINUE');
        await label('ENTER MAI-AN LAB');
        await t.pumpAndSettle();
      }
      final deps = t.widget<app.MaiAnApp>(find.byType(app.MaiAnApp)).settings;
      final session = deps.iphoneSoulseek!;
      await session.iphoneAccount!.save('search_sim_direct', 'fixture-only');
      // The direct account belongs only to this controlled Soulfind server.
      await deps.config.update({
        'soulseek': {'enabled': true, 'listen_port': 32645},
      });
      await label('Search');
      Future<void> connection() async {
        await tap(find.byTooltip('Settings').hitTestable());
        await label('Authentication');
        final open = find.text('Open Soulseek session');
        if (open.evaluate().isEmpty) {
          await t.scrollUntilVisible(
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
        await tap(open);
      }

      final field = find
          .descendant(
            of: find.byType(SearchScreen),
            matching: find.byType(TextField),
          )
          .first;
      Future<void> returnToSearch() async {
        // Session sheet, account subpage, Settings hub.
        await back();
        await back();
        await back();
        await wait(
          () => field.hitTestable().evaluate().isNotEmpty,
          'back on Search',
        );
      }

      final ctrl = t
          .widget<SearchScreen>(find.byType(SearchScreen))
          .controller!;
      Future<void> submit(String query) async {
        await t.tap(field);
        await frames();
        await t.enterText(field, query);
        await frames();
        expect(
          t.widget<TextField>(field).controller!.text,
          query,
          reason: 'typed query',
        );
        expect(ctrl.activeQuery, query, reason: 'local query updated');
        await t.testTextInput.receiveAction(TextInputAction.search);
        await frames();
        expect(ctrl.editingQuery, isFalse, reason: 'keyboard submitted');
        debugPrint(
          'Submitted fixture term $query, selected ${ctrl.selectedSource}.',
        );
      }

      final files =
          (jsonDecode(const String.fromEnvironment('TEST_FILES')) as Map)
              .cast<String, String>();
      Future<void> takeResult(String filename, {bool dedicated = false}) async {
        final query = filename.substring(0, filename.lastIndexOf('.'));
        if (dedicated) {
          final input = find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.decoration?.labelText == 'Search public Soulseek',
          );
          await tap(input);
          await t.enterText(input, query);
          await t.testTextInput.receiveAction(TextInputAction.search);
        } else {
          await submit(query);
        }
        final row = find.byWidgetPredicate(
          (w) =>
              w is SearchResultRow &&
              w.item['username'] == 'localtestpeer' &&
              (w.item['slsk_file'] as SoulseekFile?)?.basename == filename,
        );
        await tap(row);
        await label('Cancel');
        expect(session.transfers, isEmpty);
        await tap(row);
        await label('Download');
        if (!dedicated && !filename.endsWith('.txt')) await label('Hi-Res');
        await wait(
          () => session.transfers.any(
            (f) => f.file.basename == filename && f.state.isFinished,
          ),
          'finished $filename',
        );
        final transfer = session.transfers.first;
        expect(
          transfer.state,
          TransferState.completed,
          reason: transfer.message,
        );
        final saved = transfer.localPath!;
        expect(
          (await sha256.bind(File(saved).openRead()).first).toString(),
          files[filename],
        );
        if (filename.endsWith('.txt')) {
          expect(saved, contains('/Documents/Downloads/'));
          await wait(
            () => find.text('Share or save file').evaluate().isNotEmpty,
            'saved file action for $filename',
          );
          expect(deps.library.allTracks.any((v) => v.path == saved), isFalse);
        } else {
          await wait(
            () => find.text('Play imported track').evaluate().isNotEmpty,
            'indexed $filename',
          );
          await label('Play imported track');
          await wait(
            () =>
                deps.player.value?.playing == true &&
                deps.player.value?.currentPath == saved &&
                deps.player.value!.backend.position.inMilliseconds > 400,
            'native player advancing for $filename',
          );
          if (filename.endsWith('.flac')) {
            final player = deps.player.value!.backend;
            expect(player.duration?.inSeconds, 185);
            expect(File(saved).lengthSync(), greaterThan(4 * 1024 * 1024));
            debugPrint(
              'Full FLAC via ${session.iphoneMode}: ${File(saved).lengthSync()} bytes, '
              '${player.duration!.inSeconds}s, playing at ${player.position.inMilliseconds}ms.',
            );
          }
        }
        debugPrint(
          'Verified ${session.iphoneMode}: $filename, ${files[filename]}',
        );
        session.clearFinished();
        await frames();
      }

      Future<void> encodedAlbum() async {
        final sizes =
            (jsonDecode(const String.fromEnvironment('TEST_ALBUM')) as Map)
                .cast<String, int>();
        expect(sizes.length, 2);
        await submit('Conversion fixture');
        List<Map<String, Object?>> confirmed() => [
          for (final row in ctrl.iphoneMatches)
            if (row['username'] == 'localtestpeer' &&
                sizes.containsKey(
                  (row['slsk_file'] as SoulseekFile?)?.basename,
                ))
              row,
        ];
        await wait(
          () => confirmed().length == sizes.length,
          'two album tracks',
        );
        await ctrl.downloadSoulseek(
          confirmed(),
          tier: 'mp3',
          confirmedFolder: true,
        );
        await wait(
          () =>
              session.transfers.length == 2 &&
              session.transfers.every((f) => f.state.isFinished),
          'album complete',
        );
        for (final transfer in session.transfers) {
          expect(
            transfer.state,
            TransferState.completed,
            reason: transfer.message,
          );
          expect(transfer.bytes, sizes[transfer.file.basename]);
          final saved = transfer.localPath!;
          expect(saved, endsWith('.m4a'));
          final stored = File(saved).lengthSync();
          expect(stored, greaterThan(0));
          expect(stored, isNot(transfer.bytes));
          await wait(
            () => deps.library.allTracks.any((track) => track.path == saved),
            'catalogued AAC',
          );
          final track = deps.library.allTracks.firstWhere(
            (track) => track.path == saved,
          );
          expect(track.title, transfer.file.basename.split('.').first);
          expect(track.artist, 'Fixture artist');
          expect(track.album, 'Conversion fixture');
          expect(track.trackNum, int.parse(track.title.split(' ').last));
          final player = deps.player.value!;
          await player.playTrack(track, context: [track]);
          await wait(
            () =>
                player.playing &&
                player.currentPath == saved &&
                player.backend.position.inMilliseconds > 400,
            'AAC playback',
          );
          expect(player.backend.duration!.inMilliseconds, closeTo(12000, 300));
          debugPrint(
            'Verified ${session.iphoneMode} ${track.title} · ${transfer.bytes} FLAC bytes transferred · $stored AAC bytes stored · ${player.backend.duration} playing',
          );
        }
        session.clearFinished();
        await frames();
      }

      await connection();
      await label('Via Mac Companion');
      await label('Open Mac Companion');
      await label('Public Soulseek');
      await label('Start public Mac session');
      await wait(() => session.isConnected, 'public-mode loopback session');
      await takeResult('File trial notes.txt', dedicated: true);
      final pairedRoute = session.connectedRoute;
      await back();
      await returnToSearch();
      expect(session.connectedRoute, same(pairedRoute));
      await label('Library');
      await label('Search');
      expect(session.connectedRoute, same(pairedRoute));
      expect(ctrl.isSoulseek, isFalse);
      await submit('superseded query');
      for (final file in files.keys.toList()..sort()) {
        await takeResult(file);
      }
      await encodedAlbum();
      await connection();
      await label('On this iPhone');
      expect(ctrl.iphoneMatches, isEmpty);
      await label('Start session');
      await wait(
        () => session.isConnected,
        'direct fixture online: ${session.note}',
      );
      await returnToSearch();
      for (final file in files.keys.toList()..sort()) {
        await takeResult(file);
      }
      await encodedAlbum();
      await connection();
      await label('Turn off Soulseek');
      await returnToSearch();
      await t.tap(field);
      await frames();
      await t.enterText(field, 'File trial');
      await wait(
        () => ctrl.localMatches.tracks.isNotEmpty,
        'offline local typing',
      );
      expect(ctrl.iphoneMatches, isEmpty);
      await submit('File trial');
      expect(session.phase, SoulseekPhase.offline);
      expect(ctrl.iphoneMatches, isEmpty);
    },
    skip: !const bool.hasEnvironment('REGULAR_SEARCH_TEST_KEY'),
  );
}
