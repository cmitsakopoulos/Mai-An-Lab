import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

/// 5.3 stream quality: each device streams at most its cap; planStream
/// prefers a copy that fits, then converts, then the fewest bytes.
void main() {
  SongCopy copy(
    int file, {
    String device = 'mac',
    String codec = 'flac',
    int? bitDepth,
    int? sampleRate,
    int? bitrate,
    int size = 1000,
    bool here = false,
  }) => SongCopy.fromRow({
    'id': file,
    'song_id': 1,
    'dev': device,
    'device_name': device,
    'path': '/m/$file.${codec == 'flac' ? 'flac' : 'm4a'}',
    'location': 'Music',
    'kind': here ? 'phone' : 'folder',
    'root': null,
    'loc_uid': 'loc-$device',
    'codec': codec,
    'bitrate': bitrate,
    'sample_rate': sampleRate,
    'bit_depth': bitDepth,
    'size': size,
    'duration': 200.0,
    'sha256': 'sha$file',
  }, here: here ? device : 'phone');

  final hiRes = copy(1, bitDepth: 24, sampleRate: 96000, size: 90);
  final aac320 = copy(2, codec: 'aac', bitrate: 320, size: 9);
  final mp3low = copy(3, codec: 'mp3', bitrate: 128, size: 4);
  final aac256 = copy(4, codec: 'aac', bitrate: 256, size: 7);

  final asked = <String>[];
  StreamDevice mac({FormatProfile? cap, bool converts = true}) => StreamDevice(
    uid: 'mac',
    name: 'Studio',
    connected: true,
    cap: cap,
    fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
    fetchConverted: converts
        ? (c, s, n, as) async {
            asked.add('${c.fileId} $as');
            return (bytes: Uint8List(0), total: 0);
          }
        : null,
  );
  setUp(asked.clear);

  StreamPlan plan(
    List<SongCopy> copies,
    StreamDevice d, {
    bool original = false,
    SongCopy? pin,
    Set<String>? can,
  }) => planStream(
    copies,
    devices: [d],
    exists: (_) => true,
    original: original,
    pin: pin,
    can: can,
  );

  test('no cap (unmetered): the best copy, as it is', () {
    final p = plan([hiRes, aac320, mp3low], mac());
    expect((p.copy, p.variant, p.label), (hiRes, null, 'FLAC 24/96'));
  });

  test('a cap converts a copy above it, from the device holding it', () async {
    final p = plan([hiRes], mac(cap: FormatProfile.high));
    expect(
      (p.copy, p.variant, p.label, p.ext),
      (hiRes, 'aac_320k', 'AAC 320', 'aac'),
    );
    expect(p.key, 'sha1.aac_320k');
    expect(p.sha, isNull);
    await p.sources.single.fetch(0, 10);
    expect(asked, ['1 aac_320k']);
    // Every tier, each with its own wire; AAC 256 as 5.3 R7 sent it.
    for (final (f, wire, ext) in [
      (FormatProfile.aac256, 'aac256', 'aac'),
      (FormatProfile.aac192, 'aac_192k', 'aac'),
      (FormatProfile.cd, 'flac_16', 'flac'),
    ]) {
      final q = plan([hiRes], mac(cap: f));
      expect((q.variant, q.ext, q.label), (wire, ext, f.transferLabel));
      expect(variantFormat(q.variant), f);
    }
  });

  test('never upscales: a copy at or below the cap streams as it is', () {
    expect(plan([aac256], mac(cap: FormatProfile.high)).variant, isNull);
    expect(plan([aac320], mac(cap: FormatProfile.high)).variant, isNull);
    expect(plan([aac320], mac(cap: FormatProfile.cd)).variant, isNull);
    final cd = copy(5, bitDepth: 16, sampleRate: 44100);
    expect(plan([cd], mac(cap: FormatProfile.cd)).variant, isNull);
  });

  test('an existing copy at the cap beats converting', () {
    final p = plan([hiRes, aac320], mac(cap: FormatProfile.high));
    expect((p.copy, p.variant), (aac320, null));
    expect(asked, isEmpty);
  });

  test('a copy far below the cap gives way to a conversion, else plays', () {
    final p = plan([hiRes, mp3low], mac(cap: FormatProfile.high));
    expect((p.copy, p.variant), (hiRes, 'aac_320k'));
    // The holder can't convert: the small copy that fits.
    final q = plan([
      hiRes,
      mp3low,
    ], mac(cap: FormatProfile.high, converts: false));
    expect((q.copy, q.variant), (mp3low, null));
    // Nothing fits and nothing converts: the fewest bytes.
    final r = plan([
      hiRes,
      copy(6, bitDepth: 16, sampleRate: 44100, size: 30),
    ], mac(cap: FormatProfile.high, converts: false));
    expect((r.copy!.fileId, r.variant), (6, null));
  });

  test('the original asked for, or a copy pinned, ignores the cap', () {
    expect(
      plan([hiRes], mac(cap: FormatProfile.high), original: true).variant,
      isNull,
    );
    expect(
      plan([hiRes, aac320], mac(cap: FormatProfile.high), pin: hiRes).copy,
      hiRes,
    );
  });

  test('a cap the player can\'t decode isn\'t converted to', () {
    // CD asked, FLAC can't play here: the AAC copy, not a FLAC made for it.
    final p = plan([hiRes, aac320], mac(cap: FormatProfile.cd), can: {'aac'});
    expect((p.copy, p.variant), (aac320, null));
    // Asked for CD and FLAC plays: the hi-res file made into CD quality.
    final r = plan([hiRes, aac320], mac(cap: FormatProfile.cd));
    expect((r.copy, r.variant), (hiRes, 'flac_16'));
    final q = plan(
      [hiRes, mp3low],
      mac(cap: FormatProfile.high),
      can: {'mp3', 'flac'},
    );
    expect((q.copy, q.variant), (mp3low, null));
    expect(
      () => plan([hiRes], mac(cap: FormatProfile.high), can: {'mp3'}),
      throwsA(isA<StreamFailed>()),
    );
  });

  test('the phone\'s own file plays whatever the cap', () {
    final mine = copy(
      7,
      device: 'phone',
      bitDepth: 24,
      sampleRate: 96000,
      here: true,
    );
    final p = plan([mine, aac320], mac(cap: FormatProfile.aac192));
    expect(p.localPath, mine.path);
  });

  test('a device on a free path beats one with a cap (5.3 R8)', () {
    final box = StreamDevice(
      uid: 'box',
      name: 'Box',
      connected: true,
      fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
    );
    final onBox = copy(8, device: 'box', bitDepth: 16, sampleRate: 44100);
    final p = planStream(
      [hiRes, onBox],
      devices: [
        mac(cap: FormatProfile.aac256),
        box,
      ],
      exists: (_) => true,
    );
    expect((p.copy, p.variant), (onBox, null));
  });

  group('the setting', () {
    const dflt = StreamQuality();
    test('unmetered: originals; metered: the dropdown, AAC 320 at first', () {
      expect(dflt.capFor(relayed: false, metered: false), isNull);
      expect(dflt.capFor(relayed: false, metered: true), FormatProfile.high);
      const cd = StreamQuality(metered: FormatProfile.cd);
      expect(cd.capFor(relayed: false, metered: true), FormatProfile.cd);
      const on = StreamQuality(originalsMetered: true);
      expect(on.capFor(relayed: false, metered: true), isNull);
    });

    test('relay only: Optimised (AAC 256), whatever the dropdown', () {
      for (final q in [
        dflt,
        const StreamQuality(originalsMetered: true),
        const StreamQuality(metered: FormatProfile.cd),
      ]) {
        expect(q.capFor(relayed: true, metered: false), FormatProfile.aac256);
        expect(q.capFor(relayed: true, metered: true), FormatProfile.aac256);
      }
      // A lower tier chosen for metered networks stays lower.
      const low = StreamQuality(metered: FormatProfile.aac192);
      expect(low.capFor(relayed: true, metered: true), FormatProfile.aac192);
      expect(low.capFor(relayed: true, metered: false), FormatProfile.aac256);
    });

    test('the player\'s pick wins over the setting', () {
      const orig = StreamQuality(pick: FormatProfile.original);
      expect(orig.capFor(relayed: true, metered: true), isNull);
      const p = StreamQuality(pick: FormatProfile.aac192);
      expect(p.capFor(relayed: false, metered: false), FormatProfile.aac192);
    });

    test('read from settings, with On slow connections carried over', () {
      StreamQuality read(Map<String, Object?> m) =>
          StreamQuality.read((k) => m[k]);
      final none = read({});
      expect(
        (none.originalsMetered, none.metered, none.pick),
        (false, FormatProfile.high, null),
      );
      expect(read({'stream_slow': 'original'}).originalsMetered, isTrue);
      final small = read({'stream_slow': 'small'});
      expect(
        (small.originalsMetered, small.metered),
        (false, FormatProfile.high),
      );
      // Once the switch is stored, the old setting is ignored.
      expect(
        read({
          'stream_slow': 'original',
          'stream_originals_metered': 'false',
        }).originalsMetered,
        isFalse,
      );
      final set = read({
        'stream_originals_metered': 'true',
        'stream_quality_metered': 'aac_192k',
        'stream_quality_override': 'original',
      });
      expect(
        (set.originalsMetered, set.metered, set.pick),
        (true, FormatProfile.aac192, FormatProfile.original),
      );
      // Not a tier offered: the default.
      expect(
        read({'stream_quality_metered': 'hires'}).metered,
        FormatProfile.high,
      );
      expect(
        read({'stream_quality_override': 'aac_256k'}).pick,
        FormatProfile.aac256,
      );
    });

    test('the player\'s list: the setting, the pick, the relay, a pin', () {
      String? ticked(QualityMenu m) => [
        for (final e in m.picks)
          if (e.chosen) e.title,
      ].singleOrNull;
      const set = StreamQuality();
      var m = set.menu(relayed: false, metered: false);
      expect((ticked(m), m.yours, m.setting), ('Original', false, 'Original'));
      m = set.menu(relayed: false, metered: true);
      expect(ticked(m), 'AAC 320');
      expect(m.picks[2].detail, 'Your setting on this network');
      m = set.menu(relayed: true, metered: false);
      expect(ticked(m), 'AAC 256');
      expect(m.picks[3].detail, 'Optimised: only the relay connects now');
      const mine = StreamQuality(pick: FormatProfile.cd);
      m = mine.menu(relayed: false, metered: true);
      expect(
        (ticked(m), m.yours, m.setting),
        ('CD (FLAC 16/44.1)', true, 'AAC 320'),
      );
      expect(m.picks[1].detail, 'Your choice, for the songs after this too');
      m = mine.menu(relayed: false, metered: true, pinned: true);
      expect(ticked(m), isNull);
    });
  });
}
