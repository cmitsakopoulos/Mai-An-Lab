// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart'
    show StreamAudioResponse, StreamAudioSource;
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:mai_an_core/catalogue.dart'
    show SongCopy, StreamCache, StreamDevice;
import 'package:mai_an_lab/data/library_repository.dart' show Track;
import 'package:mai_an_lab/main.dart' show joinStreams;
import 'package:mai_an_lab/player/audio_handler.dart';
import 'package:mai_an_lab/player/play_queue.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/stream/stream_path.dart';
import 'package:mai_an_lab/stream/streamer.dart';

import 'no_port.dart';

/// Every song handed to the phone's player: whether it streams, its row's
/// path, and whether iOS is asked for exact timing in it.
final given = <({bool streams, String path, bool exact})>[];
final calls = <String>[];

/// Where the phone's player was told to start, each time it loaded.
final loads = <(int?, Duration?)>[];

/// The order the phone's player was last told to play its rows in, shuffled.
List<int> told = const [];

void _note(Object? message) {
  switch (message) {
    case {'type': 'progressive', 'uri': final String uri}:
      final options = (message as Map)['options'] as Map?;
      final darwin = options?['darwinAssetOptions'] as Map?;
      given.add((
        streams: !uri.startsWith('file:'),
        path: uri,
        exact: darwin?['preferPreciseDurationAndTiming'] == true,
      ));
    case Map():
      message.values.forEach(_note);
    case List():
      message.forEach(_note);
  }
}

class _Player extends AudioPlayerPlatform {
  _Player(super.id);
  final _events = StreamController<PlaybackEventMessage>.broadcast();

  void at(int index) => _events.add(
    PlaybackEventMessage(
      processingState: ProcessingStateMessage.ready,
      updateTime: DateTime.now(),
      updatePosition: Duration.zero,
      bufferedPosition: Duration.zero,
      duration: const Duration(minutes: 3),
      icyMetadata: null,
      currentIndex: index,
      androidAudioSessionId: null,
    ),
  );

  /// The song at [index] broke off, [position] in.
  void breaks(int index, Duration position) => _events.add(
    PlaybackEventMessage(
      processingState: ProcessingStateMessage.idle,
      updateTime: DateTime.now(),
      updatePosition: position,
      bufferedPosition: position,
      duration: const Duration(minutes: 3),
      icyMetadata: null,
      currentIndex: index,
      androidAudioSessionId: null,
      errorCode: 0,
      errorMessage: 'Source error',
    ),
  );

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;
  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _note(request.toMap());
    loads.add((request.initialIndex, request.initialPosition));
    at(request.initialIndex ?? 0);
    return LoadResponse(duration: const Duration(minutes: 3));
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
    ConcatenatingInsertAllRequest request,
  ) async {
    _note(request.toMap());
    told = request.shuffleOrder;
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
    ConcatenatingRemoveRangeRequest request,
  ) async => ConcatenatingRemoveRangeResponse();
  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    calls.add('seek');
    if (request.index case final index?) at(index);
    return SeekResponse();
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async => PlayResponse();
  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();
  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async => SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async => SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async => SetShuffleOrderResponse();
}

class _Platform extends JustAudioPlatform {
  _Player? last;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          MethodChannel('com.ryanheise.just_audio.methods.${request.id}'),
          (call) async {
            calls.add(call.method);
            return null;
          },
        );
    return last = _Player(request.id);
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async => DisposePlayerResponse();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  IOOverrides.global = NoPort();

  late Directory dir;
  late StreamCache cache;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_timing');
    cache = StreamCache(Directory('${dir.path}/cache'));
    given.clear();
    calls.clear();
    loads.clear();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Uint8List file(String uid) =>
      Uint8List.fromList(List.filled(3000, uid.codeUnits.fold(0, _sum) % 256));
  String sha(String uid) => '${sha256.convert(file(uid))}';

  /// As the app makes it. A song is named after its format; "own" ones are
  /// this phone's files, the rest a computer's, which is not to be asked.
  SongStreamer streamer({bool originals = false}) => SongStreamer(
    cache: cache,
    copies: (uid) async {
      final own = uid.startsWith('own '), codec = uid.split(' ').last;
      return [
        SongCopy.fromRow({
          'id': uid.hashCode,
          'song_id': 1,
          'dev': own ? 'phone' : 'mac',
          'device_name': '',
          'path': '${dir.path}/$uid',
          'location': 'Music',
          'kind': own ? 'phone' : 'folder',
          'root': null,
          'loc_uid': 'loc',
          'codec': codec,
          'bitrate': null,
          'sample_rate': 44100,
          'bit_depth': codec == 'flac' ? 16 : null,
          'size': 3000,
          'duration': 200.0,
          'sha256': sha(uid),
        }, here: 'phone'),
      ];
    },
    devices: ({fill = false}) => [
      StreamDevice(
        uid: 'mac',
        name: 'Studio Mac',
        connected: true,
        fetch: (_, _, _) => throw StateError('fetched'),
      ),
    ],
    metered: () async => false,
    pref: (k) =>
        originals && k == SongStreamer.originalsHerePref ? 'true' : null,
    savePref: (_, _) async {},
  );

  Future<void> cached(String uid) async {
    final e = await cache.open(sha(uid), total: 3000, sha: sha(uid));
    await e.write(0, file(uid));
    await e.finish();
  }

  QueueEntry streamed(String uid) =>
      QueueEntry({'path': streamPath(uid), 'track_title': uid});
  QueueEntry local(String name) =>
      QueueEntry({'path': '/m/$name', 'track_title': name});
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 50));

  /// The app's player, joined to its streams as main.dart does on an iPhone.
  Future<(AudioPlayerHandler, PlayerController)> joined(
    SongStreamer streams, {
    bool iphone = true,
  }) async {
    JustAudioPlatform.instance = _Platform();
    final h = AudioPlayerHandler();
    final p = PlayerController(
      backend: h,
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
    );
    joinStreams(p, streams, iphone: iphone);
    return (h, p);
  }

  test('iPhone: a song streamed from the cache, whole or not, never asks for '
      'exact timing, whichever way it comes into the queue', () async {
    const whole = [
      'cached flac',
      'cached mp3',
      'cached aac',
      'cached alac',
      'own flac',
    ];
    for (final uid in whole.take(4)) {
      await cached(uid);
    }
    File('${dir.path}/own flac').writeAsBytesSync(file('own flac'));
    final streams = streamer();
    Future<bool> here(String uid) async {
      final (:plan, :cached) = await streams.prepare(uid);
      return cached || plan.localPath != null;
    }

    for (final uid in whole) {
      expect(await here(uid), isTrue, reason: uid);
    }
    expect(await here('new flac'), isFalse);

    final (h, _) = await joined(streams);
    await h.setPlaylist(
      [for (final uid in whole) streamed(uid), streamed('new flac')],
      0,
      autoplay: false,
    );
    await settle();
    expect(given, hasLength(6), reason: 'a queue made');
    await h.splice([
      SpliceEdit(1, 0, [for (final uid in whole) streamed(uid)]),
    ]);
    expect(given, hasLength(11), reason: 'songs put in');
    await h.swapSource(2, streamed('cached flac'));
    expect(given, hasLength(12), reason: 'another copy');
    // This phone's own row, playing another device's copy.
    await h.swapSource(
      3,
      QueueEntry({
        'path': '/m/a.flac',
        'track_title': 'a',
        kPlayFrom: 'cached flac',
      }),
    );
    expect(given, hasLength(13), reason: 'played from elsewhere');
    // The next song, and a jump, look at nothing either.
    for (final i in [1, 4, 2]) {
      await h.skipToQueueItem(i);
      await settle();
    }
    await cache.clear();
    await h.skipToQueueItem(3);
    await settle();

    expect(given.where((g) => !g.streams), isEmpty);
    expect(given.where((g) => g.exact), isEmpty);
  });

  test('party: guests\' songs streamed from the cache play next in a shuffled '
      'queue, in turn, and ask for no exact timing', () async {
    const guests = ['cached flac', 'own flac', 'cached mp3'];
    await cached(guests[0]);
    File('${dir.path}/${guests[1]}').writeAsBytesSync(file(guests[1]));
    await cached(guests[2]);
    Track track(int id, String path) => Track(
      id: id,
      path: path,
      title: path,
      artist: 'Ana',
      album: 'One',
      duration: 200,
      format: 'FLAC',
    );
    final (h, p) = await joined(streamer());
    addTearDown(p.dispose);
    final library = [for (var i = 0; i < 60; i++) track(i, '/m/$i.m4a')];
    await p.playTrack(library[7], context: library);
    await p.toggleShuffle();
    await p.settled;
    await settle();
    final before = [for (final r in p.comingUp) r.path];
    expect(before, hasLength(59));
    given.clear();

    for (final (i, uid) in guests.indexed) {
      await p.queueGuest(track(100 + i, streamPath(uid)));
      await p.settled;
      await settle();
    }

    final next = [for (final uid in guests) streamPath(uid)];
    expect([for (final r in p.comingUp) r.path], [...next, ...before]);
    // What the phone's player goes by, and what the lock screen lists.
    final at = told.indexOf(p.queue.currentIndex);
    expect(told.sublist(at + 1, at + 4), [60, 61, 62]);
    final listed = [for (final x in h.queue.value) x.title];
    expect(listed.skip(listed.indexOf('/m/7.m4a') + 1).take(3), next);
    expect(given.map((g) => (g.streams, g.exact)), [
      for (final _ in guests) (true, false),
    ]);
  });

  test('a local file keeps its exact timing', () async {
    final (h, _) = await joined(streamer());
    await h.setPlaylist(
      [
        for (final x in const ['mp3', 'flac', 'aac', 'm4a']) local('a.$x'),
      ],
      0,
      autoplay: false,
    );
    await settle();
    expect(
      {for (final g in given) g.path.split('.').last: g.exact},
      // MP3 asks on every platform; Android ignores it.
      {
        'mp3': true,
        'flac': Platform.isIOS,
        'aac': Platform.isIOS,
        'm4a': false,
      },
    );
    expect(given.where((g) => g.streams), isEmpty);
  });

  test('Play the original when connected: only on, and only for files that '
      'can be a small copy', () async {
    for (final on in [false, true]) {
      given.clear();
      final (h, _) = await joined(streamer(originals: on), iphone: false);
      await h.setPlaylist(
        [
          for (final x in const ['m4a', 'opus', 'flac', 'mp3']) local('a b.$x'),
        ],
        0,
        autoplay: false,
      );
      await settle();
      expect([for (final g in given) g.streams], [on, on, false, false]);
    }
  });

  test('an original that breaks off goes on from the same place in the '
      'phone\'s own file; that one failing too, the next song plays', () async {
    final made = <_Behind>[];
    final (h, _) = await joined(streamer(), iphone: false);
    h.fileSource = (path, item) {
      final s = _Behind(path, item);
      made.add(s);
      return s;
    };
    await h.setPlaylist([local('a.m4a'), local('b.m4a')], 0, autoplay: false);
    await settle();
    // Another one after each load.
    _Player player() => (JustAudioPlatform.instance as _Platform).last!;
    loads.clear();
    player().breaks(0, const Duration(seconds: 70));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(made.first.playsOther, isFalse);
    expect(made.last.playsOther, isTrue, reason: 'the next song is its own');
    expect(loads, [(0, const Duration(seconds: 70))]);

    player().breaks(0, const Duration(seconds: 80));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(loads.last.$1, 1);
  });

  test('iPhone only: a seek from the lock screen, however short, and a jump '
      'reach the live bitrate before they start', () async {
    for (final iphone in [true, false]) {
      final (h, p) = await joined(streamer(), iphone: iphone);
      await h.setPlaylist([local('a.mp3')], 0, autoplay: false);
      await settle();
      void sought() => calls.add('told');
      p.seeks.addListener(sought);
      calls.clear();
      await h.seek(const Duration(milliseconds: 100));
      await h.skipToQueueItem(0);
      expect(
        calls,
        iphone ? ['told', 'seek', 'told', 'seek'] : ['seek', 'seek'],
      );
      // The player's own reports are no seeks.
      calls.clear();
      (JustAudioPlatform.instance as _Platform).last!.at(0);
      await settle();
      expect(calls, isEmpty);
      p.seeks.removeListener(sought);
      expect(p.liveBitrate, isNotNull);
    }
  });

  test('only local files are ever made with exact timing', () {
    final sets = RegExp('preferPrecise|preciseTiming|streamIsHere');
    expect(
      [
        for (final f in Directory('lib').listSync(recursive: true))
          if (f is File && f.path.endsWith('.dart'))
            for (final line in f.readAsLinesSync())
              if (sets.hasMatch(line)) line.trim(),
      ],
      [
        // audio_handler.dart, in _file.
        'preferPreciseDurationAndTiming: true,',
      ],
    );
  });
}

int _sum(int a, int b) => a + b;

/// A row of the phone's own file that plays another device's.
class _Behind extends StreamAudioSource implements OwnFileBehind {
  _Behind(this.path, Object item) : super(tag: item);
  final String path;

  @override
  bool playsOther = true;
  @override
  void useOwn() => playsOther = false;
  @override
  Future<StreamAudioResponse> request([int? start, int? end]) =>
      throw StateError('not asked here');
}
