import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_lab/settings/friend_invitation.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';

class _Phone extends Fake implements PhoneFriends {
  @override
  bool previewing = false;
  int reads = 0;
  int writes = 0;
  String? held;
  @override
  Future<Map<String, Object?>> inspect() async {
    reads++;
    return {
      'friends': [
        if (held != null) {'identity': held},
      ],
      'relay_only': true,
    };
  }

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    writes++;
    return {};
  }
}

String fresh(int n) {
  final r = Random.secure();
  return hex(List.generate(n, (_) => r.nextInt(256)));
}

void main() {
  late FriendInvite invite;
  setUp(() async {
    final key = fresh(32);
    final roster = await Roster.sign(
      await FriendIdentity.generate(),
      name: '••••••',
      version: 1,
      devices: [RosterDevice(key: key, role: DeviceRole.companion)],
    );
    invite = FriendInvite(roster: roster, token: fresh(12), device: key);
  });
  test(
    'v1 requires the exact fields, device membership and a valid signature',
    () async {
      final link = invite.toUri();
      expect(await verifiedInvitation(link) != null, isTrue);
      final bad = Roster.fromJson({...invite.roster.toJson(), 'version': 2})!;
      final pair = 'maian://pair?v=1&id=${fresh(32)}&s=${fresh(16)}';
      expect(P2pPairCode.parse(pair) != null, isTrue);
      expect(P2pPairCode.parse(link) == null, isTrue);
      for (final item in [
        pair,
        link.replaceFirst('v=1', 'v=2'),
        link.replaceFirst('t=', 't=zz'),
        link.replaceFirst('d=${invite.device}&', ''),
        link.replaceFirst(invite.device!, fresh(32)),
        link.replaceFirst('friend?', 'friend/other?'),
        '$link&v=1',
        '$link#test',
        '$link&x=2',
        'maian://friend?v=1&d=bad&t=%zz&r=a',
        'x' * 32769,
        FriendInvite(
          roster: bad,
          token: invite.token,
          device: invite.device,
        ).toUri(),
      ]) {
        expect(await verifiedInvitation(item) == null, isTrue);
      }
    },
  );
  testWidgets(
    'small screen, 2x, explicit paste, preview and cancel are read-only',
    (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final phone = _Phone();
      var reads = 0;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            reads++;
            return {'text': invite.toUri()};
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => reviewFriend(context, phone),
                child: const Text('Review'),
              ),
            ),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
        ),
      );
      Future<void> tap(String s) async {
        await t.ensureVisible(find.text(s));
        await t.pumpAndSettle();
        await t.tap(find.text(s));
        await t.pumpAndSettle();
      }

      await tap('Review');
      expect(reads, 0);
      await tap('Paste');
      expect(reads, 1);
      await tap('Preview');
      expect(phone.reads, 1);
      expect(find.text('Send request'), findsOneWidget);
      await t.ensureVisible(find.text('Send request'));
      await t.pumpAndSettle();
      expect(find.text('Send request').hitTestable(), findsOneWidget);
      await tap('Cancel');
      expect(phone.writes, 0);
      expect(phone.previewing, isFalse);
      phone.held = invite.roster.identity;
      await tap('Review');
      await tap('Paste');
      await tap('Preview');
      expect(find.text('Send request'), findsNothing);
      expect(find.textContaining('Already listed'), findsOneWidget);
      expect(phone.writes, 0);
    },
  );
}
