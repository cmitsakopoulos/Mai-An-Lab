import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        FormatProfile,
        RangeSource,
        SongCopy,
        SongStream,
        StreamCache,
        StreamDevice,
        StreamFailed,
        planStream,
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
      final activity = streamer.activity.active().single;
      expect(
        [activity.song, activity.artist, activity.from, activity.to],
        ['Isobel', 'Björk', 'Studio Mac', 'Pixel'],
      );
      expect(activity.bytes, 3000, reason: 'cache reads do not count twice');
      expect(await streamer.usage(), 3000);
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
        devices: () => [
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
        exists: (c) => c.path == '/sdcard/Music/a.flac',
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
      devices: () => [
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
      devices: () => const [],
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
              devices: () => const [],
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
