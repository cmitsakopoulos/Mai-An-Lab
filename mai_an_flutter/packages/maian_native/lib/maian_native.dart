import 'dart:async';
import 'dart:io' show File, FileSystemException, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A tap or button on one of the app's own notifications.
/// `job == 'navigate'` carries a route target in [action].
typedef NotificationAction = ({String job, String action});

/// What [MaianNative.punchMeter] answers.
typedef PunchMeter = ({
  List<double> bands,
  List<double> levels,
  List<double> averages,
  double limiterDb,
  double headroomDb,
  bool active,
});

/// Dart side of FletAudioServicePlugin.kt. Same channel name and method names
/// as the Flet extension, because it is the same Kotlin.
///
/// iOS implements PCM decoding, playback effects, artwork and photo picking.
/// Android services return null or do nothing on other platforms, so desktop
/// tests and `flutter run -d macos` don't need a fake.
abstract final class MaianNative {
  static const _channel = MethodChannel('com.flet.flet_audio_service/decode');

  /// The real OS, not `defaultTargetPlatform`, which widget tests report
  /// as Android: there the channel has no messenger.
  static bool get _android => !kIsWeb && Platform.isAndroid;
  static bool get _ios => !kIsWeb && Platform.isIOS;

  static final _actions = StreamController<NotificationAction>.broadcast();
  static bool _listening = false;

  /// Notification taps and buttons. Subscribing installs the channel handler;
  /// call [takePendingNavigate] once afterwards for a cold-start tap.
  static Stream<NotificationAction> get notificationActions {
    _listen();
    return _actions.stream;
  }

  static final _network = StreamController<Map<String, Object?>>.broadcast();

  static StreamController<Map<String, Object?>>? _bonjour;

  /// iOS: Mac Companions found by Bonjour (BonjourBrowser.swift), as long
  /// as the stream is listened to. Each event is the beacon's fields plus
  /// `event` (`found` or `lost`) and `bonjour` (the service name). Empty
  /// elsewhere: Android hears the UDP beacon.
  static Stream<Map<String, Object?>> bonjourServices() {
    if (!_ios) return const Stream.empty();
    late final StreamController<Map<String, Object?>> c;
    c = StreamController<Map<String, Object?>>(
      onListen: () {
        _bonjour?.close();
        _bonjour = c;
        _listen();
        _invokeMobile<void>('bonjourStart');
      },
      onCancel: () {
        if (identical(_bonjour, c)) {
          _bonjour = null;
          _invokeMobile<void>('bonjourStop');
        }
      },
    );
    return c.stream;
  }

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
    if (_listening || !(_android || _ios)) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      final a = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'notificationAction':
          _actions.add((
            job: a['job']?.toString() ?? '',
            action: a['action']?.toString() ?? '',
          ));
        case 'bonjourFound':
          _bonjour?.add({...a.cast<String, Object?>(), 'event': 'found'});
        case 'bonjourLost':
          _bonjour?.add({...a.cast<String, Object?>(), 'event': 'lost'});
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
  /// android, sdk}`. iOS (DeviceHealth.swift) leaves out what it can't
  /// read: battery temperature, health, cycles, the charger and the OS
  /// keys. Null off Android and iOS.
  static Future<Map<String, Object?>?> deviceHealth() async {
    final r = await _invokeMobile<Map<Object?, Object?>>('deviceHealth');
    return r?.cast<String, Object?>();
  }

  /// Whether the app's messages can be seen: `{enabled, off}`, `off` naming
  /// the message channels turned off. Null off Android.
  static Future<({bool enabled, List<String> off})?>
  notificationBlocks() async {
    final r = await _invokeMobile<Map<Object?, Object?>>('notificationBlocks');
    if (r == null) return null;
    return (
      enabled: r['enabled'] == true,
      off: [for (final o in (r['off'] as List<Object?>? ?? const [])) '$o'],
    );
  }

  /// The system settings page for this app's notifications.
  static Future<void> openNotificationSettings() =>
      _invokeMobile<Object?>('openNotificationSettings');

  /// A notification tap that launched the app before Dart was listening.
  static Future<String?> takePendingNavigate() =>
      _invokeMobile('takePendingNavigate');

  /// Arm the iOS UI engine only after the router is listening. Other native
  /// events (including discovery and job callbacks) can start before the UI.
  static Future<List<String>> takeNotificationRoutes() async {
    if (_ios) {
      final routes = await _invokeMobile<List<Object?>>(
        'takeNotificationRoutes',
      );
      return routes?.whereType<String>().toList() ?? const [];
    }
    final target = await takePendingNavigate();
    return [?target];
  }

  /// iOS: whether this app may post notifications (`granted`, `denied`,
  /// `notDetermined`, `provisional`). Null elsewhere.
  static Future<String?> notificationPermission() =>
      _ios ? _invokeMobile('notificationPermission') : Future.value();

  /// iOS: asks once (iOS shows the prompt only while `notDetermined`) and
  /// returns [notificationPermission]. Null elsewhere.
  static Future<String?> requestNotificationPermission() =>
      _ios ? _invokeMobile('requestNotificationPermission') : Future.value();

  /// iOS: sets the app icon badge count (0 clears it). Returns true when the
  /// OS accepted the update; false off iOS or when the update failed (for
  /// example before notification permission is granted).
  static Future<bool> setBadgeCount(int count) async {
    if (!_ios) return false;
    try {
      await _channel.invokeMethod<Object?>('setBadgeCount', {
        'count': count < 0 ? 0 : count,
      });
      return true;
    } catch (e) {
      debugPrint('MaianNative.setBadgeCount failed: $e');
      return false;
    }
  }

  /// iOS: `{notifications, microphone, speechRecognition, camera,
  /// localNetwork}`, each `granted`, `denied`, `restricted`, `provisional` or
  /// `notDetermined`. Reading the local network status asks for it the first
  /// time (PermissionStatus.swift). Null elsewhere.
  static Future<Map<String, String>?> permissionStatuses() async {
    if (!_ios) return null;
    final r = await _invokeMobile<Map<Object?, Object?>>('permissionStatuses');
    return r?.map((k, v) => MapEntry('$k', '$v'));
  }

  /// iOS: asks for one of [permissionStatuses]' permissions and returns its
  /// status. Null elsewhere.
  static Future<String?> requestPermission(String name) =>
      _ios ? _invokeMobile('requestPermission', name) : Future.value();

  /// iOS: the share sheet for the file at [path] (FileShare.swift). True
  /// when something was shared. False elsewhere.
  static Future<bool> shareFile(String path) async =>
      _ios && await _invokeMobile<bool>('shareFile', path) == true;

  /// iOS: the app's name as Files shows its folder ("Mai An"). Null
  /// elsewhere.
  static Future<String?> appName() =>
      _ios ? _invokeMobile('appName') : Future.value();

  /// Embedded art (sidecar as fallback), downscaled to a JPEG in the app
  /// cache, cached per [key]. Null when the file has none.
  static Future<String?> resolveArtwork({
    required String path,
    String? sidecar,
    required String key,
  }) async {
    final cover = await _invokeMobile<String>('resolveArtwork', {
      'path': path,
      'sidecar': sidecar,
      'key': key,
    });
    if (cover != null) await artworkUsed(cover);
    return cover;
  }

  /// Whether [smallCover] works here. The iPhone's side isn't written yet.
  static bool get makesSmallCovers => _android;

  /// The cover of the song file at [path] (its own, else [sidecar], its
  /// folder's) as a JPEG of at most [maxPx] and [maxBytes], with the size of
  /// the whole picture; null without one.
  static Future<({Uint8List bytes, int width, int height})?> smallCover({
    required String path,
    String? sidecar,
    required int maxPx,
    required int maxBytes,
  }) async {
    final r = await _invoke<Map<Object?, Object?>>('smallCover', {
      'path': path,
      'sidecar': sidecar,
      'maxPx': maxPx,
      'maxBytes': maxBytes,
    });
    return switch (r) {
      {
        'bytes': final Uint8List bytes,
        'width': final int width,
        'height': final int height,
      } =>
        (bytes: bytes, width: width, height: height),
      _ => null,
    };
  }

  /// Whether [pickPicture] works here.
  static bool get picksPictures =>
      pictureOf != null ||
      _picturePlatform == TargetPlatform.android ||
      _picturePlatform == TargetPlatform.iOS;

  static TargetPlatform? get _picturePlatform =>
      picturePlatformForTesting ??
      (_ios
          ? TargetPlatform.iOS
          : _android
          ? TargetPlatform.android
          : null);

  @visibleForTesting
  static TargetPlatform? picturePlatformForTesting;

  /// In place of the phone's photo picker.
  @visibleForTesting
  static Future<Uint8List?> Function()? pictureOf;

  /// Lets the user pick one of the pictures on this phone: a square JPEG of
  /// at most [maxPx] and [maxBytes], or null when they picked none. Throws a
  /// [PlatformException] when it can't be read.
  static Future<Uint8List?> pickPicture({
    required int maxPx,
    required int maxBytes,
    int? requestId,
  }) async {
    if (pictureOf case final pick?) return pick();
    if (!picksPictures) return null;
    // Unlike optional services, Edit distinguishes an unreadable photo from
    // cancellation. Keep Android's existing null fallback on channel errors.
    try {
      return await _channel.invokeMethod<Uint8List>('pickPicture', {
        if (_picturePlatform == TargetPlatform.iOS && requestId != null)
          'requestId': requestId,
        'maxPx': maxPx,
        'maxBytes': maxBytes,
      });
    } on MissingPluginException {
      if (_picturePlatform == TargetPlatform.android) return null;
      throw PlatformException(
        code: 'no_picker',
        message: 'Couldn’t open Photos.',
      );
    } on PlatformException {
      if (_picturePlatform == TargetPlatform.android) return null;
      rethrow;
    }
  }

  /// Release only the iPhone picker owned by the closing Edit sheet.
  static Future<void> cancelPicture(int requestId) async {
    if (_picturePlatform == TargetPlatform.iOS && pictureOf == null) {
      await _channel.invokeMethod<void>('cancelPicture', requestId);
    }
  }

  /// Dates a cover in the app's cache to now, so that clearing old ones out
  /// leaves it: the screens keep its path for as long as the app runs.
  @visibleForTesting
  static Future<void> artworkUsed(String cover) async {
    try {
      await File(cover).setLastModified(DateTime.now());
    } on FileSystemException {
      // Gone, or not ours to date.
    }
  }

  /// Drops audio_service's foreground state and wakelock, which its own
  /// stop() can't do (see releasePlaybackService in the Kotlin).
  static Future<void> releasePlaybackService() =>
      _invoke<Object?>('releasePlaybackService');

  /// One progress notification per [job]. While any job is running the
  /// Kotlin holds LibraryTaskService in the foreground (the job survives the
  /// screen going off) and shows the progress there; [done] ends the job and
  /// leaves a summary, or removes it when [content] is empty. iOS has no
  /// ongoing cards: MaianNotifications.swift posts only the summary.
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
    Map<String, Object?> look = const {},
  }) => _ios && !done
      ? Future.value()
      : _invokeMobile<Object?>('showProgressNotification', {
          'job': job,
          'title': title,
          'content': content,
          'progress': progress,
          'total': total,
          'done': done,
          'cancellable': cancellable,
          'actionLabel': actionLabel,
          'actionTarget': actionTarget,
          'look': look,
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
  }) => _invokeMobile<Object?>('showAlertNotification', {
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
      ((await _invokeMobile<List<Object?>>('takePendingReplies')) ?? const [])
          .map((e) => '$e')
          .toList();

  static Future<void> cancelAlert(String key) =>
      _invokeMobile<Object?>('cancelAlertNotification', {'key': key});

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

  /// Punch's live state over the last [window], as it is being heard: each
  /// band's gain (dB, the furthest from 0), its level and its running average
  /// (dBFS), what the limiter takes back (dB, ≤ 0), how far a loud song is
  /// turned down (dB, ≤ 0), and whether audio is going through it. The
  /// iPhone's engine answers the gains and the limiter only. Null on desktop.
  static Future<PunchMeter?> punchMeter({
    Duration window = const Duration(milliseconds: 60),
  }) async {
    final args = {'windowMs': window.inMilliseconds};
    final r = !kIsWeb && Platform.isIOS
        ? await _appleEffects.invokeMapMethod<Object?, Object?>(
            'punchMeter',
            args,
          )
        : await _invoke<Map<Object?, Object?>>('punchMeter', args);
    if (r == null) return null;
    List<double> list(String k) => [
      for (final v in (r[k] as List?) ?? const []) (v as num).toDouble(),
    ];
    double number(String k) => (r[k] as num?)?.toDouble() ?? 0;
    return (
      bands: list('bands'),
      levels: list('levels'),
      averages: list('averages'),
      limiterDb: number('limiter'),
      headroomDb: number('headroom'),
      active: r['active'] == true,
    );
  }

  /// [_invoke], and on iOS too, for the calls MaianPcmPlugin.swift answers
  /// the way the Kotlin does (resolveArtwork: ArtworkResolver.swift;
  /// deviceHealth: DeviceHealth.swift).
  static Future<T?> _invokeMobile<T>(String method, [Object? args]) async {
    if (kIsWeb || !Platform.isIOS) return _invoke<T>(method, args);
    try {
      return await _channel.invokeMethod<T>(method, args);
    } catch (e) {
      debugPrint('MaianNative.$method failed: $e');
      return null;
    }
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
