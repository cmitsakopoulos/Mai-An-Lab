// Build 44 review, blocker 2: a maian://friend link that cold-starts an
// onboarded iPhone reaches Dart (AppShell's first frame) while main's
// library.load() is still opening the database. The link must stay with the
// scene bridge until the repository is ready, then open the same preview;
// Cancel sends nothing.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/friend_invitation.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';

import 'support/p2p_test_library.dart';

class _Counting extends PhoneFriends {
  _Counting({
    required super.repository,
    required super.logins,
    required super.pref,
    required super.savePref,
    super.lib,
    super.ready,
  });

  int acts = 0;

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) {
    acts++;
    return super.act(action, body);
  }
}

String _fresh(int n) {
  final r = Random.secure();
  return hex(List.generate(n, (_) => r.nextInt(256)));
}

void main() {
  const links = MethodChannel('mai_an/friend_links');

  testWidgets(
    'a cold-start link waits for library.load, then previews; Cancel sends nothing',
    (t) async {
      final key = _fresh(32);
      final roster = await t.runAsync(
        () async => Roster.sign(
          await FriendIdentity.generate(),
          name: 'Fixture',
          version: 1,
          devices: [RosterDevice(key: key, role: DeviceRole.companion)],
        ),
      );
      final link = FriendInvite(
        roster: roster!,
        token: _fresh(12),
        device: key,
      ).toUri();

      // SceneDelegate's FriendURLs: one pending URL until Dart takes it.
      String? pending = link;
      var takes = 0;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(links, (
        call,
      ) async {
        if (call.method != 'take') return null;
        takes++;
        final p = pending;
        pending = null;
        return p;
      });
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          links,
          null,
        ),
      );

      final dir = Directory.systemTemp.createTempSync('cold_friend_link');
      final opening = Completer<void>();
      final prefs = <String, Object?>{};
      late final LibraryController library;
      late final _Counting phone;
      await t.runAsync(() async {
        // main.dart: `final loaded = library.load();`, not awaited before
        // runApp. The open is held here as relocateIosDocuments can hold it.
        library = LibraryController(() async {
          await opening.future;
          return LibraryRepository.open(
            '${dir.path}/library.db',
            writable: true,
          );
        });
        final loaded = library.load();
        final config = await ConfigController.load(
          ConfigStore(dir.path, template: () async => ''),
        );
        Future<void> save(String k, Object? v) async => prefs[k] = v;
        phone = _Counting(
          repository: () => library.repository,
          logins: HouseholdLoginBridge(
            repository: () => library.repository,
            settings: config,
            pref: (k) => prefs[k],
            savePref: save,
          ),
          pref: (k) => prefs[k],
          savePref: save,
          lib: () => P2pLib.open([p2pTestLibrary]),
          ready: loaded,
        );
      });
      addTearDown(() async {
        await t.runAsync(() async {
          await library.repository?.close();
          dir.deleteSync(recursive: true);
        });
      });

      late BuildContext shell;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              shell = context;
              return const Scaffold(body: Text('Library'));
            },
          ),
        ),
      );
      // AppShell's first post-frame callback, already onboarded.
      final friendLinks = FriendLinks();
      addTearDown(friendLinks.dispose);
      unawaited(friendLinks.start(shell, phone));

      Future<void> settle({bool Function()? until, int rounds = 200}) async {
        for (var i = 0; i < rounds && !(until?.call() ?? false); i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await t.pump();
        }
      }

      // The database is still opening: the link stays with the bridge.
      await settle(rounds: 25);
      expect(library.repository, isNull);
      expect(takes, 0);
      expect(pending, link);
      expect(find.textContaining('unavailable'), findsNothing);
      expect(find.text('Library'), findsOneWidget);

      opening.complete();
      bool preview() => find.text('Send request').evaluate().isNotEmpty;
      await settle(until: preview);
      expect(library.repository, isNotNull);
      expect(takes, 1);
      expect(preview(), isTrue);
      expect(find.text('Fixture'), findsWidgets);
      expect(find.textContaining('unavailable'), findsNothing);

      await t.tap(find.text('Cancel'));
      await settle(until: () => find.text('Send request').evaluate().isEmpty);
      expect(find.text('Library'), findsOneWidget);
      expect(phone.previewing, isFalse);
      expect(phone.acts, 0);
      // Read only: no friend key, no household key, nobody listed.
      expect(prefs, isEmpty);
      final local = await t.runAsync(phone.inspect);
      expect(local!['friends'], isEmpty);
    },
    skip: p2pTestSkip() != null,
  );
}
