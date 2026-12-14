import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';
import 'package:mai_an_lab/sync/remote_link.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'scan a generated Companion QR, pair, stream and seek over the remote link',
    (t) async {
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      const fixture = int.fromEnvironment('COMPANION_QR_FIXTURE_PORT');
      final qr = await (await http.getUrl(
        Uri.http('127.0.0.1:$fixture', '/frame'),
      )).close();
      final grey = BytesBuilder();
      await qr.forEach(grey.add);
      final lib = P2pLib.platform();
      expect(
        lib,
        isNotNull,
        reason: 'MaianP2P must be bundled and load on iOS',
      );
      expect(lib!.hasEvents, isTrue);
      final text = await lib.qrScanAsync(grey.takeBytes(), 512, 512, 512);
      final code = P2pPairCode.parse(text ?? '');
      expect(
        code,
        isNotNull,
        reason: 'Scan the actual QR image from the Companion',
      );
      final prefs = <String, Object?>{};
      RemoteLink openLink() => RemoteLink(
        lib: lib,
        vault: MobileSecretVault(),
        requireSecureStorage: true,
        pref: (key) => prefs[key],
        savePref: (key, value) async => prefs[key] = value,
      );
      final enrollment = openLink();
      addTearDown(enrollment.stop);
      final result = await enrollment.pair(
        code!,
        deviceName: 'Simulator fixture',
      );
      await enrollment.stop();
      expect(prefs['companion_p2p_secret'], '');
      const providers = MobileSecretVault.providers();
      final a = await providers.seal('first fixture');
      final b = await providers.seal('second fixture');
      expect(await providers.open(a), 'first fixture');
      expect(await providers.open(b), 'second fixture');
      expect(await const MobileSecretVault().open(a), isNull);
      final remote = openLink();
      addTearDown(remote.stop);
      final port = (await remote.ensureRunning())!;
      final away = CompanionClient(
        '127.0.0.1',
        port: port,
        authToken: result['token'] as String,
        deviceName: 'Simulator fixture',
      );
      expect(remote.carries('127.0.0.1', port), isTrue);
      expect(
        (await away.ping(timeout: const Duration(seconds: 30)))['authorized'],
        isTrue,
      );
      final queued = await away.getPendingTransfers();
      final url = away.streamUrl(queued.single);
      final request = await http.getUrl(Uri.parse(url));
      away.headers().forEach(request.headers.set);
      final audio = await request.close();
      expect(audio.statusCode, 200);
      final hash = await sha256.bind(audio).first;
      expect(hash.toString(), qr.headers.value('x-audio-sha256'));
      final player = AudioPlayer();
      addTearDown(player.dispose);
      final duration = await player.setUrl(url, headers: away.headers());
      expect(duration!.inSeconds, greaterThanOrEqualTo(4));
      await player.setVolume(0);
      await player.seek(const Duration(seconds: 2));
      unawaited(player.play());
      await player.positionStream
          .firstWhere((p) => p.inMilliseconds >= 3000)
          .timeout(const Duration(seconds: 15));
      await player.pause();
      final remotePausedMs = player.position.inMilliseconds;
      expect(remotePausedMs, greaterThanOrEqualTo(2400));
      final pathLabel = remote.pathLabel;
      final folder = await Directory.systemTemp.createTemp('kept-audio-');
      addTearDown(() => folder.delete(recursive: true));
      final kept = (await companionDownload(url, folder.path)).single;
      expect(await sha256.bind(File(kept).openRead()).first, hash);
      await remote.stop();
      await player.setFilePath(kept);
      await player.seek(const Duration(seconds: 3));
      unawaited(player.play());
      await player.positionStream
          .firstWhere((p) => p.inMilliseconds >= 4100)
          .timeout(const Duration(seconds: 15));
      await player.pause();
      expect(player.position.inMilliseconds, greaterThanOrEqualTo(3350));
      // ignore: avoid_print
      print(
        'QR decoded, paired and authenticated. Remote path $pathLabel; online paused at ${remotePausedMs} ms; offline kept copy verified; audio ${hash.toString()}, duration ${duration.inMilliseconds} ms, position ${player.position.inMilliseconds} ms.',
      );
    },
    skip: !const bool.hasEnvironment('COMPANION_QR_FIXTURE_PORT'),
  );
}
