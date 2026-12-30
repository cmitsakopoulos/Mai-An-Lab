// 5.3 H3: the fill on the phone. One loop on the stream path: a song this
// phone should hold is streamed whole in the background from the device
// that has it, made smaller by that device when the keep format asks, and
// kept in the download folder.
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, SongCopy, StreamCache, StreamDevice, StreamNotNow;
import 'package:mai_an_lab/stream/streamer.dart';

Uint8List bytesOf(int n, [int seed = 7]) =>
    Uint8List.fromList(List.generate(n, (i) => (i * seed + i ~/ 256) % 256));

String shaOf(List<int> b) => '${sha256.convert(b)}';

SongCopy copy({
  required int file,
  required String device,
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
  'device_name': device,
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

typedef Joined = ({
  String path,
  String uid,
  SongCopy copy,
  int size,
  String? sha,
});

void main() {
  late Directory dir;
  late StreamCache cache;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_fill');
    cache = StreamCache(Directory('${dir.path}/cache'));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  final file = bytesOf(4000);
  final lite = bytesOf(1200, 11);

  ({
    SongStreamer st,
    List<Joined> joined,
    List<String> asked,
    List<String> converted,
  })
  make({
    required List<SongCopy> copies,
    bool connected = true,
    bool canConvert = true,
  }) {
    final joined = <Joined>[];
    final asked = <String>[];
    final converted = <String>[];
    final st =
        SongStreamer(
            cache: cache,
            copies: (_) async => copies,
            devices: ({fill = false}) => [
              StreamDevice(
                uid: 'mac',
                name: 'Studio Mac',
                connected: connected,
                fetch: (c, s, n) async {
                  asked.add('original');
                  final end = (s + n).clamp(0, file.length);
                  return (
                    bytes: Uint8List.sublistView(file, s, end),
                    total: file.length,
                  );
                },
                fetchConverted: (c, s, n, as) async {
                  asked.add(as);
                  if (!canConvert) throw Exception('409: can\'t convert');
                  final end = (s + n).clamp(0, lite.length);
                  return (
                    bytes: Uint8List.sublistView(lite, s, end),
                    total: lite.length,
                  );
                },
              ),
            ],
            metered: () async => false,
            pref: (_) => null,
            savePref: (_, _) async {},
          )
          ..receiveDir = (() async => '${dir.path}/music')
          ..folders = ((_) async => (artist: 'Björk', album: 'Post'))
          ..join = ((path, uid, c, size, sha) async =>
              joined.add((path: path, uid: uid, copy: c, size: size, sha: sha)))
          ..convertKept = ((f, uid, dest, format) async =>
              converted.add('${format.wire}:$dest'));
    return (st: st, joined: joined, asked: asked, converted: converted);
  }

  final flac = copy(
    file: 1,
    device: 'mac',
    size: 4000,
    sha: shaOf(file),
    bitDepth: 16,
    sampleRate: 44100,
  );

  test('a missing song is streamed whole and kept as it is', () async {
    final f = make(copies: [flac]);
    expect(await f.st.fill('s1'), isTrue);
    final j = f.joined.single;
    expect(j.path, '${dir.path}/music/Björk/Post/a.flac');
    expect(File(j.path).readAsBytesSync(), file);
    expect(j.sha, shaOf(file));
    expect(f.asked.toSet(), {'original'});
    // Nothing left in the cache: it moved.
    expect(await cache.usage(), 0);
  });

  test('kept in a smaller quality the device converts it and the smaller '
      'copy is kept, with the format\'s facts', () async {
    final f = make(copies: [flac]);
    expect(await f.st.fill('s1', format: FormatProfile.high), isTrue);
    expect(f.asked.toSet(), {FormatProfile.high.wire});
    final j = f.joined.single;
    expect(j.path, endsWith('/music/Björk/Post/a.m4a'));
    expect(File(j.path).readAsBytesSync(), lite);
    expect(j.copy.codec, 'AAC');
    expect(j.sha, isNull, reason: 'converted bytes are this copy\'s own');
  });

  test('a device that can\'t convert sends the file as it is, made smaller '
      'here', () async {
    final f = make(copies: [flac], canConvert: false);
    expect(await f.st.fill('s1', format: FormatProfile.high), isTrue);
    expect(f.asked.first, FormatProfile.high.wire);
    final i = f.asked.indexOf('original');
    expect(f.asked.take(i).toSet(), {FormatProfile.high.wire});
    expect(f.asked.skip(i).toSet(), {'original'});
    expect(f.joined, isEmpty);
    expect(f.converted.single, startsWith('${FormatProfile.high.wire}:'));
  });

  test('a song held here is left alone, unless the fill asks for a better '
      'copy', () async {
    final mp3 = copy(
      file: 2,
      device: 'phone',
      here: true,
      codec: 'mp3',
      bitrate: 128,
      path: '/phone/a.mp3',
    );
    final f = make(copies: [mp3, flac]);
    expect(await f.st.fill('s1'), isFalse);
    expect(f.asked, isEmpty);
    expect(await f.st.fill('s1', again: true), isTrue);
    expect(f.joined.single.copy.codec?.toLowerCase(), 'flac');
  });

  test('no device that holds it in reach: not now, quietly', () async {
    final f = make(copies: [flac], connected: false);
    await expectLater(f.st.fill('s1'), throwsA(isA<StreamNotNow>()));
    expect(f.asked, isEmpty);
  });
}
