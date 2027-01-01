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
    expect(sa.clockOf(SharedSetting.accent), sb.clockOf(SharedSetting.accent));
  });

  test('a device keeps its own, and the others can see who uses what', () {
    final a = Dev('a', seed: 1), b = Dev('b', seed: 2);
    addTearDown(a.close);
    addTearDown(b.close);
    final now = DateTime.now();
    for (final d in [a, b]) {
      d.cat.db.execute(
        "INSERT OR REPLACE INTO devices (uid, name, kind, role, seen, created) "
        "VALUES (?, ?, 'mac', 'companion', ?, 0)",
        [
          DeviceChoices(d.cat).me,
          d == a ? 'Desk' : 'Sofa',
          now.millisecondsSinceEpoch / 1000,
        ],
      );
    }
    void meet() {
      pull(b, a);
      pull(a, b);
    }

    const s = SharedSetting.librarySort;
    SharedSettings(a.cat).write(s, 'album');
    final ca = DeviceChoices(a.cat), cb = DeviceChoices(b.cat);
    meet();
    cb.keepOwn(s, 'artist');
    cb.tell(DeviceChoices.metered, 'opus_192k');
    DeviceIcons(a.cat).pick(cb.me, 'tv');
    meet();

    // The household's choice isn't touched by it.
    expect(SharedSettings(a.cat).read(s), 'album');
    final on = SettingsAcross.fromJson(settingsAcross(a.cat).toJson());
    expect(on.here!.uid, ca.me);
    expect(on.together(s.key).map((d) => d.uid), [ca.me]);
    final (who, what) = on.apart(s.key, 'album').single;
    expect((who.uid, who.icon, what), (cb.me, 'tv', 'artist'));
    expect(on.apart(DeviceChoices.metered, 'original').single.$2, 'opus_192k');
    expect(on.apart(DeviceChoices.wifi, 'original'), isEmpty);
    // A computer has nothing Jarvis would change.
    expect(on.apart(SharedSetting.jarvis.key, 'off'), isEmpty);

    final there = settingsAcross(b.cat);
    expect(there.isOwn(s.key), isTrue);
    expect(there.together(s.key).single.uid, cb.me);

    cb.keepOwn(s, null);
    meet();
    expect(settingsAcross(a.cat).apart(s.key, 'album'), isEmpty);
    expect(settingsAcross(a.cat).together(s.key), hasLength(2));
    // One not heard of for long is left out.
    expect(
      settingsAcross(a.cat, now: now.add(const Duration(days: 40))).devices,
      hasLength(1),
    );
  });

  test('a list of pages is kept in order, and an unknown one left alone', () {
    const s = SharedSetting.libraryViews;
    expect(s.parse('playlists, tracks'), 'tracks,playlists');
    expect(s.parse(''), '');
    expect(s.parse('tracks,folders'), isNull);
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
