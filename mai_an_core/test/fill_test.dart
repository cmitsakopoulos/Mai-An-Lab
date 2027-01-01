import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.3 H3: one fill loop, which also fills for quality.
void main() {
  late Dev a, b;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
  });
  tearDown(() {
    a.close();
    b.close();
  });

  /// Song [uid] kept on b in its receive folder, with [facts].
  void keptOnB(String uid, String path, FileFacts facts) =>
      b.cat.addFile(b.loc, '/kept/$path', songUid: uid, facts: facts);

  test('missing songs first, then kept copies below the goal', () {
    final one = a.addSong('/m/1.flac', {'title': 'One'});
    final two = a.addSong('/m/2.flac', {'title': 'Two'});
    final three = a.addSong('/m/3.flac', {'title': 'Three'});
    settle([a, b]);
    final u1 = a.uidOf(one), u2 = a.uidOf(two), u3 = a.uidOf(three);
    // b kept Two at AAC 192 and Three at AAC 256.
    keptOnB(u2, '2.m4a', const FileFacts(codec: 'aac', bitrate: 192));
    keptOnB(u3, '3.m4a', const FileFacts(codec: 'aac', bitrate: 256));
    final area = KeptArea(b.loc, '/kept/');

    List<FillWant> want(FormatProfile f) => fillWanted(
      b.cat,
      device: b.uid,
      mode: KeepMode.all,
      target: f,
      kept: area,
    );

    // AAC 256: One is missing, Two is below; Three is there.
    final at256 = want(FormatProfile.aac256);
    expect(at256.map((w) => (w.uid, w.why)), [
      (u1, FillWhy.missing),
      (u2, FillWhy.better),
    ]);
    expect(at256[1].replaces, hasLength(1));
    // Mirror: both kept copies are below the FLAC elsewhere.
    expect(want(FormatProfile.original).map((w) => w.uid), [u1, u2, u3]);
    // AAC 192: nothing to make better, and smaller is not done on its own.
    expect(want(FormatProfile.aac192).map((w) => w.uid), [u1]);
    expect(
      keptAbove(b.cat, device: b.uid, kept: area, target: FormatProfile.aac192),
      0,
      reason: 'Three is an AAC already: a second conversion loses twice',
    );
    // A song with a quality of its own stays in it: Two at 192 although the
    // others are kept as they are, Three as the original although they aren't.
    List<String> own(FormatProfile all, Map<String, FormatProfile> picked) => [
      for (final w in fillWanted(
        b.cat,
        device: b.uid,
        mode: KeepMode.all,
        target: all,
        picked: picked,
        kept: area,
      ))
        w.uid,
    ];
    expect(own(FormatProfile.original, {u2: FormatProfile.aac192}), [u1, u3]);
    expect(own(FormatProfile.aac192, {u3: FormatProfile.original}), [u1, u3]);
    // Without the area nothing is weighed for quality.
    expect(
      fillWanted(
        b.cat,
        device: b.uid,
        mode: KeepMode.all,
        target: FormatProfile.aac256,
      ).map((w) => w.uid),
      [u1],
    );
  });

  test("the device's own files are never replaced", () {
    final one = a.addSong('/m/1.flac', {'title': 'One'});
    settle([a, b]);
    final u1 = a.uidOf(one);
    // b's own MP3 of One, outside the receive folder, and a kept copy.
    b.cat.addFile(
      b.loc,
      '/b/1.mp3',
      songUid: u1,
      facts: const FileFacts(codec: 'mp3', bitrate: 128),
    );
    keptOnB(u1, '1.m4a', const FileFacts(codec: 'aac', bitrate: 128));
    expect(
      fillWanted(
        b.cat,
        device: b.uid,
        mode: KeepMode.all,
        kept: KeptArea(b.loc, '/kept/'),
      ),
      isEmpty,
    );
  });

  test('picked fills only marked songs; nothing better elsewhere: no fill', () {
    final one = a.cat
        .addFile(
          a.loc,
          '/m/1.m4a',
          tags: {'title': 'One'},
          facts: const FileFacts(codec: 'aac', bitrate: 192, duration: 200),
        )
        .songId;
    final two = a.addSong('/m/2.flac', {'title': 'Two'});
    settle([a, b]);
    final u1 = a.uidOf(one), u2 = a.uidOf(two);
    keptOnB(u1, '1.m4a', const FileFacts(codec: 'aac', bitrate: 192));
    keptOnB(u2, '2.m4a', const FileFacts(codec: 'aac', bitrate: 192));
    final area = KeptArea(b.loc, '/kept/');
    // Mirror: One's best anywhere is AAC 192 (what b has), Two's is FLAC.
    expect(
      fillWanted(
        b.cat,
        device: b.uid,
        mode: KeepMode.all,
        kept: area,
      ).map((w) => w.uid),
      [u2],
    );
    expect(
      fillWanted(
        b.cat,
        device: b.uid,
        mode: KeepMode.picked,
        keep: {u1},
        kept: area,
      ),
      isEmpty,
    );
  });

  test('quality numbers', () {
    Map<String, Object?> q(String codec, {int? kbps, int? bits, int? rate}) => {
      'codec': codec,
      'bitrate': kbps,
      'bit_depth': bits,
      'sample_rate': rate,
    };
    expect(
      aboveFormat(q('flac', bits: 16, rate: 44100), FormatProfile.cd),
      isFalse,
    );
    expect(
      aboveFormat(q('flac', bits: 24, rate: 96000), FormatProfile.cd),
      isTrue,
    );
    expect(aboveFormat(q('flac'), FormatProfile.aac256), isTrue);
    expect(aboveFormat(q('aac', kbps: 260), FormatProfile.aac256), isFalse);
    // The quality chosen is the most there is, whatever the file's type.
    expect(aboveFormat(q('mp3', kbps: 320), FormatProfile.aac256), isTrue);
    expect(aboveFormat(q('mp3', kbps: 320), FormatProfile.mp3At192), isTrue);
    expect(aboveFormat(q('mp3', kbps: 192), FormatProfile.mp3At192), isFalse);
    expect(aboveFormat(q('mp3', kbps: 128), FormatProfile.opus160), isFalse);
    expect(aboveFormat(q('flac'), FormatProfile.original), isFalse);
    // Opus counts as the AAC it sounds like.
    expect(aboveFormat(q('flac'), FormatProfile.opus192), isTrue);
    expect(
      aboveFormat({'codec': 'M4A', 'bitrate': 370}, FormatProfile.opus192),
      isTrue,
    );
    expect(aboveFormat(q('mp3', kbps: 320), FormatProfile.opus160), isTrue);
    expect(fileTier(q('opus', kbps: 192)), 256);
    expect(formatTier(FormatProfile.opus192), 256);
    expect(convertsToKeep(q('flac'), FormatProfile.aac256), isTrue);
    expect(convertsToKeep(q('mp3', kbps: 320), FormatProfile.aac256), isTrue);
    expect(convertsToKeep(q('mp3', kbps: 192), FormatProfile.aac256), isFalse);
    expect(convertsToKeep(q('flac'), FormatProfile.original), isFalse);
    expect(variantFormat('aac256'), FormatProfile.aac256);
    expect(variantFormat('aac_192k'), FormatProfile.aac192);
    expect(variantFormat('original'), isNull);
    expect(variantFormat(null), isNull);
  });

  group('planFill', () {
    SongCopy copy(
      String dev, {
      String codec = 'flac',
      int? kbps,
      String? sha,
    }) => SongCopy(
      fileId: dev.hashCode,
      songId: 1,
      device: dev,
      deviceName: dev,
      path: '/m/song.${codec == 'flac' ? 'flac' : 'm4a'}',
      location: 'Music',
      locationKind: 'folder',
      locationUid: 'loc-$dev',
      codec: codec,
      bitrate: kbps,
      size: 1000,
      sha: sha,
    );
    final asked = <String>[];
    StreamDevice dev(String uid, {bool converts = false}) => StreamDevice(
      uid: uid,
      name: uid,
      connected: true,
      fetch: (c, s, n) async {
        asked.add('$uid:raw');
        return (bytes: Uint8List(0), total: 1000);
      },
      fetchConverted: converts
          ? (c, s, n, as) async {
              asked.add('$uid:$as');
              return (bytes: Uint8List(0), total: 500);
            }
          : null,
    );
    setUp(asked.clear);

    test('a converting holder sends the lower res', () async {
      final p = planFill(
        [copy('mac')],
        devices: [dev('mac', converts: true)],
        target: FormatProfile.aac192,
      );
      expect(p.variant, 'aac_192k');
      expect(p.ext, 'aac');
      expect(p.label, 'AAC 192');
      expect(p.sha, isNull);
      expect(p.key, endsWith('.aac_192k.keep'));
      await p.sources.single.fetch(0, 10);
      expect(asked, ['mac:aac_192k']);
    });

    test('a holder that cannot convert sends the file as it is', () {
      final p = planFill(
        [copy('phone', sha: 'x'), copy('mac2', sha: 'x')],
        devices: [dev('phone'), dev('mac2')],
        target: FormatProfile.aac192,
      );
      expect(p.variant, isNull);
      expect(p.sources, hasLength(2), reason: 'every device with the bytes');
    });

    test('a copy already at the target is not converted', () {
      final p = planFill(
        [copy('mac', codec: 'aac', kbps: 192)],
        devices: [dev('mac', converts: true)],
        target: FormatProfile.aac192,
      );
      expect(p.variant, isNull);
    });

    test('no device reachable: says why', () {
      expect(
        () => planFill([copy('mac')], devices: const []),
        throwsA(isA<StreamNotNow>()),
      );
    });

    test('converted facts', () {
      final c = convertedCopy(copy('mac', sha: 'x'), FormatProfile.aac256);
      expect(c.path, '/m/song.m4a');
      expect(c.codec, 'AAC');
      expect(c.bitrate, 256);
      expect(c.sha, isNull);
      expect(c.lossless, isFalse);
    });
  });
}
