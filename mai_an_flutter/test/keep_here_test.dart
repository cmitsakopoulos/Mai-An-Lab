import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, KeepMode;
import 'package:mai_an_lab/sync/keep_here.dart';

void main() {
  test(
    'mode, marks and keep_format live in prefs with safe defaults',
    () async {
      final prefs = <String, Object?>{};
      final k = KeepHere((key) => prefs[key], (key, v) async => prefs[key] = v);
      // Unset: Independent (What I mark); a set mode is kept.
      expect(k.mode, KeepMode.picked);
      expect(k.choice, SyncChoice.independent);
      expect(k.format, FormatProfile.original);
      expect(k.keep, isEmpty);
      await k.setMode(KeepMode.picked);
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
