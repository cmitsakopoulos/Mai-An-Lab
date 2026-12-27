import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, SongCopy, SongLyrics;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/art_hero.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/player/ui/player_controls.dart';
import 'package:mai_an_lab/player/ui/player_menus.dart';
import 'package:mai_an_lab/player/ui/queue_sheet.dart';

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

/// The full player's controls: lyrics, plays on and the queue in equal shares;
/// quality in a pill at Plays on. Quality and plays on open one menu each.
void main() {
  testWidgets(
    'lyrics, the quality and plays-on menus, and the modes in the queue',
    (tester) async {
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
        CopyChoice(
          flac,
          flac.label,
          '1 kB · Studio Mac · streams',
          false,
          null,
        ),
        CopyChoice(far, far.label, '1 kB · Box · streams', false, 'Box is off'),
      ];
      p.chooseCopy = (path, c) async => chosen.add('$path ${c.title}');
      p.playPlaces = () => [
        (name: 'This phone', detail: 'Plays here', here: true, why: null),
        (name: 'Studio Mac', detail: 'Companion', here: false, why: 'Not yet'),
      ];

      final lyricsAsked = <String>[];
      p.lyricsOf = (path, {force = false}) async {
        lyricsAsked.add(path);
        return SongLyrics.fromText(
          '[00:00.00]First line\n[00:30.00]Second line',
          source: 'lrclib',
        );
      };
      await tester.binding.setSurfaceSize(const Size(400, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(home: NowPlaying(player: p)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Five buttons on one circle around play, an equal angle apart.
      final hub = tester.getCenter(find.byType(PlayButton));
      final spokes = [
        for (final i in [
          Icons.skip_previous_rounded,
          Icons.lyrics_outlined,
          Icons.speaker_group_outlined,
          Icons.queue_music_rounded,
          Icons.skip_next_rounded,
        ])
          tester.getCenter(find.byIcon(i)) - hub,
      ];
      for (final (i, s) in spokes.indexed) {
        expect(s.distance, closeTo(spokes.first.distance, .5));
        final angle = math.pi * (1 + i / 4);
        expect(
          (s - Offset.fromDirection(angle, s.distance)).distance,
          lessThan(1),
        );
      }
      // Read aloud: play and its neighbours first, then the places.
      final aloud = [
        for (final n in tester.semantics.simulatedAccessibilityTraversal())
          n.label.isEmpty ? n.tooltip : n.label,
      ];
      expect(aloud.sublist(aloud.indexOf('Previous')), [
        'Previous',
        'Pause',
        'Next',
        'Lyrics',
        'Plays on',
        'Quality: MP3 320',
        'Queue',
      ]);
      // The quality is at the top right of Plays on, clear of its icon and
      // of the queue's.
      final quality = tester.getRect(find.byType(QualityButton));
      final cover = tester.getRect(find.byType(ArtHero));
      final playsOn = tester.getRect(find.byIcon(Icons.speaker_group_outlined));
      final queue = tester.getRect(find.byIcon(Icons.queue_music_rounded));
      expect(quality.left - playsOn.right, inInclusiveRange(2, 8));
      expect(
        tester.getCenter(find.text('MP3 320')).dy,
        lessThan(playsOn.center.dy),
      );
      expect(quality.bottom, lessThan(queue.top));
      expect(quality.right, lessThanOrEqualTo(cover.right));
      expect(quality.height, greaterThanOrEqualTo(34));
      // The dots end where the seek bar does, and open the song's menu.
      final dots = tester.getCenter(find.byIcon(Icons.more_vert_rounded));
      expect(dots.dx, closeTo(cover.right, 4));
      await tester.tapAt(dots);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();
      expect(find.text('Lyrics'), findsOneWidget);

      // Lyrics take the artwork's place; the line playing is lit.
      await tester.runAsync(() async {
        await tester.tap(find.byIcon(Icons.lyrics_outlined));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(lyricsAsked, ['/m/1.mp3']);
      expect(find.text('First line'), findsOneWidget);
      expect(find.text('Second line'), findsOneWidget);
      expect(find.text('Timed lyrics · from LRCLIB'), findsOneWidget);
      // A tap on a line plays from there.
      await tester.runAsync(() async {
        await tester.tap(find.text('Second line'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(p.position.value.inSeconds, 30);
      await tester.tap(find.byIcon(Icons.lyrics_rounded));
      await tester.pumpAndSettle();
      expect(find.text('First line'), findsNothing, reason: 'the art again');

      expect(find.text('MP3 320'), findsOneWidget, reason: 'the copy playing');

      // Quality: the copies, the one playing ticked, one greyed with why.
      await tester.tap(find.byType(QualityButton));
      await tester.pumpAndSettle();
      expect(find.text('Play this song from'), findsOneWidget);
      expect(find.text('FLAC 24/96'), findsOneWidget);
      expect(find.textContaining('Box is off'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(find.text('For this play only.'), findsOneWidget);
      await tester.tap(find.text('FLAC 16/96'));
      await tester.pumpAndSettle();
      expect(
        find.text('Play this song from'),
        findsOneWidget,
        reason: 'greyed: no-op',
      );
      await tester.tap(find.text('FLAC 24/96'));
      await tester.pumpAndSettle();
      expect(chosen, ['/m/1.mp3 FLAC 24/96']);

      // Plays on: this phone ticked, a Companion greyed with why.
      await tester.tap(find.byIcon(Icons.speaker_group_outlined));
      await tester.pumpAndSettle();
      expect(find.text('Plays on'), findsNWidgets(2));
      expect(find.text('Studio Mac'), findsOneWidget);
      expect(find.textContaining('Not yet'), findsOneWidget);
      Navigator.of(tester.element(find.text('Studio Mac'))).pop();
      await tester.pumpAndSettle();

      // Shuffle, Auto-Play and repeat are with the queue.
      Finder inQueue(IconData icon) => find.descendant(
        of: find.byType(QueueSheet),
        matching: find.byIcon(icon),
      );
      await tester.tap(find.text('Queue'));
      await tester.pumpAndSettle();
      // A tap on Shuffle lights its side; another goes back to the queue.
      await tester.runAsync(() async {
        await tester.tap(inQueue(Icons.shuffle_rounded).first);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(p.shuffle, isTrue);
      await tester.runAsync(() async {
        await tester.tap(inQueue(Icons.shuffle_rounded).first);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(p.shuffle, isFalse);

      // While one is on, the Queue button says so.
      await tester.runAsync(() async {
        await tester.tap(inQueue(Icons.repeat_rounded));
        await p.settled;
      });
      Navigator.of(tester.element(find.byType(QueueSheet))).pop();
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.repeat_one_rounded), findsOneWidget);
      await tester.runAsync(() async {
        await p.flush();
      });
      p.dispose();
    },
  );
}
