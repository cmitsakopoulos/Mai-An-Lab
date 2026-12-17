// The iPhone dock (5.2 build 32): the compact player shows while the
// selected output plays, hides once it is paused or idle, comes back with a
// deliberate pull up from the tab bar, and keeps its labels legible over
// busy Search rows with the iOS accessibility settings.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/playback_backend.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/ui/dock_material.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'computer_remote_test.dart' show FakeComputer;
import 'fake_backend.dart';

/// A busy library: enough played songs, artists and genres that the Search
/// landing runs well past one screen.
List<String> _busy() {
  final artists = [
    'Nirvana',
    'Guitarricadelafuente',
    'Troye Sivan',
    'Björk',
    'Aphex Twin',
    'Rosalía',
    'Arca',
    'Caroline Polachek',
    'Mitski',
    'Frank Ocean',
  ];
  final genres = ['Grunge', 'Flamenco Pop', 'Pop', 'Electronic', 'Ambient'];
  final rows = <String>[
    'INSERT INTO artists (id, name) VALUES '
        '${[for (var i = 0; i < artists.length; i++) "(${i + 1}, '${artists[i]}')"].join(', ')}',
    'INSERT INTO albums (id, artist_id, title, genre) VALUES '
        '${[for (var i = 0; i < artists.length; i++) "(${i + 1}, ${i + 1}, 'Album ${i + 1}', '${genres[i % genres.length]}')"].join(', ')}',
  ];
  final tracks = <String>[];
  final counts = <String>[];
  for (var i = 0; i < 30; i++) {
    final a = i % artists.length + 1;
    tracks.add(
      "($a, 'Song ${i + 1}', ${i + 1}, '/m/$i.flac', ${100 + i}, 200)",
    );
    final n = 30 - i;
    counts.add("('/m/$i.flac', $n, ${1000 + i})");
  }
  rows
    ..add(
      'INSERT INTO tracks (album_id, title, track_num, path, added_date, '
      'duration) VALUES ${tracks.join(', ')}',
    )
    ..add(
      'INSERT INTO play_counts (track_path, count, last_played) VALUES '
      '${counts.join(', ')}',
    );
  for (var i = 0; i < 30; i++) {
    rows.add(
      'INSERT INTO playback_history (track_path, played_at, event) '
      'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n '
      "WHERE i < ${30 - i}) SELECT '/m/$i.flac', i, 'completed' FROM n",
    );
  }
  return rows;
}

Track _track(int i) => Track(
  id: i + 1,
  path: '/m/$i.flac',
  title: 'Song ${i + 1}',
  artist: 'Troye Sivan',
  album: 'Album',
  duration: 200,
  format: 'flac',
);

void main() {
  late Directory dir;
  late String path;
  late FakeBackend backend;
  late PlayerController player;

  /// Waits for [work] started in the test's zone: real time for its file
  /// I/O, zero-length pumps for its callbacks; the fake clock stays put.
  Future<void> until(WidgetTester tester, Future<void> work) async {
    var done = false;
    work.whenComplete(() => done = true).ignore();
    for (var i = 0; i < 500 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(done, isTrue);
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('mai_an_dock');
    path = '${dir.path}/library.db';
    final repo = await LibraryRepository.open(
      path,
      writable: true,
      fletSeed: [for (final s in _busy()) (s, const [])],
    );
    await repo.close();
    DockMaterial.reduceTransparency.value = false;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  /// The app's own entry point for the tabs, on a 390 × 844 pt iPhone
  /// with its 34 pt home indicator strip.
  Future<
    ({
      AppShellState shell,
      Future<void> Function() settle,
      Future<void> Function() dispose,
    })
  >
  pumpShell(WidgetTester tester, {bool iphone = true}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    tester.view.viewPadding = const FakeViewPadding(
      top: 47 * 3,
      bottom: 34 * 3,
    );
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final lib = LibraryController(() => LibraryRepository.open(path));
    final browse = BrowseController(
      lib,
      views: LibraryView.fromConfig(const LibraryTabs().visible),
    );
    final landing = LandingController(lib);
    await tester.runAsync(lib.load);
    backend = FakeBackend();
    player = PlayerController(
      backend: backend,
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
    );
    // In the test's own zone, so the player's callbacks (and the dock's
    // timers they start) run on the fake clock.
    await until(tester, player.init());
    final source = ValueNotifier<PlayerController?>(player);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: AppShell(
          library: lib,
          browse: browse,
          landing: landing,
          player: source,
          haptics: Haptics(const HapticsConfig(enabled: false)),
          startTab: AppTab.search,
          iphoneDock: iphone,
        ),
      ),
    );
    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
    }

    await settle();
    return (
      shell: tester.state<AppShellState>(find.byType(AppShell)),
      settle: settle,
      dispose: () async {
        await tester.pumpWidget(const SizedBox());
        await until(tester, player.flush());
        player.dispose();
        await tester.pump(const Duration(seconds: 30));
        landing.dispose();
        browse.dispose();
        lib.dispose();
      },
    );
  }

  Future<void> play(WidgetTester tester, [int i = 0]) async {
    final all = [for (var k = 0; k < 4; k++) _track(k)];
    await until(tester, player.playTrack(all[i], context: all));
    await until(tester, player.settled);
  }

  /// Lets the player's file writes finish (real time) and its callbacks
  /// run (fake time), without moving the fake clock.
  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  Finder mini() => find.byType(MiniPlayer);
  Finder tabBar() => find.text('Library');
  double shellInset(WidgetTester tester) =>
      tester.widget<ShellInsets>(find.byType(ShellInsets)).bottom;

  testWidgets('shown while playing; paused or idle, it goes and leaves '
      'nothing behind; buffering and track changes never flicker it', (
    tester,
  ) async {
    final s = await pumpShell(tester);
    // Nothing has played: no player, no space for one.
    expect(mini(), findsNothing);
    final bare = shellInset(tester);
    expect(bare, closeTo(34 + 48 + 10, 1));

    await play(tester);
    await tester.pump();
    expect(s.shell.presence!.visible, isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Song 1'), findsWidgets);
    expect(mini(), findsOneWidget);
    final withPlayer = shellInset(tester);
    expect(withPlayer, greaterThan(bare + 50));

    // A buffering stall: the player says not playing for a moment.
    var shown = <bool>[];
    s.shell.presence!.addListener(() => shown.add(s.shell.presence!.visible));
    backend
      ..playing = false
      ..processing = Processing.buffering
      ..emit();
    await tester.pump(const Duration(milliseconds: 900));
    backend
      ..playing = true
      ..processing = Processing.ready
      ..emit();
    await tester.pump(const Duration(seconds: 3));
    // A track change through the same short gap.
    player.next();
    await drain(tester);
    backend
      ..playing = false
      ..emit();
    await tester.pump(const Duration(milliseconds: 400));
    backend
      ..playing = true
      ..emit();
    await tester.pump(const Duration(seconds: 3));
    expect(shown, isEmpty, reason: 'never hidden on the way');
    expect(find.text('Song 2'), findsWidgets);

    // Paused: still there for the grace, then gone with its space.
    player.pause();
    await drain(tester);
    debugPrint(
      'DBG player ${player.playing} backend ${backend.playing} ops ${backend.ops} pending ${s.shell.presence!.playing}',
    );
    await tester.pump(const Duration(milliseconds: 1400));
    expect(s.shell.presence!.visible, isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(s.shell.presence!.visible, isFalse);
    await tester.pumpAndSettle();
    expect(mini(), findsNothing);
    expect(shellInset(tester), closeTo(bare, 0.01));
    expect(shown, [false]);

    // Played again from anywhere (here the lock screen): straight back.
    backend
      ..playing = true
      ..emit();
    await tester.pump();
    expect(s.shell.presence!.visible, isTrue);
    await tester.pumpAndSettle();
    expect(mini(), findsOneWidget);
    await s.dispose();
  });

  testWidgets('a deliberate pull up from the tab bar shows the paused '
      'player without playing it, and keeps it while it is used', (
    tester,
  ) async {
    final s = await pumpShell(tester);
    await play(tester);
    player.pause();
    await drain(tester);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(mini(), findsNothing);
    backend.ops.clear();

    // A tab tap is still a tab tap.
    await tester.tap(tabBar());
    await tester.pumpAndSettle();
    expect(s.shell.tab, AppTab.library);
    expect(mini(), findsNothing);
    await tester.tap(find.text('Search').last);
    await tester.pumpAndSettle();
    expect(s.shell.tab, AppTab.search);

    // A small nudge isn't a pull.
    await tester.drag(tabBar(), const Offset(0, -20));
    await tester.pumpAndSettle();
    expect(mini(), findsNothing);
    // Nor is a swipe in the home indicator's strip below the bar.
    final screen = tester.getSize(find.byType(AppShell));
    await tester.dragFrom(
      Offset(screen.width / 2, screen.height - 8),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(mini(), findsNothing);
    expect(s.shell.tab, AppTab.search);

    // A real pull: up, paused, not played.
    await tester.drag(tabBar(), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(mini(), findsOneWidget);
    expect(player.playing, isFalse);
    expect(backend.ops.where((o) => o.startsWith('play')), isEmpty);
    expect(find.byTooltip('Play'), findsOneWidget);
    // The whole pill is hittable; nothing above it is.
    final pill = tester.getRect(mini());
    expect(tester.getRect(find.text('Song 1').last).top, greaterThan(pill.top));

    // It stays long enough to reach for it...
    await tester.pump(const Duration(seconds: 7));
    expect(s.shell.presence!.visible, isTrue);
    // ...and while a finger is on it, however long.
    final finger = await tester.startGesture(
      tester.getCenter(find.text('Song 1').last),
    );
    await tester.pump(const Duration(seconds: 20));
    expect(s.shell.presence!.visible, isTrue);
    await finger.cancel();
    await tester.pump(const Duration(seconds: 7));
    expect(s.shell.presence!.visible, isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(s.shell.presence!.visible, isFalse);
    await tester.pumpAndSettle();
    expect(mini(), findsNothing);

    // Played from the revealed player: it stays while it plays.
    await tester.drag(tabBar(), const Offset(0, -80));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Play'));
    await drain(tester);
    await tester.pump(const Duration(seconds: 30));
    expect(player.playing, isTrue);
    expect(s.shell.presence!.visible, isTrue);
    // Paused on it: not taken away under the finger.
    await tester.tap(find.byTooltip('Pause'));
    await drain(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(s.shell.presence!.visible, isTrue);
    await tester.pump(const Duration(seconds: 5));
    expect(s.shell.presence!.visible, isFalse);
    await tester.pumpAndSettle();
    await s.dispose();
  });

  testWidgets('an empty queue: no player, no pull, no VoiceOver action', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final s = await pumpShell(tester);
    await play(tester);
    player.pause();
    await drain(tester);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    SemanticsNode bar() => tester.getSemantics(
      find.ancestor(of: tabBar(), matching: find.byType(Semantics)).first,
    );
    bool hasAction(SemanticsNode node) {
      var found = false;
      void visit(SemanticsNode n) {
        final actions = n.getSemanticsData().customSemanticsActionIds ?? [];
        if (actions.isNotEmpty) found = true;
        n.visitChildren((c) {
          visit(c);
          return true;
        });
      }

      visit(node);
      var p = node.parent;
      while (p != null && !found) {
        if ((p.getSemanticsData().customSemanticsActionIds ?? []).isNotEmpty) {
          found = true;
        }
        p = p.parent;
      }
      return found;
    }

    expect(hasAction(bar()), isTrue, reason: '“Show player” for VoiceOver');

    player
      ..stop()
      ..clearQueue();
    await drain(tester);
    await tester.pumpAndSettle();
    expect(player.queue.isEmpty, isTrue);
    expect(s.shell.presence!.canReveal, isFalse);
    expect(hasAction(bar()), isFalse);
    await tester.drag(tabBar(), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(mini(), findsNothing);
    expect(shellInset(tester), closeTo(34 + 48 + 10, 1));
    handle.dispose();
    await s.dispose();
  });

  testWidgets('it follows the paired Mac when that is the output', (
    tester,
  ) async {
    final s = await pumpShell(tester);
    final mac = FakeComputer();
    await play(tester);
    final remote = ComputerRemote(
      player,
      link: mac.link,
      every: const Duration(hours: 1),
    );
    player.computer = remote;
    mac.now = {
      'path': '/m/0.flac',
      'title': 'Song 1',
      'artist': 'Troye Sivan',
      'pos': 1000,
      'dur': 200000,
      'playing': true,
      'i': 0,
    };
    await until(tester, remote.handOver());
    await drain(tester);
    await tester.pump();
    // The phone paused for the handover; the Mac plays: it stays.
    expect(player.playing, isFalse);
    expect(remote.active, isTrue);
    await tester.pump(const Duration(seconds: 5));
    expect(s.shell.presence!.visible, isTrue);
    await tester.pumpAndSettle();
    expect(mini(), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);

    // Paused on the Mac: it goes after the grace, though the phone's own
    // player never changed.
    mac.now = {...mac.now!, 'playing': false};
    await until(tester, remote.refresh());
    await tester.pump(const Duration(seconds: 2));
    expect(s.shell.presence!.visible, isFalse);
    await tester.pumpAndSettle();

    // The pull shows the Mac's paused song; its Play goes to the Mac.
    await tester.drag(tabBar(), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(mini(), findsOneWidget);
    expect(find.byTooltip('Play'), findsOneWidget);
    mac.sent.clear();
    await tester.tap(find.byTooltip('Play'));
    await drain(tester);
    expect(mac.sent.map((m) => m['op']), contains('toggle'));
    expect(player.playing, isFalse, reason: 'not played on the phone');
    player.computer = null;
    remote.dispose();
    await tester.pumpAndSettle(const Duration(seconds: 10));
    await s.dispose();
  });

  testWidgets('legible over busy Search: a thick material, solid with '
      'Reduce Transparency, stronger with Increase Contrast', (tester) async {
    final s = await pumpShell(tester);
    await play(tester);
    await tester.pumpAndSettle();
    double opacityOf(Finder f) => GlassScope.opacityOf(tester.element(f));
    // The user's default glass (0.46) is thickened for the dock only.
    expect(
      GlassScope.opacityOf(tester.element(find.byType(SearchScreen))),
      0.46,
    );
    expect(opacityOf(find.text('Song 1').last), DockMaterial.darkFloor);
    expect(opacityOf(tabBar()), DockMaterial.darkFloor);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    await tester.pumpAndSettle();
    expect(opacityOf(find.text('Song 1').last), DockMaterial.contrastFloor);
    final artist = tester.widget<Text>(find.text('Troye Sivan').last);
    expect(
      DockMaterial.contrast(artist.style!.color!, Tokens.surface),
      greaterThan(7),
    );

    DockMaterial.reduceTransparency.value = true;
    await tester.pumpAndSettle();
    expect(opacityOf(find.text('Song 1').last), 1);
    expect(opacityOf(tabBar()), 1);
    expect(
      find.descendant(
        of: find.byType(MiniPlayer),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    DockMaterial.reduceTransparency.value = false;

    // A dark artwork tint still reads as a Play glyph.
    expect(
      DockMaterial.contrast(
        DockMaterial.legible(const Color(0xFF5A3A10), Tokens.surface),
        Tokens.surface,
      ),
      greaterThanOrEqualTo(3),
    );
    await s.dispose();
  });

  testWidgets('Reduce Motion: it fades in place instead of sliding', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    final s = await pumpShell(tester);
    await play(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.ancestor(of: mini(), matching: find.byType(SizeTransition)),
      findsNothing,
    );
    expect(tester.getSize(mini()).height, greaterThan(60));
    await tester.pumpAndSettle();
    await s.dispose();
  });

  testWidgets('VoiceOver keeps the paused player on screen', (tester) async {
    final handle = tester.ensureSemantics();
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    final s = await pumpShell(tester);
    await play(tester);
    player.pause();
    await drain(tester);
    await tester.pump(const Duration(seconds: 30));
    expect(s.shell.presence!.visible, isTrue);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Song 1, Troye Sivan'), findsOneWidget);
    handle.dispose();
    await s.dispose();
  });

  testWidgets('the last Search rows scroll clear of the dock', (tester) async {
    final s = await pumpShell(tester);
    await play(tester);
    await tester.pumpAndSettle();
    final list = find
        .descendant(
          of: find.byType(SearchScreen),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        )
        .first;
    final state = tester.state<ScrollableState>(list);
    state.position.jumpTo(state.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final dockTop = tester.getRect(mini()).top;
    var lowest = 0.0;
    for (final e
        in find
            .descendant(
              of: find.byType(SearchScreen),
              matching: find.byType(Text),
            )
            .evaluate()) {
      final box = e.renderObject! as RenderBox;
      if (!box.hasSize || !box.attached) continue;
      final r = box.localToGlobal(Offset.zero) & box.size;
      if (r.top > 120 && r.bottom > lowest) lowest = r.bottom;
    }
    expect(lowest, lessThanOrEqualTo(dockTop));
    await s.dispose();
  });

  testWidgets('Android keeps its always-on player', (tester) async {
    final s = await pumpShell(tester, iphone: false);
    await play(tester);
    player.pause();
    await drain(tester);
    await tester.pump(const Duration(seconds: 30));
    expect(s.shell.presence, isNull);
    expect(mini(), findsOneWidget);
    expect(find.text('Song 1'), findsWidgets);
    await s.dispose();
  });
}
