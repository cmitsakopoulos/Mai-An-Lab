// PLAN_FRIENDS P2 Flutter UI tests: waiting-for-peer state with Check now and
// one-tap Cancel request, failed pendingOut with Dismiss, mutual-link preview
// offering Accept directly, and PhoneFriends.syncArrived() quiet delivery.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRole;
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_lab/settings/friend_invite_preview.dart';
import 'package:mai_an_lab/settings/friends_page.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';

class _NoLogins implements HouseholdLoginBridge {
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeFriends extends PhoneFriends {
  _FakeFriends(Map<String, Object?> initial)
    : super(
        repository: () => null,
        logins: _NoLogins(),
        pref: (_) => null,
        savePref: (_, _) async {},
        lib: () => null,
      ) {
    state = initial;
  }

  final acts = <(String, Map<String, Object?>)>[];

  @override
  Future<void> tick() async {}

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    acts.add((action, body));
    if (action == 'accept') return {...state, 'accepted': true, 'delivered': true};
    return state;
  }
}

void main() {
  final ownId = 'a' * 64;
  final friendId = 'b' * 64;

  testWidgets('pendingOut waiting_peer shows Check now and one-tap Cancel request', (
    tester,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final f = _FakeFriends({
      'available': true,
      'running': true,
      'name': 'Raul House',
      'identity': ownId,
      'endpoint': {'online': true},
      'invites': const [],
      'friends': [
        {
          'identity': friendId,
          'name': 'Chris',
          'household': 'Chris House',
          'state': 'pendingOut',
          'pending_status': 'waiting_peer',
          'ask': {
            'first': now - 180000,
            'last': now - 120000,
            'tries': 2,
            'last_error': 'offline',
          },
          'grants': const {'cards': true},
        },
        {
          'identity': 'c' * 64,
          'name': 'OldInvite',
          'household': 'OldInvite',
          'state': 'pendingOut',
          'pending_status': 'failed',
          'ask': {
            'first': now - 180000,
            'last': now - 60000,
            'tries': 1,
            'failed': 'revoked',
          },
          'grants': const {'cards': true},
        },
      ],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FriendsGroup(friends: f)),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Request not delivered yet'), findsOneWidget);
    expect(find.textContaining('retrying automatically'), findsOneWidget);
    expect(find.text('Check now'), findsOneWidget);
    expect(find.text('Cancel request'), findsOneWidget);
    expect(find.textContaining('turned this invitation off'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);

    await tester.tap(find.text('Check now'));
    await tester.pumpAndSettle();
    expect(f.acts.last.$1, 'retry');
    expect(f.acts.last.$2, {'identity': friendId});

    await tester.tap(find.text('Cancel request'));
    await tester.pumpAndSettle();
    expect(f.acts.last.$1, 'cancel');
    expect(f.acts.last.$2, {'identity': friendId});
  });

  testWidgets('mutual-link preview offers Accept directly when peer is already pendingIn', (
    tester,
  ) async {
    final other = await FriendIdentity.generate();
    final roster = await Roster.sign(
      other,
      name: 'Chris House',
      version: 1,
      devices: [RosterDevice(key: 'e' * 64, role: DeviceRole.companion)],
    );
    final link = FriendInvite(
      roster: roster,
      token: '5' * 32,
      device: 'e' * 64,
    ).toUri();

    final f = _FakeFriends({
      'available': true,
      'identity': ownId,
      'name': 'Raul House',
      'friends': [
        {
          'identity': roster.identity,
          'name': 'Chris House',
          'state': 'pendingIn',
        },
      ],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FriendInvitePreview(friends: f, link: link),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }

    expect(
      find.textContaining('already asked to be friends'),
      findsOneWidget,
    );
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Send request'), findsNothing);

    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();
    expect(f.acts, hasLength(1));
    expect(f.acts.single.$1, 'accept');
    expect(f.acts.single.$2, {'identity': roster.identity});
  });

  testWidgets('preview allows fresh link when prior pendingOut failed', (
    tester,
  ) async {
    final other = await FriendIdentity.generate();
    final roster = await Roster.sign(
      other,
      name: 'Chris House',
      version: 1,
      devices: [RosterDevice(key: 'e' * 64, role: DeviceRole.companion)],
    );
    final link = FriendInvite(
      roster: roster,
      token: '7' * 32,
      device: 'e' * 64,
    ).toUri();

    final f = _FakeFriends({
      'available': true,
      'identity': ownId,
      'name': 'Raul House',
      'friends': [
        {
          'identity': roster.identity,
          'name': 'Chris House',
          'state': 'pendingOut',
          'pending_status': 'failed',
        },
      ],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FriendInvitePreview(friends: f, link: link)),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }

    expect(find.text('Send request'), findsOneWidget);
    expect(find.text('Already listed in Friends.'), findsNothing);
  });

  test('PhoneFriends.syncArrived never throws without a library', () async {
    final f = _FakeFriends({'starting': true});
    await f.syncArrived();
  });
}
