import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/download_credentials.dart';

/// An in-memory vault.
class MemoryVault implements DownloadCredentialVault {
  final stored = <String, String>{};
  @override
  String? read(String source) => stored[source];
  @override
  void write(String source, String value) => stored[source] = value;
  @override
  void delete(String source) => stored.remove(source);
}

class FailingVault extends MemoryVault {
  bool failRead = false;
  bool failWrite = false;
  @override
  String? read(String source) {
    if (failRead && source == 'soulseek') throw StateError('read failed');
    return super.read(source);
  }

  @override
  void write(String source, String value) {
    if (failWrite) throw StateError('write failed');
    super.write(source, value);
  }
}

Catalogue syncedCatalogue(String uid) {
  final cat = Catalogue(sqlite3.openInMemory());
  SyncEngine.attach(cat, deviceUid: uid, deviceKind: 'mac');
  return cat;
}

const soulseek = {
  'username': 'fixture-account',
  'password': 'fixture-token',
  'listen_port': 50300,
  'upload_slots_wifi': 3,
  'upload_slots_cellular': 1,
};

void main() {
  test('owner-only files keep the household key private', () {
    final temp = Directory.systemTemp.createTempSync('provider-vault');
    addTearDown(() => temp.deleteSync(recursive: true));
    final dir = Directory('${temp.path}/provider-credentials');
    final vault = OwnerCredentialFiles(dir);
    final key = HouseholdKey.generate();
    vault.write(householdKeyName, key.encode());
    expect(HouseholdKey.decode(vault.read(householdKeyName))!.id, key.id);
    expect(dir.statSync().mode & 0x1ff, 0x1c0);
    final sealed = File('${dir.path}/$householdKeyName.sealed');
    expect(sealed.statSync().mode & 0x1ff, 0x180);
    final bytes = sealed.readAsBytesSync();
    final tampered = [...bytes]..[20] ^= 1;
    sealed.writeAsBytesSync(tampered);
    expect(
      () => vault.read(householdKeyName),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
    expect(() => vault.write('elsewhere', 'x'), throwsArgumentError);
    expect(vault.read('elsewhere'), isNull);
  });

  test('one household login, saved and read through the catalogue', () {
    final cat = syncedCatalogue('mac-1');
    final vault = MemoryVault();
    final creds = DownloadCredentials(vault, catalogue: () => cat);
    expect(creds.read('soulseek'), isNull);
    expect(creds.key, isNull);

    creds.save('soulseek', soulseek);
    expect(creds.key, isNotNull);
    expect(vault.stored.keys, [householdKeyName]);
    expect(creds.read('soulseek'), soulseek);
    // The catalogue holds only sealed text.
    final rows = cat.db.select(
      "SELECT value FROM sync_log WHERE entity = 'household_login'",
    );
    expect(rows, isNotEmpty);
    expect(rows.map((r) => '${r['value']}').join(), isNot(contains('fixture')));

    final status = creds.status();
    expect(status['key'], isTrue);
    expect((status['soulseek'] as Map)['set'], isTrue);
    expect((status['soulseek'] as Map)['username'], 'fixture-account');
    expect(status.containsKey('qobuz'), isFalse, reason: 'removed in 5.3');
    expect(jsonEncode(status), isNot(contains('fixture-token')));

    expect(() => creds.save('soulseek', const {}), throwsFormatException);
    creds.save('soulseek', null);
    expect(creds.read('soulseek'), isNull);
    expect((creds.status()['soulseek'] as Map)['set'], isFalse);

    // Closed catalogue: nothing to read, and saving says so.
    final closed = DownloadCredentials(MemoryVault(), catalogue: () => null);
    expect(closed.read('soulseek'), isNull);
    expect(() => closed.save('soulseek', soulseek), throwsStateError);
  });

  test('import preserves a legacy login and respects later removal', () {
    final cat = syncedCatalogue('mac-1');
    final vault = MemoryVault()
      ..stored['soulseek'] = jsonEncode({
        'owner': 'phone-1',
        'credentials': soulseek,
      });
    final original = vault.stored['soulseek'];
    final creds = DownloadCredentials(vault, catalogue: () => cat);
    expect(creds.read('soulseek'), soulseek);
    expect(vault.stored['soulseek'], original);
    creds.save('soulseek', null);
    final next = DownloadCredentials(vault, catalogue: () => cat);
    expect(next.read('soulseek'), isNull);
    expect(vault.stored['soulseek'], original);
  });

  for (final failure in ['read', 'decode', 'invalid', 'write', 'catalogue']) {
    test('legacy login survives $failure failure during retirement', () {
      final cat = syncedCatalogue('mac-1');
      final valid = jsonEncode({'credentials': soulseek});
      final raw = switch (failure) {
        'decode' => 'invalid',
        'invalid' => jsonEncode({
          'credentials': {'username': 'incomplete'},
        }),
        _ => valid,
      };
      if (failure == 'catalogue') {
        cat.db.execute(
          "CREATE TEMP TRIGGER fail_login BEFORE INSERT ON sync_log "
          "WHEN NEW.entity = 'household_login' BEGIN SELECT RAISE(ABORT, 'fixture'); END",
        );
      }
      final vault = FailingVault()
        ..failRead = failure == 'read'
        ..failWrite = failure == 'write'
        ..stored['soulseek'] = raw
        ..stored['qobuz'] = 'retired'
        ..stored['deezer'] = 'retired';
      DownloadCredentials(vault, catalogue: () => cat).status();
      expect(vault.stored['soulseek'], raw);
      expect(vault.stored.containsKey('deezer'), isFalse);
      expect(vault.stored.containsKey('qobuz'), isFalse);
      expect(HouseholdLogins(cat).cell('soulseek'), isNull);
      if (failure == 'catalogue') {
        expect(vault.stored[householdKeyName], isNotNull);
        cat.db.execute('DROP TRIGGER fail_login');
      }
      // Next launch, after access returns or the user corrects bad input.
      vault
        ..failRead = false
        ..failWrite = false;
      if (raw != valid) vault.stored['soulseek'] = valid;
      final next = DownloadCredentials(vault, catalogue: () => cat);
      expect(next.read('soulseek'), soulseek);
      expect(vault.stored['soulseek'], valid);
    });
  }

  test('a failed development vault read can retry on launch', () {
    final temp = Directory.systemTemp.createTempSync('legacy-import');
    addTearDown(() => temp.deleteSync(recursive: true));
    final files = OwnerCredentialFiles(Directory('${temp.path}/vault'));
    final original = jsonEncode({'credentials': soulseek});
    final vault = FailingVault()
      ..stored['soulseek'] = original
      ..failRead = true;
    final cat = syncedCatalogue('mac-1');
    DownloadCredentials launch() => DownloadCredentials(
      KeychainToFiles(vault, files),
      catalogue: () => cat,
    );
    expect(launch().read('soulseek'), isNull);
    expect(files.copied('soulseek'), isFalse);
    vault.failRead = false;
    expect(launch().read('soulseek'), soulseek);
    expect(files.copied('soulseek'), isTrue);
    expect(vault.stored['soulseek'], original);
  });

  test('current sealed login wins over an older legacy login', () {
    final cat = syncedCatalogue('mac-1');
    final vault = MemoryVault();
    DownloadCredentials(vault, catalogue: () => cat).save('soulseek', soulseek);
    final key = vault.stored[householdKeyName];
    final raw = jsonEncode({
      'credentials': {...soulseek, 'username': 'older'},
    });
    vault.stored['soulseek'] = raw;
    final next = DownloadCredentials(vault, catalogue: () => cat);
    expect(next.read('soulseek'), soulseek);
    expect(vault.stored, {householdKeyName: key, 'soulseek': raw});
  });

  test('Qobuz and Deezer logins kept before 5.3 are deleted', () {
    final cat = syncedCatalogue('mac-1');
    final vault = MemoryVault()
      ..stored['deezer'] = jsonEncode({
        'owner': 'phone-1',
        'credentials': {'arl': 'fixture-arl'},
      })
      ..stored['qobuz'] = 'legacy';
    final creds = DownloadCredentials(vault, catalogue: () => cat);
    // The first look at the logins (the page asks at once) clears them.
    expect(creds.status().containsKey('deezer'), isFalse);
    expect(creds.read('deezer'), isNull);
    expect(vault.stored.containsKey('deezer'), isFalse);
    expect(vault.stored.containsKey('qobuz'), isFalse);
  });

  test('meeting keys keeps the older one and re-seals', () {
    final cat = syncedCatalogue('mac-1');
    final creds = DownloadCredentials(MemoryVault(), catalogue: () => cat);
    expect(creds.meet(null), isNull);
    creds.save('soulseek', soulseek);
    final mine = creds.key!;

    final newer = HouseholdKey.generate(
      now: DateTime.fromMillisecondsSinceEpoch(mine.created + 1000),
    );
    expect(creds.meet(newer)!.id, mine.id);

    final older = HouseholdKey.generate(
      now: DateTime.fromMillisecondsSinceEpoch(mine.created - 1000),
    );
    expect(creds.meet(older)!.id, older.id);
    expect(creds.key!.id, older.id);
    expect(creds.read('soulseek'), soulseek);
    expect(HouseholdLogins(cat).read('soulseek', older), isNotNull);

    final fresh = DownloadCredentials(MemoryVault(), catalogue: () => cat);
    expect(fresh.status()['soulseek'], containsPair('locked', true));
    expect(fresh.meet(older)!.id, older.id);
    expect(fresh.read('soulseek'), isNotNull);
  });
}
