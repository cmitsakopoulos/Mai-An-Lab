// Standalone simulator target. No debugger, production credentials, audio during
// transfer or simulated BGTask grants. The host supplies an independent slow peer.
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
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_platform.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory('${docs.path}/BackgroundSmoke')
    ..createSync(recursive: true);
  final music = Directory('${dir.path}/Music')..createSync(recursive: true);
  final log = File('${dir.path}/trial.log');
  final status = ValueNotifier('Ready');
  void report(String s) {
    status.value = s;
    log.writeAsStringSync(
      '${DateTime.now().toUtc().toIso8601String()} $s\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  final session = SoulseekSession(
    config: () => const SoulseekConfig(
      enabled: true,
      username: String.fromEnvironment(
        'MAIAN_BACKGROUND_TEST_USER',
        defaultValue: 'preview27_test',
      ),
      password: 'fixture-only',
      listenPort: 34654,
    ),
    initialIPhoneMode: IPhoneSoulseekMode.direct,
    platform: NativeSoulseekPlatform(),
    engineFor: (_) => null,
    reconnectFloor: Duration.zero,
    iphoneDirectEngine: () => NativeSoulseekEngine(
      wire: IPhoneDirectWire.simulatorFixture(
        music: () async => music.path,
        fixture: (host: '127.0.0.1', port: 34652),
      ),
    ),
  );
  AppLifecycleListener(
    onHide: () {
      report('hidden');
      session.appHidden();
    },
    onShow: () {
      report('shown');
      unawaited(session.appShown());
    },
  );
  Future<void> run(String action) async {
    try {
      if (action == 'Verify playback') {
        final t = session.transfers.firstWhere(
          (t) => t.state == TransferState.completed,
        );
        final path = t.localPath!;
        final checksum = await sha256.bind(File(path).openRead()).first;
        if (checksum.toString() !=
            const String.fromEnvironment('DIRECT_FIXTURE_SHA256')) {
          throw StateError('Checksum mismatch: $checksum');
        }
        final db = await LibraryRepository.open(
          '${dir.path}/index.db',
          writable: true,
        );
        try {
          await LibraryScanner(targetFolder: music.path, repo: db).run();
          if (!await db.hasTrack(path)) {
            throw StateError('Missing library entry');
          }
        } finally {
          await db.close();
        }
        final player = AudioPlayer();
        try {
          final duration = await player.setFilePath(path);
          await player.setVolume(0);
          unawaited(player.play());
          await player.positionStream
              .firstWhere((p) => p.inMilliseconds >= 350)
              .timeout(const Duration(seconds: 8));
          report(
            'PASS ${t.file.filename} ${t.bytes} sha256=$checksum indexed playback=${player.position.inMilliseconds}/${duration?.inMilliseconds}ms',
          );
        } finally {
          await player.dispose();
        }
        return;
      }
      await session.goOnline(explicitStart: true);
      if (action == 'Resume') {
        final t = session.transfers.firstWhere(
          (t) => t.state == TransferState.paused,
        );
        report('resume ${t.file.filename} from ${t.bytes}');
        session.resume(t);
      } else {
        final results = await session.search('interop slow music');
        final peer = await results.firstWhere(
          (r) => r.username == 'MaiAn_Exact_Peer',
        );
        final file = peer.files.firstWhere(
          (f) => f.filename.contains(action == 'Switch' ? '#1' : '#2'),
        );
        report('requested ${file.filename} size=${file.size}');
        await session.download(peer.username, file);
      }
    } catch (e) {
      report('ERROR $e');
    }
  }

  final previous = <String, TransferState>{};
  session.addListener(() {
    for (final t in session.transfers) {
      if (previous[t.id] == t.state) continue;
      previous[t.id] = t.state;
      report(
        '${t.state.name} ${t.bytes} ${t.file.filename} ${t.message ?? ""}',
      );
    }
  });
  runApp(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final a in ['Switch', 'Lock', 'Resume', 'Verify playback'])
                ElevatedButton(onPressed: () => run(a), child: Text(a)),
              ValueListenableBuilder(
                valueListenable: status,
                builder: (_, s, _) => Text(s),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
