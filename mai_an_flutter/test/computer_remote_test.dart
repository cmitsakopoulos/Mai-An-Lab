import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRecord, DeviceRole;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/sync/companion_client.dart';

import 'fake_backend.dart';

/// The computer's page player, as `/api/v1/player` answers.
class FakeComputer {
  bool open = true;
  Map<String, Object?>? now;
  String? refuse;
  final sent = <Map<String, Object?>>[];

  String uid = 'studio';
  Future<Map<String, Object?>> Function()? read;
  Future<void> Function(Map<String, Object?>)? write;

  ComputerPlayerLink link() => (
    uid: uid,
    name: 'Studio Mac',
    state: read ?? () async => {'open': open, 'now': now},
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
        backend: FakeBackend(),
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
        expect(mac.sent.last, {'op': 'next'});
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
      expect(mac.sent.last, {'op': 'next'});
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
      expect(mac.sent.last, {'op': 'toggle'});
      await remote.bringBack();
      await p.settled;
      expect(p.queue.currentIndex, 2, reason: 'started from song 1, then 1 on');
      expect(prefs[ComputerRemote.key], isNull);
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
        mac.now = {'i': 1, 'title': 'Advanced while locked', 'pos': 12300};
        await remote.linkChanged();
        expect(remote.now?['title'], 'Advanced while locked');
        expect(remote.reconnecting, isFalse);
        expect(mac.sent.map((e) => e['op']), ['play_paths']);
      },
    );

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
    expect(find.text('PHONE'), findsOneWidget);
    expect(find.textContaining('Playing on'), findsNothing);

    // Plays on → Studio Mac.
    await tester.tap(find.byIcon(Icons.speaker_group_outlined));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Studio Mac'));
    await tester.runAsync(() async {
      for (var k = 0; k < 20 && !remote.active; k++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(mac.sent.single['op'], 'play_paths');
    expect(find.text('Playing on Studio Mac'), findsOneWidget);
    expect(find.text('COMPUTER'), findsOneWidget);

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
      'i': 1,
    };
    await tester.tap(find.byIcon(Icons.skip_next_rounded).last);
    await settleCommand();
    expect(mac.sent.last, {'op': 'next'});
    // One set of controls (5.3 H1): the main ones drive the computer.
    expect(find.text('Song 1'), findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.byTooltip('Pause on Studio Mac'), findsNothing);

    await tester.tap(find.byIcon(Icons.forward_10_rounded));
    await settleCommand();
    expect(mac.sent.last, {'op': 'seek', 'ms': 75000});
    final art = tester.getCenter(find.byIcon(Icons.album_rounded));
    await tester.flingFrom(art, const Offset(150, 0), 850);
    await settleCommand();
    expect(mac.sent.last, {'op': 'previous'});
    await tester.tapAt(art);
    await settleCommand();
    expect(mac.sent.last, {'op': 'toggle'});
    await tester.pump(const Duration(milliseconds: 700));
    expect(p.playing, isFalse);
    expect(p.queue.currentIndex, 0);

    await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Song 1'), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.skip_previous_rounded));
    await settleCommand();
    expect(mac.sent.last, {'op': 'previous'});
    await tester.fling(find.text('Song 1'), const Offset(-100, 0), 850);
    await settleCommand();
    expect(mac.sent.last, {'op': 'next'});
    await tester.tap(find.byIcon(Icons.pause_rounded));
    await settleCommand();
    expect(mac.sent.last, {'op': 'toggle'});
    expect(p.playing, isFalse);
    expect(p.queue.currentIndex, 0);
    await tester.tap(find.text('Song 1'));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.pause_rounded));
    await settleCommand();
    expect(mac.sent.last, {'op': 'toggle'});

    mac.read = () async => throw const SocketException('offline');
    await tester.runAsync(remote.refresh);
    await tester.pumpAndSettle();
    expect(find.text('Reconnecting to Studio Mac'), findsOneWidget);
    mac.read = null;
    await tester.runAsync(remote.refresh);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Playback Queue'));
    await tester.pumpAndSettle();
    expect(find.text('1 track remaining'), findsOneWidget);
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
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      final stopped = Completer<void>();
      mac.write = (cmd) async {
        if (cmd['op'] == 'stop') stopped.complete();
      };
      // The "Playing on" line opens Plays on; This phone takes it back.
      await tester.tap(find.text('Playing on Studio Mac'));
      await Future<void>.delayed(Duration.zero);
      await tester.pumpAndSettle();
      await tester.tap(find.text('This phone'));
      await stopped.future.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(mac.sent.last, {'op': 'stop'});
    expect(find.textContaining('Playing on'), findsNothing);
    expect(find.text('PHONE'), findsOneWidget);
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
