import 'dart:io';

import 'package:test/test.dart';

import '../src/anew.dart';

/// Skips a song as the player does, while it is still being asked for: with
/// the compiler's fault it is asked for again and again (see anew.dart).
const _program = r'''
import 'dart:async';
import 'anew.dart';

class Dropped implements Exception {
  const Dropped();
}

Future<void> main() async {
  final skipped = Completer<void>();
  Timer(const Duration(milliseconds: 20), skipped.complete);
  var asks = 0;
  Future<int> ask() async {
    if (++asks > 3) return asks;
    await skipped.future;
    throw const Dropped();
  }

  try {
    await anew(ask, again: (e) => e is Dropped && !skipped.isCompleted);
  } on Dropped {
    // As it should be.
  }
  print('asked $asks');
}
''';

void main() {
  test('anew only while it is wanted; other failures come out', () async {
    var tries = 0;
    expect(
      await anew(() async {
        if (++tries < 3) throw const FormatException();
        return tries;
      }, again: (e) => e is FormatException),
      3,
    );
    await expectLater(
      anew(() async => throw StateError('no'), again: (e) => e is Exception),
      throwsStateError,
    );
  });

  test(
    'a compiled build stops too when the song is skipped',
    () async {
      final tmp = Directory.systemTemp.createTempSync('maian_anew_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('src/anew.dart').copySync('${tmp.path}/anew.dart');
      File('${tmp.path}/main.dart').writeAsStringSync(_program);
      final exe = '${tmp.path}/main.exe';
      final made = await Process.run(Platform.resolvedExecutable, [
        'compile',
        'exe',
        '${tmp.path}/main.dart',
        '-o',
        exe,
      ]);
      expect(made.exitCode, 0, reason: '${made.stdout}${made.stderr}');
      final ran = await Process.run(exe, const []);
      expect('${ran.stdout}'.trim(), 'asked 1');
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
