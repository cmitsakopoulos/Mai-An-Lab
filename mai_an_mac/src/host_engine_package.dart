import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart'
    show Ed25519, KeyPairType, Signature, SimplePublicKey;
import 'package:path/path.dart' as p;

import 'addressed_download_runner.dart';
import 'host_engine_key.dart';

/// Trust only the public key bundled by the Companion build. Do not learn
/// the key from a downloaded manifest, the catalogue or user preferences.
class HostEnginePackage {
  const HostEnginePackage(this.directory, {this.key = hostEnginePublicKey});
  final Directory directory;
  final String key;
  static const invalid = DownloadFailure(
    'engineUntrusted',
    'Install the signed Soulseek engine on the download device.',
  );
  static String get rid => switch (Abi.current()) {
    Abi.macosArm64 => 'osx-arm64',
    Abi.linuxArm64 => 'linux-arm64',
    Abi.linuxX64 => 'linux-x64',
    _ => throw invalid,
  };

  Future<({String binary, int version})> verify({
    int minimumVersion = 1,
  }) async {
    try {
      if (key.isEmpty) throw invalid;
      final manifest = File(p.join(directory.path, 'manifest.json'));
      final bytes = await manifest.readAsBytes();
      final signature = base64Decode(
        (await File('${manifest.path}.sig').readAsString()).trim(),
      );
      final valid = await Ed25519().verify(
        bytes,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(
            base64Decode(key),
            type: KeyPairType.ed25519,
          ),
        ),
      );
      if (!valid) throw invalid;
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final version = data['engineVersion'] as int;
      if (data['name'] != 'maian-soulseek-engine' ||
          data['apiVersion'] != 2 ||
          version < minimumVersion ||
          data['server'] != 'server.slsknet.org:2271')
        throw invalid;
      for (final name in ['maian-soulseek-engine', 'LICENSE']) {
        final relative = '$rid/$name';
        final entry = (data['files'] as List).singleWhere(
          (e) => e['rid'] == rid && e['path'] == relative,
        );
        final file = File(p.join(directory.path, relative));
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await file.length() != entry['size'] ||
            (await sha256.bind(file.openRead()).first).toString() !=
                entry['sha256'])
          throw invalid;
      }
      return (
        binary: p.join(directory.path, rid, 'maian-soulseek-engine'),
        version: version,
      );
    } catch (_) {
      throw invalid;
    }
  }
}
