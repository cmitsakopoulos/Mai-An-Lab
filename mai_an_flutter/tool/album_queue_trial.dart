// Simulator-only album queue trial. Drives the production SoulseekSession,
// IPhoneDirectWire and native engine against a loopback Soulseek fixture
// (Soulfind, an independent peer and a loopback resolver). The test driver
// writes one command at a time to Documents/AlbumQueue/command.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_wire.dart';
import 'package:mai_an_lab/soulseek/iphone_file_destination.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_platform.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:path_provider/path_provider.dart';

const user = String.fromEnvironment('ALBUM_USER');
const policyName = String.fromEnvironment('ALBUM_POLICY');
const query = String.fromEnvironment(
  'ALBUM_QUERY',
  defaultValue: 'interop album',
);
const fixturePort = int.fromEnvironment('FIXTURE_PORT', defaultValue: 38652);

class TrialAccount extends IPhoneSoulseekAccount {
  const TrialAccount() : super(simulatorFixture: true);
  @override
  Future<({String username, String password})?> read() async =>
      (username: user, password: 'fixture-only');
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory('${docs.path}/AlbumQueue')..createSync(recursive: true);
  final command = File('${dir.path}/command');
  final music = Directory('${dir.path}/$user')..createSync(recursive: true);
  final log = File('${dir.path}/$user.log');
  void record(String what, [Object? v]) => log.writeAsStringSync(
    '${jsonEncode({'time': DateTime.now().toUtc().toIso8601String(), 'event': what, 'value': v})}\n',
    mode: FileMode.append,
    flush: true,
  );
  final policy = DirectLeavePolicy.values.byName(policyName);
  NativeSoulseekEngine engine() => NativeSoulseekEngine(
    wire: IPhoneDirectWire.simulatorFixture(
      music: () async => music.path,
      fixture: (host: '127.0.0.1', port: fixturePort),
      fixtureDns: (name: 'server.fixture.test', port: fixturePort + 1),
    ),
  );
  final session = SoulseekSession(
    config: () => const SoulseekConfig(
      enabled: true,
      username: user,
      password: 'fixture-only',
      listenPort: fixturePort + 2,
    ),
    initialIPhoneMode: IPhoneSoulseekMode.direct,
    initialDirectLeavePolicy: policy,
    platform: NativeSoulseekPlatform(),
    engineFor: (_) => null,
    reconnectFloor: Duration.zero,
    iphoneAccount: const TrialAccount(),
    indexesFile: indexesSoulseekFile,
    iphoneDirectEngine: engine,
  );
  Map<String, Object?> queue() {
    final q = session.directQueue;
    return {
      'phase': session.phase.name,
      'status': session.statusLine,
      'kicked': session.kicked,
      'tracksLeft': q?.remainingTracks,
      'filesLeft': q?.remaining,
      'worker': q?.worker,
      'state': q?.state,
      'pause': q?.pause?.name,
      'message': q?.message,
      'bytesDone': q?.bytesDone,
      'bytesTotal': q?.bytesTotal,
      'route': q?.route == null
          ? null
          : {
              'interface': q!.route!.interface,
              'index': q.route!.index,
              'local': q.route!.local,
              'dns': q.route!.dns,
              'server': q.route!.server,
              'verified': q.routeVerified,
            },
      'execution': session.directExecutionGranted,
      'note': session.note,
      'items': [
        for (final t in q?.items ?? const <SoulseekTransfer>[])
          {
            'track': t.file.basename,
            'queue': t.queueState,
            'state': t.state.name,
            'bytes': t.bytes,
            'path': t.localPath,
            'message': t.message,
          },
      ],
    };
  }

  var mounted = true;
  var busy = false;
  AppLifecycleListener(
    onHide: () {
      mounted = false;
      record('hidden', queue());
      session.appHidden();
    },
    onShow: () {
      mounted = true;
      record('shown', queue());
      unawaited(session.appShown());
    },
  );
  var previous = '';
  session.addListener(() {
    final key = [
      session.phase.name,
      session.directQueue?.state,
      ...?session.directQueue?.items.map(
        (t) => '${t.queueState}/${t.state.name}',
      ),
    ].join(',');
    if (key != previous) {
      previous = key;
      record('queue', queue());
    }
  });
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('Album queue trial'))),
    ),
  );
  record('ready', {'policy': policy.name});
  Timer.periodic(const Duration(milliseconds: 200), (_) async {
    if (!mounted || busy || !command.existsSync()) return;
    busy = true;
    final line = command.readAsStringSync().trim();
    // "fresh:<query>" searches another fixture album.
    final action = line.split(':').first;
    final search = line.contains(':')
        ? line.substring(line.indexOf(':') + 1)
        : query;
    command.deleteSync();
    try {
      switch (action) {
        case 'snapshot':
          break;
        case 'inspect':
          // What loadSavedDirectQueue reads on cold launch, before any login.
          record(
            'inspected',
            await engine().call('inspectQueue', {'username': user}),
          );
        case 'fresh':
          await session.goOnline(explicitStart: true);
          final r = await (await session.search(
            search,
          )).firstWhere((r) => r.username == 'AlbumPeer');
          final files = r.files.toList()
            ..sort((a, b) => a.filename.compareTo(b.filename));
          record('confirmed', [for (final f in files) f.basename]);
          await session.queueDirectSelection([
            for (final f in files) (peer: r.username, file: f),
          ]);
        case 'resume':
          // The single recovery action.
          await session.resumeDirectQueue();
        case 'cancel7':
          session.cancel(
            session.transfers.firstWhere(
              (t) => t.file.basename.startsWith('07'),
            ),
          );
        case 'route':
          final r = await session.checkDirectVpnRoute();
          record('routeCheck', {
            'verified': r.verified,
            'reason': r.reason,
            'interface': r.evidence?.interface,
          });
        default:
          throw ArgumentError(action);
      }
      record(action, queue());
    } catch (e) {
      record('error', [action, e.toString(), queue()]);
    } finally {
      busy = false;
    }
  });
}
