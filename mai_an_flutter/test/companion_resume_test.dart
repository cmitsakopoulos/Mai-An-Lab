import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';

/// A Mac that speaks just enough HTTP to drop a transfer half way, and to
/// answer `Range` the way mai_an_mac's `_sendFile` does (A5).
class _Mac {
  _Mac(this.body, this.tag);
  List<int> body;
  String tag;

  /// Bytes to send before cutting the next whole-file answer off.
  int? cutAfter;
  final requests = <Map<String, String>>[];
  late final ServerSocket _server;

  Future<String> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_serve);
    return 'http://127.0.0.1:${_server.port}'
        '/api/v1/tracks/stream?path=%2FMusic%2FSong.flac&quality=original';
  }

  Future<void> close() => _server.close();

  Future<void> _serve(Socket s) async {
    final head = StringBuffer();
    await for (final c in s) {
      head.write(latin1.decode(c));
      if (head.toString().contains('\r\n\r\n')) break;
    }
    final lines = head.toString().split('\r\n');
    final h = <String, String>{
      for (final l in lines.skip(1))
        if (l.contains(':'))
          l.substring(0, l.indexOf(':')).toLowerCase(): l
              .substring(l.indexOf(':') + 1)
              .trim(),
    };
    requests.add(h);
    final etag = '"$tag"';
    var first = 0;
    final range = RegExp(r'bytes=(\d+)-').firstMatch(h['range'] ?? '');
    final partial =
        range != null && (h['if-range'] == null || h['if-range'] == etag);
    if (partial) first = int.parse(range[1]!);
    final rest = body.sublist(first);
    s.write(
      partial
          ? 'HTTP/1.1 206 Partial Content\r\n'
                'Content-Range: bytes $first-${body.length - 1}/${body.length}\r\n'
          : 'HTTP/1.1 200 OK\r\n',
    );
    s.write(
      'Content-Length: ${rest.length}\r\nETag: $etag\r\n'
      'Accept-Ranges: bytes\r\nConnection: close\r\n\r\n',
    );
    final cut = cutAfter;
    if (cut != null && !partial) {
      cutAfter = null;
      s.add(rest.sublist(0, cut));
      await s.flush();
      s.destroy();
      return;
    }
    s.add(rest);
    await s.flush();
    await s.close();
  }
}

List<String> _pieces(Directory d) => [
  for (final e in d.listSync())
    if (e.path.endsWith('.part')) e.path.split('/').last,
];

void main() {
  late Directory dir;
  late _Mac mac;
  late String url;
  final song = List.generate(50000, (i) => i * 7 % 251);

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('resume');
    mac = _Mac(song, '50000-1');
    url = await mac.start();
  });
  tearDown(() async {
    await mac.close();
    dir.deleteSync(recursive: true);
  });

  test('a dropped transfer keeps its piece and resumes from it', () async {
    mac.cutAfter = 20000;
    await expectLater(companionDownload(url, dir.path), throwsA(anything));
    expect(_pieces(dir), hasLength(1));
    expect(File('${dir.path}/Song.flac').existsSync(), isFalse);

    final paths = await companionDownload(url, dir.path);
    expect(paths.single, '${dir.path}/Song.flac');
    expect(File(paths.single).readAsBytesSync(), song);
    expect(mac.requests.last['range'], 'bytes=20000-');
    expect(mac.requests.last['if-range'], '"50000-1"');
    expect(_pieces(dir), isEmpty);
  });

  test('a file that changed on the Mac starts over, whole', () async {
    mac.cutAfter = 20000;
    await expectLater(companionDownload(url, dir.path), throwsA(anything));
    mac
      ..body = List.generate(40000, (i) => i % 13)
      ..tag = '40000-2';
    final paths = await companionDownload(url, dir.path);
    expect(File(paths.single).readAsBytesSync(), mac.body);
    expect(_pieces(dir), isEmpty);
  });

  test('a cancelled transfer leaves nothing behind', () async {
    await expectLater(
      companionDownload(url, dir.path, isCancelled: () => true),
      throwsA(isA<JobCancelled>()),
    );
    expect(_pieces(dir), isEmpty);
  });

  test('pieces of other tracks with the same file name are left alone', () {
    final other = File('${dir.path}/.Song.flac.00000000.9-9.part')
      ..writeAsBytesSync([1, 2, 3]);
    return companionDownload(url, dir.path).then((paths) {
      expect(File(paths.single).readAsBytesSync(), song);
      expect(mac.requests.single['range'], isNull);
      expect(other.existsSync(), isTrue);
    });
  });
}
