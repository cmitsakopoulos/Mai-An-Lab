import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/notification_health.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/search/search_cards.dart';

void main() {
  late Directory dir;
  late ({bool enabled, List<String> off})? state;
  late int asked;
  late int opened;
  late bool grant;

  AppNotifications make() => AppNotifications(
    read: () async => state,
    askPermission: () async {
      asked++;
      if (grant) state = (enabled: true, off: const <String>[]);
      return grant;
    },
    openSettings: () async => opened++,
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('notif_health');
    state = (enabled: true, off: const <String>[]);
    asked = 0;
    opened = 0;
    grant = false;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('on: no card', () async {
    final h = make();
    await h.check();
    expect(h.blocked, isFalse);
    expect(h.showCard, isFalse);
  });

  test('app off: card, and Turn on asks for the permission', () async {
    state = (enabled: false, off: const <String>[]);
    final h = make();
    await h.check();
    expect(h.showCard, isTrue);
    expect(h.summary, 'Notifications are off for Mai An');
    grant = true;
    await h.turnOn();
    expect(asked, 1);
    expect(opened, 0);
    expect(h.blocked, isFalse);
  });

  test('a refused permission opens settings', () async {
    state = (enabled: false, off: const <String>[]);
    final h = make();
    await h.check();
    await h.turnOn();
    expect(asked, 1);
    expect(opened, 1);
  });

  test('channels off: names them, Turn on opens settings', () async {
    state = (enabled: true, off: const ['Problems', 'Task Results']);
    final h = make();
    await h.check();
    expect(h.summary, 'Problems and Task Results notifications are off');
    await h.turnOn();
    expect(asked, 0);
    expect(opened, 1);
  });

  test('Close is kept for this version; a missed message reopens', () async {
    state = (enabled: false, off: const <String>[]);
    final prefs = Prefs(dir.path);
    await prefs.load();
    final h = make()..attach(prefs);
    await h.check();
    h.close();
    expect(h.showCard, isFalse);

    final again = make()..attach(prefs);
    await again.check();
    expect(again.showCard, isFalse);

    again.missed();
    expect(again.showCard, isTrue);
    final third = make()..attach(prefs);
    await third.check();
    expect(third.showCard, isTrue);
    // Let the pending prefs write land before the folder goes.
    await prefs.set('flush', true);
  });

  test('missed does nothing while notifications are on', () async {
    final h = make();
    await h.check();
    h.missed();
    expect(h.showCard, isFalse);
  });

  testWidgets('Home card: Turn on and Close', (tester) async {
    state = (enabled: true, off: const ['Problems']);
    final h = make();
    await h.check();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotificationsOffBanner(health: h)),
      ),
    );
    expect(find.text('Problems notifications are off'), findsOneWidget);
    await tester.tap(find.text('Turn on'));
    await tester.pump();
    expect(opened, 1);
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    expect(find.text('Turn on'), findsNothing);
  });
}
