import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/audio_handler.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/stream/stream_path.dart';
import 'package:mai_an_lab/ui/tokens.dart';

/// just_audio's native side, which says what the test wants.
class _Player extends AudioPlayerPlatform {
  _Player(super.id);

  final _events = StreamController<PlaybackEventMessage>.broadcast();
  int index = 0, buffered = 0;
  Duration position = Duration.zero;
  DateTime at = DateTime.now();

  void emit() => _events.add(
    PlaybackEventMessage(
      processingState: ProcessingStateMessage.ready,
      updateTime: at,
      updatePosition: position,
      bufferedPosition: Duration(seconds: buffered),
      duration: const Duration(seconds: 200),
      icyMetadata: null,
      currentIndex: index,
      androidAudioSessionId: null,
    ),
  );

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;
  @override
  Future<LoadResponse> load(LoadRequest r) async {
    index = r.initialIndex ?? 0;
    emit();
    return LoadResponse(duration: const Duration(seconds: 200));
  }

  @override
  Future<PlayResponse> play(PlayRequest r) => Completer<PlayResponse>().future;
  @override
  Future<PauseResponse> pause(PauseRequest r) async => PauseResponse();
  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async =>
      SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async =>
      SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest r) async =>
      SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest r,
  ) async => SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest r) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest r,
  ) async => SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest r,
  ) async => SetShuffleOrderResponse();
  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
    ConcatenatingInsertAllRequest r,
  ) async => ConcatenatingInsertAllResponse();
  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
    ConcatenatingRemoveRangeRequest r,
  ) async => ConcatenatingRemoveRangeResponse();
  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
    ConcatenatingMoveRequest r,
  ) async => ConcatenatingMoveResponse();
  @override
  Future<SeekResponse> seek(SeekRequest r) async => SeekResponse();
}

class _Platform extends JustAudioPlatform {
  _Player? last;
  @override
  Future<AudioPlayerPlatform> init(InitRequest r) async => last = _Player(r.id);
  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest r) async =>
      DisposePlayerResponse();
}

/// While a song loads, the player reports several times a second that a bit
/// more of it is there. That once sent the whole queue to the system, built
/// the player's page twice and started fetching the next song over, each
/// time.
void main() {
  testWidgets('what only moves the time or the buffer costs next to nothing', (
    tester,
  ) async {
    final platform = _Platform();
    JustAudioPlatform.instance = platform;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.ryanheise.audio_session'),
      (_) async => null,
    );
    final dir = Directory.systemTemp.createTempSync('player_cost');
    addTearDown(() => dir.deleteSync(recursive: true));
    late AudioPlayerHandler h;
    late PlayerController p;
    final ahead = <String>[];
    Future<void> beat([int ms = 20]) =>
        tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
    await tester.runAsync(() async {
      h = AudioPlayerHandler()..streamAhead = ahead.add;
      p = PlayerController(
        backend: h,
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      p.setQueueEntries([
        for (var i = 0; i < 40; i++)
          QueueEntry.fromTrack(
            Track(
              id: i,
              // The second one streams.
              path: i == 1 ? streamPath('next') : '/m/$i.flac',
              title: 'Song $i',
              artist: 'Artist $i',
              album: 'Album $i',
              duration: 200,
              format: 'flac',
            ),
          ),
      ]);
    });
    await beat(400);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: NowPlaying(player: p),
      ),
    );
    await beat(200);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(p.playing, isTrue);
    expect(p.queue.currentIndex, 0);

    var queues = 0, items = 0, told = 0, ticks = 0;
    final subs = [
      h.queue.skip(1).listen((_) => queues++),
      h.mediaItem.skip(1).listen((_) => items++),
    ];
    p.addListener(() => told++);
    p.position.addListener(() => ticks++);
    ahead.clear();
    final native = platform.last!;
    for (var i = 0; i < 10; i++) {
      native
        ..buffered += 1
        ..emit();
      await beat();
      await tester.pump();
    }
    expect((queues, items, told), (0, 0, 0));
    expect(ahead, isEmpty);

    // A seek from outside still reaches whatever follows the time.
    ticks = 0;
    native
      ..position = const Duration(seconds: 90)
      ..at = DateTime.now()
      ..emit();
    await beat();
    expect(ticks, greaterThan(0));
    expect(p.position.value.inSeconds, 90);
    expect(told, 0);

    // Another song is told, and so is a changed queue.
    native
      ..index = 1
      ..position = Duration.zero
      ..at = DateTime.now()
      ..emit();
    await beat();
    expect(p.queue.currentIndex, 1);
    expect(told, greaterThan(0));
    expect((queues, items), (0, 1));
    // The system's queue stays the app's through every kind of edit, in the
    // order it plays.
    Future<void> edit(void Function() act) async {
      queues = 0;
      await tester.runAsync(() async {
        act();
        await p.settled;
      });
      await beat();
      expect(queues, inInclusiveRange(1, 3));
      final rows = p.queue.entries;
      expect(
        [for (final x in h.queue.value) x.title],
        [
          if (p.queue.shuffle)
            for (final i in h.shuffleIndices) rows[i].title
          else
            for (final x in rows) x.title,
        ],
      );
    }

    QueueEntry extra(String title) => QueueEntry.fromTrack(
      Track(
        id: 99,
        path: '/m/$title.flac',
        title: title,
        artist: 'A',
        album: 'B',
        duration: 200,
        format: 'flac',
      ),
    );
    for (final shuffled in [false, true]) {
      if (shuffled) await edit(() => p.setShuffleOrder(true));
      await edit(() => p.moveRow(5, 8));
      await edit(() => p.insertAfter([extra('New $shuffled')]));
      await edit(() => p.removeIndices([4, 9]));
      await edit(() => p.playCurrentFrom(null));
    }

    await tester.runAsync(() async {
      for (final s in subs) {
        await s.cancel();
      }
      await p.flush();
    });
    await tester.pumpWidget(const SizedBox());
    p.dispose();
    await tester.pump(const Duration(minutes: 11));
  });
}
