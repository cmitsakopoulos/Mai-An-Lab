// Compile this probe beside the packaged maian binary. It always discovers
// maian-vpn through the same bundle-relative path as a production job.
import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/src/host_vpn.dart';

Future<void> main(List<String> args) async {
  if (args.single == 'preflight' || args.single == 'missing') {
    final guard = HostVpnGuard();
    try {
      final verdict = await guard.check();
      print(
        'VPN ok=${verdict.ok} interface=${verdict.interfaceName} reason=${verdict.reason}',
      );
      if (args.single == 'missing') {
        if (verdict.ok || !verdict.reason.contains('helper is missing')) {
          throw StateError('Expected a missing-helper verdict.');
        }
        try {
          guard.createBoundClient();
        } on StateError {
          return;
        }
        throw StateError('Created an unverified client.');
      }
    } finally {
      await guard.close();
    }
    return;
  }

  // Real sockets, simulated network change and route verdict. No public traffic.
  final ifaces = await NetworkInterface.list(
    includeLoopback: true,
    type: InternetAddressType.IPv4,
  );
  final loop = ifaces.firstWhere((i) => i.addresses.any((a) => a.isLoopback));
  final endpoint = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final dataReceived = Completer<void>(), peerClosed = Completer<void>();
  endpoint.listen((peer) {
    void closed() {
      if (!peerClosed.isCompleted) peerClosed.complete();
    }

    unawaited(peer.done.then<void>((_) {}, onError: (Object _) => closed()));
    peer.listen(
      (bytes) {
        if (args.single == 'dns' && !dataReceived.isCompleted) {
          dataReceived.complete();
        }
        if (args.single == 'transfer') {
          peer.write('HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nmusic');
        }
      },
      onError: (Object error) {
        if (error is! SocketException) throw error;
        closed();
      },
      onDone: () {
        closed();
        peer.destroy();
      },
    );
  });
  late Process monitor;
  final guard = testHostVpnGuard(
    () async => (
      name: loop.name,
      index: loop.index,
      address: '127.0.0.1',
      dns: '127.0.0.1',
      verifiedDns: '',
      endpoint: '',
    ),
    dnsPort: endpoint.port,
    startMonitor: () async => monitor = await Process.start('/bin/sh', [
      '-c',
      'echo READY; read event; echo CHANGED',
    ]),
  );
  try {
    final verdict = await guard.check();
    if (!verdict.ok) throw StateError(verdict.reason);
    final Future<void> operation;
    if (args.single == 'dns') {
      operation = guard.resolveIPv4('fixture.invalid').then((_) {});
    } else if (args.single == 'transfer') {
      operation = guard
          .createBoundClient()
          .getUrl(Uri.parse('http://127.0.0.1:${endpoint.port}/'))
          .then((r) => r.close())
          .then(
            (r) => r.forEach((bytes) {
              if (bytes.isNotEmpty && !dataReceived.isCompleted) {
                dataReceived.complete();
              }
            }),
          );
    } else {
      throw ArgumentError('Unknown fixture case');
    }
    final failed = operation.then((_) => false, onError: (Object e) => true);
    await dataReceived.future.timeout(const Duration(seconds: 5));
    final revoked = guard.verdicts.firstWhere((v) => !v.ok);
    monitor.stdin.writeln('change');
    await revoked.timeout(const Duration(seconds: 2));
    if (!await failed.timeout(const Duration(seconds: 2))) {
      throw StateError('Unfinished operation reported success');
    }
    await peerClosed.future.timeout(const Duration(seconds: 2));
    print(
      '${args.single}: real loopback peer saw closure after simulated loss.',
    );
  } finally {
    await guard.close();
    await endpoint.close();
  }
}
