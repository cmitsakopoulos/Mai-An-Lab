import 'dart:convert';
import 'dart:io';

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
    final values = {
      for (final MapEntry(:key, :value) in raw.entries)
        if (!removedProviderSections.contains(key))
          key: Map<String, Object?>.from(value as Map),
    };
    // Qobuz and Deezer logins saved before 5.3 are wiped on first read.
    if (values.length != raw.length) await write(values);
    return values;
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

/// Sections of logins for services removed in 5.3 (Qobuz, Deezer). Their
/// tables are dropped from the config file and the vault on first start.
const removedProviderSections = {'qobuz', 'deezer'};

/// What the vault keeps, by config section: never in the file itself, the raw
/// editor or a backup.
const _sealed = {
  'soulseek': {'username', 'password'},
  'assistant': {'gemini_api_key'},
};

/// Whether [values] of a section hold its secret, and not an empty default.
bool hasSecret(Map<String, Object?> values) =>
    switch (values['password'] ?? values['gemini_api_key']) {
      final String s => s.isNotEmpty,
      _ => false,
    };

/// Splits credential fields out of TOML at the parsed-key level, including
/// inline tables, quotes and dotted keys. Non-provider settings stay portable.
({String config, Map<String, Map<String, Object?>> credentials})
splitProviderConfig(String text) {
  final parsed = TomlDocument.parse(text).toMap();
  var removed = false;
  for (final section in removedProviderSections) {
    removed |= parsed.remove(section) != null;
  }
  final credentials = <String, Map<String, Object?>>{};
  for (final MapEntry(key: source, value: keys) in _sealed.entries) {
    final section = parsed[source];
    if (section is! Map) continue;
    final values = <String, Object?>{
      for (final key in keys)
        if (section.containsKey(key)) key: section.remove(key),
    };
    if (values.isNotEmpty) credentials[source] = values;
  }
  return (
    config: credentials.isEmpty && !removed
        ? text
        : TomlDocument.fromMap(parsed).toString(),
    credentials: credentials,
  );
}
