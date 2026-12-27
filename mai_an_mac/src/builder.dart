import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'home.dart';
import 'updates.dart';

/// Builds the phone app on this Mac (`flutter build apk --release`) and
/// offers the result to the phone, all from the control page.
///
/// A Finder-launched app gets a bare environment (no flutter on PATH, no
/// JAVA_HOME or ANDROID_HOME), so builds run with the login shell's
/// environment, read once.
class AppBuilder {
  AppBuilder(
    this.settings,
    this.updates, {
    this.log,
    this.onChange,
    Future<Map<String, String>> Function()? shellEnv,
  }) : shellEnv = shellEnv ?? loginShellEnv;

  final Settings settings;
  final AppUpdates updates;
  final void Function(String)? log;
  final void Function()? onChange;

  /// The environment builds run with (tests swap it).
  Future<Map<String, String>> Function() shellEnv;

  // ── options (persisted) ───────────────────────────────────────────────────

  /// The Flutter project (the folder with pubspec.yaml); null = unknown.
  String? get project {
    final p = settings.get('flutter_project');
    return p is String && p.isNotEmpty ? p : null;
  }

  void setProject(String? p) {
    settings.set('flutter_project', p ?? '');
    _emit();
  }

  /// Only the 64-bit ARM code (every recent phone): less than half the size.
  bool get arm64 => settings.get('build_arm64') != false;

  /// Raise the build number (+N) before building: pubspec.yaml, and the
  /// app's own copy of it (`kAppBuildNumber`) so the two stay in step.
  bool get bump => settings.get('build_bump') == true;

  /// Rebuild the phone's link library (`maian_p2p`, Rust) first when its
  /// source is newer than the copy the APK would pack.
  bool get rust => settings.get('build_rust') != false;

  /// Stop Gradle's daemon after a build: it otherwise sits on ~1-2 GB of
  /// memory for hours.
  bool get stopGradle => settings.get('build_stop_gradle') != false;

  void setOption(String key, bool on) {
    const keys = {
      'arm64': 'build_arm64',
      'bump': 'build_bump',
      'rust': 'build_rust',
      'stop_gradle': 'build_stop_gradle',
    };
    final k = keys[key];
    if (k == null) throw FormatException('Unknown build option $key');
    settings.set(k, on);
    _emit();
  }

  /// "0.3.0+4" from the project's pubspec.yaml.
  String? get projectVersion {
    final p = project;
    if (p == null) return null;
    try {
      final m = _versionLine.firstMatch(
        File('$p/pubspec.yaml').readAsStringSync(),
      );
      return m?.group(1);
    } catch (_) {
      return null;
    }
  }

  /// Whether [project] wants Mai An's signing key (`android/key.properties`,
  /// not in git) and this computer lacks it, or the keystore it names. The
  /// build then gets this computer's own test key, and Android refuses to
  /// put it over an app signed with another.
  static bool keyMissing(String project) {
    try {
      if (!File(
        '$project/android/app/build.gradle.kts',
      ).readAsStringSync().contains('key.properties')) {
        return false;
      }
    } on FileSystemException {
      return false;
    }
    try {
      final m = RegExp(
        r'^\s*storeFile\s*[=:]\s*(.+?)\s*$',
        multiLine: true,
      ).firstMatch(File('$project/android/key.properties').readAsStringSync());
      if (m == null) return true;
      // As Gradle's file() reads it: from the app module's folder.
      final path = m.group(1)!;
      return !File(
        path.startsWith('/') ? path : '$project/android/app/$path',
      ).existsSync();
    } on FileSystemException {
      return true;
    }
  }

  static const keyMissingSays =
      'This computer doesn\'t have Mai An\'s signing key, so a phone that '
      'already runs Mai An refuses builds made here. Copy '
      'android/key.properties and the keystore it names from the computer '
      'that has them.';

  static final _versionLine = RegExp(r'^version:\s*(\S+)\s*$', multiLine: true);

  // ── state ─────────────────────────────────────────────────────────────────

  /// idle, running, publishing, done, failed, cancelled.
  String phase = 'idle';
  String error = '';
  int? startedAt, endedAt;

  /// "0.3.0 (5)" after a successful build.
  String? built;
  final lines = <String>[];
  Process? _proc;
  bool _cancel = false;

  bool get running => phase == 'running' || phase == 'publishing';

  /// The last good build's duration, for a progress estimate.
  int? get lastMs => (settings.get('build_last_ms') as num?)?.toInt();

  Map<String, Object?> toJson() => {
    'project': project,
    'version': projectVersion,
    'phase': phase,
    'error': error,
    'started_at': startedAt,
    'ended_at': endedAt,
    'built': built,
    'last_ms': lastMs,
    'arm64': arm64,
    'bump': bump,
    'rust': rust,
    'rust_stale': project == null ? null : rustStale(project!),
    'stop_gradle': stopGradle,
    if (project case final p? when keyMissing(p)) 'key_missing': keyMissingSays,
    'lines': lines.length > 150 ? lines.sublist(lines.length - 150) : lines,
    // All lines this build so far: a follower prints the new ones.
    'line_count': lines.length,
  };

  Timer? _emitTimer;

  /// Flutter can print hundreds of lines a second: the page hears about
  /// them at most four times a second.
  void _emit({bool now = false}) {
    if (now) {
      _emitTimer?.cancel();
      _emitTimer = null;
      onChange?.call();
      return;
    }
    _emitTimer ??= Timer(const Duration(milliseconds: 250), () {
      _emitTimer = null;
      onChange?.call();
    });
  }

  void _line(String s) {
    final clean = s.replaceAll(_ansi, '').trimRight();
    if (clean.isEmpty) return;
    lines.add(clean);
    if (lines.length > 2000) lines.removeRange(0, lines.length - 2000);
    _emit();
  }

  static final _ansi = RegExp(r'\x1b\[[0-9;?]*[A-Za-z]');

  // ── building ──────────────────────────────────────────────────────────────

  /// Build, then offer. Returns when done; check [phase]. [bumpNow]
  /// overrides the Raise build number option for this build.
  Future<void> build({bool? bumpNow}) =>
      running ? Future.value() : _building = _build(bumpNow);

  Future<void>? _building;

  Future<void> _build(bool? bumpNow) async {
    final dir = project;
    // Puts the build number back when nothing was offered under it.
    void Function() unbump = () {};
    phase = 'running';
    error = '';
    built = null;
    lines.clear();
    _cancel = false;
    startedAt = DateTime.now().millisecondsSinceEpoch;
    endedAt = null;
    updates.hold = true;
    _emit(now: true);
    Map<String, String> env = const {};
    try {
      if (dir == null || !File('$dir/pubspec.yaml').existsSync()) {
        throw const _BuildError(
          'Choose the Flutter project first (the folder with pubspec.yaml)',
        );
      }
      env = await shellEnv();
      // The last build's `gradlew --stop` would end this build's Gradle.
      await _gradleStop;
      _checkCancelled();
      final flutter = findExecutable('flutter', env);
      if (flutter == null) {
        throw const _BuildError(
          'Flutter is not on your shell\'s PATH (checked ~/.zprofile and '
          '~/.zshrc)',
        );
      }
      if (keyMissing(dir)) _line(keyMissingSays);
      if (bumpNow ?? bump) unbump = _bumpUndoable(dir);
      if (rust && rustStale(dir) == true) await _buildRust(dir, env);
      final args = [
        'build',
        'apk',
        '--release',
        if (arm64) ...['--target-platform', 'android-arm64'],
      ];
      log?.call('Building the phone app: flutter ${args.join(' ')}');
      _line('\$ flutter ${args.join(' ')}');
      final p = await Process.start(
        flutter,
        args,
        workingDirectory: dir,
        environment: env,
        includeParentEnvironment: false,
      );
      final code = await _follow(p);
      if (code != 0) throw _BuildError(_failureReason(code));
      final apk = File('$dir/build/app/outputs/flutter-apk/app-release.apk');
      if (!apk.existsSync() ||
          apk.lastModifiedSync().millisecondsSinceEpoch < startedAt! - 2000) {
        throw const _BuildError('Flutter finished but wrote no new APK');
      }
      phase = 'publishing';
      _emit(now: true);
      final meta = await updates.publish(apk.path, source: 'built here');
      unbump = () {};
      built = '${meta['version_name']} (${meta['version_code']})';
      // Where the next build's "From git" notes start.
      final head = await _git(dir, ['rev-parse', 'HEAD']);
      if (head != null) settings.set('notes_last_commit', head.trim());
      phase = 'done';
      endedAt = DateTime.now().millisecondsSinceEpoch;
      settings.set('build_last_ms', endedAt! - startedAt!);
      log?.call(
        'Built $built in ${_took(endedAt! - startedAt!)}: offered to the phone',
      );
    } on _Cancelled {
      unbump();
      phase = 'cancelled';
      endedAt = DateTime.now().millisecondsSinceEpoch;
      log?.call('Build cancelled');
    } catch (e) {
      unbump();
      phase = 'failed';
      error = e is _BuildError ? e.message : '$e';
      endedAt = DateTime.now().millisecondsSinceEpoch;
      log?.call('Build failed: $error');
    } finally {
      _proc = null;
      updates.hold = false;
      _emit(now: true);
      if (stopGradle && dir != null && env.isNotEmpty) {
        final stop = _gradleStop = _stopGradle(dir, env);
        unawaited(
          stop.whenComplete(() {
            if (identical(_gradleStop, stop)) _gradleStop = null;
          }),
        );
      }
    }
  }

  Future<void>? _gradleStop;

  void _checkCancelled() {
    if (_cancel) throw const _Cancelled();
  }

  /// Raises the build number; the returned call puts the files back as they
  /// were, unless someone changed them meanwhile.
  void Function() _bumpUndoable(String dir) {
    final files = [
      File('$dir/pubspec.yaml'),
      File('$dir/lib/core/app_version.dart'),
    ].where((f) => f.existsSync()).toList();
    final before = [for (final f in files) f.readAsStringSync()];
    if (bumpBuildNumber(dir, say: _line) == null) return () {};
    final after = [for (final f in files) f.readAsStringSync()];
    return () {
      try {
        for (final (i, f) in files.indexed) {
          if (f.readAsStringSync() == after[i]) f.writeAsStringSync(before[i]);
        }
        _line('Nothing was offered: the build number is back as it was');
      } on FileSystemException catch (e) {
        _line('The build number stays raised: ${e.message}');
      }
    };
  }

  /// Every line [p] prints, to its end; its exit code. Throws when the
  /// build was cancelled meanwhile.
  Future<int> _follow(Process p) async {
    _proc = p;
    // Cancelled while it was starting.
    if (_cancel) _end(p);
    unawaited(p.stdin.close());
    // Both outputs, read to the end (their futures made before either
    // can finish).
    final drained = Future.wait([
      for (final s in [p.stdout, p.stderr])
        s
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(_line)
            .asFuture<void>(),
    ]);
    final code = await p.exitCode;
    // A cancelled build's grandchildren may hold the pipes a moment longer.
    await drained.timeout(
      Duration(seconds: _cancel ? 2 : 30),
      onTimeout: () => const [],
    );
    _proc = null;
    if (_cancel) throw const _Cancelled();
    return code;
  }

  /// The link library's checkout next to the Flutter project, when there.
  static Directory? rustDir(String project) {
    final d = Directory('${File(project).parent.path}/maian_p2p');
    return File('${d.path}/build.sh').existsSync() ? d : null;
  }

  /// The library the APK packs (`build.sh --android` writes it).
  static File rustLib(String project) =>
      File('$project/android/app/src/main/jniLibs/arm64-v8a/libmaian_p2p.so');

  /// Whether the link library must be built again: its source (src/,
  /// opus_copy/, Cargo.toml, Cargo.lock) is newer than the packed copy, or there is
  /// none. Null when this project has no link library next to it.
  static bool? rustStale(String project) {
    final d = rustDir(project);
    if (d == null) return null;
    final lib = rustLib(project);
    if (!lib.existsSync()) return true;
    final built = lib.lastModifiedSync();
    final opus = Directory('${d.path}/opus_copy/src');
    final sources = <FileSystemEntity>[
      File('${d.path}/Cargo.toml'),
      File('${d.path}/Cargo.lock'),
      File('${d.path}/opus_copy/Cargo.toml'),
      ...Directory('${d.path}/src').listSync(recursive: true),
      if (opus.existsSync()) ...opus.listSync(recursive: true),
    ];
    for (final f in sources) {
      if (f is File && f.existsSync() && f.lastModifiedSync().isAfter(built)) {
        return true;
      }
    }
    return false;
  }

  Future<void> _buildRust(String dir, Map<String, String> env) async {
    final d = rustDir(dir)!;
    _line('\$ maian_p2p/build.sh --android (its source changed)');
    log?.call('Building the phone\'s link library (Rust) first');
    final p = await Process.start(
      'bash',
      ['build.sh', '--android'],
      workingDirectory: d.path,
      environment: env,
      includeParentEnvironment: false,
    );
    final code = await _follow(p);
    if (code != 0) {
      throw _BuildError(
        'The link library (maian_p2p) did not build: ${_failureReason(code)}',
      );
    }
  }

  /// Release notes from git: the project's commit subjects since the last
  /// build made here (the last 10 before the first one), one per line.
  Future<String> gitNotes() async {
    final dir = project;
    if (dir == null)
      throw const FormatException('Choose the Flutter project first');
    final last = settings.get('notes_last_commit');
    final known =
        last is String &&
        last.isNotEmpty &&
        await _git(dir, ['cat-file', '-e', '$last^{commit}']) != null;
    final out = await _git(dir, [
      'log',
      '--no-merges',
      '--format=%s',
      if (known) '$last..HEAD' else ...['-n', '10'],
      '--',
      '.',
    ]);
    if (out == null)
      throw const FormatException('The project is not in a git repository');
    return [
      for (final l in out.split('\n'))
        if (l.trim().isNotEmpty) '- ${l.trim()}',
    ].join('\n');
  }

  static Future<String?> _git(String dir, List<String> args) async {
    try {
      final r = await Process.run('git', ['-C', dir, ...args]);
      return r.exitCode == 0 ? '${r.stdout}' : null;
    } catch (_) {
      return null;
    }
  }

  void cancel() {
    if (!running) return;
    _cancel = true;
    final p = _proc;
    if (p != null) _end(p);
  }

  /// Ends [p] and what it started; what is still there after 5 s, the hard
  /// way.
  void _end(Process p) {
    unawaited(_killTree(p.pid));
    final hard = Timer(
      const Duration(seconds: 5),
      () => unawaited(_killTree(p.pid, ProcessSignal.sigkill)),
    );
    unawaited(p.exitCode.whenComplete(hard.cancel));
  }

  /// flutter starts Gradle (and Gradle its workers): stop the children
  /// first, then flutter itself.
  static Future<void> _killTree(
    int pid, [
    ProcessSignal signal = ProcessSignal.sigterm,
  ]) async {
    try {
      final r = await Process.run('pgrep', ['-P', '$pid']);
      for (final c in '${r.stdout}'.split('\n')) {
        final child = int.tryParse(c.trim());
        if (child != null) await _killTree(child, signal);
      }
    } catch (_) {}
    Process.killPid(pid, signal);
  }

  /// The most telling line of a failed build: Gradle's "What went wrong"
  /// answer, an "Error:" line, or the last thing printed.
  String _failureReason(int code) {
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].contains('What went wrong') && i + 1 < lines.length) {
        return lines[i + 1].trim();
      }
    }
    for (final l in lines.reversed) {
      if (RegExp(r'^(Error|error|FAILURE|Target .* failed)').hasMatch(l)) {
        return l.trim();
      }
    }
    return 'flutter exited with code $code';
  }

  /// Raises the +N build number in [dir]'s pubspec.yaml and, when the
  /// app keeps its own copy (`lib/core/app_version.dart`), there too. The
  /// new "1.2.3+N", or null when pubspec.yaml has no +N.
  static String? bumpBuildNumber(String dir, {void Function(String)? say}) {
    final f = File('$dir/pubspec.yaml');
    final text = f.readAsStringSync();
    final m = RegExp(
      r'^version:\s*([^\s+]+)\+(\d+)\s*$',
      multiLine: true,
    ).firstMatch(text);
    if (m == null) {
      say?.call('pubspec.yaml has no +build number: not bumped');
      return null;
    }
    final n = int.parse(m.group(2)!) + 1;
    final next = '${m.group(1)}+$n';
    f.writeAsStringSync(text.replaceRange(m.start, m.end, 'version: $next'));
    say?.call('pubspec.yaml: version ${m.group(1)}+${m.group(2)} → $next');
    final v = File('$dir/lib/core/app_version.dart');
    if (v.existsSync()) {
      final code = v.readAsStringSync();
      final k = RegExp(r'kAppBuildNumber\s*=\s*\d+;').firstMatch(code);
      if (k != null) {
        v.writeAsStringSync(
          code.replaceRange(k.start, k.end, 'kAppBuildNumber = $n;'),
        );
        say?.call('lib/core/app_version.dart: kAppBuildNumber → $n');
      } else {
        say?.call('lib/core/app_version.dart has no kAppBuildNumber: left');
      }
    }
    return next;
  }

  Future<void> _stopGradle(String dir, Map<String, String> env) async {
    final gradlew = File('$dir/android/gradlew');
    if (!gradlew.existsSync()) return;
    try {
      final p = await Process.start(
        gradlew.path,
        ['--stop'],
        workingDirectory: '$dir/android',
        environment: env,
        includeParentEnvironment: false,
      );
      unawaited(p.stdin.close());
      unawaited(p.stdout.drain<void>());
      unawaited(p.stderr.drain<void>());
      final code = await p.exitCode.timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          _end(p);
          return -1;
        },
      );
      log?.call(
        code == 0
            ? 'Gradle stopped (frees its memory until the next build)'
            : 'Gradle did not stop (exit $code): it ends by itself after a '
                  'few hours',
      );
    } catch (_) {}
  }

  /// The Companion is stopping: a build under way ends with it, Gradle and
  /// the raised build number included. Bounded, as quitting is.
  Future<void> close() async {
    cancel();
    Future<void> ended() async {
      await _building;
      await _gradleStop;
    }

    await ended().timeout(const Duration(seconds: 7), onTimeout: () {});
    _emitTimer?.cancel();
  }
}

class _BuildError implements Exception {
  const _BuildError(this.message);
  final String message;
}

class _Cancelled implements Exception {
  const _Cancelled();
}

String _took(int ms) {
  final s = (ms / 1000).round();
  return s < 60 ? '$s s' : '${s ~/ 60} min ${s % 60} s';
}

/// [name] on [env]'s PATH, or null.
String? findExecutable(String name, Map<String, String> env) {
  for (final d in (env['PATH'] ?? '').split(':')) {
    if (d.isEmpty) continue;
    final f = File('$d/$name');
    if (f.existsSync()) return f.path;
  }
  return null;
}

Map<String, String>? _envCache;

/// The user's login shell environment (what Terminal would have), so a
/// Finder-launched app can find flutter, Java and the Android SDK. Read once;
/// falls back to this process's own environment.
Future<Map<String, String>> loginShellEnv() async {
  final cached = _envCache;
  if (cached != null) return cached;
  final own = Platform.environment;
  const marker = '__MAIAN_ENV__';
  try {
    final shell = own['SHELL'] ?? '/bin/zsh';
    final p = await Process.start(shell, ['-lic', 'echo $marker; env -0']);
    unawaited(p.stdin.close());
    unawaited(p.stderr.drain<void>());
    final out = p.stdout.transform(utf8.decoder).join();
    final code = await p.exitCode.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        p.kill();
        return -1;
      },
    );
    final text = await out;
    final i = text.indexOf('$marker\n');
    if (code == 0 && i >= 0) {
      final env = <String, String>{};
      for (final kv in text.substring(i + marker.length + 1).split('\x00')) {
        final eq = kv.indexOf('=');
        if (eq > 0) env[kv.substring(0, eq)] = kv.substring(eq + 1);
      }
      if (env.containsKey('PATH')) return _envCache = env;
    }
  } catch (_) {}
  return own;
}

/// The Flutter app next to this checkout (`../mai_an_flutter`), if any.
String? guessFlutterProject(String fromDir) {
  final apkDir = guessBuildDir(fromDir);
  if (apkDir == null) return null;
  return apkDir.substring(0, apkDir.indexOf('/build/app/outputs'));
}
