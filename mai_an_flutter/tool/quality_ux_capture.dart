// Renders the 5.3 streaming-quality screens to PNGs for review: Now
// playing's quality button and its menu, in the states the streamer can
// put them in, on Android and iOS, light and dark, narrow and large text.
// Synthetic data only; nothing touches a network, an account or a device.
//
//   QUALITY_UX_OUT=/tmp/q flutter test tool/quality_ux_capture.dart
//
// Text is drawn in Roboto from the Flutter SDK (SF isn't loadable here),
// so the type is close to, not exactly, the iPhone's.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, FormatProfile, SongCopy, StreamQuality;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/player/ui/player_menus.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import '../test/fake_backend.dart';

final _out = Platform.environment['QUALITY_UX_OUT'] ?? Directory.systemTemp.createTempSync('quality_ux_').path;

SongCopy _copy(int id, String codec, {bool here = false, int? bits}) =>
    SongCopy.fromRow({
      'id': id,
      'song_id': 1,
      'dev': here ? 'phone' : 'mac',
      'device_name': here ? 'iPhone' : 'Studio Mac',
      'path': '/m/$id.$codec',
      'location': 'Music',
      'kind': here ? 'phone' : 'folder',
      'loc_uid': 'loc',
      'codec': codec,
      'bit_depth': bits,
      'sample_rate': bits == null ? null : 96000,
      'bitrate': bits == null ? 320 : null,
      'size': 48000000,
    }, here: 'phone');

/// One state of the streamer, as the player sees it.
typedef _State = ({
  String name,
  StreamQuality quality,
  bool relayed,
  bool metered,
  String? playingAs,
});

final _states = <_State>[
  (
    name: 'setting_metered',
    quality: const StreamQuality(),
    relayed: false,
    metered: true,
    playingAs: 'AAC 320',
  ),
  (
    name: 'pick_aac192',
    quality: const StreamQuality(pick: FormatProfile.aac192),
    relayed: false,
    metered: true,
    playingAs: 'AAC 192',
  ),
  (
    name: 'pick_cd',
    quality: const StreamQuality(pick: FormatProfile.cd),
    relayed: false,
    metered: false,
    playingAs: 'CD (FLAC 16/44.1)',
  ),
  (
    name: 'relay_only',
    quality: const StreamQuality(),
    relayed: true,
    metered: false,
    playingAs: 'AAC 256',
  ),
];

Future<void> _fonts() async {
  final base = Platform.environment['FLUTTER_ROOT']!;
  for (final family in ['Roboto', '.AppleSystemUIFont', '.SF UI Text', 'CupertinoSystemText', 'CupertinoSystemDisplay', '.SF Pro Text', '.SF Pro Display']) {
    final f = FontLoader(family);
    for (final w in ['Regular', 'Medium', 'Bold', 'Black']) {
      final file = File(
        '$base/bin/cache/artifacts/material_fonts/Roboto-$w.ttf',
      );
      f.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
    }
    await f.load();
  }
  final icons = FontLoader('MaterialIcons')
    ..addFont(
      Future.value(
        ByteData.sublistView(
          File(
            '$base/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
          ).readAsBytesSync(),
        ),
      ),
    );
  await icons.load();
}

final _shot = GlobalKey();

Future<void> _save(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final b = _shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await b.toImage(pixelRatio: 2);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    final f = File('$_out/$name.png')..createSync(recursive: true);
    f.writeAsBytesSync(png!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(_fonts);

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      // Android stays dark (the theme picker is iOS-only).
      if (platform == TargetPlatform.android &&
          brightness == Brightness.light) {
        continue;
      }
      for (final (size, scale) in [
        (const Size(390, 844), 1.0),
        (const Size(320, 568), 1.0),
        (const Size(390, 844), 2.0),
      ]) {
        for (final s in _states) {
          final tag =
              '${platform.name}_${brightness.name}_'
              '${size.width.toInt()}x${scale}_${s.name}';
          testWidgets(tag, (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = size;
            addTearDown(tester.view.reset);
            final dir = Directory.systemTemp.createTempSync('q_ux');
            late PlayerController p;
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
                path: '/m/1.flac',
                title: 'Hyperballad',
                artist: 'Björk',
                album: 'Post',
                duration: 300,
                format: 'flac',
              );
              await p.playTrack(t, context: const [t]);
              await p.settled;
            });
            final flac = _copy(2, 'flac', bits: 24);
            final mp3 = _copy(3, 'mp3');
            p.copyChoices = (path) async => [
              CopyChoice(
                flac,
                flac.label,
                '48 MB · Studio Mac · streams'
                '${s.playingAs == null ? '' : '\nPlaying as ${s.playingAs}'}',
                true,
                null,
              ),
              CopyChoice(mp3, mp3.label, '48 MB · Box · streams', false, null),
            ];
            p.chooseCopy = (path, c) async {};
            p.qualityMenu = (path) async =>
                s.quality.menu(relayed: s.relayed, metered: s.metered);
            p.pickQuality = (path, f) async {};
            p.playPlaces = () => [
              (name: 'This phone', detail: 'Plays here', here: true, why: null),
            ];
            await tester.pumpWidget(
              RepaintBoundary(
                key: _shot,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: Tokens.theme(brightness: brightness),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.linear(scale)),
                    child: child!,
                  ),
                  home: Scaffold(
                    body: SafeArea(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: MiniPlayer(player: p),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.tap(find.text('Hyperballad'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 160));
            await tester.pumpAndSettle();
            final q = find.byType(QualityButton);
            await tester.ensureVisible(q);
            await tester.pumpAndSettle();
            await _save(tester, '${tag}_player');
            await tester.tap(q);
            await tester.pumpAndSettle();
            await _save(tester, '${tag}_menu');
            await tester.runAsync(() async {
              await p.flush();
            });
            p.dispose();
            dir.deleteSync(recursive: true);
            await tester.pumpWidget(const SizedBox());
            debugDefaultTargetPlatformOverride = null;
          });
        }
      }
    }
  }
}
