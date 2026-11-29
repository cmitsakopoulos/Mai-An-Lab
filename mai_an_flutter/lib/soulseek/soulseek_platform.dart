import 'dart:async';

import 'package:maian_native/maian_native.dart';

/// The network this app's sockets use, as Android reports it.
class NetworkStatus {
  const NetworkStatus({
    required this.known,
    this.vpn = false,
    this.internet = false,
    this.validated = false,
    this.networkId = '',
  });

  /// False off Android or before the first answer: treated as "no VPN".
  final bool known;
  final bool vpn;
  final bool internet;
  final bool validated;

  /// Android's handle for the network. A VPN that reconnects or switches
  /// server comes back as a different id (D3: no silent reconnect).
  final String networkId;

  static const unknown = NetworkStatus(known: false);

  bool get isVpnUp => known && vpn && internet && networkId.isNotEmpty;

  factory NetworkStatus.fromMap(Map<String, Object?>? m) {
    if (m == null || m['known'] != true) return unknown;
    return NetworkStatus(
      known: true,
      vpn: m['vpn'] == true,
      internet: m['internet'] == true,
      validated: m['validated'] == true,
      networkId: '${m['networkId'] ?? ''}',
    );
  }

  bool sameAs(NetworkStatus o) =>
      known == o.known &&
      vpn == o.vpn &&
      internet == o.internet &&
      validated == o.validated &&
      networkId == o.networkId;

  @override
  String toString() =>
      'NetworkStatus(known: $known, vpn: $vpn, internet: $internet, '
      'id: $networkId)';
}

/// Whether the user can actually see what the session shows them.
class NotificationHealth {
  const NotificationHealth({
    required this.enabled,
    required this.statusChannelOk,
    required this.alertsChannelOk,
  });

  final bool enabled;
  final bool statusChannelOk;
  final bool alertsChannelOk;

  static const blocked = NotificationHealth(
    enabled: false,
    statusChannelOk: false,
    alertsChannelOk: false,
  );

  bool get ok => enabled && statusChannelOk && alertsChannelOk;

  factory NotificationHealth.fromMap(Map<String, Object?>? m) => m == null
      ? blocked
      : NotificationHealth(
          enabled: m['enabled'] == true,
          statusChannelOk: m['statusChannelOk'] == true,
          alertsChannelOk: m['alertsChannelOk'] == true,
        );
}

/// Whether the installed engine APK is the one Mai-An may trust.
class EngineIdentity {
  const EngineIdentity({
    required this.installed,
    required this.trusted,
    this.packageName = '',
    this.versionCode = 0,
  });

  final bool installed;

  /// Signed with Mai-An's own key (or a pinned engine key). An app that
  /// merely took the engine's package name is installed but not trusted.
  final bool trusted;
  final String packageName;
  final int versionCode;

  static const none = EngineIdentity(installed: false, trusted: false);

  factory EngineIdentity.fromMap(Map<String, Object?>? m) => m == null
      ? none
      : EngineIdentity(
          installed: m['installed'] == true,
          trusted: m['installed'] == true && m['trusted'] == true,
          packageName: '${m['package'] ?? ''}',
          versionCode: (m['versionCode'] as num?)?.toInt() ?? 0,
        );
}

/// The OS side of the Soulseek gate: network facts and the user-facing
/// notifications. A seam so the session's policy runs in tests.
abstract class SoulseekPlatform {
  Future<NetworkStatus> networkStatus();

  /// Pushes while [watchNetwork] is on.
  Stream<NetworkStatus> get networkChanges;
  Future<void> watchNetwork(bool on);

  Future<NotificationHealth> notificationHealth();
  Future<void> openNotificationSettings();

  /// The ongoing card (re-posted by the OS side if swiped away).
  Future<void> showStatus({required String title, required String content});
  Future<void> clearStatus();

  /// A heads-up card for a state change.
  Future<void> alert({required String title, required String content});

  /// Is the engine APK installed, and signed by a key Mai-An trusts?
  Future<EngineIdentity> engineIdentity();

  /// Buttons on the cards: `offline` (Go offline), `dismissed` (swiped; the
  /// card is already back).
  Stream<String> get actions;
}

/// [SoulseekPlatform] on maian_native (SoulseekBridge.kt).
class NativeSoulseekPlatform implements SoulseekPlatform {
  @override
  Future<NetworkStatus> networkStatus() async =>
      NetworkStatus.fromMap(await MaianNative.soulseekNetworkStatus());

  @override
  Stream<NetworkStatus> get networkChanges =>
      MaianNative.soulseekNetworkChanges.map(NetworkStatus.fromMap);

  @override
  Future<void> watchNetwork(bool on) => MaianNative.soulseekWatchNetwork(on);

  @override
  Future<NotificationHealth> notificationHealth() async =>
      NotificationHealth.fromMap(
        await MaianNative.soulseekNotificationHealth(),
      );

  @override
  Future<void> openNotificationSettings() =>
      MaianNative.openNotificationSettings();

  @override
  Future<void> showStatus({required String title, required String content}) =>
      MaianNative.soulseekShowStatus(title: title, content: content);

  @override
  Future<void> clearStatus() => MaianNative.soulseekClearStatus();

  @override
  Future<EngineIdentity> engineIdentity() async =>
      EngineIdentity.fromMap(await MaianNative.soulseekEngineIdentity());

  @override
  Future<void> alert({required String title, required String content}) =>
      MaianNative.soulseekAlert(title: title, content: content);

  @override
  Stream<String> get actions => MaianNative.notificationActions
      .where((a) => a.job == 'soulseek')
      .map((a) => a.action);
}
