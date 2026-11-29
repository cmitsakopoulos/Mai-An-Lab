import 'dart:async';

import 'package:mai_an_lab/soulseek/soulseek_platform.dart';

/// The OS side, scripted.
class FakePlatform implements SoulseekPlatform {
  NetworkStatus net = const NetworkStatus(
    known: true,
    vpn: true,
    internet: true,
    validated: true,
    networkId: '100',
  );
  NotificationHealth health = const NotificationHealth(
    enabled: true,
    statusChannelOk: true,
    alertsChannelOk: true,
  );
  final netChanges = StreamController<NetworkStatus>.broadcast();
  final actionsCtl = StreamController<String>.broadcast();
  final alerts = <String>[];
  String? status;
  bool watching = false;
  EngineIdentity identity = const EngineIdentity(
    installed: true,
    trusted: true,
  );

  /// Answers for the next networkStatus() calls, then [net].
  final scripted = <NetworkStatus>[];

  void changeNetwork(NetworkStatus s) {
    net = s;
    netChanges.add(s);
  }

  @override
  Future<NetworkStatus> networkStatus() async =>
      scripted.isEmpty ? net : scripted.removeAt(0);
  @override
  Future<EngineIdentity> engineIdentity() async => identity;
  @override
  Stream<NetworkStatus> get networkChanges => netChanges.stream;
  @override
  Future<void> watchNetwork(bool on) async => watching = on;
  @override
  Future<NotificationHealth> notificationHealth() async => health;
  @override
  Future<void> openNotificationSettings() async {}
  @override
  Future<void> showStatus({
    required String title,
    required String content,
  }) async => status = '$title | $content';
  @override
  Future<void> clearStatus() async => status = null;
  @override
  Future<void> alert({required String title, required String content}) async =>
      alerts.add(title);
  @override
  Stream<String> get actions => actionsCtl.stream;
}
