import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';

class _LoopbackPairing extends CompanionLabPairing {
  _LoopbackPairing(this.socket) : super('127.0.0.1', Uint8List.fromList([1]));

  final WebSocket socket;

  @override
  Future<WebSocket> open({bool live = false}) async => socket;
}

void main() {
  late Socket hostTcp;
  late WebSocket phone, host;
  late CompanionLabEngine engine;

  setUp(() async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = listener.first;
    final connected = await Socket.connect(listener.address, listener.port);
    hostTcp = await accepted;
    await listener.close();
    host = WebSocket.fromUpgradedSocket(hostTcp, serverSide: true);
    phone = WebSocket.fromUpgradedSocket(connected, serverSide: false);
    final pair = _LoopbackPairing(phone);
    engine = CompanionLabEngine(pair, Directory.systemTemp, live: true);
    addTearDown(() async {
      hostTcp.destroy();
      connected.destroy();
      await engine.disconnect();
      pair.dispose();
    });
  });

  Future<void> connect() => engine.connect(
    username: '',
    password: '',
    listenPort: 0,
    networkId: 'companion',
  );

  Future<void> start() {
    host.add(
      jsonEncode({'kind': 'ready', 'apiVersion': 2, 'network': 'public'}),
    );
    return connect();
  }

  test(
    'the same public session survives eight seconds without a LAN pong',
    () async {
      final resumed = Completer<void>();
      final commands = host.listen((line) {
        final command = jsonDecode(line as String) as Map;
        if (command['method'] == 'search') {
          host.add(jsonEncode({'kind': 'searchDone', 'id': command['id']}));
          resumed.complete();
        }
      });
      await start();
      commands.pause();
      // Exceeds both rounds of the previous three-second Dart ping interval.
      await Future<void>.delayed(const Duration(seconds: 8));
      commands.resume();
      await engine.search('after stall').drain<void>();
      await resumed.future.timeout(const Duration(seconds: 2));
    },
  );

  test('an abrupt TCP EOF is a recoverable LAN interruption', () async {
    await start();
    final ended = engine.ended.first;
    hostTcp.destroy();
    expect((await ended).reason, EngineEndReason.network);
  });

  test('a local ping timeout is recoverable', () async {
    await start();
    final ended = engine.ended.first;
    // The host has no reader and cannot answer a ping.
    phone.pingInterval = const Duration(milliseconds: 75);
    expect((await ended).reason, EngineEndReason.network);
  });

  test('the Mac heartbeat timeout is recoverable', () async {
    await start();
    final ended = engine.ended.first;
    unawaited(host.close(1011, 'keepalive ping timeout'));
    expect((await ended).reason, EngineEndReason.network);
  });

  test('an explicit iPhone disconnect emits no recoverable loss', () async {
    unawaited(host.drain<void>());
    await start();
    final ends = <EngineEnd>[];
    final subscription = engine.ended.listen(ends.add);
    await engine.disconnect();
    await host.done;
    await Future<void>.delayed(Duration.zero);
    await subscription.cancel();
    expect(ends, isEmpty);
  });

  test('invalid Mac responses are terminal', () async {
    await start();
    final ended = engine.ended.first;
    host.add('invalid response');
    expect((await ended).reason, EngineEndReason.died);
  });

  for (final (code, detail) in [
    (1000, 'Stopped on the Mac.'),
    (1001, ''),
    (1008, 'The Mac VPN disconnected or changed.'),
  ]) {
    test('explicit Mac close $code requires a new session', () async {
      await start();
      final ended = engine.ended.first;
      unawaited(host.close(code, detail));
      final end = await ended;
      expect(end.reason, EngineEndReason.disconnected);
      expect(
        end.message,
        detail.isEmpty ? 'The Mac ended the session.' : detail,
      );
    });
  }

  test('unknown Mac close details stay private', () async {
    await start();
    final ended = engine.ended.first;
    unawaited(host.close(1008, 'fixture private detail'));
    final end = await ended;
    expect(end.reason, EngineEndReason.disconnected);
    expect(end.message, 'The Mac ended the session.');
  });

  for (final (reason, message) in [
    ('kicked', 'The account connected elsewhere.'),
    ('login', 'Soulseek rejected the account.'),
    ('network', 'The protected Soulseek session ended.'),
  ]) {
    test('a Mac engine $reason failure is terminal', () async {
      await start();
      final ended = engine.ended.first;
      host.add(
        jsonEncode({'kind': 'ended', 'reason': reason, 'message': message}),
      );
      final end = await ended;
      expect(
        end.reason,
        reason == 'kicked'
            ? EngineEndReason.kicked
            : EngineEndReason.disconnected,
      );
      expect(end.message, message);
    });
  }

  test('a login refusal before ready retains the Mac explanation', () async {
    const message = 'Soulseek rejected the account entered on the Mac.';
    host.add(
      jsonEncode({'kind': 'ended', 'reason': 'login', 'message': message}),
    );
    await expectLater(
      connect(),
      throwsA(
        isA<SoulseekEngineException>().having(
          (error) => error.message,
          'message',
          message,
        ),
      ),
    );
  });
}
