// A phone with nothing on it, paired with a computer that has a library:
// the library arrives, one button downloads it, and the first download asks
// once in which quality. Then an album at a time.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, StreamFailed;
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/browse_view.dart' show ViewBar;
import 'package:mai_an_lab/library/coming_ui.dart';
import 'package:mai_an_lab/library/grey_actions.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/settings/settings_search.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/coming.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/link_cost.dart';
import 'package:mai_an_lab/sync/keep_here.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'notice_log.dart';
import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

/// The real fill, with a computer that is always there and a streamer that
/// does what [answer] says.
class _Filling extends CompanionSyncManager {
  _Filling(LibraryRepository repo)
    : super(_Host(), listenerFactory: (f) => FakeListener(f, [])) {
    librarySync = LibrarySyncer(
      repository: () => repo,
      deviceName: () async => 'Pixel',
    );
  }
  bool up = true;
  @override
  bool get isConnected => up;
  @override
  Future<LinkCost?> refreshLinkCost() async => null;
  @override
  HeavyVerdict heavy({required bool automatic}) => HeavyVerdict.go;
}

class _Streamer implements SongStreamer {
  final asked = <String>[];
  Future<bool> Function(String uid) answer = (_) async => true;
  @override
  void Function(String uid, double part)? onFill;
  @override
  Future<String> Function()? receiveDir;
  @override
  Future<Set<String>> keep(
    Iterable<String> uids, {
    FormatProfile format = FormatProfile.original,
  }) async => const {};
  @override
  Future<bool> fill(
    String uid, {
    FormatProfile format = FormatProfile.original,
    bool again = false,
  }) {
    asked.add(uid);
    return answer(uid);
  }

  @override
  Future<String?> mendSwaps(Future<bool> Function(String path) listed) async =>
      null;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Sync extends CompanionSyncManager {
  _Sync() : super(_Host(), listenerFactory: (f) => FakeListener(f, []));
  @override
  KeepWhen get keepWhen => KeepWhen.now;
  @override
  Future<int> fillKeep() async => 0;
}

void main() {
  late NoticeLog notices;
  setUp(() => notices = NoticeLog.start());
  late Directory dir;
  late LibraryRepository repo;
  final key = GlobalKey();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('new_phone');
    repo = await LibraryRepository.open('${dir.path}/l.db', writable: true);
  });
  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  /// What a sync brings: two albums of lossless songs on the computer.
  Future<void> arrive() => repo.debugExecute([
    (
      "INSERT INTO devices (uid, name, kind, created) VALUES ('mac1', "
          "'Home server', 'mac', 1)",
      const [],
    ),
    (
      'INSERT INTO locations (uid, kind, name, root, online, device) VALUES '
          "('l-music', 'folder', 'Music', '/m', 1, 'mac1')",
      const [],
    ),
    (
      "INSERT INTO artists (uid, name, fold) VALUES ('a-1', 'Nina Alto', "
          "'nina alto')",
      const [],
    ),
    for (final (al, title) in [('al-1', 'First Light'), ('al-2', 'Low Tide')])
      (
        "INSERT INTO albums (uid, artist_id, title, fold) SELECT '$al', id, "
            "'$title', '${title.toLowerCase()}' FROM artists",
        const [],
      ),
    for (var i = 0; i < 12; i++) ...[
      (
        'INSERT INTO songs (uid, title, album_id, track_no, duration, created, '
            "updated) SELECT 'u$i', 'Song ${i + 1}', id, ${i % 6 + 1}, 200, "
            "50, 50 FROM albums WHERE uid = '${i < 6 ? 'al-1' : 'al-2'}'",
        const [],
      ),
      (
        'INSERT INTO song_artists (song_id, artist_id, role) SELECT s.id, '
            "a.id, 'main' FROM songs s, artists a WHERE s.uid = 'u$i'",
        const [],
      ),
      (
        'INSERT INTO files (song_id, location_id, path, codec, size, duration, '
            "origin, added) SELECT s.id, l.id, '/m/$i.flac', 'flac', 48000000, "
            "200, 'mirror', 50 FROM songs s, locations l "
            "WHERE s.uid = 'u$i' AND l.uid = 'l-music'",
        const [],
      ),
    ],
  ]);

  /// With SHOTS set, a picture of each step is left there.
  Future<void> shot(WidgetTester t, String name) async {
    final to = Platform.environment['SHOTS'];
    if (to == null) return;
    await t.runAsync(() async {
      final image =
          await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$to/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  test('the phone is full: the rest waits, and nothing failed', () async {
    await arrive();
    final sync = _Filling(repo), st = _Streamer();
    addTearDown(sync.dispose);
    sync.streamer = st;
    st.answer = (_) async => st.asked.length < 3
        ? true
        : throw const FileSystemException(
            'writeFrom failed',
            '/p',
            OSError('No space left on device', 28),
          );
    await sync.keepHere.mark([for (var i = 0; i < 12; i++) 'u$i'], on: true);
    expect(await sync.fillKeep(), 2);
    expect(st.asked, hasLength(3), reason: 'not one after another');
    expect(sync.coming.full, isTrue);
    expect(sync.coming.failed, isEmpty);
    expect(await sync.fillKeep(), 0);
    expect(st.asked, hasLength(3), reason: 'until there is room');
    st.answer = (_) async => true;
    await sync.resumeComing();
    await pumpEventQueue();
    expect(sync.coming.full, isFalse);
  });

  test('the link drops: the songs wait and none failed; one that is really '
      'gone does', () async {
    await arrive();
    final sync = _Filling(repo), st = _Streamer();
    addTearDown(sync.dispose);
    sync.streamer = st;
    await sync.keepHere.mark(['u0', 'u1', 'u2'], on: true);
    st.answer = (_) async => throw const StreamFailed(
      'Home server did not answer',
      cause: SocketException('reset'),
    );
    expect(await sync.fillKeep(), 0);
    expect(st.asked, hasLength(1));
    expect(sync.coming.failed, isEmpty);
    expect(sync.coming.running, isFalse);
    // Back: they come by themselves, but for the one that is gone.
    st.answer = (uid) async => uid == 'u1'
        ? throw const StreamFailed('Home server no longer has the file')
        : true;
    expect(await sync.fillKeep(), 2);
    expect(sync.coming.failed.keys, ['u1']);
  });

  testWidgets('empty, then the library arrives, then all of it is downloaded', (
    t,
  ) async {
    if (Platform.environment['FONTS'] case final fonts?) {
      await t.runAsync(() async {
        for (final (family, file) in [
          ('Roboto', 'Roboto-Regular.ttf'),
          ('FlutterTest', 'Roboto-Regular.ttf'),
          ('MaterialIcons', 'MaterialIcons-Regular.otf'),
        ]) {
          final bytes = File('$fonts/$file').readAsBytesSync();
          await (FontLoader(
            family,
          )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
        }
      });
    }
    t.view
      ..physicalSize = const Size(360 * 2, 760 * 2)
      ..devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final room = freeRoom;
    freeRoom = () async => 200 << 20;
    addTearDown(() => freeRoom = room);
    final lib = LibraryController(() async => repo);
    final browse = BrowseController(
      lib,
      views: const [LibraryView.albums, LibraryView.tracks],
    )..setView(LibraryView.tracks);
    final sync = _Sync();
    final player = ValueNotifier<PlayerController?>(null);
    final opened = <SettingsPage?>[];
    addTearDown(sync.dispose);
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await t.pumpAndSettle();
      }
    }

    await t.runAsync(lib.load);
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: Tokens.theme(),
          home: LibraryScreen(
            controller: lib,
            browse: browse,
            player: player,
            sync: sync,
            haptics: Haptics(const HapticsConfig(enabled: false)),
            onOpenSettings: ([page]) => opened.add(page),
          ),
        ),
      ),
    );
    await settle();
    await shot(t, 'new-1-empty');
    await t.tap(find.text('Pair with your computer'));
    await t.tap(find.text('Choose folder'));
    expect(opened, [SettingsPage.companion, SettingsPage.storage]);

    // Paired: every song is grey, and the one thing to do is on top. The
    // filter waits until there is something to tell apart.
    await t.runAsync(arrive);
    await t.runAsync(lib.load);
    await settle();
    expect(find.text('Download your library'), findsOneWidget);
    // Automatic: the quality is settled, so it says how large they come.
    expect(
      find.textContaining(RegExp(r'^12 songs · .+ · Opus 192$')),
      findsOne,
    );
    // A phone that chose its songs and no quality is asked, once.
    await sync.host.savePref(KeepHere.modePref, 'picked');
    sync.notifyListeners();
    await settle();
    expect(find.text('12 songs'), findsOneWidget);
    expect(find.text('On this phone'), findsNothing);
    await shot(t, 'new-2-arrived');

    // Put away unanswered, nothing starts.
    final download = find.widgetWithText(FilledButton, 'Download');
    await t.tap(download);
    await settle();
    expect(find.text('Download quality'), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);
    expect(find.textContaining('200 MB free on this phone'), findsOneWidget);
    expect(find.text('More than this phone has room for'), findsNothing);
    await shot(t, 'new-3-quality');
    await t.tap(find.text('Original'));
    await settle();
    expect(find.text('549 MB'), findsOneWidget); // the FLACs
    expect(find.text('More than this phone has room for'), findsOneWidget);
    await t.tapAt(const Offset(180, 20));
    await settle();
    expect(sync.keepHere.keep, isEmpty);

    await t.tap(download);
    await settle();
    await t.tap(find.text('Use Opus 192'));
    await settle();
    expect(sync.keepHere.format, FormatProfile.opus192);
    expect(sync.keepHere.keep, hasLength(12));
    expect(find.text('Download your library'), findsNothing);
    sync.coming
      ..begin('u0', done: 0, total: 12)
      ..arrived(['u0'])
      ..begin('u1', done: 1, total: 12)
      ..got('u1', .6);
    await settle();
    expect(find.text('Downloading 2 of 12'), findsOneWidget);
    await shot(t, 'new-4-coming');

    // An album shows the same, all of it at once; a tap cancels it alone.
    browse.setView(LibraryView.albums);
    await settle();
    expect(find.byType(ComingAll), findsNWidgets(2));
    await shot(t, 'new-5-albums');
    await t.tap(find.byType(ComingAll).last);
    await settle();
    expect(sync.keepHere.keep, hasLength(6));
    // Again, without a question this time.
    await t.tap(find.byType(ComingAll).last);
    await settle();
    expect(find.text('Download quality'), findsNothing);
    expect(sync.keepHere.keep, hasLength(12));
    expect(sync.coming.of('u11'), ComingState.waiting);
    expect(notices.posted, isEmpty);

    // The first song is here: now there is something to filter, and the
    // card stays while the rest come.
    await t.runAsync(
      () => repo.debugExecute([
        (
          'INSERT INTO files (song_id, location_id, path, codec, size, '
              "duration, added) SELECT s.id, l.id, '/p/0.m4a', 'opus', "
              '4800000, 200, 60 FROM songs s, locations l '
              "WHERE s.uid = 'u0' AND l.kind = 'phone'",
          const [],
        ),
      ]),
    );
    await t.runAsync(lib.load);
    browse.setView(LibraryView.tracks);
    await settle();
    expect(find.text('Not on this phone'), findsNothing);
    expect(find.text('Downloading 2 of 12'), findsOneWidget);
    await shot(t, 'new-6-filter');
    final tracks = find
        .descendant(of: find.byType(ViewBar), matching: find.byType(Tooltip))
        .last;
    await t.tap(tracks);
    await settle();
    expect(find.text('Not on this phone'), findsOneWidget);
    await shot(t, 'new-7-choice');
    await t.tap(find.text('Not on this phone'));
    await settle();
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    await shot(t, 'new-8-away');

    await t.pumpWidget(const SizedBox());
    browse.dispose();
    lib.dispose();
  });
}
