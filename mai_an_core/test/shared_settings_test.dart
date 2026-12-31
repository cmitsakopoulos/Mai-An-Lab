import 'package:mai_an_core/shared_settings.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  test('a choice travels to the other device, and the newest wins', () {
    final a = Dev('a', seed: 1), b = Dev('b', seed: 2);
    addTearDown(a.close);
    addTearDown(b.close);
    void meet() {
      pull(b, a);
      pull(a, b);
    }

    final sa = SharedSettings(a.cat), sb = SharedSettings(b.cat);
    expect(sb.read(SharedSetting.accent), isNull);
    expect(sa.write(SharedSetting.accent, '#2ec4b6'), isTrue);
    expect(sa.write(SharedSetting.accent, '#2EC4B6'), isFalse);
    meet();
    expect(sb.read(SharedSetting.accent), '#2EC4B6');

    sb.write(SharedSetting.accent, '#0A84FF');
    sb.write(SharedSetting.defaultQuality, '');
    meet();
    expect(sa.read(SharedSetting.accent), '#0A84FF');
    expect(sa.read(SharedSetting.defaultQuality), '');
    expect(
      sa.clockOf(SharedSetting.accent),
      sb.clockOf(SharedSetting.accent),
    );
  });

  test('only real choices are kept', () {
    expect(SharedSetting.accent.parse('blue'), isNull);
    expect(SharedSetting.librarySort.parse('duration'), isNull);
    expect(SharedSetting.librarySort.parse('track'), 'track');
    for (final (_, hex) in kAccentChoices) {
      expect(SharedSetting.accent.parse(hex), hex);
    }
  });

  test('what a phone does with its own setting and the household\'s', () {
    SharedStep step(
      String here, {
      SharedMark? last,
      String? household,
      String? clock,
    }) => sharedSettingStep(
      SharedSetting.librarySort,
      here: here,
      last: last,
      household: household,
      clock: clock,
    );
    expect(step('date'), SharedStep.nothing, reason: 'nobody chose it');
    expect(step('album'), SharedStep.publish);
    expect(step('date', household: 'album', clock: '1'), SharedStep.apply);
    expect(
      step('track', household: 'album', clock: '1'),
      SharedStep.apply,
      reason: 'the first time the household wins',
    );
    const seen = (value: 'album', clock: '1');
    expect(
      step('date', last: seen, household: 'album', clock: '1'),
      SharedStep.publish,
    );
    expect(
      step('album', last: seen, household: 'artist', clock: '2'),
      SharedStep.apply,
    );
    expect(
      step('album', last: seen, household: 'album', clock: '2'),
      SharedStep.nothing,
    );
    expect(
      step('album', last: seen, clock: '3'),
      SharedStep.nothing,
      reason: 'a newer version chose something unknown here',
    );
  });
}
