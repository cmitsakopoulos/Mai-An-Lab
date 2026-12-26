import 'dart:io';

import 'package:test/test.dart';

import '../src/server.dart' show appVersion;

void main() {
  // The version reported by the server matches the bundle version from
  // pubspec. The launcher checks the running executable separately.
  test('appVersion matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final v = RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1)!;
    expect(appVersion, v.split('+').first);
  });
}
