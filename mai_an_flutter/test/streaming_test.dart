import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        FormatProfile,
        LinkPace,
        PartTimedOut,
        RangeSource,
        SongCopy,
        SongStream,
        StreamCache,
        StreamDevice,
        StreamFailed,
        StreamQuality,
        StreamStage,
        planStream,
        StreamWatch,
        streamKey;
import 'package:mai_an_lab/stream/song_audio_source.dart';
import 'package:mai_an_lab/stream/stream_path.dart';
import 'package:mai_an_lab/stream/streamer.dart';

Uint8List bytesOf(int n, [int seed = 7]) =>
    Uint8List.fromList(List.generate(n, (i) => (i * seed + i ~/ 256) % 256));

String shaOf(List<int> b) => '${sha256.convert(b)}';

/// A device holding [file]: answers parts, counts them, and can stop
/// answering after [failAfter] requests.
class FakeHolder {
  FakeHolder(this.file, {this.failAfter});
  final Uint8List file;
  int? failAfter;
  final asked = <(int, int)>[];

  Future<({Uint8List bytes, int total})> fetch(int start, int length) async {
    if (failAfter != null && asked.length >= failAfter!) {
      throw const SocketException('gone');
    }
    asked.add((start, length));
    final end = (start + length).clamp(0, file.length);
    return (bytes: Uint8List.sublistView(file, start, end), total: file.length);
  }
}

/// One whose parts never come in the time allowed.
class _Slow extends FakeHolder {
  _Slow(super.file);

  @override
  Future<({Uint8List bytes, int total})> fetch(int start, int length) async =>
      throw const PartTimedOut('Studio Mac took too long');
}

SongCopy copy({
  required int file,
  required String device,
  String name = '',
  String codec = 'flac',
  int? bitDepth,
  int? sampleRate,
  int? bitrate,
  int? size,
  String? sha,
  bool here = false,
  String path = '/m/a.flac',
}) => SongCopy.fromRow({
  'id': file,
  'song_id': 1,
  'dev': device,
  'device_name': name,
  'path': path,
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
  'sha256': sha,
}, here: here ? device : 'phone');

Future<List<int>> collect(Stream<List<int>> s) async => [
  for (final c in await s.toList()) ...c,
];

/// The cap the phone gives a device ([SyncManager.streamDevices]).
FormatProfile? st0(
  ({bool relayed, bool metered}) n,
  Map<String, Object?> prefs,
) => StreamQuality.read(
  (k) => prefs[k],
).capFor(relayed: n.relayed, metered: n.metered);

void main() {
  late Directory dir;
  late StreamCache cache;
  var clock = 1000;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_stream');
    clock = 1000;
    cache = StreamCache(Directory('${dir.path}/cache'), now: () => clock);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('a song streamed', () {
    test('the player\'s source answers the ranges it asks for', () async {
      final file = bytesOf(3000);
      final mac = FakeHolder(file);
      final streamer = SongStreamer(
        cache: cache,
        myName: () => 'Pixel',
        songInfo: (_) async => (title: 'Isobel', artist: 'Björk'),
        copies: (uid) async => [
          copy(file: 1, device: 'mac', size: 3000, sha: shaOf(file)),
        ],
        devices: ({fill = false}) => [
          StreamDevice(
            uid: 'mac',
            name: 'Studio Mac',
            connected: true,
            fetch: (c, s, n) => mac.fetch(s, n),
          ),
        ],
        metered: () async => false,
        pref: (_) => null,
        savePref: (_, _) async {},
      );
      final src = SongAudioSource(streamer, 'song-1');
      final r = await src.request(1000, 2000);
      expect(r.sourceLength, 3000);
      expect(r.offset, 1000);
      expect(r.contentLength, 1000);
      expect(r.contentType, 'audio/flac');
      expect(await collect(r.stream), file.sublist(1000, 2000));
      final whole = await src.request();
      expect(await collect(whole.stream), file);
      expect(cache.busy, contains(shaOf(file)));
      final activity = streamer.activity.active().single;
      expect(
        [activity.song, activity.artist, activity.from, activity.to],
        ['Isobel', 'Björk', 'Studio Mac', 'Pixel'],
      );
      expect(activity.bytes, 3000, reason: 'cache reads do not count twice');
      expect(await streamer.usage(), 3000);
    });

    test('over a thin link it streams converted, and falls back to the '
        'file as it is when the computer can\'t convert (5.3 R7)', () async {
      final file = bytesOf(3000);
      final lite = bytesOf(900, 11);
      final mac = FakeHolder(file);
      final conv = FakeHolder(lite);
      var refuse = false;
      SongStreamer make(StreamCache cache) => SongStreamer(
        cache: cache,
        myName: () => 'Pixel',
        songInfo: (_) async => (title: 'Isobel', artist: null),
        copies: (uid) async => [
          copy(
            file: 1,
            device: 'mac',
            size: 3000,
            sha: shaOf(file),
            bitDepth: 24,
            sampleRate: 96000,
          ),
        ],
        devices: ({fill = false}) => [
          StreamDevice(
            uid: 'mac',
            name: 'Studio Mac',
            connected: true,
            slow: true,
            fetch: (c, s, n) => mac.fetch(s, n),
            fetchConverted: (c, s, n, as) {
              expect(as, 'aac256');
              if (refuse) throw const SocketException('no ffmpeg');
              return conv.fetch(s, n);
            },
          ),
        ],
        metered: () async => false,
        pref: (_) => null,
        savePref: (_, _) async {},
      );
      final st = make(cache);
      final r = await SongAudioSource(st, 'song-1').request();
      expect(r.sourceLength, 900);
      expect(r.contentType, 'audio/mp4');
      expect(await collect(r.stream), lite);
      expect(st.activity.active().single.format, 'AAC 256');
      final menu = await st.choices('song-1');
      expect(menu.single.chosen, isTrue);
      expect(menu.single.detail, endsWith('Playing as AAC 256'));

      refuse = true;
      final fresh = StreamCache(Directory('${dir.path}/fresh'));
      final again = await SongAudioSource(make(fresh), 'song-1').request();
      expect(again.sourceLength, 3000);
      expect(await collect(again.stream), file);
    });

    group('"aac" is a bare AAC file or one in an M4A:', () {
      // The first bytes of files made by ffmpeg and by Apple's encoder.
      Uint8List starting(List<int> head) =>
          bytesOf(3000)..setRange(0, head.length, head);
      final adts = starting([0xff, 0xf1, 0x50, 0x80, 0x1d, 0x1f, 0xfc]);
      final adts2 = starting([0xff, 0xf9, 0x50, 0xa0, 0x01, 0xa0, 0x00]);
      final tagged = starting([...'ID3'.codeUnits, 4, 0, 0, 0, 0, 0, 56]);
      final m4a = starting([0, 0, 0, 0x1c, ...'ftypM4A '.codeUnits]);
      final mpeg = starting([0xff, 0xfb, 0x90, 0x64]);

      tearDown(() => debugDefaultTargetPlatformOverride = null);

      /// The source for [file], held by the computer, or [here] by the phone.
      SongAudioSource playing(
        Uint8List file, {
        String codec = 'aac',
        int? bitDepth,
        bool here = false,
        FakeHolder? mac,
        FakeHolder? converted,
        Directory? cached,
        bool connected = true,
        StreamWatch? watch,
      }) {
        final path = '${dir.path}/mine.aac';
        if (here) File(path).writeAsBytesSync(file);
        final holder = mac ?? FakeHolder(file);
        return SongAudioSource(
          SongStreamer(
            cache: StreamCache(cached ?? dir.createTempSync('own')),
            copies: (_) async => [
              copy(
                file: 1,
                device: here ? 'phone' : 'mac',
                codec: codec,
                bitDepth: bitDepth,
                sampleRate: 44100,
                here: here,
                path: path,
                sha: shaOf(file),
              ),
            ],
            devices: ({fill = false}) => [
              StreamDevice(
                uid: 'mac',
                name: 'Studio Mac',
                connected: connected,
                slow: converted != null,
                fetch: (_, s, n) => holder.fetch(s, n),
                fetchConverted: converted == null
                    ? null
                    : (_, s, n, _) => converted.fetch(s, n),
              ),
            ],
            metered: () async => false,
            pref: (_) => null,
            savePref: (_, _) async {},
          )..watch = watch,
          'song-1',
        );
      }

      Future<String> type(SongAudioSource s) async =>
          (await s.request(0, 2)).contentType;

      test('the iPhone is told which, by the first bytes', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        expect(await type(playing(adts)), 'audio/aac');
        expect(await type(playing(adts2)), 'audio/aac');
        expect(await type(playing(tagged)), 'audio/aac');
        expect(await type(playing(adts, codec: 'm4a')), 'audio/aac');
        expect(await type(playing(adts, here: true)), 'audio/aac');
        expect(await type(playing(m4a, here: true)), 'audio/mp4');
        expect(await type(playing(m4a)), 'audio/mp4', reason: 'named .aac');
        expect(await type(playing(m4a, codec: 'm4a')), 'audio/mp4');
        expect(await type(playing(mpeg)), 'audio/mp4', reason: 'as before');
        expect(
          await type(playing(m4a, codec: 'm4a', bitDepth: 16)),
          'audio/mp4',
          reason: 'ALAC',
        );
        expect(await type(playing(adts, codec: 'mp3')), 'audio/mpeg');
      });

      test('FLAC in an M4A is told apart from a FLAC file', () async {
        final bare = starting([...'fLaC'.codeUnits, 0, 0, 0, 0x22]);
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        for (final here in [true, false]) {
          expect(
            await type(playing(m4a, codec: 'flac', bitDepth: 24, here: here)),
            'audio/mp4',
          );
          expect(
            await type(playing(bare, codec: 'flac', bitDepth: 24, here: here)),
            'audio/flac',
          );
        }
      });

      test('a copy converted to AAC is still an M4A', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final src = playing(
          bytesOf(3000),
          codec: 'flac',
          bitDepth: 24,
          converted: FakeHolder(m4a),
        );
        final r = await src.request();
        expect(r.contentType, 'audio/mp4');
        expect(await collect(r.stream), m4a);
      });

      test('every range is as asked, and nothing is fetched twice', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final mac = FakeHolder(adts);
        final src = playing(adts, mac: mac);
        for (final (a, b) in [(1000, 2000), (0, 2), (2999, 3000)]) {
          final r = await src.request(a, b);
          expect(
            [r.offset, r.contentLength, r.sourceLength, r.contentType],
            [a, b - a, 3000, 'audio/aac'],
          );
          expect(await collect(r.stream), adts.sublist(a, b));
        }
        final whole = await src.request();
        expect(await collect(whole.stream), adts);
        expect(mac.asked, hasLength(1));
      });

      test('one whole in the cache plays with no computer connected', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final cached = dir.createTempSync('cached');
        final e = await StreamCache(
          cached,
        ).open(shaOf(adts), total: 3000, sha: shaOf(adts), ext: 'aac');
        await e.write(0, adts);
        expect(await e.finish(), isTrue);
        // Read from disk again, as after a restart.
        final mac = FakeHolder(adts);
        final src = playing(adts, mac: mac, cached: cached, connected: false);
        for (final (a, b) in [(0, 2), (1000, 2000), (2999, 3000)]) {
          final r = await src.request(a, b);
          expect(
            [r.offset, r.contentLength, r.sourceLength, r.contentType],
            [a, b - a, 3000, 'audio/aac'],
          );
          expect(await collect(r.stream), adts.sublist(a, b));
        }
        expect(await collect((await src.request()).stream), adts);
        expect(mac.asked, isEmpty);
      });

      /// A cache holding all of [file] but its first 1000 bytes.
      Future<Directory> headless(Uint8List file) async {
        final cached = dir.createTempSync('headless');
        final e = await StreamCache(
          cached,
        ).open(shaOf(file), total: 3000, sha: shaOf(file), ext: 'aac');
        await e.write(1000, file.sublist(1000));
        return cached;
      }

      void noPauses() {
        final was = SongStream.retryPauses;
        SongStream.retryPauses = const [Duration.zero, Duration.zero];
        addTearDown(() => SongStream.retryPauses = was);
      }

      test('when its first bytes can\'t be read, the next request tries '
          'again', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        noPauses();
        final mac = FakeHolder(adts, failAfter: 0);
        final src = playing(adts, mac: mac, cached: await headless(adts));
        await expectLater(src.request(0, 2), throwsA(isA<StreamFailed>()));
        expect(mac.asked, isEmpty);
        mac.failAfter = null;
        final r = await src.request(500, 1500);
        expect(
          [r.offset, r.contentLength, r.sourceLength, r.contentType],
          [500, 1000, 3000, 'audio/aac'],
        );
        expect(await collect(r.stream), adts.sublist(500, 1500));
        expect(mac.asked, [(0, 1000)], reason: 'only what was missing');
      });

      test('a failure to read its first bytes is in the journal, in plain '
          'words', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        noPauses();
        final said = <(String, Map<String, Object?>)>[];
        final watch = StreamWatch((k, d) => said.add((k, d)));
        addTearDown(watch.flush);
        final mac = FakeHolder(adts, failAfter: 0);
        final src = playing(
          adts,
          mac: mac,
          cached: await headless(adts),
          watch: watch,
        );
        List<Object?> failures() => [
          for (final (k, d) in said)
            if (k == 'stream.fail') d['why'],
        ];
        await expectLater(src.request(0, 2), throwsA(isA<StreamFailed>()));
        // Not the error itself: it can name an address or a file.
        expect(failures(), ['The start of the song couldn\'t be read']);
        mac.failAfter = null;
        await collect((await src.request()).stream);
        expect(failures(), hasLength(1));
      });

      test(
        'over a weak link the journal keeps the words that say so',
        () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          noPauses();
          LinkPace.forget();
          addTearDown(LinkPace.forget);
          final said = <(String, Map<String, Object?>)>[];
          final watch = StreamWatch((k, d) => said.add((k, d)));
          addTearDown(watch.flush);
          final src = playing(
            adts,
            mac: _Slow(adts),
            cached: await headless(adts),
            watch: watch,
          );
          await expectLater(src.request(0, 2), throwsA(isA<StreamFailed>()));
          expect(
            [
              for (final (k, d) in said)
                if (k == 'stream.fail') d['why'],
            ],
            [
              'Connected to Studio Mac, but the connection is weak: the song '
                  "didn't arrive in time",
            ],
          );
        },
      );

      test('Android is told audio/mp4 as before: it looks itself', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        expect(await type(playing(adts)), 'audio/mp4');
        expect(await type(playing(adts, here: true)), 'audio/mp4');
        expect(await type(playing(m4a)), 'audio/mp4');
      });
    });
  });

  test(
    'fetching ahead appears in Activity and cached playback adds no bytes',
    () async {
      final data = bytesOf(600000);
      final sha = shaOf(data);
      final mac = FakeHolder(data);
      final streamer = SongStreamer(
        cache: cache,
        copies: (_) async => [copy(file: 1, device: 'mac', sha: sha)],
        devices: ({fill = false}) => [
          StreamDevice(
            uid: 'mac',
            name: 'Studio Mac',
            connected: true,
            fetch: (_, start, length) => mac.fetch(start, length),
          ),
        ],
        myName: () => 'Pixel',
        metered: () async => false,
        myId: () => 'uid:phone',
        pref: (_) => null,
        savePref: (_, _) async {},
      );
      await streamer.prefetch('song');
      final before = streamer.activity.active().single;
      expect(before.song, 'a.flac');
      expect(before.id, '$sha:uid:phone');
      expect(before.bytes, data.length);
      final (_, stream) = await streamer.open('song');
      expect(await collect(stream!.read(0, data.length)), data);
      expect(streamer.activity.active().single.bytes, before.bytes);
    },
  );

  test(
    'over a slow link the next song waits for the one playing (5.3 R4)',
    () async {
      final a = FakeHolder(bytesOf(600000));
      final b = FakeHolder(bytesOf(300000));
      final ca = copy(
        file: 1,
        device: 'mac',
        codec: 'mp3',
        bitrate: 320,
        sha: shaOf(a.file),
        path: '/m/a.mp3',
      );
      final cb = copy(
        file: 2,
        device: 'mac',
        codec: 'mp3',
        bitrate: 320,
        sha: shaOf(b.file),
        path: '/m/b.mp3',
      );
      final streamer = SongStreamer(
        cache: cache,
        copies: (uid) async => [uid == 'a' ? ca : cb],
        devices: ({fill = false}) => [
          StreamDevice(
            uid: 'mac',
            name: 'Studio Mac',
            connected: true,
            slow: true,
            fetch: (c, start, length) =>
                (c.path == ca.path ? a : b).fetch(start, length),
          ),
        ],
        metered: () async => false,
        pref: (_) => null,
        savePref: (_, _) async {},
      );
      final wait = SongStreamer.aheadWait, poll = SongStreamer.aheadPoll;
      SongStreamer.aheadWait = const Duration(milliseconds: 400);
      SongStreamer.aheadPoll = const Duration(milliseconds: 10);
      addTearDown(() {
        SongStreamer.aheadWait = wait;
        SongStreamer.aheadPoll = poll;
      });
      final (_, playing) = await streamer.open('a');
      expect(playing!.done, isFalse);
      final ahead = streamer.prefetch('b');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(b.asked, isEmpty, reason: 'the song playing comes first');
      // The playing song arrives whole: the next one starts.
      await collect(playing.read(0, a.file.length));
      expect(playing.done, isTrue);
      await ahead;
      expect(b.asked, isNotEmpty);
    },
  );

  group('out of sight, over the internet: songs come in bursts', () {
    final files = {'a': bytesOf(900000, 3), 'b': bytesOf(700000, 5)};
    late Map<String, FakeHolder> holds;
    late bool away, up;
    late int links, bursts;
    late Map<String, Object?> prefs;

    SongStreamer make({bool slow = false, Map<String, String>? shas}) {
      holds = {for (final e in files.entries) e.key: FakeHolder(e.value)};
      away = up = true;
      links = bursts = 0;
      prefs = {StreamMode.pref: StreamMode.always.wire};
      Future<({Uint8List bytes, int total})> get(SongCopy c, int s, int n) {
        if (!up) throw const SocketException('gone');
        return holds[c.path.split(RegExp('[/.]'))[2]]!.fetch(s, n);
      }

      return SongStreamer(
          cache: cache,
          copies: (uid) async => [
            if (files.containsKey(uid))
              copy(
                file: uid.codeUnitAt(0),
                device: 'mac',
                sha: shas?[uid] ?? shaOf(files[uid]!),
                path: '/m/$uid.flac',
              ),
          ],
          devices: ({fill = false}) => [
            if (up)
              StreamDevice(
                uid: 'mac',
                name: 'Studio Mac',
                connected: true,
                slow: slow,
                fetch: get,
                fetchConverted: (c, s, n, _) => get(c, s, n),
              ),
          ],
          metered: () async => true,
          pref: (k) => prefs[k],
          savePref: (k, v) async => prefs[k] = v,
        )
        ..inBursts = (() => away)
        ..onBurst = (() => bursts++)
        ..burstLink = () async {
          links++;
          return up;
        };
    }

    for (final slow in [false, true]) {
      test('the song playing and the next come whole on mobile data, and the '
          'next plays with no link${slow ? ', converted' : ''}', () async {
        final st = make(slow: slow);
        expect(st.needsLink('a', 'b'), isTrue);
        final (_, playing) = await st.open('a');
        expect(st.needsLink('a', 'b'), isTrue);
        await st.prefetch('b');
        expect(playing!.done, isTrue);
        expect(bursts, greaterThanOrEqualTo(2));
        expect(st.needsLink('a', 'b'), isFalse, reason: 'the link may rest');
        up = false;
        final (plan, next) = await st.open('b');
        expect(plan.variant, slow ? isNotNull : isNull);
        expect(await collect(next!.read(0, next.total)), files['b']);
        // Gone back to the first: still here.
        expect(st.needsLink('b', 'a'), isFalse);
        final (_, again) = await st.open('a');
        expect(again!.done, isTrue);
      });
    }

    test('on screen, mobile data is left alone as before; leaving the app '
        'fetches the rest', () async {
      final st = make();
      away = false;
      final (_, playing) = await st.open('a');
      await st.prefetch('b');
      st.goOn('b');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(holds['b']!.asked, isEmpty);
      expect(playing!.done, isFalse);
      away = true;
      st
        ..goOn('b')
        ..goOn('b');
      while (st.needsLink('a', 'b')) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(playing.fetched, files['a']!.length);
      final got = holds['b']!.asked.fold(0, (n, r) => n + r.$2);
      expect(got, lessThan(files['b']!.length * 2), reason: 'fetched once');
    });

    test('a link that drops is asked again; what came is kept', () async {
      final st = make();
      away = false;
      await st.open('a');
      away = true;
      up = false;
      await st.prefetch('b');
      expect(links, 0, reason: 'the song playing comes first');
      expect(st.needsLink('a', 'b'), isTrue);
      up = true;
      await st.prefetch('b');
      expect(st.needsLink('a', 'b'), isFalse);
    });

    test('Wi-Fi only is kept to, and doesn\'t hold the link', () async {
      final st = make();
      await st.open('a');
      prefs[StreamMode.pref] = StreamMode.wifi.wire;
      expect(st.mode, StreamMode.wifi);
      await st.prefetch('b');
      expect(holds['b']!.asked, isEmpty);
      expect(st.needsLink('a', 'b'), isFalse);
    });

    test('a next song that can\'t be had is not waited for', () async {
      final st = make(shas: {'b': 'another file'});
      await st.open('a');
      await st.prefetch('gone');
      expect(st.needsLink('a', 'gone'), isFalse);
      await st.prefetch('b');
      final asked = holds['b']!.asked.length;
      expect(st.needsLink('a', 'b'), isFalse);
      st.goOn('b');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(holds['b']!.asked.length, asked, reason: 'not over and over');
    });
  });

  group('choosing what streams', () {
    final mac = StreamDevice(
      uid: 'mac',
      name: 'Studio Mac',
      connected: true,
      fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
    );
    final box = StreamDevice(
      uid: 'box',
      name: 'box',
      fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
    );
    final hi = copy(
      file: 1,
      device: 'mac',
      name: 'Studio Mac',
      bitDepth: 24,
      sampleRate: 96000,
      size: 90 << 20,
      sha: 'aa',
    );
    final mp3 = copy(
      file: 2,
      device: 'mac',
      name: 'Studio Mac',
      codec: 'mp3',
      bitrate: 320,
      size: 9 << 20,
      sha: 'bb',
    );
    final hiOnBox = copy(
      file: 3,
      device: 'box',
      name: 'box',
      bitDepth: 24,
      sampleRate: 96000,
      size: 90 << 20,
      sha: 'aa',
    );

    test('the best copy with no cap, the copy at the cap on mobile data; '
        'the same file on another computer is kept to carry on', () {
      final wifi = planStream([hi, hiOnBox, mp3], devices: [mac, box]);
      expect(wifi.copy, hi);
      expect(wifi.key, 'aa');
      expect([for (final s in wifi.sources) s.device], ['mac', 'box']);
      final capped = StreamDevice(
        uid: 'mac',
        name: 'Studio Mac',
        connected: true,
        cap: FormatProfile.high,
        fetch: mac.fetch,
      );
      final mobile = planStream([hi, hiOnBox, mp3], devices: [capped, box]);
      expect(mobile.copy, mp3);
      expect([for (final s in mobile.sources) s.device], ['mac']);
    });

    test('a copy only an unconnected computer holds isn\'t chosen, with '
        'the reason; the phone\'s own file plays from disk', () {
      expect(
        () => planStream([hiOnBox], devices: [mac, box]),
        throwsA(
          isA<StreamFailed>().having(
            (e) => e.message,
            'message',
            'box isn\'t reachable',
          ),
        ),
      );
      expect(
        () => planStream([], devices: [mac]),
        throwsA(isA<StreamFailed>()),
      );
      final mine = copy(
        file: 4,
        device: 'phone',
        here: true,
        path: '/sdcard/Music/a.flac',
        sha: 'aa',
      );
      final p = planStream(
        [hi, mine],
        devices: [mac],
        exists: (c) => c.path == '/sdcard/Music/a.flac',
      );
      expect(p.localPath, '/sdcard/Music/a.flac');
      final gone = planStream([hi, mine], devices: [mac], exists: (_) => false);
      expect(gone.copy, hi, reason: 'its file isn\'t there now');
    });

    test('the setting: off, Wi-Fi only on mobile data, and no computer '
        'each say why; a song cached whole plays anyway', () async {
      final prefs = <String, Object?>{};
      var metered = false;
      var devices = [mac];
      final file = bytesOf(2000);
      final st = SongStreamer(
        cache: cache,
        copies: (uid) async => [
          copy(file: 1, device: 'mac', size: 2000, sha: shaOf(file)),
        ],
        devices: ({fill = false}) => devices,
        metered: () async => metered,
        pref: (k) => prefs[k],
        savePref: (k, v) async => prefs[k] = v,
      );
      expect(st.mode, StreamMode.wifi, reason: 'the default');
      expect(await st.whyNot(), isNull);
      metered = true;
      expect(await st.whyNot(), contains('Wi-Fi only'));
      // The refusal is in the journal, with the route (5.3).
      final said = <(String, Map<String, Object?>)>[];
      st
        ..watch = StreamWatch((k, d) => said.add((k, d)))
        ..route = () => 'remote, direct · 40 ms, mobile data';
      await expectLater(st.prepare('song-1'), throwsA(isA<StreamFailed>()));
      expect(said.single.$1, 'stream.fail');
      expect(said.single.$2['why'], contains('Wi-Fi only'));
      expect(said.single.$2['via'], 'remote, direct · 40 ms, mobile data');
      st.watch = null;
      await st.setMode(StreamMode.always);
      expect(await st.whyNot(), isNull);
      devices = [];
      expect(await st.whyNot(), 'Not connected to a computer.');
      await st.setMode(StreamMode.off);
      expect(await st.whyNot(), contains('Streaming is off'));
      const item = MediaItem(id: 'song:song-1', title: 'Isobel');
      final source = SongAudioSource(st, 'song-1', tag: item);
      await expectLater(source.request(), throwsA(isA<StreamFailed>()));

      final e = await cache.open(shaOf(file), total: 2000, sha: shaOf(file));
      await e.write(0, file);
      await e.finish();
      // Retry the same queued item offline and seek through its cached bytes.
      final range = await source.request(500, 850);
      expect(range.offset, 500);
      expect(range.sourceLength, file.length);
      expect(await collect(range.stream), file.sublist(500, 850));
      expect(source.tag, same(item));

      await st.setLimit(1 << 30);
      expect(st.limit, 1 << 30);
    });
  });

  test('a song tapped while the link comes back waits for it; one that '
      'can\'t come back, or may not stream, says why (5.3 C3)', () async {
    final prefs = <String, Object?>{'stream_mode': 'always'};
    final mac = StreamDevice(
      uid: 'mac',
      name: 'Studio Mac',
      connected: true,
      fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
    );
    var devices = <StreamDevice>[];
    final waits = <Duration>[];
    final said = <String>[];
    var comesBack = true;
    final st =
        SongStreamer(
            cache: cache,
            copies: (uid) async => [
              copy(file: 1, device: 'mac', size: 2000, sha: 'aa'),
            ],
            devices: ({fill = false}) => devices,
            metered: () async => false,
            pref: (k) => prefs[k],
            savePref: (k, v) async => prefs[k] = v,
          )
          ..onLinkWait = said.add
          ..waitLink = (max) async {
            waits.add(max);
            if (comesBack) devices = [mac];
            return comesBack;
          };
    expect(st.mode, StreamMode.always);
    final (:plan, cached: _) = await st.prepare('song-1');
    expect(plan.sources.single.device, 'mac');
    expect(waits, [SongStreamer.linkWait]);
    expect(said, ['Waiting for the computer…']);
    // It doesn't come back in time: the reason, after one wait.
    devices = [];
    comesBack = false;
    await expectLater(st.prepare('song-1'), throwsA(isA<StreamFailed>()));
    expect(waits, hasLength(2));
    // Streaming off: nothing to wait for.
    await st.setMode(StreamMode.off);
    await expectLater(st.prepare('song-1'), throwsA(isA<StreamFailed>()));
    expect(waits, hasLength(2));
  });

  test('the quality menu: copies here and elsewhere, the one playing '
      'ticked; a copy chosen plays for that song only (5.0 D2.7)', () async {
    final own = File('${dir.path}/own.mp3')..writeAsBytesSync(bytesOf(10));
    final mine = copy(
      file: 1,
      device: 'phone',
      codec: 'mp3',
      bitrate: 320,
      size: 10,
      here: true,
      path: own.path,
    );
    final hi = copy(
      file: 2,
      device: 'mac',
      name: 'Studio Mac',
      bitDepth: 24,
      sampleRate: 96000,
      size: 90 << 20,
      sha: 'aa',
    );
    final away = copy(file: 3, device: 'box', name: 'box', size: 9, sha: 'bb');
    final prefs = <String, Object?>{};
    final st = SongStreamer(
      cache: cache,
      copies: (uid) async => [hi, mine, away],
      devices: ({fill = false}) => [
        StreamDevice(
          uid: 'mac',
          name: 'Studio Mac',
          connected: true,
          fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
        ),
      ],
      metered: () async => false,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
    );
    final menu = await st.choices('u1', path: own.path);
    expect(
      [for (final m in menu) (m.title, m.detail, m.chosen, m.why)],
      [
        ('MP3 320', '1 kB · This phone', true, null),
        ('FLAC 24/96', '94 MB · Studio Mac · streams', false, null),
        ('FLAC', '1 kB · box · streams', false, 'box isn\'t reachable'),
      ],
    );
    // Streaming off: the others say why.
    await st.setMode(StreamMode.off);
    expect((await st.choices('u1', path: own.path))[1].why, contains('off'));
    await st.setMode(StreamMode.wifi);

    expect((await st.plan('u1')).localPath, own.path, reason: 'its own');
    st.pin('u1', hi);
    expect((await st.plan('u1')).copy, hi);
    expect((await st.plan('u2')).localPath, own.path, reason: 'u1 only');
    final ticked = await st.choices('u1', path: 'song:u1');
    expect([for (final m in ticked) m.chosen], [false, true, false]);
    st.unpin();
    expect((await st.plan('u1')).localPath, own.path);
  });

  test('the server first, and the stream quality setting (5.3 C6)', () async {
    final cache = StreamCache(await Directory.systemTemp.createTemp('r10'));
    final mac = copy(
      file: 1,
      device: 'mac',
      name: 'Studio',
      sha: 'aa',
      size: 50,
      bitDepth: 24,
      sampleRate: 96000,
    );
    final srv = copy(file: 2, device: 'srv', name: 'Box', sha: 'bb', size: 40);
    StreamDevice dev(String uid, {bool slow = false}) => StreamDevice(
      uid: uid,
      name: uid,
      connected: true,
      slow: slow,
      fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
      fetchConverted: (c, s, n, as) async => (bytes: Uint8List(0), total: 0),
    );
    var devices = [dev('mac'), dev('srv')];
    String? server = 'srv';
    final prefs = <String, Object?>{};
    final st = SongStreamer(
      cache: cache,
      copies: (uid) async => [mac, srv],
      devices: ({fill = false}) => devices,
      metered: () async => false,
      serverUid: () => server,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
    );
    // The server first, with no setting (5.3 C6); no server: the best
    // copy.
    expect(st.preferred, 'srv');
    expect((await st.plan('u1')).copy, srv);
    server = null;
    expect(st.preferred, isNull);
    expect((await st.plan('u1')).copy, mac);

    // A device with a cap: the file converted to it.
    devices = [dev('mac', slow: true)];
    expect((await st.plan('u1')).variant, 'aac256');
    final p = await st.plan('u1', original: true);
    expect(p.variant, isNull);

    // The setting: carried over from On slow connections, then its own;
    // changing it clears the player's pick.
    prefs[StreamQuality.legacyPref] = 'original';
    expect(st.quality.onMetered, FormatProfile.original);
    prefs[StreamQuality.pickPref] = 'aac_192k';
    expect(st.quality.pick, FormatProfile.aac192);
    FormatProfile? on({required bool metered}) =>
        st.quality.capFor(relayed: false, metered: metered);
    await st.setFormat(FormatProfile.opus192, metered: true);
    expect((st.quality.onMetered, st.quality.pick), (null, null));
    expect(
      (on(metered: true), on(metered: false)),
      (FormatProfile.opus192, null),
    );
    // The default was picked: another one, set for the household, holds.
    prefs[StreamQuality.smallerPref] = 'mp3_256k';
    expect(on(metered: true), FormatProfile.mp3At256);
    await st.setFormat(FormatProfile.high, metered: true);
    await st.setFormat(FormatProfile.opus256, metered: false);
    expect(
      (on(metered: true), on(metered: false)),
      (FormatProfile.high, FormatProfile.opus256),
    );
  });

  test('a smaller quality picked plays, also where the original is here '
      'whole', () async {
    final cache = StreamCache(await Directory.systemTemp.createTemp('pick'));
    final file = bytesOf(2000), prefs = <String, Object?>{};
    final asked = <String?>[];
    final st = SongStreamer(
      cache: cache,
      copies: (_) async => [
        copy(file: 1, device: 'mac', size: 2000, sha: shaOf(file)),
      ],
      devices: ({fill = false}) => [
        StreamDevice(
          uid: 'mac',
          name: 'Studio',
          connected: true,
          cap: StreamQuality.read((k) => prefs[k]).pick,
          fetch: (_, _, _) => throw StateError('the file itself'),
          fetchConverted: (_, _, _, as) async {
            asked.add(as);
            throw const SocketException('enough');
          },
        ),
      ],
      metered: () async => false,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
    );
    final e = await cache.open(shaOf(file), total: 2000, sha: shaOf(file));
    await e.write(0, file);
    await e.finish();
    expect((await st.prepare('song-1')).plan.variant, isNull);
    expect(asked, isEmpty);
    await st.pickQuality(FormatProfile.opus192);
    final small = await st.prepare('song-1');
    expect((small.plan.variant, small.cached), ('opus_192k', false));
  });

  test('the player\'s quality pick holds for the songs after, and ends '
      'between metered and unmetered networks (5.3 Q2.3)', () async {
    final cache = StreamCache(await Directory.systemTemp.createTemp('q23'));
    final mac = copy(file: 1, device: 'mac', name: 'Studio', sha: 'aa');
    final prefs = <String, Object?>{};
    var net = (relayed: false, metered: true);
    final told = <String>[];
    final st =
        SongStreamer(
            cache: cache,
            copies: (uid) async => [mac],
            devices: ({fill = false}) => const [],
            metered: () async => net.metered,
            pref: (k) => prefs[k],
            savePref: (k, v) async => prefs[k] = v,
          )
          ..network = (() => net)
          ..onPickCleared = told.add;
    String? ticked() => [
      for (final e in st.qualityMenu().picks)
        if (e.chosen) e.title,
    ].singleOrNull;

    // The setting on mobile data: the default, said so.
    var menu = st.qualityMenu();
    expect(menu.yours, isFalse);
    expect(ticked(), 'Opus 192');
    expect(menu.setting, 'Opus 192: your setting for mobile data');
    expect(menu.picks.map((e) => e.quality), [
      FormatProfile.original,
      ...FormatProfile.smallerFormats,
    ]);
    expect(menu.picks.singleWhere((e) => e.usual).title, 'Opus 192');

    // A pick holds: every song after asks for it.
    await st.pickQuality(FormatProfile.original);
    expect(st.quality.pick, FormatProfile.original);
    expect(st.qualityNow, isNull);
    menu = st.qualityMenu();
    expect((menu.yours, ticked()), (true, 'Original'));
    // A copy pinned for this play: nothing ticked.
    st.pin('u1', mac);
    expect(st.qualityMenu(uid: 'u1').picks.where((e) => e.chosen), isEmpty);
    st.unpin();

    // Picking what the setting gives is a pick too; null goes back to it.
    await st.pickQuality(StreamQuality.optimised);
    expect(st.quality.pick, StreamQuality.optimised);
    await st.pickQuality(null);
    expect((st.quality.pick, st.qualityMenu().auto), (null, 'Opus 192'));
    await st.pickQuality(FormatProfile.original);

    // Another metered network keeps it; Wi-Fi ends it, with a notice.
    await st.networkIs(metered: true);
    expect(st.quality.pick, FormatProfile.original);
    expect(told, isEmpty);
    net = (relayed: false, metered: false);
    await st.networkIs(metered: false);
    expect(st.quality.pick, isNull);
    expect(told.single, contains('on Wi-Fi now'));
    expect(told.single, contains('originals'));

    // Picked on Wi-Fi, ended on mobile data.
    await st.pickQuality(StreamQuality.optimised);
    expect(st.qualityNow, StreamQuality.optimised);
    net = (relayed: false, metered: true);
    await st.networkIs(metered: true);
    expect(st.quality.pick, isNull);
    expect(told.last, contains('Opus 192'));

    // Only the relay: the smaller one, said so.
    net = (relayed: true, metered: false);
    expect(st.qualityNow, StreamQuality.optimised);
    expect(
      st.qualityMenu().setting,
      'Opus 192: only the relay connects the two now',
    );
  });

  test('only the relay: a smaller copy, said once per stretch, not for what '
      'the setting already streams smaller (5.3)', () async {
    final cache = StreamCache(await Directory.systemTemp.createTemp('relay'));
    final file = bytesOf(3000, 5);
    final lite = bytesOf(900, 6);
    final prefs = <String, Object?>{StreamMode.pref: 'always'};
    var net = (relayed: true, metered: false);
    final told = <String>[];
    final st =
        SongStreamer(
            cache: cache,
            copies: (uid) async => [
              copy(
                file: uid == 'a' ? 1 : (uid == 'b' ? 2 : 3),
                device: 'mac',
                size: 3000,
                sha: shaOf(bytesOf(3000, uid.codeUnitAt(0))),
              ),
            ],
            devices: ({fill = false}) => [
              StreamDevice(
                uid: 'mac',
                name: 'Studio Mac',
                connected: true,
                cap: st0(net, prefs),
                fetch: (c, s, n) => FakeHolder(file).fetch(s, n),
                fetchConverted: (c, s, n, as) => FakeHolder(lite).fetch(s, n),
              ),
            ],
            metered: () async => net.metered,
            pref: (k) => prefs[k],
            savePref: (k, v) async => prefs[k] = v,
          )
          ..network = (() => net)
          ..onRelayOnly = told.add;
    await st.open('a');
    expect(told.single, contains('stream as Opus 192'));
    await st.open('b');
    expect(told, hasLength(1), reason: 'once per stretch');
    st.relayIs(false);
    st.relayIs(true);
    await st.open('c');
    expect(told, hasLength(2), reason: 'a new stretch');
    // Smaller on mobile data already: the relay lowers nothing.
    st.relayIs(false);
    net = (relayed: true, metered: true);
    await st.open('d');
    expect(told, hasLength(2));
  });

  test(
    'a smaller copy is Opus, else what the computer can make, else the file; '
    'its waits are said by name (5.3)',
    () async {
      final file = bytesOf(3000, 5), lite = bytesOf(900, 6);
      for (final (makes, asked, label) in [
        ({'opus_192k', 'aac256'}, ['opus_192k'], 'Opus 192'),
        ({'aac256'}, ['opus_192k', 'aac256'], 'AAC 256'),
        (<String>{}, ['opus_192k', 'aac256'], null),
      ]) {
        final cache = StreamCache(
          await Directory.systemTemp.createTemp('opus'),
        );
        final asks = <String>[];
        final said = <String?>[];
        double? arrived;
        var opus = true;
        late final SongStreamer st;
        st = SongStreamer(
          cache: cache,
          copies: (uid) async => [
            copy(file: 1, device: 'mac', size: 3000, sha: shaOf(file)),
          ],
          devices: ({fill = false}) => [
            StreamDevice(
              uid: 'mac',
              name: 'Studio Mac',
              connected: true,
              cap: StreamQuality.optimised,
              optimised: opus ? FormatProfile.opus192 : FormatProfile.aac256,
              sends: opus ? FormatProfile.opus192 : FormatProfile.aac256,
              fetch: (c, s, n) {
                said.add(st.status('u')?.words);
                return FakeHolder(file).fetch(s, n);
              },
              fetchConverted: (c, s, n, as) {
                if (s == 0) said.add(st.status('u')?.words);
                if (s == 0) asks.add(as);
                if (makes.contains(as)) {
                  if (s == 0) {
                    // It starts to send: made, and on its way.
                    st.arrives(
                      copy(file: 9, device: 'mac', sha: 'other'),
                      1,
                      2,
                    );
                    said.add(st.status('u')?.words);
                    st.arrives(c, 300, 900);
                    said.add(st.status('u')?.words);
                    arrived = st.status('u')?.arrived;
                  }
                  return FakeHolder(lite).fetch(s, n);
                }
                opus = false;
                throw const StreamFailed('Unknown quality');
              },
            ),
          ],
          metered: () async => false,
          pref: (k) => null,
          savePref: (k, v) async {},
        );
        expect(st.status('u'), isNull);
        final (_, s) = await st.open('u');
        expect(asks, asked);
        expect(st.playsAs('u'), label);
        expect(s!.total, label == null ? 3000 : 900);
        expect(said.first, 'Making the Opus 192 copy on Studio Mac…');
        if (label == null) {
          expect(said.last, 'Getting the song from Studio Mac…');
        } else {
          expect(said.sublist(said.length - 2), [
            'Making the $label copy on Studio Mac…',
            'Getting the song from Studio Mac…',
          ]);
          expect(arrived, closeTo(1 / 3, .001));
        }
        final now = st.status('u')!;
        expect((now.stage, now.words), (StreamStage.playing, null));
        expect(now.original, label == null);
      }
    },
  );

  test(
    'a song waiting with no device connected says it reconnects (5.3)',
    () async {
      final file = bytesOf(3000000, 5);
      var up = true;
      final st = SongStreamer(
        cache: StreamCache(await Directory.systemTemp.createTemp('lost')),
        copies: (uid) async => [
          copy(file: 1, device: 'mac', size: file.length, sha: shaOf(file)),
        ],
        devices: ({fill = false}) => [
          StreamDevice(
            uid: 'mac',
            name: 'Studio Mac',
            connected: up,
            fetch: (c, s, n) => s == 0
                ? FakeHolder(file).fetch(s, n)
                : Completer<({Uint8List bytes, int total})>().future,
          ),
        ],
        metered: () async => false,
        pref: (k) => null,
        savePref: (k, v) async {},
      );
      await st.open('u');
      up = false;
      expect(st.status('u')!.words, isNull, reason: 'it still plays');
      expect(
        st.status('u', waiting: true)!.words,
        'Reconnecting to Studio Mac…',
      );
    },
  );

  test('the quality menu names a limited route (5.3 R8)', () {
    StreamDevice dev(String uid, String name, {bool slow = false}) =>
        StreamDevice(
          uid: uid,
          name: name,
          connected: true,
          slow: slow,
          fetch: (c, s, n) async => (bytes: Uint8List(0), total: 0),
        );
    expect(
      streamRoutes([
        dev('mac', 'Studio'),
        dev('srv', 'Box', slow: true),
        dev('old', 'Attic via Box', slow: true),
      ]),
      {'old': 'via Box'},
    );
  });

  test('a streamed song is named song:<id> in the queue', () {
    expect(streamPath('u1'), 'song:u1');
    expect(streamedSong('song:u1'), 'u1');
    expect(streamedSong('/m/a.flac'), isNull);
    expect(audioMime('MP3'), 'audio/mpeg');
  });

  test('keep on this phone from the cache (5.0 D2.8)', () async {
    final file = bytesOf(4000);
    final c = copy(
      file: 1,
      device: 'mac',
      sha: shaOf(file),
      path: 'Björk/Post/Isobel.flac',
    );
    final other = copy(file: 2, device: 'mac', path: 'x/Army.flac');
    final streamer = SongStreamer(
      cache: cache,
      copies: (uid) async => uid == 'isobel' ? [c] : [other],
      devices: ({fill = false}) => const [],
      metered: () async => false,
      pref: (_) => null,
      savePref: (_, _) async {},
    );
    expect(await streamer.keep(['isobel']), isEmpty, reason: 'not set up');
    final s = await SongStream.open(
      cache,
      streamKey(c),
      sha: c.sha,
      sources: [RangeSource('mac', 'Studio Mac', FakeHolder(file).fetch)],
      chunk: 1000,
    );
    expect(await s.fill(), isTrue);

    final joined = <(String, String, int, String?)>[];
    final scanned = <String>[];
    streamer
      ..receiveDir = (() async => '${dir.path}/Music')
      ..folders = ((uid) async => (artist: 'Björk', album: 'Post'))
      ..join = ((path, uid, copy, size, sha) async =>
          joined.add((path, uid, size, sha)))
      ..scan = ((p) async => scanned.add(p));
    final kept = await streamer.keep(['isobel', 'army']);
    expect(kept, {'isobel'}, reason: 'only what is whole in the cache');
    final dest = '${dir.path}/Music/Björk/Post/Isobel.flac';
    expect(File(dest).readAsBytesSync(), file);
    expect(joined.single, (dest, 'isobel', 4000, shaOf(file)));
    expect(scanned, [dest]);
    expect(await cache.finished(streamKey(c)), isNull, reason: 'moved out');
    expect(await streamer.keep(['isobel']), isEmpty);
  });

  test(
    'offline keep applies the phone policy to a cached lossless copy',
    () async {
      final raw = bytesOf(4000);
      final source = copy(
        file: 1,
        device: 'mac',
        sha: shaOf(raw),
        path: 'Album/Tone.flac',
      );
      final stream = await SongStream.open(
        cache,
        streamKey(source),
        sha: source.sha,
        sources: [RangeSource('mac', 'Studio Mac', FakeHolder(raw).fetch)],
        chunk: 1000,
      );
      expect(await stream.fill(), isTrue);
      final requests = <(String, String, FormatProfile)>[];
      final streamer =
          SongStreamer(
              cache: cache,
              copies: (_) async => [source],
              devices: ({fill = false}) => const [],
              metered: () async => false,
              pref: (_) => null,
              savePref: (_, _) async {},
            )
            ..receiveDir = (() async => '${dir.path}/Music')
            ..join = ((_, _, _, _, _) async =>
                fail('The original should remain cached'))
            ..convertKept = ((file, uid, destination, format) async {
              expect(await file.readAsBytes(), raw);
              requests.add((uid, destination, format));
            });
      expect(await streamer.keep(['tone'], format: FormatProfile.aac192), {
        'tone',
      });
      expect(requests.single, (
        'tone',
        '${dir.path}/Music/Tone.flac',
        FormatProfile.aac192,
      ));
      expect(
        await (await cache.finished(streamKey(source)))!.readAsBytes(),
        raw,
      );
    },
  );
}
