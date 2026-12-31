import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../src/ffmpeg.dart';
import '../src/pcm_feed.dart';

/// The page's player gets songs decoded, in pieces that join exactly.
Future<void> main() async {
  final ff = await Ffmpeg.find();
  final skip = ff == null ? 'ffmpeg not installed' : null;
  const rate = 44100, secs = 5;
  late Directory tmp;
  late HttpServer http;
  late PcmFeed feed;
  // What the song's server does after so many bytes: null serves it all.
  int? breakAt;

  setUp(() async {
    breakAt = null;
    tmp = Directory.systemTemp.createTempSync('pcm_feed');
    final pcm = Int16List(rate * secs * 2);
    for (var i = 0; i < rate * secs; i++) {
      final v = (sin(2 * pi * 440 * i / rate) * 12000).round();
      pcm[2 * i] = v;
      pcm[2 * i + 1] = -v;
    }
    File('${tmp.path}/a.raw').writeAsBytesSync(pcm.buffer.asUint8List());
    if (ff != null) {
      final r = await Process.run(ff.path, [
        '-f', 's16le', '-ar', '$rate', '-ac', '2', '-i', '${tmp.path}/a.raw', //
        '${tmp.path}/a.flac',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    http.listen((req) async {
      final all = File('${tmp.path}/a.flac').readAsBytesSync();
      final range = RegExp(
        r'bytes=(\d+)-',
      ).firstMatch(req.headers.value('range') ?? '');
      final from = range == null ? 0 : int.parse(range[1]!);
      final res = req.response
        ..statusCode = range == null ? 200 : 206
        ..headers.set('accept-ranges', 'bytes');
      if (range != null) {
        res.headers.set(
          'content-range',
          'bytes $from-${all.length - 1}/${all.length}',
        );
      }
      res.contentLength = all.length - from;
      final stop = breakAt;
      if (stop != null) {
        final s = await res.detachSocket();
        if (from < stop) s.add(all.sublist(from, stop));
        await s.flush().catchError((_) {});
        s.destroy();
        return;
      }
      res.add(all.sublist(from));
      await res.close().catchError((_) {});
    });
    feed = PcmFeed(
      ffmpeg: ff?.path ?? 'ffmpeg',
      base: () => 'http://127.0.0.1:${http.port}',
    );
  });
  tearDown(() async {
    feed.closeAll();
    await http.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  const song = '/api/play/file?id=1';
  Future<Float32List> all(String id) async {
    final b = BytesBuilder();
    for (var k = 0; ; k++) {
      final p = (await feed.piece(id, k))!;
      if (p.isEmpty) break;
      b.add(p);
    }
    return Uint8List.fromList(b.takeBytes()).buffer.asFloat32List();
  }

  test('every sample, once, in order', () async {
    final s = await feed.open(song, rate: rate);
    expect(s.seconds, closeTo(secs, 0.02));
    final x = await all(s.id);
    expect(x.length, rate * secs * 2);
    final raw = File(
      '${tmp.path}/a.raw',
    ).readAsBytesSync().buffer.asInt16List();
    for (var i = 0; i < x.length; i++) {
      if ((x[i] * 32768).round() != raw[i]) fail('sample $i differs');
    }
  }, skip: skip);

  test('from a second on, to the sample', () async {
    final s = await feed.open(song, at: 3.5, rate: rate);
    final x = await all(s.id);
    expect(x.length, (rate * (secs - 3.5) * 2).round());
    final raw = File(
      '${tmp.path}/a.raw',
    ).readAsBytesSync().buffer.asInt16List();
    final from = (rate * 3.5).round() * 2;
    for (var i = 0; i < x.length; i++) {
      if ((x[i] * 32768).round() != raw[from + i]) fail('sample $i differs');
    }
  }, skip: skip);

  test('a mono song is as loud as the file', () async {
    final r = await Process.run(ff!.path, [
      '-y', '-i', '${tmp.path}/a.flac', '-af', 'pan=mono|c0=c0', //
      '${tmp.path}/m.flac',
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    File('${tmp.path}/m.flac').renameSync('${tmp.path}/a.flac');
    final s = await feed.open(song, rate: rate);
    final x = await all(s.id);
    final raw = File(
      '${tmp.path}/a.raw',
    ).readAsBytesSync().buffer.asInt16List();
    for (var i = 0; i < x.length; i += 2) {
      expect(x[i] * s.gain * 32768, closeTo(raw[i], 0.1));
      expect(x[i + 1], x[i]);
    }
  }, skip: skip);

  test('the last piece again; one that went by, or closed: gone', () async {
    final s = await feed.open(song, rate: rate);
    final a = await feed.piece(s.id, 0);
    expect(await feed.piece(s.id, 0), a);
    await feed.piece(s.id, 1);
    expect(await feed.piece(s.id, 0), isNull);
    feed.close(s.id);
    expect(await feed.piece(s.id, 2), isNull);
    expect(await feed.piece('other', 0), isNull);
  }, skip: skip);

  test('a song that breaks off says so, after what came', () async {
    breakAt = File('${tmp.path}/a.flac').lengthSync() ~/ 2;
    final s = await feed.open(song, rate: rate);
    await expectLater(all(s.id), throwsA(isA<FileSystemException>()));
  }, skip: skip);

  test('only this page\'s songs, and no more than a few at once', () async {
    for (final u in [
      'file:///etc/passwd',
      '/etc/passwd',
      'http://example.com/a.flac',
      '@example.com/api/play/file?id=1',
      '/api/play/file?id=1 -y /tmp/x',
      '/api/state?x=1',
    ]) {
      await expectLater(feed.open(u, rate: rate), throwsArgumentError);
    }
    if (skip != null) return;
    final ids = [
      for (var i = 0; i < PcmFeed.most + 1; i++)
        (await feed.open(song, rate: rate)).id,
    ];
    expect(await feed.piece(ids.first, 0), isNull);
    expect(await feed.piece(ids.last, 0), isNotNull);
  });

  test('one left alone ends', () async {
    feed = PcmFeed(
      ffmpeg: ff!.path,
      base: () => 'http://127.0.0.1:${http.port}',
      idle: const Duration(milliseconds: 100),
    );
    final s = await feed.open(song, rate: rate);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await feed.piece(s.id, 0), isNull);
  }, skip: skip);
}
