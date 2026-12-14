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

const qobuz = {
  'use_auth_token': true,
  'email_or_userid': 'fixture-account',
  'password_or_token': 'fixture-token',
  'secrets': ['fixture-app-secret'],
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
    expect(creds.read('qobuz'), isNull);
    expect(creds.key, isNull);

    creds.save('qobuz', qobuz);
    expect(creds.key, isNotNull);
    expect(vault.stored.keys, [householdKeyName]);
    expect(creds.read('qobuz'), qobuz);
    // The catalogue holds only sealed text.
    final rows = cat.db.select(
      "SELECT value FROM sync_log WHERE entity = 'household_login'",
    );
    expect(rows, isNotEmpty);
    expect(rows.map((r) => '${r['value']}').join(), isNot(contains('fixture')));

    final status = creds.status();
    expect(status['key'], isTrue);
    expect((status['qobuz'] as Map)['set'], isTrue);
    expect((status['qobuz'] as Map)['account'], 'fixture-account');
    expect((status['deezer'] as Map)['set'], isFalse);
    expect(jsonEncode(status), isNot(contains('fixture-token')));

    expect(() => creds.save('deezer', const {}), throwsFormatException);
    creds.save('qobuz', null);
    expect(creds.read('qobuz'), isNull);
    expect((creds.status()['qobuz'] as Map)['set'], isFalse);

    // Closed catalogue: nothing to read, and saving says so.
    final closed = DownloadCredentials(MemoryVault(), catalogue: () => null);
    expect(closed.read('qobuz'), isNull);
    expect(() => closed.save('qobuz', qobuz), throwsStateError);
  });

  test('a login sent here before F11 moves into the catalogue', () {
    final cat = syncedCatalogue('mac-1');
    final vault = MemoryVault()
      ..stored['deezer'] = jsonEncode({
        'owner': 'phone-1',
        'credentials': {'arl': 'fixture-arl'},
      })
      ..stored['qobuz'] = 'not json';
    final creds = DownloadCredentials(vault, catalogue: () => cat);
    expect(creds.read('deezer'), {'arl': 'fixture-arl'});
    expect(creds.read('qobuz'), isNull);
    expect(vault.stored.keys, [householdKeyName]);
  });

  test('meeting keys keeps the older one and re-seals', () {
    final cat = syncedCatalogue('mac-1');
    final creds = DownloadCredentials(MemoryVault(), catalogue: () => cat);
    expect(creds.meet(null), isNull);
    creds.save('deezer', const {'arl': 'fixture-arl'});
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
    expect(creds.read('deezer'), {'arl': 'fixture-arl'});
    expect(HouseholdLogins(cat).read('deezer', older), isNotNull);

    final fresh = DownloadCredentials(MemoryVault(), catalogue: () => cat);
    expect(fresh.status()['deezer'], containsPair('locked', true));
    expect(fresh.meet(older)!.id, older.id);
    expect(fresh.read('deezer'), isNotNull);
  });

  test('forgetAll deletes the key and old logins (5.2 D19)', () {
    final cat = syncedCatalogue('mac-1');
    final vault = MemoryVault();
    final creds = DownloadCredentials(vault, catalogue: () => cat);
    creds.save('deezer', const {'arl': 'fixture-arl'});
    vault.stored['qobuz'] = 'legacy';
    creds.forgetAll();
    expect(vault.stored, isEmpty);
    expect(creds.key, isNull);
    expect(creds.read('deezer'), isNull);
    creds.forgetAll();
  });
}
