import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart' show renameFileRetrying;

import 'apk.dart';
import 'home.dart';

/// The Soulseek engine's package (SoulseekBridge.ENGINE_PACKAGE on the
/// phone). An APK with this package goes in the engine slot, not the app's.
const soulseekEnginePackage = 'com.maian.soulseek_engine';

/// An engine APK the phone would refuse (unsigned, or not Mai-An's key).
class EngineKeyError extends FormatException {
  const EngineKeyError(super.message);
}

/// One APK on offer: the phone app, or the Soulseek engine that ships next
/// to it. A copy in `updates/`, so a rebuild mid-download can't change the
/// bytes under the phone.
class OfferSlot {
  OfferSlot(this.dir, this.name, this.path) {
    try {
      final v = jsonDecode(meta.readAsStringSync());
      if (v is Map<String, Object?> && apk.existsSync()) current = v;
    } catch (_) {}
  }

  final Directory dir;

  /// `current` (the app, the name older versions used) or `engine`.
  final String name;

  /// Where the phone downloads it.
  final String path;

  File get apk => File('${dir.path}/$name.apk');
  File get meta => File('${dir.path}/$name.json');

  /// The offered build's metadata, or null.
  Map<String, Object?>? current;

  /// What the phone last told us about the offered build
  /// (`downloading`, `installing`, `installed`, `failed`) and when.
  Map<String, Object?>? phoneStatus;
  int downloads = 0;

  /// The phone's download of it, live: `{sent, total, at, device, done?,
  /// error?}`.
  Map<String, Object?>? served;

  /// The payload the phone sees in `/ping`.
  Map<String, Object?>? get offer {
    final c = current;
    if (c == null) return null;
    return {
      'package': c['package'],
      'version_code': c['version_code'],
      'version_name': c['version_name'],
      'sha256': c['sha256'],
      'size': c['size'],
      'debuggable': c['debuggable'],
      'signer': ?c['signer'],
      'published_at': c['published_at'],
      // "Send again": the phone treats the same build as a new offer.
      'resent_at': ?c['resent_at'],
      'notes': c['notes'] ?? '',
      'path': path,
    };
  }

  void _clear() {
    for (final f in [apk, meta]) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
    current = null;
    phoneStatus = null;
    served = null;
  }

  Map<String, Object?> toJson() => {
    'current': current,
    'phone': phoneStatus,
    'downloads': downloads,
    'served': served,
  };

  // The watcher's memory of what it saw last.
  String? _lastKey, _pendingKey;
}

/// The phone app's build the Mac is offering, the Soulseek engine build that
/// goes with it, and the watcher that picks up new builds of both on its own.
///
/// The phone sees each offer in every ping (version, size, SHA-256, signing
/// key), downloads it, checks the hash, and hands it to Android's installer,
/// which also refuses anything not signed with the installed app's key.
class AppUpdates {
  AppUpdates(
    this.home,
    this.settings, {
    this.log,
    this.onChange,
    this.onPublish,
  }) {
    dir.createSync(recursive: true);
    // Copies a killed Companion left half made.
    for (final f in dir.listSync()) {
      final name = f.path.split('/').last;
      if (f is File && name.startsWith('incoming_') && name.endsWith('.tmp')) {
        try {
          f.deleteSync();
        } on FileSystemException catch (_) {}
      }
    }
    app = OfferSlot(dir, 'current', '/api/v1/app/apk');
    engine = OfferSlot(dir, 'engine', '/api/v1/app/engine.apk');
    final store = home.store;
    store.importLegacy(
      File('${dir.path}/history.json'),
      (text) => store.saveList('update_history', [
        for (final h in jsonDecode(text) as List)
          if (h is Map<String, Object?>) h,
      ]),
    );
    history.addAll(store.list('update_history'));
  }

  /// Every build offered (oldest first, at most 40): `{target, version_name,
  /// version_code, size, source, notes, at, outcome?, outcome_at?,
  /// device?, error?}`.
  final history = <Map<String, Object?>>[];

  void _saveHistory() {
    if (history.length > 40) history.removeRange(0, history.length - 40);
    home.store.saveList('update_history', history);
  }

  /// The history entry of what [s] offers now.
  Map<String, Object?>? _entryOf(OfferSlot s) {
    final c = s.current;
    if (c == null) return null;
    for (final h in history.reversed) {
      if (h['sha256'] == c['sha256'] && h['target'] == c['target']) return h;
    }
    return null;
  }

  final MaiAnHome home;
  final Settings settings;
  final void Function(String)? log;
  final void Function()? onChange;

  /// A build was put on offer (the live link pokes the phone).
  final void Function()? onPublish;

  Directory get dir => Directory('${home.root.path}/updates');

  late final OfferSlot app;

  /// The Soulseek engine (a separate APK, see SOULSEEK_INVESTIGATION.md).
  late final OfferSlot engine;

  OfferSlot slot(String? target) => target == 'engine' ? engine : app;

  // The app slot under the names the rest of the Mac has always used.
  File get apk => app.apk;
  Map<String, Object?>? get current => app.current;
  Map<String, Object?>? get phoneStatus => app.phoneStatus;
  int get downloads => app.downloads;
  set downloads(int n) => app.downloads = n;
  Map<String, Object?>? get offer => app.offer;

  /// Where the watcher looks for `app-release.apk`; null = not watching.
  String? get watchDir {
    final d = settings.get('apk_watch_dir');
    return d is String && d.isNotEmpty ? d : null;
  }

  /// Where the watcher looks for the engine's signed APK (searched a few
  /// levels down: `dotnet publish` nests it under bin/Release/<tfm>/).
  String? get engineWatchDir {
    final d = settings.get('engine_watch_dir');
    return d is String && d.isNotEmpty ? d : null;
  }

  bool get auto => settings.get('apk_auto') != false;

  /// The key Mai-An's builds are signed with (remembered from the last one
  /// offered), so an engine offered on its own is still checked against it.
  String? get appSigner {
    final s = app.current?['signer'] ?? settings.get('app_signer');
    return s is String && s.isNotEmpty ? s : null;
  }

  Timer? _timer;

  /// A build on this Mac is writing the APK and will offer it itself.
  bool hold = false;
  bool _busy = false;
  String? watchError;
  String? engineWatchError;

  /// Offer [path] to the phone: in the engine slot if it's the Soulseek
  /// engine, else as the app. Throws [FormatException] if it isn't an APK,
  /// or is an engine the phone would refuse.
  Future<Map<String, Object?>> publish(
    String path, {
    String source = 'manual',
    String? notes,
  }) async {
    final info = ApkInfo.read(path);
    final isEngine = info.package == soulseekEnginePackage;
    if (isEngine) _checkEngineKey(info);
    final s = isEngine ? engine : app;
    // The notes written for "the next build" go with the app's build.
    notes ??= isEngine ? '' : draftNotes;
    // One temp file per publish: the watcher (app or engine) and a
    // `maian publish` can run at once, and a shared one mixed their bytes.
    final tmp = File(
      '${dir.path}/incoming_${s.name}_${DateTime.now().microsecondsSinceEpoch}.apk.tmp',
    );
    final Digest digest;
    try {
      await File(path).copy(tmp.path);
      digest = await sha256.bind(tmp.openRead()).first;
      renameFileRetrying(tmp, s.apk.path);
    } catch (_) {
      // A full disk most likely: don't keep half an APK on it.
      try {
        tmp.deleteSync();
      } on FileSystemException catch (_) {}
      rethrow;
    }
    final meta = <String, Object?>{
      'package': info.package,
      'version_code': info.versionCode,
      'version_name': info.versionName,
      'debuggable': info.debuggable,
      'min_sdk': info.minSdk,
      'signer': info.signer,
      'sha256': '$digest',
      'size': s.apk.lengthSync(),
      'source': source,
      'file_name': path.split('/').last,
      'published_at': DateTime.now().millisecondsSinceEpoch,
      'notes': notes.trim(),
      'target': isEngine ? 'engine' : 'app',
    };
    atomicWrite(s.meta, jsonEncode(meta));
    // The build it replaces, if the phone never took it.
    final was = _entryOf(s);
    if (was != null && was['outcome'] == null) {
      was['outcome'] = 'replaced';
      was['outcome_at'] = meta['published_at'];
    }
    s
      ..current = meta
      ..phoneStatus = null
      ..served = null
      ..downloads = 0;
    history.add({
      'target': meta['target'],
      'version_name': meta['version_name'],
      'version_code': meta['version_code'],
      'sha256': meta['sha256'],
      'size': meta['size'],
      'source': source,
      'debuggable': meta['debuggable'],
      'notes': meta['notes'],
      'at': meta['published_at'],
    });
    _saveHistory();
    if (isEngine) {
      log?.call('Offering Soulseek engine ${info.label} to the phone');
    } else {
      settings.set('update_notes_draft', '');
      if (info.signer != null) settings.set('app_signer', info.signer);
      log?.call(
        'Offering app ${info.label}${info.debuggable ? ' (debug build)' : ''} '
        'to the phone',
      );
      final e = engine.current?['signer'];
      if (info.signer != null && e is String && e != info.signer) {
        log?.call(
          'The offered Soulseek engine is signed with a different key than '
          'this build: the phone won\'t trust it. Rebuild the engine.',
        );
      }
    }
    onChange?.call();
    onPublish?.call();
    return meta;
  }

  /// The phone only binds to an engine signed with Mai-An's key, so an
  /// engine signed with any other key (the .NET SDK's own debug keystore,
  /// say) would install and then be refused. Stop it here instead.
  void _checkEngineKey(ApkInfo info) {
    final mine = info.signer;
    if (mine == null) {
      throw const EngineKeyError(
        'The Soulseek engine APK has no v2/v3 signature. Use the signed '
        'output (…-Signed.apk), signed with ~/.android/debug.keystore.',
      );
    }
    final want = appSigner;
    if (want != null && want != mine) {
      throw EngineKeyError(
        'The Soulseek engine is signed with a different key than Mai An '
        '(${mine.substring(0, 12)}… vs ${want.substring(0, 12)}…), so the '
        'phone would refuse it. Sign it with ~/.android/debug.keystore '
        '(AndroidSigningKeyStore in the .csproj).',
      );
    }
  }

  /// "What's new" for the next build offered (written on the page before
  /// building).
  String get draftNotes => '${settings.get('update_notes_draft') ?? ''}';

  void setDraftNotes(String text) {
    settings.set('update_notes_draft', _clip(text));
    onChange?.call();
  }

  /// Change the offered build's notes; the phone sees them in its next ping.
  void setNotes(String text) {
    final c = app.current;
    if (c == null) throw const FormatException('No app update on offer');
    c['notes'] = _clip(text).trim();
    atomicWrite(app.meta, jsonEncode(c));
    onChange?.call();
  }

  static String _clip(String s) => s.length > 4000 ? s.substring(0, 4000) : s;

  /// Offer the same build afresh: the phone asks again even if it was
  /// declined, failed, or its install was cut short without a word (a
  /// cancelled Play Protect scan). Throws [FormatException] when nothing is
  /// on offer.
  void resend({String? target}) {
    final s = slot(target);
    final c = s.current;
    if (c == null) throw const FormatException('Nothing on offer');
    c['resent_at'] = DateTime.now().millisecondsSinceEpoch;
    atomicWrite(s.meta, jsonEncode(c));
    final h = _entryOf(s);
    if (h != null && h['outcome'] != 'installed') {
      h
        ..remove('outcome')
        ..remove('outcome_at')
        ..remove('error');
      _saveHistory();
    }
    s
      ..phoneStatus = null
      ..served = null;
    log?.call(
      s == engine
          ? 'Soulseek engine ${c['version_name']} sent to the phone again'
          : 'App ${c['version_name']} (${c['version_code']}) sent to the '
                'phone again',
    );
    onChange?.call();
    onPublish?.call();
  }

  void withdraw({String? target}) {
    final s = slot(target);
    final h = _entryOf(s);
    if (h != null && h['outcome'] == null) {
      h['outcome'] = 'withdrawn';
      h['outcome_at'] = DateTime.now().millisecondsSinceEpoch;
      _saveHistory();
    }
    s._clear();
    log?.call(
      s == engine ? 'Soulseek engine update withdrawn' : 'App update withdrawn',
    );
    onChange?.call();
  }

  void setPhoneStatus(Map<String, Object?> st, {String? target}) {
    final s = slot(target);
    final now = DateTime.now().millisecondsSinceEpoch;
    s.phoneStatus = {...st, 'at': now};
    final state = st['state'];
    final h = _entryOf(s);
    if (h != null &&
        (state == 'installed' || state == 'failed' || state == 'declined') &&
        h['outcome'] != 'installed') {
      h['outcome'] = state;
      h['outcome_at'] = now;
      if (st['device'] != null) h['device'] = st['device'];
      if (st['error'] != null) h['error'] = st['error'];
      _saveHistory();
    }
    onChange?.call();
  }

  // ── watching the build folders ────────────────────────────────────────────

  void setWatchDir(String? d) {
    // '' rather than removed: "never watch" must survive the launcher's
    // default on the next start.
    settings.set('apk_watch_dir', d ?? '');
    app._lastKey = null;
    watchError = null;
    onChange?.call();
    unawaited(poll());
  }

  void setEngineWatchDir(String? d) {
    settings.set('engine_watch_dir', d ?? '');
    engine._lastKey = null;
    engineWatchError = null;
    onChange?.call();
    unawaited(poll());
  }

  void setAuto(bool v) {
    settings.set('apk_auto', v);
    app._lastKey = null;
    engine._lastKey = null;
    onChange?.call();
    unawaited(poll());
  }

  void start({Duration every = const Duration(seconds: 4)}) {
    _timer ??= Timer.periodic(every, (_) => poll());
    unawaited(poll());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// The newest builds in the watched folders, if auto-publish is on and
  /// they differ from what is offered. A file still being written (its size
  /// or time changed since the last poll) waits for the next one.
  Future<void> poll() async {
    if (_busy || !auto) return;
    _busy = true;
    try {
      final d = watchDir;
      if (d != null && !hold) {
        final f = File('$d/app-release.apk');
        if (f.existsSync()) {
          final r = await _pollSlot(app, f, 'build folder');
          if (r != null) watchError = r.isEmpty ? null : r;
        }
      }
      final e = engineWatchDir;
      if (e != null) {
        final f = newestEngineApk(e);
        if (f != null) {
          final r = await _pollSlot(engine, f, 'engine build folder');
          if (r != null) engineWatchError = r.isEmpty ? null : r;
        }
      }
    } finally {
      _busy = false;
    }
  }

  /// Null when nothing went wrong ('' clears an earlier error).
  Future<String?> _pollSlot(OfferSlot s, File f, String source) async {
    try {
      final st = f.statSync();
      final key = '${f.path}:${st.modified.millisecondsSinceEpoch}:${st.size}';
      if (key == s._lastKey) return null;
      final settled = s._pendingKey == key;
      s._pendingKey = key;
      if (!settled) return null;
      s._lastKey = key;
      final digest = '${await sha256.bind(f.openRead()).first}';
      if (digest == s.current?['sha256']) return null;
      final info = ApkInfo.read(f.path);
      final cur = s.current;
      if (cur != null &&
          cur['package'] == info.package &&
          (cur['version_code'] as int? ?? 0) > info.versionCode) {
        log?.call(
          'New build ${info.label} is older than the offered '
          '${cur['version_name']} (${cur['version_code']}): not offered',
        );
        return null;
      }
      await publish(f.path, source: source);
      return '';
    } catch (e) {
      log?.call('Could not read the new build: $e');
      onChange?.call();
      return e is FormatException ? e.message : '$e';
    }
  }
}

/// The engine's signed APK under [dir] (a few levels down) with the highest
/// version code, the newest file among equals: `<package>-Signed.apk`, as
/// `dotnet build`/`publish` names it, or `engine-release.apk`. Not by date
/// alone: Debug and Release builds sit side by side, and .NET's packager
/// stamps some APKs with a 1981 date.
///
/// This runs on every poll (every few seconds), so each APK's version code
/// is read once per file version (path, size, time), not on every walk.
File? newestEngineApk(String dir) {
  File? best;
  var bestCode = -2;
  DateTime? when;
  void walk(Directory d, int depth) {
    final List<FileSystemEntity> list;
    try {
      list = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in list) {
      final name = e.path.split('/').last;
      if (e is Directory && depth < 4 && name != 'obj' && name[0] != '.') {
        walk(e, depth + 1);
      } else if (e is File &&
          (name == '$soulseekEnginePackage-Signed.apk' ||
              name == 'engine-release.apk')) {
        final st = e.statSync();
        final m = st.modified;
        final key = '${e.path}:${m.microsecondsSinceEpoch}:${st.size}';
        final code = _engineCodes[key] ??= () {
          try {
            return ApkInfo.read(e.path).versionCode;
          } catch (_) {
            return -1; // unreadable: only if nothing better turns up
          }
        }();
        if (code > bestCode || (code == bestCode && m.isAfter(when!))) {
          best = e;
          bestCode = code;
          when = m;
        }
      }
    }
  }

  // Old file versions are dropped now and then, so the memo stays small.
  if (_engineCodes.length > 64) _engineCodes.clear();
  walk(Directory(dir), 0);
  return best;
}

/// [newestEngineApk]'s version codes, by `path:modified:size`.
final _engineCodes = <String, int>{};

/// The engine project next to this checkout, if there is one:
/// `../soulseek_engine`.
String? guessEngineDir(String fromDir) {
  var d = Directory(fromDir).absolute;
  for (var i = 0; i < 6; i++) {
    if (Directory('${d.path}/mai_an_flutter').existsSync()) {
      final cand = Directory('${d.path}/soulseek_engine');
      return cand.existsSync() ? cand.path : null;
    }
    final up = d.parent;
    if (up.path == d.path) break;
    d = up;
  }
  return null;
}

/// The Flutter app's release output next to this checkout, if there is one:
/// `../mai_an_flutter/build/app/outputs/flutter-apk`.
String? guessBuildDir(String fromDir) {
  var d = Directory(fromDir).absolute;
  for (var i = 0; i < 6; i++) {
    final cand = Directory(
      '${d.path}/mai_an_flutter/build/app/outputs/flutter-apk',
    );
    if (Directory('${d.path}/mai_an_flutter').existsSync()) return cand.path;
    final up = d.parent;
    if (up.path == d.path) break;
    d = up;
  }
  return null;
}
