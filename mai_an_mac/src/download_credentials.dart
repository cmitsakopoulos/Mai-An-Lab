import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:mai_an_core/provider_credentials.dart';

import 'credential_keychain.dart';
import 'device_keys.dart';

abstract interface class DownloadCredentialVault {
  String? read(String source);
  void write(String source, String value);
}

/// The host's current provider logins. Revoking the pairing that supplied a
/// login also makes it unavailable to the runner.
class DownloadCredentials {
  DownloadCredentials(this._keys, this._vault);

  final DeviceKeys _keys;
  final DownloadCredentialVault _vault;

  factory DownloadCredentials.forHome(Directory root, DeviceKeys keys) {
    final vault = Platform.isMacOS
        ? CredentialKeychain(
            sha256.convert(utf8.encode(root.absolute.path)).toString(),
          )
        : OwnerCredentialFiles(Directory('${root.path}/provider-credentials'));
    return DownloadCredentials(keys, vault);
  }

  Map<String, Object?>? read(String source, {String? requester}) {
    if (!providerCredentialKeys.containsKey(source)) return null;
    final raw = _vault.read(source);
    if (raw == null) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map ||
        !_keys.list().any(
          (k) =>
              k['id'] == decoded['owner'] &&
              k['kind'] == 'phone' &&
              (requester == null || k['uid'] == requester),
        )) {
      return null;
    }
    return parseProviderCredentials(source, decoded['credentials']);
  }

  void replace(String source, String owner, Map<String, Object?> credentials) {
    final value = parseProviderCredentials(source, credentials);
    if (value == null)
      throw const FormatException('Invalid provider credentials');
    if (!_keys.list().any((k) => k['id'] == owner && k['kind'] == 'phone')) {
      throw StateError('Provider credentials require a paired phone');
    }
    final encoded = jsonEncode({'owner': owner, 'credentials': value});
    if (_vault.read(source) != encoded) _vault.write(source, encoded);
  }
}

/// Linux host storage encrypted under a key readable by the service user.
class OwnerCredentialFiles implements DownloadCredentialVault {
  OwnerCredentialFiles(this._dir);

  final Directory _dir;
  final _cipher = DartAesGcm.with256bits();

  void _requireMode(String path, FileSystemEntityType type, int mode) {
    if (FileSystemEntity.typeSync(path, followLinks: false) != type ||
        (FileStat.statSync(path).mode & 0x1ff) != mode) {
      throw StateError('Provider credential storage is not private');
    }
  }

  void _chmod(String path, String mode) {
    if (Process.runSync('chmod', [mode, path]).exitCode != 0) {
      throw StateError('Could not restrict provider credential storage');
    }
  }

  @override
  String? read(String source) {
    if (!providerCredentialKeys.containsKey(source)) return null;
    final path = '${_dir.path}/$source.sealed';
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound)
      return null;
    _requireMode(_dir.path, FileSystemEntityType.directory, 0x1c0);
    _requireMode(path, FileSystemEntityType.file, 0x180);
    final box = SecretBox.fromConcatenation(
      File(path).readAsBytesSync(),
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
    );
    return utf8.decode(
      _cipher.decryptSync(box, secretKeyData: _key(), aad: utf8.encode(source)),
    );
  }

  @override
  void write(String source, String value) {
    if (!providerCredentialKeys.containsKey(source)) {
      throw ArgumentError('Unknown credential provider');
    }
    if (FileSystemEntity.typeSync(_dir.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      _dir.createSync();
      _chmod(_dir.path, '700');
    }
    _requireMode(_dir.path, FileSystemEntityType.directory, 0x1c0);
    final box = _cipher.encryptSync(
      utf8.encode(value),
      secretKeyData: _key(create: true),
      aad: utf8.encode(source),
    );
    _writePrivate('$source.sealed', box.concatenation());
  }

  SecretKeyData _key({bool create = false}) {
    final key = File('${_dir.path}/vault.key');
    if (create &&
        FileSystemEntity.typeSync(key.path, followLinks: false) ==
            FileSystemEntityType.notFound) {
      final random = Random.secure();
      _writePrivate(
        'vault.key',
        List.generate(32, (_) => random.nextInt(256)),
        exclusive: true,
      );
    }
    _requireMode(key.path, FileSystemEntityType.file, 0x180);
    return SecretKeyData(key.readAsBytesSync());
  }

  void _writePrivate(String name, List<int> bytes, {bool exclusive = false}) {
    final tmp = _dir.createTempSync('write-');
    try {
      _chmod(tmp.path, '700');
      final file = File('${tmp.path}/credential')..createSync(exclusive: true);
      _chmod(file.path, '600');
      _requireMode(file.path, FileSystemEntityType.file, 0x180);
      file.writeAsBytesSync(bytes, flush: true);
      final path = '${_dir.path}/$name';
      if (exclusive) {
        // Hard-link publication is atomic and never replaces a key another
        // process created while this one was preparing its candidate.
        final link = Process.runSync('ln', [file.path, path]);
        if (link.exitCode != 0 &&
            FileSystemEntity.typeSync(path, followLinks: false) ==
                FileSystemEntityType.notFound) {
          throw StateError('Could not publish provider credential key');
        }
      } else {
        file.renameSync(path);
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }
}
