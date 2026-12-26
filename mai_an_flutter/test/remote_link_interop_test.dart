// The phone's remote link (RemoteLink, CompanionClient) against the real
// `maian serve`: pair over loopback as if on the LAN, enroll this phone's
// key, then reach the Mac through the iroh tunnel.
//
// Needs the built library (maian_p2p/build.sh --mac) and the internet
// (n0's discovery and relays), so it runs only with MAIAN_P2P_TEST=1.
// With MAIAN_TEST_RELAY=http://127.0.0.1:<port>, an iroh-relay on this
// computer, it needs no internet: the Mac hands that relay to the phone.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';
import 'package:mai_an_lab/sync/remote_link.dart';

import 'support/p2p_test_library.dart';

RemoteLink _phone([Map<String, Object?>? saved]) {
  final prefs = saved ?? <String, Object?>{};
  return RemoteLink(
    lib: P2pLib.open([p2pTestLibrary]),
    pref: (k) => prefs[k],
    savePref: (k, v) async => prefs[k] = v,
  );
}

/// Call the Mac control page's API.
Future<Map<String, Object?>> _page(
  String home,
  String method,
  String path, [
  Map<String, Object?> body = const {},
]) async {
  final uiPort = int.parse(File('$home/ui.port').readAsStringSync());
  final http = HttpClient();
  try {
    final req = await http.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$uiPort$path'),
    );
    if (method == 'POST') {
      req.headers.set('x-maian', '1');
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final r = await req.close();
    return jsonDecode(await utf8.decodeStream(r)) as Map<String, Object?>;
  } finally {
    http.close();
  }
}

Future<(Process, int, StringBuffer)> _serve(String home) async {
  final proc = await Process.start('dart', [
    'run',
    'test/maian_without_keychain.dart',
    'serve',
    '--no-open',
    '--no-notify',
    '--no-announce',
    '--no-usb',
    '--no-trust-loopback',
    '--port',
    '0',
    '--ui-port',
    '0',
    '--udp-port',
    '0',
    '--pin',
    '4821',
    '--home',
    home,
    '--receive-dir',
    '$home-recv',
    // Not this checkout's app: the state reads android/key.properties.
    '--flutter-project',
    '$home-app',
  ], workingDirectory: '../mai_an_mac');
  final out = StringBuffer();
  proc.stdout.transform(utf8.decoder).listen(out.write);
  proc.stderr.transform(utf8.decoder).listen(out.write);
  for (var i = 0; i < 300; i++) {
    if (out.toString().contains('Waiting for the phone')) break;
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  try {
    expect('$out', contains('Received into   $home-recv\n'));
    expect('$out', contains('Phone app from  $home-app\n'));
  } catch (_) {
    proc.kill(ProcessSignal.sigkill); // nobody else holds it yet
    rethrow;
  }
  final relay = Platform.environment['MAIAN_TEST_RELAY'];
  if (relay != null) {
    try {
      await _page(home, 'POST', '/api/remote/relay', {'url': relay});
      final now = (await _page(home, 'GET', '/api/state'))['remote']! as Map;
      expect(now['relay'], relay, reason: 'else it would use n0');
    } catch (_) {
      proc.kill(ProcessSignal.sigkill);
      rethrow;
    }
  }
  final state = await _page(home, 'GET', '/api/state');
  return (proc, state['port']! as int, out);
}

void main() {
  final skip = p2pTestSkip(needsInternet: true);

  test(
    'enroll at home, then reach the Mac through the tunnel',
    () async {
      final tmp = Directory.systemTemp.createTempSync('maian_remote_phone_');
      final (proc, port, out) = await _serve('${tmp.path}/home');
      final prefs = <String, Object?>{};
      final remote = _phone(prefs);
      try {
        // "At home": pair with the PIN, as the phone does on the LAN.
        final lan = CompanionClient(
          '127.0.0.1',
          port: port,
          deviceName: 'Pixel',
        );
        final token = await lan.pair('4821');
        expect(token, isNotNull);
        final ping = await lan.ping();
        final p2p = ping['p2p']! as Map;
        expect(p2p['phone'], isNull);

        await remote.relayFromPing(ping, restart: false); // as the app does
        await remote.enrollIfNeeded(lan, ping);
        expect(remote.macId, p2p['id']);
        expect(remote.enrolled, isTrue);
        // The Mac now holds this phone's key: nothing more to do.
        final again = await lan.ping();
        expect((again['p2p']! as Map)['phone'], remote.myId);

        // "Away": only the tunnel.
        final tport = await remote.ensureRunning();
        expect(tport, isNotNull);
        final away = CompanionClient(
          '127.0.0.1',
          port: tport!,
          authToken: token,
          deviceName: 'Pixel',
        );
        final info = await away.ping(timeout: const Duration(seconds: 30));
        expect(info['authorized'], isTrue);
        expect(remote.carries('127.0.0.1', tport), isTrue);
        expect(remote.pathLabel, isNot('connecting'));
        // No token through the tunnel: loopback, but never trusted.
        final stranger = CompanionClient('127.0.0.1', port: tport);
        expect((await stranger.ping())['authorized'], isFalse);

        // Its first computer is off (a key nobody answers to): this one is
        // dialled at the same time, and reached without waiting for it.
        final real = remote.macId!;
        await remote.stop();
        prefs['companion_p2p_mac'] = remote.lib!.keygen()['id'];
        remote.alsoDial = () => [real];
        final t = Stopwatch()..start();
        final port2 = await remote.ensureRunning();
        expect(remote.dialsAtOnce, 2);
        final info2 = await CompanionClient(
          '127.0.0.1',
          port: port2!,
          authToken: token,
        ).ping(timeout: const Duration(seconds: 15));
        // ignore: avoid_print
        print('Second computer reached in ${t.elapsedMilliseconds} ms');
        expect(info2['authorized'], isTrue);
        expect(remote.peer, real);
      } catch (e) {
        // ignore: avoid_print
        print(out);
        rethrow;
      } finally {
        await remote.stop();
        proc.kill(ProcessSignal.sigint);
        await proc.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            proc.kill(ProcessSignal.sigkill);
            return -1;
          },
        );
        tmp.deleteSync(recursive: true);
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'QR pairing: scan the code, pair from anywhere, then sync over the tunnel',
    () async {
      final tmp = Directory.systemTemp.createTempSync('maian_qr_phone_');
      final home = '${tmp.path}/home';
      final (proc, port, out) = await _serve(home);
      final remote = _phone();
      try {
        final shown = await _page(home, 'POST', '/api/remote/pair');
        expect(shown['svg'], startsWith('<svg'));
        final code = P2pPairCode.parse(shown['text']! as String)!;

        final r = await remote.pair(code, deviceName: 'Pixel');
        final token = r['token']! as String;
        expect(remote.macId, code.id);
        expect(remote.enrolled, isTrue);

        final away = CompanionClient(
          '127.0.0.1',
          port: remote.port!,
          authToken: token,
          deviceName: 'Pixel',
        );
        final info = await away.ping(timeout: const Duration(seconds: 30));
        expect(info['authorized'], isTrue);
        expect((info['p2p']! as Map)['phone'], remote.myId);
        // Used: a second phone with the same code gets nowhere.
        final other = _phone();
        addTearDown(other.stop);
        await expectLater(
          other.pair(code, deviceName: 'Thief'),
          throwsA(isA<P2pError>()),
        );
        final state = await _page(home, 'GET', '/api/state');
        final host = state['remote']! as Map;
        expect(host['error'], contains('refused unpaired key'));
        expect(host['phone'], remote.myId);
      } catch (e) {
        // ignore: avoid_print
        print(out);
        rethrow;
      } finally {
        await remote.stop();
        proc.kill(ProcessSignal.sigint);
        await proc.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            proc.kill(ProcessSignal.sigkill);
            return -1;
          },
        );
        tmp.deleteSync(recursive: true);
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'a relay that does not answer: the phone says so (A7)',
    () async {
      final prefs = <String, Object?>{};
      var now = DateTime.now();
      final lib = P2pLib.open([p2pTestLibrary])!;
      final mac = lib.keygen();
      final remote = RemoteLink(
        lib: lib,
        pref: (k) => prefs[k],
        savePref: (k, v) async => prefs[k] = v,
        clock: () => now,
      );
      prefs['companion_p2p_mac'] = mac['id'];
      prefs['companion_p2p_relay'] = 'http://127.0.0.1:9';
      try {
        expect(await remote.ensureRunning(), isNotNull);
        await remote.maybeCheckRelay();
        expect(remote.relayCheck, isNull, reason: 'too early to tell');
        now = now.add(RemoteLink.relayCheckAfter);
        await remote.maybeCheckRelay();
        expect(remote.relayCheck, containsPair('ok', false));
        expect(
          remote.trouble,
          contains("The relay at http://127.0.0.1:9 doesn't answer"),
        );
        await remote.stop();
        expect(remote.trouble, isNull);
        expect(remote.relayCheck, isNull);
      } finally {
        await remote.stop();
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
