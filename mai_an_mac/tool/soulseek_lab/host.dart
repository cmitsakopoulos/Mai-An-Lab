// Opt-in Companion entry point with only PIN pairing and the secure lab socket.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../src/home.dart';
import '../../src/server.dart';

Future<void> main(List<String> args) async {
  if (!Platform.isMacOS || args.length != 6) {
    throw ArgumentError(
      'Expected home, TLS directory, engine DLL, staged WAV directory, bind IP and tunnel credential file.',
    );
  }
  final home = MaiAnHome(args[0]);
  final companion = CompanionServer(
    home: home,
    settings: Settings.load(home),
    trustLoopback: false,
    headless: true,
  );
  final tls = SecurityContext()
    ..useCertificateChain('${args[1]}/cert.pem')
    ..usePrivateKey('${args[1]}/key.pem');
  final listener = await HttpServer.bindSecure(
    InternetAddress(args[4]),
    47360,
    tls,
  );
  stdout.writeln(
    'Companion lab ready on ${listener.address.address}:47360. Pairing PIN: ${companion.pin}',
  );
  bool busy = false;
  Future<void> reject(HttpRequest r, int code) async {
    r.response.statusCode = code;
    await r.response.close();
  }

  Future<void> handle(HttpRequest r) async {
    if (r.method == 'POST' && r.uri.path == '/api/v1/pair') {
      final previous = companion.pin;
      await companion.handlePair(r);
      if (companion.pin != previous) {
        stdout.writeln('Pairing PIN: ${companion.pin}');
      }
      return;
    }
    if (r.uri.path != '/lab/session' ||
        !WebSocketTransformer.isUpgradeRequest(r)) {
      return reject(r, 404);
    }
    final auth = r.headers.value('authorization') ?? '';
    bool paired() =>
        auth.startsWith('Bearer ') &&
        companion.keys.check(auth.substring(7))?['kind'] == 'phone';
    if (!paired()) return reject(r, 403);
    if (busy) return reject(r, 409);
    busy = true;
    WebSocket? socket;
    Process? engine;
    Timer? authorization;
    try {
      final ws = socket = await WebSocketTransformer.upgrade(r);
      ws.pingInterval = const Duration(seconds: 3);
      final child = engine = await Process.start(
        'dotnet',
        [args[2], args[3], args[5]],
        environment: {
          'DOTNET_ROLL_FORWARD': 'Major',
          'DOTNET_EnableDiagnostics': '0',
        },
      );
      // A child never survives its controlling socket, including a half-open
      // socket, key revocation, login failure or an exception in the decoder.
      final finished = Completer<void>();
      void end() {
        child.kill(ProcessSignal.sigkill);
        if (!finished.isCompleted) finished.complete();
      }

      authorization = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!paired()) end();
      });
      child.stderr.drain<void>();
      child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (event) {
              if (!finished.isCompleted) ws.add(event);
            },
            onDone: end,
            onError: (Object _) => end(),
          );
      ws.listen(
        (frame) {
          if (frame is! String || frame.length > 4096 || !paired()) {
            end();
            return;
          }
          try {
            final command = jsonDecode(frame);
            if (command is! Map ||
                !{'search', 'download', 'cancel'}.contains(command['method']) ||
                command['id'] is! int) {
              end();
              return;
            }
            // Re-encode so untrusted frame newlines cannot insert commands.
            child.stdin.writeln(jsonEncode(command));
          } catch (_) {
            end();
          }
        },
        onDone: end,
        onError: (Object _) => end(),
      );
      child.stdin.done.catchError((Object _) {
        end();
      });
      await finished.future;
    } finally {
      authorization?.cancel();
      engine?.kill(ProcessSignal.sigkill);
      if (engine != null) await engine.exitCode;
      busy = false;
      await socket?.close(WebSocketStatus.goingAway, 'Host session ended');
    }
  }

  await for (final request in listener) {
    unawaited(
      handle(request).catchError((Object e) {
        stderr.writeln('Companion lab request ended (${e.runtimeType}).');
      }),
    );
  }
}
