import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/download_credentials.dart';
import 'maian_without_keychain.dart';

/// Stands in for the Keychain and writes down what it is asked.
class _Asked implements DownloadCredentialVault {
  final calls = <String>[];
  @override
  String? read(String source) {
    calls.add('read $source');
    return null;
  }

  @override
  void write(String source, String value) => calls.add('write $source');
  @override
  void delete(String source) => calls.add('delete $source');
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('no_keychain'));
  tearDown(() => tmp.deleteSync(recursive: true));

  // The page's state, then the key made and replaced by an older one.
  List<String> use(String name) {
    final asked = _Asked();
    final cat = Catalogue(sqlite3.openInMemory());
    addTearDown(cat.db.close);
    SyncEngine.attach(cat, deviceUid: 'mac-1', deviceKind: 'mac');
    final files = OwnerCredentialFiles(Directory('${tmp.path}/$name'));
    final creds = DownloadCredentials(
      KeychainToFiles(asked, files),
      catalogue: () => cat,
    );
    expect(creds.status()['key'], isFalse);
    final mine = creds.ensureKey();
    expect(HouseholdKey.decode(files.read(householdKeyName))!.id, mine.id);
    final older = HouseholdKey.generate(now: DateTime(2020));
    creds.meet(older);
    expect(HouseholdKey.decode(files.read(householdKeyName))!.id, older.id);
    return asked.calls;
  }

  test('a Companion started by a test never asks the Keychain', () {
    expect(NoKeychain.works, isFalse, reason: 'not a developer build');
    expect(use('without'), isNotEmpty, reason: 'else this proves nothing');
    IOOverrides.runWithIOOverrides(() {
      expect(NoKeychain.works, isTrue);
      expect(use('with'), isEmpty);
    }, NoKeychain());
  });

  test('the vault it picks for its home is the files', () {
    final root = Directory('${tmp.path}/home')..createSync();
    final key = HouseholdKey.generate();
    // In the files beforehand: any other vault would not know this key.
    OwnerCredentialFiles(
      Directory('${root.path}/provider-credentials'),
    ).write(householdKeyName, key.encode());
    IOOverrides.runWithIOOverrides(() {
      expect(NoKeychain.works, isTrue);
      final creds = DownloadCredentials.forHome(root, catalogue: () => null);
      expect(creds.key?.id, key.id);
    }, NoKeychain());
  });
}
