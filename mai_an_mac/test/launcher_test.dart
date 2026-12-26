// Exercise the generated entry point only, with no build, network or UI.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final builder = File('tool/make_app.sh').readAsStringSync();
  final launcher = builder
      .split("<<'LAUNCH'\n")
      .last
      .split('\nLAUNCH\n')
      .first
      .replaceAll('@DEFAULTS@', '');
  for (final state in [
    'matching',
    'login',
    'changed',
    'multiple',
    'error',
    'hidden',
    'slow',
    'invalid',
    'cold',
  ]) {
    test(
      'launcher handles $state listener',
      () async {
        expect(launcher, startsWith('#!/bin/bash\nRES='));
        expect(launcher, isNot(contains('/api/')));
        expect(launcher, isNot(contains(RegExp(r'\bkill\b'))));
        final dir = await Directory.systemTemp.createTemp('launcher fixture ');
        addTearDown(() => dir.delete(recursive: true));
        final bin = Directory('${dir.path}/bin')..createSync();
        for (final name in ['dirname', 'cat', 'mkdir']) {
          Link(
            '${bin.path}/$name',
          ).createSync(name == 'dirname' ? '/usr/bin/dirname' : '/bin/$name');
        }
        Future<void> stub(String name, String body) async {
          final file = File('${bin.path}/$name')
            ..writeAsStringSync('#!/bin/bash\n$body\n');
          expect((await Process.run('chmod', ['700', file.path])).exitCode, 0);
        }

        await stub('lsof', r'''
if [[ "$*" == "-nP -t -iTCP:12345 -sTCP:LISTEN" ]]; then
  case "$mode" in
    multiple) echo 11; echo 22 ;;
    error) exit 2 ;;
    hidden|slow|cold) exit 1 ;;
    *) echo 11 ;;
  esac
elif [[ "$*" == "-nP -a -p 11 -d txt -t $HOME/Resources/maian" && "$mode" != changed ]]; then
  echo 11
else
  exit 2
fi''');
        await stub('curl', r'''
[[ "$*" == *"http://127.0.0.1:12345/" ]] || exit 2
case "$mode" in cold) exit 7 ;; slow) exit 28 ;; *) exit 0 ;; esac''');
        await stub('open', r'echo opened >> "$HOME/events"');
        await stub('osascript', r'echo refused >> "$HOME/events"');
        await stub('nohup', r'echo "$*" >> "$HOME/events"');
        Directory('${dir.path}/Resources').createSync();
        final script = File('${bin.path}/launch')..writeAsStringSync(launcher);
        final events = File('${dir.path}/events')..createSync();
        File(
          '${dir.path}/ui.port',
        ).writeAsStringSync(state == 'invalid' ? '12345/other' : '12345');
        final silent = state == 'login' || state == 'cold';
        final result = await Process.run(
          '/bin/bash',
          [script.path, if (silent) '--no-open'],
          environment: {
            'HOME': dir.path,
            'MAIAN_HOME': dir.path,
            'PATH': bin.path,
            'mode': state,
          },
          includeParentEnvironment: false,
        ).timeout(const Duration(seconds: 5));
        if (state == 'cold') {
          for (var n = 0; n < 100 && events.lengthSync() == 0; n++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
        final expected = switch (state) {
          'cold' => '${dir.path}/Resources/maian serve --no-open',
          'matching' => 'opened',
          'login' => '',
          _ => 'refused',
        };
        expect(
          result.exitCode,
          expected == 'refused' ? 1 : 0,
          reason: result.stderr.toString(),
        );
        expect(events.readAsStringSync().trim(), expected);
      },
      skip: Platform.isMacOS || Platform.isLinux ? false : 'Bash launcher',
    );
  }
}
