// What a phone holds by a rule (5.3): the songs of a drive and of playlists,
// on a real library; and the sheets and the computer's request that keep a
// playlist somewhere. With SHOT and FONTS set it leaves pictures.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, KeepFrom, KeepRule;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/playlist_places.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/keep_rpc.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late FakeMac mac;
  late AppSyncHost host;
  late CompanionSyncManager m;
  final nav = GlobalKey<NavigatorState>(), shot = GlobalKey();

  /// Songs a and b on One Touch, c on the computer's own disk; the playlist
  /// Morning has a and c.
  Future<void> build() async {
    dir = Directory.systemTemp.createTempSync('playlist_places');
    NotificationBridge.instance = RecordingBridge();
    repo = await LibraryRepository.open('${dir.path}/l.db', writable: true);
    await repo.debugExecute([
      (
        "INSERT INTO devices (uid, name, kind, created) "
            "VALUES ('pc', 'OptiPlex', 'linux', 1)",
        const [],
      ),
      (
        'INSERT INTO locations (uid, kind, name, root, online, device) VALUES '
            "('one', 'drive', 'One Touch', '/mnt/one', 1, 'pc'), "
            "('own', 'folder', 'Music', '/home/x/Music', 1, 'pc')",
        const [],
      ),
      for (final (uid, loc) in [('a', 'one'), ('b', 'one'), ('c', 'own')]) ...[
        (
          'INSERT INTO songs (uid, title, duration, created, updated) '
              "VALUES ('$uid', 'Song $uid', 200, 1000, 1000)",
          const [],
        ),
        (
          'INSERT INTO files (song_id, location_id, path, codec, size, '
              'duration, added) SELECT s.id, l.id, '
              "'/x/$uid.flac', 'flac', 30000000, 200, 2000 "
              "FROM songs s, locations l WHERE s.uid = '$uid' "
              "AND l.uid = '$loc'",
          const [],
        ),
      ],
      (
        "INSERT INTO playlists (uid, name, created) VALUES "
            "('pl', 'Morning', 1000), ('none', 'Empty', 1000)",
        const [],
      ),
      for (final (i, uid) in ['a', 'c'].indexed)
        (
          'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
              "SELECT 'e$uid', p.id, s.id, $i FROM playlists p, songs s "
              "WHERE p.uid = 'pl' AND s.uid = '$uid'",
          const [],
        ),
    ]);
    mac = FakeMac()
      ..name = 'OptiPlex'
      ..drives = (b) => b['do'] == 'rule'
          ? {
              'rule': {
                'from': 'chosen',
                'format': 'original',
                'playlists': b['playlists'],
              },
            }
          : {'songs': 2, 'have': 0, 'bytes': 60000000, 'free': 870000000000};
    host = AppSyncHost(
      prefs: Prefs(dir.path),
      navigator: nav,
      onSnack: (text, {icon, color}) {},
      library: LibraryController(() => throw UnimplementedError()),
    );
    for (final (k, v) in [
      ('companion_sync_enabled', true),
      ('companion_paired_token', 'tok'),
      ('companion_paired_host', mac.host),
      ('companion_paired_port', mac.port),
      ('companion_paired_name', mac.name),
      (
        'companion_places',
        jsonEncode({
          'name': mac.name,
          'places': [
            for (final (key, name) in [('own', null), ('one', 'One Touch')])
              {
                'name': ?name,
                'key': key,
                'locs': [key],
                'here': true,
                'songs': 2,
                'bytes': 60000000,
                'drive': name != null,
                'free': 870000000000,
                'total': 931000000000,
                'rule': key == 'own'
                    ? {'from': 'all', 'format': 'opus_192k'}
                    : {'from': 'chosen', 'format': 'original'},
              },
          ],
        }),
      ),
    ]) {
      await host.savePref(k, v);
    }
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => const [],
      deviceName: () async => 'Pixel 8',
    );
    m.librarySync = LibrarySyncer(
      repository: () => repo,
      deviceName: () async => 'Pixel 8',
    );
  }

  Future<void> done() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  }

  const one = (of: 'loc:one', name: 'One Touch', folders: ['one']);

  test('a phone holds the songs of a drive, and of its playlists', () async {
    await build();
    Future<Set<String>> held() async => {...await m.keptSongs(repo)};
    await m.keepHere.mark(['c'], on: true);
    expect(await held(), {'c'});
    await m.setKeepFrom(
      KeepFrom.same,
      drive: one,
      format: FormatProfile.opus160,
    );
    expect(await held(), {'a', 'b', 'c'});
    expect(m.keepHere.rule.format, FormatProfile.opus160);
    // They come back if Free up space took them, so it leaves them.
    expect(m.held, {'a', 'b', 'c'});
    // What is asked for is what the songs take here, and only the missing.
    final look = await m.lookAt(
      const KeepRule(
        from: KeepFrom.same,
        of: 'loc:one',
        format: FormatProfile.opus192,
      ),
      folders: ['one'],
    );
    expect(look!.coming, 2);
    expect(look.comes['opus_192k'], closeTo(2 * 200 * 192 * 125, 10));
    expect(
      await repo.fillWanted(
        m.keepHere.mode.name,
        await m.keptSongs(repo),
        marked: ['c'],
        target: 'opus_160k',
      ),
      isNotEmpty,
    );

    // Back to those chosen: nothing of the drive is asked for any more.
    await m.setKeepFrom(KeepFrom.chosen);
    expect(await held(), {'c'});

    // A playlist as it is now: a song added to it comes too.
    await m.keepPlaylists({'pl'});
    expect(await held(), {'a', 'c'});
    await repo.debugExecute([
      (
        'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
            "SELECT 'eb', p.id, s.id, 2 FROM playlists p, songs s "
            "WHERE p.uid = 'pl' AND s.uid = 'b'",
        const [],
      ),
    ]);
    expect(await held(), {'a', 'b', 'c'});
    // Removed from the phone, it would only come back: that is said.
    expect(m.comesByItself('b'), contains('playlist kept on this phone'));
    expect(m.comesByItself('c'), isNull, reason: 'only downloaded');
    // Following a drive leaves the playlists as they were.
    await m.setKeepFrom(KeepFrom.same, drive: one);
    expect(m.keepHere.rule.playlists, {'pl'});
    await m.stop();
    await done();
  });

  test('the computer keeps a playlist on the phone', () async {
    await build();
    final now = await keepPlaylistRpc(m, {});
    expect((now['rule']! as Map)['playlists'], isNull);
    expect(now['formats'], contains('opus_192k'));
    await keepPlaylistRpc(m, {'uid': 'pl', 'on': true});
    expect(m.keepHere.rule.playlists, {'pl'});
    await keepPlaylistRpc(m, {'uid': 'pl', 'on': false});
    expect(m.keepHere.rule.playlists, isEmpty);
    // Checked first: nothing is marked by that.
    const once = {'what': 'list:pl', 'format': 'opus_192k'};
    final c = await keepPlaylistRpc(m, {...once, 'check': true});
    expect(c['songs'], 2);
    expect(c['have'], 0);
    expect(m.keepHere.keep, isEmpty);
    expect(await keepPlaylistRpc(m, once), {'songs': 2});
    expect(m.keepHere.keep, {'a', 'c'});
    await expectLater(
      keepPlaylistRpc(m, {'uid': 'gone', 'on': true}),
      throwsA(isA<RpcException>()),
    );
    await expectLater(
      keepPlaylistRpc(m, {'what': 'list:pl', 'format': 'tape'}),
      throwsA(isA<RpcException>()),
    );
    await m.stop();
    await done();
  });

  testWidgets('a playlist is kept or copied where its menu says', (t) async {
    await t.runAsync(build);
    await t.runAsync(() async {
      final at = Platform.environment['FONTS'];
      if (at == null) return;
      for (final (family, files) in [
        ('Roboto', ['Roboto-Regular.ttf', 'Roboto-Bold.ttf']),
        ('MaterialIcons', ['MaterialIcons-Regular.otf']),
      ]) {
        final l = FontLoader(family);
        for (final f in files) {
          final b = File('$at/$f').readAsBytesSync();
          l.addFont(Future.value(ByteData.sublistView(b)));
        }
        await l.load();
      }
    });
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(412, 915);
    addTearDown(t.view.reset);
    late BuildContext page;
    await t.pumpWidget(
      RepaintBoundary(
        key: shot,
        child: MaterialApp(
          navigatorKey: nav,
          debugShowCheckedModeBanner: false,
          theme: Tokens.theme(),
          home: Scaffold(
            body: Builder(
              builder: (c) {
                page = c;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      ),
    );
    await m.handleDiscoveredServer({'ip': mac.host, 'port': mac.port});
    await t.pumpAndSettle();
    final id = (await t.runAsync(
      m.keepablePlaylists,
    ))!.singleWhere((l) => l.uid == 'pl').id;
    final row = PlaylistRow(
      id: id,
      name: 'Morning',
      created: 1000,
      color: null,
      trackCount: 2,
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await t.pump(const Duration(milliseconds: 200));
      }
    }

    Future<void> save(String name) async {
      final out = Platform.environment['SHOT'];
      if (out == null) return;
      await t.runAsync(() async {
        final o = shot.currentContext!.findRenderObject()!;
        final img = await (o as RenderRepaintBoundary).toImage(pixelRatio: 2);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    keepPlaylistOn(page, m, row).ignore();
    await settle();
    expect(find.text('Keep “Morning” on'), findsOneWidget);
    expect(find.text('This phone'), findsOneWidget);
    expect(find.text('Every song is kept there'), findsOneWidget);
    await t.tap(find.text('One Touch'));
    await settle();
    expect(mac.driveAsks.single, {
      'do': 'rule',
      'key': 'one',
      'playlists': ['pl'],
    });
    await t.tap(find.text('This phone'));
    await settle();
    expect(m.keepHere.rule.playlists, {'pl'});
    await save('pl_keep');
    Navigator.of(page).pop();
    await settle();

    copyPlaylistTo(page, m, row).ignore();
    await settle();
    await t.tap(find.text('One Touch'));
    await settle();
    expect(find.textContaining('2 songs, about 60 MB'), findsOneWidget);
    await save('pl_copy');
    await t.tap(find.text('Copy'));
    await settle();
    expect(mac.driveAsks.last, {
      'do': 'once',
      'key': 'one',
      'what': 'list:pl',
      'format': 'original',
    });
    expect(find.text('Copy'), findsNothing);
    expect(t.takeException(), isNull);
    await m.stop();
    await t.pump(const Duration(seconds: 20));
    await t.runAsync(done);
  });
}
