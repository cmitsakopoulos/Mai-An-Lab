// One Companion per folder (5.3): a second one on the same files would share
// their databases and take the first one's port file away with it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('a second serve on the same files stops; the first carries on, and one '
      'killed hard leaves nothing in the way', () async {
    final tmp = Directory.systemTemp.createTempSync('one_companion');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final out = StringBuffer();
    Future<(Process, Future<String>)> serve() async {
      final p = await Process.start(Platform.resolvedExecutable, [
        'run',
        'cli/maian.dart',
        'serve',
        '--headless',
        '--no-usb',
        '--no-remote',
        '--no-announce',
        '--sync=independent',
        '--port=0',
        '--ui-port=0',
        '--udp-port=0',
        '--home=${tmp.path}',
        '--receive-dir=${tmp.path}/in',
        // The second one asks the first for its state, which reads the
        // signing key's settings of the app it builds: not this checkout's.
        '--flutter-project=${tmp.path}/app',
      ]);
      p.stdout.transform(utf8.decoder).listen(out.write);
      return (p, p.stderr.transform(utf8.decoder).join());
    }

    final port = File('${tmp.path}/ui.port');
    Future<void> up() async {
      for (var i = 0; i < 300 && !port.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(port.existsSync(), isTrue);
    }

    final (first, _) = await serve();
    addTearDown(() => first.kill(ProcessSignal.sigkill));
    await up();
    for (var i = 0; i < 300 && !'$out'.contains('Waiting for'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // Before the second one asks for the state.
    expect('$out', contains('Phone app from  ${tmp.path}/app\n'));
    final at = port.readAsStringSync();

    final (second, said) = await serve();
    addTearDown(() => second.kill(ProcessSignal.sigkill));
    expect(await second.exitCode, 1);
    expect(await said, contains('already running'));
    expect(port.readAsStringSync(), at);

    // `dart run` is this process itself, so the kill ends the Companion.
    first.kill(ProcessSignal.sigkill);
    await first.exitCode;
    port.deleteSync();
    final (third, _) = await serve();
    addTearDown(() => third.kill(ProcessSignal.sigkill));
    await up();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
