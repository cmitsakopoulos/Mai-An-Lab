import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/party.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/sync/party_phone.dart';

/// The phone's party queue (PLAN_FRIENDS F5): a guest on the Wi-Fi finds a
/// song by name and it lands at the end of this phone's queue.
void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('phone_party');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
    );
    await repo.insertTracksBatch([
      for (final (t, a) in const [('Odd Band', 'Ana'), ('Night Walk', 'Ben')])
        ScannedTrack(
          title: t,
          artist: a,
          album: 'One',
          year: '2020',
          genre: 'Pop',
          duration: 200,
          path: '/m/$t.flac',
          format: 'FLAC',
          addedDate: 1000,
          trackNum: 1,
        ),
    ], const {});
  });
  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  Future<Map<String, Object?>> call(
    Uri base,
    String path, [
    Map<String, Object?>? body,
  ]) async {
    final c = HttpClient();
    try {
      final u = Uri.parse('$base/$path');
      final req = body == null ? await c.getUrl(u) : await c.postUrl(u);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final text = await res.transform(utf8.decoder).join();
      return {
        'status': res.statusCode,
        ...?jsonDecode(text) as Map?,
      }.cast<String, Object?>();
    } finally {
      c.close(force: true);
    }
  }

  test('no Wi-Fi: the party is refused', () async {
    final p = PhoneParty(
      repository: () => repo,
      deviceName: () async => 'Pixel',
      lib: () => null,
      localIp: () async => '127.0.0.1',
    );
    await expectLater(p.start(), throwsA(isA<PartyRefused>()));
    expect(p.on, isFalse);
  });

  test('a guest adds a song; the phone queues it; the link ends', () async {
    final queued = <(String, String)>[];
    final p = PhoneParty(
      repository: () => repo,
      deviceName: () async => 'Pixel',
      lib: () => null,
      localIp: () async => '192.168.1.20',
    );
    final now = await repo.songUidAt('/m/Night Walk.flac');
    p
      ..playerNow = (() async => (
        songUid: now,
        posMs: 1000,
        durMs: 200000,
        playing: true,
        upcoming: const <String>[],
      ))
      ..addSong = (String uid, String by) async {
        queued.add((uid, by));
        return true;
      };
    await p.start(hours: 1);
    addTearDown(p.stop);
    expect(p.on, isTrue);
    final url = Uri.parse(p.toJson()['url'] as String);
    expect(url.host, '192.168.1.20');
    final port = url.port;
    final base = url.replace(host: '127.0.0.1', port: port);

    const g = 'guest-aaaaaaaaaaaaaaaa';
    expect(
      (await call(base, 'api/hello', {'g': g, 'name': 'Zoe'}))['status'],
      200,
    );
    final found = await call(base, 'api/search?g=$g&q=odd');
    final songs = (found['songs'] as List).cast<Map<String, Object?>>();
    expect(songs.single['title'], 'Odd Band');
    // Guests never see paths or uids.
    expect(jsonEncode(found), isNot(contains('/m/')));
    expect(jsonEncode(found), isNot(contains(now)));

    final added = await call(base, 'api/add', {
      'g': g,
      'id': songs.single['id'],
    });
    expect(added['status'], 200);
    await p.report();
    final odd = await repo.songUidAt('/m/Odd Band.flac');
    expect(queued, [(odd, 'Zoe')]);

    final state = await call(base, 'api/state?g=$g');
    expect((state['now'] as Map)['title'], 'Night Walk');

    await p.stop();
    expect(p.on, isFalse);
  });
}
