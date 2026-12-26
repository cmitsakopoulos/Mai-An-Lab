// Renders the iPhone's Connection ⓘ sheet, before (the text up to 5.3's
// first push) and after, light and dark, at 1× and 2× text. The test host
// isn't iOS, so the sheet is opened directly with each text.
//
//   QUALITY_UX_OUT=/tmp/q flutter test tool/ios_info_capture.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/settings/settings_kit.dart';
import 'package:mai_an_lab/settings/sync_hub.dart';
import 'package:mai_an_lab/ui/tokens.dart';

final _out = Platform.environment['QUALITY_UX_OUT'] ?? Directory.systemTemp.createTempSync('quality_ux_').path;
final _shot = GlobalKey();

const _before =
    'Connect over Wi-Fi, or enable Personal Hotspot over USB and enter the '
    'Mac’s iPhone USB address under Manual IP Connection.';

Future<void> _fonts() async {
  final base = Platform.environment['FLUTTER_ROOT']!;
  ByteData font(String f) => ByteData.sublistView(
    File('$base/bin/cache/artifacts/material_fonts/$f').readAsBytesSync(),
  );
  for (final family in [
    'Roboto',
    '.AppleSystemUIFont',
    'CupertinoSystemText',
    'CupertinoSystemDisplay',
  ]) {
    final f = FontLoader(family);
    for (final w in ['Regular', 'Medium', 'Bold', 'Black']) {
      f.addFont(Future.value(font('Roboto-$w.ttf')));
    }
    await f.load();
  }
  await (FontLoader(
    'MaterialIcons',
  )..addFont(Future.value(font('MaterialIcons-Regular.otf')))).load();
}

void main() {
  setUpAll(_fonts);
  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      for (final (name, text) in [
        ('before', _before),
        ('after', iosConnectionInfo),
        ('metered_after', iosMeteredWords),
      ]) {
        final tag = 'info_iOS_${brightness.name}_390x${scale}_$name';
        testWidgets(tag, (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(390, 844);
          addTearDown(tester.view.reset);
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
                  body: Builder(
                    builder: (context) => Center(
                      child: TextButton(
                        onPressed: () => showSettingsInfo(
                          context,
                          title: name.startsWith('metered')
                              ? 'Streaming'
                              : 'Connection',
                          info: text,
                        ),
                        child: const Text('open'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            final b =
                _shot.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final img = await b.toImage(pixelRatio: 2);
            final png = await img.toByteData(format: ui.ImageByteFormat.png);
            File('$_out/$tag.png')
              ..createSync(recursive: true)
              ..writeAsBytesSync(png!.buffer.asUint8List());
          });
          await tester.pumpWidget(const SizedBox());
          debugDefaultTargetPlatformOverride = null;
        });
      }
    }
  }
}
