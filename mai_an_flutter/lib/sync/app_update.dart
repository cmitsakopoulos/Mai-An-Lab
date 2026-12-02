import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'companion_client.dart';
import 'link_cost.dart';

/// Updates of this app, offered by the Mac Companion.
///
/// The Mac puts the offer in every ping (package, version, size, SHA-256).
/// A newer build, or the same version rebuilt (a different hash than the
/// APK we run from), becomes [AppUpdateState.available]; [update] downloads
/// it, checks the hash and hands it to Android's PackageInstaller, which
/// asks the user and refuses anything not signed with our own key.
///
/// The Soulseek engine (a separate APK) ships the same way, in the ping's
/// `engine_update`: a second [AppUpdater] with [AppUpdater.package] set.
/// The app's "Update now" installs it first, so one tap brings both to the
/// Mac's builds.

/// The Soulseek engine's package (SoulseekBridge.ENGINE_PACKAGE).
const soulseekEnginePackage = 'com.maian.soulseek_engine';

/// This install, as Android reports it.
class AppBuild {
  const AppBuild({
    required this.package,
    required this.versionCode,
    required this.versionName,
    required this.apkPath,
    this.lastUpdateTime = 0,
    this.signers = const [],
  });
  final String package;
  final int versionCode;
  final String versionName;
  final String apkPath;
  final int lastUpdateTime;

  /// SHA-256 (lowercase hex) of each signing certificate; empty if unknown.
  final List<String> signers;

  String get label => '$versionName ($versionCode)';

  static AppBuild? fromMap(Map<String, Object?>? m) => m == null
      ? null
      : AppBuild(
          package: '${m['package']}',
          versionCode: (m['versionCode'] as num).toInt(),
          versionName: '${m['versionName']}',
          apkPath: '${m['apkPath']}',
          lastUpdateTime: (m['lastUpdateTime'] as num?)?.toInt() ?? 0,
          signers: [for (final s in (m['signers'] as List? ?? const [])) '$s'],
        );
}

/// An install outcome: confirm, installed, declined, failed; [package] is
/// the app it was for (null from an older native side: this app).
typedef InstallResult = (String status, String? message, String? package);

/// The Android side, behind an interface for tests.
abstract class AppUpdatePlatform {
  /// Null where updates can't happen (desktop, tests without a platform).
  Future<AppBuild?> info();

  /// Another installed app (the Soulseek engine), or null if it isn't.
  Future<AppBuild?> packageInfo(String package);
  Future<String> sha256Of(String path);
  Future<bool> canInstall();
  Future<void> openInstallSettings();

  /// Start the install of [path] as [package] (null: this app); the
  /// outcome arrives on [results].
  Future<void> install(String path, {String? package});

  Stream<InstallResult> get results;
  Future<Directory> downloadDir();
}

class AndroidAppUpdatePlatform implements AppUpdatePlatform {
  AndroidAppUpdatePlatform() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'appUpdateStatus') {
        final a = Map<String, Object?>.from(call.arguments as Map);
        _results.add((
          '${a['status']}',
          a['message'] as String?,
          a['package'] as String?,
        ));
      }
      return null;
    });
  }

  static const _ch = MethodChannel('mai_an/app');
  final _results = StreamController<InstallResult>.broadcast();

  @override
  Stream<InstallResult> get results => _results.stream;

  @override
  Future<AppBuild?> info() async {
    if (!Platform.isAndroid) return null;
    try {
      return AppBuild.fromMap(
        await _ch.invokeMapMethod<String, Object?>('appInfo'),
      );
    } catch (e) {
      debugPrint('appInfo unavailable: $e');
      return null;
    }
  }

  @override
  Future<AppBuild?> packageInfo(String package) async {
    if (!Platform.isAndroid) return null;
    try {
      return AppBuild.fromMap(
        await _ch.invokeMapMethod<String, Object?>('packageInfo', package),
      );
    } catch (e) {
      debugPrint('packageInfo($package) unavailable: $e');
      return null;
    }
  }

  @override
  Future<String> sha256Of(String path) => Isolate.run(
    () async => '${await sha256.bind(File(path).openRead()).first}',
  );

  @override
  Future<bool> canInstall() async =>
      await _ch.invokeMethod<bool>('canInstallPackages') ?? false;

  @override
  Future<void> openInstallSettings() => _ch.invokeMethod('openInstallSettings');

  @override
  Future<void> install(String path, {String? package}) => _ch.invokeMethod(
    'installApk',
    package == null ? path : {'path': path, 'package': package},
  );

  @override
  Future<Directory> downloadDir() async {
    final d = Directory('${(await getTemporaryDirectory()).path}/app_update');
    await d.create(recursive: true);
    return d;
  }
}

enum AppUpdateState {
  /// Nothing offered, or nothing newer.
  none,

  /// The Mac offers exactly what we run.
  upToDate,
  available,
  downloading,
  verifying,

  /// "Install unknown apps" is off for this app.
  needsPermission,
  installing,
  failed,
}

class AppUpdater extends ChangeNotifier {
  AppUpdater({
    required this.pref,
    required this.savePref,
    AppUpdatePlatform? platform,
    this.package,
    this.installBlocked,
  }) : platform = platform ?? AndroidAppUpdatePlatform();

  /// The Soulseek engine's updater (the ping's `engine_update`).
  factory AppUpdater.engine({
    required Object? Function(String key) pref,
    required Future<void> Function(String key, Object? value) savePref,
    AppUpdatePlatform? platform,
    String? Function()? installBlocked,
  }) => AppUpdater(
    pref: pref,
    savePref: savePref,
    platform: platform,
    package: soulseekEnginePackage,
    installBlocked: installBlocked,
  );

  final AppUpdatePlatform platform;
  final Object? Function(String key) pref;
  final Future<void> Function(String key, Object? value) savePref;

  /// The app this updater installs: null for this app, else another
  /// package (the Soulseek engine), which may not be installed yet.
  final String? package;
  bool get isEngine => package != null;

  /// Why an install can't start right now (the engine is in use), or null.
  final String? Function()? installBlocked;

  /// What the download costs on the path in use (A5), shown before it
  /// starts; null or free: nothing to say.
  LinkCost? Function()? linkCost;

  /// The engine's updater, installed first by this app's [update], so one
  /// tap brings both to the Mac's builds.
  AppUpdater? engine;

  /// Signing keys of this app: an offer signed by any other key is refused
  /// before it is downloaded (Android would refuse it, and Mai-An won't
  /// trust an engine that isn't signed with them).
  List<String> trustedSigners = const [];

  /// The ping key this updater listens to.
  String get offerKey => isEngine ? 'engine_update' : 'app_update';

  /// A new build turned up (once per build): the app shows its dialog.
  void Function(AppUpdater updater)? onAvailable;

  AppBuild? build;
  AppUpdateState state = AppUpdateState.none;
  Map<String, Object?>? offer;
  CompanionClient? _client;
  double? progress;
  String error = '';
  File? _downloaded;
  bool _cancel = false;
  String? _ownSha;
  int _ownShaKey = -1;
  StreamSubscription<InstallResult>? _sub;

  String get _reportedPref =>
      isEngine ? 'engine_update_reported_sha' : 'app_update_reported_sha';
  String get _declinedPref =>
      isEngine ? 'engine_update_declined_sha' : 'app_update_declined_sha';

  bool _enabled = false;

  /// On Android. For the engine, [build] stays null until it's installed.
  bool get enabled => _enabled;

  /// The offer is signed with a key this phone won't accept.
  bool get keyMismatch {
    final s = offer?['signer'];
    return s is String &&
        s.isNotEmpty &&
        trustedSigners.isNotEmpty &&
        !trustedSigners.contains(s);
  }

  bool get busy =>
      _chaining ||
      state == AppUpdateState.downloading ||
      state == AppUpdateState.verifying ||
      state == AppUpdateState.installing;

  String get offerLabel {
    final o = offer;
    return o == null ? '' : '${o['version_name']} (${o['version_code']})';
  }

  /// "What's new", as written on the Mac's page ('' when none).
  String get notes => '${offer?['notes'] ?? ''}'.trim();

  int get offerSize => (offer?['size'] as num?)?.toInt() ?? 0;
  bool get offerIsDebug => offer?['debuggable'] == true;

  /// Same version number as ours: a rebuild, not a newer release.
  bool get isRebuild =>
      (offer?['version_code'] as num?)?.toInt() == build?.versionCode;

  /// Read this install's version and tell [CompanionClient] to send it.
  Future<void> init() async {
    final own = await platform.info();
    if (own == null) return;
    _enabled = true;
    trustedSigners = own.signers;
    if (isEngine) {
      await _refreshEngine();
    } else {
      build = own;
      CompanionClient.appHeaders = {
        ...CompanionClient.appHeaders,
        'X-App-Version': '${own.versionName}+${own.versionCode}',
        'X-App-Package': own.package,
      };
    }
    _sub = platform.results.listen(_onResult);
    // A previous run's download is useless once we've moved on.
    if (!isEngine) unawaited(_cleanup());
  }

  /// The engine as installed now (the user may remove or replace it at any
  /// time); true when it changed. The Mac sees its version in every request.
  Future<bool> _refreshEngine() async {
    final was = build;
    build = await platform.packageInfo(package!);
    final b = build;
    CompanionClient.appHeaders = {
      ...CompanionClient.appHeaders,
      'X-Engine-Version': b == null ? '' : '${b.versionName}+${b.versionCode}',
    };
    return was?.versionCode != b?.versionCode ||
        was?.lastUpdateTime != b?.lastUpdateTime;
  }

  Future<void> _cleanup() async {
    try {
      final d = await platform.downloadDir();
      if (state == AppUpdateState.none || state == AppUpdateState.upToDate) {
        for (final f in d.listSync()) {
          f.deleteSync();
        }
      }
    } catch (_) {}
  }

  Future<String?> _ownHash() async {
    final b = build;
    if (b == null) return null;
    if (_ownShaKey == b.lastUpdateTime && _ownSha != null) return _ownSha;
    try {
      _ownSha = await platform.sha256Of(b.apkPath);
      _ownShaKey = b.lastUpdateTime;
    } catch (e) {
      debugPrint('hashing our own APK failed: $e');
      _ownSha = null;
    }
    return _ownSha;
  }

  bool _evaluating = false;
  Object? _promptedSha;

  /// What makes an offer new: its bytes, and the Mac's "Send again"
  /// (`resent_at`), which offers the same build afresh.
  static String? offerIdentity(Map<String, Object?>? o) {
    if (o == null) return null;
    final again = o['resent_at'];
    return again == null ? '${o['sha256']}' : '${o['sha256']}@$again';
  }

  /// Every ping's offer (null: none). Cheap when nothing changed.
  Future<void> handleOffer(
    CompanionClient client,
    Map<String, Object?>? o,
  ) async {
    _client = client;
    if (!_enabled || _evaluating) return;
    var changed = false;
    if (isEngine && !busy) changed = await _refreshEngine();
    final b = build;
    if (b == null && !isEngine) return;
    final sameOffer = !changed && offerIdentity(o) == offerIdentity(offer);
    // Sent again while an install never reported back (Android's flow was
    // dismissed without a result): that install is over.
    if (!sameOffer && o != null && state == AppUpdateState.installing) {
      _abandonInstall();
    }
    // Notes can be edited on the Mac after the build is offered.
    if (sameOffer &&
        o != null &&
        offer != null &&
        o['notes'] != offer!['notes']) {
      offer = {...offer!, 'notes': o['notes']};
      notifyListeners();
    }
    if (busy && sameOffer) return;
    if (sameOffer &&
        offer != null &&
        state != AppUpdateState.none &&
        state != AppUpdateState.upToDate) {
      return;
    }
    _evaluating = true;
    try {
      offer = o;
      var next = await _judge(b, o);
      if (next == AppUpdateState.upToDate) await _reportInstalled(client);
      if (next == AppUpdateState.available && keyMismatch) {
        next = AppUpdateState.failed;
      }
      if (!busy) {
        state = next;
        error = next == AppUpdateState.failed ? _keyMessage : '';
      }
      notifyListeners();
      final id = offerIdentity(o);
      if (next == AppUpdateState.available &&
          id != _promptedSha &&
          pref(_declinedPref) != id) {
        _promptedSha = id;
        onAvailable?.call(this);
      }
    } finally {
      _evaluating = false;
    }
  }

  String get _keyMessage => isEngine
      ? "The Mac's Soulseek engine isn't signed with Mai An's key, so Mai An "
            "wouldn't trust it. Rebuild it with Mai An's signing key."
      : "The Mac's build is signed with a different key than this app, so "
            "Android won't install it over this one.";

  Future<AppUpdateState> _judge(AppBuild? b, Map<String, Object?>? o) async {
    if (o == null) return AppUpdateState.none;
    if (isEngine) {
      if (o['package'] != package) return AppUpdateState.none;
      // Not installed yet: the Mac's build is the first one.
      if (b == null) return AppUpdateState.available;
    }
    if (b == null || o['package'] != b.package) return AppUpdateState.none;
    final code = (o['version_code'] as num?)?.toInt() ?? 0;
    if (code < b.versionCode) return AppUpdateState.none;
    if (code > b.versionCode) return AppUpdateState.available;
    final mine = await _ownHash();
    if (mine == null) return AppUpdateState.none;
    return mine == o['sha256']
        ? AppUpdateState.upToDate
        : AppUpdateState.available;
  }

  /// The Mac learns we run its build (after an install, the new process
  /// does this on its first ping). Once per build.
  Future<void> _reportInstalled(CompanionClient c) async {
    final sha = offer?['sha256'];
    if (sha == null || pref(_reportedPref) == sha) return;
    await savePref(_reportedPref, sha);
    await c.postAppStatus('installed', target: _target);
  }

  String get _target => isEngine ? 'engine' : 'app';

  void _report(String state, {String? error}) =>
      unawaited(_client?.postAppStatus(state, error: error, target: _target));

  /// "Not now": don't pop the dialog again for this build (nor for the
  /// engine that came with it).
  Future<void> decline() async {
    final id = offerIdentity(offer);
    if (id != null) await savePref(_declinedPref, id);
    _report('declined');
    final e = engine;
    if (e != null && e.state == AppUpdateState.available) await e.decline();
  }

  /// The engine goes first and is worth waiting for: Android closes this
  /// app as soon as its own install starts.
  bool get engineFirst {
    final e = engine;
    return e != null &&
        !e.busy &&
        !e.keyMismatch &&
        (e.state == AppUpdateState.available ||
            e.state == AppUpdateState.failed);
  }

  Completer<void>? _installDone;

  /// [update], then wait until Android is done with it (installed, declined
  /// or failed). True when it was installed.
  Future<bool> updateAndWait({
    Duration timeout = const Duration(minutes: 10),
  }) async {
    await update();
    final done = _installDone;
    if (state == AppUpdateState.installing && done != null) {
      try {
        await done.future.timeout(timeout);
      } on TimeoutException {
        return false;
      }
    }
    return state == AppUpdateState.upToDate;
  }

  void cancel() {
    _cancel = true;
    if (_chaining) engine?.cancel();
  }

  /// Download, verify, install (the engine first, if it has an update).
  Future<void> update() async {
    final c = _client, o = offer;
    if (c == null || o == null || busy) return;
    if (keyMismatch) return _fail(_keyMessage, report: false);
    if (installBlocked?.call() case final why?) {
      return _fail(why, report: false);
    }
    _cancel = false;
    error = '';
    if (engineFirst) {
      // A failed engine install doesn't hold the app back: the engine's
      // own card says why and offers it again.
      _chaining = true;
      notifyListeners();
      try {
        await engine!.updateAndWait();
      } finally {
        _chaining = false;
      }
      if (_cancel) return notifyListeners();
    }
    try {
      var f = _downloaded;
      if (f == null || !f.existsSync() || f.lengthSync() != offerSize) {
        state = AppUpdateState.downloading;
        progress = 0;
        notifyListeners();
        final dir = await platform.downloadDir();
        // Named by the build's hash too, so a piece kept from a dropped
        // download is only ever continued with the same build.
        final sha = o['sha256'] is String ? o['sha256'] as String : '';
        f = File(
          '${dir.path}/${isEngine ? 'soulseek_engine' : 'mai_an'}_'
          '${o['version_code']}'
          '${sha.length >= 8 ? '_${sha.substring(0, 8)}' : ''}.apk',
        );
        await c.downloadAppUpdate(
          '${o['path'] ?? '/api/v1/app/apk'}',
          f,
          sha256: sha.isEmpty ? null : sha,
          cancelled: () => _cancel,
          progress: (got, total) {
            final t = total > 0 ? total : offerSize;
            progress = t > 0 ? got / t : null;
            notifyListeners();
          },
        );
        state = AppUpdateState.verifying;
        progress = null;
        notifyListeners();
        final digest = await platform.sha256Of(f.path);
        if (digest != o['sha256']) {
          try {
            f.deleteSync();
          } catch (_) {}
          throw const CompanionHttpError(
            'The download was damaged (checksum mismatch). Try again.',
          );
        }
        _downloaded = f;
        _report('downloaded');
      }
      if (!await platform.canInstall()) {
        state = AppUpdateState.needsPermission;
        notifyListeners();
        return;
      }
      await _install(c, f);
    } catch (e) {
      final cancelled = _cancel;
      _fail(cancelled ? '' : _describe(e), report: !cancelled);
      if (cancelled) {
        state = AppUpdateState.available;
        notifyListeners();
      }
    }
  }

  Future<void> _install(CompanionClient c, File f) async {
    _installAttempt++;
    state = AppUpdateState.installing;
    _installDone = Completer<void>();
    notifyListeners();
    _report('installing');
    await platform.install(f.path, package: package);
  }

  bool _chaining = false;

  /// The engine's update is running as the first half of this one.
  bool get chaining => _chaining;

  /// Settings → Install unknown apps; [resumed] continues on the way back.
  Future<void> allowInstalls() => platform.openInstallSettings();

  int _installAttempt = 0;

  /// How long an install may stay silent once the app is back in front.
  /// Android normally answers within a moment of its screen closing; when
  /// it doesn't (Play Protect's "scan this app?" cancelled, the screen
  /// swiped away), the install is over and no result will ever come.
  Duration installGrace = const Duration(seconds: 6);

  static const interruptedMessage =
      "The install didn't finish: Android's install screen was closed or "
      'cancelled (a Play Protect scan, for example). Try again.';

  /// The install stopped without a word from Android: offer it again.
  void _abandonInstall() {
    if (state != AppUpdateState.installing) return;
    _fail(interruptedMessage);
  }

  /// The app came back to the foreground: carry on if installs are now
  /// allowed; give up on an install Android has gone quiet about.
  Future<void> resumed() async {
    if (engine case final e?) unawaited(e.resumed());
    if (state == AppUpdateState.installing) {
      final attempt = _installAttempt;
      await Future<void>.delayed(installGrace);
      if (state == AppUpdateState.installing && attempt == _installAttempt) {
        _abandonInstall();
      }
      return;
    }
    if (state != AppUpdateState.needsPermission) return;
    final f = _downloaded, c = _client;
    if (f == null || c == null) return;
    if (await platform.canInstall()) {
      try {
        await _install(c, f);
      } catch (e) {
        _fail(_describe(e));
      }
    }
  }

  void _onResult(InstallResult r) {
    final (status, message, pkg) = r;
    // Each updater hears only its own installs (null: an older native
    // side, so this app's).
    final mine = isEngine
        ? pkg == package
        : (pkg == null || pkg == build?.package);
    if (!mine) return;
    switch (status) {
      case 'confirm':
        break; // Android's dialog is up
      case 'installed':
        state = AppUpdateState.upToDate;
        notifyListeners();
        _settle();
        if (isEngine) {
          unawaited(
            _refreshEngine().then((_) async {
              final c = _client;
              if (c != null) await _reportInstalled(c);
              notifyListeners();
            }),
          );
        }
      case 'declined':
        state = AppUpdateState.available;
        notifyListeners();
        _settle();
        _report('declined');
      default:
        _fail(message ?? 'The install failed');
    }
  }

  void _settle() {
    final d = _installDone;
    _installDone = null;
    if (d != null && !d.isCompleted) d.complete();
  }

  void _fail(String why, {bool report = true}) {
    state = AppUpdateState.failed;
    error = why;
    progress = null;
    notifyListeners();
    _settle();
    if (report && why.isNotEmpty) _report('failed', error: why);
  }

  String _describe(Object e) {
    if (e is CompanionAuthError) {
      return 'The Mac no longer accepts this phone. Pair again.';
    }
    if (e is CompanionHttpError) return e.message;
    if (isNetworkError(e)) {
      return 'Lost the connection to the Mac during the download.';
    }
    if (e is PlatformException) return e.message ?? e.code;
    return '$e';
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }
}

String formatBytes(int n) => n >= 1 << 20
    ? '${(n / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(n / 1024).toStringAsFixed(0)} kB';
