import 'dart:io';

import 'package:test/test.dart';

import '../src/server.dart' show appVersion;

void main() {
  // tool/make_app.sh puts pubspec's version in the app's launcher, which
  // compares it with the running companion's (/api/state): a mismatch
  // made every open restart the companion instead of showing the page.
  test('appVersion matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final v = RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1)!;
    expect(appVersion, v.split('+').first);
  });
}
