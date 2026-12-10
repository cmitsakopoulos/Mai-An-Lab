import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show CopyChoice, SongCopy;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';

import 'fake_backend.dart';

SongCopy copy(int id, String codec, {bool here = false, int? bits}) =>
    SongCopy.fromRow({
      'id': id,
      'song_id': 1,
      'dev': here ? 'phone' : 'mac',
      'device_name': here ? 'Pixel' : 'Studio Mac',
      'path': '/m/$id.$codec',
      'location': 'Music',
      'kind': here ? 'phone' : 'folder',
      'loc_uid': 'loc',
      'codec': codec,
      'bit_depth': bits,
      'sample_rate': bits == null ? null : 96000,
      'bitrate': bits == null ? 320 : null,
      'size': 1000,
    }, here: 'phone');

/// 5.0 D2.7: Now playing's row is shuffle · quality · AUTO-PLAY · plays on
/// · repeat, in equal fifths; quality and plays-on open one menu.
void main() {
  testWidgets('five equal fifths; the quality and plays-on menus', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('mai_an_np');
    addTearDown(() => dir.deleteSync(recursive: true));
    late PlayerController p;
    final chosen = <String>[];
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
        path: '/m/1.mp3',
        title: 'Hyperballad',
        artist: 'Björk',
        album: 'Post',
        duration: 300,
        format: 'mp3',
      );
      await p.playTrack(t, context: const [t]);
      await p.settled;
    });
    final mp3 = copy(1, 'mp3', here: true),
        flac = copy(2, 'flac', bits: 24),
        far = copy(3, 'flac', bits: 16);
    p.copyChoices = (path) async => [
      CopyChoice(mp3, mp3.label, '1 kB · This phone', true, null),
      CopyChoice(flac, flac.label, '1 kB · Studio Mac · streams', false, null),
      CopyChoice(far, far.label, '1 kB · Box · streams', false, 'Box is off'),
    ];
    p.chooseCopy = (path, c) async => chosen.add('$path ${c.title}');
    p.playPlaces = () => [
      (name: 'This phone', detail: 'Plays here', here: true, why: null),
      (name: 'Studio Mac', detail: 'Companion', here: false, why: 'Not yet'),
    ];

    await tester.binding.setSurfaceSize(const Size(400, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: NowPlaying(player: p)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // The five, each centred in an equal fifth: equal gaps.
    final xs = [
      for (final i in [
        Icons.shuffle_rounded,
        Icons.high_quality_outlined,
        Icons.link_off_rounded,
        Icons.speaker_group_outlined,
        Icons.repeat_rounded,
      ])
        tester.getCenter(find.byIcon(i)).dx,
    ];
    final gaps = [for (var i = 1; i < 5; i++) xs[i] - xs[i - 1]];
    for (final g in gaps) {
      expect(g, moreOrLessEquals(gaps.first, epsilon: 0.5));
    }
    final ys = {
      for (final i in [Icons.shuffle_rounded, Icons.high_quality_outlined])
        tester.getCenter(find.byIcon(i)).dy,
    };
    expect(ys, hasLength(1), reason: 'one height: the icons line up');
    expect(find.text('MP3 320'), findsOneWidget, reason: 'the copy playing');
    expect(find.text('AUTO-PLAY'), findsOneWidget);
    expect(find.text('PHONE'), findsOneWidget);

    // Quality: the copies, the one playing ticked, one greyed with why.
    await tester.tap(find.byIcon(Icons.high_quality_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Play from'), findsOneWidget);
    expect(find.text('FLAC 24/96'), findsOneWidget);
    expect(find.textContaining('Box is off'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(find.text('For this play only.'), findsOneWidget);
    await tester.tap(find.text('FLAC 16/96'));
    await tester.pumpAndSettle();
    expect(find.text('Play from'), findsOneWidget, reason: 'greyed: no-op');
    await tester.tap(find.text('FLAC 24/96'));
    await tester.pumpAndSettle();
    expect(chosen, ['/m/1.mp3 FLAC 24/96']);

    // Plays on: this phone ticked, a Companion greyed with why.
    await tester.tap(find.byIcon(Icons.speaker_group_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Plays on'), findsOneWidget);
    expect(find.text('Studio Mac'), findsOneWidget);
    expect(find.textContaining('Not yet'), findsOneWidget);
    await tester.runAsync(() async {
      await p.flush();
    });
    p.dispose();
  });
}
