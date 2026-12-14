import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/provider_credentials.dart';
import 'package:toml/toml.dart';

import '../sync/remote_link.dart' show SecretVault;

/// Only the device-backed vault can open this file. It is outside bundle
/// allowlists and contains no part of the pairing or catalogue state.
class ProviderConfigVault {
  ProviderConfigVault(this.file, this.vault);

  final File file;
  final SecretVault vault;

  Future<Map<String, Map<String, Object?>>> read() async {
    if (!await file.exists()) return {};
    final clear = await vault.open(await file.readAsString());
    // A sealed file copied from another phone has no usable key here.
    // Normal settings are still readable and the user may enter a new login.
    if (clear == null) return {};
    final raw = jsonDecode(clear) as Map<String, Object?>;
    return {
      for (final MapEntry(:key, :value) in raw.entries)
        key: Map<String, Object?>.from(value as Map),
    };
  }

  Future<void> write(Map<String, Map<String, Object?>> values) async {
    final sealed = await vault.seal(jsonEncode(values));
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    try {
      await tmp.writeAsString(sealed, flush: true);
      await tmp.rename(file.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }
}

/// Splits credential fields out of TOML at the parsed-key level, including
/// inline tables, quotes and dotted keys. Non-provider settings stay portable.
({String config, Map<String, Map<String, Object?>> credentials})
splitProviderConfig(String text) {
  final parsed = TomlDocument.parse(text).toMap();
  final credentials = <String, Map<String, Object?>>{};
  for (final MapEntry(key: source, value: keys)
      in providerCredentialKeys.entries) {
    final section = parsed[source];
    if (section is! Map) continue;
    final values = <String, Object?>{
      for (final key
          in (source == 'soulseek' ? const {'username', 'password'} : keys))
        if (section.containsKey(key)) key: section.remove(key),
    };
    if (values.isNotEmpty) credentials[source] = values;
  }
  return (
    config: credentials.isEmpty
        ? text
        : TomlDocument.fromMap(parsed).toString(),
    credentials: credentials,
  );
}
