/// The credential fields the phone may provision to a paired download host.
/// These values belong to the private settings transport and local vaults.
library;

const providerCredentialKeys = {
  'qobuz': {
    'use_auth_token',
    'email_or_userid',
    'password_or_token',
    'app_id',
    'secrets',
  },
  'deezer': {'arl'},
  'soulseek': {
    'username',
    'password',
    'listen_port',
    'upload_slots_wifi',
    'upload_slots_cellular',
  },
};

/// Validates a complete provider login without retaining any unknown fields.
Map<String, Object?>? parseProviderCredentials(String source, Object? value) {
  final keys = providerCredentialKeys[source];
  if (keys == null || value is! Map || !value.keys.every(keys.contains)) {
    return null;
  }
  bool supplied(String key) => switch (value[key]) {
    final String s => s.trim().isNotEmpty,
    _ => false,
  };
  if (source == 'soulseek') {
    bool inRange(String key, int min, int max) {
      final n = value[key];
      return n is int && n >= min && n <= max;
    }

    if (!supplied('username') ||
        !supplied('password') ||
        !inRange('listen_port', 1024, 65535) ||
        !inRange('upload_slots_wifi', 1, 10) ||
        !inRange('upload_slots_cellular', 1, 10)) {
      return null;
    }
    return Map<String, Object?>.from(value);
  }
  if (source == 'deezer') {
    return supplied('arl') ? {'arl': value['arl']} : null;
  }
  final secrets = value['secrets'];
  if (!supplied('email_or_userid') ||
      !supplied('password_or_token') ||
      value['use_auth_token'] is! bool ||
      (value.containsKey('app_id') && value['app_id'] is! String) ||
      (secrets != null &&
          (secrets is! List || secrets.any((s) => s is! String)))) {
    return null;
  }
  return Map<String, Object?>.from(value);
}
