import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.0 D2.3: one rule picks the copy that plays.
void main() {
  late Dev a, b, c;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
    c = Dev('c', seed: 3);
  });
  tearDown(() {
    for (final d in [a, b, c]) {
      d.close();
    }
  });

  Map<String, Object?> tags(String t) => {
    'title': t,
    'artist': 'Y',
    'album': 'Z',
  };

  void facts(
    Dev d,
    String path, {
    required String codec,
    int? bitrate,
    int? rate,
    int? bits,
    int? size,
    String? sha,
  }) => d.db.execute(
    'UPDATE files SET codec = ?, bitrate = ?, sample_rate = ?, '
    'bit_depth = ?, size = ?, sha256 = ? WHERE path = ?',
    [codec, bitrate, rate, bits, size, sha, path],
  );

  test('the quality helpers', () {
    expect(audioFormatOf({'codec': 'M4A'}), 'aac');
    expect(audioFormatOf({'codec': 'M4A', 'bit_depth': 16}), 'alac');
    expect(isLosslessFile({'codec': 'flac'}), isTrue);
    expect(isLosslessFile({'codec': 'mp3'}), isFalse);
    expect(
      qualityRank({'codec': 'FLAC', 'bitrate': 900}),
      greaterThan(qualityRank({'codec': 'MP3', 'bitrate': 320})),
    );
    expect(
      qualityLabel({'codec': 'FLAC', 'bit_depth': 24, 'sample_rate': 96000}),
      'FLAC 24/96',
    );
    expect(
      qualityLabel({'codec': 'FLAC', 'bit_depth': 16, 'sample_rate': 44100}),
      'FLAC 16/44.1',
    );
    expect(qualityLabel({'codec': 'MP3', 'bitrate': 320}), 'MP3 320');
  });

  /// One song on three devices: a 24-bit FLAC on b, a 16-bit FLAC on c
  /// with the same bytes as one on a, an MP3 on a.
  (int, List<SongCopy>) household() {
    final song = a.addSong('/a/1.mp3', tags('One'));
    a.addSong('/a/1.flac', tags('One'));
    facts(a, '/a/1.mp3', codec: 'MP3', bitrate: 320, size: 9);
    facts(
      a,
      '/a/1.flac',
      codec: 'FLAC',
      bitrate: 900,
      rate: 44100,
      bits: 16,
      size: 30,
      sha: 'same',
    );
    settle([a, b, c]);
    b.addSong('/b/1.flac', tags('One'));
    facts(
      b,
      '/b/1.flac',
      codec: 'FLAC',
      bitrate: 2800,
      rate: 96000,
      bits: 24,
      size: 110,
      sha: 'big',
    );
    c.addSong('/c/1.flac', tags('One'));
    facts(
      c,
      '/c/1.flac',
      codec: 'FLAC',
      bitrate: 900,
      rate: 44100,
      bits: 16,
      size: 30,
      sha: 'same',
    );
    for (final (d, n) in [(a, 'Phone'), (b, 'Studio'), (c, 'Box')]) {
      sayWhoIAm(
        d.cat,
        uid: d.uid,
        name: n,
        kind: d == a ? 'phone' : 'mac',
        role: d == a
            ? DeviceRole.phone
            : d == c
            ? DeviceRole.server
            : DeviceRole.companion,
      );
    }
    settle([a, b, c]);
    return (song, copiesOf(a.cat, song, here: a.uid));
  }

  test('every copy on every device, best first', () {
    final (_, copies) = household();
    expect(
      [for (final x in copies) x.path],
      ['/b/1.flac', '/a/1.flac', '/c/1.flac', '/a/1.mp3'],
    );
    final top = copies.first;
    expect((top.device, top.deviceName, top.here), (b.uid, 'Studio', false));
    expect((top.label, top.size, top.sha), ('FLAC 24/96', 110, 'big'));
    expect([for (final x in copies) x.here], [false, true, false, true]);
    expect(copies.first.toJson()['label'], 'FLAC 24/96');
  });

  test('the three rules', () {
    final (_, copies) = household();
    final all = {b.uid, c.uid};
    String? pick(CopyRule r, {Set<String> reach = const {}}) =>
        pickCopy(copies, reachable: reach, rule: r).copy?.path;

    expect(pick(CopyRule.best, reach: all), '/b/1.flac');
    expect(pick(CopyRule.here, reach: all), '/a/1.flac');
    expect(pick(CopyRule.smallest, reach: all), '/a/1.mp3');
    // Nothing reachable: the best of its own.
    expect(pick(CopyRule.best), '/a/1.flac');
  });

  test('the same bytes count once; the copy here is kept', () {
    final (_, copies) = household();
    final p = pickCopy(copies, reachable: {b.uid, c.uid});
    expect(
      [for (final x in p.order) x.path],
      ['/b/1.flac', '/a/1.flac', '/a/1.mp3'],
    );
  });

  test('passed over, each with a reason', () {
    final (_, copies) = household();
    final p = pickCopy(
      copies,
      reachable: {c.uid},
      can: {'mp3', 'aac'},
      present: (x) => x.path != '/a/1.mp3',
    );
    expect(p.copy, isNull);
    expect(
      {for (final s in p.skipped) s.copy.path: s.why},
      {
        '/b/1.flac': "Studio isn't reachable",
        '/a/1.flac': "Can't play FLAC here",
        '/c/1.flac': "Can't play FLAC here",
        '/a/1.mp3': "The file isn't there now",
      },
    );
    expect(p.why, "Studio isn't reachable");
    expect(pickCopy(const []).why, 'No copy of it is anywhere');
  });

  test('the quality menu: what plays ticked, the rest with reasons '
      '(5.0 D2.7)', () async {
    final (song, copies) = household();
    final p = pickCopy(
      copies,
      reachable: {b.uid},
      can: {'flac', 'mp3'},
      rule: CopyRule.here,
    );
    final menu = copyChoices(p, here: 'This phone');
    expect(
      [for (final m in menu) (m.title, m.detail, m.chosen, m.why)],
      [
        ('FLAC 16/44.1', '30 B · This phone', true, null),
        ('MP3 320', '9 B · This phone', false, null),
        ('FLAC 24/96', '110 B · Studio · streams', false, null),
        ('FLAC 16/44.1', '30 B · Box · streams', false, "Box isn't reachable"),
      ].map(
        (e) => (e.$1, e.$2.replaceAll(RegExp(r'\d+ B'), '1 kB'), e.$3, e.$4),
      ),
    );
    // Playing another: it is the one ticked.
    final studio = copies.firstWhere((x) => x.path == '/b/1.flac');
    final again = copyChoices(p, playing: studio);
    expect([for (final m in again) m.chosen], [false, false, true, false]);
    expect(
      again[2].toJson(),
      containsPair('detail', '1 kB · Studio · streams'),
    );
    // 5.3 R8: the route, when it isn't plain.
    expect(
      copyChoices(p, routes: {b.uid: 'via Box · slow link'})[2].detail,
      '1 kB · Studio · streams · via Box · slow link',
    );
    expect(sizeLabel(112 * 1000 * 1000), '112 MB');
    expect(sizeLabel(1400 * 1000 * 1000), '1.4 GB');

    // The copy chosen plays, for that play, even when the rule would
    // have chosen another.
    final dev = StreamDevice(
      uid: b.uid,
      name: 'Studio',
      connected: true,
      fetch: (c, s, n) => throw UnimplementedError(),
    );
    final mp3 = copies.firstWhere((x) => x.path == '/a/1.mp3');
    final own = planStream(
      copies,
      devices: [dev],
      metered: false,
      exists: (_) => true,
      pin: mp3,
    );
    expect(own.localPath, '/a/1.mp3');
    final far = planStream(
      copies,
      devices: [dev],
      metered: false,
      exists: (_) => true,
      pin: studio,
    );
    expect((far.copy?.path, far.sources.single.device), ('/b/1.flac', b.uid));

    // 5.3 R7: over a thin link, a lossless copy streams converted from
    // the device holding it, unless chosen in the menu or asked as is.
    final asked = <String>[];
    final thin = StreamDevice(
      uid: b.uid,
      name: 'Studio',
      connected: true,
      slow: true,
      fetch: (c, s, n) => throw UnimplementedError(),
      fetchConverted: (c, s, n, as) async {
        asked.add('${c.path} $as');
        throw UnimplementedError();
      },
    );
    final lite = planStream(
      copies,
      devices: [thin],
      metered: false,
      exists: (_) => false,
    );
    expect(lite.copy?.path, '/b/1.flac');
    expect(
      (lite.variant, lite.label, lite.ext, lite.sha),
      ('aac256', 'AAC 256', 'aac', null),
    );
    expect(lite.key, '${streamKey(lite.copy!)}.aac256');
    await expectLater(
      lite.sources.single.fetch(0, 10),
      throwsUnimplementedError,
    );
    expect(asked, ['/b/1.flac aac256']);
    final asIs = planStream(
      copies,
      devices: [thin],
      metered: false,
      exists: (_) => false,
      original: true,
    );
    expect((asIs.variant, asIs.key), (null, streamKey(asIs.copy!)));
    final chosen = planStream(
      copies,
      devices: [thin],
      metered: false,
      exists: (_) => false,
      pin: studio,
    );
    expect(chosen.variant, isNull);
    // Not thin, or can't convert: as is.
    expect(
      planStream(
        copies,
        devices: [dev],
        metered: false,
        exists: (_) => false,
      ).variant,
      isNull,
    );
    // 5.3 R4: a slow path where no one converts picks as on mobile data.
    final slowOnly = StreamDevice(
      uid: b.uid,
      name: 'Studio',
      connected: true,
      slow: true,
      fetch: (c, s, n) => throw UnimplementedError(),
    );
    b.addSong('/b/1.mp3', tags('One'));
    facts(b, '/b/1.mp3', codec: 'MP3', bitrate: 128, size: 5);
    settle([a, b, c]);
    final more = copiesOf(a.cat, song, here: a.uid);
    expect(more.length, copies.length + 1);
    final small = planStream(
      more,
      devices: [slowOnly],
      metered: false,
      exists: (_) => false,
    );
    expect((small.copy?.path, small.variant), ('/b/1.mp3', null));
    final full = planStream(
      more,
      devices: [dev],
      metered: false,
      exists: (_) => false,
    );
    expect(full.copy?.path, '/b/1.flac');
    // 5.3 R8: a device on a fast path beats a better copy behind a slow
    // one, with its same-bytes twins as fallbacks.
    final box = StreamDevice(
      uid: c.uid,
      name: 'Box',
      connected: true,
      fetch: (c, s, n) => throw UnimplementedError(),
    );
    final route = planStream(
      more,
      devices: [thin, box],
      metered: false,
      exists: (_) => false,
    );
    expect((route.copy?.path, route.variant), ('/c/1.flac', null));
    // Chosen in the menu: as chosen, slow or not.
    expect(
      planStream(
        more,
        devices: [thin, box],
        metered: false,
        exists: (_) => false,
        pin: studio,
      ).copy?.path,
      '/b/1.flac',
    );
    // 5.3 R10: "Stream from first" names the device, when it holds a copy.
    final studioFast = StreamDevice(
      uid: b.uid,
      name: 'Studio',
      connected: true,
      fetch: (c, s, n) => throw UnimplementedError(),
    );
    for (final (uid, dir) in [(b.uid, '/b/'), (c.uid, '/c/')]) {
      final p = planStream(
        more,
        devices: [studioFast, box],
        metered: false,
        exists: (_) => false,
        prefer: uid,
      );
      expect(p.copy?.path, startsWith(dir));
    }
    // A slow path to it gives way to a fast one; unknown devices are ignored.
    expect(
      planStream(
        more,
        devices: [thin, box],
        metered: false,
        exists: (_) => false,
        prefer: b.uid,
      ).copy?.path,
      '/c/1.flac',
    );
    expect(
      planStream(
        more,
        devices: [dev],
        metered: false,
        exists: (_) => false,
        prefer: 'nobody',
      ).copy?.path,
      '/b/1.flac',
    );
  });

  test('a server is a source, never a target', () {
    final (_, copies) = household();
    expect(devicePlays(a.cat, c.uid), isFalse);
    expect(devicePlays(a.cat, b.uid), isTrue);
    expect(devicePlays(a.cat, 'unknown'), isTrue);
    final onServer = pickCopy(copies, plays: devicePlays(a.cat, c.uid));
    expect(onServer.copy, isNull);
    expect(onServer.why, 'Nothing plays on the server');
    // From the phone, the server's copy is fine to fetch.
    expect(
      pickCopy(
        copies,
        reachable: {c.uid},
        can: {'flac'},
      ).order.map((x) => x.path),
      ['/a/1.flac'],
      reason: 'same bytes as the server\'s: the one here costs nothing',
    );
  });

  test('a device answers only for its own files (5.0 D2.4)', () {
    final (song, copies) = household();
    final mine = ownFile(a.cat, here: a.uid, sha: 'same')!;
    expect((mine.path, mine.here), ('/a/1.flac', true));
    // c holds the same bytes, but a answers for its own file only.
    expect(ownFile(c.cat, here: c.uid, sha: 'same')!.path, '/c/1.flac');
    expect(ownFile(a.cat, here: a.uid, sha: 'big'), isNull);
    final theirs = copies.firstWhere((x) => x.device == b.uid);
    expect(theirs.locationUid, 'loc-b');
    expect(
      ownFile(
        b.cat,
        here: b.uid,
        loc: theirs.locationUid,
        path: theirs.path,
      )!.sha,
      'big',
    );
    expect(
      ownFile(a.cat, here: a.uid, loc: 'loc-b', path: '/b/1.flac'),
      isNull,
      reason: 'b\'s file, named on a',
    );
    expect(ownFile(a.cat, here: a.uid), isNull);
    expect(song, isPositive);
  });

  test('byte ranges', () {
    expect(parseByteRange(null, 100), isNull);
    expect(parseByteRange('bytes=-', 100), isNull);
    expect(parseByteRange('items=0-1', 100), isNull);
    expect(parseByteRange('bytes=0-9', 100), (start: 0, end: 9));
    expect(parseByteRange('bytes=90-', 100), (start: 90, end: 99));
    expect(parseByteRange('bytes=-10', 100), (start: 90, end: 99));
    expect(parseByteRange('bytes=-500', 100), (start: 0, end: 99));
    expect(parseByteRange('bytes=50-500', 100), (start: 50, end: 99));
    expect(parseByteRange('bytes=100-', 100), unsatisfiable);
    expect(parseByteRange('bytes=9-3', 100), unsatisfiable);
  });
}
