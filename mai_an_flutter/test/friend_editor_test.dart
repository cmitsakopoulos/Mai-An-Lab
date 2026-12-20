import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/settings/friends_page.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/ui/app_switch.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _NoLogins implements HouseholdLoginBridge {
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Friends extends PhoneFriends {
  _Friends()
    : super(
        repository: () => null,
        logins: _NoLogins(),
        pref: (_) => null,
        savePref: (_, _) async {},
        lib: () => null,
      ) {
    state = {
      'name': 'Test household',
      'friends': [friend],
    };
  }

  final friend = <String, Object?>{
    'identity': 'test-id',
    'name': 'River',
    'state': 'friend',
    'grants': <String, Object?>{'cards': true},
  };
  final actions = <Map<String, Object?>>[];
  Completer<void>? grantDelay;

  @override
  Future<void> tick() async {}

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    actions.add({action: body});
    if (action == 'grants') {
      await grantDelay?.future;
      (friend['grants'] as Map<String, Object?>).addAll(
        {...body}..remove('identity'),
      );
    } else if (action == 'rename') {
      friend['name'] = body['name'];
    }
    notifyListeners();
    return state;
  }
}

const _small = (size: Size(320, 568), top: 20.0, bottom: 0.0);
const _notched = (size: Size(393, 852), top: 59.0, bottom: 34.0);
typedef _Phone = ({Size size, double top, double bottom});

void _keyboard(WidgetTester tester, _Phone phone, double height) {
  tester.view
    ..padding = FakeViewPadding(
      top: phone.top,
      bottom: height == 0 ? phone.bottom : 0,
    )
    ..viewInsets = FakeViewPadding(bottom: height);
}

Future<_Friends> _open(WidgetTester tester, _Phone phone) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = phone.size
    ..viewPadding = FakeViewPadding(top: phone.top, bottom: phone.bottom);
  addTearDown(tester.view.reset);
  _keyboard(tester, phone, 0);
  final f = _Friends();
  await tester.pumpWidget(
    MaterialApp(
      theme: Tokens.theme(),
      home: Scaffold(body: FriendsGroup(friends: f)),
    ),
  );
  await tester.tap(find.text('River'));
  await tester.pumpAndSettle();
  return f;
}

final _sheet = find.byType(BottomSheet);
final _field = find.byType(TextField);
final _scroll = find.descendant(
  of: _sheet,
  matching: find.byType(SingleChildScrollView),
);

Future<void> _swipeAway(WidgetTester tester, _Phone phone) async {
  final start = tester.getRect(_sheet).topCenter + const Offset(0, 12);
  final drag = await tester.startGesture(start);
  await drag.moveBy(const Offset(0, 30));
  await tester.pump();
  await drag.moveBy(Offset(0, phone.size.height * .55));
  await tester.pump();
  final y = tester.getTopLeft(_sheet).dy;
  expect(y, greaterThan(phone.size.height / 2));
  await drag.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 30));
  expect(tester.getTopLeft(_sheet).dy, greaterThan(y));
  await tester.pumpAndSettle();
  expect(_sheet, findsNothing);
  expect(tester.testTextInput.isVisible, isFalse);
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  for (final phone in [_small, _notched]) {
    testWidgets(
      'Handle stays above the keyboard and below status bar on ${phone.size}',
      (tester) async {
        final f = await _open(tester, phone);
        expect(tester.getTopLeft(_sheet).dy, greaterThanOrEqualTo(phone.top));
        expect(tester.getTopLeft(find.text('NAME')).dy, greaterThan(phone.top));
        await tester.enterText(_field, '  Sky  ');
        _keyboard(tester, phone, 270);
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isTrue);
        expect(
          tester.getBottomLeft(_scroll).dy,
          lessThanOrEqualTo(phone.size.height - 270),
        );
        expect(_field.hitTestable(), findsOneWidget);
        await _swipeAway(tester, phone);
        _keyboard(tester, phone, 0);
        await tester.pumpAndSettle();
        expect(find.text('Sky').hitTestable(), findsOneWidget);
        expect(f.actions, [
          {
            'rename': {'identity': 'test-id', 'name': 'Sky'},
          },
        ]);
      },
      variant: ios,
    );

    testWidgets(
      'Scrolling dismisses keyboard and leaves handle usable on ${phone.size}',
      (tester) async {
        final f = await _open(tester, phone);
        await tester.enterText(_field, 'Sky');
        _keyboard(tester, phone, 270);
        await tester.pumpAndSettle();
        await tester.dragFrom(
          tester.getRect(_scroll).bottomCenter - const Offset(0, 15),
          const Offset(0, -130),
        );
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isFalse);
        _keyboard(tester, phone, 0);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('See my taste'));
        await tester.tap(find.text('See my taste'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Remove friend'));
        await tester.pumpAndSettle();
        expect(find.text('Remove friend').hitTestable(), findsOneWidget);
        expect(_field.hitTestable(), findsNothing);
        await _swipeAway(tester, phone);
        expect(find.text('Sky').hitTestable(), findsOneWidget);
        expect(f.actions, [
          {
            'grants': {'identity': 'test-id', 'taste': true},
          },
          {
            'rename': {'identity': 'test-id', 'name': 'Sky'},
          },
        ]);
        expect(f.friend['grants'], {'cards': true, 'taste': true});
        await tester.tap(find.text('Sky'));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(_field).controller!.text, 'Sky');
        final switches = find.descendant(
          of: _sheet,
          matching: find.byType(AppSwitch),
        );
        expect(tester.widget<AppSwitch>(switches.last).value, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(_sheet, findsNothing);
        expect(f.actions, hasLength(2));
      },
      variant: ios,
    );
  }

  testWidgets(
    'A short drag cancels and tapping the pinned handle dismisses once',
    (tester) async {
      final f = await _open(tester, _notched);
      final handle = find.descendant(
        of: _sheet,
        matching: find.bySemanticsLabel('Dismiss'),
      );
      expect(tester.getSize(handle).height, greaterThanOrEqualTo(44));
      await tester.enterText(_field, '  ');
      await tester.drag(handle, const Offset(0, 90));
      await tester.pumpAndSettle();
      expect(_field.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(_sheet).dy, _notched.top);
      await tester.tap(handle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getTopLeft(_sheet).dy, greaterThan(_notched.top));
      await tester.pumpAndSettle();
      expect(_sheet, findsNothing);
      expect(find.text('River').hitTestable(), findsOneWidget);
      expect(f.actions, isEmpty);
    },
    variant: ios,
  );

  testWidgets(
    'Popping during a pending permission change retains the rename',
    (tester) async {
      final f = await _open(tester, _notched);
      f.grantDelay = Completer<void>();
      await tester.enterText(_field, 'Sky');
      _keyboard(tester, _notched, 300);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send me songs and presets'));
      await tester.pumpAndSettle();
      if (Theme.of(tester.element(_sheet)).platform == TargetPlatform.iOS) {
        expect(tester.testTextInput.isVisible, isFalse);
      }
      _keyboard(tester, _notched, 0);
      await tester.pumpAndSettle();
      await tester.tap(find.text('See my whole song list'));
      await tester.pumpAndSettle();
      await _swipeAway(tester, _notched);
      expect(f.actions, hasLength(1));
      f.grantDelay!.complete();
      await tester.pumpAndSettle();
      expect(f.friend['grants'], {'cards': false, 'library': true});
      expect(f.actions, [
        {
          'grants': {'identity': 'test-id', 'cards': false},
        },
        {
          'grants': {'identity': 'test-id', 'library': true},
        },
        {
          'rename': {'identity': 'test-id', 'name': 'Sky'},
        },
      ]);
      expect(find.text('Sky').hitTestable(), findsOneWidget);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
