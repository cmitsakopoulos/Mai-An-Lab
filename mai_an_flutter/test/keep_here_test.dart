import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show KeepMode;
import 'package:mai_an_lab/sync/keep_here.dart';

void main() {
  test('mode and marks live in two prefs', () async {
    final prefs = <String, Object?>{};
    final k = KeepHere((key) => prefs[key], (key, v) async => prefs[key] = v);
    expect(k.mode, KeepMode.own);
    expect(k.keep, isEmpty);
    await k.setMode(KeepMode.picked);
    expect(prefs[KeepHere.modePref], 'picked');
    expect(await k.mark(['b', 'a'], on: true), 2);
    expect(await k.mark(['a'], on: true), 0);
    expect(k.isKept('a'), isTrue);
    expect(k.isKept(null), isFalse);
    expect(await k.mark(['a'], on: false), 1);
    expect(k.keep, {'b'});
    prefs[KeepHere.keepPref] = 'not json';
    expect(k.keep, isEmpty);
  });
}
