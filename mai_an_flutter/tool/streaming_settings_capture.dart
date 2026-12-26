// Renders Settings → Devices & Sync → Streaming (5.3 stream quality) to
// PNGs for review, on Android and iOS, light and dark, narrow and large
// text, with the switch off (the dropdown shows) and on. A fake computer
// (test/sync_fakes.dart) and a temporary HOME-free prefs folder only.
//
//   QUALITY_UX_OUT=/tmp/q flutter test tool/streaming_settings_capture.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show StreamCache, StreamQuality;
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/settings/sync_hub.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/app_sync_host.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import '../test/sync_fakes.dart';

final _out = Platform.environment['QUALITY_UX_OUT'] ?? Directory.systemTemp.createTempSync('quality_ux_').path;
final _shot = GlobalKey();

class _Clock extends Stopwatch {
  _Clock(this.binding) : _t0 = binding.clock.now();
  final TestWidgetsFlutterBinding binding;
  final DateTime _t0;
  @override
  Duration get elapsed => binding.clock.now().difference(_t0);
}

Future<void> _fonts() async {
  final base = Platform.environment['FLUTTER_ROOT']!;
  for (final family in [
    'Roboto',
    '.AppleSystemUIFont',
    'CupertinoSystemText',
    'CupertinoSystemDisplay',
  ]) {
    final f = FontLoader(family);
    for (final w in ['Regular', 'Medium', 'Bold', 'Black']) {
      f.addFont(
        Future.value(
          ByteData.sublistView(
            File(
              '$base/bin/cache/artifacts/material_fonts/Roboto-$w.ttf',
            ).readAsBytesSync(),
          ),
        ),
      );
    }
    await f.load();
  }
  await (FontLoader('MaterialIcons')..addFont(
        Future.value(
          ByteData.sublistView(
            File(
              '$base/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
            ).readAsBytesSync(),
          ),
        ),
      ))
      .load();
}

Future<void> _save(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final b = _shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await b.toImage(pixelRatio: 2);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    File('$_out/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(png!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(_fonts);
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      if (platform == TargetPlatform.android &&
          brightness == Brightness.light) {
        continue;
      }
      for (final (size, scale) in [
        (const Size(390, 844), 1.0),
        (const Size(320, 568), 1.0),
        (const Size(390, 844), 2.0),
      ]) {
        for (final originals in [false, true]) {
          final tag =
              'settings_${platform.name}_${brightness.name}_'
              '${size.width.toInt()}x${scale}_'
              '${originals ? 'originals' : 'metered'}';
          testWidgets(tag, (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = size;
            addTearDown(tester.view.reset);
            final dir = Directory.systemTemp.createTempSync('q_ux_set');
            NotificationBridge.instance = RecordingBridge();
            final mac = FakeMac();
            final nav = GlobalKey<NavigatorState>();
            final host = AppSyncHost(
              prefs: Prefs(dir.path),
              navigator: nav,
              onSnack: (text, {icon, color}) {},
              library: LibraryController(() => throw UnimplementedError()),
              queue: FakeTransferQueue(),
            );
            host
              ..savePref('companion_sync_enabled', true)
              ..savePref('companion_paired_token', 'tok')
              ..savePref('companion_paired_host', mac.host)
              ..savePref('companion_paired_port', mac.port)
              ..savePref('companion_paired_name', mac.name);
            final m = host.manager = CompanionSyncManager(
              host,
              clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
              listenerFactory: (f) => FakeListener(f, []),
              localIp: () async => '192.0.2.20',
              sweep: (ip, port) async => const [],
              deviceName: () async => 'iPhone',
              clock: _Clock(tester.binding),
            );
            final prefs = <String, Object?>{
              StreamQuality.originalsPref: '$originals',
            };
            m.streamer = SongStreamer(
              cache: StreamCache(dir),
              copies: (_) async => [],
              devices: () => [],
              metered: () async => true,
              pref: (k) => prefs[k],
              savePref: (k, v) async => prefs[k] = v,
            );
            await tester.pumpWidget(
              RepaintBoundary(
                key: _shot,
                child: MaterialApp(
                  navigatorKey: nav,
                  debugShowCheckedModeBanner: false,
                  theme: Tokens.theme(brightness: brightness),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.linear(scale)),
                    child: child!,
                  ),
                  home: Scaffold(body: SyncHubGroup(manager: m)),
                ),
              ),
            );
            await m.handleDiscoveredServer({'ip': mac.host, 'port': mac.port});
            await tester.pumpAndSettle();
            final target = find.text('Stream originals on metered networks');
            await tester.scrollUntilVisible(
              target,
              200,
              scrollable: find.byType(Scrollable).first,
            );
            await tester.drag(
              find.byType(Scrollable).first,
              const Offset(0, -120),
            );
            await tester.pumpAndSettle();
            await _save(tester, tag);
            if (!originals) {
              await tester.tap(find.text('Quality on metered networks'));
              await tester.pumpAndSettle();
              await _save(tester, '${tag}_dropdown');
              await tester.tapAt(const Offset(4, 4));
              await tester.pumpAndSettle();
            }
            await m.stop();
            await tester.pump(const Duration(seconds: 20));
            await tester.pumpWidget(const SizedBox());
            dir.deleteSync(recursive: true);
            debugDefaultTargetPlatformOverride = null;
          });
        }
      }
    }
  }
}
