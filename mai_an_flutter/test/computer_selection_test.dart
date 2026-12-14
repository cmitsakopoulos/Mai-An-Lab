import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/grey_actions.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';

import 'computer_remote_test.dart' show FakeComputer, track;
import 'fake_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late FakeBackend backend;
  late FakeComputer mac;
  late PlayerController phone;
  late ComputerRemote remote;
  late List<String> requests;
  var allowStream = false;

  Future<void> openPhone() async {
    backend = FakeBackend();
    phone = PlayerController(
      backend: backend,
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
    );
    await phone.init();
    remote = ComputerRemote(
      phone,
      link: mac.link,
      every: const Duration(hours: 1),
      prefs: phone.prefs,
      allowReturnStream: (uid, title) async {
        requests.add(uid);
        return allowStream;
      },
    );
    phone.computer = remote;
  }

  Future<void> closePhone() async {
    remote.dispose();
    await phone.flush();
    phone.dispose();
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('mai_an_selection');
    mac = FakeComputer();
    requests = [];
    allowStream = false;
    await openPhone();
    final first = track(9);
    await phone.playTrack(first, context: [first]);
    await phone.settled;
    expect(await remote.handOver(), isNull);
    await phone.settled;
    mac.now = {'path': first.path, 'i': 0, 'playing': true, 'pos': 16000};
    await remote.refresh();
    backend.ops.clear();
  });

  tearDown(() async {
    await closePhone();
    dir.deleteSync(recursive: true);
  });

  test(
    'a playlist tap replaces the Mac queue and a queue tap selects its exact row',
    () async {
      final a = track(1), b = track(2), c = track(3);
      final songs = [a, b, c, b, c];
      await phone.playTrack(b, context: songs, source: 'playlist');
      expect(mac.sent.last['paths'], [b.path, c.path, b.path, c.path]);
      expect(mac.sent.last['replaceHandover'], true);
      expect(mac.sent.last['paused'], false);
      expect(
        remote.now?['path'],
        b.path,
        reason: 'the old server report still names song 9',
      );
      expect(phone.queue.current?.source, 'playlist');
      expect(phone.playing, isFalse);

      await phone.selectQueueRow(3);
      expect(mac.sent.last['paths'], [b.path, c.path]);
      expect(
        backend.ops,
        isEmpty,
        reason: 'the phone has not opened any audio',
      );
      expect(phone.queue.currentIndex, 3);

      mac.now = {'path': c.path, 'i': 1, 'pos': 23456, 'playing': true};
      await remote.bringBack();
      await phone.settled;
      expect(mac.sent.last['op'], 'stop');
      expect(phone.queue.currentIndex, 4);
      expect(phone.currentPath, c.path);
      expect(backend.position, const Duration(milliseconds: 23456));
      expect(backend.playing, true);
    },
  );

  test(
    'restarting the same Mac row discards its previous playback position',
    () async {
      await phone.selectQueueRow(0);
      expect(remote.now?['pos'], 0);
      await remote.bringBack();
      await phone.settled;
      expect(backend.position, Duration.zero);
    },
  );

  test(
    'a grey Play needs no phone stream until a handback, even after restart',
    () async {
      const grey = Track(
        id: -1,
        path: '',
        title: 'On the Mac',
        artist: '',
        album: '',
        duration: 180,
        format: 'flac',
        songUid: 'shared-song',
        onPhone: false,
      );
      final messages = <String>[];
      await streamGrey(null, phone, grey, say: messages.add);
      expect(messages, isEmpty);
      expect(mac.sent.last['paths'], ['song:shared-song']);
      expect(backend.ops, isEmpty);
      expect(requests, isEmpty);

      mac.now = {
        'path': 'song:shared-song',
        'i': 0,
        'pos': 12450,
        'playing': true,
      };
      await closePhone();
      await openPhone();
      await remote.resume();
      await phone.settled;
      expect(remote.active, true);
      expect(
        backend.rows,
        isEmpty,
        reason: 'a cold start must not preload the stream',
      );
      await remote.bringBack();
      expect(requests, ['shared-song']);
      expect(remote.active, true);
      expect(mac.sent.last['op'], 'play_paths');
      expect(backend.rows, isEmpty);

      allowStream = true;
      await remote.bringBack();
      await phone.settled;
      expect(requests, ['shared-song', 'shared-song']);
      expect(backend.playing, true);
      expect(backend.rows.single.path, 'song:shared-song');
      expect(backend.position, const Duration(milliseconds: 12450));
    },
  );

  test(
    'a song queued for the phone follows the returning row across a restart',
    () async {
      final a = track(1), b = track(2), c = track(3);
      await phone.playTrack(a, context: [a, b, c]);
      remote.queueNextOnPhone(QueueEntry({'path': 'song:requested'}));
      // A further song selection also preserves the explicit phone request.
      await phone.selectQueueRow(1);
      expect(mac.sent.last['paths'], [b.path, c.path]);
      expect(backend.ops, isEmpty);
      await closePhone();
      await openPhone();
      mac.now = {'path': c.path, 'i': 1, 'pos': 12345, 'playing': true};
      await remote.resume();
      await remote.bringBack();
      await phone.settled;
      expect(phone.queue.currentIndex, 2);
      expect(backend.position, const Duration(milliseconds: 12345));
      expect(backend.rows.map((r) => r.path), [
        a.path,
        b.path,
        c.path,
        'song:requested',
      ]);
      expect(backend.rows.last.queued, true);
    },
  );

  test(
    'a refused selection or another computer leaves the handed-over queue intact',
    () async {
      final song = track(3);
      mac.refuse = 'No page is open';
      await phone.playTrack(song, context: [song]);
      expect(phone.currentPath, track(9).path);
      expect(backend.ops, isEmpty);

      mac.refuse = null;
      mac.uid = 'different-mac-with-same-name';
      final sent = mac.sent.length;
      await phone.playTrack(song, context: [song]);
      expect(mac.sent, hasLength(sent));
      expect(phone.currentPath, track(9).path);
      expect(backend.ops, isEmpty);
    },
  );
}
