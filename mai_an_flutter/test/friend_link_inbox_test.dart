// PLAN_FRIENDS P0: a tapped maian://friend link on Android. FriendLinks.kt
// keeps one link in memory and says "pending"; Dart takes it once the
// library is open and shows the invitation; nothing is sent until Send.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRole;
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_lab/settings/friend_invite_preview.dart';
import 'package:mai_an_lab/sync/friend_link_inbox.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';

const _channel = FriendLinkInbox.defaultChannel;

/// FriendLinks.kt: one link in memory; `take` hands it over and empties
/// the slot; a new link only says `pending`.
class _Native {
  _Native(this.tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      if (call.method != 'take') return null;
      takes++;
      final l = slot;
      slot = null;
      return l;
    });
  }

  final WidgetTester tester;
  String? slot;
  int takes = 0;

  /// A link tapped while the app runs (onNewIntent's path).
  Future<void> tap(String link) async {
    slot = link;
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(const MethodCall('pending')),
      (_) {},
    );
  }

  /// The iPhone bridge's way: the link itself, at once.
  Future<void> preview(String link) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(MethodCall('preview', link)),
        (_) {},
      );

  void close() => tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null);
}

/// Records what the preview asks of Friends; nothing reaches a database.
class _Friends extends PhoneFriends {
  _Friends({super.ready, String? name, String identity = 'mine'})
    : super(
        repository: () => null,
        logins: _NoLogins(),
        pref: (_) => null,
        savePref: (_, _) async {},
        lib: () => null,
      ) {
    state = {
      'available': true,
      'identity': identity,
      'name': ?name,
      'friends': const [],
    };
  }

  final acts = <(String, Map<String, Object?>)>[];
  int ticks = 0;

  @override
  Future<void> tick() async => ticks++;

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    acts.add((action, body));
    if (action == 'add') return {...state, 'added': 'Ben'};
    return state;
  }
}

class _NoLogins implements HouseholdLoginBridge {
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// A real signed invitation from household [name].
Future<(String link, String identity)> _invite(String name) async {
  final id = await FriendIdentity.generate();
  final roster = await Roster.sign(
    id,
    name: name,
    version: 1,
    devices: [RosterDevice(key: 'a' * 64, role: DeviceRole.phone)],
  );
  final link = FriendInvite(
    roster: roster,
    token: '0123456789abcdef0123456789abcdef',
    device: 'a' * 64,
  ).toUri();
  return (link, roster.identity);
}

/// The app shell's wiring: the inbox opens the preview.
class _Shell extends StatefulWidget {
  const _Shell(this.friends);
  final _Friends friends;

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  late final FriendLinkInbox inbox = FriendLinkInbox(
    onLink: (link) =>
        unawaited(showFriendInvitePreview(context, widget.friends, link)),
  );

  @override
  void initState() {
    super.initState();
    unawaited(inbox.start(widget.friends.whenReady()));
  }

  @override
  void dispose() {
    inbox.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox());
}

Future<void> _settle(WidgetTester tester) async {
  // The roster's signature is checked off the fake clock.
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}

void main() {
  late String link;
  late String identity;

  setUpAll(() async => (link, identity) = await _invite('The Ben Lodge'));

  group('the inbox', () {
    testWidgets('a cold-start link waits for the library, then is taken '
        'once', (tester) async {
      final native = _Native(tester)..slot = link;
      addTearDown(native.close);
      final ready = Completer<void>();
      final got = <String>[];
      final inbox = FriendLinkInbox(onLink: got.add);
      addTearDown(inbox.dispose);
      unawaited(inbox.start(ready.future));
      await tester.pump();
      expect(native.takes, 0, reason: 'the library is still opening');
      expect(native.slot, link, reason: 'kept on the native side');
      ready.complete();
      await tester.pump();
      expect(got, [link]);
      expect(native.slot, isNull, reason: 'taking empties the slot');
    });

    testWidgets('a warm link is taken when the native side says pending', (
      tester,
    ) async {
      final native = _Native(tester);
      addTearDown(native.close);
      final got = <String>[];
      final inbox = FriendLinkInbox(onLink: got.add);
      addTearDown(inbox.dispose);
      await inbox.start(Future.value());
      expect(got, isEmpty);
      await native.tap(link);
      await tester.pump();
      expect(got, [link]);
      // The iPhone bridge's direct hand-over works too.
      await native.preview(link);
      expect(got, [link, link]);
    });

    testWidgets('pairing and other links are never shown as invitations', (
      tester,
    ) async {
      final native = _Native(tester);
      addTearDown(native.close);
      final got = <String>[];
      final inbox = FriendLinkInbox(onLink: got.add);
      addTearDown(inbox.dispose);
      await inbox.start(Future.value());
      final pair = 'maian://pair?v=1&id=${'b' * 64}&s=${'c' * 32}&n=Mac';
      await native.tap(pair);
      await native.tap('https://example.com/friend?v=1');
      await native.preview('maian://pairing');
      await tester.pump();
      expect(got, isEmpty);
      // And the other way round: a friend link is no pairing code, and a
      // pairing code is no invite.
      expect(P2pPairCode.parse(link), isNull);
      expect(P2pPairCode.parse(pair), isNotNull);
      expect(FriendInvite.parse(pair), isNull);
      // An oversized link comes over empty: shown, as damaged.
      await native.tap('');
      await tester.pump();
      expect(got, ['']);
    });

    test('no native side: starting is quiet', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final inbox = FriendLinkInbox(onLink: (_) => fail('no link'));
      await inbox.start(Future.value());
      inbox.dispose();
    });
  });

  group('the invitation', () {
    testWidgets('cold start: shown after the library opens; Cancel sends '
        'nothing', (tester) async {
      final native = _Native(tester)..slot = link;
      addTearDown(native.close);
      final ready = Completer<void>();
      final f = _Friends(ready: ready.future, name: 'Ana');
      await tester.pumpWidget(MaterialApp(home: _Shell(f)));
      await tester.pump();
      expect(find.text('Friend invitation'), findsNothing);
      expect(native.takes, 0);

      ready.complete();
      await _settle(tester);
      expect(find.text('Friend invitation'), findsOneWidget);
      expect(find.textContaining('The Ben Lodge'), findsOneWidget);
      expect(find.text('Sending as “Ana”'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Friend invitation'), findsNothing);
      expect(f.acts, isEmpty, reason: 'Cancel sends no request');
      expect(f.previewing, isFalse);
    });

    testWidgets('warm: Send asks once, with the link as tapped', (
      tester,
    ) async {
      final native = _Native(tester);
      addTearDown(native.close);
      final f = _Friends(name: 'Ana');
      await tester.pumpWidget(MaterialApp(home: _Shell(f)));
      await tester.pump();
      await native.tap(link);
      await _settle(tester);
      expect(find.text('Send request'), findsOneWidget);

      await tester.tap(find.text('Send request'));
      await tester.pumpAndSettle();
      expect(f.acts, hasLength(1));
      expect(f.acts.single.$1, 'add');
      expect(f.acts.single.$2, {'link': link});
      expect(find.text('Friend invitation'), findsNothing);
    });

    testWidgets('a household without a name names itself, then asks', (
      tester,
    ) async {
      final f = _Friends();
      await tester.pumpWidget(MaterialApp(home: _Shell(f)));
      unawaited(
        showFriendInvitePreview(tester.element(find.byType(_Shell)), f, link),
      );
      await _settle(tester);
      await tester.tap(find.text('Send request'));
      await tester.pump();
      expect(f.acts, isEmpty, reason: 'no name typed yet');
      expect(find.text('Type a name for your household'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('friend-invite-name')),
        '  The Mitsas ',
      );
      await tester.tap(find.text('Send request'));
      await tester.pumpAndSettle();
      expect([for (final a in f.acts) a.$1], ['name', 'add']);
      expect(f.acts.first.$2, {'name': 'The Mitsas'});
    });

    testWidgets('a library not open for writing is no success', (tester) async {
      final f = _NotRunning(name: 'Ana');
      await tester.pumpWidget(MaterialApp(home: _Shell(f)));
      unawaited(
        showFriendInvitePreview(tester.element(find.byType(_Shell)), f, link),
      );
      await _settle(tester);
      await tester.tap(find.text('Send request'));
      await tester.pumpAndSettle();
      expect(find.textContaining('still starting'), findsOneWidget);
      expect(find.text('Friend invitation'), findsOneWidget);
    });

    testWidgets('a refusal stays on screen in its own words', (tester) async {
      final f = _Refusing(name: 'Ana');
      await tester.pumpWidget(MaterialApp(home: _Shell(f)));
      unawaited(
        showFriendInvitePreview(tester.element(find.byType(_Shell)), f, link),
      );
      await _settle(tester);
      await tester.tap(find.text('Send request'));
      await tester.pumpAndSettle();
      expect(
        find.text(friendErrorText(const FriendProtocolError('not_open'))),
        findsOneWidget,
      );
      expect(find.text('Friend invitation'), findsOneWidget);
    });

    testWidgets('a damaged link, our own invite, one already listed: told, '
        'nothing to send', (tester) async {
      Future<void> check(_Friends f, String l, String words) async {
        await tester.pumpWidget(MaterialApp(home: _Shell(f)));
        unawaited(
          showFriendInvitePreview(tester.element(find.byType(_Shell)), f, l),
        );
        await _settle(tester);
        expect(find.text(words), findsOneWidget);
        expect(find.text('Send request'), findsNothing);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(f.acts, isEmpty);
      }

      await check(
        _Friends(name: 'Ana'),
        'maian://friend?v=1&t=zz',
        friendErrorText(const FriendProtocolError('not_an_invite')),
      );
      // A roster whose signature doesn't match its contents.
      final forged = link.replaceFirst(
        RegExp(r'&r=[^&]+$'),
        '&r=${_tamper(link)}',
      );
      await check(
        _Friends(name: 'Ana'),
        forged,
        friendErrorText(const FriendProtocolError('bad_roster')),
      );
      await check(
        _Friends(name: 'Ana', identity: identity),
        link,
        friendErrorText(const FriendProtocolError('self')),
      );
      final listed = _Friends(name: 'Ana')
        ..state = {
          'available': true,
          'identity': 'mine',
          'name': 'Ana',
          'friends': [
            {'identity': identity, 'state': 'pendingOut'},
          ],
        };
      await check(
        listed,
        link,
        friendErrorText(const FriendProtocolError('duplicate')),
      );
    });

    testWidgets('a second link never replaces one on screen', (tester) async {
      final native = _Native(tester);
      addTearDown(native.close);
      final f = _Friends(name: 'Ana');
      await tester.pumpWidget(MaterialApp(home: _Shell(f)));
      await tester.pump();
      await native.tap(link);
      await _settle(tester);
      final (other, _) =
          await tester.runAsync(() => _invite('Cy')) as (String, String);
      await native.tap(other);
      await _settle(tester);
      expect(find.text('Friend invitation'), findsOneWidget);
      expect(find.textContaining('The Ben Lodge'), findsOneWidget);
      expect(find.textContaining('Cy'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(f.acts, isEmpty);
    });
  });
}

class _Refusing extends _Friends {
  _Refusing({super.name});

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    acts.add((action, body));
    throw FriendActionRefused(
      friendErrorText(const FriendProtocolError('not_open')),
    );
  }
}

/// [link]'s roster with its name changed, the signature kept.
String _tamper(String link) {
  final r = Uri.parse(link).queryParameters['r']!;
  final json = String.fromCharCodes(
    base64Url.decode(base64Url.normalize(r)),
  ).replaceFirst('The Ben Lodge', 'The Bad Lodge');
  return base64Url.encode(json.codeUnits).replaceAll('=', '');
}

/// PhoneFriends.act when the library isn't open for writing: the state,
/// and nothing done.
class _NotRunning extends _Friends {
  _NotRunning({super.name});

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    acts.add((action, body));
    return state;
  }
}
