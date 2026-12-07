import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

FileSystemException busy() =>
    const FileSystemException('rename', '/x', OSError('Resource busy', 16));

void main() {
  test('a busy file system is tried again, then it works', () {
    var n = 0;
    final r = retryFsSync(() {
      if (++n < 3) throw busy();
      return 'done';
    });
    expect(r, 'done');
    expect(n, 3);
  });

  test('another error is thrown at once', () {
    var n = 0;
    expect(
      () => retryFsSync<void>(() {
        n++;
        throw const FileSystemException(
          'rename',
          '/x',
          OSError('No such file or directory', 2),
        );
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(n, 1);
    expect(
      () => retryFsSync<void>(() => throw StateError('x')),
      throwsStateError,
    );
  });

  test('it gives up after four tries', () async {
    var n = 0;
    await expectLater(
      retryFs<void>(() async {
        n++;
        throw busy();
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(n, 4);
  });

  test('a real rename and delete', () {
    final d = Directory.systemTemp.createTempSync('fs_retry');
    try {
      final f = File('${d.path}/a')..writeAsStringSync('x');
      final g = renameFileRetrying(f, '${d.path}/b');
      expect(g.readAsStringSync(), 'x');
      deleteRetrying(g);
      expect(g.existsSync(), isFalse);
    } finally {
      d.deleteSync(recursive: true);
    }
  });
}
