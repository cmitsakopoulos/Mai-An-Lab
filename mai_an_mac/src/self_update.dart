import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/releases.dart';

import 'home.dart';

/// The Companion updating itself from GitHub releases (4.3).
///
/// Once a day (while `companion_update_check` is on) and from the page's
/// Check now, it reads the latest release. "Update & restart":
///
/// 1. downloads `Mai-An-Companion-<v>-macOS-arm64.zip` into
///    `updates/companion/`, and checks its SHA-256 against the release's;
/// 2. unpacks it with `ditto` and checks the app inside is that version;
/// 3. starts a small detached script and quits. The script waits for this
///    process to end, swaps the `.app` (putting the old one back if the
///    swap fails), and opens it again with `--no-open`; the page reloads
///    once the new version answers.
///
/// A developer build (one that watches a checkout) or a `maian` not
/// running from an `.app` checks but never installs: [whyNot] says so.
class SelfUpdate {
  SelfUpdate({
    required this.home,
    required this.settings,
    required this.version,
    required this.bundle,
    this.devBuild = false,
    GithubReleases? github,
    this.log,
    this.onChange,
    this.quit,
    DateTime Function()? clock,
    this.spawn = _spawn,
    this.unzip = _ditto,
    this.bundleVersion = _plistVersion,
  }) : github = github ?? GithubReleases(),
       _clock = clock ?? DateTime.now;

  final MaiAnHome home;
  final Settings settings;

  /// This Companion's version (`appVersion`).
  final String version;

  /// The `.app` this process runs from; null when it doesn't (`dart run`).
  final Directory? bundle;

  /// Started with `--default-watch-apk` (make_app.sh without --release).
  final bool devBuild;
  final GithubReleases github;
  final void Function(String)? log;
  final void Function()? onChange;

  /// Ends this process (the page's Quit).
  final void Function()? quit;
  final DateTime Function() _clock;

  /// Starts the swap script, detached. Swappable for tests.
  final Future<void> Function(String script, List<String> args) spawn;
  final Future<void> Function(File zip, Directory to) unzip;
  final Future<String?> Function(Directory app) bundleVersion;

  static const appName = 'Mai An Companion';
  static const _autoKey = 'companion_update_check';
  static const _atKey = 'companion_update_checked_at';
  static const interval = Duration(hours: 23);

  /// The `.app` around [executable] (`…/X.app/Contents/Resources/maian`).
  static Directory? bundleOf(String executable) {
    final parts = executable.split('/');
    final i = parts.length - 4;
    if (i < 0 ||
        !parts[i].endsWith('.app') ||
        parts[i + 1] != 'Contents' ||
        parts[i + 2] != 'Resources') {
      return null;
    }
    return Directory(parts.sublist(0, i + 1).join('/'));
  }

  bool get auto => settings.get(_autoKey) != false;
  set auto(bool on) {
    settings.set(_autoKey, on);
    onChange?.call();
  }

  DateTime? get lastCheck =>
      DateTime.tryParse('${settings.get(_atKey) ?? ''}')?.toLocal();

  Release? latest;
  bool checking = false;

  /// `idle`, `downloading`, `verifying`, `restarting`.
  String phase = 'idle';
  double? progress;
  String? error;
  bool _cancel = false;
  Timer? _timer;

  Directory get dir => Directory('${home.root.path}/updates/companion');

  /// A newer release with a Mac app this Companion can check.
  bool get available {
    final r = latest;
    return r != null &&
        isNewerVersion(r.versionName, version) &&
        r.companionZip?.sha256 != null;
  }

  /// Why "Update & restart" isn't offered here; null when it is.
  String? get whyNot {
    if (devBuild) {
      return 'This is a developer build: it updates from its checkout '
          '(tool/make_app.sh --install), not from GitHub.';
    }
    if (bundle == null) {
      return "This Companion isn't running from Mai An Companion.app, so "
          'it can\'t replace itself. Install the app with install.sh.';
    }
    return null;
  }

  void start({Duration firstAfter = const Duration(seconds: 30)}) {
    _timer?.cancel();
    _timer = Timer(firstAfter, () {
      unawaited(checkIfDue());
      _timer = Timer.periodic(
        const Duration(hours: 1),
        (_) => unawaited(checkIfDue()),
      );
    });
  }

  void stop() => _timer?.cancel();

  Future<void> checkIfDue() async {
    final at = lastCheck;
    if (!auto || checking || phase != 'idle') return;
    if (at != null && _clock().difference(at) < interval) return;
    await check();
  }

  /// Ask GitHub now; true when it answered.
  Future<bool> check() async {
    if (checking) return false;
    checking = true;
    error = null;
    onChange?.call();
    try {
      latest = await github.latest();
      settings.set(_atKey, _clock().toUtc().toIso8601String());
      if (available) {
        log?.call('Mai An Companion ${latest!.versionName} is out');
      }
      return true;
    } catch (e) {
      error = _describe(e);
      return false;
    } finally {
      checking = false;
      onChange?.call();
    }
  }

  void cancel() => _cancel = true;

  /// Download, check, unpack, then swap and restart. Returns once the
  /// script is started and [quit] called; throws nothing (see [error]).
  Future<void> install() async {
    final r = latest;
    final zip = r?.companionZip;
    if (r == null || zip == null || !available || phase != 'idle') return;
    if (whyNot != null) {
      error = whyNot;
      onChange?.call();
      return;
    }
    _cancel = false;
    error = null;
    phase = 'downloading';
    progress = 0;
    onChange?.call();
    try {
      dir.createSync(recursive: true);
      // Older downloads (another version) are of no use.
      for (final f in dir.listSync()) {
        if (!f.path.endsWith('/${zip.name}')) {
          f.deleteSync(recursive: true);
        }
      }
      final f = File('${dir.path}/${zip.name}');
      var lastTick = DateTime(0);
      await github.download(
        zip,
        f,
        cancelled: () => _cancel,
        progress: (got, total) {
          progress = total > 0 ? got / total : null;
          final now = DateTime.now();
          if (now.difference(lastTick).inMilliseconds > 250) {
            lastTick = now;
            onChange?.call();
          }
        },
      );
      phase = 'verifying';
      progress = null;
      onChange?.call();
      final sha = '${await sha256.bind(f.openRead()).first}';
      if (sha != zip.sha256) {
        f.deleteSync();
        throw const ReleaseError(
          'The download was damaged (checksum mismatch). Try again.',
        );
      }
      final staged = Directory('${dir.path}/staged');
      if (staged.existsSync()) staged.deleteSync(recursive: true);
      await unzip(f, staged);
      final app = Directory('${staged.path}/$appName.app');
      if (!app.existsSync()) {
        throw const ReleaseError("The download has no $appName.app.");
      }
      final v = await bundleVersion(app);
      if (v != r.versionName) {
        throw ReleaseError(
          'The download says it is version ${v ?? 'unknown'}, not '
          '${r.versionName}.',
        );
      }
      final script = File('${dir.path}/swap.sh')..writeAsStringSync(swapScript);
      phase = 'restarting';
      onChange?.call();
      log?.call('Updating to ${r.versionName}; restarting');
      await spawn(script.path, [
        '$pid',
        app.path,
        bundle!.path,
        '${dir.path}/swap.log',
      ]);
      // Let the page hear "restarting" before the server goes.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      quit?.call();
    } catch (e) {
      error = _cancel ? null : _describe(e);
      phase = 'idle';
      progress = null;
      onChange?.call();
    }
  }

  Map<String, Object?> toJson() {
    final r = latest;
    return {
      'version': version,
      'latest': r?.versionName,
      'available': available,
      'notes': available ? plainReleaseNotes(r!.notes) : '',
      'url': r?.htmlUrl,
      'size': r?.companionZip?.size,
      'checked_at': lastCheck?.toUtc().toIso8601String(),
      'checking': checking,
      'auto': auto,
      'phase': phase,
      'progress': progress,
      'error': error,
      'why_not': whyNot,
    };
  }

  static String _describe(Object e) {
    if (e is ReleaseError) return e.message;
    if (e is SocketException ||
        e is HandshakeException ||
        e is HttpException ||
        e is TimeoutException) {
      return "Couldn't reach GitHub. Check the connection and try again.";
    }
    return '$e';
  }

  static Future<void> _spawn(String script, List<String> args) => Process.start(
    '/bin/bash',
    [script, ...args],
    mode: ProcessStartMode.detached,
  );

  static Future<void> _ditto(File zip, Directory to) async {
    final r = await Process.run('/usr/bin/ditto', [
      '-x',
      '-k',
      zip.path,
      to.path,
    ]);
    if (r.exitCode != 0) {
      throw ReleaseError("Couldn't unpack the download: ${r.stderr}".trim());
    }
  }

  static Future<String?> _plistVersion(Directory app) async {
    final r = await Process.run('/usr/libexec/PlistBuddy', [
      '-c',
      'Print :CFBundleShortVersionString',
      '${app.path}/Contents/Info.plist',
    ]);
    return r.exitCode == 0 ? '${r.stdout}'.trim() : null;
  }
}

/// Waits for the old Companion to end, swaps the app, opens the new one.
/// Arguments: pid, new .app, installed .app, log file.
const swapScript = r'''#!/bin/bash
PID="$1"; NEW="$2"; DEST="$3"; LOG="$4"
exec >>"$LOG" 2>&1
echo "$(date): updating $DEST"
for _ in $(seq 1 150); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
if kill -0 "$PID" 2>/dev/null; then
  echo "the old companion is still running; not updating"
  exit 1
fi
OLD="$DEST.old-$$"
mv "$DEST" "$OLD" || { echo "couldn't move the old app aside"; open "$DEST" --args --no-open; exit 1; }
if mv "$NEW" "$DEST"; then
  rm -rf "$OLD"
else
  echo "couldn't put the new app in place; keeping the old one"
  mv "$OLD" "$DEST"
fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
open "$DEST" --args --no-open
echo "$(date): done"
''';
