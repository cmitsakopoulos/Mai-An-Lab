import 'dart:io';

import 'package:test/test.dart';

import '../src/ffmpeg.dart';
import '../src/lite_copies.dart';

/// 5.3 R7: a song converted once to AAC 256 for a thin link.
void main() {
  late Directory tmp;
  Ffmpeg? ff;
  late String flac;

  setUpAll(() async {
    ff = await Ffmpeg.find();
    tmp = Directory.systemTemp.createTempSync('maian_lite_');
    if (ff == null) return;
    flac = '${tmp.path}/noise.flac';
    final r = await Process.run(ff!.path, [
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'anoisesrc=d=4:c=pink:r=96000:a=0.25',
      '-ac',
      '2',
      '-c:a',
      'flac',
      flac,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));

  test('converts once, smaller, shared by asks at once', () async {
    if (ff == null) return markTestSkipped('no ffmpeg');
    final lite = LiteCopies(Directory('${tmp.path}/lite'));
    final both = await Future.wait([
      lite.get('abc', flac, ff!),
      lite.get('abc', flac, ff!),
    ]);
    expect(both[0].path, both[1].path);
    expect(both[0].path, endsWith('/lite/abc.m4a'));
    expect(both[0].lengthSync(), lessThan(File(flac).lengthSync()));
    final again = await lite.get('abc', flac, ff!);
    expect(again.path, both[0].path);
    expect(
      Directory('${tmp.path}/lite').listSync().whereType<File>().length,
      1,
    );
  });

  test('past the cap, the least recently used go', () async {
    if (ff == null) return markTestSkipped('no ffmpeg');
    final lite = LiteCopies(Directory('${tmp.path}/capped'), capBytes: 1);
    final a = await lite.get('a', flac, ff!);
    final b = await lite.get('f/b', flac, ff!);
    expect(a.existsSync(), isFalse);
    expect(b.existsSync(), isTrue);
    expect(b.path, endsWith('/capped/f_b.m4a'));
  });
}
