import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'rpc.dart';

/// Album covers for Home, Library and Playlists (Companion 3.3, step 1e).
///
/// The phone uploads each cover once (the same `art/<key>.jpg` store the
/// now-playing cover uses) and answers `art.covers {paths}` with
/// `{covers: {path: key | null}}`. This keeps that answer, path → key, in
/// `covers.json`, so a page asks the phone only about paths it has never
/// seen, or whose cover was pruned. "No cover" is remembered for a day, so a
/// track that gains art shows it by tomorrow without a phone round trip per
/// page view.
///
/// Artist pictures (4.2.0) use a second index keyed by artist name, asked of
/// `art.artists`; the phone leaves out names it had no time to look up, and
/// those stay unknown here.
class CoverIndex {
  CoverIndex(
    this.file, {
    required this.hasArt,
    required this.ask,
    this.batch = 60,
  });

  final File file;

  /// Whether the art store still holds [key] (pruning can drop it).
  final bool Function(String key) hasArt;

  /// Sends `art.covers` to the live phone; an error leaves paths unknown.
  final Future<RpcResult> Function(List<String> paths) ask;

  /// Per call to the phone, within its own cap.
  final int batch;

  /// Paths kept; the oldest answers go first (a large library is ~20k).
  static const maxEntries = 40000;

  static const noCoverFor = Duration(days: 1);

  Map<String, ({String? key, int at})>? _map;
  Future<void> _queue = Future.value();
  Timer? _save;

  Map<String, ({String? key, int at})> get _entries => _map ??= _load();

  Map<String, ({String? key, int at})> _load() {
    try {
      final j = jsonDecode(file.readAsStringSync());
      if (j is! Map) return {};
      return {
        for (final e in j.entries)
          if (e.value is List && (e.value as List).length == 2)
            '${e.key}': (
              key: (e.value as List)[0] is String
                  ? (e.value as List)[0] as String
                  : null,
              at: (e.value as List)[1] is int ? (e.value as List)[1] as int : 0,
            ),
      };
    } catch (_) {
      return {};
    }
  }

  /// What's known now, without asking the phone: key, or null for no cover
  /// (or not known yet).
  String? known(String path) {
    final e = _entries[path];
    final k = e?.key;
    return k != null && hasArt(k) ? k : null;
  }

  /// Keys for [paths]; asks the phone about the ones not known. Calls run
  /// one after another, so two pages asking at once don't double the work.
  Future<Map<String, String?>> lookup(List<String> paths) {
    final done = Completer<Map<String, String?>>();
    _queue = _queue.then((_) async {
      try {
        done.complete(await _lookup(paths));
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<Map<String, String?>> _lookup(List<String> paths) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final out = <String, String?>{};
    final missing = <String>[];
    for (final p in paths.toSet()) {
      final e = _entries[p];
      if (e != null) {
        final k = e.key;
        if (k != null && hasArt(k)) {
          out[p] = k;
          continue;
        }
        if (k == null && now - e.at < noCoverFor.inMilliseconds) {
          out[p] = null;
          continue;
        }
      }
      missing.add(p);
    }
    for (var i = 0; i < missing.length; i += batch) {
      final chunk = missing.sublist(
        i,
        i + batch > missing.length ? missing.length : i + batch,
      );
      final r = await ask(chunk);
      final covers = r.ok && r.data is Map ? (r.data as Map)['covers'] : null;
      if (covers is! Map) {
        // Offline, an old phone, or a failed upload: unknown, ask next time.
        for (final p in missing.sublist(i)) {
          out[p] = null;
        }
        break;
      }
      for (final p in chunk) {
        // Left out by the phone (no time to look it up): asked next time.
        if (!covers.containsKey(p)) {
          out[p] = null;
          continue;
        }
        final k = covers[p];
        final key = k is String && hasArt(k) ? k : null;
        // A key the store doesn't hold (upload lost) is asked again later.
        if (k is String && key == null) {
          out[p] = null;
          continue;
        }
        _entries[p] = (key: key, at: now);
        out[p] = key;
      }
      _scheduleSave();
    }
    return out;
  }

  /// Drops what's known for [paths] (their cover was just edited), so the
  /// next lookup asks the phone again.
  void forget(Iterable<String> paths) {
    var changed = false;
    for (final p in paths) {
      changed = _entries.remove(p) != null || changed;
    }
    if (changed) _scheduleSave();
  }

  /// Stores a known cover [key] (or null for no cover) directly for [paths],
  /// e.g. after Mac-side artwork injection.
  void remember(Iterable<String> paths, String? key) {
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final p in paths) {
      if (p.isEmpty) continue;
      _entries[p] = (key: key, at: now);
      changed = true;
    }
    if (changed) _scheduleSave();
  }

  void _scheduleSave() {
    _save?.cancel();
    _save = Timer(const Duration(seconds: 2), flush);
  }

  /// Writes the index now (also called on shutdown).
  void flush() {
    _save?.cancel();
    final m = _map;
    if (m == null) return;
    if (m.length > maxEntries) {
      final byAge = m.entries.toList()..sort((a, b) => a.value.at - b.value.at);
      for (final e in byAge.take(m.length - maxEntries)) {
        m.remove(e.key);
      }
    }
    try {
      file.parent.createSync(recursive: true);
      final tmp = File('${file.path}.tmp')
        ..writeAsStringSync(
          jsonEncode({
            for (final e in m.entries) e.key: [e.value.key, e.value.at],
          }),
        );
      tmp.renameSync(file.path);
    } catch (_) {}
  }
}
