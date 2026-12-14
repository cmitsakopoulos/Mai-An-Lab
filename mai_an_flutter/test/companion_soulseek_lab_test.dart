import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';

void main() {
  test(
    'paired Companion logs in, searches, cancels and imports a real WAV',
    () async {
      final pairing = CompanionLabPairing(
        companionLabHost,
        base64Decode(companionLabCertificate),
      );
      addTearDown(pairing.dispose);
      final music = await Directory.systemTemp.createTemp('companion-import-');
      addTearDown(() => music.delete(recursive: true));
      final engine = CompanionLabEngine(pairing, music);
      Future<void> start() => engine.connect(
        username: '',
        password: '',
        listenPort: 0,
        networkId: 'companion',
      );
      await expectLater(start(), throwsStateError);
      final bad = CompanionLabPairing(
        companionLabHost,
        base64Decode(companionLabCertificate),
        pairedDeviceKey: 'not-paired',
      );
      addTearDown(bad.dispose);
      await expectLater(bad.open(), throwsA(isA<WebSocketException>()));
      final wrong = CompanionLabPairing(
        companionLabHost,
        base64Decode(companionLabCertificate)..[0] = 0,
      );
      addTearDown(wrong.dispose);
      await expectLater(wrong.pair('0000'), throwsA(isA<HandshakeException>()));
      await expectLater(pairing.pair('invalid'), throwsFormatException);
      await pairing.pair(const String.fromEnvironment('LAB_TEST_PIN'));
      await start();
      await expectLater(pairing.open(), throwsA(isA<WebSocketException>()));
      final result = await engine
          .search('Companion tone')
          .firstWhere((r) => r.files.isNotEmpty);
      final file = result.files.first;
      final transferring = Completer<void>();
      final first = engine.download(result.username, file).listen((u) {
        if (u.bytes > 0 && !transferring.isCompleted) transferring.complete();
      });
      await transferring.future.timeout(const Duration(seconds: 15));
      await engine.disconnect();
      await first.cancel();
      expect(music.listSync(), isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await start();
      final hits = await engine
          .search('Companion tone')
          .firstWhere((r) => r.files.isNotEmpty);
      final progress = await engine
          .download(hits.username, hits.files.first)
          .toList();
      expect(
        progress.any(
          (v) => v.state == TransferState.transferring && v.bytes > 0,
        ),
        isTrue,
      );
      expect(
        progress.last.state,
        TransferState.completed,
        reason: progress.last.message,
      );
      final saved = File(progress.last.localPath!);
      expect(saved.lengthSync(), file.size);
      expect(
        saved.readAsBytesSync(),
        File(const String.fromEnvironment('LAB_EXPECT_WAV')).readAsBytesSync(),
      );
      if (const bool.hasEnvironment('LAB_CUT_MARKER')) {
        final root = File(
          const String.fromEnvironment('LAB_CUT_MARKER'),
        ).parent;
        File('${root.path}/upload').createSync();
        final verified = File('${root.path}/upload.verified');
        for (var i = 0; i < 200 && !verified.existsSync(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(
          verified.existsSync(),
          isTrue,
          reason: 'host share verification',
        );
      }
      await engine.disconnect();
      if (const bool.hasEnvironment('LAB_CUT_MARKER')) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await start();
        final response = await engine
            .search('Companion tone')
            .firstWhere((r) => r.files.isNotEmpty);
        final loss = engine.ended.first;
        final marker = File(const String.fromEnvironment('LAB_CUT_MARKER'));
        final outcomes = await engine
            .download(response.username, response.files.first)
            .map((u) {
              if (u.state == TransferState.transferring &&
                  u.bytes > 0 &&
                  !marker.existsSync()) {
                marker.writeAsStringSync('cut');
              }
              return u.state;
            })
            .toList();
        await loss.timeout(const Duration(seconds: 10));
        expect(outcomes, isNot(contains(TransferState.completed)));
        expect(
          music.listSync().length,
          1,
          reason: 'Interrupted download created no file',
        );
        final replaced = File('${marker.path}.replaced');
        for (var i = 0; i < 100 && !replaced.existsSync(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(replaced.existsSync(), isTrue);
        await expectLater(
          engine.search('Companion tone'),
          emitsError(isA<StateError>()),
        );
        await start();
        final after = await engine
            .search('Companion tone')
            .firstWhere((r) => r.files.isNotEmpty);
        expect(after.files.first.size, file.size);
        await engine.disconnect();
      }
    },
    skip: !companionLabConfigured || !const bool.hasEnvironment('LAB_TEST_PIN'),
    timeout: const Timeout(Duration(seconds: 70)),
  );
}
