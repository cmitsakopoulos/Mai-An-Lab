// Called by host_vpn_linux_fixture.py inside two disposable network namespaces.
import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/host_vpn.dart';

Future<void> main(List<String> args) async {
  final guard = HostVpnGuard();
  try {
    final verdict = await guard.check();
    print(
      'VPN ok=${verdict.ok} interface=${verdict.interfaceName} reason=${verdict.reason}',
    );
    if (args.single == 'resolve-drop') {
      if (!verdict.ok) throw StateError(verdict.reason);
      final lost = guard.verdicts.firstWhere((v) => !v.ok);
      final failed = guard
          .resolveIPv4('download.invalid')
          .then((_) => false, onError: (Object _) => true);
      await lost.timeout(const Duration(seconds: 5));
      if (!await failed.timeout(const Duration(seconds: 2))) {
        throw StateError('Revoked lookup returned an address.');
      }
      print('Pending VPN DNS lookup interrupted');
      return;
    }
    if (args.single != 'full') {
      if (verdict.ok || !verdict.reason.contains(args.single)) {
        throw StateError('Unexpected refusal for ${args.single}.');
      }
      return;
    }
    if (!verdict.ok) throw StateError(verdict.reason);
    final client = guard.createBoundClient();
    final uri = Uri.parse('http://download.invalid:8080/music');
    final response = await (await client.getUrl(uri)).close();
    final received = Completer<void>();
    final stream = response.listen((chunk) async {
      if (!received.isCompleted) received.complete();
    });
    final end = stream.asFuture<void>().then<bool>(
      (_) => false,
      onError: (Object _) => true,
    );
    await received.future.timeout(const Duration(seconds: 5));
    final sockets = (await Process.run('ss', ['-tn'])).stdout as String;
    if (!sockets.contains('10.42.0.1')) {
      throw StateError('Missing VPN TCP connection in ss: $sockets');
    }
    final stopped = guard.verdicts.firstWhere((v) => !v.ok);
    print(sockets.trim());
    print('DROP');
    final failure = await stopped.timeout(const Duration(seconds: 2));
    if (!await end.timeout(const Duration(seconds: 2))) {
      throw StateError('Partial response completed.');
    }
    print('Interrupted download: ${failure.reason}');
  } finally {
    await guard.close();
    await stdout.flush();
  }
}
