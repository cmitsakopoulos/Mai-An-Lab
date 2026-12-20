import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/battery_check.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;

import 'notice_log.dart';

void main() {
  late Directory tmp;
  late Prefs prefs;
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('battery_check_');
    prefs = Prefs(tmp.path);
    await prefs.load();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('restricted: one card with Fix, never again', () async {
    final log = NoticeLog.start();
    var opened = 0;
    final c = BatteryCheck(
      prefs,
      restricted: () async => true,
      openSettings: () async => opened++,
    );
    await c.check();
    await c.check();
    expect(log.posted, hasLength(1));
    expect(log.posted.single.button, 'Fix');
    expect(log.posted.single.key, 'battery-restricted');
    log.press('Fix');
    expect(opened, 1);
  });

  test('not restricted, or unknown: nothing', () async {
    final log = NoticeLog.start();
    await BatteryCheck(prefs, restricted: () async => false).check();
    await BatteryCheck(prefs, restricted: () async => null).check();
    await BatteryCheck(prefs, restricted: () => throw Exception('x')).check();
    expect(log.posted, isEmpty);
    expect(prefs.getBool(BatteryCheck.shownKey), isFalse);
  });
}
