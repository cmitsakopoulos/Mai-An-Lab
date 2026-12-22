import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'os/os.dart';

/// Makes sure a stop ends the process (5.3 fixes E1). It runs in an isolate
/// of its own, so it works while the server is busy or stuck: [grace] after
/// the first signal, or after [stopping], the process ends whatever is still
/// open; a second signal ends it at once. The databases are safe either way
/// (SQLite rolls an unfinished change back).
class StopGuard {
  StopGuard._(this._to);

  final SendPort _to;

  static const grace = Duration(seconds: 10);

  static Future<StopGuard> start({Duration after = grace}) async {
    final ready = ReceivePort();
    await Isolate.spawn(_run, (
      ready.sendPort,
      after,
      HostOs.current.watchesSigterm,
    ));
    return StopGuard._(await ready.first as SendPort);
  }

  /// The server started to stop: the clock runs.
  void stopping() => _to.send(null);

  static void _run((SendPort, Duration, bool) arg) {
    final (ready, grace, sigterm) = arg;
    Timer? end;
    void begin() => end ??= Timer(grace, () {
      stderr.writeln('Still busy after ${grace.inSeconds} s: ended anyway');
      // 0: asked for, so a service isn't started again.
      exit(0);
    });
    var signals = 0;
    void signalled(ProcessSignal _) {
      if (++signals > 1) exit(0);
      begin();
    }

    ProcessSignal.sigint.watch().listen(signalled);
    if (sigterm) ProcessSignal.sigterm.watch().listen(signalled);
    ready.send((ReceivePort()..listen((_) => begin())).sendPort);
  }
}
