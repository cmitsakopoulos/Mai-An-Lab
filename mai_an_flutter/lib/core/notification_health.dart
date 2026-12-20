import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:maian_native/maian_native.dart';
import 'package:permission_handler/permission_handler.dart';

import '../player/queue_store.dart' show Prefs;
import 'app_version.dart';
import 'progress_notify.dart';

/// Whether the app's messages can be seen (PLAN_NOTIFICATIONS.md, N6).
/// They are only OS notifications now, so when those are off the app says
/// so: a card on Home, and a row in Settings → Permissions. Nothing is shown
/// inside the app in their place.
class AppNotifications extends ChangeNotifier {
  AppNotifications({
    Future<({bool enabled, List<String> off})?> Function()? read,
    Future<bool> Function()? askPermission,
    Future<void> Function()? openSettings,
  }) : _read = read ?? MaianNative.notificationBlocks,
       _ask = askPermission ?? _askPermission,
       _open = openSettings ?? MaianNative.openNotificationSettings;

  /// The app's one.
  static AppNotifications instance = AppNotifications();

  final Future<({bool enabled, List<String> off})?> Function() _read;
  final Future<bool> Function() _ask;
  final Future<void> Function() _open;

  /// Where the card's Close is kept, per app version.
  static const _closedKey = 'notifications_off_card_closed_for';

  Prefs? _prefs;

  /// Notifications are off for the whole app.
  bool appOff = false;

  /// Message channels turned off one by one ("Problems", …).
  List<String> channelsOff = const [];

  bool _closed = false;

  bool get blocked => appOff || channelsOff.isNotEmpty;

  /// Home's card: while blocked, until closed.
  bool get showCard => blocked && !_closed;

  /// What's off, in a few words.
  String get summary => appOff
      ? 'Notifications are off for Mai An'
      : channelsOff.length == 1
      ? '${channelsOff.single} notifications are off'
      : '${channelsOff.join(' and ')} notifications are off';

  /// Settings → Permissions → "Show progress in the status bar" (L3).
  static const liveKey = 'live_progress';

  /// Long jobs may ask Android 16 for the status bar chip.
  bool get liveProgress => ProgressNotifier.liveAllowed;

  void setLiveProgress(bool on) {
    if (on == ProgressNotifier.liveAllowed) return;
    ProgressNotifier.liveAllowed = on;
    unawaited(_prefs?.set(liveKey, on));
    notifyListeners();
  }

  /// The card's Close stays closed until an update.
  void attach(Prefs prefs) {
    _prefs = prefs;
    _closed = prefs.getString(_closedKey, '') == kAppVersion;
    ProgressNotifier.liveAllowed = prefs.getBool(liveKey, true);
  }

  /// Reads the state again (at start and whenever the app comes back).
  Future<void> check() async {
    ({bool enabled, List<String> off})? r;
    try {
      r = await _read();
    } catch (e) {
      debugPrint('notification check failed: $e');
    }
    if (r == null) return;
    final off = !r.enabled;
    if (off == appOff && listEquals(r.off, channelsOff)) return;
    appOff = off;
    channelsOff = r.off;
    notifyListeners();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_prefs?.set(_closedKey, kAppVersion));
    notifyListeners();
  }

  /// Something would have been posted: a closed card comes back.
  void missed() {
    if (!blocked || !_closed) return;
    _closed = false;
    unawaited(_prefs?.set(_closedKey, ''));
    notifyListeners();
  }

  /// Turn on: asks for the permission while Android still shows the
  /// dialog, otherwise opens the app's notification settings, where each
  /// channel can be turned on too.
  Future<void> turnOn() async {
    if (appOff && await _ask()) {
      await check();
      if (!blocked) return;
    }
    await _open();
  }

  static Future<bool> _askPermission() async {
    try {
      if (Platform.isIOS) {
        final status = await MaianNative.requestNotificationPermission();
        return status == 'granted' || status == 'provisional';
      }
      return (await Permission.notification.request()).isGranted;
    } catch (e) {
      debugPrint('notification permission request failed: $e');
      return false;
    }
  }
}
