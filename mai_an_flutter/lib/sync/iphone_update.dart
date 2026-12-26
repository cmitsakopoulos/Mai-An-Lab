import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/releases.dart';

import '../core/app_version.dart';
import 'update_check.dart';

/// Existing GitHub releases page opened on iPhone.
final kIPhoneReleasesUri = Uri.parse(
  'https://github.com/cmitsakopoulos/Mai-An-Lab/releases',
);

/// Finds the iPhone unsigned IPA asset for [release] (`Mai-An-<ver>-<build>-ios-arm64-unsigned.ipa`,
/// as documented in docs/RELEASING.md and produced by scripts/build_ios_unsigned_ipa.sh).
/// Returns null when the release does not ship an iPhone build.
({ReleaseAsset asset, int build})? iphoneIpaOf(Release release) {
  final pattern = RegExp(
    '^Mai-An-${RegExp.escape(release.versionName)}-(\\d+)-ios-arm64-unsigned\\.ipa\$',
  );
  ({ReleaseAsset asset, int build})? best;
  for (final asset in release.assets) {
    final match = pattern.firstMatch(asset.name);
    if (match == null) continue;
    final build = int.tryParse(match.group(1)!);
    if (build == null) continue;
    if (best == null || build > best.build) {
      best = (asset: asset, build: build);
    }
  }
  return best;
}

enum IPhoneUpdateState { none, upToDate, available }

/// Checks GitHub's latest release for a newer iPhone IPA, reusing Android's
/// [UpdateChecker] endpoint, pref key, daily interval and startup timing.
/// Nothing is downloaded or installed in-app: the user opens the releases page.
class IPhoneUpdateChecker extends ChangeNotifier {
  IPhoneUpdateChecker({
    required this.pref,
    required this.savePref,
    required this.enabled,
    GithubReleases? github,
    this.currentVersion = kAppVersion,
    this.currentBuild = kAppBuildNumber,
    DateTime Function()? clock,
  }) : github = github ?? GithubReleases(),
       _clock = clock ?? DateTime.now {
    _restoreCachedOffer();
  }

  final Object? Function(String key) pref;
  final Future<void> Function(String key, Object? value) savePref;

  /// `general.check_updates`: gates the daily background check (Check now always runs).
  final bool Function() enabled;
  final GithubReleases github;
  final String currentVersion;
  final int currentBuild;
  final DateTime Function() _clock;

  static const _cachedOfferPref = 'iphone_update_offer';
  static const _promptedPref = 'iphone_update_prompted';
  static const _declinedPref = 'iphone_update_declined';
  static const _reminderPref = 'iphone_update_reminder_dismissed';

  /// Called once per newly discovered iPhone release unless declined.
  void Function(IPhoneUpdateChecker checker)? onAvailable;

  Release? latest;
  int? offerBuild;
  IPhoneUpdateState state = IPhoneUpdateState.none;
  bool checking = false;
  String? error;

  String? _promptedId;
  Timer? _timer;

  /// When GitHub last answered (shared pref with [UpdateChecker]).
  DateTime? get lastCheck => DateTime.tryParse(
    '${pref(UpdateChecker.lastCheckPref) ?? ''}',
  )?.toLocal();

  bool get due {
    final at = lastCheck;
    return at == null || _clock().difference(at) >= UpdateChecker.interval;
  }

  bool get available => state == IPhoneUpdateState.available && latest != null;

  String get offerVersion => latest?.versionName ?? '';

  /// True when the latest release has the same version as ours with a higher build number.
  bool get isRebuild {
    final r = latest;
    final ours = SemVer.tryParse(currentVersion);
    return r != null && ours != null && r.version == ours;
  }

  String get offerLabel {
    final r = latest;
    if (r == null) return '';
    return isRebuild && offerBuild != null
        ? '${r.versionName} ($offerBuild)'
        : r.versionName;
  }

  String? get offerIdentity {
    final r = latest;
    final b = offerBuild;
    if (r == null || b == null) return null;
    return '${r.versionName}+$b';
  }

  String get notes =>
      latest == null ? '' : plainReleaseNotes(latest!.notes).trim();

  String get currentLabel => '$currentVersion ($currentBuild)';

  /// "Not now" was tapped for this release; Settings shows a reminder card until dismissed.
  bool get deferred {
    final id = offerIdentity;
    return state == IPhoneUpdateState.available &&
        id != null &&
        pref(_declinedPref) == id &&
        pref(_reminderPref) != id;
  }

  /// Check now if a day has passed, then check hourly — same schedule as Android.
  void start({Duration firstAfter = UpdateChecker.defaultFirstAfter}) {
    _timer?.cancel();
    _timer = Timer(firstAfter, () {
      unawaited(checkIfDue());
      _timer = Timer.periodic(
        UpdateChecker.pollEvery,
        (_) => unawaited(checkIfDue()),
      );
    });
  }

  Future<void> checkIfDue() async {
    if (!enabled() || !due || checking) return;
    await check();
  }

  /// Ask GitHub now. True when it answered.
  /// Pass [prompt] = false for manual "Check now" on the Updates page so the
  /// result updates in place without popping a redundant dialog over the page.
  Future<bool> check({bool prompt = true}) async {
    if (checking) return false;
    checking = true;
    error = null;
    notifyListeners();
    try {
      final r = await github.latest();
      latest = r;
      await savePref(
        UpdateChecker.lastCheckPref,
        _clock().toUtc().toIso8601String(),
      );
      await _evaluate(r, prompt: prompt);
      return true;
    } catch (e) {
      error = UpdateChecker.describe(e);
      debugPrint('iPhone update check failed: $e');
      return false;
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  void _restoreCachedOffer() {
    final raw = pref(_cachedOfferPref);
    Map<Object?, Object?>? map;
    if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) map = decoded;
      } catch (_) {}
    } else if (raw is Map) {
      map = raw;
    }
    if (map == null) return;
    final versionStr = map['version'];
    final build = (map['build'] as num?)?.toInt();
    final v = versionStr is String ? SemVer.tryParse(versionStr) : null;
    final ours = SemVer.tryParse(currentVersion);
    if (v == null || build == null || ours == null) return;
    final cmp = v.compareTo(ours);
    if (cmp > 0 || (cmp == 0 && build > currentBuild)) {
      final tag = map['tag'] is String && (map['tag'] as String).isNotEmpty
          ? map['tag'] as String
          : 'v${v.toString()}';
      latest = Release(
        tag: tag,
        version: v,
        name: map['name'] is String ? map['name'] as String : 'Mai An $v',
        notes: map['notes'] is String ? map['notes'] as String : '',
        htmlUrl: map['html_url'] is String ? map['html_url'] as String : '',
        assets: const [],
      );
      offerBuild = build;
      state = IPhoneUpdateState.available;
    }
  }

  Future<void> _evaluate(Release? r, {required bool prompt}) async {
    final ipa = r == null ? null : iphoneIpaOf(r);
    final ours = SemVer.tryParse(currentVersion);
    if (r == null || ipa == null || ours == null) {
      offerBuild = null;
      state = IPhoneUpdateState.none;
      await savePref(_cachedOfferPref, null);
      return;
    }
    offerBuild = ipa.build;
    final cmp = r.version.compareTo(ours);
    if (cmp > 0 || (cmp == 0 && ipa.build > currentBuild)) {
      state = IPhoneUpdateState.available;
      await savePref(
        _cachedOfferPref,
        jsonEncode({
          'version': r.versionName,
          'build': ipa.build,
          'notes': r.notes,
          'tag': r.tag,
          'name': r.name,
          'html_url': r.htmlUrl,
        }),
      );
    } else if (cmp == 0 && ipa.build == currentBuild) {
      state = IPhoneUpdateState.upToDate;
      await savePref(_cachedOfferPref, null);
    } else {
      state = IPhoneUpdateState.none;
      await savePref(_cachedOfferPref, null);
    }
    final id = offerIdentity;
    if (prompt &&
        state == IPhoneUpdateState.available &&
        id != null &&
        id != _promptedId &&
        pref(_promptedPref) != id &&
        pref(_declinedPref) != id) {
      _promptedId = id;
      await savePref(_promptedPref, id);
      onAvailable?.call(this);
    }
  }

  Future<void> decline() async {
    final id = offerIdentity;
    if (id != null) await savePref(_declinedPref, id);
    notifyListeners();
  }

  Future<void> dismissReminder() async {
    final id = offerIdentity;
    if (id != null) await savePref(_reminderPref, id);
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// Title for an available iPhone release (dialog, notification, reminder card).
String iphoneUpdateTitle(IPhoneUpdateChecker checker) {
  final v = checker.offerVersion;
  if (v.isEmpty) return 'Mai An update';
  return checker.isRebuild
      ? 'New iPhone build of Mai An $v'
      : 'Mai An $v is out';
}
