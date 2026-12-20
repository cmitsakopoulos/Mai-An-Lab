// The Settings search: the rows each query lists, in order.
//
// The golden began as Flet's own output (settings.py `_render_hub_or_search`,
// exported by tool/export_settings_goldens.py). Since 3.0.0 it is Mai An's:
// the settings redesign renamed the hub's groups (General, Customisation,
// Developer tools → Library & Sync, Services & AI, Look & Feel, System;
// 5.3: Listening, Library, Services (was Accounts), App; Friends, Party and Devices &
// Sync moved to the Hub tab and are found by "hub"), so
// the group queries follow the new names. Edit the JSON by hand when the
// search changes on purpose; don't regenerate it from Flet.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/settings/settings_search.dart';

void main() {
  final golden =
      jsonDecode(File('test/goldens/settings_search.json').readAsStringSync())
          as Map<String, dynamic>;

  test('every query lists what it should', () {
    for (final q in (golden['queries'] as List).cast<Map<String, dynamic>>()) {
      final query = q['query'] as String;
      expect(
        [for (final e in searchSettings(query.trim().toLowerCase())) e.title],
        (q['titles'] as List).cast<String>(),
        reason: query,
      );
    }
  });

  test('levenshtein', () {
    expect(levenshtein('kitten', 'sitting'), 3);
    expect(levenshtein('', 'abc'), 3);
    expect(levenshtein('vibraton', 'vibration'), 1);
  });
}
