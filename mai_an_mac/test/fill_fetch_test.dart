// One fill on the stream path (5.3 H3): PeerFetch streams each song in,
// keeps it from the cache, waits quietly when the phone says not now, and
// lets go of a kept copy once a better one is in.
import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/device_keys.dart';
import '../src/home.dart';
import '../src/peer_fetch.dart';
import '../src/peers.dart';
import 'seed_library.dart';

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late Catalogue cat;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fill_fetch');
    home = MaiAnHome('${tmp.path}/home');
    cat = seedPhone(home, {
      'rev': 'r',
      'epoch': 'e',
      'seq': 1,
      'loc': 'pixel',
      'playlists': const [],
      'tracks': [
        {'p': '/sdcard/Isobel.flac', 't': 'Isobel', 'a': 'Björk', 'u': 's1'},
        {'p': '/sdcard/Army.flac', 't': 'Army of Me', 'a': 'Björk', 'u': 's2'},
      ],
    });
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  PeerFetch fetchWith({
    required Future<bool> Function(String uid, {bool again}) streamIn,
    List<(String, List<int>)>? dropped,
    List<String>? failures,
    bool phoneHas = true,
    Future<String?> Function(String uid)? blocked,
    List<String>? said,
  }) {
    final settings = Settings.load(home);
    final peers = Peers(
      settings: settings,
      keys: DeviceKeys(settings),
      engine: () => throw UnimplementedError(),
      myName: () => 'mac',
      myPort: () => 0,
      linkProtocol: 1,
    );
    final into = '${tmp.path}/in';
    return PeerFetch(
      cat: cat,
      peers: peers,
      destFor: (_) => into,
      landed: (_, _) {},
      onFailed: (title, error) => failures?.add('$title: $error'),
      cached: (_) => false,
      fromCache: (uid, dir) async {
        Directory(dir).createSync(recursive: true);
        return (File('$dir/$uid.flac')..writeAsStringSync('new')).path;
      },
      streamIn: streamIn,
      phoneHas: (_) => phoneHas,
      drop: (uid, ids) => dropped?.add((uid, ids)),
      blocked: blocked,
      onBlocked: (why) => said?.add(why),
      recheck: const Duration(milliseconds: 20),
    );
  }

  Future<void> idle(PeerFetch f) async {
    while (f.toPage()['left'] != 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('a song only the phone holds comes streamed and is kept', () async {
    final asked = <(String, bool)>[];
    final f = fetchWith(
      streamIn: (uid, {again = false}) async {
        asked.add((uid, again));
        return true;
      },
    );
    expect(f.add(['s1']), 1);
    await idle(f);
    expect(asked, [('s1', false)]);
    expect(f.done, 1);
    expect(f.failed, isEmpty);
    expect(File('${tmp.path}/in/s1.flac').existsSync(), isTrue);
  });

  test('a file lost since comes again, not while its folder is away', () async {
    final f = fetchWith(streamIn: (_, {again = false}) async => true);
    f.add(['s1']);
    await idle(f);
    expect(f.add(['s1']), 0, reason: 'here, only not scanned in yet');
    final file = File('${tmp.path}/in/s1.flac')..deleteSync();
    expect(f.add(['s1']), 1);
    await idle(f);
    expect(file.existsSync(), isTrue);
    file.parent.renameSync('${tmp.path}/unplugged');
    expect(f.add(['s1']), 0);
  });

  test('no room: the queue waits, says so once, and goes on', () async {
    String? why = 'The disk is nearly full (0.8 GB free)';
    var tries = 0;
    final said = <String>[];
    final f = fetchWith(
      blocked: (_) async => why,
      said: said,
      streamIn: (_, {again = false}) async {
        tries++;
        return true;
      },
    );
    f.add(['s1', 's2']);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(tries, 0);
    expect(f.toPage()['left'], 2);
    expect(f.waitingNow, contains('nearly full'));
    expect(said, hasLength(1));
    why = null;
    await idle(f);
    expect((f.done, f.failed.length, f.waitingNow), (2, 0, null));

    // Stopped while it waits: nothing comes later.
    why = 'away';
    File('${tmp.path}/in/s1.flac').deleteSync();
    f.add(['s1']);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    f.cancel();
    why = null;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect((tries, f.waitingNow), (2, null));
  });

  test('cancelled: the song under way is not kept, the others go on', () async {
    final gate = Completer<bool>();
    final f = fetchWith(
      streamIn: (uid, {again = false}) async =>
          uid != 's1' || await gate.future,
    );
    f.add(['s1', 's2']);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    f.cancel({'s1'});
    gate.complete(true);
    await idle(f);
    expect(File('${tmp.path}/in/s1.flac').existsSync(), isFalse);
    expect(File('${tmp.path}/in/s2.flac').existsSync(), isTrue);
    expect((f.done, f.failed.length), (1, 0));
    // Asked for again, it comes.
    expect(f.add(['s1']), 1);
    await idle(f);
    expect(f.done, 2);
  });

  test('the phone on mobile data: songs wait quietly, no failure', () async {
    final failures = <String>[];
    var tries = 0;
    final f = fetchWith(
      failures: failures,
      streamIn: (uid, {again = false}) async {
        tries++;
        throw const StreamFailed(
          'No device could send it',
          cause: StreamRefused('The phone is on mobile data'),
        );
      },
    );
    expect(f.add(['s1', 's2']), 2);
    await idle(f);
    expect(failures, isEmpty);
    expect(f.failed, isEmpty);
    expect(f.done, 0);
    expect(f.waitingNow, contains('mobile data'));
    expect(f.toPage()['waiting'], contains('mobile data'));
    // Asked once: the second waits without asking the phone again.
    expect(tries, 1);
    // Only the phone holds them: not queued again while it waits.
    expect(f.add(['s1', 's2']), 0);
  });

  test('no device reachable now: not a failure, asked again later', () async {
    final failures = <String>[];
    final f = fetchWith(
      failures: failures,
      streamIn: (uid, {again = false}) async =>
          throw const StreamNotNow("Pixel isn't reachable"),
    );
    f.add(['s1']);
    await idle(f);
    expect(failures, isEmpty);
    expect(f.failed, isEmpty);
    expect(f.waitingNow, isNull);
    expect(f.add(['s1']), 1, reason: 'queued again on the next round');
    await idle(f);
  });

  test('a song kept below the quality wanted comes again and the old kept '
      'file goes (5.3 H3)', () async {
    // This Mac keeps a copy of s1 already.
    final music = Directory('${tmp.path}/kept')..createSync();
    File('${music.path}/Isobel.m4a').writeAsStringSync('old');
    final loc = cat.ensureLocation(
      uid: 'mac-in',
      kind: 'folder',
      name: 'Received',
      root: music.path,
    );
    final oldId = cat
        .addFile(
          loc,
          'Isobel.m4a',
          songUid: 's1',
          tags: {'title': 'Isobel', 'artist': 'Björk'},
          facts: const FileFacts(
            codec: 'AAC',
            bitrate: 128,
            duration: 1,
            size: 3,
          ),
        )
        .fileId;
    final asked = <(String, bool)>[];
    final dropped = <(String, List<int>)>[];
    final f = fetchWith(
      dropped: dropped,
      streamIn: (uid, {again = false}) async {
        asked.add((uid, again));
        return true;
      },
    );
    // Held here: a plain want skips it, a replace does not.
    expect(f.add(['s1']), 0);
    expect(
      f.add(
        ['s1'],
        replaces: {
          's1': [oldId],
        },
      ),
      1,
    );
    await idle(f);
    expect(asked, [('s1', true)]);
    expect(dropped, hasLength(1));
    expect(dropped.single.$1, 's1');
    expect(dropped.single.$2, [oldId]);
    expect(f.done, 1);
  });
}
