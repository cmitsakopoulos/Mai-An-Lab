import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show max;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/releases.dart';
import 'package:path_provider/path_provider.dart';

import '../core/progress_notify.dart';
import 'companion_client.dart';
import 'link_cost.dart';

/// Updates of this app, offered by the Mac Companion or found on GitHub.
///
/// The Mac puts the offer in every ping (package, version, size, SHA-256).
/// A newer build, or the same version rebuilt (a different hash than the
/// APK we run from), becomes [AppUpdateState.available]; [update] downloads
/// it, checks the hash and hands it to Android's PackageInstaller, which
/// asks the user and refuses anything not signed with our own key.
///
/// GitHub's latest release ([UpdateChecker]) is a second offer, used when
/// its version is newer than both this install and the Mac's offer. Its
/// download is checked twice: the hash GitHub published, then the APK's
/// own package, version and signing key ([AppUpdatePlatform.archiveInfo]).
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

  /// What a downloaded APK is (package, version, signing keys), or null
  /// when Android can't read it.
  Future<AppBuild?> archiveInfo(String path);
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
  Future<AppBuild?> archiveInfo(String path) async {
    if (!Platform.isAndroid) return null;
    try {
      return AppBuild.fromMap(
        await _ch.invokeMapMethod<String, Object?>('archiveInfo', path),
      );
    } catch (e) {
      debugPrint('archiveInfo unavailable: $e');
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

  /// The offer is exactly what we run (the Mac's build, or GitHub's
  /// latest release).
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
    GithubReleases? github,
  }) : platform = platform ?? AndroidAppUpdatePlatform(),
       github = github ?? GithubReleases();

  /// The Soulseek engine's updater (the ping's `engine_update`).
  factory AppUpdater.engine({
    required Object? Function(String key) pref,
    required Future<void> Function(String key, Object? value) savePref,
    AppUpdatePlatform? platform,
    String? Function()? installBlocked,
    GithubReleases? github,
  }) => AppUpdater(
    pref: pref,
    savePref: savePref,
    platform: platform,
    package: soulseekEnginePackage,
    installBlocked: installBlocked,
    github: github,
  );

  final AppUpdatePlatform platform;

  /// Where GitHub offers download from.
  final GithubReleases github;
  final Object? Function(String key) pref;
  final Future<void> Function(String key, Object? value) savePref;

  /// The app this updater installs: null for this app, else another
  /// package (the Soulseek engine), which may not be installed yet.
  final String? package;
  bool get isEngine => package != null;

  /// Why an install can't start right now (the engine is in use), or null.
  final String? Function()? installBlocked;

  /// The computer's client on the path in use now: a download follows it
  /// when the phone moves (the remote link to Wi-Fi or the cable).
  CompanionClient? Function()? liveClient;

  /// Looks for a direct path before a download starts on a relay
  /// ([SyncPaths.settleDirect]); ends early once [stop] says so.
  Future<void> Function(bool Function() stop)? findDirect;

  /// While a download runs over a relay: is there a better path now?
  Future<void> Function()? lookForBetter;

  /// Keeps the link while the job runs, also with the app in the
  /// background ([CompanionSyncManager.activity]): over the remote link the
  /// tunnel would close under the download otherwise.
  Future<void> Function(Future<void> Function() job)? holdLink;

  /// Waits for a dropped link to come back ([SyncPaths.linkBackAfterLoss]).
  Future<bool> Function(Duration max)? linkBack;

  /// Whether to carry on on the path the link came back on
  /// ([SyncPaths.pathGuard]), asked for as the download starts.
  Future<bool> Function() Function()? pathGuard;

  /// What the download costs on the path in use (A5), shown before it
  /// starts; null or free: nothing to say.
  LinkCost? Function()? linkCost;

  /// What a GitHub download costs (mobile data), from [UpdateChecker].
  LinkCost? Function()? githubCost;

  /// What the download of the offer in use costs, by where it comes from.
  LinkCost? get downloadCost =>
      fromGithub ? githubCost?.call() : linkCost?.call();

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

  /// The offer in use: the Mac's or GitHub's (see [_pick]).
  Map<String, Object?>? offer;
  Map<String, Object?>? _macOffer, _githubOffer;
  CompanionClient? _client;

  /// For the engine: whether GitHub's offer wins over the Mac's (it does
  /// while the app itself updates from GitHub, so the two match).
  bool Function()? preferGithub;

  /// The offer in use came from GitHub, not the Mac.
  bool get fromGithub => offer?['source'] == 'github';

  /// The Mac's offer, whether or not it is the one in use.
  Map<String, Object?>? get macOffer => _macOffer;

  /// GitHub's offer, whether or not it is the one in use.
  Map<String, Object?>? get githubOffer => _githubOffer;

  /// Where the user asked to get it when both have the same version
  /// ('mac' or 'github'); null: the newer of the two, the Mac on a tie.
  String? _chosen;

  /// The other source's offer of the same version, when there is one to
  /// switch to ([useOther]): a release on GitHub and on the Mac. Not for
  /// the engine (it follows the app), nor a rebuild of what we run.
  Map<String, Object?>? get otherOffer {
    final o = offer;
    if (isEngine || o == null || busy) return null;
    final alt = fromGithub ? _macOffer : _githubOffer;
    if (alt == null || !_sameVersion(o, alt)) return null;
    final mine = build?.versionName;
    if (mine != null && !isNewerVersion('${alt['version_name']}', mine)) {
      return null;
    }
    final s = alt['signer'];
    if (s is String &&
        s.isNotEmpty &&
        trustedSigners.isNotEmpty &&
        !trustedSigners.contains(s)) {
      return null;
    }
    return alt;
  }

  static bool _sameVersion(Map<String, Object?> a, Map<String, Object?> b) {
    final x = SemVer.tryParse('${a['version_name']}');
    return x != null && x == SemVer.tryParse('${b['version_name']}');
  }

  /// Get the update from the other source ([otherOffer]) instead.
  Future<void> useOther() async {
    final alt = otherOffer;
    if (alt == null) return;
    _chosen = alt['source'] == 'github' ? 'github' : 'mac';
    // The same update, from elsewhere: no new prompt for it.
    _promptedSha = offerIdentity(alt);
    await reconsider();
  }

  double? progress;
  String error = '';

  /// Show the download as a notification card (L1), so it carries on and
  /// can be followed with the app in the background. Off in tests unless
  /// they give [notifyBridge].
  bool notify = false;
  NotificationBridge? notifyBridge;

  /// Whether the app is on screen: in the background a finished download
  /// waits behind an "is ready" card, since Android won't open its install
  /// screen from the background.
  bool Function() inForeground = () => true;

  /// Where the download comes from, for the card (the computer's name).
  String Function() sourceName = () => 'your computer';

  /// The update is downloaded and checked, waiting for Install.
  bool get downloaded {
    final f = _downloaded;
    return f != null && f.existsSync() && f.lengthSync() == offerSize;
  }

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
    if (o == null) return '';
    final code = o['version_code'];
    return code == null
        ? '${o['version_name']}'
        : '${o['version_name']} ($code)';
  }

  /// "What's new": the Mac's notes, or the GitHub release's text.
  String get notes => '${offer?['notes'] ?? ''}'.trim();

  int get offerSize => (offer?['size'] as num?)?.toInt() ?? 0;
  bool get offerIsDebug => offer?['debuggable'] == true;

  /// Same version number as ours: a rebuild, not a newer release.
  bool get isRebuild =>
      !fromGithub &&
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
    if (!isEngine) unawaited(_cleanup());
  }

  /// Read the engine's install again (with no Companion there are no pings
  /// to do it). Nothing for this app's updater.
  Future<void> refreshInstalled() async {
    if (!isEngine || !_enabled || busy) return;
    if (await _refreshEngine()) notifyListeners();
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

  /// How long the piece of a download that was cut short is kept, for the
  /// next try to carry on from.
  static const keepPiece = Duration(days: 1);

  /// At the start: a finished download of an earlier run was installed or
  /// given up; a piece is kept for [keepPiece].
  Future<void> _cleanup() async {
    try {
      final d = await platform.downloadDir();
      if (state != AppUpdateState.none && state != AppUpdateState.upToDate) {
        return;
      }
      final old = DateTime.now().subtract(keepPiece);
      for (final f in d.listSync().whereType<File>()) {
        if (!f.path.endsWith('.part') || f.lastModifiedSync().isBefore(old)) {
          f.deleteSync();
        }
      }
    } catch (_) {}
  }

  /// This updater's downloads other than [keep] (another build's, or all
  /// once the phone runs the offer): each is as big as the app.
  Future<void> _dropDownloads({String? keep}) async {
    try {
      final d = await platform.downloadDir();
      for (final f in d.listSync().whereType<File>()) {
        final name = f.path.split('/').last;
        if (!name.startsWith('${_filePrefix}_')) continue;
        if (keep != null && f.path.startsWith(keep)) continue;
        f.deleteSync();
      }
    } catch (_) {}
  }

  String get _filePrefix => isEngine ? 'soulseek_engine' : 'mai_an';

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

  Future<void>? _running;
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
    _macOffer = o == null ? null : {...o, 'source': 'mac'};
    await reconsider();
  }

  /// GitHub's release build for this updater, or null (none, or not one
  /// to offer). From [UpdateChecker].
  Future<void> setGithubOffer(Map<String, Object?>? o) async {
    _githubOffer = o == null ? null : {...o, 'source': 'github'};
    await reconsider();
  }

  /// The Mac's offer, unless GitHub has a newer version (the engine's
  /// versions say nothing: it follows the app, see [preferGithub]).
  Map<String, Object?>? _pick() {
    final m = _macOffer, g = _githubOffer;
    if (g == null) return m;
    if (m == null) return g;
    if (isEngine) return preferGithub?.call() == true ? g : m;
    if (_chosen != null && _sameVersion(g, m)) {
      return _chosen == 'github' ? g : m;
    }
    return isNewerVersion('${g['version_name']}', '${m['version_name']}')
        ? g
        : m;
  }

  bool _again = false;

  /// Judge the offer in use again (a ping, a GitHub check, or the app's
  /// choice of source changed). Cheap when nothing changed.
  Future<void> reconsider() {
    if (!_enabled) return Future.value();
    // One evaluation at a time; a change meanwhile runs it once more, and
    // every caller waits for the end.
    if (_running case final r?) {
      _again = true;
      return r;
    }
    final done = Completer<void>();
    _running = done.future;
    () async {
      try {
        do {
          _again = false;
          await _reconsider();
        } while (_again);
        done.complete();
      } catch (e, st) {
        done.completeError(e, st);
      } finally {
        _running = null;
      }
    }();
    return done.future;
  }

  Future<void> _reconsider() async {
    final o = _pick();
    var changed = false;
    if (isEngine && !busy) changed = await _refreshEngine();
    final b = build;
    if (b == null && !isEngine) return;
    // The same bytes from the other source is a change too ([useOther]).
    final sameOffer =
        !changed &&
        offerIdentity(o) == offerIdentity(offer) &&
        o?['source'] == offer?['source'];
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
    final wasGithub = fromGithub;
    offer = o;
    var next = await _judge(b, o);
    if (next == AppUpdateState.upToDate) {
      if (!busy) unawaited(_dropDownloads());
      await _reportInstalled();
    }
    if (next == AppUpdateState.available && keyMismatch) {
      next = AppUpdateState.failed;
    }
    if (!busy) {
      state = next;
      error = next == AppUpdateState.failed ? _keyMessage : '';
    }
    notifyListeners();
    if (wasGithub != fromGithub) unawaited(engine?.reconsider());
    final id = offerIdentity(o);
    if (next == AppUpdateState.available &&
        id != _promptedSha &&
        pref(_declinedPref) != id) {
      _promptedSha = id;
      onAvailable?.call(this);
    }
  }

  String get _keyMessage => fromGithub
      ? 'The GitHub release is signed with Mai An\'s release key, and this '
            'phone runs a build signed with another (a development build), '
            'so Android won\'t install it over this one. Update it from the '
            'computer that built it.'
      : isEngine
      ? "The computer's Soulseek engine isn't signed with Mai An's key, so Mai An "
            "wouldn't trust it. Rebuild it with Mai An's signing key."
      : "The computer's build is signed with a different key than this app, so "
            "Android won't install it over this one.";

  Future<AppUpdateState> _judge(AppBuild? b, Map<String, Object?>? o) async {
    if (o == null) return AppUpdateState.none;
    if (o['source'] == 'github') return _judgeGithub(b, o);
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
    if (mine == o['sha256']) return AppUpdateState.upToDate;
    return !isEngine && _offeredBefore(b, o)
        ? AppUpdateState.none
        : AppUpdateState.available;
  }

  /// Whether the computer has offered [o] since before [b] was installed.
  /// Builds of one version differ only in their bytes: one installed by hand
  /// is the newer then, and the offer would put the older one back. "Send
  /// again" counts as offered now.
  static bool _offeredBefore(AppBuild b, Map<String, Object?> o) {
    final at = o['resent_at'] ?? o['published_at'];
    return at is num && b.lastUpdateTime > 0 && at < b.lastUpdateTime;
  }

  /// A release: newer by version (the app), or different bytes from the
  /// installed engine. Not newer is nothing to offer.
  Future<AppUpdateState> _judgeGithub(
    AppBuild? b,
    Map<String, Object?> o,
  ) async {
    if (o['package'] != (package ?? b?.package)) return AppUpdateState.none;
    if (isEngine) {
      if (b == null) return AppUpdateState.available;
      final mine = await _ownHash();
      if (mine == null) return AppUpdateState.none;
      return mine == o['sha256']
          ? AppUpdateState.upToDate
          : AppUpdateState.available;
    }
    final ours = SemVer.tryParse(b?.versionName);
    final theirs = SemVer.tryParse('${o['version_name']}');
    if (ours == null || theirs == null) return AppUpdateState.none;
    final c = theirs.compareTo(ours);
    return c > 0
        ? AppUpdateState.available
        : c == 0
        ? AppUpdateState.upToDate
        : AppUpdateState.none;
  }

  /// The Mac learns we run its build (after an install, the new process
  /// does this on its first ping). Once per build; not for GitHub's.
  Future<void> _reportInstalled() async {
    final c = _client;
    final sha = offer?['sha256'];
    if (c == null || fromGithub) return;
    if (sha == null || pref(_reportedPref) == sha) return;
    await savePref(_reportedPref, sha);
    await c.postAppStatus('installed', target: _target);
  }

  String get _target => isEngine ? 'engine' : 'app';

  /// Tell the Mac how its build is doing (GitHub's are none of its
  /// business).
  void _report(String state, {String? error}) {
    if (fromGithub) return;
    unawaited(_client?.postAppStatus(state, error: error, target: _target));
  }

  /// "Not now": don't pop the dialog again for this build (nor for the
  /// engine that came with it).
  Future<void> decline() async {
    final id = offerIdentity(offer);
    if (id != null) await savePref(_declinedPref, id);
    _report('declined');
    final e = engine;
    if (e != null && e.state == AppUpdateState.available) await e.decline();
    notifyListeners();
  }

  static const _reminderPref = 'update_reminder_dismissed';

  /// "Not now" was tapped for the update on offer, and it still waits:
  /// Settings shows a reminder card until it's dismissed.
  bool get deferred {
    final id = offerIdentity(offer);
    return state == AppUpdateState.available &&
        id != null &&
        pref(_declinedPref) == id &&
        pref(_reminderPref) != id;
  }

  /// The reminder card's ×: gone for this build.
  Future<void> dismissReminder() async {
    final id = offerIdentity(offer);
    if (id != null) await savePref(_reminderPref, id);
    notifyListeners();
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
    _endAttempt();
    if (_chaining) engine?.cancel();
  }

  /// Download, verify, install (the engine first, if it has an update).
  Future<void> update() async {
    final c = _client, o = offer;
    final gh = o?['source'] == 'github';
    if (o == null || busy || (!gh && c == null)) return;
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
    ProgressNotifier? card;
    try {
      var f = _downloaded;
      if (f == null || !f.existsSync() || f.lengthSync() != offerSize) {
        state = AppUpdateState.downloading;
        progress = 0;
        notifyListeners();
        final what = isEngine
            ? 'Downloading the Soulseek engine'
            : 'Downloading Mai An ${o['version_name'] ?? ''}'.trimRight();
        final from = gh ? 'GitHub' : sourceName();
        if (notify) {
          card = ProgressNotifier(
            isEngine ? 'update-engine' : 'update',
            what,
            onCancel: cancel,
            onTimeout: cancel,
            bridge: notifyBridge,
            look: ProgressLook(
              kind: 'update',
              from: gh ? ProgressEnd.github : ProgressEnd.computer,
              to: ProgressEnd.phone,
              peer: from,
              phases: const ['Download', 'Check'],
              live: true,
            ),
          );
          card.stage('Starting · from $from', phase: 0);
        }
        final started = DateTime.now();
        final dir = await platform.downloadDir();
        // Named by the build's hash too, so a piece kept from a dropped
        // download is only ever continued with the same build.
        final sha = o['sha256'] is String ? o['sha256'] as String : '';
        f = File(
          '${dir.path}/${_filePrefix}_'
          '${o['version_code'] ?? o['version_name']}'
          '${sha.length >= 8 ? '_${sha.substring(0, 8)}' : ''}.apk',
        );
        await _dropDownloads(keep: f.path);
        // What has really arrived, told to the Mac every second or so:
        // its count of bytes handed to the link runs megabytes ahead over
        // the relay and calls it done before the phone has it all.
        int? base;
        var told = DateTime.fromMillisecondsSinceEpoch(0);
        var telling = false;
        int? lastOwed;
        void tellMac(int got, int t) {
          if (gh || t <= 0) return;
          final last = got >= t;
          if (telling) {
            // The last count always goes, once the one in flight is back.
            if (last) lastOwed = got;
            return;
          }
          final now = DateTime.now();
          if (!last && now.difference(told) < const Duration(seconds: 1)) {
            return;
          }
          final cl = _client;
          if (cl == null) return;
          told = now;
          telling = true;
          unawaited(
            cl
                .postAppStatus(
                  'downloading',
                  target: _target,
                  got: got,
                  total: t,
                )
                .whenComplete(() {
                  telling = false;
                  final owed = lastOwed;
                  lastOwed = null;
                  if (owed != null) tellMac(owed, t);
                }),
          );
        }

        void onProgress(int got, int total) {
          final t = total > 0 ? total : offerSize;
          progress = t > 0 ? got / t : null;
          notifyListeners();
          tellMac(got, t);
          if (card != null && t > 0) {
            // The rate counts this run only: a resumed download starts
            // with the piece kept from before, which took no time now.
            base ??= got;
            final secs = DateTime.now().difference(started).inMilliseconds;
            final run = got - base!;
            final eta = run > 0 && secs > 2000
                ? ((t - got) * secs / run / 1000).round()
                : null;
            card.update(
              got,
              t,
              '${_mb(got)} of ${_mb(t)} · from $from'
              '${!gh && (linkCost?.call()?.relayed ?? false) ? ' through a relay' : ''}',
              phase: 0,
              eta: eta,
            );
          }
        }

        if (gh) {
          if (sha.isEmpty) {
            throw const _Refused('The release has no checksum for this file.');
          }
          await github.download(
            ReleaseAsset(
              name: '${o['name']}',
              size: offerSize,
              url: Uri.parse('${o['url']}'),
              sha256: sha,
            ),
            f,
            cancelled: () => _cancel,
            progress: onProgress,
          );
        } else {
          if (linkCost?.call()?.relayed ?? false) {
            card?.stage('Looking for a direct connection…', phase: 0);
          }
          final to = f;
          Future<void> job() => _fromComputer(
            c!,
            '${o['path'] ?? '/api/v1/app/apk'}',
            to,
            sha.isEmpty ? null : sha,
            onProgress,
          );
          await (holdLink?.call(job) ?? job());
        }
        state = AppUpdateState.verifying;
        progress = null;
        notifyListeners();
        card?.stage('Checking the download…', phase: 1);
        final digest = await platform.sha256Of(f.path);
        if (digest != o['sha256']) {
          try {
            f.deleteSync();
          } catch (_) {}
          throw const CompanionHttpError(
            'The download was damaged (checksum mismatch). Try again.',
          );
        }
        if (await _checkApk(f, gh) case final why?) {
          try {
            f.deleteSync();
          } catch (_) {}
          throw _Refused(why);
        }
        _downloaded = f;
        _report('downloaded');
      }
      if (!inForeground()) {
        // Android won't open its install screen from the background: the
        // card says it's ready and Install picks up from here.
        state = AppUpdateState.available;
        notifyListeners();
        card?.finish(
          'Tap Install to put it on this phone.',
          ('Install', 'update:install'),
          isEngine
              ? 'The Soulseek engine update is ready'
              : o['version_name'] == null
              ? 'The Mai An update is ready'
              : 'Mai An ${o['version_name']} is ready',
        );
        return;
      }
      card?.finish('');
      card = null;
      if (!await platform.canInstall()) {
        state = AppUpdateState.needsPermission;
        notifyListeners();
        return;
      }
      await _install(f);
    } catch (e) {
      final cancelled = _cancel;
      _fail(cancelled ? '' : _describe(e), report: !cancelled);
      if (cancelled) {
        state = AppUpdateState.available;
        notifyListeners();
        card?.finish('');
      } else {
        card?.finish(_describe(e), (
          'Try again',
          'update:install',
        ), "Couldn't download the update");
      }
    }
  }

  Completer<void>? _attempt;

  void _endAttempt() {
    final a = _attempt;
    if (a != null && !a.isCompleted) a.complete();
  }

  /// How often a running download checks its path.
  @visibleForTesting
  static Duration pathCheckEvery = const Duration(seconds: 2);

  /// The computer's build over the best path there is. A relay is where a
  /// connection starts, not where the download has to stay: it first gives
  /// a direct path a moment. Inside the remote link iroh moves the bytes to
  /// a direct path by itself; when the phone moves to another address (home
  /// Wi-Fi, the cable), or the link drops, the download carries on there
  /// from the byte it had.
  Future<void> _fromComputer(
    CompanionClient first,
    String path,
    File dest,
    String? sha,
    void Function(int got, int total) onProgress,
  ) async {
    await findDirect?.call(() => _cancel);
    final carryOn = pathGuard?.call();
    var got = 0, best = 0, tries = 0;
    // Another computer (the preferred one came back) has its own offer.
    CompanionClient here(CompanionClient was) {
      final now = liveClient?.call();
      return now != null && now.authToken == was.authToken ? now : was;
    }

    var c = here(first);
    while (true) {
      if (_cancel) throw const CompanionHttpError('Cancelled');
      final attempt = _attempt = Completer<void>();
      var moved = false, ticks = 0;
      final watch = Timer.periodic(pathCheckEvery, (_) {
        if (here(c).baseUrl != c.baseUrl) {
          moved = true;
          if (!attempt.isCompleted) attempt.complete();
        } else if (++ticks % 10 == 0 && (linkCost?.call()?.relayed ?? false)) {
          unawaited(lookForBetter?.call());
        }
      });
      try {
        await c.downloadAppUpdate(
          path,
          dest,
          sha256: sha,
          cancelled: () => _cancel || moved,
          abort: attempt.future,
          progress: (g, t) {
            got = g;
            onProgress(g, t);
          },
        );
        return;
      } catch (e) {
        if (_cancel) rethrow;
        if (!moved) {
          if (!isNetworkError(e) || linkBack == null) rethrow;
          // Three drops in a row without a new byte: say so.
          if (got > best) tries = 0;
          if (++tries > 3) rethrow;
          best = max(best, got);
          if (!await linkBack!(const Duration(seconds: 30))) rethrow;
          if (_cancel) rethrow;
          if (!(await carryOn?.call() ?? true)) rethrow;
        }
        c = here(c);
      } finally {
        watch.cancel();
        _attempt = null;
      }
    }
  }

  static String _mb(int bytes) {
    final mb = bytes / (1024 * 1024);
    return mb >= 100 ? '${mb.round()} MB' : '${mb.toStringAsFixed(1)} MB';
  }

  /// What the downloaded APK says it is, before Android sees it: this
  /// app's package (or the engine's), signed with this app's key, and (from
  /// GitHub) a newer version than the one installed. Null when it passes.
  Future<String?> _checkApk(File f, bool gh) async {
    final a = await platform.archiveInfo(f.path);
    if (a == null) {
      return gh ? "Android couldn't read the downloaded APK." : null;
    }
    final want = package ?? build?.package;
    if (want != null && a.package != want) {
      return 'The download is ${a.package}, not '
          '${isEngine ? 'the Soulseek engine' : 'Mai An'}. Not installing it.';
    }
    if (trustedSigners.isNotEmpty &&
        (gh || a.signers.isNotEmpty) &&
        !a.signers.any(trustedSigners.contains)) {
      return isEngine
          ? "The downloaded engine isn't signed with Mai An's key. Not "
                'installing it.'
          : "The download isn't signed with this app's key, so Android "
                "wouldn't install it over this one.";
    }
    final b = build;
    if (gh && b != null && a.versionCode <= b.versionCode) {
      return isEngine
          ? "The Soulseek engine on this phone is newer than the release's."
          : "The release isn't newer than the build on this phone.";
    }
    return null;
  }

  Future<void> _install(File f) async {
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
    final f = _downloaded;
    if (f == null) return;
    if (await platform.canInstall()) {
      try {
        await _install(f);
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
              await _reportInstalled();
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

  /// Something before the download went wrong (finding the release):
  /// shown where the update's progress would be.
  void failWith(String why) => _fail(why, report: false);

  void _fail(String why, {bool report = true}) {
    state = AppUpdateState.failed;
    error = why;
    progress = null;
    notifyListeners();
    _settle();
    if (report && why.isNotEmpty) _report('failed', error: why);
  }

  String _describe(Object e) {
    if (e is _Refused) return e.message;
    if (e is ReleaseError) return e.message;
    if (e is CompanionAuthError) {
      return 'The computer no longer accepts this phone. Pair again.';
    }
    if (e is CompanionHttpError) return e.message;
    if (isNetworkError(e) || e is TimeoutException) {
      return fromGithub
          ? 'Lost the connection to GitHub during the download. Try again: '
                'it carries on where it stopped.'
          : 'Lost the connection to the computer during the download.';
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

/// A download that isn't what it says it is.
class _Refused implements Exception {
  const _Refused(this.message);
  final String message;
}

String formatBytes(int n) => n >= 1 << 20
    ? '${(n / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(n / 1024).toStringAsFixed(0)} kB';
