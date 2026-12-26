import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show DeviceRole;
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import '../src/ui_script.dart';
import 'helpers/memory_vault.dart';

/// The Companion's first run (PLAN_ONBOARDING C1–C3): due until finished
/// or skipped, remembered by the Companion; a server asks only how it
/// syncs.
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('first_run_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  CompanionServer make() {
    final home = MaiAnHome('${tmp.path}/home');
    return CompanionServer(
      home: home,
      settings: Settings.load(home),
      port: 0,
      beaconUdpPort: 0,
      beaconTargets: const [],
      headless: false,
      downloadCredentialVault: MemoryVault(),
    );
  }

  test('due on a fresh install; done is saved and survives a restart', () {
    final s = make();
    expect(s.firstRunDue, isTrue);
    s.finishFirstRun();
    expect(s.firstRunDue, isFalse);
    expect(make().firstRunDue, isFalse, reason: 'saved by the Companion');
  });

  test('an install from before 5.3 sees it once', () {
    final home = MaiAnHome('${tmp.path}/home');
    Settings.load(home).set('first_run_done', '4.5');
    expect(make().firstRunDue, isTrue);
  });

  test('a server asks only how it syncs, until answered (5.3 H2)', () {
    final s = make()..role = DeviceRole.server;
    expect(s.firstRunDue, isTrue);
    s.settings.set('layout', 'all');
    expect(s.firstRunDue, isFalse);
    expect(
      uiModules['/js/pages/welcome.js'],
      contains("if (s.role === 'server') return ['sync'];"),
    );
  });

  test('a server whose choice was skipped is not asked again', () {
    final s = make()..role = DeviceRole.server;
    s.finishFirstRun();
    expect(s.firstRunDue, isFalse);
  });

  test('the control page loads it and skipping is always offered', () {
    final js = uiModules['/js/pages/welcome.js']!;
    expect(uiModules['/js/app.js'], contains("['first run', renderWelcome]"));
    expect(js, contains("btn('Skip set-up', finish"));
    expect(js, contains("post('/api/firstrun/done')"));
    // A reload carries on at the same step; finishing forgets it.
    expect(js, contains("localStorage.setItem(STEP_KEY, at)"));
    expect(js, contains('remember(null);'));
    // The pairing step moves on by itself once a phone pairs.
    expect(js, contains("at === 'phone' && phonePaired(s)"));
    // It asks how this computer syncs (5.3 H2).
    expect(js, contains("'music', 'sync', 'phone'"));
    expect(js, contains("post('/api/layout', {choice: k})"));
    expect(js, contains('https://cmitsakopoulos.github.io/projects/mai-an/'));
    expect(js, contains('https://github.com/cmitsakopoulos/Mai-An-Lab'));
  });
}
