import 'dart:io';

import 'package:test/test.dart';

import 'package:mai_an_core/catalogue.dart' show OpusMp4;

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

  test('MP3 is made too, and only the format wanted stays', () async {
    const opus = FormatProfile.opus192, mp3 = FormatProfile.mp3At256;
    if (ff == null || !ff!.makes(mp3) || !ff!.makes(opus)) {
      return markTestSkipped('needs ffmpeg with Opus and MP3');
    }
    final lite = LiteCopies(Directory('${tmp.path}/formats'));
    final before = await lite.stream('s', flac, ff!, format: opus);
    await before.done;
    final other = await lite.stream('s2', flac, ff!, format: opus);
    await other.done;
    final c = await lite.stream('s', flac, ff!, format: mp3);
    await c.done;
    expect(c.file.path, endsWith('.mp3'));
    final p = await ff!.probeAudio(c.file.path);
    expect((p?.codec, p?.sampleRate), ('mp3', 48000));
    lite.dropOthers('s', mp3);
    expect(before.file.existsSync(), isFalse);
    expect(c.file.existsSync(), isTrue);
    expect(other.file.existsSync(), isTrue, reason: 'another song');
  });

  group('Opus for a listener, sent as it is made', () {
    const opus = FormatProfile.opus192;

    Future<bool> can() async => ff != null && ff!.makes(opus);

    test('its size is known before it is made, and it plays', () async {
      if (!await can()) return markTestSkipped('no ffmpeg with Opus');
      final lite = LiteCopies(Directory('${tmp.path}/opus'));
      final both = await Future.wait([
        lite.stream('s', flac, ff!, format: opus),
        lite.stream('s', flac, ff!, format: opus),
      ]);
      expect(identical(both[0], both[1]), isTrue);
      final c = both[0];
      expect(c.size, OpusMp4.of(4)!.size);
      await c.upTo(2000);
      expect(c.file.lengthSync(), greaterThanOrEqualTo(2000));
      await c.done;
      expect(c.file.lengthSync(), c.size);
      final p = await ff!.probeAudio(c.file.path);
      expect(p?.codec, 'opus');
      expect(p?.durationSeconds, closeTo(4, 0.05));
      // Decodes to its end without a complaint.
      final d = await Process.run(ff!.path, [
        '-v', 'error', '-i', c.file.path, '-f', 'null', '-', //
      ]);
      expect((d.exitCode, '${d.stderr}'), (0, ''));
      // Asked again: the same file, whole.
      final again = await lite.stream('s', flac, ff!, format: opus);
      await again.done;
      expect((again.file.path, again.size), (c.file.path, c.size));
    });

    test('one cut off by a restart is made again', () async {
      if (!await can()) return markTestSkipped('no ffmpeg with Opus');
      final dir = Directory('${tmp.path}/cut');
      final first = await LiteCopies(dir).stream('s', flac, ff!, format: opus);
      await first.done;
      final f = first.file;
      f.writeAsBytesSync(f.readAsBytesSync().sublist(0, 5000));
      File('${f.path}.part').writeAsStringSync('');
      final again = await LiteCopies(dir).stream('s', flac, ff!, format: opus);
      await again.done;
      expect(f.lengthSync(), again.size);
      expect(File('${f.path}.part').existsSync(), isFalse);
    });

    test('a lossy file, whose length can be a guess, is made whole', () async {
      if (!await can()) return markTestSkipped('no ffmpeg with Opus');
      final mp3 = '${tmp.path}/noise.mp3';
      final r = await Process.run(ff!.path, [
        '-v', 'error', '-y', '-i', flac, '-b:a', '320k', mp3, //
      ]);
      if (r.exitCode != 0) return markTestSkipped('no MP3 encoder');
      final lite = LiteCopies(Directory('${tmp.path}/lossy'));
      final c = await lite.stream('m', mp3, ff!, format: opus);
      await c.done;
      expect(c.size, c.file.lengthSync());
      expect((await ff!.probeAudio(c.file.path))?.codec, 'opus');
    });

    test('one to keep is made apart, with the song\'s tags', () async {
      if (!await can()) return markTestSkipped('no ffmpeg with Opus');
      final tagged = '${tmp.path}/tagged.flac';
      await Process.run(ff!.path, [
        ...['-v', 'error', '-y', '-i', flac, '-metadata', 'title=Jóga'],
        ...['-c', 'copy', tagged],
      ]);
      final lite = LiteCopies(Directory('${tmp.path}/kept'));
      final heard = await lite.stream('s', tagged, ff!, format: opus);
      await heard.done;
      final kept = await lite.get('s', tagged, ff!, format: opus);
      expect(kept.path, isNot(heard.file.path));
      expect((await ff!.tags(kept.path))['title'], 'Jóga');
      expect(lite.ready('s', opus)?.path, heard.file.path);
      expect(lite.ready('other', opus), isNull);
      // Every size it offers.
      for (final f in [FormatProfile.opus256, FormatProfile.opus160]) {
        final c = await lite.stream('s', tagged, ff!, format: f);
        await c.done;
        expect(c.size, OpusMp4.of(4, kbps: f.bitrateKbps!)!.size);
      }
    });

    test('what can\'t be converted says so and leaves nothing', () async {
      if (!await can()) return markTestSkipped('no ffmpeg with Opus');
      final bad = '${tmp.path}/bad.flac';
      File(bad).writeAsStringSync('not a song');
      final dir = Directory('${tmp.path}/failed');
      final lite = LiteCopies(dir);
      await expectLater(
        lite.stream('b', bad, ff!, format: opus),
        throwsA(anything),
      );
      expect(
        dir.existsSync() ? dir.listSync() : const <FileSystemEntity>[],
        isEmpty,
      );
    });
  });
}
