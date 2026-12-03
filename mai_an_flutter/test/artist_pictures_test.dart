import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/artist_pictures.dart';
import 'package:mai_an_lab/sync/art_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('maian_artists_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ArtistPictures make(
    Map<String, String?> urls,
    List<String> asked, {
    List<int>? Function(Uri)? bytes,
    DateTime Function()? clock,
  }) => ArtistPictures(
    dir: Directory('${tmp.path}/artists'),
    find: (n) async {
      asked.add(n);
      return urls[n];
    },
    download: (u) async => bytes == null ? [0xFF, 0xD8, 1] : bytes(u),
    clock: clock,
  );

  test('a found picture is kept and not looked up again', () async {
    final asked = <String>[];
    final pics = make({'Björk': 'https://x.dzcdn.net/a.jpg'}, asked);
    final f = await pics.fileFor('Björk');
    expect(f, isNotNull);
    expect(File(f!).readAsBytesSync(), [0xFF, 0xD8, 1]);
    expect(await pics.fileFor('björk'), f);
    expect(pics.known('BJÖRK'), f);
    expect(asked, ['Björk']);
    pics.flush();
    // A fresh store reads the index back.
    final again = make({}, asked);
    expect(again.known('Björk'), f);
  });

  test('no picture is remembered for a while; offline is not', () async {
    final asked = <String>[];
    var now = DateTime(2026, 12, 3);
    final pics = make({'None': '', 'Off': null}, asked, clock: () => now);
    expect(await pics.fileFor('None'), isNull);
    expect(pics.knownMissing('None'), isTrue);
    expect(await pics.fileFor('None'), isNull);
    expect(await pics.fileFor('Off'), isNull);
    expect(pics.knownMissing('Off'), isFalse);
    expect(await pics.fileFor('Off'), isNull);
    expect(asked, ['None', 'Off', 'Off']);
    now = now.add(ArtistPictures.missFor + const Duration(days: 1));
    expect(pics.knownMissing('None'), isFalse);
  });

  test(
    'a failed download is tried again; an oversized one is a miss',
    () async {
      final asked = <String>[];
      final fail = make(
        {'A': 'https://x.dzcdn.net/a.jpg'},
        asked,
        bytes: (_) => null,
      );
      expect(await fail.fileFor('A'), isNull);
      expect(fail.knownMissing('A'), isFalse);
      final big = make(
        {'B': 'https://x.dzcdn.net/b.jpg'},
        asked,
        bytes: (_) => List.filled(ArtistPictures.maxBytes + 1, 0),
      );
      expect(await big.fileFor('B'), isNull);
      expect(big.knownMissing('B'), isTrue);
    },
  );

  test(
    'art.artists uploads pictures and leaves out names it could not reach',
    () async {
      final asked = <String>[];
      final pics = make({
        'A': 'https://x.dzcdn.net/a.jpg',
        'B': '',
        'C': null,
      }, asked);
      final uploads = <String>[];
      final svc = RemoteArtService(
        resolve: (_) async => null,
        upload: (k, _) async => uploads.add(k),
        artists: pics,
      );
      final res = await svc.artistPictures({
        'names': ['A', 'B', 'C', 'A', 7, ''],
      });
      final covers = res['covers'] as Map;
      expect(covers.keys, unorderedEquals(['A', 'B']));
      expect(covers['B'], isNull);
      expect(covers['A'], RemoteArtService.keyFor(pics.known('A')!));
      expect(uploads, [covers['A']]);
      expect(() => svc.artistPictures({}), throwsA(isA<RpcException>()));
    },
  );

  test('art.artists stops looking up online after its time budget', () async {
    final asked = <String>[];
    final pics = ArtistPictures(
      dir: Directory('${tmp.path}/slow'),
      find: (n) async {
        asked.add(n);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return '';
      },
      download: (_) async => null,
    );
    final svc = RemoteArtService(
      resolve: (_) async => null,
      upload: (_, _) async {},
      artists: pics,
      lookupBudget: const Duration(milliseconds: 10),
    );
    final res = await svc.artistPictures({
      'names': ['A', 'B', 'C'],
    });
    expect((res['covers'] as Map).keys.length, lessThan(3));
    expect(asked.length, lessThan(3));
  });

  test('art.artists is advertised only with a picture store', () {
    final rpc = RpcRegistry();
    RemoteArtService(
      resolve: (_) async => null,
      upload: (_, _) async {},
    ).registerRpc(rpc);
    expect(rpc.can['art.artists'], isNull);
    final rpc2 = RpcRegistry();
    RemoteArtService(
      resolve: (_) async => null,
      upload: (_, _) async {},
      artists: make({}, []),
    ).registerRpc(rpc2);
    expect(rpc2.can['art.artists'], 1);
  });
}
