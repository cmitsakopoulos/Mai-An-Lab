import 'package:flutter/services.dart';

import 'soulseek_session.dart' show SoulseekAccountStore;

/// Separate from shared source settings and from the Mac's pairing key.
class IPhoneSoulseekAccount implements SoulseekAccountStore {
  const IPhoneSoulseekAccount({this.simulatorFixture = false});
  @override
  final bool simulatorFixture;
  static const _channel = MethodChannel('mai_an/app');

  @override
  Future<({String username, String password})?> read() async {
    final saved = await _channel.invokeMapMethod<String, String>(
      'directSoulseekAccountRead',
      {'fixture': simulatorFixture},
    );
    if (saved == null) return null;
    return (username: saved['username']!, password: saved['password']!);
  }

  @override
  Future<void> save(String username, String password) =>
      _channel.invokeMethod<void>('directSoulseekAccountSave', {
        'fixture': simulatorFixture,
        'username': username.trim(),
        'password': password,
      });

  @override
  Future<void> forget() => _channel.invokeMethod<void>(
    'directSoulseekAccountForget',
    {'fixture': simulatorFixture},
  );
}
