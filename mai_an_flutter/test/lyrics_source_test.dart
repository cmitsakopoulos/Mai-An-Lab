// Lyrics on the phone (5.1): kept in the catalogue, looked up once, a miss
// never replacing words found, typed ones kept as the user's.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show LrcLib, LyricsLookupError;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/lyrics_source.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late HttpServer server;
  late LyricsSource src;
  final asked = <Uri>[];
  Object? Function(Uri u) answer = (_) => null;
  var status = 200;

  setUp(() async {
    asked.clear();
    status = 200;
    dir = Directory.systemTemp.createTempSync('lyrics_src');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
        (
          "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
          const [],
        ),
        (
          'INSERT INTO tracks (id, album_id, title, track_num, path, '
              "duration, format, added_date) VALUES (1, 1, 'Here', 1, "
              "'/m/here.flac', 200, 'flac', 100)",
          const [],
        ),
      ],
    );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      asked.add(req.uri);
      final a = answer(req.uri);
      req.response.statusCode = a == null ? 404 : status;
      req.response.write(jsonEncode(a ?? {'message': 'not found'}));
      req.response.close();
    });
    src = LyricsSource(
      () => repo,
      companion: () => null,
      lib: LrcLib(
        userAgent: 'test',
        base: 'http://127.0.0.1:${server.port}/api',
      ),
    );
  });
  tearDown(() async {
    src.close();
    await server.close(force: true);
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  test('looked up once, kept, then read from the library', () async {
    final uid = (await repo.songUidAt('/m/here.flac'))!;
    expect(await repo.lyricsOf(uid), isNull, reason: 'never looked up');
    answer = (u) => u.path.endsWith('/get')
        ? {
            'syncedLyrics': '[00:01.00]first\n[00:05.00]second',
            'plainLyrics': 'first\nsecond',
            'duration': 200,
          }
        : null;
    final l = (await src.forSong(uid))!;
    expect(l.synced, isTrue);
    expect(l.lines.map((x) => x.text), ['first', 'second']);
    expect(asked.single.queryParameters['artist_name'], 'Ana');
    expect(asked.single.queryParameters['track_name'], 'Here');
    expect((await repo.lyricsOf(uid))!.source, 'lrclib');

    asked.clear();
    expect((await src.forSong(uid))!.synced, isTrue);
    expect(asked, isEmpty, reason: 'kept: no second lookup');

    // Looked up again and missed: the words found stay.
    answer = (_) => null;
    expect((await src.forSong(uid, force: true))!.synced, isTrue);
    expect(asked, isNotEmpty);
  });

  test('a busy LRCLIB is an error only when nothing is kept', () async {
    final uid = (await repo.songUidAt('/m/here.flac'))!;
    status = 503;
    answer = (_) => {'message': 'busy'};
    await expectLater(src.forSong(uid), throwsA(isA<LyricsLookupError>()));
  });

  test('typed lyrics are the user\'s; empty says there are none', () async {
    final uid = (await repo.songUidAt('/m/here.flac'))!;
    final l = (await src.set(uid, '[00:02.00]mine'))!;
    expect((l.synced, l.source), (true, 'manual'));
    final none = (await src.set(uid, ''))!;
    expect((none.found, none.stale), (false, false));
    expect(await src.forSong(uid), isNotNull);
    expect(asked, isEmpty, reason: 'a song said to have none isn\'t asked');
    expect(await src.forSong('no-such-song'), isNull);
  });
}
