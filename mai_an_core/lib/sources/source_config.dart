/// Default verified Android Qobuz API pair used by the Flet app.
const kQobuzDefaultAppId = '312369995';
const kQobuzDefaultSecret = 'e79f8b9be485692b0e5f9dd895826368';

/// `[qobuz]` section of `config.toml` (`utils/config.py` `QobuzConfig`).
class QobuzConfig {
  const QobuzConfig({
    this.useAuthToken = false,
    this.emailOrUserid = '',
    this.passwordOrToken = '',
    this.appId = '',
    this.quality = 3,
    this.downloadBooklets = true,
    this.secrets = const [],
  });

  final bool useAuthToken;
  final String emailOrUserid;
  final String passwordOrToken;
  final String appId;
  final int quality;
  final bool downloadBooklets;
  final List<String> secrets;

  bool get hasCredentials =>
      emailOrUserid.trim().isNotEmpty && passwordOrToken.trim().isNotEmpty;

  String get effectiveAppId =>
      appId.trim().isNotEmpty ? appId.trim() : kQobuzDefaultAppId;

  String get effectiveSecret =>
      secrets.isNotEmpty && secrets.first.trim().isNotEmpty
      ? secrets.first.trim()
      : kQobuzDefaultSecret;

  static QobuzConfig fromToml(Object? section) {
    final m = section is Map ? section : const <Object?, Object?>{};
    final rawSecrets = m['secrets'];
    final secrets = <String>[
      if (rawSecrets is List)
        for (final s in rawSecrets)
          if (s != null && '$s'.isNotEmpty) '$s',
    ];
    return QobuzConfig(
      useAuthToken: _asBool(m['use_auth_token'], false),
      emailOrUserid: _asStr(m['email_or_userid'], ''),
      passwordOrToken: _asStr(m['password_or_token'], ''),
      appId: _asStr(m['app_id'], ''),
      quality: _asInt(m['quality'], 3),
      downloadBooklets: _asBool(m['download_booklets'], true),
      secrets: secrets,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is QobuzConfig &&
      other.useAuthToken == useAuthToken &&
      other.emailOrUserid == emailOrUserid &&
      other.passwordOrToken == passwordOrToken &&
      other.appId == appId &&
      other.quality == quality &&
      other.downloadBooklets == downloadBooklets &&
      secrets.length == other.secrets.length &&
      secrets.indexed.every((entry) => entry.$2 == other.secrets[entry.$1]);

  @override
  int get hashCode => Object.hash(
    useAuthToken,
    emailOrUserid,
    passwordOrToken,
    appId,
    quality,
    downloadBooklets,
    Object.hashAll(secrets),
  );
}

/// `[deezer]` section of `config.toml` (`utils/config.py` `DeezerConfig`).
class DeezerConfig {
  const DeezerConfig({
    this.arl = '',
    this.quality = 2,
    this.lowerQualityIfNotAvailable = true,
  });

  final String arl;
  final int quality;
  final bool lowerQualityIfNotAvailable;

  bool get hasCredentials => arl.trim().isNotEmpty;

  static DeezerConfig fromToml(Object? section) {
    final m = section is Map ? section : const <Object?, Object?>{};
    return DeezerConfig(
      arl: _asStr(m['arl'], ''),
      quality: _asInt(m['quality'], 2),
      lowerQualityIfNotAvailable: _asBool(
        m['lower_quality_if_not_available'],
        true,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DeezerConfig &&
      other.arl == arl &&
      other.quality == quality &&
      other.lowerQualityIfNotAvailable == lowerQualityIfNotAvailable;

  @override
  int get hashCode => Object.hash(arl, quality, lowerQualityIfNotAvailable);
}

/// The Soulseek client minor version Mai-An logs in with. Soulseek.NET's
/// licence (Additional Terms 5) requires a number no other client uses;
/// this one was checked on 2026-12-01. Changeable in Settings in case a
/// clash is reported.
const kSoulseekDefaultClientVersion = 20261201;

/// Why [v] can't be Mai-An's Soulseek client version, or null. Mirrors the
/// engine's `ServerConfig.ClientVersionProblem`.
String? soulseekClientVersionProblem(int v) {
  if (v < 1 || v > 2147483647) {
    return 'The client version must be a number from 1 to 2147483647';
  }
  if (v == 100 || (v >= 760 && v <= 7699999) || v == 9999) {
    return 'Client version $v belongs to another Soulseek client';
  }
  return null;
}

/// `[soulseek]` section: the on-phone Soulseek engine
/// (docs/SOULSEEK_INVESTIGATION.md). Off until the user turns it on.
class SoulseekConfig {
  const SoulseekConfig({
    this.enabled = false,
    this.username = '',
    this.password = '',
    this.listenPort = 0,
    this.shareFolder = '',
    this.uploadSlotsWifi = 3,
    this.uploadSlotsCellular = 1,
    this.clientVersion = kSoulseekDefaultClientVersion,
  });

  final bool enabled;
  final String username;
  final String password;

  /// The port the user's VPN forwards to this phone (D7); 0 = not set.
  final int listenPort;

  /// The folder shared with other users (Q1); '' = `Music/Soulseek Share`.
  final String shareFolder;

  /// Uploads at once (Q2), 1 to 10.
  final int uploadSlotsWifi;
  final int uploadSlotsCellular;

  /// The client minor version sent at login (see
  /// [kSoulseekDefaultClientVersion]).
  final int clientVersion;

  bool get hasCredentials => username.trim().isNotEmpty && password.isNotEmpty;

  bool get hasValidPort => listenPort >= 1024 && listenPort <= 65535;

  /// Shown in the source switch whenever it's turned on. What's missing
  /// (the engine, an account, the port) is said when it's used, instead of
  /// the pill vanishing without a word.
  bool get usable => enabled;

  static SoulseekConfig fromToml(Object? section) {
    final m = section is Map ? section : const <Object?, Object?>{};
    return SoulseekConfig(
      enabled: _asBool(m['enabled'], false),
      username: _asStr(m['username'], ''),
      password: _asStr(m['password'], ''),
      listenPort: _asInt(m['listen_port'], 0),
      shareFolder: _asStr(m['share_folder'], ''),
      uploadSlotsWifi: _asInt(m['upload_slots_wifi'], 3).clamp(1, 10),
      uploadSlotsCellular: _asInt(m['upload_slots_cellular'], 1).clamp(1, 10),
      clientVersion: _clientVersion(m['client_version']),
    );
  }

  static int _clientVersion(Object? raw) {
    final v = _asInt(raw, kSoulseekDefaultClientVersion);
    return soulseekClientVersionProblem(v) == null
        ? v
        : kSoulseekDefaultClientVersion;
  }

  @override
  bool operator ==(Object other) =>
      other is SoulseekConfig &&
      other.enabled == enabled &&
      other.username == username &&
      other.password == password &&
      other.listenPort == listenPort &&
      other.shareFolder == shareFolder &&
      other.uploadSlotsWifi == uploadSlotsWifi &&
      other.uploadSlotsCellular == uploadSlotsCellular &&
      other.clientVersion == clientVersion;

  @override
  int get hashCode => Object.hash(
    enabled,
    username,
    password,
    listenPort,
    shareFolder,
    uploadSlotsWifi,
    uploadSlotsCellular,
    clientVersion,
  );
}

/// `[downloads]` client settings (`utils/config.py` `DownloadsConfig`).
class DownloadsClientConfig {
  const DownloadsClientConfig({
    this.folder = '',
    this.maxConnections = 6,
    this.requestsPerMinute = 60,
    this.verifySsl = true,
  });

  final String folder;
  final int maxConnections;
  final int requestsPerMinute;
  final bool verifySsl;

  static DownloadsClientConfig fromToml(Object? section) {
    final m = section is Map ? section : const <Object?, Object?>{};
    return DownloadsClientConfig(
      folder: _asStr(m['folder'], ''),
      maxConnections: _asInt(m['max_connections'], 6),
      requestsPerMinute: _asInt(m['requests_per_minute'], 60),
      verifySsl: _asBool(m['verify_ssl'], true),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DownloadsClientConfig &&
      other.folder == folder &&
      other.maxConnections == maxConnections &&
      other.requestsPerMinute == requestsPerMinute &&
      other.verifySsl == verifySsl;

  @override
  int get hashCode =>
      Object.hash(folder, maxConnections, requestsPerMinute, verifySsl);
}

/// Bundled source configuration passed to [QobuzClient], [DeezerClient], and
/// download/search entry points.
class SourceConfig {
  const SourceConfig({
    this.qobuz = const QobuzConfig(),
    this.deezer = const DeezerConfig(),
    this.downloads = const DownloadsClientConfig(),
    this.defaultQuality = '',
    this.soulseek = const SoulseekConfig(),
  });

  final QobuzConfig qobuz;
  final DeezerConfig deezer;
  final SoulseekConfig soulseek;
  final DownloadsClientConfig downloads;

  /// `general.default_quality`: `""` (ask), `"mp3"`, `"cd"`, or `"hires"`.
  final String defaultQuality;

  static SourceConfig fromTomlMap(Map<String, Object?> doc) {
    final general = doc['general'];
    final dq = general is Map ? _asStr(general['default_quality'], '') : '';
    return SourceConfig(
      qobuz: QobuzConfig.fromToml(doc['qobuz']),
      deezer: DeezerConfig.fromToml(doc['deezer']),
      downloads: DownloadsClientConfig.fromToml(doc['downloads']),
      defaultQuality: dq.toLowerCase(),
      soulseek: SoulseekConfig.fromToml(doc['soulseek']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SourceConfig &&
      other.qobuz == qobuz &&
      other.deezer == deezer &&
      other.downloads == downloads &&
      other.defaultQuality == defaultQuality &&
      other.soulseek == soulseek;

  @override
  int get hashCode =>
      Object.hash(qobuz, deezer, downloads, defaultQuality, soulseek);
}

String _asStr(Object? v, String fallback) => switch (v) {
  null => fallback,
  String s => s,
  final Object o => '$o',
};

int _asInt(Object? v, int fallback) => switch (v) {
  int i => i,
  num n => n.toInt(),
  String s => int.tryParse(s) ?? fallback,
  _ => fallback,
};

bool _asBool(Object? v, bool fallback) => switch (v) {
  null => fallback,
  bool b => b,
  num n => n != 0,
  String s => const {'true', '1', 'yes'}.contains(s.trim().toLowerCase()),
  _ => fallback,
};
