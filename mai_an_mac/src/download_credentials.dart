import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:mai_an_core/provider_credentials.dart';

import 'credential_keychain.dart';

abstract interface class DownloadCredentialVault {
  String? read(String source);
  void write(String source, String value);

  /// Removes the stored login; nothing stored is not an error.
  void delete(String source);
}

/// The vault name the household key is kept under (5.2 F11).
const householdKeyName = 'household';

/// The names a vault keeps: the household key, and the logins sent here
/// before 5.2 F11 (moved into the catalogue on first use).
bool vaultNameAllowed(String name) =>
    name == householdKeyName || providerCredentialKeys.containsKey(name);

/// The household's Soulseek login as this Companion
/// sees them (5.2 F11, D26): one entry per source in the catalogue, sealed
/// under the household key, which this vault keeps. Set here or on any
/// phone or Companion, the same everywhere.
class DownloadCredentials {
  DownloadCredentials(this._vault, {required this.catalogue});

  final DownloadCredentialVault _vault;

  /// The catalogue, when it is open.
  final Catalogue? Function() catalogue;

  factory DownloadCredentials.forHome(
    Directory root, {
    required Catalogue? Function() catalogue,
  }) {
    final files = OwnerCredentialFiles(
      Directory('${root.path}/provider-credentials'),
    );
    final DownloadCredentialVault vault;
    if (!Platform.isMacOS) {
      vault = files;
    } else {
      final keychain = CredentialKeychain(
        sha256.convert(utf8.encode(root.absolute.path)).toString(),
      );
      vault = isDevBuild() ? KeychainToFiles(keychain, files) : keychain;
    }
    return DownloadCredentials(vault, catalogue: catalogue);
  }

  HouseholdKey? _key;
  bool _keyRead = false;
  bool _migrated = false;

  /// The household key this computer holds, if any.
  HouseholdKey? get key {
    if (!_keyRead) {
      _key = HouseholdKey.decode(_vault.read(householdKeyName));
      _keyRead = true;
    }
    return _key;
  }

  void _keep(HouseholdKey k) {
    _vault.write(householdKeyName, k.encode());
    _key = k;
    _keyRead = true;
  }

  /// The household key, made now when this computer has none (Friends
  /// needs one to seal the household's identity). Meeting a device with an
  /// older key later keeps that one and re-seals ([onReseal]).
  HouseholdKey ensureKey() => _keyOrNew();

  /// Told when [meet] gives up this computer's key for an older one, so
  /// other sealed cells (the friend identity) follow.
  void Function(HouseholdKey from, HouseholdKey to)? onReseal;

  HouseholdKey _keyOrNew() {
    final k = key;
    if (k != null) return k;
    final made = HouseholdKey.generate();
    _keep(made);
    return made;
  }

  HouseholdLogins? get _logins {
    final cat = catalogue();
    if (cat == null || cat.sync == null) return null;
    final logins = HouseholdLogins(cat);
    _migrate(logins);
    return logins;
  }

  /// Logins a phone sent here before 5.2 F11 become the household's, once.
  void _migrate(HouseholdLogins logins) {
    if (_migrated) return;
    _migrated = true;
    // 5.3: Qobuz and Deezer are gone; their logins with them, everywhere.
    for (final gone in HouseholdLogins.removedSources) {
      try {
        _vault.delete(gone);
      } catch (_) {}
    }
    logins.dropRemoved();
    for (final source in providerCredentialKeys.keys) {
      String? raw;
      try {
        raw = _vault.read(source);
      } catch (_) {
        _vault.delete(source);
        continue;
      }
      if (raw == null) continue;
      try {
        final decoded = jsonDecode(raw);
        final login = decoded is Map
            ? parseProviderCredentials(source, decoded['credentials'])
            : null;
        if (login != null && logins.cell(source) == null) {
          logins.write(source, login, _keyOrNew());
        }
      } catch (_) {}
      _vault.delete(source);
    }
  }

  /// The household's login for [source]. [requester] is not needed since
  /// 5.2 F11 (one login for the household) and kept for the runners.
  Map<String, Object?>? read(String source, {String? requester}) {
    if (!providerCredentialKeys.containsKey(source)) return null;
    return _logins?.read(source, key);
  }

  /// Sets the household's login for [source]; null removes it everywhere.
  /// Throws [FormatException] for a login that isn't complete.
  void save(String source, Map<String, Object?>? login) {
    final logins = _logins;
    if (logins == null) throw StateError('The library is not open');
    if (login == null) {
      logins.write(source, null, key ?? HouseholdKey.generate());
    } else {
      logins.write(source, login, _keyOrNew());
    }
  }

  /// What the page shows: per source whether a login is set, and which
  /// device set or removed it and when. Never the login itself.
  Map<String, Object?> status({String Function(String uid)? nameOf}) {
    final logins = _logins;
    final k = key;
    return {
      'key': k != null,
      for (final s in providerCredentialKeys.keys)
        s: () {
          final c = logins?.cell(s);
          if (c == null) return {'set': false};
          final readable = logins!.read(s, k) != null;
          return {
            'set': !c.removed,
            // Set somewhere, but sealed with a key this computer hasn't got
            // yet: it arrives with the next phone or computer it meets.
            'locked': !c.removed && !readable,
            'by': nameOf?.call(c.origin) ?? c.origin,
            'at': c.when?.millisecondsSinceEpoch,
            if (s == 'soulseek' && readable)
              'username': logins.read(s, k)!['username'],
          };
        }(),
    };
  }

  /// Meets another device's household key (`POST /api/v1/household-key`
  /// either way): keeps the older of the two, re-seals what this computer
  /// could open with the one it gives up, and returns the key both now
  /// hold (null when neither has one).
  HouseholdKey? meet(HouseholdKey? theirs) {
    final mine = key;
    if (theirs == null) return mine;
    if (mine == null) {
      _keep(theirs);
      return theirs;
    }
    if (mine.id == theirs.id) return mine;
    final kept = HouseholdKey.keep(mine, theirs);
    if (kept.id != mine.id) {
      _logins?.reseal(mine, kept);
      onReseal?.call(mine, kept);
      _keep(kept);
    }
    return kept;
  }

  /// Deletes the household key and any old login here (5.2 D19: this
  /// computer became the server). The catalogue keeps only sealed text.
  void forgetAll() {
    for (final source in providerCredentialKeys.keys) {
      _vault.delete(source);
    }
    _vault.delete(householdKeyName);
    _key = null;
    _keyRead = true;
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
    if (!vaultNameAllowed(source)) return null;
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
    if (!vaultNameAllowed(source)) {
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

  @override
  void delete(String source) {
    if (!vaultNameAllowed(source)) return;
    final file = File('${_dir.path}/$source.sealed');
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      file.deleteSync();
    }
  }

  /// Whether [KeychainToFiles] already looked in the Keychain for [source].
  bool copied(String source) =>
      File('${_dir.path}/$source.from-keychain').existsSync();

  void markCopied(String source) {
    if (!vaultNameAllowed(source)) return;
    if (!_dir.existsSync()) {
      _dir.createSync();
      _chmod(_dir.path, '700');
    }
    _writePrivate('$source.from-keychain', const []);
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

/// True in a developer build of the Companion (tool/make_app.sh without
/// --release leaves a `dev-build` marker beside the binary). Its signature
/// is not Apple-issued, so the Keychain ties each item to one exact build
/// and asks for the login password after every rebuild: a dev build keeps
/// logins in [OwnerCredentialFiles] instead.
bool isDevBuild() {
  final dir = File(Platform.resolvedExecutable).parent.path;
  return File('$dir/dev-build').existsSync();
}

/// [files], filled once from [keychain]: each name is copied over the first
/// time it is read, then the Keychain is not touched for it again.
class KeychainToFiles implements DownloadCredentialVault {
  KeychainToFiles(this._keychain, this._files);

  final DownloadCredentialVault _keychain;
  final OwnerCredentialFiles _files;

  @override
  String? read(String source) {
    final kept = _files.read(source);
    if (kept != null || _files.copied(source)) return kept;
    String? old;
    try {
      old = _keychain.read(source);
    } catch (_) {}
    if (old != null) _files.write(source, old);
    _files.markCopied(source);
    return old;
  }

  @override
  void write(String source, String value) => _files.write(source, value);

  @override
  void delete(String source) {
    _files.delete(source);
    _files.markCopied(source);
  }
}
