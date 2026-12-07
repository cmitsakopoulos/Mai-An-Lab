import 'dart:io';

import 'package:test/test.dart';

import '../src/ffmpeg.dart';

void main() {
  test('cover arguments fit, never enlarge, write one JPEG', () {
    final a = coverJpegArgs('in.png', 'out.jpg', max: 320);
    expect(a.last, 'out.jpg');
    expect(a.join(' '), contains("scale='min(320,iw)':'min(320,ih)'"));
    expect(a.join(' '), contains('force_original_aspect_ratio=decrease'));
    expect(a, containsAllInOrder(['-frames:v', '1']));
  });

  group('with ffmpeg', () {
    Ffmpeg? ff;
    late Directory tmp;
    setUpAll(() async {
      ff = await Ffmpeg.find();
      tmp = Directory.systemTemp.createTempSync('cover_jpeg');
    });
    tearDownAll(() => tmp.deleteSync(recursive: true));

    Future<String> make(String name, String size) async {
      final p = '${tmp.path}/$name';
      final r = await Process.run(ff!.path, [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=c=red:s=$size',
        '-frames:v',
        '1',
        p,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return p;
    }

    Future<String> dims(String p) async {
      final r = await Process.run(ff!.probe!, [
        '-v',
        'error',
        '-select_streams',
        'v:0',
        '-show_entries',
        'stream=width,height,codec_name',
        '-of',
        'csv=p=0',
        p,
      ]);
      return '${r.stdout}'.trim();
    }

    test('a large PNG becomes a 320 px JPEG, aspect kept', () async {
      if (ff == null || ff!.probe == null) return markTestSkipped('no ffmpeg');
      final src = await make('big.png', '1000x500');
      final out = '${tmp.path}/big.jpg';
      expect(await ff!.coverJpeg(src, out), isTrue);
      expect(await dims(out), 'mjpeg,320,160');
    });

    test('a small image is not enlarged', () async {
      if (ff == null || ff!.probe == null) return markTestSkipped('no ffmpeg');
      final src = await make('small.jpg', '100x80');
      final out = '${tmp.path}/small_out.jpg';
      expect(await ff!.coverJpeg(src, out), isTrue);
      expect(await dims(out), 'mjpeg,100,80');
    });

    test('not an image: false, nothing left behind', () async {
      if (ff == null) return markTestSkipped('no ffmpeg');
      final src = File('${tmp.path}/junk.png')..writeAsStringSync('no');
      final out = '${tmp.path}/junk.jpg';
      expect(await ff!.coverJpeg(src.path, out), isFalse);
      expect(File(out).existsSync(), isFalse);
    });
  });
}
