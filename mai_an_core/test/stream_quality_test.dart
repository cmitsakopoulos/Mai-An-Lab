import 'dart:convert';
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
  StreamDevice mac({
    FormatProfile? cap,
    bool converts = true,
    FormatProfile optimised = FormatProfile.opus192,
    FormatProfile? sends,
  }) => StreamDevice(
    uid: 'mac',
    name: 'Studio',
    connected: true,
    cap: cap,
    optimised: optimised,
    sends: sends,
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
      (FormatProfile.mp3At256, 'mp3_256k', 'mp3'),
      (FormatProfile.opus160, 'opus_160k', 'mp4'),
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

  test('a device whose drive is away is asked for its smaller copy (5.3)', () {
    var now = DateTime(2027);
    final away = SmallerFor(now: () => now);
    StreamPlan plan() =>
        planStream([hiRes], devices: away.of([mac()]), exists: (_) => false);
    expect((plan().variant, away.noted), (null, 0));
    away.note('mac');
    expect((plan().variant, away.noted), ('opus_192k', 1));
    now = now.add(SmallerFor.lasts);
    expect(plan().variant, isNull);

    // Not a "no" that ends it for good, whichever way it is wrapped.
    const e = StreamSmaller('away');
    expect(StreamNotNow.by(e), isTrue);
    expect(StreamSmaller.by(const StreamFailed('x', cause: e)), isTrue);
    expect(StreamSmaller.by(const StreamNotNow('x')), isFalse);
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

  group('a smaller copy', () {
    const small = StreamQuality.optimised;

    test('is Opus 192 from a device that makes it, else AAC 256', () async {
      final p = plan([hiRes], mac(cap: small));
      expect(
        (p.variant, p.label, p.ext, p.optimised),
        ('opus_192k', 'Opus 192', 'mp4', true),
      );
      expect(p.key, 'sha1.opus_192k');
      await p.sources.single.fetch(0, 10);
      expect(asked, ['1 opus_192k']);
      final q = plan([hiRes], mac(cap: small, sends: FormatProfile.aac256));
      expect(
        (q.variant, q.label, q.ext, q.optimised),
        ('aac256', 'AAC 256', 'aac', true),
      );
      expect(plan([hiRes], mac()).optimised, isFalse);
    });

    test('makes an AAC or MP3 smaller too, when it is above the choice', () {
      expect(
        plan([aac320], mac(cap: FormatProfile.aac192)).variant,
        'aac_192k',
      );
      expect(
        plan([aac320], mac(cap: FormatProfile.mp3At192)).variant,
        'mp3_192k',
      );
      expect(plan([aac320], mac(cap: small)).variant, 'opus_192k');
      // At or below it, it goes as it is.
      expect(plan([aac256], mac(cap: small)).variant, isNull);
      expect(plan([aac320], mac(cap: FormatProfile.high)).variant, isNull);
      // The lossless file is what a copy is made from.
      final both = plan([hiRes, aac320], mac(cap: small));
      expect((both.copy, both.variant), (hiRes, 'opus_192k'));
      // One of 128 isn't.
      expect(plan([hiRes, mp3low], mac(cap: small)).variant, 'opus_192k');
    });

    test('goes only to a player that plays it', () {
      expect(
        plan([hiRes, mp3low], mac(cap: small), can: {'mp3', 'aac'}).copy,
        mp3low,
      );
      expect(
        plan([hiRes], mac(cap: small), can: {'opus', 'flac'}).variant,
        'opus_192k',
      );
      expect(
        plan(
          [hiRes],
          mac(cap: FormatProfile.mp3At320),
          can: {'mp3', 'flac'},
        ).variant,
        'mp3_320k',
      );
    });
  });

  group('the setting', () {
    const dflt = StreamQuality();
    const small = StreamQuality.optimised;

    test('Wi-Fi: originals; mobile data or the relay: the default', () {
      expect(dflt.capFor(relayed: false, metered: false), isNull);
      expect(dflt.capFor(relayed: false, metered: true), small);
      expect(dflt.capFor(relayed: true, metered: false), small);
      const on = StreamQuality(
        smaller: FormatProfile.mp3At320,
        onMetered: FormatProfile.original,
      );
      expect(on.capFor(relayed: false, metered: true), isNull);
      expect(on.capFor(relayed: true, metered: true), FormatProfile.mp3At320);
    });

    test('one for each network, and the relay takes the one for data', () {
      const q = StreamQuality(
        unmetered: FormatProfile.high,
        onMetered: FormatProfile.opus160,
      );
      expect(q.capFor(relayed: false, metered: false), FormatProfile.high);
      expect(q.capFor(relayed: false, metered: true), FormatProfile.opus160);
      expect(q.capFor(relayed: true, metered: false), FormatProfile.opus160);
    });

    test('the player\'s pick wins over the setting', () {
      const orig = StreamQuality(pick: FormatProfile.original);
      expect(orig.capFor(relayed: true, metered: true), isNull);
      const p = StreamQuality(pick: small);
      expect(p.capFor(relayed: false, metered: false), small);
    });

    test('read from settings, those from before among them', () {
      StreamQuality read(Map<String, Object?> m, {bool iphone = false}) =>
          StreamQuality.read((k) => m[k], iphone: iphone);
      final none = read({});
      expect(
        (none.smaller, none.unmetered, none.onMetered, none.pick),
        (small, FormatProfile.original, null, null),
      );
      const original = FormatProfile.original;
      expect(read({'stream_slow': 'original'}).onMetered, original);
      expect(read({'stream_slow': 'small'}).onMetered, isNull);
      expect(read({'stream_originals_metered': 'true'}).onMetered, original);
      expect(
        read({
          'stream_slow': 'original',
          'stream_originals_metered': 'false',
        }).onMetered,
        isNull,
      );
      // Once a type is stored, the switch is ignored.
      expect(
        read({
          'stream_originals_metered': 'true',
          'stream_format_metered': 'default',
        }).onMetered,
        isNull,
      );
      final set = read({
        'smaller_format': 'mp3_256k',
        'stream_format': 'aac_320k',
        'stream_format_metered': 'opus_160k',
      });
      expect(
        (set.smaller, set.unmetered, set.onMetered),
        (FormatProfile.mp3At256, FormatProfile.high, FormatProfile.opus160),
      );
      // An iPhone plays no Opus.
      expect(
        read({'smaller_format': 'opus_256k'}, iphone: true).smaller,
        FormatProfile.high,
      );
      FormatProfile? pick(String v) =>
          read({'stream_quality_override': v}).pick;
      expect(pick('original'), FormatProfile.original);
      for (final f in FormatProfile.smallerFormats) {
        expect(pick(f.wire), f);
      }
      expect(
        (pick(''), pick('hires'), pick('flac_16'), pick('?')),
        (null, null, null, null),
      );
    });

    test('the player\'s list: what each is for the song, and why', () {
      String? ticked(QualityMenu m) => [
        for (final e in m.picks)
          if (e.chosen) e.title,
      ].singleOrNull;
      final song = copy(9, bitDepth: 24, sampleRate: 96000, size: 112000000);
      var m = dflt.menu(relayed: false, metered: false, copy: song);
      expect(
        [for (final e in m.picks) e.title],
        [
          'Original',
          for (final f in FormatProfile.smallerFormats) f.transferLabel,
        ],
      );
      expect(m.picks[0].detail, 'FLAC 24/96 · 4480 kbps · 112 MB');
      final opus = m.picks.singleWhere((e) => e.quality == small);
      expect((opus.detail, opus.usual), ('~5 MB', true));
      expect(m.picks.where((e) => e.usual), hasLength(1));
      expect((ticked(m), m.yours), ('Original', false));
      m = dflt.menu(relayed: true, metered: false);
      expect(ticked(m), 'Opus 192');
      expect(m.setting, 'Opus 192: only the relay connects the two now');
      const mine = StreamQuality(pick: FormatProfile.original);
      m = mine.menu(relayed: false, metered: true);
      expect(
        (ticked(m), m.yours, m.setting),
        ('Original', true, 'Opus 192: your setting for mobile data'),
      );
      m = mine.menu(relayed: false, metered: true, pinned: true);
      expect(ticked(m), isNull);
      // Only what is smaller than the song's own file is offered.
      m = dflt.menu(relayed: true, metered: false, copy: aac256);
      expect(ticked(m), 'Original');
      expect(
        m.picks.map((e) => e.quality),
        isNot(anyElement(anyOf(FormatProfile.aac256, FormatProfile.high))),
      );
      // A phone makes one: that is what comes, whatever was asked.
      m = const StreamQuality(smaller: FormatProfile.mp3At320).menu(
        relayed: false,
        metered: true,
        copy: song,
        offers: [small],
        sends: small,
      );
      expect((m.picks.length, ticked(m)), (2, 'Opus 192'));
      // The same after a trip between the phone and the computer.
      final back = QualityMenuJson.read(jsonDecode(jsonEncode(m.toJson())))!;
      expect(back.picks, m.picks);
    });
  });

  group('what the player says', () {
    StreamStatus at({
      StreamStage stage = StreamStage.playing,
      double ahead = 60,
      bool waiting = false,
      bool behind = false,
      bool original = false,
      bool whole = false,
    }) => StreamStatus(
      stage: stage,
      from: 'Studio',
      ahead: ahead,
      waiting: waiting,
      behind: behind,
      original: original,
      whole: whole,
    );

    test('nothing while it plays well', () {
      expect(at().words, isNull);
      expect(at(ahead: 3).words, isNull);
      expect(at(behind: true, ahead: 40).words, isNull);
      expect(at(behind: true, ahead: 3, whole: true).words, isNull);
    });

    test('what it waits for before it starts', () {
      expect(at(stage: StreamStage.linking).words, 'Reconnecting to Studio…');
      expect(at(stage: StreamStage.waking).words, 'Waking Studio…');
      expect(at(stage: StreamStage.converting).words, contains('smaller'));
      expect(at(stage: StreamStage.starting).trouble, isFalse);
    });

    test('a weak connection, how much is ready, and what would help', () {
      final low = at(behind: true, ahead: 12.7, original: true);
      expect(low.words, 'Weak connection: 12 s ready');
      expect((low.trouble, low.easier), (true, true));
      expect(at(behind: true, ahead: 5).easier, isFalse);
      final stuck = at(waiting: true, ahead: 0);
      expect(stuck.words, 'Waiting for more of the song from Studio');
      expect((stuck.trouble, stuck.easier), (true, false));
    });

    test('a copy that is made and on its way, and how much of it came', () {
      const making = StreamStatus(
        stage: StreamStage.converting,
        from: 'Studio',
        file: 'FLAC 24/96',
        into: 'Opus 256',
      );
      final comes = making.arriving(32, 128);
      expect(comes.words, 'Getting the song from Studio…');
      expect((comes.arrived, comes.into), (.25, 'Opus 256'));
      expect(comes.toJson()['arrived'], .25);
      expect(making.arriving(9, -1).arrived, isNull, reason: 'size unknown');
      // Another device hears what it becomes, not how far it was back then.
      expect(StreamStatus.read(comes.toJson()), {
        'stage': 'starting',
        'words': 'Getting the song from Studio…',
        'file': 'FLAC 24/96',
        'into': 'Opus 256',
      });
    });

    test('as another device sent it: only what is known', () {
      final s = {
        ...at(behind: true, ahead: 5, original: true).toJson(),
        'file': 'FLAC 24/96',
      };
      expect(StreamStatus.read(s), s);
      expect(StreamStatus.read({'stage': 'new one', 'words': 'x'}), isNull);
      expect(StreamStatus.read('playing'), isNull);
      expect(
        StreamStatus.read({
          'stage': 'playing',
          'until': 7,
          'words': 3,
          'file': '',
        }),
        {'stage': 'playing', 'until': 1},
      );
    });
  });
}
