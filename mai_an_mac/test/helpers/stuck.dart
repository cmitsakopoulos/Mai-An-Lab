// A program whose main isolate never gets to its signals (stops_test.dart).
import 'dart:io';

import '../../src/stop_guard.dart';

void main() async {
  await StopGuard.start(after: const Duration(seconds: 2));
  ProcessSignal.sigterm.watch().listen((_) {});
  stdout.writeln('stuck');
  await stdout.flush();
  while (true) {}
}
