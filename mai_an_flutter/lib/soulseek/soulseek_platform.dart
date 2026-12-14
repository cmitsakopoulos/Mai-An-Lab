import 'dart:async';

import 'package:mai_an_core/soulseek/platform.dart';
import 'package:maian_native/maian_native.dart';

export 'package:mai_an_core/soulseek/platform.dart';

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
