import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/playlist_actions.dart';
import 'package:mai_an_lab/library/playlist_page.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/together/chat_page.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _Friends extends ChangeNotifier implements PhoneFriends {
  @override
  String? chatOnScreen;
  @override
  final drafts = <String, String>{};
  @override
  final threads =
      <
        String,
        ({List<Map<String, Object?>> items, bool more, Object? stamp})
      >{};
  @override
  Map<String, Object?> state = {
    'name': 'Lab',
    'available': true,
    'friends': [
      {
        'identity': 'f1',
        'name': 'Invented Friend',
        'state': 'friend',
        'messages': true,
      },
    ],
  };
  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async => {
    if (action == 'chat')
      'thread': [
        for (var i = 0; i < 4; i++)
          {
            'key': 'm$i',
            'type': 'message',
            'out': i.isOdd,
            'at': 1766480000000 + i * 60000,
            'state': 'delivered',
            'read': true,
            'text': 'Invented words $i',
          },
      ],
  };
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// IK9: a playlist and a chat open over the shell, which keeps clear of the
/// island for its own pages only. On its side their back button, songs and
/// bubbles were under it.
void main() {
  const side = Size(874, 402);
  const insets = FakeViewPadding(left: 62, right: 62, bottom: 20);
  const upright = Size(402, 874);
  const uprightInsets = FakeViewPadding(top: 62, bottom: 34);

  void screen(WidgetTester t, Size size, FakeViewPadding inset) {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = inset
      ..viewPadding = inset;
    addTearDown(t.view.reset);
  }

  Future<void> playlist(WidgetTester t) async {
    final dir = Directory.systemTemp.createTempSync('iphone_playlist');
    late LibraryRepository repo;
    late int id;
    await t.runAsync(() async {
      repo = await LibraryRepository.open(
        '${dir.path}/library.db',
        writable: true,
        fletSeed: [
          ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
          (
            "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
            const [],
          ),
          (
            'INSERT INTO tracks (album_id, title, track_num, path, '
                "added_date, duration) VALUES (1, 'Song A', 1, '/m/1.flac', "
                "1, 200), (1, 'Song B', 2, '/m/2.flac', 2, 200)",
            const [],
          ),
        ],
      );
      id = await repo.createPlaylist('Calm');
      await repo.addTracksToPlaylist(id, ['/m/1.flac', '/m/2.flac']);
    });
    final lib = LibraryController(() async => repo);
    final browse = BrowseController(lib, views: LibraryView.values);
    final player = ValueNotifier<PlayerController?>(null);
    await t.runAsync(lib.load);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      browse.dispose();
      lib.dispose();
      player.dispose();
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      dir.deleteSync(recursive: true);
    });
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: PlaylistPage(
          actions: PlaylistActions(browse: browse, player: player),
          playlistId: id,
        ),
      ),
    );
    for (var i = 0; i < 20 && find.text('Song B').evaluate().isEmpty; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
    await t.pumpAndSettle();
  }

  Future<void> chat(WidgetTester t) async {
    final friends = _Friends();
    addTearDown(friends.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: ChatPage(
          friends: friends,
          identity: 'f1',
          name: 'Invented Friend',
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  /// Every word and icon on screen: how far left and right they go.
  (double, double) edges(WidgetTester t) {
    var left = double.infinity, right = 0.0;
    for (final e
        in find
            .byWidgetPredicate((w) => w is RichText || w is EditableText)
            .hitTestable()
            .evaluate()) {
      final box = e.renderObject! as RenderBox;
      final r = box.localToGlobal(Offset.zero) & box.size;
      if (r.left < left) left = r.left;
      if (r.right > right) right = r.right;
    }
    return (left, right);
  }

  for (final (name, open, shows) in [
    ('playlist', playlist, 'Song B'),
    ('chat', chat, 'Invented words 2'),
  ]) {
    testWidgets(
      '$name on its side: clear of the island',
      (t) async {
        screen(t, side, insets);
        await open(t);
        if (name == 'playlist') {
          await t.dragFrom(side.center(Offset.zero), const Offset(0, -200));
          await t.pumpAndSettle();
        }
        expect(find.text(shows).hitTestable(), findsOneWidget);
        final (left, right) = edges(t);
        expect(left, greaterThanOrEqualTo(insets.left));
        expect(right, lessThanOrEqualTo(side.width - insets.right));
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets('$name upright: nothing moves', (t) async {
      screen(t, upright, uprightInsets);
      await open(t);
      final (left, right) = edges(t);
      expect(left, lessThan(30));
      expect(right, greaterThan(upright.width - 40));
    }, variant: TargetPlatformVariant.mobile());

    testWidgets(
      '$name on its side: Android is left as it was',
      (t) async {
        screen(t, side, insets);
        await open(t);
        expect(edges(t).$1, lessThan(insets.left));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
