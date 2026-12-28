// A new server, set up from the phone alone (H2), with the real programs: the
// phone has a laptop, finds the server by its broadcasts, pairs with its PIN,
// says what it keeps, and goes on using it. The laptop and the server were
// never paired by anyone, and the laptop's song ends up on the server.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/sync/discovery.dart';
import 'package:mai_an_lab/sync/keep_here.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{'companion_sync_enabled': true};
  late CompanionSyncManager manager;
  PinPrompt? asked;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) => asked = prompt;
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => null;
}

/// `maian serve`, its page's port and its phone port.
class _Companion {
  _Companion(this.home);
  final String home;
  final out = StringBuffer();
  Process? _proc;
  late int ui, port;

  Future<void> start(List<String> args, {Map<String, String>? env}) async {
    final proc = _proc = await Process.start(
      'dart',
      [
        'run', 'cli/maian.dart', 'serve', '--no-open', '--no-notify', //
        '--no-usb', '--no-trust-loopback', '--no-announce', '--no-remote',
        '--port', '0', '--ui-port', '0', '--home', home, ...args,
      ],
      environment: env,
      workingDirectory: '../mai_an_mac',
    );
    proc.stdout.transform(utf8.decoder).listen(out.write);
    proc.stderr.transform(utf8.decoder).listen(out.write);
    await _until(
      () async => '$out'.contains('Waiting for the phone'),
      reason: () => 'maian did not start:\n$out',
    );
    ui = int.parse(File('$home/ui.port').readAsStringSync());
    port = (await call('GET', '/api/state'))['port']! as int;
  }

  Future<Map<String, Object?>> call(
    String method,
    String path, [
    Object? body,
  ]) async {
    final http = HttpClient();
    try {
      final req = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$ui$path'),
      );
      req.headers.set('x-maian', '1');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final r = await req.close();
      final text = await utf8.decodeStream(r);
      expect(r.statusCode, 200, reason: text);
      return jsonDecode(text) as Map<String, Object?>;
    } finally {
      http.close();
    }
  }

  /// The computers it syncs with, by name of their home.
  Future<int> peers() async => [
    for (final c in (await call('GET', '/api/household'))['computers']! as List)
      if ((c as Map)['synced'] != null && c['error'] == null) c,
  ].length;

  Future<void> stop() async {
    final proc = _proc;
    if (proc == null) return;
    proc.kill(ProcessSignal.sigint);
    await proc.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        proc.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }
}

Future<void> _until(
  Future<bool> Function() cond, {
  Duration within = const Duration(seconds: 60),
  String Function()? reason,
}) async {
  final sw = Stopwatch()..start();
  while (!await cond()) {
    if (sw.elapsed > within) {
      fail(reason?.call() ?? 'timed out after $within');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  final fixture = File('../mai_an_core/test/fixtures/tagged.flac');

  test(
    'found, paired and set up; the laptop learns of it',
    () async {
      // The network's address: over loopback a phone counts as on the cable.
      final lan = [
        for (final n in await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        ))
          for (final a in n.addresses)
            if (isPrivateIpv4(a.address)) a.address,
      ].firstOrNull;
      if (lan == null) return markTestSkipped('no network here');

      final dir = Directory.systemTemp.createTempSync('server_setup_live');
      final laptop = _Companion('${dir.path}/lap');
      final server = _Companion('${dir.path}/srv');
      CompanionSyncManager? m;
      LibraryRepository? repo;
      addTearDown(() async {
        await m?.stop();
        await Future.wait([laptop.stop(), server.stop()]);
        await repo?.close();
        dir.deleteSync(recursive: true);
      });
      final free = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      final udp = free.port;
      free.close();
      await Future.wait([
        laptop.start([
          '--pin', '4821', '--udp-port', '0', //
          '--receive-dir', '${dir.path}/lap-in',
        ]),
        server.start(
          [
            '--headless', '--udp-port', '$udp', //
            '--receive-dir', '${dir.path}/srv-in',
          ],
          env: {'MAIAN_PIN': '7777'},
        ),
      ]);
      final music = Directory('${dir.path}/music')..createSync();
      final bytes = fixture
          .copySync('${music.path}/tagged.flac')
          .readAsBytesSync();
      final added = await laptop.call('POST', '/api/locations/add', {
        'path': music.path,
      });
      await laptop.call('POST', '/api/locations/scan', {'id': added['id']});

      final host = _Host();
      final r = repo = await LibraryRepository.open(
        '${dir.path}/library.db',
        writable: true,
      );
      final phone = m = host.manager = CompanionSyncManager(
        host,
        deviceName: () async => 'Pixel',
        localIp: () async => lan,
        sweep: (_, _) async => const [],
        listenerFactory: (f) => BeaconListener(
          onDeviceFound: f,
          port: 0,
          queryPort: udp,
          targets: [lan],
          localIp: () async => lan,
          holdMulticastLock: false,
        ),
      );
      phone.librarySync = LibrarySyncer(
        repository: () => r,
        deviceName: () async => 'Pixel',
      );
      var questions = 0;
      phone.onServerAsks = () => questions++;

      // The laptop, as this phone has had it for a while.
      await phone.connectManual(lan, laptop.port);
      expect(await host.asked!.submit('4821'), isNull);
      await _until(
        () async => (await phone.librarySize() ?? 0) == bytes.length,
        reason: () => 'the phone never learnt of the song',
      );
      expect(questions, 0);

      final found = await phone.findNearby();
      expect(
        [for (final c in found) (c.host, c.port, c.isNew, c.what)],
        [(lan, server.port, true, 'New server')],
      );
      host.asked = null;
      await phone.connectManual(found.single.host, found.single.port);
      expect(host.asked!.server, isTrue);
      expect(await host.asked!.submit('7777'), isNull);
      expect(questions, 1);
      expect(phone.serverAsks, isTrue);

      final s = await phone.serverSetup();
      expect(s.places.first.path, '${dir.path}/srv-in');
      expect(s.places.first.free, greaterThan(0));
      expect(await phone.setUpServer(SyncChoice.mirror), isNull);
      expect(phone.serverAsks, isFalse);

      // Nobody paired these two. The phone went by, and stays on the server.
      await phone.start();
      final sw = Stopwatch()..start();
      await _until(
        () async => await laptop.peers() == 1 && await server.peers() == 1,
        reason: () => 'the laptop and the server never met; ${host.prefs.keys}',
      );
      // ignore: avoid_print
      print('they met after ${sw.elapsed.inSeconds} s');
      expect(phone.currentComputer?.port, server.port);
      File? copy;
      await _until(() async {
        final d = Directory('${dir.path}/srv-in');
        copy = d.existsSync()
            ? d
                  .listSync(recursive: true)
                  .whereType<File>()
                  .where((f) => f.path.endsWith('.flac'))
                  .firstOrNull
            : null;
        return copy != null && copy!.lengthSync() == bytes.length;
      }, reason: () => 'the song never came to the server');
      expect(copy!.readAsBytesSync(), bytes);
    },
    skip: !fixture.existsSync(),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
