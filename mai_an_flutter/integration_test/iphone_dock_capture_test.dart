// Simulator captures of the iPhone dock over a busy Search landing, through
// the app's own entry point (startApp) with a synthetic library: invented
// artists and songs, generated tones, seeded play counts.
//
// The host script (tool/iphone_dock_capture.sh) takes each screenshot or
// changes a simulator setting when this prints `DOCKCAP:<step>`, then writes
// `<step>.done` in DOCK_CAPTURE_DIR. The same file runs on the build before
// the change, where the pull and the accessibility channel do nothing.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/main.dart' as app;
import 'package:mai_an_lab/onboarding/onboarding.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:path_provider/path_provider.dart';

const _handshake = String.fromEnvironment(
  'DOCK_CAPTURE_DIR',
  defaultValue: '/tmp/mai-an-dock-capture',
);

const _artists = [
  'Harbour Lights',
  'Mirela Costa',
  'The Paper Engines',
  'Nadia Velour',
  'Quiet Cartographers',
  'Sol de Agosto',
  'Owen Marsh',
  'Lumen Choir',
  'Static Orchard',
  'Ines Arroyo',
];
const _genres = [
  'Indie Pop',
  'Flamenco Pop',
  'Grunge',
  'Electronic',
  'Ambient',
];
const _songs = [
  'Northern Static',
  'Late Ferry Home',
  'Paper Moons',
  'Salt in the Wires',
  'Under Sodium Light',
  'Small Hours',
  'Verano Lento',
  'Cartography',
  'Signal Fires',
  'Blue Corridor',
  'Glasshouse',
  'Low Tide Radio',
  'Ember & Echo',
  'Second Window',
  'Orchard Hum',
  'A Room Upstairs',
  'Coastline Prayer',
  'Neon Psalm',
  'Brass Weather',
  'Drift Atlas',
  'Kite Season',
  'Copper Rain',
  'Hollow Bloom',
  'Night Bus 44',
  'Paloma Gris',
  'Saltwater Choir',
  'Static Garden',
  'Long Exposure',
  'Waking Field',
  'Harbour Song',
];

/// A mono 16-bit WAV tone, quiet, [seconds] long.
Uint8List _tone(double hz, int seconds) {
  const rate = 22050;
  final n = rate * seconds;
  final b = ByteData(44 + n * 2);
  void ascii(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  b.setUint32(4, 36 + n * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  b
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  b.setUint32(40, n * 2, Endian.little);
  for (var i = 0; i < n; i++) {
    final v = (math.sin(2 * math.pi * hz * i / rate) * 900).round();
    b.setInt16(44 + i * 2, v, Endian.little);
  }
  return b.buffer.asUint8List();
}

Future<void> _seed() async {
  final data = await app.resolveDataDir();
  final docs = await getApplicationDocumentsDirectory();
  final music = Directory('${docs.path}/Synthetic')..createSync();
  final paths = <String>[];
  for (var i = 0; i < _songs.length; i++) {
    final f = File('${music.path}/${(i + 1).toString().padLeft(2, '0')}.wav');
    // The songs played here are long enough to stay playing; the rest are
    // short but real files.
    f.writeAsBytesSync(_tone(220 + 20.0 * i, i < 4 ? 240 : 1));
    paths.add(f.path);
  }
  String q(String s) => s.replaceAll("'", "''");
  final seed = <String>[
    'INSERT INTO artists (id, name) VALUES '
        '${[for (var i = 0; i < _artists.length; i++) "(${i + 1}, '${q(_artists[i])}')"].join(', ')}',
    'INSERT INTO albums (id, artist_id, title, genre) VALUES '
        '${[for (var i = 0; i < _artists.length; i++) "(${i + 1}, ${i + 1}, 'Collected ${i + 1}', '${_genres[i % _genres.length]}')"].join(', ')}',
    'INSERT INTO tracks (album_id, title, track_num, path, added_date, '
        'duration) VALUES '
        '${[for (var i = 0; i < _songs.length; i++) "(${i % _artists.length + 1}, '${q(_songs[i])}', ${i + 1}, '${q(paths[i])}', ${100 + i}, ${i < 4 ? 240 : 1})"].join(', ')}',
    'INSERT INTO play_counts (track_path, count, last_played) VALUES '
        '${[for (var i = 0; i < _songs.length; i++) "('${q(paths[i])}', ${40 - i}, ${2000 - i})"].join(', ')}',
    for (var i = 0; i < _songs.length; i++)
      'INSERT INTO playback_history (track_path, played_at, event) '
          'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n '
          "WHERE i < ${40 - i}) SELECT '${q(paths[i])}', 1000 + i, "
          "'completed' FROM n",
  ];
  final repo = await LibraryRepository.open(
    '$data/library.db',
    writable: true,
    fletSeed: [for (final s in seed) (s, const [])],
  );
  await repo.close();
  File(onboardedMarkerPath(data)).writeAsStringSync('synthetic');
  File(AppConfig.pathFor(data))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(
      '[general]\nstartup_page = "Search"\n\n'
      '[landing]\nnew_releases = false\n',
    );
}

Future<void> _host(String step) async {
  final done = File('$_handshake/$step.done');
  if (done.existsSync()) done.deleteSync();
  // ignore: avoid_print
  print('DOCKCAP:$step');
  for (var i = 0; i < 400 && !done.existsSync(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('iPhone dock over busy Search', (t) async {
    await _seed();
    await app.startApp();
    Future<void> wait([int ms = 1200]) async {
      await Future<void>.delayed(Duration(milliseconds: ms));
      await t.pump();
    }

    for (
      var i = 0;
      i < 60 && find.text('Most Listened Tracks').evaluate().isEmpty;
      i++
    ) {
      if (i == 10) await t.tap(find.text('Search').last);
      await wait(500);
    }
    expect(find.text('Most Listened Tracks'), findsWidgets);
    await wait(2500);
    await _host('01-search-idle');

    // Play the top song from its row, then let the list sit with busy rows
    // under the dock.
    await t.tap(find.text('Northern Static').first);
    await wait(2500);
    final list = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .evaluate()
        .map((e) => e.widget)
        .first;
    final scroll = find.byWidget(list);
    await t.drag(scroll, const Offset(0, -420));
    await wait(1500);
    await _host('02-playing');

    // Paused on the player itself.
    final pause = find.descendant(
      of: find.byType(MiniPlayer),
      matching: find.byIcon(Icons.pause_rounded),
    );
    if (pause.evaluate().isNotEmpty) await t.tap(pause.first);
    // Kept 8 s after a touch on it, then 1.5 s of grace and the slide.
    await wait(3000);
    await _host('03a-paused-just-tapped');
    await wait(8500);
    await _host('03-paused');

    // The deliberate pull up from the tab bar (does nothing before).
    final tab = find.text('Library').last;
    final g = await t.startGesture(t.getCenter(tab));
    for (var i = 0; i < 8; i++) {
      await g.moveBy(const Offset(0, -12));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await wait(800);
    await _host('04-pulled-up');

    // Playing again, with Increase Contrast, then Reduce Transparency (sent
    // the way the Runner sends it), then in light appearance.
    final play = find.descendant(
      of: find.byType(MiniPlayer),
      matching: find.byIcon(Icons.play_arrow_rounded),
    );
    if (play.evaluate().isNotEmpty) await t.tap(play.first);
    await wait(1500);
    await _host('host-contrast-on');
    await wait(1500);
    await _host('05-playing-increase-contrast');
    await _host('host-contrast-off');
    await wait(800);
    await _sendReduceTransparency(true);
    await wait(1200);
    await _host('06-playing-reduce-transparency');
    await _sendReduceTransparency(false);
    await _host('host-light');
    await wait(2000);
    await _host('07-playing-light');
    await _host('host-dark');
    await wait(1000);
  });
}

Future<void> _sendReduceTransparency(bool on) async =>
    // As the Runner sends it: the platform side of the channel.
    ServicesBinding.instance.channelBuffers.push(
      'mai_an/accessibility',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('reduceTransparency', on),
      ),
      (_) {},
    );
