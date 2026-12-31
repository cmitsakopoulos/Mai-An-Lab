// However it is stopped, no Companion is left running (5.3 fixes E1).
@TestOn('linux || mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

late Directory _tmp;

Future<Process> _maian(List<String> args) async {
  final p = await Process.start(Platform.resolvedExecutable, [
    'run',
    'cli/maian.dart',
    ...args,
    '--home=${_tmp.path}',
  ]);
  addTearDown(() => p.kill(ProcessSignal.sigkill));
  return p;
}

File get _port => File('${_tmp.path}/ui.port');

Future<(Process, StringBuffer)> _serve({int uiPort = 0}) async {
  final p = await _maian([
    'serve',
    '--headless',
    '--no-usb',
    '--no-remote',
    '--no-announce',
    '--sync=independent',
    '--port=0',
    '--ui-port=$uiPort',
    '--udp-port=0',
    '--receive-dir=${_tmp.path}/in',
  ]);
  final said = StringBuffer();
  p.stdout.transform(utf8.decoder).listen(said.write);
  p.stderr.transform(utf8.decoder).listen(said.write);
  return (p, said);
}

Future<void> _up(StringBuffer said) async {
  for (var i = 0; i < 300 && !'$said'.contains('Waiting for'); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  expect('$said', contains('Waiting for'));
}

Future<(int, String)> _quit([String word = 'quit']) async {
  final p = await _maian([word]);
  final out = p.stdout.transform(utf8.decoder).join();
  final err = p.stderr.transform(utf8.decoder).join();
  return (await p.exitCode, '${await out}${await err}');
}

void main() {
  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('stops');
    addTearDown(() => _tmp.deleteSync(recursive: true));
  });
  const soon = Duration(seconds: 20);

  test(
    'maian quit waits for the end; again says it is not running',
    () async {
      final (p, said) = await _serve();
      await _up(said);
      final (code, text) = await _quit();
      expect(code, 0, reason: text);
      expect(text, contains('Stopped.'));
      // Already gone when quit says so.
      expect(await p.exitCode.timeout(const Duration(seconds: 1)), 0);
      expect((await _quit('stop')).$2, contains('not running'));
      // The first test here also waits for the program to be compiled.
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('its port file is gone: quit still finds it', () async {
    final (p, said) = await _serve();
    await _up(said);
    _port.deleteSync();
    expect((await _quit()).$1, 0);
    await p.exitCode.timeout(const Duration(seconds: 1));
  });

  test(
    'paused with Ctrl-Z: quit ends it',
    () async {
      final (p, said) = await _serve();
      await _up(said);
      p.kill(ProcessSignal.sigstop);
      expect((await _quit()).$1, 0);
      await p.exitCode.timeout(const Duration(seconds: 1));
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test('the page cannot start: the rest does not stay behind', () async {
    final taken = <ServerSocket>[];
    addTearDown(() => Future.wait([for (final s in taken) s.close()]));
    var base = 0;
    // Five in a row, all the page tries.
    while (taken.length < 5) {
      for (final s in taken) {
        await s.close();
      }
      taken.clear();
      try {
        for (var i = 0; i < 5; i++) {
          final s = await ServerSocket.bind(
            InternetAddress.loopbackIPv4,
            i == 0 ? 0 : base + i,
          );
          taken.add(s);
          if (i == 0) base = s.port;
        }
      } on Object {
        continue;
      }
    }
    final (p, said) = await _serve(uiPort: base);
    expect(await p.exitCode.timeout(soon), 1);
    expect('$said', contains('No free UI port'));
  });

  test('a stuck server ends after a signal, at once after two', () async {
    final script = File('test/helpers/stuck.dart').absolute.path;
    Future<(Process, Stopwatch)> stuck() async {
      final p = await Process.start(Platform.resolvedExecutable, [
        'run',
        script,
      ]);
      addTearDown(() => p.kill(ProcessSignal.sigkill));
      await p.stdout
          .transform(utf8.decoder)
          .firstWhere((s) => s.contains('stuck'));
      return (p, Stopwatch()..start());
    }

    final (one, t1) = await stuck();
    one.kill();
    expect(await one.exitCode.timeout(soon), 0);
    expect(t1.elapsedMilliseconds, inInclusiveRange(1500, 6000));

    final (two, t2) = await stuck();
    two.kill();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    two.kill(ProcessSignal.sigint);
    expect(await two.exitCode.timeout(soon), 0);
    expect(t2.elapsedMilliseconds, lessThan(1500));
  });
}
