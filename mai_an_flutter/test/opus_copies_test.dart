// The phone's Opus copies: sent while they are made (5.3).
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show OpusMp4;
import 'package:mai_an_lab/stream/opus_copies.dart';
import 'package:mai_an_lab/sync/file_range_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

/// A song of [seconds]: every packet is filled with its own number. It
/// waits [each] for a second of it, and breaks at [breaks].
class _Fake implements OpusPackets {
  _Fake(this.seconds, {this.each = Duration.zero, this.breaks});
  final int seconds;
  final Duration each;
  final int? breaks;
  int _at = 0;

  @override
  int get samples => seconds * OpusMp4.rate;

  @override
  Uint8List next() {
    final left = OpusMp4(samples).packets - _at;
    if (_at == breaks) throw StateError('Broken file');
    sleep(each);
    final n = left < 50 ? left : 50;
    final b = Uint8List(n * _packet);
    for (var i = 0; i < b.length; i++) {
      b[i] = (_at + i ~/ _packet) % 251;
    }
    _at += n;
    return b;
  }

  @override
  void close() {}
}

/// A packet at 192 kbps.
const _packet = 480;

OpusPackets _quick(String path) => _Fake(10);
OpusPackets _slow(String path) =>
    _Fake(60, each: const Duration(milliseconds: 20));
OpusPackets _breaks(String path) =>
    _Fake(60, each: const Duration(milliseconds: 5), breaks: 500);
OpusPackets _never(String path) => throw StateError('Not a lossless file');

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('maian_opus'));
  tearDown(() => dir.deleteSync(recursive: true));

  String song(String name) =>
      (File('${dir.path}/$name.flac')..writeAsStringSync(name)).path;
  OpusCopies copies(OpusOpener opener, {int keep = 4}) => OpusCopies(
    dir: Directory('${dir.path}/opus'),
    opener: opener,
    keep: keep,
  );
  List<String> kept() => [
    for (final f in Directory('${dir.path}/opus').listSync())
      f.path.split('/').last.split('.').last,
  ]..sort();

  test('it can be read while the rest is made, and is made once', () async {
    final c = copies(_slow), path = song('a');
    final both = await Future.wait([c.open(path), c.open(path)]);
    final (:copy, :file) = both.first;
    expect(both.last.copy, same(copy));
    final m = OpusMp4(60 * OpusMp4.rate);
    expect(copy.size, m.size);
    expect(copy.here, lessThan(copy.size));
    await copy.upTo(m.header.length + 480);
    expect(file.readSync(m.header.length), m.header);
    await copy.done;
    expect(file.lengthSync(), m.size);
    for (final b in both) {
      b.file.closeSync();
    }
    expect(kept(), ['mp4']);
    // There now: nothing more to wait for.
    final again = await c.open(path);
    await again.copy.done;
    expect(again.file.lengthSync(), m.size);
    again.file.closeSync();
  });

  test('a file that can\'t be converted, or breaks off, says so', () async {
    await expectLater(
      copies(_never).open(song('mp3')),
      throwsA(
        isA<RpcException>().having((e) => (e.code, e.message), 'why', (
          RpcException.unavailable,
          'Not a lossless file',
        )),
      ),
    );
    final r = await copies(_breaks).open(song('b'));
    await expectLater(
      r.copy.upTo(r.copy.size),
      throwsA(
        isA<RpcException>().having((e) => e.message, 'why', 'Broken file'),
      ),
    );
    r.file.closeSync();
    expect(kept(), isEmpty, reason: 'no half copy left');
  });

  test('the last few are kept; what an earlier run left goes', () async {
    Directory('${dir.path}/opus').createSync();
    File('${dir.path}/opus/old.part').createSync();
    final c = copies(_quick, keep: 2);
    for (final n in ['a', 'b', 'c']) {
      final r = await c.open(song(n));
      await r.copy.done;
      r.file.closeSync();
    }
    expect(kept(), ['mp4', 'mp4']);
  });

  test('a third song stops the one nobody waits for, which starts anew when '
      'it is asked for again', () async {
    final c = copies(_slow);
    final first = await c.open(song('a'));
    final second = await c.open(song('b'));
    unawaited(second.copy.upTo(second.copy.size).catchError((_) {}));
    final third = await c.open(song('c'));
    await expectLater(first.copy.done, throwsA(isA<RpcException>()));
    await second.copy.done;
    final again = await c.open(song('a'));
    await again.copy.done;
    await third.copy.done;
    for (final r in [first, second, third, again]) {
      r.file.closeSync();
    }
    expect(kept(), ['mp4', 'mp4', 'mp4']);
  });

  test(
    'file.range version 3 sends a part before the song is converted',
    () async {
      final flac = song('a');
      final sent = <List<int>>[];
      final svc = FileRangeService(
        find: ({sha, loc, path}) async => {'path': flac, 'sha': 'aa'},
        upload: () => (bytes, _) async {
          sent.add(bytes);
          return '${sent.length}';
        },
        opus: copies(_slow).open,
      );
      final rpc = RpcRegistry();
      svc.registerRpc(rpc);
      expect(rpc.can['file.range'], 3);
      final m = OpusMp4(60 * OpusMp4.rate);
      final sw = Stopwatch()..start();
      final first = await svc.range({
        'sha': 'aa',
        'start': 0,
        'length': m.header.length,
        'as': 'opus_192k',
      });
      expect((first['total'], first['length']), (m.size, m.header.length));
      expect(first['sha'], isNull);
      expect(sent.single, m.header);
      expect(sw.elapsedMilliseconds, lessThan(1000), reason: 'all takes 1.2 s');
      // The end, which isn't made yet.
      final last = await svc.range({
        'sha': 'aa',
        'start': m.size - 480,
        'length': 5000,
        'as': 'opus_192k',
      });
      expect(last['length'], 480);
      expect(sent.last, everyElement((m.packets - 1) % 251));
      await expectLater(
        svc.range({'sha': 'aa', 'start': 0, 'length': 9, 'as': 'aac_256k'}),
        throwsA(isA<RpcException>()),
        reason: 'this one makes no AAC',
      );
    },
  );

  // `cargo build --release --features opus` in maian_p2p makes it.
  final lib = File(
    Platform.environment['MAIAN_P2P_LIB'] ??
        '../maian_p2p/target/release/libmaian_p2p'
            '.${Platform.isMacOS ? 'dylib' : 'so'}',
  ).absolute;
  final there =
      lib.existsSync() &&
      DynamicLibrary.open(lib.path).providesSymbol('maian_opus_open');
  test(
    'the app\'s own library makes the packets the header promises',
    () {
      // A second and a half of silence, 16-bit mono at 44.1 kHz.
      const bytes = 44100 * 3;
      final b = BytesBuilder()
        ..add('RIFF'.codeUnits)
        ..add(_le([(bytes + 36, 4)]))
        ..add('WAVEfmt '.codeUnits)
        ..add(
          _le([
            (16, 4),
            (1, 2),
            (1, 2),
            (44100, 4),
            (88200, 4),
            (2, 2),
            (16, 2),
          ]),
        )
        ..add('data'.codeUnits)
        ..add(_le([(bytes, 4)]))
        ..add(Uint8List(bytes));
      final wav = File('${dir.path}/s.wav')..writeAsBytesSync(b.toBytes());
      final from = NativeOpus.openWith(DynamicLibrary.open(lib.path), wav.path);
      expect(from.samples, 72000);
      var n = 0;
      while (true) {
        final got = from.next().length;
        if (got == 0) break;
        n += got;
      }
      from.close();
      expect(n, OpusMp4(72000).audioBytes);
      expect(
        () => NativeOpus.openWith(DynamicLibrary.open(lib.path), song('x')),
        throwsStateError,
      );
    },
    skip: there ? false : 'build it: cargo build --release --features opus',
  );
}

List<int> _le(List<(int, int)> v) => [
  for (final (x, n) in v)
    for (var i = 0; i < n; i++) x >> 8 * i & 255,
];
