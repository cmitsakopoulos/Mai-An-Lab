// Playing the library's songs wherever they are (5.3 T22): a tap on one only
// the computer has streams it, in the list it was tapped in; what can't play
// now is left out and said.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show SongCopy, StreamCache, StreamDevice;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/play_songs.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'fake_backend.dart';
import 'sync_fakes.dart';

class _Host implements SyncHost {
  @override
  bool inBackground = false;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

Track _here(int i) => Track(
  id: i,
  path: '/m/$i.flac',
  title: 'Here $i',
  artist: 'Ana',
  album: 'One',
  duration: 200,
  format: 'flac',
);

Track _away(String uid, {bool canGet = true}) => Track(
  id: -1,
  path: '',
  title: 'Away $uid',
  artist: 'Ana',
  album: 'One',
  duration: 200,
  format: 'flac',
  songUid: uid,
  onPhone: false,
  canGet: canGet,
);

void main() {
  late Directory dir;
  late PlayerController player;
  late CompanionSyncManager sync;
  late List<String> said;
  var connected = true;

  setUp(() async {
    connected = true;
    said = [];
    dir = Directory.systemTemp.createTempSync('play_songs');
    player = PlayerController(
      backend: FakeBackend(),
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
    );
    await player.init();
    sync =
        CompanionSyncManager(
            _Host(),
            listenerFactory: (f) => FakeListener(f, []),
          )
          ..streamer = SongStreamer(
            cache: StreamCache(Directory('${dir.path}/cache')),
            copies: (_) async => [
              SongCopy.fromRow({
                'id': 1,
                'song_id': 1,
                'dev': 'mac',
                'device_name': 'Studio',
                'path': '/m/a.flac',
                'location': 'Music',
                'kind': 'folder',
                'loc_uid': 'l',
                'codec': 'flac',
                'size': 1000,
                'duration': 200.0,
              }, here: 'phone'),
            ],
            devices: ({fill = false}) => [
              StreamDevice(
                uid: 'mac',
                name: 'Studio',
                connected: connected,
                fetch: (c, s, n) async => (bytes: Uint8List(n), total: 1000),
              ),
            ],
            metered: () async => false,
            pref: (_) => null,
            savePref: (_, _) async {},
          );
  });

  tearDown(() async {
    await player.flush();
    player.dispose();
    sync.dispose();
    dir.deleteSync(recursive: true);
  });

  List<String> queue() => [for (final e in player.queue.entries) e.path];

  test('one key for a song, here or not', () {
    expect(_here(1).playPath, '/m/1.flac');
    expect(_away('a').playPath, 'song:a');
  });

  test('a tap plays the song and what follows it in the list', () async {
    final list = [_here(1), _away('a'), _here(2), _away('b', canGet: false)];
    await playSong(sync, player, list[1], context: list, say: said.add);
    await player.settled;
    // 'b' is on a drive nobody has connected.
    expect(queue(), ['/m/1.flac', 'song:a', '/m/2.flac']);
    expect(player.nowPlaying!.path, 'song:a');
    expect(said, isEmpty);
  });

  test('not connected: files play, a streamed one says why', () async {
    connected = false;
    final list = [_here(1), _away('a'), _here(2)];
    await playSong(sync, player, list[0], context: list, say: said.add);
    await player.settled;
    expect(queue(), ['/m/1.flac', '/m/2.flac']);
    expect(said, isEmpty);

    await playSong(sync, player, list[1], context: list, say: said.add);
    await player.settled;
    expect(player.nowPlaying!.path, '/m/1.flac', reason: 'plays on');
    expect(said, hasLength(1));
  });

  test('into the queue: next, last, and what is left out', () async {
    await playSong(
      sync,
      player,
      _here(1),
      context: [_here(1), _here(2)],
      say: said.add,
    );
    await player.settled;
    Future<int> add(List<Track> t, {bool next = false}) async {
      final n = await queueSongs(sync, player, t, next: next, say: said.add);
      await player.settled;
      return n;
    }

    expect(await add([_away('a')], next: true), 1);
    expect(queue(), ['/m/1.flac', 'song:a', '/m/2.flac']);
    // After what was queued by hand, before the rest of the list.
    expect(await add([_away('b')]), 1);
    expect(queue(), ['/m/1.flac', 'song:a', 'song:b', '/m/2.flac']);
    said.clear();
    expect(await add([_here(3), _away('c', canGet: false)]), 1);
    expect(queue()[3], '/m/3.flac');
    expect(said, ["1 song can't stream now, so it is left out."]);
  });
}
