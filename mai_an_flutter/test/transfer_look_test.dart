// Songs coming from the household's other devices are downloads like any
// other: the capsule over the mini player, the Downloads page with covers that
// fill, one quiet line on the device's card, one notification, and one line in
// the history.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, StreamFailed;
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_lab/analysis/library_analysis.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/downloads/downloads_page.dart';
import 'package:mai_an_lab/downloads/household_downloads.dart';
import 'package:mai_an_lab/library/coming_ui.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/song_cover.dart';
import 'package:mai_an_lab/settings/device_card.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/coming.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/link_cost.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/activity_pill.dart';
import 'package:mai_an_lab/ui/source_capsule.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

class _Analysis implements AnalysisHost {
  @override
  LibraryRepository? get repository => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Downloads implements DownloadHost {
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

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

void main() {
  late Directory dir;
  late LibraryRepository repo;
  final key = GlobalKey();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('transfer_look');
    repo = await LibraryRepository.open('${dir.path}/l.db', writable: true);
  });
  tearDown(() async {
    ProgressNotifier.running.value = {};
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

  test('the time left goes by the songs that came', () {
    var now = Duration.zero;
    final c = ComingSongs(clock: () => now)
      ..begin('a', done: 0, total: 4)
      ..got('a', .5);
    now = const Duration(seconds: 5);
    expect(c.eta, isNull, reason: 'half a song says little');
    c.arrived(['a']);
    now = const Duration(seconds: 10);
    c.begin('b', done: 1, total: 4);
    expect(c.eta, 30);
    expect(c.left, 3);
    expect(c.last, 'a');
    c.rest();
    expect(c.eta, isNull);
    expect(c.batches, 0, reason: 'three never came');
    // The next batch has a clock of its own.
    now = const Duration(seconds: 100);
    c
      ..begin('b', done: 0, total: 1)
      ..arrived(['b'])
      ..rest();
    expect(c.batches, 1);
  });

  test('one notification for the batch, and it says what failed', () async {
    await arrive();
    final bridge = RecordingBridge();
    final before = NotificationBridge.instance;
    NotificationBridge.instance = bridge;
    addTearDown(() => NotificationBridge.instance = before);
    final sync = _Filling(repo), st = _Streamer();
    addTearDown(sync.dispose);
    sync.streamer = st;
    final filled = <int>[];
    sync.onFilled = filled.add;
    final seen = <ProgressSnapshot>[];
    void look() => seen.addAll(ProgressNotifier.running.value.values);
    ProgressNotifier.running.addListener(look);
    addTearDown(() => ProgressNotifier.running.removeListener(look));
    st.answer = (uid) async {
      st.onFill!(uid, .5);
      return uid == 'u1'
          ? throw const StreamFailed('Home server no longer has the file')
          : true;
    };
    await sync.keepHere.mark(['u0', 'u1', 'u2'], on: true);
    expect(await sync.fillKeep(), 2);
    expect(seen.first.content, '1 of 3 songs');
    expect({for (final s in seen) s.job}, {'fill'});
    expect(
      bridge.calls.last['content'],
      "Downloaded 2 songs · 1 song couldn't be downloaded",
    );
    expect(filled, [2]);
  });

  testWidgets('the capsule, the page and the card', (t) async {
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
    await t.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawRect(
          const Rect.fromLTWH(0, 0, 92, 92),
          Paint()
            ..shader = ui.Gradient.linear(
              Offset.zero,
              const Offset(92, 92),
              const [Color(0xFFFF9F0A), Color(0xFFBF5AF2)],
            ),
        )
        ..drawCircle(
          const Offset(46, 46),
          22,
          Paint()..color = const Color(0xFF64D2FF),
        );
      final image = await recorder.endRecording().toImage(92, 92);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${dir.path}/c.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
    SongCovers.resolver = (_) async => '${dir.path}/c.png';
    addTearDown(() {
      SongCovers.resolver = null;
      SongCovers.reset();
    });
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await t.pump(const Duration(milliseconds: 400));
      }
    }

    await t.runAsync(arrive);
    final lib = LibraryController(() async => repo);
    await t.runAsync(lib.load);
    final sync = _Filling(repo);
    addTearDown(sync.dispose);
    final analysis = DspAnalysis(_Analysis());
    addTearDown(analysis.dispose);
    final queue = DownloadQueue(_Downloads(), bridge: RecordingBridge());
    final household = HouseholdDownloads(sync, () => repo, null);
    queue.household = household;
    household.history = [
      DownloadRecord(
        id: 'came_1',
        title: '48 songs',
        artist: '',
        kind: HouseholdDownloads.fromDevices,
        source: 'companion',
        deviceUid: '',
        deviceName: 'This phone',
        startedAt: DateTime.now().millisecondsSinceEpoch,
        outcome: DownloadOutcome.done,
        trackCount: 48,
      ),
    ];
    await sync.keepHere.mark([for (var i = 0; i < 5; i++) 'u$i'], on: true);
    sync.coming
      ..begin('u0', done: 0, total: 5)
      ..arrived(['u0'])
      ..begin('u1', done: 1, total: 5)
      ..got('u1', .6);
    Future<void> show(Widget home) => t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: Tokens.theme(),
          home: home,
        ),
      ),
    );

    // The capsule, in place of the pill.
    var opened = 0;
    ProgressNotifier.running.value = {
      'fill': const ProgressSnapshot(
        job: 'fill',
        title: 'Downloading from your devices',
        content: '2 of 5 songs',
        done: 1,
        total: 5,
        look: ProgressLook(from: ProgressEnd.server, to: ProgressEnd.phone),
      ),
    };
    expect(ActivityPill.isVisible(analysis), isFalse);
    await show(
      Scaffold(
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: DeviceCard(
                icon: Icons.dns_rounded,
                link: DeviceLink.on,
                name: 'Home server',
                line: 'Connected on Wi-Fi',
                moving: MovingLine(coming: sync.coming, onTap: () => opened++),
              ),
            ),
            const Spacer(),
            SourceCapsule(
              downloads: queue,
              coming: sync.coming,
              onSearchTab: false,
              onOpenDownloads: () => opened++,
              grouped: false,
            ),
          ],
        ),
      ),
    );
    await settle();
    expect(find.text('Your devices'), findsOneWidget);
    expect(find.text('4 · 32%'), findsOneWidget);
    expect(find.textContaining('2 of 5 songs'), findsOneWidget);
    await shot(t, 'look-1-capsule-card');
    await t.tap(find.text('4 · 32%'));
    await t.tap(find.textContaining('2 of 5 songs'));
    expect(opened, 2);

    await show(
      DownloadsPage(queue: queue, onSnack: (_) {}, sync: sync, library: lib),
    );
    await settle();
    expect(find.text('Between your devices'), findsOneWidget);
    expect(find.text('Downloading 2 of 5'), findsOneWidget);
    expect(find.byType(ComingRow), findsNWidgets(5));
    expect(find.text('48 songs'), findsOneWidget);
    expect(find.text('DEVICES'), findsOneWidget);
    expect(find.textContaining('48 tracks'), findsNothing);
    await shot(t, 'look-2-page');

    // The next one is here: its tick takes over, and the one before folds away.
    sync.coming
      ..arrived(['u1'])
      ..begin('u2', done: 2, total: 5)
      ..got('u2', .3);
    await t.pump();
    await t.pump(const Duration(milliseconds: 110));
    await shot(t, 'look-3-between');
    await settle();
    expect(find.byType(ComingRow), findsNWidgets(4));
    await shot(t, 'look-4-next');
    sync.coming.fail('u2', 'Home server no longer has the file');
    sync.coming.rest();
    await settle();
    await shot(t, 'look-5-failed');

    // Whole: Done for a moment, then gone.
    sync.coming.forgive(['u2']);
    await show(
      Scaffold(
        body: SourceCapsule(
          downloads: queue,
          coming: sync.coming,
          onSearchTab: false,
          onOpenDownloads: () {},
          grouped: false,
        ),
      ),
    );
    sync.coming.begin('u3', done: 0, total: 1);
    await t.pump();
    sync.coming
      ..arrived(['u3'])
      ..rest();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Done'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Done'), findsNothing);

    await t.pumpWidget(const SizedBox());
    lib.dispose();
  });
}
