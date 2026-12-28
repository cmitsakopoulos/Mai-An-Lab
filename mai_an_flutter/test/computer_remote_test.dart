import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRecord, DeviceRole;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/autoplay.dart';
import 'package:mai_an_lab/player/computer_audio_handler.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/player/ui/queue_lever.dart';
import 'package:mai_an_lab/sync/companion_client.dart';

import 'package:mai_an_lab/sync/queue_share.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/now_share.dart';
import 'package:mai_an_lab/player/ui/player_transport.dart';

import 'fake_backend.dart';

class _ReturnBackend extends FakeBackend {
  Future<void> Function()? onSeek;
  Future<void> Function()? beforePlay;

  @override
  Future<void> play() async {
    final hook = beforePlay;
    beforePlay = null;
    await hook?.call();
    await super.play();
  }

  @override
  Future<void> seek(Duration target) async {
    await super.seek(target);
    final hook = onSeek;
    onSeek = null;
    await hook?.call();
  }
}

class _NoStations extends ChangeNotifier implements AutoPlayLibrary {
  @override
  bool get stationsAvailable => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The computer's page player, as `/api/v1/player` answers.
class FakeComputer {
  bool open = true;
  Map<String, Object?>? now;
  String? refuse;

  /// Null: a computer that takes no quality from a phone.
  bool? yours;
  Map<String, Object?> choices = const {};
  final sent = <Map<String, Object?>>[];

  String uid = 'studio';
  Future<Map<String, Object?>> Function()? read;
  Future<void> Function(Map<String, Object?>)? write;

  ComputerPlayerLink link() => (
    uid: uid,
    name: 'Studio Mac',
    state:
        read ??
        () async => {
          'open': open,
          'now': now,
          if (yours case final y?) 'choices': {'yours': y},
        },
    choices: () async => choices,
    send: (cmd) async {
      if (refuse case final r?) throw ComputerPlayerRefused(r);
      sent.add(cmd);
      await write?.call(cmd);
    },
  );
}

Track track(int i) => Track(
  id: i,
  path: '/m/$i.mp3',
  title: 'Song $i',
  artist: 'Björk',
  album: 'Post',
  duration: 300,
  format: 'mp3',
);

/// 5.0 D2.9: plays on a Companion, through its open page.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  DeviceRecord dev(String uid, String name, DeviceRole role) => DeviceRecord(
    uid: uid,
    name: name,
    kind: role == DeviceRole.phone ? 'phone' : 'mac',
    role: role,
  );

  test('plays on: the connected Companion, while its page is open', () {
    final house = [
      dev('p', 'Pixel', DeviceRole.phone),
      dev('a', 'Studio Mac', DeviceRole.companion),
      dev('b', 'Laptop', DeviceRole.companion),
      dev('s', 'Box', DeviceRole.server),
    ];
    var places = playPlacesFor(house, connected: 'a', open: false);
    expect(
      [for (final x in places) x.name],
      ['This phone', 'Studio Mac', 'Laptop'],
      reason: 'a server never appears',
    );
    expect(places[1].why, 'Open Mai An on Studio Mac to play there');
    expect(places[2].why, 'Connect to Laptop to play there');
    places = playPlacesFor(house, connected: 'a', open: true);
    expect(places[1].why, isNull);
    // Connected to one the household doesn't list yet.
    places = playPlacesFor(
      const [],
      connected: 'n',
      connectedName: 'New Mac',
      open: true,
    );
    expect(places.last.name, 'New Mac');
    expect(places.last.why, isNull);
    // Connected to the server: not a place.
    places = playPlacesFor(
      house,
      connected: 's',
      connectedName: 'Box',
      open: true,
    );
    expect(places.map((x) => x.name), isNot(contains('Box')));
  });

  group('handing over', () {
    late Directory dir;
    late PlayerController p;
    late FakeComputer mac;
    late ComputerRemote remote;
    late Prefs prefs;
    var clock = DateTime(2026, 12, 10);
    var linkUp = true;

    ComputerRemote newRemote() => ComputerRemote(
      p,
      link: () => linkUp ? mac.link() : null,
      phoneName: 'Pixel',
      every: const Duration(hours: 1),
      prefs: prefs,
      clock: () => clock,
    );

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('mai_an_cr');
      p = PlayerController(
        backend: _ReturnBackend(),
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      final all = [track(0), track(1), track(2)];
      await p.playTrack(all[1], context: all);
      await p.settled;
      p.seek(const Duration(seconds: 30));
      await p.settled;
      mac = FakeComputer();
      prefs = Prefs(dir.path);
      clock = DateTime(2026, 12, 10);
      linkUp = true;
      remote = newRemote();
    });

    tearDown(() async {
      remote.dispose();
      await prefs.flush();
      await p.flush();
      p.dispose();
      dir.deleteSync(recursive: true);
    });

    for (final os in [TargetPlatform.iOS, TargetPlatform.android]) {
      group('deferred queue on $os', () {
        const first = Duration(seconds: 5);
        const latest = Duration(milliseconds: 17432);
        late PlayerTransport transport;

        setUp(() async {
          debugDefaultTargetPlatformOverride = os;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          p.computer = remote;
          transport = PlayerTransport(p);
          expect(await remote.handOver(), isNull);
          await p.settled;
          mac.now = {'path': track(2).path, 'i': 0, 'playing': true, 'pos': 0};
          await p.selectQueueRow(2);
          mac.open = false;
          await remote.refresh();
          clock = clock.add(const Duration(minutes: 2));
          await remote.refresh();
          mac.open = true;
          await remote.refresh();
          expect(remote.active, false);
          expect(transport.path, track(2).path);
          expect(transport.playing, false);
          transport.seek(first);
          await p.settled;
          expect(p.livePosition, first);
        });

        Future<void> expectLocalResume(Duration at) async {
          expect(remote.active, false);
          expect(transport.path, track(2).path);
          expect(transport.playing, false);
          expect(transport.position, at);
          expect(p.livePosition, at);
          final offsets = <Duration>[];
          void record() => offsets.add(transport.position);
          p.position.addListener(record);
          transport.toggle();
          await p.settled;
          p.position.removeListener(record);
          expect(offsets, everyElement(at), reason: 'no reset during loading');
          expect(transport.playing, true);
          expect(p.backend.currentIndex, 2);
          expect(p.backend.idAt(2), p.queue.entries[2].src);
          expect(p.backend.position, at);
          expect(transport.position, at);
        }

        for (final inbound in [false, true]) {
          final method = inbound ? 'queue.take_over' : 'queue.hand_over';
          test(
            'rapid seeks supersede delayed $method and resume exactly',
            () async {
              final waiting = Completer<void>(), release = Completer<void>();
              Future<void> delay() {
                waiting.complete();
                return release.future;
              }

              final rpc = RpcRegistry();
              mac.write = (_) => delay();
              QueueShare(
                PlayerQueue(p, (_) async {
                  await delay();
                  return {track(3).path: track(3)};
                }),
              ).registerRpc(rpc);
              final response = Completer<Map<String, Object?>>();
              final rows = List.of(p.queue.entries);
              rpc.handleCall({
                't': 'call',
                'id': 'move',
                'm': method,
                'p': inbound
                    ? {
                        'paths': [track(3).path],
                        'ms': first.inMilliseconds,
                        'paused': false,
                      }
                    : {'path': p.currentPath},
              }, response.complete);
              await waiting.future;
              transport.seek(const Duration(seconds: 30));
              transport.seek(Duration.zero);
              transport.seek(latest);
              expect(transport.position, latest);
              release.complete();
              expect((await response.future)['ok'], false);
              await p.settled;
              expect(p.queue.entries, rows);
              await expectLocalResume(latest);
            },
          );
        }

        for (final cancel in [false, true]) {
          test(
            'seek while staging an inbound song, cancelled=$cancel',
            () async {
              final waiting = Completer<void>(), release = Completer<void>();
              (p.backend as _ReturnBackend).onSeek = () {
                waiting.complete();
                return release.future;
              };
              final rpc = RpcRegistry();
              final replies = <Map<String, Object?>>[];
              QueueShare(
                PlayerQueue(p, (_) async => {track(3).path: track(3)}),
              ).registerRpc(rpc);
              rpc.handleCall({
                't': 'call',
                'm': 'queue.take_over',
                'id': 'load',
                'p': {
                  'paths': [track(3).path],
                  'ms': first.inMilliseconds,
                  'paused': false,
                },
              }, replies.add);
              await waiting.future;
              transport.seek(latest);
              if (cancel) rpc.handleCancel({'id': 'load'}, replies.add);
              release.complete();
              await p.settled;
              await Future<void>.delayed(Duration.zero);
              expect(replies.single['ok'], false);
              await expectLocalResume(latest);
            },
          );
        }

        test(
          'seek during native activation stays on the stopped queue',
          () async {
            await p.backend.stop();
            transport.seek(first);
            final waiting = Completer<void>(), release = Completer<void>();
            (p.backend as _ReturnBackend).beforePlay = () {
              waiting.complete();
              return release.future;
            };
            final incoming = PlayerQueue(
              p,
              (_) async => {track(3).path: track(3)},
            ).takeOver([track(3).path], first, false, null);
            await waiting.future;
            transport.seek(latest);
            release.complete();
            await expectLater(incoming, throwsA(isA<RpcException>()));
            await p.settled;
            await expectLocalResume(latest);
          },
        );

        test('new local playback wins while the computer replies', () async {
          final release = Completer<void>();
          mac.write = (_) => release.future;
          final move = remote.handOver();
          p.playTrackAt(0);
          transport.seek(latest);
          await p.settled;
          release.complete();
          expect(await move, isNotNull);
          await p.settled;
          expect(transport.path, track(0).path);
          expect(transport.playing, true);
          expect(p.backend.position, latest);
        });

        test(
          'stopped queue and seek back to the original time still supersede delivery',
          () async {
            await p.backend.stop();
            expect(p.stopped, true);
            transport.seek(first);
            final release = Completer<void>();
            mac.write = (_) => release.future;
            final move = remote.handOver();
            transport.seek(latest);
            transport.seek(first);
            release.complete();
            expect(await move, isNotNull);
            await expectLocalResume(first);
          },
        );

        test('ordinary paused handoff and return use the last seek', () async {
          transport.seek(latest);
          expect(await remote.handOver(), isNull);
          expect(mac.sent.last['at'], 17.432);
          expect(mac.sent.last['paused'], true);
          mac.now = {...remote.now!};
          await remote.bringBack();
          await p.settled;
          expect(remote.active, false);
          expect(transport.path, track(2).path);
          expect(p.backend.position, latest);
          expect(transport.position, latest);
          expect(transport.playing, false);
        });
      });

      test('says where the music is on its way to, on $os', () async {
        debugDefaultTargetPlatformOverride = os;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        p.computer = remote;
        final went = <(bool?, String?)>[];
        p.movingTo.addListener(() => went.add((p.movingTo.value, remote.on)));
        expect(await remote.handOver(), isNull);
        await p.settled;
        mac.now = {'path': track(1).path, 'i': 0, 'playing': true, 'pos': 0};
        await remote.bringBack();
        expect(went, [
          (true, null),
          (null, 'Studio Mac'),
          (false, 'Studio Mac'),
          (null, null),
        ]);
      });

      test('natural playback progress allows delivery on $os', () async {
        debugDefaultTargetPlatformOverride = os;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        p.computer = remote;
        final release = Completer<void>();
        mac.write = (_) => release.future;
        final move = remote.handOver();
        final backend = p.backend as FakeBackend;
        backend.position = const Duration(milliseconds: 30400);
        backend.emit();
        release.complete();
        expect(await move, isNull);
        await p.settled;
        expect(remote.active, true);
        expect(p.playing, false);
        expect(mac.sent.single['at'], 30.0);
      });

      test('late delivery and concurrent handoff after Next on $os', () async {
        debugDefaultTargetPlatformOverride = os;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        p.computer = remote;
        final pending = Completer<void>();
        mac.write = (_) =>
            mac.sent.length == 1 ? pending.future : Future.value();
        final first = remote.handOver();
        final second = remote.handOver();
        p.playTrackAt(2);
        p.seek(const Duration(seconds: 7));
        await p.settled;
        pending.complete();
        expect(await first, isNotNull);
        expect(await second, isNotNull);
        await p.settled;
        expect(mac.sent, hasLength(1));
        expect(remote.active, false);
        expect(p.currentPath, track(2).path);
        expect(p.playing, true);
        expect(p.livePosition.inSeconds, 7);
      });

      test(
        'cancelled delivery and inbound overlap preserve local output on $os',
        () async {
          debugDefaultTargetPlatformOverride = os;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          p.computer = remote;
          final rows = List.of(p.queue.entries);
          final pending = Completer<void>();
          mac.write = (_) => pending.future;
          var cancelled = false;
          final first = remote.handOver(cancelled: () => cancelled);
          final incoming = PlayerQueue(
            p,
            (_) async => {track(3).path: track(3)},
          ).takeOver([track(3).path], const Duration(seconds: 5), false, null);
          await expectLater(incoming, throwsA(isA<RpcException>()));
          cancelled = true;
          pending.complete();
          expect(await first, isNotNull);
          await p.settled;
          expect(remote.active, false);
          expect(p.queue.entries, rows);
          expect(p.currentPath, track(1).path);
          expect(p.livePosition.inSeconds, 30);
          expect(p.playing, true);
        },
      );

      test('selection during inbound lookup wins on $os', () async {
        debugDefaultTargetPlatformOverride = os;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final lookup = Completer<Map<String, Track>>();
        final incoming = PlayerQueue(
          p,
          (_) => lookup.future,
        ).takeOver([track(3).path], Duration.zero, false, null);
        p.playTrackAt(2);
        await p.settled;
        lookup.complete({track(3).path: track(3)});
        await expectLater(incoming, throwsA(isA<RpcException>()));
        expect(p.currentPath, track(2).path);
        expect(p.playing, true);
      });

      for (final next in [false, true]) {
        test(
          'interrupted native load restores queue before Next=$next on $os',
          () async {
            debugDefaultTargetPlatformOverride = os;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            final backend = p.backend as _ReturnBackend;
            final original = backend.rows.toList();
            final started = Completer<void>(), resume = Completer<void>();
            backend.onSeek = () {
              started.complete();
              return resume.future;
            };
            final incoming =
                PlayerQueue(p, (_) async => {track(3).path: track(3)}).takeOver(
                  [track(3).path],
                  const Duration(seconds: 9),
                  false,
                  null,
                );
            await started.future;
            if (next) {
              p.playTrackAt(2);
              p.seek(const Duration(seconds: 13));
              resume.complete();
            } else {
              resume.completeError(StateError('load failed'));
            }
            await expectLater(incoming, throwsA(isA<RpcException>()));
            await p.settled;
            expect(backend.rows, original);
            expect(p.queue.entries, original);
            expect(backend.currentIndex, next ? 2 : 1);
            expect(p.currentPath, track(next ? 2 : 1).path);
            expect(p.livePosition.inSeconds, next ? 13 : 30);
            expect(backend.playing, true);
          },
        );
      }

      test('a refused stop leaves the Mac selected on $os', () async {
        p.computer = remote;
        expect(await remote.handOver(), isNull);
        await p.settled;
        mac.now = {
          'path': track(2).path,
          'i': 1,
          'pos': 18000,
          'playing': true,
        };
        mac.refuse = 'busy';
        await remote.bringBack();
        await p.settled;
        expect(remote.active, true);
        expect(remote.now?['path'], track(2).path);
        expect(p.currentPath, track(1).path);
        expect(p.livePosition.inSeconds, 30);
        expect(p.playing, false);
      });

      test(
        'Mac-only song over paired queue RPC, both directions on $os',
        () async {
          debugDefaultTargetPlatformOverride = os;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          var approved = false;
          remote.dispose();
          remote = ComputerRemote(
            p,
            link: mac.link,
            phoneName: os.name,
            allowReturnStream: (uid, title) async => approved,
          );
          p.computer = remote;
          final rpc = RpcRegistry();
          QueueShare(
            PlayerQueue(
              p,
              (paths) async => {},
              byUid: (uid) async => uid == 'missing'
                  ? null
                  : Track(
                      id: -2,
                      path: '',
                      title: uid == 'first' ? 'Isobel' : 'Army',
                      artist: 'Björk',
                      album: 'Post',
                      duration: 320,
                      format: 'flac',
                      onPhone: false,
                      songUid: uid,
                    ),
            ),
          ).registerRpc(rpc);
          expect(rpc.can['queue.take_over'], 1);
          expect(rpc.can['queue.hand_over'], 1);
          var sequence = 0;
          Future<bool> call(String method, Map<String, Object?> args) async {
            final result = Completer<Map<String, Object?>>();
            rpc.handleCall({
              't': 'call',
              'id': 'call-${sequence++}',
              'm': method,
              'p': args,
            }, result.complete);
            return (await result.future)['ok'] == true;
          }

          Future<bool> receive({
            String second = 'second',
            bool paused = false,
          }) => call('queue.take_over', {
            'paths': ['song:first', 'song:$second'],
            'ms': 36450,
            'paused': paused,
          });
          final t = PlayerTransport(p);
          expect(await receive(), false);
          expect(t.title, 'Song 1');
          expect(p.playing, true);
          approved = true;
          expect(await receive(), true);
          expect(t.path, 'song:first');
          expect(t.title, 'Isobel');
          expect(t.artist, 'Björk');
          expect(t.album, 'Post');
          expect(p.livePosition.inMilliseconds, 36450);
          expect(p.playing, true);
          Future<bool> send() =>
              call('queue.hand_over', {'path': 'song:first'});
          mac.refuse = 'player unavailable';
          expect(await send(), false);
          expect(p.playing, true);
          expect(t.path, 'song:first');
          mac.refuse = null;
          expect(await send(), true);
          await p.settled;
          expect(p.playing, false);
          expect(remote.active, true);
          expect(mac.sent.single['paths'], ['song:first', 'song:second']);
          expect(mac.sent.single['at'], 36.45);
          expect(mac.sent.single['paused'], false);
          expect(t.title, 'Isobel');
          mac.now = {'path': 'song:other', 'playing': true, 'i': 0};
          await remote.bringBack();
          expect(remote.active, true);
          expect(mac.sent, hasLength(1));
          mac.now = {
            'path': 'song:first',
            'title': 'Isobel',
            'i': 0,
            'playing': true,
            'pos': 36450,
          };
          approved = false;
          await remote.bringBack();
          expect(remote.active, true);
          expect(mac.sent, hasLength(1));
          expect(await receive(), false);
          expect(remote.active, true);
          expect(t.path, 'song:first');
          expect(t.playing, true);
          approved = true;
          expect(await receive(second: 'missing'), false);
          expect(remote.active, true);
          expect(await receive(paused: true), true);
          expect(remote.active, false);
          expect(p.playing, false);
          expect(p.livePosition.inMilliseconds, 36450);
          final control = NowShare(PlayerRemote(p));
          for (final op in ['play', 'pause', 'play', 'next']) {
            expect(control.handle({'op': op})['ok'], true);
            await p.settled;
            expect(p.playing, op != 'pause');
          }
          expect(t.path, 'song:second');
          expect(t.title, 'Army');
          expect(p.queue.currentIndex, 1);
          expect(mac.sent, hasLength(1));
        },
      );
    }

    test(
      'Mac output picker tells the locked phone which player owns audio',
      () async {
        p.computer = remote;
        p.setForeground(false);
        final rpc = RpcRegistry();
        QueueShare(PlayerQueue(p, (paths) async => {})).registerRpc(rpc);
        Future<Map<String, Object?>> move(String path) {
          final reply = Completer<Map<String, Object?>>();
          rpc.handleCall({
            't': 'call',
            'm': 'queue.hand_over',
            'p': {'path': path},
            'id': path,
          }, reply.complete);
          return reply.future;
        }

        expect((await move('/m/0.mp3'))['ok'], false);
        expect(remote.active, false);
        expect((await move('/m/1.mp3'))['ok'], true);
        await p.settled;
        expect(remote.active, true);
        expect(p.playing, false);
        expect(PlayerTransport(p).title, 'Song 1');
        expect(PlayerTransport(p).album, 'Post');
      },
    );

    test(
      'Mac returns to the locked phone, with local metadata and controls',
      () async {
        p.computer = remote;
        expect(await remote.handOver(), isNull);
        await p.settled;
        p.setForeground(false);
        final phone = PlayerQueue(
          p,
          (paths) async => {
            for (final i in [1, 2]) track(i).path: track(i),
          },
        );
        final q = QueueShare(phone);
        final r = await q.handle({
          'op': 'take_over',
          'paths': ['/m/1.mp3', '/m/2.mp3'],
          'ms': 36450,
          'paused': false,
        });
        expect(r['ok'], isTrue);
        expect(remote.active, isFalse);
        expect(PlayerTransport(p).title, 'Song 1');
        expect(PlayerTransport(p).album, 'Post');
        expect(p.livePosition.inMilliseconds, 36450);
        expect(p.playing, isTrue);
        final control = NowShare(PlayerRemote(p));
        for (final op in ['pause', 'play', 'next']) {
          expect(control.handle({'op': op})['ok'], isTrue);
          await p.settled;
          expect(p.playing, op != 'pause');
        }
        expect(PlayerTransport(p).title, 'Song 2');
        expect(mac.sent.map((c) => c['op']), ['play_paths']);
        p.setForeground(true);
        await remote.resume();
        expect(remote.active, isFalse);
      },
    );

    test('an incomplete phone queue is never shortened to hand over', () async {
      p.queueLastEntry(p.queue.current!.withTags({'path': 'song:'}));
      await p.settled;
      expect(await remote.handOver(), contains('missing'));
      expect(mac.sent, isEmpty);
      expect(p.playing, isTrue);
      expect(p.queue.currentIndex, 1);
    });

    test('no substitution when the current Mac track is missing', () async {
      p.computer = remote;
      await remote.handOver();
      await p.settled;
      final queue = QueueShare(
        PlayerQueue(p, (paths) async => {'/m/2.mp3': track(2)}),
      );
      final reply = await queue.handle({
        'op': 'take_over',
        'paths': ['song:missing', '/m/2.mp3'],
        'ms': 0,
        'paused': false,
      });
      expect(reply['ok'], isFalse);
      expect(remote.active, isTrue);
      expect(p.playing, isFalse);
    });

    test(
      'Mac-only song returns with stable identity and tags, still paused',
      () async {
        remote.dispose();
        remote = ComputerRemote(
          p,
          link: mac.link,
          allowReturnStream: (uid, title) async => uid == 'album-song',
        );
        p.computer = remote;
        await remote.handOver();
        await p.settled;
        final queue = QueueShare(
          PlayerQueue(
            p,
            (paths) async => {},
            byUid: (uid) async => Track(
              id: -2,
              path: '',
              title: 'Isobel',
              artist: 'Björk',
              album: 'Post',
              duration: 320,
              format: 'flac',
              onPhone: false,
              songUid: uid,
            ),
          ),
        );
        final reply = await queue.handle({
          'op': 'take_over',
          'paths': ['song:album-song'],
          'ms': 27000,
          'paused': true,
        });
        expect(reply['ok'], isTrue);
        expect(remote.active, isFalse);
        expect(PlayerTransport(p).title, 'Isobel');
        expect(PlayerTransport(p).album, 'Post');
        expect(PlayerTransport(p).path, 'song:album-song');
        expect(p.livePosition.inSeconds, 27);
        expect(p.playing, isFalse);
      },
    );

    test(
      'from the playing song, at its second; back where it got to',
      () async {
        expect(p.playing, true);
        expect(await remote.handOver(), isNull);
        final cmd = mac.sent.single;
        expect(cmd['op'], 'play_paths');
        expect(cmd['paths'], ['/m/1.mp3', '/m/2.mp3']);
        expect(cmd['at'], 30.0);
        expect(cmd['paused'], false);
        expect(cmd['from'], 'Pixel');
        expect(remote.on, 'Studio Mac');
        await p.settled;
        expect(p.playing, false, reason: 'paused here');

        // It plays there; the phone works it.
        mac.now = {'title': 'Song 1', 'pos': 31000, 'playing': true, 'i': 0};
        await remote.cmd('next');
        expect(mac.sent.last['op'], 'next');
        mac.now = {'title': 'Song 2', 'pos': 12000, 'playing': true, 'i': 1};
        await remote.refresh();
        expect(remote.now?['title'], 'Song 2');

        // Back to the phone: the song and second it got to.
        await remote.bringBack();
        expect(mac.sent.last, {'op': 'stop'});
        expect(remote.on, isNull);
        await p.settled;
        expect(p.queue.currentIndex, 2);
        expect(p.position.value, const Duration(seconds: 12));
        expect(p.playing, true);
      },
    );

    test('a report from before a seek or pause changes nothing', () async {
      p.computer = remote;
      final transport = PlayerTransport(p);
      expect(await remote.handOver(), isNull);
      final before = {
        'path': '/m/1.mp3',
        'title': 'Song 1',
        'pos': 31000,
        'dur': 300000,
        'playing': true,
        'i': 0,
      };
      mac.now = before;
      await remote.refresh();

      // Its page hasn't carried out the seek when it is asked again.
      transport.seek(const Duration(seconds: 200));
      await pumpEventQueue();
      expect(mac.sent.last, containsPair('ms', 200000));
      expect(transport.position, const Duration(seconds: 200));
      clock = clock.add(const Duration(seconds: 1));
      await remote.refresh();
      expect(transport.position.inSeconds, 201);
      mac.now = {...before, 'pos': 200900};
      await remote.refresh();
      expect(transport.position.inSeconds, inInclusiveRange(200, 201));

      // What it says after that counts, also when it is another time.
      mac.now = {...before, 'pos': 90000};
      await remote.refresh();
      expect(transport.position, const Duration(seconds: 90));

      transport.toggle();
      await pumpEventQueue();
      expect(transport.playing, false);
      mac.now = {...before, 'pos': 90000, 'playing': false};
      await remote.refresh();
      expect(transport.playing, false);

      // It never did it: the phone doesn't pretend for long.
      transport.seek(const Duration(seconds: 10));
      await pumpEventQueue();
      clock = clock.add(const Duration(seconds: 4));
      await remote.refresh();
      expect(transport.position, const Duration(seconds: 90));
    });

    group('a computer that tells its queue', () {
      Map<String, Object?> row(int i, {bool route = false, bool own = false}) =>
          {'path': '/m/$i.mp3', 'title': 'Song $i', 'route': route, 'own': own};
      late List<Map<String, Object?>> rows;
      late Map<String, Object?> q, more;
      late List<String> said;
      var pos = 0;

      setUp(() async {
        p.computer = remote;
        said = [];
        p.messages.listen(said.add);
        expect(await remote.handOver(), isNull);
        rows = [
          for (final x in mac.sent.last['paths']! as List) {'path': x},
        ];
        more = {'handed': true, 'play': 1, 'from': 0};
        q = {
          'rev': 'tab.1',
          'key': mac.sent.last['key'],
          'edit': 0,
          'did': 0,
          'at': 0,
        };
        pos = 1000;
        mac.read = () async => {
          'open': true,
          'now': {
            'path': rows[q['at']! as int]['path'],
            'title': 'there',
            'pos': pos,
            'dur': 300000,
            'playing': true,
            'q': q,
          },
          if (remote.queueRev != q['rev'])
            'queue': {...more, 'rev': q['rev'], 'rows': rows},
        };
      });
      List<String> paths() => [for (final r in p.queue.entries) r.path];

      test('its changes come here, with this phone\'s own rows', () async {
        await remote.refresh();
        expect(remote.mirrors, isTrue);
        final mine = List.of(p.queue.entries), at = p.queue.currentIndex;
        rows = [rows.first, row(77), ...rows.skip(1)];
        q = {...q, 'rev': 'tab.2'};
        await remote.refresh();
        expect(paths()[at + 1], '/m/77.mp3');
        expect(p.queue.entries.first, same(mine.first));
        expect(p.queue.entries.last, same(mine.last));
        q = {...q, 'at': 1};
        await remote.refresh();
        expect(p.queue.currentIndex, at + 1);
        expect(PlayerTransport(p).currentIndex, at + 1);
      });

      test('a change made before its first word goes to it after', () async {
        p.queueNextEntry(QueueEntry.fromTrack(track(9)));
        await pumpEventQueue();
        expect(mac.sent.last['op'], 'play_paths');
        final want = paths().skip(p.queue.currentIndex).toList();
        await remote.refresh();
        await pumpEventQueue();
        expect(mac.sent.last['op'], 'requeue');
        expect(mac.sent.last['rev'], 'tab.1');
        expect(mac.sent.last['paths'], want);
        expect(paths().skip(p.queue.currentIndex), want);
      });

      test('a change it did not take: its queue stands, and that is '
          'said', () async {
        await remote.refresh();
        final before = paths();
        p.queueNextEntry(QueueEntry.fromTrack(track(9)));
        await pumpEventQueue();
        expect(paths(), isNot(before));
        q = {...q, 'rev': 'tab.3', 'edit': mac.sent.last['edit']};
        await remote.refresh();
        expect(paths(), before);
        await pumpEventQueue();
        expect(
          said.last,
          'The queue changed on Studio Mac too. Try that again.',
        );
      });

      test('a change it never heard of: its queue is asked for', () async {
        await remote.refresh();
        final before = paths();
        p.queueNextEntry(QueueEntry.fromTrack(track(9)));
        await pumpEventQueue();
        await remote.refresh();
        expect(paths(), isNot(before), reason: 'it may be on its way');
        clock = clock.add(const Duration(seconds: 4));
        await remote.refresh();
        expect(remote.queueRev, '');
        await remote.refresh();
        expect(paths(), before);
      });

      test('something new there with a route taken: both arrive', () async {
        await remote.refresh();
        p.autoplay ??= AutoPlay(player: p, library: _NoStations());
        rows = [row(3), row(4, route: true), row(5, route: true)];
        q = {...q, 'rev': 'tab.2'};
        more = {
          'handed': false,
          'play': 2,
          'from': 0,
          'on': 'Calmer',
          'home': [row(1)],
        };
        await remote.refresh();
        expect(paths().skip(p.queue.currentIndex), [
          '/m/3.mp3',
          '/m/4.mp3',
          '/m/5.mp3',
        ]);
        expect(p.autoplay!.back?.label, 'Calmer');
        expect(p.autoplay!.back?.rows.single.path, '/m/1.mp3');
      });

      test('a button it says it carried out: its word counts at '
          'once', () async {
        await remote.refresh();
        final t = PlayerTransport(p)..seek(const Duration(seconds: 200));
        await pumpEventQueue();
        await remote.refresh();
        expect(t.position.inSeconds, 200, reason: 'not carried out yet');
        q = {...q, 'did': mac.sent.last['nr']};
        pos = 5000; // Another seek, made there.
        await remote.refresh();
        expect(t.position.inSeconds, 5);
      });
    });

    test('a handover that came too late is taken back by its key', () async {
      p.computer = remote;
      mac.write = (cmd) async {
        if (cmd['op'] != 'play_paths') return;
        mac.now = {
          'path': '/m/1.mp3',
          'q': {'rev': 'tab.1', 'key': cmd['key'], 'at': 0},
        };
        p.next();
      };
      expect(await remote.handOver(), 'Check playback on Studio Mac');
      await pumpEventQueue();
      expect(remote.active, isFalse);
      expect(mac.sent.last, {'op': 'stop', 'key': mac.sent.first['key']});
    });

    test('a song picked on the computer has its cover here too', () async {
      p.computer = remote;
      final backend = p.backend as FakeBackend;
      final transport = PlayerTransport(p);
      backend.hidden['song:u9'] = '/covers/u9.jpg';
      expect(await remote.handOver(), isNull);
      mac.now = {
        'path': '/home/me/Music/other.flac',
        'uid': 'u9',
        'title': 'Other',
        'artist': 'Someone',
        'playing': true,
        'pos': 0,
      };
      await remote.refresh();
      await pumpEventQueue();
      expect(transport.title, 'Other');
      expect(transport.art, '/covers/u9.jpg');
      expect(transport.songPath, 'song:u9');
      expect(transport.upcoming, isEmpty, reason: 'not this phone\'s queue');
    });

    test('a closed page ends it; a refusal says why', () async {
      mac.refuse = 'Open Mai An on Studio Mac to play there';
      expect(
        await remote.handOver(),
        'Open Mai An on Studio Mac to play there',
      );
      expect(remote.on, isNull);
      await p.settled;
      expect(p.playing, true, reason: 'still playing here');

      mac.refuse = null;
      expect(await remote.handOver(), isNull);
      mac.open = false;
      await remote.cmd('toggle');
      expect(remote.on, 'Studio Mac', reason: 'a page may be reconnecting');
      clock = clock.add(const Duration(seconds: 21));
      await remote.cmd('toggle');
      expect(remote.on, isNull, reason: 'the page closed');
      expect(remote.open, false);
      expect(prefs[ComputerRemote.key], isNull, reason: 'forgotten');
    });

    test(
      'a failed state read at lock keeps only the confirmed Mac link',
      () async {
        expect(await remote.handOver(), isNull);
        mac.read = () async => throw const SocketException('missed reply');
        await remote.refresh();
        expect(remote.reconnecting, isTrue);
        remote.setForeground(false);
        expect(remote.hasConfirmedLink, isTrue);
        mac.uid = 'other';
        expect(remote.hasConfirmedLink, isFalse);
        linkUp = false;
        expect(remote.hasConfirmedLink, isFalse);
      },
    );

    test('5.1: a link that drops for a moment keeps the handover', () async {
      expect(await remote.handOver(), isNull);
      linkUp = false;
      clock = clock.add(const Duration(seconds: 5));
      await remote.cmd('toggle');
      clock = clock.add(const Duration(seconds: 10));
      await remote.refresh();
      expect(remote.active, true);
      linkUp = true;
      mac.now = {'title': 'Song 1', 'pos': 40000, 'playing': true, 'i': 0};
      await remote.cmd('next');
      expect(mac.sent.last['op'], 'next');
      // Back, so the clock starts over: another 15 s away is not the end.
      linkUp = false;
      clock = clock.add(const Duration(seconds: 15));
      await remote.cmd('toggle');
      expect(remote.active, true);
      clock = clock.add(const Duration(seconds: 21));
      await remote.cmd('toggle');
      expect(
        remote.active,
        true,
        reason: 'keep the Mac selected until it answers',
      );
      expect(remote.reconnecting, true);
      expect(
        prefs[ComputerRemote.key],
        isNotNull,
        reason: 'kept for when the link is back',
      );
    });

    test(
      'locked system controls follow the Mac, then return to the phone',
      () async {
        final local = BaseAudioHandler();
        final output = SwitchAudioHandler(local);
        ComputerAudioHandler(remote).bind(output);
        expect(output.inner, same(local));
        await remote.handOver();
        await p.settled;
        remote.setForeground(false);
        mac.now = {
          'title': 'Next movement',
          'i': 1,
          'playing': true,
          'dur': 60000,
        };
        await remote.cmd('previous');
        expect(
          mac.sent,
          hasLength(1),
          reason: 'ordinary hidden UI events are ignored',
        );
        await output.skipToNext();
        await Future<void>.delayed(Duration.zero);
        expect(output.mediaItem.value?.title, 'Next movement');
        expect(output.playbackState.value.playing, isTrue);
        await output.pause();
        await output.play();
        await output.seek(const Duration(seconds: 5));
        await output.skipToPrevious();
        expect(mac.sent.map((c) => c['op']), [
          'play_paths',
          'next',
          'pause',
          'play',
          'seek',
          'previous',
        ]);
        expect(mac.sent[4]['ms'], 5000);
        expect(p.playing, isFalse);
        expect(p.queue.currentIndex, 1);
        mac.uid = 'unrelated';
        await output.play();
        expect(mac.sent, hasLength(6));
        expect(p.playing, isFalse);
        mac.uid = 'studio';
        remote.setForeground(true);
        await remote.bringBack();
        expect(output.inner, same(local));
      },
    );

    test(
      'lock pauses polling and unlock refreshes the Mac that kept playing',
      () async {
        expect(await remote.handOver(), isNull);
        final lateReply = Completer<Map<String, Object?>>();
        mac.read = () => lateReply.future;
        final polling = remote.refresh();
        remote.setForeground(false);
        linkUp = false;
        clock = clock.add(const Duration(minutes: 10));
        await remote.linkChanged();
        expect(remote.active, isTrue);
        remote.setForeground(true);
        expect(remote.active, isTrue);
        linkUp = true;
        mac.read = null;
        mac.now = {'title': 'Song 2', 'playing': true, 'i': 1};
        await remote.linkChanged();
        lateReply.complete({'open': false});
        await polling;
        expect(remote.now?['title'], 'Song 2');
        expect(remote.open, isTrue);
        expect(mac.sent.map((c) => c['op']), ['play_paths']);
        await remote.cmd('previous');
        expect(mac.sent.last['op'], 'previous');
      },
    );

    test(
      'ordered taps bypass an older state request and ignore its reply',
      () async {
        expect(await remote.handOver(), isNull);
        final lateReply = Completer<Map<String, Object?>>();
        mac.read = () => lateReply.future;
        final polling = remote.refresh();
        final sentFirst = Completer<void>();
        final allowNext = Completer<void>();
        mac.write = (c) async {
          if (c['op'] == 'next') {
            sentFirst.complete();
            await allowNext.future;
          }
        };
        final first = remote.cmd('next');
        final second = remote.cmd('previous');
        await sentFirst.future;
        expect(mac.sent.map((c) => c['op']), ['play_paths', 'next']);
        mac.read = null;
        mac.now = {'title': 'Current on the Mac', 'i': 0};
        allowNext.complete();
        await Future.wait([first, second]);
        lateReply.complete({
          'open': true,
          'now': {'title': 'Stale'},
        });
        await polling;
        expect(mac.sent.map((c) => c['op']), [
          'play_paths',
          'next',
          'previous',
        ]);
        expect(remote.now?['title'], 'Current on the Mac');
      },
    );

    test(
      'a different paired Mac with the same name cannot receive a skip',
      () async {
        expect(await remote.handOver(), isNull);
        mac.uid = 'other';
        await remote.cmd('next');
        expect(mac.sent.map((c) => c['op']), ['play_paths']);
        remote.dispose();
        remote = newRemote();
        mac.now = {'i': 0, 'playing': true};
        await remote.resume();
        expect(remote.active, isFalse);
        mac.uid = 'studio';
        await remote.resume();
        expect(remote.active, isTrue);
      },
    );

    test('5.1: after a restart the phone takes it back in hand', () async {
      expect(await remote.handOver(), isNull);
      await prefs.flush();
      remote.dispose();
      // The app restarts: a new remote, the same prefs on disk.
      prefs = Prefs(dir.path);
      await prefs.load();
      remote = newRemote();
      mac.now = {'title': 'Song 2', 'pos': 5000, 'playing': true, 'i': 1};
      await remote.resume();
      expect(remote.on, 'Studio Mac');
      await remote.cmd('toggle');
      expect(mac.sent.last['op'], 'toggle');
      await remote.bringBack();
      await p.settled;
      expect(p.queue.currentIndex, 2, reason: 'started from song 1, then 1 on');
      expect(prefs[ComputerRemote.key], isNull);
    });

    group('back to this phone when the computer is gone', () {
      late List<String> said;
      setUp(() {
        said = [];
        p.messages.listen(said.add);
      });

      test('no link: plays here from the last second heard of', () async {
        expect(await remote.handOver(), isNull);
        mac.now = {'path': track(2).path, 'i': 1, 'playing': true, 'pos': 9000};
        await remote.refresh();
        await remote.linkChanged();
        linkUp = false;
        await remote.bringBack();
        await p.settled;
        expect(remote.active, false);
        expect(p.playing, true);
        expect(p.queue.currentIndex, 2);
        expect(p.backend.position, const Duration(seconds: 9));
        expect(prefs[ComputerRemote.key], isNull);
        expect(mac.sent.map((e) => e['op']), isNot(contains('stop')));
        expect(said.single, contains('may still be playing there'));
      });

      test('paused there stays paused here', () async {
        p.pause();
        await p.settled;
        expect(await remote.handOver(), isNull);
        linkUp = false;
        await remote.bringBack();
        await p.settled;
        expect(remote.active, false);
        expect(p.playing, false);
        expect(p.livePosition, const Duration(seconds: 30));
      });

      test('its page closed: plays here and still says stop', () async {
        expect(await remote.handOver(), isNull);
        await p.settled;
        mac.open = false;
        await remote.bringBack();
        await p.settled;
        expect(remote.active, false);
        expect(p.playing, true);
        expect(mac.sent.last, {'op': 'stop'});
        expect(said, isEmpty);
      });

      test('nothing heard since a restart: only lets go of it', () async {
        expect(await remote.handOver(), isNull);
        await prefs.flush();
        remote.dispose();
        remote = newRemote();
        linkUp = false;
        await remote.resume();
        expect(remote.active, true);
        await remote.bringBack();
        await p.settled;
        expect(remote.active, false);
        expect(p.playing, false);
      });
    });

    test(
      'cold unlock restores the output while discovery is still offline',
      () async {
        expect(await remote.handOver(), isNull);
        await prefs.flush();
        remote.dispose();
        remote = newRemote();
        linkUp = false;
        await remote.resume();
        expect(remote.on, 'Studio Mac');
        expect(remote.reconnecting, isTrue);
        await remote.cmd('next');
        expect(mac.sent.map((e) => e['op']), ['play_paths']);
        linkUp = true;
        expect(remote.hasConfirmedLink, isFalse);
        mac.now = {'i': 1, 'title': 'Advanced while locked', 'pos': 12300};
        await remote.linkChanged();
        expect(remote.now?['title'], 'Advanced while locked');
        expect(remote.reconnecting, isFalse);
        expect(mac.sent.map((e) => e['op']), ['play_paths']);
      },
    );

    group('after a restart, before the computer has answered', () {
      late List<String> said;
      Future<void> restarted() async {
        expect(await remote.handOver(), isNull);
        await p.settled;
        await prefs.flush();
        remote.dispose();
        remote = newRemote();
        p.computer = remote;
        said = [];
        p.messages.listen(said.add);
      }

      test('the phone shows the song it kept', () async {
        await restarted();
        linkUp = false;
        await remote.resume();
        expect(remote.active, true);
        expect(PlayerTransport(p).title, 'Song 1');
        expect(PlayerTransport(p).artist, 'Björk');
      });

      test('the covers of what the computer plays are found', () async {
        final backend = p.backend as FakeBackend;
        final rows = p.queue.entries;
        String cover(int i) => '/covers/$i.jpg';
        for (var i = 0; i < 3; i++) {
          backend.hidden[rows[i].src] = cover(i);
        }
        await restarted();
        linkUp = false;
        await remote.resume();
        await pumpEventQueue();
        final at = p.queue.currentIndex;
        expect(PlayerTransport(p).art, cover(at), reason: 'before it answers');
        linkUp = true;
        mac.now = {
          'i': 1,
          'path': rows[at + 1].path,
          'title': rows[at + 1].title,
          'playing': true,
        };
        var told = 0;
        await remote.refresh();
        remote.addListener(() => told++);
        await pumpEventQueue();
        expect(PlayerTransport(p).title, rows[at + 1].title);
        expect(PlayerTransport(p).art, cover(at + 1));
        expect(told, lessThan(3));
      });

      for (final open in [true, false]) {
        test('nothing plays there (page open: $open): let go in seconds, not '
            'after the grace of a link in use', () async {
          await restarted();
          mac
            ..open = open
            ..now = null;
          await remote.resume();
          expect(remote.active, true);
          clock = clock.add(const Duration(seconds: 3));
          await remote.refresh();
          expect(remote.active, false);
          expect(prefs[ComputerRemote.key], isNull);
        });

        test('nothing plays there (page open: $open): play and a tapped song '
            'play here at once', () async {
          await restarted();
          mac
            ..open = open
            ..now = null;
          await remote.resume();
          PlayerTransport(p).toggle();
          await pumpEventQueue();
          await p.settled;
          expect(remote.active, false);
          expect(p.playing, true);
          expect(p.nowPlaying?.title, 'Song 1');
          expect(mac.sent.map((c) => c['op']), ['play_paths']);
          expect(said, isEmpty);
        });
      }

      test('no computer in reach: a tapped song plays here', () async {
        await restarted();
        linkUp = false;
        await remote.resume();
        await p.playTrack(track(2), context: [track(2), track(0)]);
        await p.settled;
        expect(remote.active, false);
        expect(p.playing, true);
        expect(p.nowPlaying?.title, 'Song 2');
        expect(p.queue.length, 2);
        expect(said.single, contains('playing here'));
      });

      test('no computer in reach: a row of the queue plays here', () async {
        await restarted();
        linkUp = false;
        await remote.resume();
        await p.selectQueueRow(2);
        await p.settled;
        expect(p.playing, true);
        expect(p.nowPlaying?.title, 'Song 2');
      });

      test('the computer answers with an error: play plays here', () async {
        await restarted();
        mac.read = () async => throw const SocketException('no reply');
        await remote.resume();
        await remote.cmd('toggle');
        await p.settled;
        expect(remote.active, false);
        expect(p.playing, true);
      });

      test('it still plays there: a tapped song goes there', () async {
        await restarted();
        mac.now = {'title': 'Song 1', 'playing': true, 'i': 0};
        await remote.resume();
        await p.playTrack(track(2), context: [track(2)]);
        await p.settled;
        expect(remote.active, true);
        expect(p.playing, false);
        expect(mac.sent.last['paths'], ['/m/2.mp3']);
      });
    });

    test('5.1: one the computer no longer plays is forgotten', () async {
      expect(await remote.handOver(), isNull);
      remote.dispose();
      remote = newRemote();
      // It plays something else there now.
      mac.now = {'title': 'Other', 'pos': 0, 'playing': true, 'i': null};
      await remote.resume();
      expect(remote.active, false);
      expect(prefs[ComputerRemote.key], isNull);
    });
  });

  testWidgets('phone and Mac transport on Now Playing and the mini-player', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('mai_an_cc');
    addTearDown(() => dir.deleteSync(recursive: true));
    late PlayerController p;
    final mac = FakeComputer();
    late ComputerRemote remote;
    await tester.runAsync(() async {
      p = PlayerController(
        backend: FakeBackend(),
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      final all = [track(0), track(1), track(2)];
      await p.playTrack(all[0], context: all);
      await p.settled;
      remote = ComputerRemote(
        p,
        link: mac.link,
        every: const Duration(hours: 1),
      );
      p
        ..computer = remote
        ..playPlaces = (() => playPlacesFor(
          [dev('a', 'Studio Mac', DeviceRole.companion)],
          connected: 'a',
          open: remote.open,
        ))
        ..refreshPlaces = remote.refresh
        ..playOn = (x) async {
          if (!x.here) return remote.handOver();
          await remote.bringBack();
          return null;
        };
    });
    await tester.binding.setSurfaceSize(const Size(400, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: MiniPlayer(player: p)),
        ),
      ),
    );
    await tester.tap(find.text('Song 0'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(NowPlaying), findsOneWidget);
    expect(find.textContaining('Playing on'), findsNothing);

    // Plays on → Studio Mac.
    await tester.tap(find.byIcon(Icons.smartphone_rounded));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    // One line each: where it plays, and what a tap does.
    expect(find.text('Playing now'), findsOneWidget);
    expect(find.text('Play here'), findsOneWidget);
    await tester.tap(find.text('Studio Mac'));
    await tester.runAsync(() async {
      for (var k = 0; k < 20 && !remote.active; k++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(mac.sent.single['op'], 'play_paths');
    expect(find.byIcon(Icons.computer_rounded), findsWidgets);
    expect(find.byIcon(Icons.smartphone_rounded), findsNothing);
    expect(find.text('Playing on Studio Mac'), findsOneWidget);

    Future<void> settleCommand() async {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }

    mac.now = {
      'path': '/m/1.mp3',
      'title': 'Song 1',
      'artist': 'Björk',
      'album': 'Post',
      'pos': 65000,
      'dur': 300000,
      'playing': true,
      'format': 'FLAC',
      'label': 'AAC 192',
      'i': 1,
    };
    // Its page carries out what the phone asks.
    mac.write = (cmd) async {
      final n = mac.now!;
      if (cmd['op'] == 'toggle') {
        mac.now = {...n, 'playing': n['playing'] != true};
      }
    };
    await tester.tap(find.byIcon(Icons.skip_next_rounded).last);
    await settleCommand();
    expect(mac.sent.last['op'], 'next');
    // One set of controls (5.3 H1): the main ones drive the computer.
    expect(find.text('Song 1'), findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(find.byTooltip('Pause on Studio Mac'), findsNothing);
    // What the computer is sent, not what this phone's own file is.
    expect(find.textContaining('AAC 192'), findsOneWidget);

    // Two taps on the right side of the cover: 10 seconds on.
    final art = tester.getCenter(find.byIcon(Icons.album_rounded));
    await tester.tapAt(art + const Offset(110, 0));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(art + const Offset(110, 0));
    await settleCommand();
    expect(mac.sent.last['op'], 'seek');
    // From where the song is now, not from the last report.
    expect(mac.sent.last['ms'], inInclusiveRange(75000, 76500));
    await tester.flingFrom(art, const Offset(150, 0), 850);
    await settleCommand();
    expect(mac.sent.last['op'], 'previous');
    await tester.tap(find.byTooltip('Pause'));
    await settleCommand();
    expect(mac.sent.last['op'], 'toggle');
    await tester.pump(const Duration(milliseconds: 700));
    expect(p.playing, isFalse);
    expect(p.queue.currentIndex, 0);

    await tester.tap(find.byKey(const ValueKey('close player')));
    await tester.pumpAndSettle();
    expect(find.text('Song 1'), findsOneWidget);
    expect(find.byTooltip('Play'), findsOneWidget);
    // No Previous or Next here, and no swipe: a held Pause changes the song.
    expect(find.byTooltip('Previous'), findsNothing);
    expect(find.byTooltip('Next'), findsNothing);
    final before = mac.sent.length;
    await tester.fling(find.text('Song 1'), const Offset(-100, 0), 850);
    await settleCommand();
    expect(mac.sent, hasLength(before));
    await tester.tap(find.byTooltip('Play'));
    await settleCommand();
    expect(mac.sent.last['op'], 'toggle');
    expect(p.playing, isFalse);
    expect(p.queue.currentIndex, 0);
    await tester.tap(find.text('Song 1'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Pause'));
    await settleCommand();
    expect(mac.sent.last['op'], 'toggle');

    mac.read = () async => throw const SocketException('offline');
    await tester.runAsync(remote.refresh);
    await tester.pumpAndSettle();
    expect(find.text('Reconnecting to Studio Mac'), findsOneWidget);
    mac.read = null;
    await tester.runAsync(remote.refresh);
    await tester.pumpAndSettle();

    // Pause held and pushed goes through the queue on the computer too.
    await tester.tap(find.byKey(const ValueKey('close player')));
    await tester.pumpAndSettle();
    final hold = await tester.startGesture(
      tester.getCenter(find.byType(LeverButton)),
    );
    await tester.pump(const Duration(milliseconds: 230));
    await hold.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(find.text('Song 2'), findsOneWidget);
    final sent = mac.sent.length;
    await hold.moveBy(const Offset(-30, 0));
    await hold.moveBy(const Offset(-30, 0));
    await tester.pump();
    await hold.up();
    await settleCommand();
    expect(mac.sent, hasLength(sent), reason: 'back on the same song');
    await tester.tap(find.text('Song 1'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Queue'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 song · 5 min'), findsOneWidget);
    mac.now = {
      ...mac.now!,
      'path': '/m/2.mp3',
      'title': 'Song 2',
      'i': 0,
      'pos': 0,
    };
    await tester.runAsync(() async {
      await tester.tap(find.text('Song 2'));
      await p.store.flush();
    });
    await settleCommand();
    expect(mac.sent.last['op'], 'play_paths');
    expect(mac.sent.last['paths'], ['/m/2.mp3']);
    expect(p.backend.currentIndex, 0);
    expect(p.playing, isFalse);
    await tester.tap(find.bySemanticsLabel('Close the queue'));
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      // The "Playing on" line opens Plays on; This phone takes it back.
      await tester.tap(find.text('Playing on Studio Mac'));
      await Future<void>.delayed(Duration.zero);
      await tester.pumpAndSettle();
      await tester.tap(find.text('This phone'));
      await Future<void>.delayed(Duration.zero);
    });
    // The native queue is loaded and checked before sending stop.
    for (var i = 0; i < 30 && mac.sent.last['op'] != 'stop'; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      // Not until it settles: Plays on breathes while the music moves.
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pumpAndSettle();
    expect(p.movingTo.value, isNull);
    expect(find.byIcon(Icons.smartphone_rounded), findsOneWidget);
    expect(mac.sent.last, {'op': 'stop'});
    expect(find.textContaining('Playing on'), findsNothing);
    await tester.tap(find.byIcon(Icons.skip_previous_rounded));
    await settleCommand();
    expect(p.queue.currentIndex, 1);
    expect(mac.sent.last, {'op': 'stop'});
    await tester.runAsync(() async {
      remote.dispose();
      await p.flush();
    });
    p.dispose();
  });
}
