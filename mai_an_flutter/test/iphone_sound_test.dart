// Settings → Audio & DSP on an iPhone, down to what reaches its engine
// (the `mai_an/audio_effects` channel; tool/apple_audio/bridge_test.m has the
// other side). Only `tool/iphone_dart/test.sh` runs these: anywhere else
// Platform.isIOS is false and they would say nothing about an iPhone.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maian_native/maian_native.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/audio_handler.dart';
import 'package:mai_an_lab/player/dsp.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/punch.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/sound_curves.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_kit.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:toml/toml.dart';

void main() {
  if (!Platform.isIOS) {
    test(
      'the sound settings on an iPhone',
      () {},
      skip: 'run by tool/iphone_dart/test.sh',
    );
    return;
  }
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final template = File('assets/config_template.toml').readAsStringSync();
  const effects = MethodChannel('mai_an/audio_effects');
  late Directory dir;
  late List<MethodCall> sent;

  /// What the engine answers to punchMeter, as bridge_test.m checks it.
  late Map<String, Object?> meter;
  Map<String, Object?> heard({
    List<double> bands = const [6, 2, 0, 0],
    double limiter = -1.5,
    double headroom = -2.8,
  }) => {
    'bands': bands,
    'levels': <double>[-12, -20, -24, -40],
    'averages': <double>[-18, -22, -24, -40],
    'limiter': limiter,
    'headroom': headroom,
    'active': true,
  };
  const silent = <String, Object?>{
    'bands': <double>[],
    'levels': <double>[],
    'averages': <double>[],
    'limiter': 0.0,
    'headroom': 0.0,
    'active': false,
  };

  setUp(() {
    dir = Directory.systemTemp.createTempSync('iphone_sound');
    sent = [];
    meter = silent;
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(effects, (call) async {
      sent.add(call);
      return call.method == 'punchMeter' ? meter : null;
    });
    // The player and its audio session, with nothing behind them.
    for (final name in [
      'com.ryanheise.just_audio.methods',
      'com.ryanheise.audio_session',
      'com.ryanheise.av_audio_session',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Object? last(String method) =>
      sent.lastWhere((c) => c.method == method).arguments;
  Map<Object?, Object?> punch() => last('punchSet')! as Map<Object?, Object?>;
  List<Object?> gains() => last('setGains')! as List<Object?>;
  Map<String, Object?> saved() => TomlDocument.parse(
    File(ConfigStore(dir.path).path).readAsStringSync(),
  ).toMap();

  /// The page with [eq]'s preset (off when null) and Punch, on the
  /// iPhone's own player class.
  Future<void> open(
    WidgetTester tester, {
    String? eq,
    bool punch = true,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 2400 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    late ConfigController config;
    late LibraryController library;
    late AudioPlayerHandler handler;
    await tester.runAsync(() async {
      File(ConfigStore(dir.path).path)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(template);
      config = await ConfigController.load(
        ConfigStore(dir.path, template: () async => template),
      );
      await config.update({
        'dsp': {'equalizer_enabled': eq != null, 'active_preset': eq ?? 'Flat'},
        'punch': {'enabled': punch, 'headroom_db': 3.0, 'ease': 0.5},
      });
      library = LibraryController(
        () => LibraryRepository.open('${dir.path}/library.db', writable: true),
      );
      await library.load();
      handler = AudioPlayerHandler();
    });
    final player = PlayerController(
      backend: handler,
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => [],
    );
    addTearDown(player.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: SettingsScreen(
          initial: SettingsPage.audio,
          deps: SettingsDeps(
            dataDir: dir.path,
            config: config,
            library: library,
            player: ValueNotifier(player),
            haptics: Haptics(const HapticsConfig(enabled: false)),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Holds Compare; [then] looks at it while it is held.
  Future<void> compare(WidgetTester tester, void Function() then) async {
    final hold = await tester.startGesture(
      tester.getCenter(find.text('Hold to compare')),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Playing without effects'), findsOneWidget);
    then();
    await hold.up();
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// The page away, so its meter stops asking.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('Headroom and Between hits are there and reach the engine', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Punch fine tuning'));
    await tester.pump(const Duration(seconds: 1));
    for (final (title, key, tomlKey) in [
      ('Headroom', 'headroomDb', 'headroom_db'),
      ('Between hits', 'ease', 'ease'),
    ]) {
      final (min, max) = kPunchRanges[tomlKey]!;
      final tile = find.widgetWithText(SettingsSliderTile, title);
      expect(tile, findsOneWidget, reason: title);
      await tester.ensureVisible(tile);
      await tester.pump(const Duration(seconds: 1));
      final slider = find.descendant(of: tile, matching: find.byType(Slider));
      // All the way right, then all the way left.
      for (final (dx, want) in [(500.0, max), (-800.0, min)]) {
        await tester.drag(slider, Offset(dx, 0));
        await tester.pump();
        expect(punch()[key], want, reason: '$title to the engine');
        // Written a moment later, in real time.
        Object? kept() => (saved()['punch']! as Map)[tomlKey];
        for (var i = 0; i < 100 && kept() != want; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(kept(), want, reason: '$title in the settings file');
      }
      expect(
        find.descendant(of: tile, matching: find.text('Off')),
        findsOneWidget,
      );
    }
    await close(tester);
  });

  testWidgets('Compare plays the plain song as loud as the equalizer', (
    tester,
  ) async {
    await open(tester, eq: 'Rock', punch: false);
    final rock = eqPresetBands('Rock', const {});
    final louder = eqLoudnessDb(rock);
    expect(louder, greaterThan(0.5));
    await compare(tester, () {
      expect(gains(), hasLength(kEqBands));
      expect(gains(), everyElement(closeTo(louder, 1e-9)));
      expect(punch()['enabled'], isFalse);
    });
    expect(gains(), rock);
    await close(tester);
  });

  testWidgets('Compare counts what Punch adds, from the meter', (tester) async {
    await open(tester);
    meter = heard(bands: [6, 5, 4, 2], limiter: 0, headroom: -1);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 45));
    }
    final own = PunchLoudness();
    final config = PunchConfig.fromToml(saved()['punch']);
    own.add((await MaianNative.punchMeter())!, config);
    expect(own.db, greaterThan(1));
    await compare(tester, () {
      expect(gains(), everyElement(closeTo(own.db, 1e-6)));
      expect(punch()['enabled'], isFalse);
    });
    expect(gains(), everyElement(0));
    expect(punch()['enabled'], isTrue);
    await close(tester);
  });

  testWidgets('the graph and its numbers follow the meter', (tester) async {
    expect(await MaianNative.punchMeter(), isNotNull);
    meter = heard();
    final m = (await MaianNative.punchMeter(
      window: const Duration(milliseconds: 45),
    ))!;
    expect((last('punchMeter')! as Map)['windowMs'], 45);
    expect(m.bands, [6, 2, 0, 0]);
    expect(m.levels, [-12, -20, -24, -40]);
    expect(m.averages, [-18, -22, -24, -40]);
    expect((m.limiterDb, m.headroomDb, m.active), (-1.5, -2.8, true));

    await open(tester);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 45));
    }
    expect(
      find.text('Turned down 2.8 dB for headroom · Limiter -1.5 dB'),
      findsOneWidget,
    );
    meter = silent;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 45));
    }
    expect(find.text('Play something to see it work.'), findsOneWidget);
    await close(tester);
  });
}
