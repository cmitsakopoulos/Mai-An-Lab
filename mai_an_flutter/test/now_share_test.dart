// Companion v3 step 3: now playing shared with the Mac over the live link,
// and the Mac's remote control applied to the player.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        CopyChoice,
        FormatProfile,
        SongCopy,
        StreamQuality,
        StreamStage,
        StreamStatus;
import 'package:mai_an_lab/player/playback_backend.dart' show Repeat;
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/sync/now_share.dart';
import 'package:mai_an_lab/sync/rpc.dart';

class _Player extends ChangeNotifier implements RemotePlayer {
  @override
  QueueEntry? nowPlaying = QueueEntry({
    'path': '/m/a.flac',
    'track_title': 'Teardrop',
    'artist_name': 'Massive Attack',
    'album_title': 'Mezzanine',
    'duration': 330,
  });
  @override
  bool playing = true;
  @override
  bool shuffle = false;
  @override
  Repeat repeat = Repeat.none;
  @override
  Duration position = const Duration(seconds: 84);
  @override
  Duration duration = const Duration(seconds: 330);
  @override
  String? art;
  @override
  final ValueNotifier<Duration> positionTicks = ValueNotifier(Duration.zero);
  final calls = <String>[];

  @override
  void play() => calls.add('play');
  @override
  void pause() => calls.add('pause');
  @override
  void toggle() => calls.add('toggle');
  @override
  void next() => calls.add('next');
  @override
  void previous() => calls.add('previous');
  @override
  void seek(Duration to) => calls.add('seek ${to.inMilliseconds}');
  @override
  void toggleShuffle() {
    calls.add('shuffle');
    shuffle = !shuffle;
  }

  @override
  void cycleRepeat() {
    calls.add('repeat');
    repeat = Repeat.values[(repeat.index + 1) % Repeat.values.length];
  }

  @override
  bool autoplay = false;
  @override
  String? autoplayGenre;
  @override
  bool onRoute = false;

  @override
  void setAutoplay(bool on) {
    calls.add('autoplay $on');
    autoplay = on;
    notifyListeners();
  }

  @override
  Future<bool> startRadio(String path) async {
    calls.add('radio $path');
    autoplay = true;
    notifyListeners();
    return true;
  }

  void changed() => notifyListeners();
}

void main() {
  late _Player p;
  late List<Map<String, Object?>> sent;
  late NowShare share;
  var clock = DateTime(2026, 12, 1, 12);

  setUp(() {
    p = _Player();
    sent = [];
    clock = DateTime(2026, 12, 1, 12);
    share = NowShare(
      p,
      tick: const Duration(milliseconds: 200),
      debounce: const Duration(milliseconds: 20),
      now: () => clock,
    );
  });
  tearDown(() => share.detach());

  Future<void> settle([int ms = 60]) =>
      Future<void>.delayed(Duration(milliseconds: ms));

  test('a frame on attach with the track, position and state', () {
    share.attach(sent.add);
    expect(sent.single, {
      't': 'now',
      'path': '/m/a.flac',
      'title': 'Teardrop',
      'artist': 'Massive Attack',
      'album': 'Mezzanine',
      'dur': 330000,
      'pos': 84000,
      'playing': true,
      'shuffle': false,
      'repeat': 'none',
      'autoplay': false,
      'format': 'FLAC',
      'loudnessBoost': 0.0,
      'art': null,
      'can': NowShare.can,
      'at': clock.millisecondsSinceEpoch,
    });
  });

  test('a streamed song: how it does, and its own file beside the copy', () {
    share
      ..streamStatus = (() => const StreamStatus(
        stage: StreamStage.converting,
        from: 'Studio',
        file: 'FLAC 24/96',
      ))
      ..streamsAs = (() => 'Opus 192')
      ..fileType = (() => 'FLAC 24/96')
      ..attach(sent.add);
    final f = sent.single;
    expect((f['optimised'], f['label']), (true, 'Opus 192'));
    expect((f['format'], f['loading']), ('FLAC 24/96', true));
    expect((f['stream']! as Map)['stage'], 'converting');
    expect((f['stream']! as Map)['file'], 'FLAC 24/96');
  });

  test('another quality is told at once, also while paused', () async {
    final changes = ValueNotifier(0);
    String? as;
    p.playing = false;
    share
      ..streamsAs = (() => as)
      ..streamChanges = changes
      ..attach(sent.add);
    sent.clear();
    as = 'Opus 192';
    changes.value++;
    await settle();
    expect(sent.single['label'], 'Opus 192');
    as = null;
    changes.value++;
    await settle();
    expect(sent.last.containsKey('label'), isFalse);
    share.detach();
    as = 'Opus 192';
    changes.value++;
    await settle();
    expect(sent, hasLength(2));
  });

  test('changes are debounced into one frame', () async {
    share.attach(sent.add);
    sent.clear();
    p
      ..playing = false
      ..changed()
      ..shuffle = true
      ..changed()
      ..repeat = Repeat.all
      ..changed();
    await settle();
    expect(sent, hasLength(1));
    expect(sent.single['playing'], isFalse);
    expect(sent.single['shuffle'], isTrue);
    expect(sent.single['repeat'], 'all');
    // A notification that changed nothing sends nothing.
    p.changed();
    await settle();
    expect(sent, hasLength(1));
  });

  test('a seek is noticed; normal playback is not', () async {
    share.attach(sent.add);
    sent.clear();
    // One second of playback: where the last frame said it would be.
    clock = clock.add(const Duration(seconds: 1));
    p.position = const Duration(seconds: 85);
    p.positionTicks.value = p.position;
    await settle();
    expect(sent, isEmpty);
    // A jump.
    p.position = const Duration(seconds: 200);
    p.positionTicks.value = p.position;
    await settle();
    expect(sent.single['pos'], 200000);
  });

  test('a position tick while playing, none while paused', () async {
    share.attach(sent.add);
    sent.clear();
    await settle(250);
    expect(sent, hasLength(1));
    p
      ..playing = false
      ..changed();
    await settle(30);
    sent.clear();
    await settle(450);
    expect(sent, isEmpty);
  });

  test('no page open on the Mac: no ticks; changes still go', () async {
    share.attach(sent.add);
    share.watched = false;
    sent.clear();
    await settle(450);
    expect(sent, isEmpty, reason: 'nobody is looking at the position');
    p
      ..playing = false
      ..changed();
    await settle(60);
    expect(sent.single['playing'], false);
    sent.clear();
    // A page opens: the position goes at once.
    share.watched = true;
    expect(sent.single['t'], 'now');
    // A new link starts watched (an older Mac never says).
    share
      ..watched = false
      ..attach(sent.add);
    expect(share.watched, isTrue);
  });

  test('nothing loaded: a frame without a path', () async {
    p.nowPlaying = null;
    share.attach(sent.add);
    expect(sent.single['path'], isNull);
  });

  test('detach stops everything', () async {
    share.attach(sent.add);
    share.detach();
    sent.clear();
    p
      ..playing = false
      ..changed();
    await settle(300);
    expect(sent, isEmpty);
  });

  test('the cover goes once, then the frame names it', () async {
    final dir = Directory.systemTemp.createTempSync('now_share');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/cover.jpg')..writeAsBytesSync([0xFF, 0xD8, 1]);
    final uploads = <String>[];
    share.uploadArt = (key, bytes) async => uploads.add(key);
    p.art = f.path;
    share.attach(sent.add);
    expect(sent.first['art'], isNull);
    await settle();
    expect(uploads, hasLength(1));
    expect(sent.last['art'], uploads.single);
    // Same track again: not re-sent.
    share.detach();
    share.attach(sent.add);
    await settle();
    expect(uploads, hasLength(1));
    expect(sent.last['art'], uploads.single);
  });

  test('commands are applied and acked', () async {
    share.attach(sent.add);
    Map<String, Object?> cmd(
      String op, [
      Map<String, Object?> extra = const {},
    ]) => share.handle({'t': 'cmd', 'id': 'c1', 'op': op, ...extra});
    for (final op in ['play', 'pause', 'toggle', 'next', 'previous']) {
      expect(cmd(op), {'t': 'ack', 'id': 'c1', 'ok': true});
    }
    expect(cmd('seek', {'ms': 12000})['ok'], isTrue);
    expect(p.calls, [
      'play',
      'pause',
      'toggle',
      'next',
      'previous',
      'seek 12000',
    ]);
    expect(cmd('seek', {'ms': -1})['ok'], isFalse);
    expect(cmd('wipe')['error'], 'Unknown command wipe');
    p.nowPlaying = null;
    expect(cmd('play')['error'], 'Nothing is loaded');
  });

  test('shuffle and repeat go to the state named; frames say so', () {
    share.attach(sent.add);
    expect(sent.last['can'], containsAll(['shuffle', 'repeat', 'play_paths']));
    Map<String, Object?> cmd(String op, Map<String, Object?> extra) =>
        share.handle({'t': 'cmd', 'id': 'c', 'op': op, ...extra});
    expect(cmd('shuffle', {'on': true})['ok'], isTrue);
    expect(p.shuffle, isTrue);
    // Already on: a second tap from a stale page changes nothing.
    cmd('shuffle', {'on': true});
    expect(p.calls.where((c) => c == 'shuffle'), hasLength(1));
    cmd('shuffle', {});
    expect(p.shuffle, isFalse);
    cmd('repeat', {'mode': 'all'});
    expect(p.repeat, Repeat.all);
    cmd('repeat', {'mode': 'all'});
    expect(p.repeat, Repeat.all);
    cmd('repeat', {'mode': 'none'});
    expect(p.repeat, Repeat.none);
    cmd('repeat', {});
    expect(p.repeat, Repeat.one);
  });

  test(
    'now frame publishes autoplay; RPC toggles autoplay and starts radio',
    () async {
      p.autoplay = true;
      p.autoplayGenre = 'ambient';
      share.attach(sent.add);
      expect(sent.last['autoplay'], isTrue);
      expect(sent.last['autoplayGenre'], 'ambient');

      final rpc = RpcRegistry();
      share.registerRpc(rpc);
      Future<Map<String, Object?>> call(String m, Map<String, Object?> params) {
        final c = Completer<Map<String, Object?>>();
        rpc.handleCall({'t': 'call', 'id': m, 'm': m, 'p': params}, (f) {
          if (f['t'] == 'result' && !c.isCompleted) c.complete(f);
        });
        return c.future;
      }

      final r1 = await call('player.autoplay', {'on': false});
      expect(r1['ok'], isTrue);
      expect((r1['data']! as Map)['autoplay'], isFalse);
      expect(p.autoplay, isFalse);

      final r2 = await call('player.start_radio', {'path': '/m/a.flac'});
      expect(r2['ok'], isTrue);
      expect(p.autoplay, isTrue);
      expect(p.calls, contains('radio /m/a.flac'));
    },
  );

  test(
    'player.copies and player.copy: the page picks a copy (5.0 D2.7)',
    () async {
      SongCopy c(String loc, String path, String name) => SongCopy(
        fileId: 1,
        songId: 1,
        device: loc,
        deviceName: name,
        path: path,
        location: name,
        locationKind: 'phone',
        locationUid: loc,
      );
      final choices = [
        CopyChoice(
          c('ph', '/m/a.flac', 'Phone'),
          'FLAC',
          '30 MB · Here',
          true,
          null,
        ),
        CopyChoice(
          c('box', '/x/a.mp3', 'Box'),
          'MP3',
          '8 MB · Box',
          false,
          null,
        ),
        CopyChoice(
          c('far', '/y/a.ogg', 'Far'),
          'OGG',
          '6 MB · Far',
          false,
          'Far isn\'t reachable',
        ),
      ];
      final chose = <String>[];
      share
        ..copies = (() async => choices)
        ..chooseCopy = (x) async => chose.add(x.copy.path);
      final rpc = RpcRegistry();
      share.registerRpc(rpc);
      final sent = <Map<String, Object?>>[];
      Future<Map<String, Object?>> call(
        String m, [
        Map<String, Object?> p = const {},
      ]) async {
        final before = sent.length;
        rpc.handleCall({
          't': 'call',
          'id': '${sent.length}',
          'm': m,
          'p': p,
        }, sent.add);
        for (var i = 0; i < 50 && sent.length == before; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return sent.last;
      }

      final list = await call('player.copies');
      expect(list['ok'], isTrue);
      final data = list['data'] as Map;
      expect(data['path'], '/m/a.flac');
      final rows = (data['copies'] as List).cast<Map<String, Object?>>();
      expect(rows.map((r) => r['title']), ['FLAC', 'MP3', 'OGG']);
      expect(rows.first['chosen'], isTrue);
      expect(rows.last['why'], 'Far isn\'t reachable');

      final ok = await call('player.copy', {'loc': 'box', 'path': '/x/a.mp3'});
      expect(ok['ok'], isTrue);
      expect((ok['data'] as Map)['title'], 'MP3');
      expect(chose, ['/x/a.mp3']);

      final greyed = await call('player.copy', {
        'loc': 'far',
        'path': '/y/a.ogg',
      });
      expect((greyed['err'] as Map)['code'], RpcException.unavailable);
      final missing = await call('player.copy', {'loc': 'nope', 'path': '/z'});
      expect((missing['err'] as Map)['code'], RpcException.notFound);
      expect(chose, ['/x/a.mp3']);

      // A streamed song: the streaming quality too, and the pick (5.3).
      expect(data['quality'], isNull);
      expect(
        ((await call('player.quality', {'quality': 'aac_192k'}))['err']
            as Map)['code'],
        RpcException.notFound,
      );
      FormatProfile? picked = StreamQuality.optimised;
      share
        ..qualityMenu = (() async => (
          picks: [
            for (final f in [FormatProfile.original, StreamQuality.optimised])
              (
                quality: f,
                title: StreamQuality.words(f),
                detail: null,
                chosen: f == (picked ?? StreamQuality.optimised),
                usual: f == StreamQuality.optimised,
              ),
          ],
          yours: picked != StreamQuality.optimised,
          auto: 'Opus 192',
          setting: 'Opus 192',
        ))
        ..pickQuality = (f) async => picked = f;
      final q =
          ((await call('player.copies'))['data'] as Map)['quality'] as Map;
      expect(q['yours'], isFalse);
      expect((q['picks'] as List).map((e) => (e as Map)['value']), [
        'original',
        'opus_192k',
      ]);
      expect(
        (await call('player.quality', {'quality': 'original'}))['ok'],
        isTrue,
      );
      expect(picked, FormatProfile.original);
      final q2 =
          ((await call('player.copies'))['data'] as Map)['quality'] as Map;
      expect(q2['yours'], isTrue);
      expect((await call('player.quality', {'quality': null}))['ok'], isTrue);
      expect(picked, isNull);
      final bad = await call('player.quality', {'quality': 'opus_96k'});
      expect((bad['err'] as Map)['code'], RpcException.notFound);

      p.nowPlaying = null;
      final empty = await call('player.copies');
      expect((empty['err'] as Map)['code'], RpcException.unavailable);
    },
  );
}
