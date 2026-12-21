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
      // Independent keeps originals whatever format is stored; the stored
      // one is remembered as the lower-res quality.
      await k.setFormat(FormatProfile.aac256);
      expect(prefs[KeepHere.formatPref], 'aac_256k');
      expect(k.format, FormatProfile.original);
      expect(k.lowerFormat, FormatProfile.aac256);
      // Every song: Mirror with Original, Mirror at lower res otherwise.
      await k.setMode(KeepMode.all);
      expect(k.choice, SyncChoice.mirrorLower);
      expect(k.format, FormatProfile.aac256);
      await k.setFormat(FormatProfile.cd);
      expect(prefs[KeepHere.formatPref], 'flac_16');
      expect(k.format, FormatProfile.cd);
      // Unsupported or corrupted format prefs fall back safely to original.
      prefs[KeepHere.formatPref] = 'bogus';
      expect(k.format, FormatProfile.original);
      expect(k.choice, SyncChoice.mirror);
      expect(k.lowerFormat, FormatProfile.aac256);
      await k.setFormat(FormatProfile.hiRes);
      expect(prefs[KeepHere.formatPref], 'original');
      expect(k.format, FormatProfile.original);
      expect(KeepHere.reading((key) => prefs[key]).choice, SyncChoice.mirror);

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
}
