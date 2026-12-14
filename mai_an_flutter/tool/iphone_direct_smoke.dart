// Alternate test entrypoint. Uses only synthetic accounts on a local Soulfind.
// See soulseek_ios/README.md for the peer commands and evidence location.
import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/scan/library_scanner.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_wire.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_platform.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_shares.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final status = ValueNotifier('Starting');
  runApp(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder(
            valueListenable: status,
            builder: (_, text, _) => Text(text),
          ),
        ),
      ),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback(
    (_) => unawaited(runSmoke(status)),
  );
}

Future<void> until(
  bool Function() check,
  String description, {
  int seconds = 35,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!check()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('Timed out waiting for $description');
    }
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
}

Future<void> runSmoke(ValueNotifier<String> status) async {
  final docs = await getApplicationDocumentsDirectory();
  final log = File('${docs.path}/direct-smoke.txt')..writeAsStringSync('');
  void report(String text) {
    status.value = text;
    log.writeAsStringSync('$text\n', mode: FileMode.append, flush: true);
  }

  final base = await Directory(
    '${docs.path}/DirectSmoke',
  ).create(recursive: true);
  final root = await base.createTemp();
  final music = Directory('${root.path}/Music')..createSync();
  final share = Directory('${root.path}/Selected')..createSync();
  const user = String.fromEnvironment(
    'MAIAN_TEST_USER',
    defaultValue: 'direct_iphone',
  );
  final session = SoulseekSession(
    config: () => const SoulseekConfig(
      enabled: true,
      username: user,
      password: 'fixture-only',
      listenPort: 32644,
    ),
    platform: NativeSoulseekPlatform(),
    engineFor: (_) => null,
    reconnectFloor: Duration.zero,
    iphoneDirectEngine: () => NativeSoulseekEngine(
      wire: IPhoneDirectWire.simulatorFixture(
        music: () async => music.path,
        fixture: (
          host: const String.fromEnvironment(
            'MAIAN_SOULFIND_HOST',
            defaultValue: '127.0.0.1',
          ),
          port: const int.fromEnvironment(
            'MAIAN_SOULFIND_PORT',
            defaultValue: 32642,
          ),
        ),
      ),
    ),
    setup: (_) async => EngineSetup(
      shareParts: shareParts(share.path, await scanShareFolder(share.path)),
    ),
  );
  final lifecycle = AppLifecycleListener(
    onHide: () {
      session.appHidden();
      report('iOS hide; phase=${session.phase.name}');
    },
    onShow: () {
      unawaited(session.appShown());
      report('iOS show; phase=${session.phase.name}');
    },
  );
  final player = AudioPlayer();
  try {
    await session.chooseIPhoneMode(IPhoneSoulseekMode.direct);
    await session.goOnline(explicitStart: true);
    report('Login $user via iPhone engine');
    final results = await (await session.search(
      'Direct fixture tagged',
    )).toList();
    final result = results.firstWhere((r) => r.username == 'direct_tagged');
    final file = result.files.firstWhere((f) => f.extension == 'flac');
    report('Search ${result.username} ${file.filename} ${file.size}');
    var sawBytes = false;
    session.addListener(() {
      for (final t in session.transfers) {
        if (t.state == TransferState.transferring && t.bytes > 0) {
          sawBytes = true;
        }
      }
    });
    final finished = Completer<SoulseekTransfer>();
    session.onCompleted = (t, _) async {
      finished.complete(t);
      return t.localPath!;
    };
    await session.download(result.username, file);
    await until(
      () =>
          finished.isCompleted ||
          session.transfers.first.state == TransferState.failed,
      'download',
    );
    if (!finished.isCompleted) {
      throw StateError(session.transfers.first.message ?? 'Transfer failed');
    }
    final t = await finished.future;
    if (!sawBytes || t.bytes != file.size) {
      throw StateError('Missing download progress or length');
    }
    final path = t.localPath!;
    final hash = await sha256.bind(File(path).openRead()).first;
    report('Downloaded ${t.bytes} bytes with progress; sha256=$hash');
    final db = await LibraryRepository.open(
      '${root.path}/library.db',
      writable: true,
    );
    try {
      await LibraryScanner(targetFolder: music.path, repo: db).run();
      if (!await db.hasTrack(path)) {
        throw StateError('Completed file missing from library');
      }
      report('Library indexed ${file.basename}');
    } finally {
      await db.close();
    }
    await player.setVolume(0); // Keep the synthetic tone quiet on the device.
    final duration = await player.setFilePath(path);
    unawaited(player.play());
    await until(() => player.position.inMilliseconds >= 350, 'native playback');
    report(
      'Playback advanced to ${player.position.inMilliseconds} ms of ${duration?.inMilliseconds}',
    );
    await player.stop();
    await session.goOffline(OfflineReason.user);
    if (session.isConnected) throw StateError('Disconnect failed');
    await File(path).copy('${share.path}/Selected $user.flac');
    await session.goOnline(explicitStart: true);
    report('Reconnected with selected file. Waiting for upload.');
    await until(
      () => session.uploads.any((u) => u.state == UploadState.completed),
      'peer upload',
      seconds: 180,
    );
    report('Upload complete ${session.uploads.first.bytes} bytes');
    await until(
      () => session.phase == SoulseekPhase.offline,
      'background or server disconnect',
      seconds: 180,
    );
    report('Session ended with phase ${session.phase.name}');
    await until(() => session.appVisible, 'return to foreground', seconds: 180);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (session.isConnected) throw StateError('Unexpected automatic reconnect');
    await session.goOnline(explicitStart: true);
    report('Recovered with explicit start');
    await session.goOffline(OfflineReason.user);
    report('PASS');
  } catch (e, st) {
    report('FAIL $e\n$st');
  } finally {
    lifecycle.dispose();
    session.dispose();
    await player.dispose();
  }
}
