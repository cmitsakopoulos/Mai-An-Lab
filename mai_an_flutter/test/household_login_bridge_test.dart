// 5.2 F11: the phone's logins and the household's, brought together; the
// household key traded with a Companion.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';

/// A Companion that keeps the older key, like `POST /api/v1/household-key`.
class _Mac extends CompanionClient {
  _Mac(this.held) : super('127.0.0.1', authToken: 'tok');
  HouseholdKey? held;
  @override
  Future<String?> householdKey(String? wrapped) async {
    final theirs = HouseholdKey.unwrap(wrapped, authToken!);
    if (theirs != null) {
      held = held == null ? theirs : HouseholdKey.keep(held!, theirs);
    }
    return held?.wrapFor(authToken!);
  }
}

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late ConfigController settings;
  late Map<String, Object?> prefs;
  late HouseholdLoginBridge bridge;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('household_logins');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
    );
    settings = await ConfigController.load(
      ConfigStore(dir.path, template: () async => ''),
    );
    prefs = {};
    bridge = HouseholdLoginBridge(
      repository: () => repo,
      settings: settings,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
    );
  });
  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  Future<Map<String, Object?>?> cell(String source) async {
    final key = await bridge.key();
    final c = (await repo.householdLoginCells(key?.encode()))[source];
    return c is Map ? c.cast<String, Object?>() : null;
  }

  Map<String, Object?> sk(String password) => {
    'username': 'peer',
    'password': password,
    'listen_port': 50300,
    'upload_slots_wifi': 3,
    'upload_slots_cellular': 1,
  };

  Future<Object?> password(String source) async =>
      ((await cell(source))!['login'] as Map)['password'];

  test('a login here goes out; one from elsewhere comes in', () async {
    await bridge.reconcile();
    expect(await bridge.key(), isNull, reason: 'nothing to share yet');

    await settings.update({'soulseek': sk('one')});
    await bridge.reconcile();
    final key = (await bridge.key())!;
    expect(await password('soulseek'), 'one');
    expect(prefs[HouseholdLoginBridge.keyPref], isNot(contains('one')));

    // Changed on another device: it replaces the one here.
    await repo.householdLoginWrite('soulseek', sk('two'), key.encode());
    await bridge.reconcile();
    expect(settings.config.sources.soulseek.password, 'two');
    await bridge.reconcile();
    expect(await password('soulseek'), 'two');

    // Removed elsewhere: cleared here.
    await repo.householdLoginWrite('soulseek', null, key.encode());
    await bridge.reconcile();
    expect(settings.config.sources.soulseek.password, '');

    // Cleared here: removed everywhere.
    await settings.update({'soulseek': sk('three')});
    await bridge.reconcile();
    expect(await password('soulseek'), 'three');
    await settings.update({
      'soulseek': {'password': ''},
    });
    await bridge.reconcile();
    expect((await cell('soulseek'))!['removed'], isTrue);
  });

  test('keys meet: the older is kept and logins are sealed again', () async {
    await settings.update({'soulseek': sk('mine')});
    await bridge.reconcile();
    final mine = (await bridge.key())!;

    // A Companion with a newer key takes the phone's.
    final newer = _Mac(
      HouseholdKey.generate(
        now: DateTime.fromMillisecondsSinceEpoch(mine.created + 1000),
      ),
    );
    await bridge.meet(newer);
    expect(newer.held!.id, mine.id);
    expect((await bridge.key())!.id, mine.id);

    // One with an older key wins; the phone re-seals what it had.
    final older = HouseholdKey.generate(
      now: DateTime.fromMillisecondsSinceEpoch(mine.created - 1000),
    );
    await bridge.meet(_Mac(older));
    expect((await bridge.key())!.id, older.id);
    expect(await password('soulseek'), 'mine');
  });
}
