import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        CopyChoice,
        FormatProfile,
        QualityMenuJson,
        SongCopy,
        StreamQuality,
        StreamStage,
        StreamStatus;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/player/ui/player_menus.dart';
import 'package:mai_an_lab/ui/format_card.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

/// Pictures of the pages, to look at: `SHOTS=<folder> flutter test …`.
final _shots = Platform.environment['SHOTS'];

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  await tester.runAsync(() async {
    final box = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('shot')),
    );
    final png = await (await box.toImage(
      pixelRatio: 2,
    )).toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

/// The player while a song streams (5.3): the quality pill that turns into
/// the copy being made, words for trouble only, what is here of the song on
/// the seek bar, and the two qualities to choose from.
void main() {
  late PlayerController p;
  late Directory dir;
  StreamStatus? status;
  String? streamsAs;
  final changes = ValueNotifier(0);
  var quality = const StreamQuality();
  final picked = <FormatProfile?>[];
  final flac = SongCopy.fromRow(const {
    'id': 2,
    'song_id': 1,
    'dev': 'mac',
    'device_name': 'Studio Mac',
    'path': '/m/2.flac',
    'location': 'Music',
    'kind': 'folder',
    'loc_uid': 'loc',
    'codec': 'flac',
    'bit_depth': 24,
    'sample_rate': 96000,
    'size': 112000000,
    'duration': 206.0,
  }, here: 'phone');

  WidgetTester? tester0;

  Future<void> start(WidgetTester tester) async {
    tester0 = tester;
    if (_shots != null) {
      final root = Platform.environment['FLUTTER_ROOT'];
      for (final (family, file) in [
        ('Roboto', 'Roboto-Regular.ttf'),
        ('MaterialIcons', 'MaterialIcons-Regular.otf'),
      ]) {
        final f = File('$root/bin/cache/artifacts/material_fonts/$file');
        await (FontLoader(
              family,
            )..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync()))))
            .load();
      }
    }
    dir = Directory.systemTemp.createTempSync('mai_an_says');
    addTearDown(() => dir.deleteSync(recursive: true));
    status = null;
    streamsAs = null;
    quality = const StreamQuality();
    picked.clear();
    await tester.runAsync(() async {
      p = PlayerController(
        backend: FakeBackend(),
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      const t = Track(
        id: 1,
        path: 'song:u1',
        title: 'Hyperballad',
        artist: 'Björk',
        album: 'Post',
        duration: 206,
        format: 'flac',
      );
      await p.playTrack(t, context: const [t]);
      await p.settled;
    });
    p
      ..streamStatus = (() => status)
      ..streamsAs = ((_) => streamsAs)
      ..streamChanges = changes
      ..copyChoices = ((_) async => [
        CopyChoice(flac, flac.label, '112 MB · Studio Mac', true, null),
      ])
      ..chooseCopy = ((_, _) async {})
      ..qualityMenu = ((_) async =>
          quality.menu(relayed: false, metered: true, copy: flac))
      ..pickQuality = (_, f) async {
        picked.add(f);
        quality = StreamQuality(pick: f);
      };
    await tester.binding.setSurfaceSize(const Size(400, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  Widget app(Widget home) => RepaintBoundary(
    key: const Key('shot'),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: Tokens.theme(brightness: Brightness.dark),
      home: home,
    ),
  );

  /// The one tile of [group] that is in use.
  /// What is in use on the card of qualities; with [group], the device's
  /// tile under it.
  String? ticked([int group = 0]) => group == 0
      ? tester0!
            .widgetList<Semantics>(
              find.descendant(
                of: find.byType(FormatCard),
                matching: find.byType(Semantics),
              ),
            )
            .where((w) => w.properties.selected ?? false)
            .map((w) => w.properties.label!.replaceAll(', the default', ''))
            .join(' ')
      : find
            .descendant(
              of: find.ancestor(
                of: find.byIcon(Icons.check_circle_rounded),
                matching: find.byType(InkWell),
              ),
              matching: find.byType(Text),
            )
            .evaluate()
            .map((e) => (e.widget as Text).data)
            .firstOrNull;

  /// A tap on the card, and the moment until it counts.
  Future<void> choose(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(of: find.byType(FormatCard), matching: find.text(label)),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }

  /// Puts the menu away: a pick leaves it open.
  Future<void> away(WidgetTester tester) async {
    await tester.tapAt(const Offset(200, 20));
    await tester.pumpAndSettle();
  }

  Slider bar(WidgetTester tester) => tester.widget(find.byType(Slider));

  /// Long enough to be read, and faded in.
  Future<void> seen(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  testWidgets('the pill turns from the original into the copy being made, '
      'with the words in the menu', (tester) async {
    await start(tester);
    await tester.pumpWidget(app(NowPlaying(player: p)));
    await tester.pump();
    expect(find.text('FLAC 24/96'), findsOneWidget);
    status = const StreamStatus(
      stage: StreamStage.converting,
      from: 'Studio Mac',
    );
    streamsAs = 'Opus 192';
    changes.value++;
    await tester.pump();
    await tester.pump();
    // The original's name stays until the copy is ready.
    expect(find.text('FLAC 24/96'), findsOneWidget);
    expect(find.text('Opus 192'), findsNothing);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 120));
      await _shot(tester, 'pill_$i');
    }
    await seen(tester);
    expect(
      find.textContaining('Making the '),
      findsNothing,
      reason: 'the pill shows it, without words',
    );
    await tester.tap(find.byType(QualityButton));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    const making = 'Making the smaller copy on Studio Mac…';
    expect(find.text(making), findsOneWidget);
    await _shot(tester, 'menu_making');
    // Ready with the menu open: it says so, and the pill has settled.
    status = status!.arriving(0, 100);
    changes.value++;
    await tester.pump();
    for (var i = 4; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await _shot(tester, 'pill_$i');
    }
    await seen(tester);
    expect(find.text(making), findsNothing);
    expect(find.text('Getting the song from Studio Mac…'), findsOneWidget);
    await tester.tapAt(const Offset(200, 40));
    await seen(tester);
    // Made, and on its way: the copy's name, and how much of it came.
    expect(find.text('Opus 192'), findsOneWidget);
    expect(find.text('FLAC 24/96'), findsNothing);
    for (final part in [25, 60, 90]) {
      status = status!.arriving(part, 100);
      await seen(tester);
      await _shot(tester, 'pill_comes_$part');
    }
    status = const StreamStatus(
      stage: StreamStage.playing,
      from: 'Studio Mac',
      ahead: 60,
      until: .3,
    );
    changes.value++;
    await tester.pumpAndSettle();
    expect(find.text('Opus 192'), findsOneWidget);
    expect(find.text('FLAC 24/96'), findsNothing);
    await _shot(tester, 'pill_done');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a copy that can\'t be made: the pill goes back to the '
      'original', (tester) async {
    await start(tester);
    await tester.pumpWidget(app(NowPlaying(player: p)));
    await tester.pump();
    status = const StreamStatus(stage: StreamStage.converting, from: 'Mac');
    streamsAs = 'Opus 192';
    changes.value++;
    await seen(tester);
    status = const StreamStatus(stage: StreamStage.starting, from: 'Mac');
    streamsAs = null;
    changes.value++;
    await seen(tester);
    expect(find.text('FLAC 24/96'), findsOneWidget);
    expect(find.text('Opus 192'), findsNothing);
    status = null;
    changes.value++;
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a wait gets words once it is long', (tester) async {
    await start(tester);
    await tester.pumpWidget(app(NowPlaying(player: p)));
    await tester.pump();
    status = const StreamStatus(stage: StreamStage.waking, from: 'Pixel');
    await seen(tester);
    expect(find.text('Waking Pixel…'), findsNothing);
    await seen(tester);
    await seen(tester);
    expect(find.text('Waking Pixel…'), findsOneWidget);
    await _shot(tester, 'long_wait');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the part that is here, and the way to a smaller copy', (
    tester,
  ) async {
    await start(tester);
    await tester.pumpWidget(app(NowPlaying(player: p)));
    await tester.pump();
    expect(bar(tester).secondaryTrackValue, isNull);
    status = const StreamStatus(
      stage: StreamStage.playing,
      from: 'Studio Mac',
      ahead: 60,
      until: .55,
    );
    await seen(tester);
    expect(find.textContaining('Studio Mac'), findsNothing);
    expect(bar(tester).secondaryTrackValue, .55);
    await _shot(tester, 'playing');

    // The original is too much for the link: one tap to the smaller copy.
    status = const StreamStatus(
      stage: StreamStage.playing,
      from: 'Studio Mac',
      ahead: 6,
      until: .1,
      behind: true,
      original: true,
    );
    await seen(tester);
    await _shot(tester, 'weak');
    await tester.tap(find.text('Weak connection · Use Opus 192'));
    expect(picked, [FormatProfile.opus192]);
    status = null;
    await seen(tester);
    expect(find.textContaining('Weak'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('trouble too short to read isn\'t shown', (tester) async {
    await start(tester);
    await tester.pumpWidget(app(NowPlaying(player: p)));
    await tester.pump();
    status = const StreamStatus(
      stage: StreamStage.playing,
      from: 'Studio',
      waiting: true,
    );
    await tester.pump(const Duration(milliseconds: 500));
    status = null;
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('Studio'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the mini player says a long wait in place of the artist', (
    tester,
  ) async {
    await start(tester);
    await tester.pumpWidget(app(Scaffold(body: MiniPlayer(player: p))));
    await seen(tester);
    expect(find.text('Björk'), findsOneWidget);
    status = const StreamStatus(stage: StreamStage.linking, from: 'Studio Mac');
    await seen(tester);
    expect(find.text('Björk'), findsOneWidget);
    await seen(tester);
    await seen(tester);
    expect(find.text('Reconnecting to Studio Mac…'), findsOneWidget);
    await _shot(tester, 'mini');
    status = null;
    await seen(tester);
    expect(find.text('Björk'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the menu: what plays, two qualities, and the way back to the '
      'app\'s choice', (tester) async {
    await start(tester);
    streamsAs = 'Opus 192';
    await tester.pumpWidget(app(NowPlaying(player: p)));
    await seen(tester);
    expect(find.text('Opus 192'), findsOneWidget, reason: 'the pill');
    Future<void> open() async {
      await tester.tap(find.byType(QualityButton));
      await tester.pumpAndSettle();
    }

    await open();
    await _shot(tester, 'menu');
    expect(find.text('Opus 192'), findsNWidgets(2));
    expect(find.text('From Studio Mac'), findsOneWidget);
    expect(ticked(), 'Auto');
    // Side by side, and low.
    expect(
      tester.getCenter(find.text('Auto')).dy,
      tester.getCenter(find.text('Original')).dy,
    );
    expect(tester.getSize(find.byType(BottomSheet)).height, lessThan(260));
    // One copy: nothing to choose there.
    expect(find.textContaining('Play it from'), findsNothing);
    await choose(tester, 'Original');
    expect(picked, [FormatProfile.original]);
    await away(tester);

    streamsAs = null;
    await open();
    await _shot(tester, 'menu_yours');
    expect(find.text('Original · FLAC 24/96'), findsOneWidget);
    expect(ticked(), 'Original');
    await choose(tester, 'Auto');
    expect(picked, [FormatProfile.original, null]);
    // A type and then its bitrate is one pick.
    await tester.tap(find.text('MP3'));
    await tester.pump(const Duration(milliseconds: 300));
    await choose(tester, '320');
    expect(picked.skip(2), [FormatProfile.mp3At320]);
    await away(tester);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('while the computer plays, its quality is picked from here', (
    tester,
  ) async {
    await start(tester);
    var quality = const StreamQuality();
    var phones = true, takes = true;
    Map<String, Object?>? stream;
    final sent = <Map<String, Object?>>[];
    Map<String, Object?> choices() {
      final q = quality.menu(relayed: false, metered: false, copy: flac);
      Map<String, Object?> copy(String kind, String device, bool chosen) => {
        'loc': kind,
        'path': '/x.flac',
        'title': 'FLAC 24/96',
        'size': 112000000,
        'device_name': device,
        'kind': kind,
        'here': kind == 'folder',
        'chosen': chosen,
      };
      return {
        'copies': [
          copy('folder', 'Studio Mac', !phones),
          if (phones) copy('phone', 'Pixel', true),
        ],
        'quality': phones ? q.toJson() : null,
      };
    }

    final mac = ComputerRemote(
      p,
      phoneName: 'Pixel',
      every: const Duration(hours: 1),
      link: () => (
        uid: 'mac',
        name: 'Studio Mac',
        state: () async => {
          'open': true,
          'now': {
            'path': 'song:u1',
            'title': 'Hyperballad',
            'pos': 1000,
            'dur': 206000,
            'playing': true,
            'i': 0,
            'from': phones ? 'phone' : 'mac',
            'holder': phones ? 'Pixel' : null,
            'optimised': quality.pick == FormatProfile.opus192,
            'label': quality.pick == null ? 'FLAC 24/96' : 'Opus 192',
            'format': 'flac',
            'stream': ?stream,
          },
          if (takes) 'choices': {'yours': quality.pick != null},
        },
        choices: () async => choices(),
        send: (cmd) async {
          sent.add({...cmd}..remove('nr'));
          if (cmd['op'] == 'quality') {
            quality = StreamQuality(pick: StreamQuality.pickOf(cmd['quality']));
          }
        },
      ),
    );
    p.computer = mac;
    addTearDown(() => p.computer = null);
    Future<void> hear() async {
      await tester.runAsync(mac.refresh);
      await tester.pumpAndSettle();
    }

    await tester.runAsync(mac.handOver);
    sent.clear();
    await tester.pumpWidget(app(NowPlaying(player: p)));
    await hear();
    expect(find.text('FLAC 24/96'), findsOneWidget, reason: 'the pill');
    Future<void> open() async {
      await tester.tap(find.byType(QualityButton));
      await tester.pumpAndSettle();
    }

    await open();
    await _shot(tester, 'there');
    expect(find.text('Original · FLAC 24/96'), findsOneWidget);
    expect(find.text('Playing on Studio Mac, from this phone'), findsOneWidget);
    expect((ticked(), ticked(1)), ('Auto', 'Pixel'));
    // About 300 with the app's font; the tests' own is wider and wraps.
    expect(tester.getSize(find.byType(BottomSheet)).height, lessThan(360));
    await choose(tester, 'Opus');
    await away(tester);
    await hear();
    expect(sent, [
      {'op': 'quality', 'quality': 'opus_192k'},
    ]);
    expect(picked, isEmpty, reason: 'this phone\'s own stays as it is');
    expect(find.text('Opus 192'), findsOneWidget, reason: 'the pill');
    expect(find.byIcon(Icons.tune_rounded), findsOneWidget);

    await open();
    await _shot(tester, 'there_yours');
    expect(ticked(), 'Opus 192 kbps');
    expect(find.textContaining('For the next songs too'), findsOneWidget);
    await choose(tester, 'Auto');
    await away(tester);
    await hear();
    expect(sent.last, {'op': 'quality', 'quality': null});
    expect(find.byIcon(Icons.tune_rounded), findsNothing);

    // Another copy, for this play.
    await open();
    await tester.tap(find.text('Studio Mac'));
    await hear();
    expect(sent.last, {'op': 'copy', 'loc': 'folder', 'path': '/x.flac'});

    // A weak connection: the smaller copy is one tap away here too.
    stream = {
      'stage': 'playing',
      'words': 'Weak connection',
      'trouble': true,
      'easier': true,
    };
    await tester.runAsync(mac.refresh);
    await seen(tester);
    await tester.tap(find.textContaining('Use Opus 192'));
    await hear();
    expect(sent.last, {'op': 'quality', 'quality': 'opus_192k'});
    stream = null;
    quality = const StreamQuality();

    // Its own file: nothing streams, and there is no other copy.
    phones = false;
    await hear();
    await open();
    await _shot(tester, 'there_own');
    expect(find.text('Playing on Studio Mac'), findsNWidgets(2));
    expect(find.textContaining('the only copy'), findsOneWidget);
    expect(find.byType(FormatCard), findsNothing);
    await tester.tapAt(const Offset(200, 20));
    await tester.pumpAndSettle();

    // An older Companion takes no pick: the pill only says what plays.
    takes = false;
    await hear();
    await open();
    expect(find.text('Playing on Studio Mac'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
