import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A tap or button on one of the app's own notifications.
/// `job == 'navigate'` carries a route target in [action].
typedef NotificationAction = ({String job, String action});

/// Dart side of FletAudioServicePlugin.kt. Same channel name and method names
/// as the Flet extension, because it is the same Kotlin.
///
/// iOS implements PCM decoding and playback effects. Android services return
/// null or do nothing on other platforms, so desktop
/// tests and `flutter run -d macos` don't need a fake.
abstract final class MaianNative {
  static const _channel = MethodChannel('com.flet.flet_audio_service/decode');

  /// The real OS, not `defaultTargetPlatform`, which widget tests report
  /// as Android: there the channel has no messenger.
  static bool get _android => !kIsWeb && Platform.isAndroid;

  static final _actions = StreamController<NotificationAction>.broadcast();
  static bool _listening = false;

  /// Notification taps and buttons. Subscribing installs the channel handler;
  /// call [takePendingNavigate] once afterwards for a cold-start tap.
  static Stream<NotificationAction> get notificationActions {
    _listen();
    return _actions.stream;
  }

  static final _network = StreamController<Map<String, Object?>>.broadcast();

  /// The app's default network as Android sees it, pushed on every change
  /// once [soulseekWatchNetwork] is on (see [soulseekNetworkStatus]).
  static Stream<Map<String, Object?>> get soulseekNetworkChanges {
    _listen();
    return _network.stream;
  }

  static final _engineEvents =
      StreamController<Map<String, Object?>>.broadcast();

  /// Events from the Soulseek engine over the binder link
  /// (SoulseekEngineLink.kt): `kind` is searchResponse, searchDone,
  /// transfer or ended.
  static Stream<Map<String, Object?>> get soulseekEngineEvents {
    _listen();
    return _engineEvents.stream;
  }

  static void _listen() {
    if (_listening || !_android) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      final a = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'notificationAction':
          _actions.add((
            job: a['job']?.toString() ?? '',
            action: a['action']?.toString() ?? '',
          ));
        case 'soulseekNetwork':
          _network.add(a.cast<String, Object?>());
        case 'soulseekEngineEvent':
          _engineEvents.add(a.cast<String, Object?>());
      }
      return null;
    });
  }

  // ── Soulseek gate (SoulseekBridge.kt) ────────────────────────────────────

  /// `{known, vpn, internet, validated, networkId}` for the network this
  /// app's sockets use right now. Null off Android.
  static Future<Map<String, Object?>?> soulseekNetworkStatus() async {
    final r = await _invoke<Map<Object?, Object?>>('soulseekNetworkStatus');
    return r?.cast<String, Object?>();
  }

  /// Start/stop pushing [soulseekNetworkChanges].
  static Future<void> soulseekWatchNetwork(bool on) =>
      _invoke<Object?>('soulseekWatchNetwork', {'on': on});

  /// `{enabled, statusChannelOk, alertsChannelOk}`. Null off Android.
  static Future<Map<String, Object?>?> soulseekNotificationHealth() async {
    final r = await _invoke<Map<Object?, Object?>>(
      'soulseekNotificationHealth',
    );
    return r?.cast<String, Object?>();
  }

  /// The ongoing "Soulseek is online" card, with a Go offline button. The
  /// Kotlin puts it straight back if it is swiped away (Android 14+ lets
  /// users dismiss ongoing cards).
  static Future<void> soulseekShowStatus({
    required String title,
    required String content,
  }) => _invoke<Object?>('soulseekShowStatus', {
    'title': title,
    'content': content,
  });

  static Future<void> soulseekClearStatus() =>
      _invoke<Object?>('soulseekClearStatus');

  /// `{installed, trusted, package, versionCode}` for the Soulseek engine
  /// APK. `trusted` only when it is signed with this app's key (or a
  /// pinned engine key). Null off Android.
  static Future<Map<String, Object?>?> soulseekEngineIdentity() async {
    final r = await _invoke<Map<Object?, Object?>>('soulseekEngineIdentity');
    return r?.cast<String, Object?>();
  }

  /// A call over the binder link to the Soulseek engine
  /// (`soulseekEngineBind`, `…Connect`, `…Search`, …). Unlike the other
  /// calls it throws: a [PlatformException] carries the engine's reason.
  /// Off Android it throws [UnsupportedError].
  static Future<Object?> soulseekEngine(
    String method, [
    Map<String, Object?>? args,
  ]) {
    if (!_android) {
      throw UnsupportedError('The Soulseek engine needs Android');
    }
    _listen();
    return _channel.invokeMethod<Object?>(method, args);
  }

  /// A heads-up card for a state change (online, offline, VPN lost).
  static Future<void> soulseekAlert({
    required String title,
    required String content,
  }) => _invoke<Object?>('soulseekAlert', {'title': title, 'content': content});

  /// Battery, storage, memory and the device, for the Mac companion's
  /// Health page: `{battery_level, charging, plugged, battery_temp,
  /// battery_health, battery_cycles?, storage_free, storage_total,
  /// mem_total, mem_free, power_save, thermal?, model, manufacturer,
  /// android, sdk}`. Null off Android.
  static Future<Map<String, Object?>?> deviceHealth() async {
    final r = await _invoke<Map<Object?, Object?>>('deviceHealth');
    return r?.cast<String, Object?>();
  }

  /// Whether the app's messages can be seen: `{enabled, off}`, `off` naming
  /// the message channels turned off. Null off Android.
  static Future<({bool enabled, List<String> off})?>
  notificationBlocks() async {
    final r = await _invoke<Map<Object?, Object?>>('notificationBlocks');
    if (r == null) return null;
    return (
      enabled: r['enabled'] == true,
      off: [for (final o in (r['off'] as List<Object?>? ?? const [])) '$o'],
    );
  }

  /// The system settings page for this app's notifications.
  static Future<void> openNotificationSettings() =>
      _invoke<Object?>('openNotificationSettings');

  /// A notification tap that launched the app before Dart was listening.
  static Future<String?> takePendingNavigate() =>
      _invoke('takePendingNavigate');

  /// Embedded art (sidecar as fallback), downscaled to a JPEG in the app
  /// cache, cached per [key]. Null when the file has none.
  static Future<String?> resolveArtwork({
    required String path,
    String? sidecar,
    required String key,
  }) =>
      _invoke('resolveArtwork', {'path': path, 'sidecar': sidecar, 'key': key});

  /// Drops audio_service's foreground state and wakelock, which its own
  /// stop() can't do (see releasePlaybackService in the Kotlin).
  static Future<void> releasePlaybackService() =>
      _invoke<Object?>('releasePlaybackService');

  /// One progress notification per [job]. While any job is running the
  /// Kotlin holds LibraryTaskService in the foreground (the job survives the
  /// screen going off) and shows the progress there; [done] ends the job and
  /// leaves a summary, or removes it when [content] is empty.
  static Future<void> showProgressNotification({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
  }) => _invoke<Object?>('showProgressNotification', {
    'job': job,
    'title': title,
    'content': content,
    'progress': progress,
    'total': total,
    'done': done,
    'cancellable': cancellable,
    'actionLabel': actionLabel,
    'actionTarget': actionTarget,
  });

  static Future<void> showAlert({
    required String key,
    String icon = '',
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  }) => _invoke<Object?>('showAlertNotification', {
    'key': key,
    'icon': icon,
    'title': title,
    'content': content,
    'navigateTo': navigateTo,
    'actionLabel': actionLabel,
    'actionTarget': actionTarget,
    'urgent': urgent,
    'channel': channel,
    'timeoutMs': timeoutMs,
    'replyTo': replyTo,
  });

  /// Replies typed on friends' notifications while Dart wasn't running
  /// (`identity\ntext` each); taken once.
  static Future<List<String>> takePendingReplies() async =>
      ((await _invoke<List<Object?>>('takePendingReplies')) ?? const [])
          .map((e) => '$e')
          .toList();

  static Future<void> cancelAlert(String key) =>
      _invoke<Object?>('cancelAlertNotification', {'key': key});

  /// Mobile decode of [path] to raw int16 LE mono PCM (22050 Hz, up to
  /// 120 s from the middle) in the app cache: (output file, sample rate).
  /// Throws on failure, unlike the other calls (the analyser counts it);
  /// null on desktop.
  static Future<({String path, int sampleRate})?> decodePcm(String path) async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return null;
    final r = await _channel.invokeMapMethod<String, Object?>('decodePcm', {
      'path': path,
    });
    final out = r?['output_path']?.toString() ?? '';
    final sr = r?['sample_rate'];
    if (out.isEmpty || sr is! int || sr <= 0) {
      throw PlatformException(
        code: 'DECODE_FAILED',
        message: 'decoder returned no PCM for $path',
      );
    }
    return (path: out, sampleRate: sr);
  }

  /// Puts the graphic EQ (DynamicsProcessing, EqEffect.kt) on the player's
  /// audio [session], one band per cutoff (Hz, each band's upper edge).
  /// False where the device can't (below Android 9) or off Android.
  static Future<bool> eqAttach(int session, List<double> cutoffs) async =>
      await _invoke<bool>('eqAttach', {
        'session': session,
        'cutoffs': cutoffs,
      }) ??
      false;

  /// Whether the device has DynamicsProcessing (Android 9+), so the graphic
  /// EQ runs there and the stock Equalizer isn't needed. False off Android.
  static Future<bool> eqHasDynamics() async =>
      await _invoke<bool>('eqHasDynamics') ?? false;

  /// The attached EQ's band gains (dB), one per cutoff; all flat bypasses it.
  static Future<void> eqSetGains(List<double> gains) =>
      _invoke<Object?>('eqSetGains', {'gains': gains});

  static Future<void> eqRelease() => _invoke<Object?>('eqRelease');

  // The Apple implementation is in the playback plugin where AVPlayerItem
  // owns the audio mix. Android uses the existing Kotlin processor channel.
  static const _appleEffects = MethodChannel('mai_an/audio_effects');

  static Future<void> appleEqSetGains(List<double> gains) =>
      _appleEffects.invokeMethod<void>('setGains', gains);
  static Future<void> appleSetBoost(double db) =>
      _appleEffects.invokeMethod<void>('setBoostDb', db);

  /// Punch's settings (PunchProcessor.kt), taken by the next audio buffer.
  static Future<void> punchSet(Map<String, Object?> params) =>
      !kIsWeb && Platform.isIOS
      ? _appleEffects.invokeMethod<void>('punchSet', params)
      : _invoke<Object?>('punchSet', params);

  /// Punch's live state: each band's gain (dB), the limiter's reduction
  /// (dB, ≤ 0), and whether audio is going through it. Null on desktop.
  static Future<({List<double> bands, double limiterDb, bool active})?>
  punchMeter() async {
    final r = !kIsWeb && Platform.isIOS
        ? await _appleEffects.invokeMapMethod<Object?, Object?>('punchMeter')
        : await _invoke<Map<Object?, Object?>>('punchMeter');
    if (r == null) return null;
    return (
      bands: [
        for (final v in (r['bands'] as List?) ?? const [])
          (v as num).toDouble(),
      ],
      limiterDb: (r['limiter'] as num?)?.toDouble() ?? 0,
      active: r['active'] == true,
    );
  }

  static Future<T?> _invoke<T>(String method, [Object? args]) async {
    if (!_android) return null;
    try {
      return await _channel.invokeMethod<T>(method, args);
    } catch (e) {
      debugPrint('MaianNative.$method failed: $e');
      return null;
    }
  }
}
