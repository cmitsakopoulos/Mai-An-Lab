import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRecord, DeviceRole;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/sync/companion_client.dart';

import 'fake_backend.dart';

/// The computer's page player, as `/api/v1/player` answers.
class FakeComputer {
  bool open = true;
  Map<String, Object?>? now;
  String? refuse;
  final sent = <Map<String, Object?>>[];

  ComputerPlayerLink link() => (
    name: 'Studio Mac',
    state: () async => {'open': open, 'now': now},
    send: (cmd) async {
      if (refuse case final r?) throw ComputerPlayerRefused(r);
      sent.add(cmd);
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
      expect(remote.active, false, reason: 'gone past the grace');
      expect(
        prefs[ComputerRemote.key],
        isNotNull,
        reason: 'kept for when the link is back',
      );
    });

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

  testWidgets('the card: what plays there, its controls, back here', (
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
      final all = [track(0), track(1)];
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
    await tester.pumpWidget(MaterialApp(home: NowPlaying(player: p)));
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

    await tester.tap(find.byTooltip('Pause on Studio Mac'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(mac.sent.last, {'op': 'toggle'});

    await tester.tap(find.byTooltip('Back to this phone'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(mac.sent.last, {'op': 'stop'});
    expect(find.textContaining('Playing on'), findsNothing);
    expect(find.text('PHONE'), findsOneWidget);
    await tester.runAsync(() async {
      remote.dispose();
      await p.flush();
    });
    p.dispose();
  });
}
