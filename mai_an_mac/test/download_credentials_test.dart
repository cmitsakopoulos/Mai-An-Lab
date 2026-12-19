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

  test('a login sent here before F11 moves into the catalogue', () {
    final cat = syncedCatalogue('mac-1');
    final vault = MemoryVault()
      ..stored['soulseek'] = jsonEncode({
        'owner': 'phone-1',
        'credentials': soulseek,
      });
    final creds = DownloadCredentials(vault, catalogue: () => cat);
    expect(creds.read('soulseek'), soulseek);
    expect(vault.stored.keys, [householdKeyName]);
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

  test('forgetAll deletes the key and old logins (5.2 D19)', () {
    final cat = syncedCatalogue('mac-1');
    final vault = MemoryVault();
    final creds = DownloadCredentials(vault, catalogue: () => cat);
    creds.save('soulseek', soulseek);
    vault.stored['soulseek'] = 'legacy';
    creds.forgetAll();
    expect(vault.stored, isEmpty);
    expect(creds.key, isNull);
    expect(creds.read('soulseek'), isNull);
    creds.forgetAll();
  });
}
