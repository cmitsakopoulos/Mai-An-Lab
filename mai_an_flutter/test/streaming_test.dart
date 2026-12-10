import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show SongCopy;
import 'package:mai_an_lab/stream/song_audio_source.dart';
import 'package:mai_an_lab/stream/song_stream.dart';
import 'package:mai_an_lab/stream/stream_cache.dart';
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

  group('the cache', () {
    test(
      'parts written out of order are held, merged and read back; a '
      'whole file is checked against its hash and survives a restart',
      () async {
        final file = bytesOf(10000);
        final e = await cache.open('k', total: 10000, sha: shaOf(file));
        await e.write(6000, file.sublist(6000, 8000));
        await e.write(0, file.sublist(0, 3000));
        expect(e.heldUntil(100), 3000);
        expect(e.heldUntil(3000), isNull);
        expect(e.nextHeld(3000), 6000);
        expect(e.nextHeld(8000), 10000);
        expect(await e.finish(), isFalse, reason: 'not whole yet');
        await e.write(3000, file.sublist(3000, 6000));
        await e.write(8000, file.sublist(8000));
        expect(e.have, [(0, 10000)]);
        expect(await e.read(2990, 3010), file.sublist(2990, 3010));
        expect(await e.finish(), isTrue);
        expect(e.done, isTrue);

        final again = StreamCache(Directory('${dir.path}/cache'));
        final f = await again.finished('k');
        expect(f, isNotNull);
        expect(await f!.readAsBytes(), file);
      },
    );

    test('a whole file that doesn\'t match its hash is thrown away', () async {
      final file = bytesOf(4000);
      final e = await cache.open(
        'bad',
        total: 4000,
        sha: shaOf(bytesOf(4000, 3)),
      );
      await e.write(0, file);
      expect(await e.finish(), isFalse);
      expect(await cache.find('bad'), isNull);
      expect(File('${dir.path}/cache/bad.data').existsSync(), isFalse);
    });

    test('over the limit the one played longest ago goes, never one in use; '
        'Clear empties all but what is in use', () async {
      for (final (i, k) in ['old', 'mid', 'new'].indexed) {
        clock = 1000 + i;
        final e = await cache.open(k, total: 1000);
        await e.write(0, bytesOf(1000));
      }
      cache.busy.add('old');
      expect(await cache.usage(), 3000);
      expect(await cache.trim(2000), 1000);
      expect(await cache.find('mid'), isNull, reason: 'old is in use');
      expect(await cache.find('old'), isNotNull);
      expect(await cache.clear(), 1000);
      expect(await cache.find('new'), isNull);
      expect(await cache.usage(), 1000, reason: 'old is still in use');
    });

    test(
      'a file of another size or hash under the same name starts over',
      () async {
        final e = await cache.open('k', total: 100);
        await e.write(0, bytesOf(100));
        final f = await cache.open('k', total: 200);
        expect(f.have, isEmpty);
        expect(f.total, 200);
      },
    );
  });

  group('a song streamed', () {
    test('plays as it arrives: the part asked for first, a seek ahead '
        'fetched where it lands, the rest from the cache', () async {
      final file = bytesOf(5000);
      final mac = FakeHolder(file);
      final s = await SongStream.open(
        cache,
        shaOf(file),
        sha: shaOf(file),
        sources: [RangeSource('mac', 'Studio Mac', mac.fetch)],
        chunk: 1000,
      );
      expect(s.total, 5000);
      expect(mac.asked, [(0, 1000)], reason: 'the first part tells the size');
      // A seek ahead: only what is needed from there.
      expect(await collect(s.read(3500, 4200)), file.sublist(3500, 4200));
      expect(mac.asked.last, (3500, 1000));
      // Back to the start: from the cache, no request.
      mac.asked.clear();
      expect(await collect(s.read(0, 800)), file.sublist(0, 800));
      expect(mac.asked, isEmpty);
      // The whole file: only the gaps are fetched, then it is checked.
      expect(await collect(s.read(0, 5000)), file);
      expect(mac.asked, [(1000, 1000), (2000, 1000), (3000, 500), (4500, 500)]);
      expect(s.done, isTrue);
    });

    test('when its device drops mid-song, another copy with the same hash '
        'carries on from the same byte', () async {
      final file = bytesOf(4000);
      final mac = FakeHolder(file, failAfter: 2);
      final box = FakeHolder(file);
      final s = await SongStream.open(
        cache,
        shaOf(file),
        sha: shaOf(file),
        sources: [
          RangeSource('mac', 'Studio Mac', mac.fetch),
          RangeSource('box', 'box', box.fetch),
        ],
        chunk: 1000,
      );
      expect(await collect(s.read(0, 4000)), file);
      expect(mac.asked, [(0, 1000), (1000, 1000)]);
      expect(box.asked.first, (2000, 1000));
      expect(s.from?.name, 'box');
      expect(s.lastError, contains('gone'));
      expect(s.done, isTrue);
    });

    test('a copy of another size is passed over; with no source left it '
        'says so', () async {
      final file = bytesOf(3000);
      final other = FakeHolder(bytesOf(2500));
      final s = await SongStream.open(
        cache,
        'k',
        sources: [
          RangeSource(
            'mac',
            'Studio Mac',
            FakeHolder(file, failAfter: 1).fetch,
          ),
          RangeSource('box', 'box', other.fetch),
        ],
        chunk: 1000,
      );
      await expectLater(
        collect(s.read(0, 3000)),
        throwsA(
          isA<StreamFailed>().having(
            (e) => e.message,
            'message',
            contains('box has a different file'),
          ),
        ),
      );
    });

    test(
      'fill fetches what is missing ahead of its turn and can stop',
      () async {
        final file = bytesOf(3000);
        final mac = FakeHolder(file);
        final s = await SongStream.open(
          cache,
          shaOf(file),
          sha: shaOf(file),
          sources: [RangeSource('mac', 'Studio Mac', mac.fetch)],
          chunk: 1000,
        );
        var n = 0;
        expect(await s.fill(stop: () => ++n > 1), isFalse);
        expect(await s.fill(), isTrue);
        expect(await (await cache.finished(shaOf(file)))!.readAsBytes(), file);
      },
    );

    test('the player\'s source answers the ranges it asks for', () async {
      final file = bytesOf(3000);
      final mac = FakeHolder(file);
      final streamer = SongStreamer(
        cache: cache,
        copies: (uid) async => [
          copy(file: 1, device: 'mac', size: 3000, sha: shaOf(file)),
        ],
        devices: () => [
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

    test('the best copy on Wi-Fi, the smallest on mobile data; the same '
        'file on another computer is kept to carry on', () {
      final wifi = planStream(
        [hi, hiOnBox, mp3],
        devices: [mac, box],
        metered: false,
      );
      expect(wifi.copy, hi);
      expect(wifi.key, 'aa');
      expect([for (final s in wifi.sources) s.device], ['mac', 'box']);
      final mobile = planStream(
        [hi, hiOnBox, mp3],
        devices: [mac, box],
        metered: true,
      );
      expect(mobile.copy, mp3);
      expect([for (final s in mobile.sources) s.device], ['mac']);
    });

    test('a copy only an unconnected computer holds isn\'t chosen, with '
        'the reason; the phone\'s own file plays from disk', () {
      expect(
        () => planStream([hiOnBox], devices: [mac, box], metered: false),
        throwsA(
          isA<StreamFailed>().having(
            (e) => e.message,
            'message',
            'box isn\'t reachable',
          ),
        ),
      );
      expect(
        () => planStream([], devices: [mac], metered: false),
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
        metered: false,
        exists: (p) => p == '/sdcard/Music/a.flac',
      );
      expect(p.localPath, '/sdcard/Music/a.flac');
      final gone = planStream(
        [hi, mine],
        devices: [mac],
        metered: false,
        exists: (_) => false,
      );
      expect(gone.copy, hi, reason: 'its file isn\'t there now');
    });

    test('a file without a hash is cached under its location and path', () {
      final c = copy(file: 9, device: 'mac', sha: null);
      expect(cacheKey(c), startsWith('f'));
      expect(
        cacheKey(c),
        isNot(cacheKey(copy(file: 9, device: 'mac', path: '/b'))),
      );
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
        devices: () => devices,
        metered: () async => metered,
        pref: (k) => prefs[k],
        savePref: (k, v) async => prefs[k] = v,
      );
      expect(st.mode, StreamMode.wifi, reason: 'the default');
      expect(await st.whyNot(), isNull);
      metered = true;
      expect(await st.whyNot(), contains('Wi-Fi only'));
      await st.setMode(StreamMode.always);
      expect(await st.whyNot(), isNull);
      devices = [];
      expect(await st.whyNot(), 'Not connected to a computer.');
      await st.setMode(StreamMode.off);
      expect(await st.whyNot(), contains('Streaming is off'));
      await expectLater(st.open('song-1'), throwsA(isA<StreamFailed>()));

      final e = await cache.open(shaOf(file), total: 2000, sha: shaOf(file));
      await e.write(0, file);
      await e.finish();
      final (plan, s) = await st.open('song-1');
      expect(plan.key, shaOf(file));
      expect(await collect(s!.read(0, 2000)), file);

      await st.setLimit(1 << 30);
      expect(st.limit, 1 << 30);
    });
  });

  test('a streamed song is named song:<id> in the queue', () {
    expect(streamPath('u1'), 'song:u1');
    expect(streamedSong('song:u1'), 'u1');
    expect(streamedSong('/m/a.flac'), isNull);
    expect(audioMime('MP3'), 'audio/mpeg');
  });
}
