import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, KeepMode;
import 'package:mai_an_lab/sync/keep_here.dart';

void main() {
  test(
    'mode, marks and keep_format live in prefs with safe defaults',
    () async {
      final prefs = <String, Object?>{};
      final k = KeepHere((key) => prefs[key], (key, v) async => prefs[key] = v);
      // Unset: Automatic, which keeps what is downloaded, in the suggested
      // quality; a set mode is kept, and the quality in use with it.
      expect(k.mode, KeepMode.picked);
      expect(k.choice, SyncChoice.automatic);
      expect(k.format, FormatProfile.opus192);
      expect(k.keep, isEmpty);
      await k.setMode(KeepMode.picked);
      expect(k.format, FormatProfile.opus192);
      expect(prefs[KeepHere.modePref], 'picked');
      // The old Streamed (Only what I add) folds into Independent (5.3 H2).
      await k.setMode(KeepMode.own);
      expect(k.mode, KeepMode.picked);
      expect(k.choice, SyncChoice.independent);
      // The quality is a choice of its own (5.3), whatever is kept.
      await k.setFormat(FormatProfile.opus192);
      expect(prefs[KeepHere.qualityPref], FormatProfile.opus192.wire);
      expect(k.format, FormatProfile.opus192);
      await k.setMode(KeepMode.all);
      expect(k.choice, SyncChoice.mirror);
      expect(k.format, FormatProfile.opus192);
      // Unsupported or corrupted formats fall back safely to original.
      prefs[KeepHere.qualityPref] = 'bogus';
      expect(k.format, FormatProfile.original);
      await k.setFormat(FormatProfile.hiRes);
      expect(prefs[KeepHere.qualityPref], 'original');
      expect(KeepHere.reading((key) => prefs[key]).choice, SyncChoice.mirror);
      // Files here are only touched once that is asked for.
      expect(k.swap, isFalse);
      await k.setSwap(true);
      expect(k.swap, isTrue);

      expect(await k.mark(['b', 'a'], on: true), 2);
      expect(await k.mark(['a'], on: true), 0);
      expect(k.isKept('a'), isTrue);
      expect(k.isKept(null), isFalse);
      expect(await k.mark(['a'], on: false), 1);
      expect(k.keep, {'b'});
      prefs[KeepHere.keepPref] = 'not json';
      expect(k.keep, isEmpty);
    },
  );

  test('a quality picked for one song goes before the one for all', () async {
    final prefs = <String, Object?>{};
    final k = KeepHere((key) => prefs[key], (key, v) async => prefs[key] = v);
    await k.pick(['a'], FormatProfile.original);
    await k.mark(['a', 'b'], on: true);
    expect(k.automatic, isTrue, reason: 'it is for that song alone');
    expect(k.formatOf('a'), FormatProfile.original);
    expect(k.formatOf('b'), FormatProfile.opus192);
    // The one all songs have is no pick: it goes with them when it changes.
    await k.pick(['b'], FormatProfile.opus192);
    expect(k.picked.keys, ['a']);
    // Not wanted here any more: the next time is as any song's.
    await k.mark(['a'], on: false);
    expect(k.picked, isEmpty);
    prefs[KeepHere.pickedPref] = 'not json';
    expect(k.formatOf('a'), FormatProfile.opus192);
  });

  test('Immutable: the quality stays, whatever is picked anywhere', () async {
    final prefs = <String, Object?>{};
    final k = KeepHere((key) => prefs[key], (key, v) async => prefs[key] = v);
    await k.setFormat(FormatProfile.original);
    await k.setSwap(true);
    await k.pick(['a'], FormatProfile.opus192);
    await k.setFixed(true);
    expect((k.fixed, k.swap, k.qualityPicked), (true, false, true));
    await expectLater(k.setFormat(FormatProfile.opus192), throwsStateError);
    expect(k.formatOf('a'), FormatProfile.original);
    // What is kept may change; the quality doesn't with it.
    await k.setAutomatic();
    expect(k.format, FormatProfile.original);
    await k.setMode(KeepMode.all);
    expect(k.format, FormatProfile.original);
    await k.setFixed(false);
    await k.setFormat(FormatProfile.opus192);
    expect((k.fixed, k.format), (false, FormatProfile.opus192));
  });

  test('Automatic: never makes a file here smaller, and forgets old picks', () {
    final prefs = <String, Object?>{};
    final k = KeepHere((key) => prefs[key], (key, v) async => prefs[key] = v);
    // A song this phone downloads itself may be the only lossless one.
    expect(k.ownFormat, FormatProfile.original);
    expect(k.qualityPicked, isTrue);
    return () async {
      await k.setMode(KeepMode.all);
      await k.setFormat(FormatProfile.opus256);
      await k.setSwap(true);
      expect(k.ownFormat, FormatProfile.opus256);
      await k.setAutomatic();
      expect(k.choice, SyncChoice.automatic);
      expect(k.mode, KeepMode.picked);
      expect(k.swap, isFalse);
      expect(k.format, FormatProfile.opus192);
      // A quality picked by hand ends it, and nothing old comes back with it.
      await k.setFormat(FormatProfile.original);
      expect(k.choice, SyncChoice.independent);
      expect(k.swap, isFalse);
      expect(k.format, FormatProfile.original);
    }();
  });

  test('a phone that picked something keeps what it picked', () {
    for (final (key, value, choice) in [
      (KeepHere.modePref, 'picked', SyncChoice.independent),
      (KeepHere.modePref, 'all', SyncChoice.mirror),
      (KeepHere.qualityPref, 'original', SyncChoice.independent),
    ]) {
      final k = KeepHere.reading((q) => q == key ? value : null);
      expect(k.choice, choice, reason: '$key $value');
      expect(k.format, FormatProfile.original, reason: '$key $value');
    }
  });

  test('Mirror at lower res becomes Mirror in that quality', () {
    final prefs = <String, Object?>{
      KeepHere.modePref: 'all',
      'library_keep_format': 'aac_256k',
    };
    final k = KeepHere.reading((key) => prefs[key]);
    expect(k.choice, SyncChoice.mirror);
    expect(k.format, FormatProfile.aac256);
    // Under Independent it wasn't in use.
    prefs[KeepHere.modePref] = 'picked';
    expect(k.format, FormatProfile.original);
  });
}
