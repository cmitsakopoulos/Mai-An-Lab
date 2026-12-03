import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/art_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('maian_art_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test(
    'art.covers uploads each album cover once and maps every path',
    () async {
      final cover = File('${tmp.path}/cover.jpg')
        ..writeAsBytesSync([0xFF, 0xD8, 1, 2]);
      final big = File('${tmp.path}/big.jpg')
        ..writeAsBytesSync(List.filled(RemoteArtService.maxBytes + 1, 0));
      final uploads = <String>[];
      final svc = RemoteArtService(
        resolve: (p) async => switch (p) {
          '/a/1.flac' || '/a/2.flac' => cover.path,
          '/b/1.flac' => big.path,
          _ => null,
        },
        upload: (key, bytes) async => uploads.add(key),
      );
      final res = await svc.covers({
        'paths': ['/a/1.flac', '/a/2.flac', '/b/1.flac', '/c/1.flac', 7],
      });
      final covers = res['covers'] as Map;
      final key = RemoteArtService.keyFor(cover.path);
      expect(covers, {
        '/a/1.flac': key,
        '/a/2.flac': key,
        '/b/1.flac': null,
        '/c/1.flac': null,
      });
      expect(uploads, [key]);
    },
  );

  test('art.covers says so when the Mac cannot be reached', () async {
    final cover = File('${tmp.path}/cover.jpg')..writeAsBytesSync([0xFF, 0xD8]);
    final svc = RemoteArtService(
      resolve: (_) async => cover.path,
      upload: (_, _) async => throw const SocketException('down'),
    );
    expect(
      () => svc.covers({
        'paths': ['/a.flac'],
      }),
      throwsA(
        isA<RpcException>().having(
          (e) => e.code,
          'code',
          RpcException.unavailable,
        ),
      ),
    );
    expect(() => svc.covers({}), throwsA(isA<RpcException>()));
  });

  test('art.covers is advertised', () {
    final rpc = RpcRegistry();
    RemoteArtService(
      resolve: (_) async => null,
      upload: (_, _) async {},
    ).registerRpc(rpc);
    expect(rpc.can['art.covers'], 1);
  });
}
