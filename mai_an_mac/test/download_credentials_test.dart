import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:test/test.dart';

import '../src/device_keys.dart';
import '../src/download_credentials.dart';
import '../src/home.dart';

void main() {
  test('owner-only storage grants use to an active paired phone', () {
    final temp = Directory.systemTemp.createTempSync('provider-vault');
    addTearDown(() => temp.deleteSync(recursive: true));
    final home = MaiAnHome(temp.path);
    final keys = DeviceKeys(Settings.load(home));
    final dir = Directory('${temp.path}/provider-credentials');
    final vault = OwnerCredentialFiles(dir);
    final credentials = DownloadCredentials(keys, vault);
    final token = keys.issue(name: 'Disposable phone');
    final owner = keys.check(token)!['id'] as String;
    final computer = keys.issue(name: 'Companion', kind: 'computer');
    const login = {
      'use_auth_token': true,
      'email_or_userid': 'fixture-account',
      'password_or_token': 'fixture-token',
      'secrets': ['fixture-app-secret'],
    };

    expect(credentials.read('qobuz'), isNull);
    for (final id in ['never-paired', keys.check(computer)!['id'] as String]) {
      expect(() => credentials.replace('qobuz', id, login), throwsStateError);
    }
    credentials.replace('qobuz', owner, login);
    expect(credentials.read('qobuz'), login);
    expect(credentials.read('deezer'), isNull);
    expect(dir.statSync().mode & 0x1ff, 0x1c0);
    final cryptoFile = File('${dir.path}/qobuz.sealed');
    expect(cryptoFile.statSync().mode & 0x1ff, 0x180);
    expect(File('${dir.path}/vault.key').statSync().mode & 0x1ff, 0x180);
    final ciphertext = cryptoFile.readAsBytesSync();
    expect(String.fromCharCodes(ciphertext), isNot(contains('fixture-token')));
    final tampered = [...ciphertext]..[20] ^= 1;
    cryptoFile.writeAsBytesSync(tampered);
    expect(
      () => credentials.read('qobuz'),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
    cryptoFile.writeAsBytesSync(ciphertext);
    expect(keys.remove(owner), isTrue);
    expect(credentials.read('qobuz'), isNull);
    expect(() => credentials.replace('qobuz', owner, login), throwsStateError);
    expect(keys.check(token), isNull);
  });
}
