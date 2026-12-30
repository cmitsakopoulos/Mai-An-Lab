// The long-press menu for a song: quick buttons, groups that fold open,
// Delete from library on its own.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/track_menu.dart';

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

    for (final q in ['Select', 'Play Next', 'Queue', 'Radio', 'Playlist']) {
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
    expect(find.text('Play Next'), findsNothing); // the sheet closed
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
    // Kept: the folded line says so.
    expect(find.text('Always kept'), findsOneWidget);
    await tester.tap(find.text('Play Next'));
    await tester.pumpAndSettle();
    expect(ran, ['next']);
  });
}
