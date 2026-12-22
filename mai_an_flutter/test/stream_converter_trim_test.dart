// DRAFT for review (shared Dart, changes Android too): StreamConverter's
// trim ignores the hidden staging files both transcode bridges write
// beside the output (`.<name>.<jobId>.part.m4a`).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_lab/convert/transcoder.dart';
import 'package:mai_an_lab/stream/stream_converter.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('mai_an_trim'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a staging file is neither counted nor removed as a kept copy',
      () async {
    final cdir = Directory('${dir.path}/conv')..createSync();
    final conv = StreamConverter(
      dir: cdir,
      keep: 2,
      toAac: (src, dst, kbps) async {
        File(dst).writeAsStringSync('aac');
        return const TranscodeOutcome.success(
          outputPath: '',
          durationMs: 1,
          inputDurationMs: 1,
        );
      },
    );
    final staged = File('${cdir.path}/.other-256.m4a.part.tc-9.part.m4a')
      ..writeAsStringSync('in flight')
      ..setLastModifiedSync(DateTime.now().add(const Duration(hours: 1)));
    final a = File('${dir.path}/a.flac')..writeAsStringSync('a');
    final b = File('${dir.path}/b.flac')..writeAsStringSync('b');
    await conv.convert(a.path, FormatProfile.aac256);
    await conv.convert(b.path, FormatProfile.aac256);
    expect(staged.existsSync(), isTrue);
    final kept = [
      for (final f in cdir.listSync().whereType<File>())
        if (!f.uri.pathSegments.last.startsWith('.')) f,
    ];
    expect(kept, hasLength(2));
  });
}
