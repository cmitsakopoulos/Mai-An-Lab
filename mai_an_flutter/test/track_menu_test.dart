// The long-press menu for a song: quick buttons, groups that fold open,
// Delete from library on its own.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/track_menu.dart';
import 'package:mai_an_lab/ui/format_card.dart';

const _track = Track(
  id: 1,
  path: '/music/a.flac',
  title: 'A Song',
  artist: 'An Artist',
  album: 'An Album',
  duration: 200,
  format: 'flac',
);

void main() {
  Future<BuildContext> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SizedBox.expand())),
    );
    return tester.element(find.byType(Scaffold));
  }

  testWidgets('groups fold open one at a time; actions run after closing', (
    tester,
  ) async {
    final ran = <String>[];
    final ctx = await pump(tester);
    showTrackMenu(
      ctx,
      _track,
      (
        select: () => ran.add('select'),
        playNext: () => ran.add('next'),
        addToQueue: () => ran.add('queue'),
        startRadio: null,
        addToPlaylist: () => ran.add('playlist'),
        removeFromDevice: () => ran.add('remove'),
        deleteFromLibrary: () => ran.add('delete'),
      ),
      sendLabel: 'Send to Studio',
      send: () => ran.add('send'),
      sendToFriend: () => ran.add('friend'),
      keep: () => ran.add('keep'),
      convert: () => ran.add('convert'),
    );
    await tester.pumpAndSettle();

    for (final q in ['Play next', 'Queue', 'Playlist', 'Radio', 'Select']) {
      expect(find.text(q), findsOneWidget, reason: q);
    }
    expect(find.text('Delete from library'), findsOneWidget);
    // Folded: the group's line lists what's inside.
    expect(find.text('Send to Studio · Send to a friend'), findsOneWidget);
    expect(find.text('Send to Studio'), findsNothing);
    expect(find.text('Remove from this device'), findsNothing);

    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(find.text('Send to Studio'), findsOneWidget);
    expect(find.text('Send to a friend…'), findsOneWidget);
    // The row that opened doesn't light up; its chevron answers.
    expect(
      Theme.of(tester.element(find.text('Share'))).splashFactory,
      NoSplash.splashFactory,
    );

    // Opening the other group folds this one.
    await tester.tap(find.text('On this phone'));
    await tester.pumpAndSettle();
    expect(find.text('Send to Studio'), findsNothing);
    expect(find.text('Always keep on this phone'), findsOneWidget);
    expect(find.text('Convert…'), findsOneWidget);
    await tester.tap(find.text('Remove from this device'));
    await tester.pumpAndSettle();
    expect(ran, ['remove']);
    expect(find.text('Play next'), findsNothing); // the sheet closed
  });

  testWidgets('a group with one entry is a plain row; a quick button runs', (
    tester,
  ) async {
    final ran = <String>[];
    final ctx = await pump(tester);
    showTrackMenu(
      ctx,
      _track,
      (
        select: null,
        playNext: () => ran.add('next'),
        addToQueue: null,
        startRadio: null,
        addToPlaylist: null,
        removeFromDevice: null,
        deleteFromLibrary: null,
      ),
      sendLabel: 'Send to Studio',
      send: () => ran.add('send'),
      kept: true,
      keep: () => ran.add('keep'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Share'), findsNothing);
    expect(find.text('Send to Studio'), findsOneWidget);
    expect(find.text('Stop always keeping'), findsOneWidget);
    // What can't be done isn't there.
    for (final no in [
      'Select',
      'Remove from this device',
      'Delete from library',
    ]) {
      expect(find.text(no), findsNothing, reason: no);
    }
    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();
    expect(ran, ['next']);
  });

  testWidgets('a song that streams: the same menu, with Download', (
    tester,
  ) async {
    final ran = <String>[];
    final ctx = await pump(tester);
    Future<void> menu({bool canGet = true, bool downloading = false}) async {
      showTrackMenu(
        ctx,
        Track(
          id: -1,
          path: '',
          songUid: 'u1',
          title: 'A Song',
          artist: 'An Artist',
          album: 'An Album',
          duration: 200,
          format: 'flac',
          onPhone: false,
          canGet: canGet,
          place: 'On Studio · Music',
        ),
        (
          select: () => ran.add('select'),
          playNext: () => ran.add('next'),
          addToQueue: () => ran.add('queue'),
          startRadio: null,
          addToPlaylist: () => ran.add('playlist'),
          removeFromDevice: null,
          deleteFromLibrary: () => ran.add('delete'),
        ),
        bring: (
          cancels: downloading,
          line: canGet ? '4.6 MB' : 'Archive (not connected)',
          run: canGet ? () => ran.add('download') : null,
          as: !canGet || downloading
              ? null
              : (
                  now: FormatProfile.opus192,
                  usual: FormatProfile.opus192,
                  offers: [
                    FormatProfile.original,
                    ...FormatProfile.smallerFormats,
                  ],
                  says: (f) => f == FormatProfile.original
                      ? 'FLAC 16/44.1 · 950 kbps · 29.6 MB'
                      : 'about ${f.bitrateKbps! ~/ 40} MB',
                  run: (f) => ran.add(f.wire),
                ),
        ),
        edit: () => ran.add('edit'),
      );
      await tester.pumpAndSettle();
    }

    await menu();
    for (final q in [
      'Play next',
      'Queue',
      'Playlist',
      'Download to this phone',
      '4.6 MB',
      'Opus 192',
      'Select',
      'Edit',
      'Delete from library',
    ]) {
      expect(find.text(q), findsOneWidget, reason: q);
    }
    expect(find.text('Radio'), findsNothing);
    expect(find.text('On this phone'), findsNothing);
    // Where it is is not said while it can come: the card is as any song's.
    expect(find.textContaining('On Studio'), findsNothing);
    await tester.tap(find.text('Download to this phone'));
    await tester.pumpAndSettle();
    expect(ran, ['download']);

    // The dropdown at its end: another quality for this song.
    await menu();
    expect(find.byType(FormatCard), findsNothing);
    await tester.tap(find.text('Opus 192'));
    await tester.pumpAndSettle();
    expect(ran, ['download'], reason: 'opening it downloads nothing');
    expect(find.text('Default'), findsOneWidget);
    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();
    expect(find.textContaining('950 kbps'), findsOneWidget);
    await tester.tap(find.text('MP3'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('320'));
    await tester.pumpAndSettle();
    expect(ran, ['download'], reason: 'choosing downloads nothing');
    await tester.tap(find.text('Download as MP3 320'));
    await tester.pumpAndSettle();
    expect(ran, ['download', 'mp3_320k']);
    ran.removeLast();

    await menu(downloading: true);
    expect(find.text('Opus 192'), findsNothing);
    expect(find.text('Cancel download'), findsOneWidget);
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(ran, ['download', 'edit']);

    await menu(canGet: false);
    expect(find.text('Archive (not connected)'), findsOneWidget);
    await tester.tap(find.text('Download to this phone'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(ran, ['download', 'edit']);
  });
}
