// 5.3: a smaller copy takes the place of a file here. The file goes only
// once the copy was read back and listed; whatever goes wrong before leaves
// it as it was.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        FormatProfile,
        SongCopy,
        StreamCache,
        StreamDevice,
        StreamNotNow,
        StreamSmaller,
        SwapWant;
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/swap_copy.dart';

void main() {
  late Directory dir;
  late File note;
  final opus = File('../mai_an_core/test/fixtures/covered_opus.m4a');
  final big = Uint8List(90000);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('swap');
    note = File('${dir.path}/note');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Directory music() => Directory('${dir.path}/music')..createSync();
  List<String> held() => [
    for (final f in music().listSync(recursive: true))
      f.path.substring(music().path.length + 1),
  ]..sort();

  Future<String> swap(
    String name, {
    FormatProfile format = FormatProfile.opus192,
    double seconds = 1,
    int? size,
    Future<void> Function(String path)? commit,
  }) => swapCopy(
    made: opus,
    old: '${music().path}/$name',
    size: size ?? big.length,
    seconds: seconds,
    format: format,
    note: note,
    commit: (t) async {
      expect((t.facts!.codec, t.facts!.size), ('OPUS', opus.lengthSync()));
      await commit?.call(t.path);
    },
  );
  File old(String name) => File('${music().path}/$name')..writeAsBytesSync(big);

  test(
    'a FLAC gives way under its own name, once the copy is listed',
    () async {
      old('a.b.flac');
      final path = await swap(
        'a.b.flac',
        commit: (path) async => expect(held(), contains('a.b.flac')),
      );
      expect(path, '${music().path}/a.b.m4a');
      expect(held(), ['a.b.m4a']);
      expect(File(path).readAsBytesSync(), opus.readAsBytesSync());
      expect(note.existsSync(), isFalse);
    },
  );

  test('an M4A keeps its name', () async {
    old('a.m4a');
    await swap('a.m4a');
    expect(held(), ['a.m4a']);
    expect(File('${music().path}/a.m4a').lengthSync(), opus.lengthSync());
  });

  test('another song\'s file of that name is left alone', () async {
    old('a.flac');
    File('${music().path}/a.m4a').writeAsStringSync('another');
    await swap('a.flac');
    expect(held(), ['a (2).m4a', 'a.m4a']);
    expect(File('${music().path}/a.m4a').readAsStringSync(), 'another');
  });

  test('not listed: the file is as it was', () async {
    for (final name in ['a.flac', 'a.m4a']) {
      final f = old(name);
      await expectLater(
        swap(name, commit: (_) async => throw StateError('no')),
        throwsStateError,
      );
      expect(held(), [name]);
      expect(f.readAsBytesSync(), big);
      f.deleteSync();
    }
  });

  test('a copy that isn\'t the song, or not smaller, is refused', () async {
    old('a.flac');
    for (final bad in [
      () => swap('a.flac', seconds: 200),
      () => swap('a.flac', size: 5),
      () => swap('a.flac', format: FormatProfile.aac256),
    ]) {
      await expectLater(bad(), throwsA(isA<SwapRefused>()));
      expect(held(), ['a.flac']);
    }
    File('${music().path}/s.flac').writeAsBytesSync([1, 2, 3]);
    await expectLater(swap('s.flac', size: 3), throwsA(isA<SwapRefused>()));
    expect(held(), ['a.flac', 's.flac']);
  });

  test('stopped halfway, the file the library lists stays', () async {
    void halfway() {
      old('a.flac');
      old('a.m4a');
      final aside = Directory('${music().path}/.maian-swap-1')..createSync();
      File('${aside.path}/new').writeAsStringSync('x');
      note.writeAsStringSync(
        jsonEncode({
          'old': '${music().path}/a.flac',
          'new': '${music().path}/a.m4a',
          'aside': aside.path,
        }),
      );
    }

    halfway();
    expect(await mendSwap(note, (_) async => false), endsWith('a.m4a'));
    expect(held(), ['a.flac']);
    halfway();
    expect(await mendSwap(note, (_) async => true), endsWith('a.flac'));
    expect(held(), ['a.m4a']);
    expect(await mendSwap(note, (_) async => true), isNull);
  });

  group('from a computer', () {
    var there = 5000;
    Object? away;
    var asked = <String>[];
    setUp(() {
      there = 5000;
      away = null;
      asked = [];
    });

    SongCopy copy(String device, String path, int size, {bool here = false}) =>
        SongCopy.fromRow({
          'id': here ? 1 : 2,
          'song_id': 1,
          'dev': device,
          'device_name': device,
          'path': path,
          'location': 'Music',
          'kind': here ? 'phone' : 'folder',
          'root': null,
          'loc_uid': 'loc-$device',
          'codec': path.split('.').last,
          'bitrate': here ? 320 : null,
          'sample_rate': 44100,
          'bit_depth': here ? null : 16,
          'size': size,
          'duration': 1.0,
          'sha256': null,
        }, here: here ? device : 'phone');

    (SongStreamer, SwapWant) rig({bool connected = true}) {
      final f = old('a.m4a');
      final bytes = opus.readAsBytesSync();
      final st = SongStreamer(
        cache: StreamCache(Directory('${dir.path}/cache')),
        copies: (_) async => [
          copy('phone', f.path, big.length, here: true),
          copy('server', '/m/a.flac', 5000),
        ],
        devices: ({fill = false}) => [
          StreamDevice(
            uid: 'server',
            name: 'Server',
            connected: connected,
            fetch: (c, s, n) async {
              asked.add('original');
              if (away case final e?) throw e;
              return (bytes: Uint8List(n), total: there);
            },
            fetchConverted: (c, s, n, as) async {
              asked.add(as);
              final end = (s + n).clamp(0, bytes.length);
              return (
                bytes: Uint8List.sublistView(bytes, s, end),
                total: bytes.length,
              );
            },
          ),
        ],
        metered: () async => false,
        pref: (_) => null,
        savePref: (_, _) async {},
      );
      return (
        st,
        SwapWant(
          uid: 's1',
          path: f.path,
          size: big.length,
          duration: 1,
          from: const ['server'],
        ),
      );
    }

    Future<String> run((SongStreamer, SwapWant) r) =>
        r.$1.swap(r.$2, format: FormatProfile.opus192, commit: (_) async {});

    test('the lossless file is asked for first, then its copy', () async {
      final r = rig();
      await run(r);
      expect(asked.first, 'original');
      expect(asked.skip(1).toSet(), {'opus_192k'});
      expect(held(), ['a.m4a']);
      expect(File(r.$2.path).lengthSync(), opus.lengthSync());
      expect(await r.$1.cache.usage(), 0);
    });

    test('nothing is swapped while the lossless file can\'t be read', () async {
      Future<void> stays((SongStreamer, SwapWant) r, Object error) async {
        await expectLater(run(r), throwsA(error));
        expect(asked, isNot(contains('opus_192k')));
        expect(File(r.$2.path).lengthSync(), big.length);
      }

      away = const StreamSmaller('The drive is away');
      await stays(rig(), isA<StreamSmaller>());
      away = null;
      there = 4000;
      await stays(rig(), isA<SwapRefused>());
      await stays(rig(connected: false), isA<StreamNotNow>());
      final busy = rig()..$1.inUse = (path, {required moves}) => !moves;
      await stays(busy, isA<StreamNotNow>());
    });
  });
}
