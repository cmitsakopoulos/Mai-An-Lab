import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:mai_an_core/tinytag.dart';
import 'package:test/test.dart';

/// The tag reader and writer run on plain Dart (the Mac), not only in
/// Flutter. The full suites stay in mai_an_flutter/test, next to their
/// goldens; this proves the package stands alone.
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('core_tags_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  const meta = TrackMetadata(
    id: '1',
    title: 'Jóga',
    artist: 'Björk',
    album: AlbumMetadata(
      id: 'a',
      album: 'Homogenic',
      artist: 'Björk',
      year: '1997',
      tracktotal: 10,
      disctotal: 1,
      genres: ['Electronic'],
    ),
    tracknumber: 2,
    discnumber: 1,
  );

  for (final name in [
    'tagged.flac',
    'tagged.m4a',
    'covered_opus.m4a',
    'tagged_flac.m4a',
    'fragmented_flac.m4a',
    'id3v24_utf8.mp3',
  ]) {
    test('reads and rewrites $name', () async {
      final f = File('test/fixtures/$name').copySync('${tmp.path}/$name');
      final before = TinyTag.get(f.path);
      expect(before.duration, greaterThan(0));
      await tagFile(f.path, meta);
      final after = TinyTag.get(f.path);
      expect(after.title, 'Jóga');
      expect(after.artist, 'Björk');
      expect(after.album, 'Homogenic');
      expect(after.track, 2);
      expect(after.duration, closeTo(before.duration!, 0.05));
      // As the catalogue sees it.
      final tags = songTagsOf(after);
      expect(tags, containsPair('title', 'Jóga'));
      expect(tags, containsPair('album_artist', 'Björk'));
      expect(tags, containsPair('track_no', 2));
      expect(
        tags.values.whereType<String>().where((v) => v.trim().isEmpty),
        isEmpty,
      );
      final facts = fileFactsOf(after, codec: 'x');
      expect(facts.size, f.lengthSync());
      expect(facts.duration, after.duration);
    });
  }

  test('Opus in an MP4 is read as Opus, before and after tagging', () async {
    final f = File(
      'test/fixtures/covered_opus.m4a',
    ).copySync('${tmp.path}/o.m4a');
    Future<void> check() async {
      final t = TinyTag.get(f.path);
      final q = fileFactsOf(t, codec: 'M4A');
      expect((q.codec, q.sampleRate, q.channels), ('OPUS', 48000, 2));
      expect(q.bitrate, closeTo(192, 8));
    }

    await check();
    await tagFile(f.path, meta);
    await check();
  });

  test('FLAC in an MP4 is read as FLAC, before and after tagging', () async {
    final f = File(
      'test/fixtures/tagged_flac.m4a',
    ).copySync('${tmp.path}/f.m4a');
    void check() {
      final t = TinyTag.get(f.path);
      final q = fileFactsOf(t, codec: 'M4A');
      expect(
        (q.codec, q.sampleRate, q.bitDepth, q.channels),
        ('FLAC', 96000, 24, 2),
      );
      expect(q.bitrate, greaterThan(100));
      final row = {
        'codec': q.codec,
        'bit_depth': q.bitDepth,
        'sample_rate': q.sampleRate,
      };
      expect(isLosslessFile(row), isTrue);
      expect(qualityLabel(row), 'FLAC 24/96');
    }

    check();
    await tagFile(f.path, meta);
    check();
  });

  test('the length of a file in fragments', () {
    final bytes = File('test/fixtures/fragmented_flac.m4a').readAsBytesSync();
    int at(String box) => latin1.decode(bytes).indexOf(box);
    double? length() => TinyTag.get(
      (File('${tmp.path}/l.m4a')..writeAsBytesSync(bytes)).path,
    ).duration;
    expect(length(), 1.0, reason: 'mehd');
    bytes.setAll(at('mehd'), 'free'.codeUnits);
    expect(length() ?? 0, 0);
    // Two seconds in FLAC's own header (the last 32 bits of 36).
    ByteData.sublistView(bytes).setUint32(at('dfLa') + 26, 88200);
    expect(length(), 2.0);
  });

  test('AAC in an MP4 is still AAC', () {
    final q = fileFactsOf(
      TinyTag.get('test/fixtures/tagged.m4a'),
      codec: 'M4A',
    );
    expect((q.codec, q.bitDepth), ('M4A', null));
  });
}
