// 5.3 M3 on the iPhone: "This phone" takes over when the computer is gone.
//
// Runs inside the iOS Runner (a Simulator is enough) with the real
// AudioPlayerHandler, the iOS SwitchAudioHandler and ComputerAudioHandler,
// silent synthetic WAV files written to the app's temp folder, and a fake
// computer link the test takes offline. No network, no account, no Mac.
//
// Build this entry point for an iOS simulator with
// --dart-define=M3_SCRATCH_ROOT=<absolute disposable simctl device set>.
// Install and launch the Runner in that set only.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/data/library_repository.dart' show Track;
import 'package:mai_an_lab/player/audio_handler.dart';
import 'package:mai_an_lab/player/computer_audio_handler.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/stream/stream_path.dart';
import 'package:path_provider/path_provider.dart';

/// 16-bit mono PCM of silence: real audio for AVPlayer, nothing audible.
Uint8List silentWav(int seconds, {int rate = 8000}) {
  final data = seconds * rate * 2;
  final b = ByteData(44 + data);
  void ascii(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  b.setUint32(4, 36 + data, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little); // PCM
  b.setUint16(22, 1, Endian.little); // mono
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  b.setUint32(40, data, Endian.little);
  return b.buffer.asUint8List();
}

/// The computer's page player as `/api/v1/player` answers, reachable
/// only while [up].
class FakeComputer {
  bool up = true;
  bool open = true;
  Map<String, Object?>? now;
  final sent = <Map<String, Object?>>[];
  Future<Map<String, Object?>> Function()? read;
  Future<void> Function(Map<String, Object?> cmd)? write;

  ComputerPlayerLink? link() => !up
      ? null
      : (
          uid: 'synthetic-mac',
          name: 'Synthetic Mac',
          state: read ?? () async => {'open': open, 'now': now},
          send: (cmd) async {
            sent.add(cmd);
            await write?.call(cmd);
          },
        );

  Iterable<Object?> get ops => sent.map((c) => c['op']);
}

Future<void> until(
  bool Function() ok,
  String what, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out: $what');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const scratch = String.fromEnvironment('M3_SCRATCH_ROOT');
  final onIos = Platform.isIOS;

  late Directory dir;
  late AudioPlayerHandler local;
  late SwitchAudioHandler output;
  late PlayerController p;
  late List<QueueEntry> rows;
  late FakeComputer mac;
  late ComputerRemote remote;
  late List<String> said;
  StreamSubscription<String>? saying;
  var allowStream = true;

  QueueEntry row(int i, String path) => QueueEntry.fromTrack(
    Track(
      id: i,
      path: path,
      title: 'Synthetic Tone ${'ABCDE'[i]}',
      artist: 'Synthetic Artist',
      album: 'Synthetic Album $i',
      duration: 60,
      format: 'wav',
    ),
  );

  Map<String, Object?> report(int i, {required bool playing, int pos = 0}) => {
    'path': rows[i].path,
    'title': rows[i].title,
    'artist': rows[i].artist,
    'album': rows[i].album,
    'pos': pos,
    'dur': 60000,
    'playing': playing,
    'i': i,
  };

  ComputerRemote newRemote() {
    final r = ComputerRemote(
      p,
      link: mac.link,
      phoneName: 'Simulator',
      every: const Duration(hours: 1), // the test ticks it
      prefs: p.prefs,
      allowReturnStream: (uid, title) async {
        if (!allowStream) p.say('Couldn’t reach the computer for $title');
        return allowStream;
      },
    );
    p
      ..computer = r
      ..refreshPlaces = r.refresh
      ..playPlaces = (() => playPlacesFor(
        const [],
        connected: mac.up ? 'synthetic-mac' : null,
        connectedName: 'Synthetic Mac',
        open: r.open,
      ))
      ..playOn = (place) async {
        if (!place.here) return r.handOver();
        await r.bringBack();
        return null;
      };
    ComputerAudioHandler(r).bind(output);
    return r;
  }

  /// Plays [items] here from row 0, then hands them over.
  Future<void> handOver(List<QueueEntry> items) async {
    p.setQueueEntries(items);
    p.play();
    await p.settled;
    await until(() => p.playing, 'plays here before the handover');
    expect(await remote.handOver(), isNull);
    await p.settled;
    expect(remote.active, isTrue);
    expect(output.inner, isA<ComputerAudioHandler>());
  }

  MediaItem? shown() => output.mediaItem.value;

  Future<void> expectShowsRow(int i) async {
    // SwitchAudioHandler forwards the inner handler's streams asynchronously.
    await until(() => shown()?.title == rows[i].title, 'row $i metadata');
    final item = shown();
    expect(item?.title, rows[i].title);
    expect(item?.album, rows[i].album);
    expect(item?.artist, 'Synthetic Artist');
    expect(item?.title, isNot(anyOf('Unknown', 'Synthetic Mac')));
    expect(item?.album, isNot('Unknown Album'));
  }

  void expectHere() {
    expect(remote.active, isFalse);
    expect(remote.activatingPhone, isFalse);
    expect(identical(output.inner, local), isTrue, reason: 'system output');
    expect(p.prefs[ComputerRemote.key], isNull);
  }

  setUpAll(() async {
    if (!onIos) return;
    expect(scratch, startsWith('/'), reason: 'supply M3_SCRATCH_ROOT');
    final root = Directory(scratch).resolveSymbolicLinksSync();
    expect(root, isNot('/'));
    final home = (await getApplicationDocumentsDirectory()).parent
        .resolveSymbolicLinksSync();
    final temp = Directory.systemTemp.resolveSymbolicLinksSync();
    expect(home, startsWith('$root/'));
    expect(home, contains('/data/Containers/Data/Application/'));
    expect(temp, startsWith('$home/'));
    // iOS can omit these variables. Check any it does supply.
    for (final key in ['HOME', 'CFFIXED_USER_HOME', 'TMPDIR']) {
      final path = Platform.environment[key];
      if (path != null) {
        expect(
          Directory(path).resolveSymbolicLinksSync(),
          startsWith('$root/'),
          reason: '$key outside scratch',
        );
      }
    }
    debugPrint(
      'M3 GUARD OK: app home and systemTemp inside the scratch device set',
    );
    dir = await Directory.systemTemp.createTemp('m3-takeover-');
    final wav = silentWav(60);
    final paths = <String>[];
    for (var i = 0; i < 4; i++) {
      final f = File('${dir.path}/tone_$i.wav');
      await f.writeAsBytes(wav, flush: true);
      paths.add(f.path);
    }
    rows = [for (var i = 0; i < 4; i++) row(i, paths[i])];
    local = await startAudioService();
    output = local.systemOutput!;
    p = PlayerController(
      backend: local,
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
    );
    await p.init();
  });

  setUp(() {
    if (!onIos) return;
    allowStream = true;
    said = [];
    saying = p.messages.listen(said.add);
    mac = FakeComputer();
    remote = newRemote();
  });

  tearDown(() async {
    if (!onIos) return;
    await saying?.cancel();
    p.pause();
    await p.settled;
    remote.dispose();
    p.computer = null;
    output.inner = local;
    await p.prefs.set(ComputerRemote.key, null);
  });

  tearDownAll(() async {
    if (!onIos) return;
    await p.flush();
    p.dispose();
    await local.stop();
    await dir.delete(recursive: true);
    debugPrint('M3 DONE');
  });

  testWidgets(
    'link lost while playing: plays here from the last song and second, '
    'with its title and album; reconnect and transport stay here',
    (_) async {
      await handOver(rows);
      expect(p.playing, isFalse, reason: 'paused here while handed over');
      mac.now = report(2, playing: true, pos: 7000);
      await remote.refresh();
      expect(remote.now?['title'], rows[2].title);
      await expectShowsRow(2);

      mac.up = false;
      await remote.linkChanged();
      expect(remote.reconnecting, isTrue);
      await expectShowsRow(2); // the last known song, not the computer's name
      await until(() => !output.playbackState.value.playing, 'system paused');

      final before = mac.sent.length;
      await remote.bringBack();
      await p.settled;
      expectHere();
      expect(p.queue.currentIndex, 2);
      await until(() => p.playing, 'plays here');
      final at = local.position.inMilliseconds;
      expect(at, inInclusiveRange(6900, 10000), reason: 'from 7 s, at $at');
      await until(
        () => local.position.inMilliseconds >= at + 250,
        'local audio clock advances',
      );
      await expectShowsRow(2);
      expect(shown()?.id, rows[2].src);
      await until(() => output.playbackState.value.playing, 'system playing');
      expect(mac.sent.length, before, reason: 'nothing reaches it offline');
      expect(said, [contains('may still be playing there')]);

      // The computer comes back still reporting the old handover: the
      // phone keeps playing and doesn't take it back in hand.
      mac.up = true;
      await remote.linkChanged();
      await remote.refresh();
      expect(remote.active, isFalse);
      expect(identical(output.inner, local), isTrue);
      expect(p.playing, isTrue);
      expect(mac.sent.length, before);

      // Exercise the handler methods used by lock screen controls.
      await output.pause();
      await until(() => !p.playing, 'system pause');
      await output.seek(const Duration(seconds: 20));
      await until(
        () => local.position >= const Duration(seconds: 20),
        'system seek',
      );
      await output.skipToNext();
      await until(() => p.queue.currentIndex == 3, 'system next');
      await expectShowsRow(3);
      await output.play();
      await until(() => p.playing, 'system play');
      expect(mac.sent.length, before, reason: 'transport stayed here');
      debugPrint('M3 CASE OK: link lost while playing, at ${at}ms');
    },
    skip: !onIos,
  );

  testWidgets(
    'paused there stays paused here, at its second, then plays on Play',
    (_) async {
      await handOver(rows);
      mac.now = report(1, playing: false, pos: 12000);
      await remote.refresh();
      mac.up = false;
      await remote.bringBack();
      await p.settled;
      expectHere();
      expect(p.playing, isFalse);
      expect(p.queue.currentIndex, 1);
      expect(local.position.inMilliseconds, inInclusiveRange(11900, 12500));
      await expectShowsRow(1);
      await until(() => !output.playbackState.value.playing, 'system paused');
      final pausedAt = local.position;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(local.position, pausedAt);
      await output.play();
      await until(() => p.playing, 'system play after a paused takeover');
      expect(local.position.inMilliseconds, greaterThanOrEqualTo(11900));
      debugPrint('M3 CASE OK: paused at ${pausedAt.inMilliseconds}ms');
    },
    skip: !onIos,
  );

  testWidgets(
    'closed page: This phone returns the visible song and stops the computer',
    (tester) async {
      await handOver(rows);
      mac.now = report(2, playing: true, pos: 9000);
      await remote.refresh();
      mac.open = false;
      await remote.refresh();
      await tester.pumpWidget(MaterialApp(home: NowPlaying(player: p)));
      void expectSong() {
        expect(find.text(rows[2].title), findsOneWidget);
        expect(find.textContaining(rows[2].album), findsOneWidget);
        expect(find.textContaining('Unknown'), findsNothing);
      }

      expectSong();
      await tester.tap(find.text('Reconnecting to Synthetic Mac'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('This phone'));
      await tester.pumpAndSettle();
      await until(() => !remote.active && p.playing, 'return from Plays on');
      await p.settled;
      await tester.pump();
      expectHere();
      expectSong();
      expect(find.text('PHONE'), findsOneWidget);
      expect(mac.ops, ['play_paths', 'stop']);
      expect(said, isEmpty);
      await expectShowsRow(2);
      await tester.tap(find.byIcon(Icons.pause_rounded));
      await until(() => !p.playing, 'Now Playing pauses this phone');
      expect(mac.ops, ['play_paths', 'stop']);
      await tester.pumpWidget(const SizedBox.shrink());
      debugPrint('M3 CASE OK: Now Playing, This phone, stop acknowledged');
    },
    skip: !onIos,
  );

  testWidgets(
    'page closed with the link up: plays here, a stop that answers late '
    'only says the computer may still be playing',
    (_) async {
      await handOver(rows);
      mac.now = report(0, playing: true, pos: 4000);
      await remote.refresh();
      mac.open = false;
      final late = Completer<void>();
      mac.write = (cmd) async {
        if (cmd['op'] == 'stop') await late.future;
      };
      await remote.bringBack().timeout(const Duration(seconds: 10));
      await p.settled;
      expectHere();
      expect(p.playing, isTrue);
      expect(p.queue.currentIndex, 0);
      expect(mac.sent.last, {'op': 'stop'});
      expect(said, [contains('may still be playing there')]);
      late.complete();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expectHere();
      expect(p.playing, isTrue);
      expect(said, hasLength(1));
      await expectShowsRow(0);
      debugPrint('M3 CASE OK: page closed, late stop');
    },
    skip: !onIos,
  );

  testWidgets('a player report that lands after the takeover changes nothing', (
    _,
  ) async {
    await handOver(rows);
    mac.now = report(1, playing: true, pos: 5000);
    await remote.refresh();
    final reply = Completer<Map<String, Object?>>();
    mac.read = () => reply.future;
    final polling = remote.refresh(); // in flight when the link drops
    mac.up = false;
    await remote.bringBack();
    await p.settled;
    expectHere();
    expect(p.queue.currentIndex, 1);
    await until(() => p.playing, 'plays here');
    reply.complete({'open': true, 'now': report(3, playing: true, pos: 1)});
    await polling;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expectHere();
    expect(remote.now, isNull);
    expect(p.queue.currentIndex, 1);
    expect(p.playing, isTrue);
    await expectShowsRow(1);
    debugPrint('M3 CASE OK: late player report ignored');
  }, skip: !onIos);

  testWidgets(
    'a streamed song it can\'t reach stays on the computer; after reconnect '
    'the normal return stops it there and plays here',
    (_) async {
      final streamed = QueueEntry({
        ...rows[1].data,
        'path': streamPath('synthetic-song'),
      });
      final items = [rows[0], streamed, rows[2], rows[3]];
      await handOver(items);
      mac.now = {...report(1, playing: true, pos: 3000), 'path': streamed.path};
      await remote.refresh();
      allowStream = false;
      mac.up = false;
      await remote.bringBack();
      await p.settled;
      expect(remote.active, isTrue);
      expect(p.playing, isFalse);
      expect(output.inner, isA<ComputerAudioHandler>());
      expect(said, [contains('Couldn’t reach the computer')]);
      await expectShowsRow(1);

      // Back online, now on a song of this phone.
      allowStream = true;
      mac.up = true;
      mac.now = report(2, playing: true, pos: 2500);
      await remote.linkChanged();
      expect(remote.reconnecting, isFalse);
      await remote.bringBack();
      await p.settled;
      expectHere();
      expect(mac.ops, contains('stop'));
      expect(p.queue.currentIndex, 2);
      await until(() => p.playing, 'plays here after reconnect');
      await expectShowsRow(2);
      debugPrint('M3 CASE OK: unreachable streamed song, then reconnect');
    },
    skip: !onIos,
  );

  testWidgets('a file missing on this phone: says so and keeps the computer', (
    _,
  ) async {
    final gone = row(1, '${dir.path}/missing.wav');
    final items = [rows[0], gone, rows[2], rows[3]];
    await handOver(items);
    mac.now = {...report(1, playing: true, pos: 3000), 'path': gone.path};
    await remote.refresh();
    mac.up = false;
    await remote.bringBack();
    await p.settled;
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(remote.active, isTrue);
    expect(p.playing, isFalse);
    expect(output.inner, isA<ComputerAudioHandler>());
    expect(said, contains('Couldn’t start playing here'));
    await expectShowsRow(1);
    debugPrint('M3 CASE OK: missing file keeps the computer');
  }, skip: !onIos);

  testWidgets('nothing heard since a restart: only lets go, nothing starts', (
    _,
  ) async {
    await handOver(rows);
    await p.prefs.flush();
    remote.dispose();
    // A fresh process starts with the local handler. bind() captures it.
    output.inner = local;
    mac.up = false;
    remote = newRemote();
    await remote.resume();
    expect(remote.active, isTrue);
    await remote.bringBack();
    await p.settled;
    expectHere();
    expect(p.playing, isFalse);
    debugPrint('M3 CASE OK: nothing heard since a restart');
  }, skip: !onIos);
}
