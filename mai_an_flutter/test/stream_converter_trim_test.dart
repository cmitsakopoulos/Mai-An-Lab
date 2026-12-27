import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_lab/convert/transcoder.dart';
import 'package:mai_an_lab/stream/stream_converter.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('mai_an_trim'));
  tearDown(() => dir.deleteSync(recursive: true));

  test(
    'the last four distinct requests survive repeated timestamp ties',
    () async {
      final stamp = DateTime.utc(2024);
      var made = 0;
      final conv = StreamConverter(
        dir: Directory('${dir.path}/conv'),
        toAac: (src, dst, kbps, _) async {
          made++;
          File(dst)
            ..writeAsStringSync('aac${File(src).readAsStringSync()}')
            ..setLastModifiedSync(stamp);
          return const TranscodeOutcome.success(
            outputPath: '',
            durationMs: 1,
            inputDurationMs: 1,
          );
        },
      );
      final songs = [
        for (var i = 0; i < 6; i++)
          File('${dir.path}/$i.flac')..writeAsStringSync('$i'),
      ];
      final recent = <int, String>{};
      var misses = 0;
      for (final i in [0, 1, 2, 3, 0, 4, 2, 5, 0, 1, 3, 4, 5]) {
        if (!recent.containsKey(i)) misses++;
        final path = await conv.convert(songs[i].path, FormatProfile.aac256);
        expect(File(path).readAsStringSync(), 'aac$i');
        expect(made, misses);
        recent.remove(i);
        recent[i] = path;
        if (recent.length > 4) recent.remove(recent.keys.first);
        expect(
          conv.dir.listSync().map((e) => e.path),
          unorderedEquals(recent.values),
        );
        for (final p in recent.values) {
          File(p).setLastModifiedSync(stamp);
        }
      }
    },
  );

  test('trim leaves source and staging files alone', () async {
    final cdir = Directory('${dir.path}/conv')..createSync();
    final conv = StreamConverter(
      dir: cdir,
      keep: 2,
      toAac: (src, dst, kbps, _) async {
        File(dst)
          ..writeAsStringSync('aac')
          ..setLastModifiedSync(DateTime.utc(2024));
        return const TranscodeOutcome.success(
          outputPath: '',
          durationMs: 1,
          inputDurationMs: 1,
        );
      },
    );
    final staged = File('${cdir.path}/.other-256.m4a.part.tc-9.part.m4a')
      ..writeAsStringSync('in flight')
      ..setLastModifiedSync(DateTime.utc(2025));
    final a = File('${cdir.path}/original.m4a')
      ..writeAsStringSync('a')
      ..setLastModifiedSync(DateTime.utc(2023));
    final b = File('${dir.path}/b.flac')..writeAsStringSync('b');
    final one = await conv.convert(a.path, FormatProfile.aac256);
    final two = await conv.convert(b.path, FormatProfile.aac256);
    expect(a.readAsStringSync(), 'a');
    expect(staged.readAsStringSync(), 'in flight');
    expect(
      cdir.listSync().map((e) => e.path),
      unorderedEquals([a.path, staged.path, one, two]),
    );
  });
}
