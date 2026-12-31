// 5.3: a Companion reaches the household's server from anywhere. Without the
// internet: what Peers does with a link. With MAIAN_P2P_TEST=1: the link
// itself, between computers that never met on one network.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/os/os.dart';
import '../src/peers.dart';
import '../src/server.dart';

final lib =
    '${Directory.current.parent.path}/maian_p2p/target/release/'
    '${HostOs.current.sharedLib('maian_p2p')}';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('peer_link'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<CompanionServer> computer(
    String name, {
    DeviceRole role = DeviceRole.companion,
    bool p2p = false,
  }) async {
    final home = MaiAnHome('${tmp.path}/$name');
    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/$name-in')
      ..set('role', role.name)
      ..set('p2p_port', 0);
    final s = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      pin: '1111',
      deviceName: name,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      p2p: p2p,
      p2pLibraries: [lib],
    )..notifier = (_, _) {};
    await s.start();
    addTearDown(s.stop);
    return s;
  }

  String uidOf(CompanionServer s) => s.home.sync.deviceUid;

  /// Nobody answers at the server's address, as from another country.
  void outOfReach(Peer p) => p
    ..host = '127.0.0.1'
    ..port = 1;

  group('without the internet:', () {
    late CompanionServer server, laptop;
    late Peer toServer;
    var opened = 0;
    var linkUp = true;

    setUp(() async {
      opened = 0;
      linkUp = true;
      server = await computer('server', role: DeviceRole.server);
      laptop = await computer('laptop');
      toServer = await laptop.peers.add('127.0.0.1:${server.port}', '1111');
      await laptop.peers.syncOne(toServer);
      // Its other addresses don't answer either.
      laptop.home.catalogue.db.execute("UPDATE devices SET addrs = '[]'");
      laptop.peers.linkTo = (uid, _) async {
        expect(uid, uidOf(server));
        opened++;
        return linkUp ? server.port : null;
      };
    });

    test('at home the link is not opened', () async {
      expect(await laptop.peers.syncOne(toServer), isNotNull);
      expect(opened, 0);
      expect(toServer.toPage(), isNot(contains('away')));
    });

    test('away it syncs over the link, and home again straight', () async {
      final port = toServer.port;
      outOfReach(toServer);
      expect(await laptop.peers.syncOne(toServer), isNotNull);
      expect(toServer.via, server.port);
      expect(toServer.toPage()['away'], true);
      expect(toServer.toPage()['error'], isNull);
      // The local port is no address: it isn't kept.
      expect(toServer.toJson()['port'], 1);
      toServer.port = port;
      expect(await laptop.peers.syncOne(toServer), isNotNull);
      expect(toServer.via, isNull);
      expect(toServer.at, ('127.0.0.1', port));
    });

    test('out of reach both ways says so', () async {
      outOfReach(toServer);
      linkUp = false;
      expect(await laptop.peers.syncOne(toServer), isNull);
      expect(toServer.via, isNull);
      expect(toServer.lastError, contains('Not reachable'));
    });

    test('a song goes on when it leaves home between two rounds', () async {
      final bytes = List.generate(5000, (i) => i % 251);
      final music = Directory('${tmp.path}/music')..createSync();
      File('${music.path}/a.flac').writeAsBytesSync(bytes);
      final id = server.locations.add(music.path, scanNow: false);
      final sha = sha256.convert(bytes).toString();
      server.home.catalogue.addFile(
        id,
        'a.flac',
        facts: FileFacts(codec: 'flac', size: bytes.length),
      );
      server.home.catalogue.db.execute('UPDATE files SET sha256 = ?', [sha]);
      Future<List<int>> part() async => (await laptop.peers.fetchRange(
        toServer,
        sha: sha,
        start: 10,
        end: 99,
      )).bytes;
      expect(await part(), bytes.sublist(10, 100));
      outOfReach(toServer);
      expect(await Future.wait([part(), part(), part()]), [
        for (var i = 0; i < 3; i++) bytes.sublist(10, 100),
      ]);
      expect(opened, 1, reason: 'looked for once, for all three');
    });

    test('the server shows a laptop that is away as connected', () async {
      final back = server.peers.byUid(uidOf(laptop))!;
      back
        ..lastError = 'Not reachable at 10.0.0.4:8945'
        ..heard = null;
      expect(back.toPage()['error'], isNotNull);
      outOfReach(toServer);
      await laptop.peers.syncOne(toServer);
      expect(back.toPage()['error'], isNull);
      expect(back.toPage()['away'], true);
      back.heard = DateTime.now().subtract(const Duration(minutes: 10));
      expect(back.toPage()['error'], isNotNull);
    });
  });

  group(
    'the link itself:',
    () {
      /// [s]'s record as it says it, but at an address where nobody answers.
      Future<void> sayAway(CompanionServer s) async {
        for (var i = 0; i < 100 && s.remote.port == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await s.sayRecord(force: true);
        s.home.catalogue.db.execute(
          'UPDATE devices SET addrs = ? WHERE uid = ?',
          [
            jsonEncode(['127.0.0.1:1']),
            uidOf(s),
          ],
        );
      }

      test('a laptop abroad, paired only with a device that knows the server, '
          'is let in by itself, and cut off when forgotten', () async {
        final server = await computer(
          'server',
          role: DeviceRole.server,
          p2p: true,
        );
        final desk = await computer('desk', p2p: true);
        final laptop = await computer('laptop', p2p: true);
        for (final s in [server, desk, laptop]) {
          await sayAway(s);
        }
        final record = deviceRecord(server.home.catalogue, uidOf(server))!;
        expect(record.takesLinks, true);
        expect(record.linkKey, isNull);
        expect(
          deviceRecord(laptop.home.catalogue, uidOf(laptop))!.linkKey,
          laptop.peerLink.id,
        );
        // Nobody to let in yet.
        expect(server.remote.status(), isEmpty);

        await desk.peers.add('127.0.0.1:${server.port}', '1111');
        await laptop.peers.add('127.0.0.1:${desk.port}', '1111');
        Peer? found;
        for (var i = 0; i < 12 && found == null; i++) {
          for (final s in [laptop, desk]) {
            for (final p in s.peers.all) {
              if (p.name != 'laptop') await s.peers.syncOne(p);
            }
          }
          await server.remote.refreshGate();
          await laptop.joining.ask();
          found = laptop.peers.byUid(uidOf(server));
        }
        expect(found, isNotNull, reason: 'never let in');
        expect(found!.via, isNotNull);
        expect(await laptop.peers.syncOne(found), isNotNull);
        expect(found.lastError, isNull);
        expect(server.peers.byUid(uidOf(laptop))?.heardNow ?? true, true);
        // The phone's place in the status stays free.
        expect(server.remote.status()['connected'], false);
        expect(server.remote.status()['beside'], hasLength(1));

        // Forgotten at the server: the link is refused, not only the key.
        server.keys.removeUid(uidOf(laptop));
        await server.remote.refreshGate();
        expect(await laptop.peers.syncOne(found), isNull);
        expect(server.remote.status()['beside'] ?? const [], isEmpty);
      }, timeout: const Timeout(Duration(minutes: 3)));
    },
    skip: Platform.environment['MAIAN_P2P_TEST'] != '1'
        ? 'set MAIAN_P2P_TEST=1 (needs the internet)'
        : !File(lib).existsSync()
        ? 'build maian_p2p first'
        : false,
  );
}
