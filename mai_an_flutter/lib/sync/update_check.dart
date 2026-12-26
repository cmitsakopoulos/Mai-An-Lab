import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/releases.dart';

import 'app_update.dart';
import 'link_cost.dart';

/// Looks on GitHub for a newer Mai An: once a day (when
/// `general.check_updates` is on) and whenever "Check now" is tapped. What
/// it finds becomes [AppUpdater]'s GitHub offer; nothing downloads until
/// the user taps Update. No Companion needed.
///
/// Each check reads one release's metadata from api.github.com (a few kB,
/// no account). The Soulseek engine comes along with an app update from
/// GitHub, and can be installed from here when it's missing.
class UpdateChecker extends ChangeNotifier {
  UpdateChecker({
    required this.app,
    required this.pref,
    required this.savePref,
    required this.enabled,
    GithubReleases? github,
    this.metered,
    DateTime Function()? clock,
  }) : github = github ?? GithubReleases(),
       _clock = clock ?? DateTime.now;

  final AppUpdater app;
  final Object? Function(String key) pref;
  final Future<void> Function(String key, Object? value) savePref;

  /// `general.check_updates`: the daily check (Check now always works).
  final bool Function() enabled;
  final GithubReleases github;

  /// Whether the phone is on mobile data right now.
  final Future<bool> Function()? metered;
  final DateTime Function() _clock;

  AppUpdater? get engine => app.engine;

  static const lastCheckPref = 'update_check_at';
  static const interval = Duration(hours: 23);
  static const defaultFirstAfter = Duration(seconds: 20);
  static const pollEvery = Duration(hours: 1);

  /// When GitHub last answered.
  DateTime? get lastCheck =>
      DateTime.tryParse('${pref(lastCheckPref) ?? ''}')?.toLocal();

  /// The newest release GitHub knows of, from the last check this run.
  Release? latest;
  bool checking = false;
  bool installingEngine = false;

  /// The engine is built for Android 10 (API 29) and newer
  /// (soulseek_engine/SoulseekEngine.csproj, SupportedOSPlatformVersion).
  static const engineMinSdk = 29;
  static const engineTooOld =
      'Soulseek needs Android 10 or newer. This phone runs an older '
      'version, so Soulseek isn’t available on it.';

  /// This phone's Android API level, once known; null elsewhere.
  int? androidSdk;

  /// The engine can't run here: nothing offers to install it.
  bool get engineUnsupported =>
      androidSdk != null && androidSdk! < engineMinSdk;

  /// Why the last check (or engine install) didn't work; null when it did.
  String? error;

  bool _metered = false;

  /// What a GitHub download costs now: null on Wi-Fi.
  LinkCost? get cost =>
      _metered ? const LinkCost(relayed: false, metered: true) : null;

  Timer? _timer;

  /// Check now if a day has passed, then look again every hour.
  void start({Duration firstAfter = defaultFirstAfter}) {
    app.githubCost = engine?.githubCost = () => cost;
    _timer?.cancel();
    _timer = Timer(firstAfter, () {
      unawaited(checkIfDue());
      _timer = Timer.periodic(pollEvery, (_) => unawaited(checkIfDue()));
    });
  }

  bool get due {
    final at = lastCheck;
    return at == null || _clock().difference(at) >= interval;
  }

  Future<void> checkIfDue() async {
    if (!enabled() || !due || checking || !app.enabled) return;
    await check();
  }

  /// Ask GitHub now. True when it answered.
  Future<bool> check() async {
    if (checking) return false;
    checking = true;
    error = null;
    notifyListeners();
    try {
      await refreshCost();
      final r = await github.latest();
      latest = r;
      await savePref(lastCheckPref, _clock().toUtc().toIso8601String());
      await _offer(r);
      return true;
    } catch (e) {
      error = describe(e);
      debugPrint('update check failed: $e');
      return false;
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  /// The Updates page opened: what a download costs now, and whether the
  /// engine is (still) installed.
  Future<void> refreshLocal() async {
    await engine?.refreshInstalled();
    await refreshCost();
  }

  Future<void> refreshCost() async {
    var m = false;
    try {
      m = await metered?.call() ?? false;
    } catch (_) {}
    if (m != _metered) {
      _metered = m;
      notifyListeners();
    }
  }

  Future<void> _offer(Release? r) async {
    final b = app.build;
    final a = r?.phoneApk;
    await app.setGithubOffer(
      r == null || b == null || a == null || a.sha256 == null
          ? null
          : releaseOffer(r, a, b.package),
    );
    final e = engine;
    if (e == null) return;
    await e.refreshInstalled();
    // The engine comes along only where it's installed: Soulseek is opt-in.
    // It's the engine of the app the phone will run (the release it updates
    // to, or the one it runs), and only one installed before that release
    // came out (an engine built later, on a Mac, is newer).
    final eb = e.build;
    final ea = r?.engineApk;
    Map<String, Object?>? eo;
    if (r != null && eb != null && ea != null && ea.sha256 != null) {
      final matches =
          app.fromGithub || SemVer.tryParse(b?.versionName) == r.version;
      final created = ea.createdAt ?? r.publishedAt;
      final predates =
          created == null || eb.lastUpdateTime < created.millisecondsSinceEpoch;
      if (matches && predates) {
        eo = releaseOffer(r, ea, soulseekEnginePackage);
      }
    }
    await e.setGithubOffer(eo);
  }

  /// The Soulseek engine isn't installed: fetch it from the release of
  /// this app's version (else the latest) and install it.
  Future<void> installEngine() async {
    final e = engine;
    if (e == null || installingEngine || e.busy) return;
    if (engineUnsupported) {
      error = engineTooOld;
      notifyListeners();
      return;
    }
    installingEngine = true;
    error = null;
    notifyListeners();
    try {
      try {
        await refreshCost();
        final v = SemVer.tryParse(app.build?.versionName)?.toString();
        var r = v == null ? null : await github.forVersion(v);
        r ??= await github.latest();
        final a = r?.engineApk;
        if (r == null || a == null || a.sha256 == null) {
          error = 'GitHub has no Soulseek engine for this version.';
        } else {
          await e.setGithubOffer(releaseOffer(r, a, soulseekEnginePackage));
          await _installOffered(e);
          if (e.build != null || e.state != AppUpdateState.failed) return;
          error = e.error;
        }
      } catch (err) {
        error = describe(err);
      }
      // GitHub didn't work: the paired Mac's copy, if it offers one
      // (PLAN_ONBOARDING O4).
      if (e.macOffer != null && !e.busy) {
        await e.setGithubOffer(null);
        await _installOffered(e);
        if (e.build != null || e.state != AppUpdateState.failed) {
          error = null;
          return;
        }
      }
      if (!e.busy && e.build == null) e.failWith(error ?? e.error);
    } finally {
      installingEngine = false;
      notifyListeners();
    }
  }

  static Future<void> _installOffered(AppUpdater e) async {
    if (e.state == AppUpdateState.available ||
        e.state == AppUpdateState.failed) {
      await e.update();
    }
  }

  static String describe(Object e) {
    if (e is ReleaseError) return e.message;
    if (e is SocketException ||
        e is HandshakeException ||
        e is HttpException ||
        e is TimeoutException) {
      return "Couldn't reach GitHub. Check the connection and try again.";
    }
    return '$e';
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// A release file as an [AppUpdater] offer.
Map<String, Object?> releaseOffer(Release r, ReleaseAsset a, String package) =>
    {
      'source': 'github',
      'package': package,
      'version_name': r.versionName,
      'version_code': null,
      'sha256': a.sha256,
      'size': a.size,
      'signer': releaseSigner,
      'notes': plainReleaseNotes(r.notes),
      'url': a.url.toString(),
      'name': a.name,
      'release_url': r.htmlUrl,
    };
