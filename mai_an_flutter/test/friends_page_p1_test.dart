// PLAN_FRIENDS P1 Flutter UI tests: invite creation with 1d/7d/until-revoked
// lifetime & label, Invitations list with Regenerate/Revoke, optional always-
// visible safety code (preview, approval, friend detail), and Connection check.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    if (action == 'invite' || action == 'invite/regenerate') {
      return {
        ...state,
        'link': 'maian://friend?v=1&t=${'1' * 32}&d=${'a' * 64}&r=e30',
        'invite': {
          'id': 'inv2',
          'label': body['label'] ?? 'For Chris',
          'expires_at': body['ttl_days'] == 0
              ? 0
              : DateTime.now().millisecondsSinceEpoch + 7 * 86400000,
          'never_expires': body['ttl_days'] == 0,
          'cap': 3,
        },
      };
    }
    return state;
  }
}

void main() {
  final ownId = 'a' * 64;
  final friendId = 'b' * 64;
  final code = friendSafetyCode(ownId, friendId);

  testWidgets('Invite someone lets user choose label and 1d / 7d / until turned off', (
    tester,
  ) async {
    final f = _FakeFriends({
      'available': true,
      'running': true,
      'name': 'Raul House',
      'identity': ownId,
      'has_always_on': true,
      'endpoint': {
        'online': true,
        'home_relay': 'https://euc1-1.relay.n0.iroh.link/',
      },
      'friends': const [],
      'invites': const [],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FriendsGroup(friends: f)),
      ),
    );
    await tester.pump();

    // Live connection footer appears cleanly with region label (no raw IP).
    expect(find.textContaining('Mai An relay (Europe)'), findsOneWidget);

    await tester.tap(find.text('Add a friend'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invite someone'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('invite-label')),
      'For Chris',
    );
    await tester.tap(find.byKey(const ValueKey('invite-ttl')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Until turned off'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('invite-create-confirm')));
    await tester.pumpAndSettle();

    expect(f.acts, hasLength(1));
    expect(f.acts.single.$1, 'invite');
    expect(f.acts.single.$2, {'ttl_days': 0, 'label': 'For Chris'});
    expect(find.text('Invitation · For Chris'), findsOneWidget);
    expect(find.textContaining('your computer answers'), findsOneWidget);
    expect(find.text('Share…'), findsOneWidget);
    expect(find.text('Copy link'), findsOneWidget);
    expect(find.text('New link'), findsOneWidget);
    expect(find.text('Turn off'), findsOneWidget);
  });

  testWidgets('Invitations list supports Revoke and Regenerate', (tester) async {
    final exp = DateTime.now().millisecondsSinceEpoch + 5 * 86400000;
    final f = _FakeFriends({
      'available': true,
      'running': true,
      'name': 'Raul House',
      'identity': ownId,
      'has_always_on': false,
      'endpoint': {'online': true},
      'friends': const [],
      'invites': [
        {
          'id': 'inv1',
          'label': 'For Ana',
          'expires_at': exp,
          'never_expires': false,
          'cap': 3,
          'state': 'active',
          'active': true,
          'uses': 1,
          'link': 'maian://friend?v=1&t=${'2' * 32}&d=${'a' * 64}&r=e30',
        },
      ],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FriendsGroup(friends: f)),
      ),
    );
    await tester.pump();

    expect(find.text('For Ana'), findsOneWidget);
    expect(find.textContaining('1 request (cap 3)'), findsOneWidget);

    await tester.tap(find.text('For Ana'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Turn off'));
    await tester.pumpAndSettle();

    expect(f.acts.last.$1, 'invite/revoke');
    expect(f.acts.last.$2, {'id': 'inv1'});
  });

  testWidgets('Approval tile and friend detail show safety code, multi-use warning, and connection check', (
    tester,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final f = _FakeFriends({
      'available': true,
      'running': true,
      'name': 'Raul House',
      'identity': ownId,
      'endpoint': {
        'online': true,
        'home_relay': 'https://euc1-1.relay.n0.iroh.link/',
      },
      'invites': const [],
      'friends': [
        {
          'identity': friendId,
          'name': 'Chris',
          'household': 'Chris House',
          'state': 'pendingIn',
          'via': 'inv1',
          'via_label': 'For Chris',
          'via_uses': 2,
          'safety_code': code,
          'grants': const {'cards': true},
        },
        {
          'identity': 'c' * 64,
          'name': 'Maya',
          'household': 'Maya House',
          'state': 'friend',
          'safety_code': friendSafetyCode(ownId, 'c' * 64),
          'grants': const {'cards': true},
          'roster_devices': [
            {
              'key': 'd' * 64,
              'role': 'companion',
              'last_dial': {'at': now - 120000, 'ms': 45, 'result': 'ok'},
            },
          ],
        },
      ],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FriendsGroup(friends: f)),
      ),
    );
    await tester.pump();

    expect(find.textContaining('via “For Chris”'), findsOneWidget);
    expect(find.textContaining('More than one household used this link'), findsOneWidget);
    expect(find.textContaining(code), findsOneWidget);

    // Open friend detail sheet for Maya: check safety code + Connection check.
    await tester.tap(find.textContaining('Maya'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('friend-safety-code')), findsOneWidget);
    expect(find.text('CONNECTION'), findsOneWidget);
    expect(find.textContaining('Computer · 2 min ago: answered'), findsOneWidget);
  });

  testWidgets('FriendInvitePreview displays optional symmetric safety code', (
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
      token: '3' * 32,
      device: 'e' * 64,
    ).toUri();
    final f = _FakeFriends({
      'available': true,
      'identity': ownId,
      'name': 'Raul House',
      'friends': const [],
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

    final expectedCode = friendSafetyCode(ownId, roster.identity);
    expect(find.byKey(const ValueKey('preview-safety-code')), findsOneWidget);
    expect(find.text(expectedCode), findsOneWidget);
  });

  testWidgets('Paste a link extracts embedded maian://friend URI from share text', (
    tester,
  ) async {
    final rawLink = 'maian://friend?v=1&t=${'4' * 32}&d=${'a' * 64}&r=e30';
    final shareText = 'Add me as a friend on Mai An (for 7 days): $rawLink';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.getData') {
          return <String, Object?>{'text': shareText};
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final f = _FakeFriends({
      'available': true,
      'running': true,
      'name': 'Raul House',
      'identity': ownId,
      'friends': const [],
      'invites': const [],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FriendsGroup(friends: f)),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Add a friend'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste a link'));
    await tester.pumpAndSettle();

    // Clipboard share text pre-fills the extracted clean URI.
    expect(find.text(rawLink), findsOneWidget);
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(f.acts, hasLength(1));
    expect(f.acts.single.$1, 'add');
    expect(f.acts.single.$2, {'link': rawLink});
  });
}
