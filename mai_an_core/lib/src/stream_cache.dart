import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Songs streamed from another device (5.0 D2.5), kept on the device
/// playing them so a second play, a seek back or a song fetched ahead needs no network.
///
/// One entry per file, named by its hash: `<key>.data` holds the bytes at
/// their own offsets (a sparse file while parts are missing), `<key>.json`
/// which parts are there, the file's size and hash, and when it last
/// played. A finished entry is checked against its hash; a file that
/// doesn't match is thrown away. Over the size limit the entries played
/// longest ago go first, never one that is playing.
class StreamCache {
  StreamCache(this.dir, {int Function()? now})
    : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Directory dir;
  final int Function() _now;
  final _open = <String, CacheEntry>{};
  final _opening = <String, Future<void>>{};

  /// Entries in use now (playing or being fetched): trimming and Clear
  /// leave them.
  final Set<String> busy = {};

  /// The entry for [key], made when it doesn't exist (or when the one there
  /// is of another size or hash: the file changed).
  Future<CacheEntry> open(
    String key, {
    required int total,
    String? sha,
    String ext = '',
  }) async {
    // Both playback and prefetch may discover a new file before either has
    // created its index. Only one handle may own its ranges and write lock.
    while (_opening.containsKey(key)) {
      await _opening[key];
    }
    final ready = Completer<void>();
    _opening[key] = ready.future;
    try {
      return await _openEntry(key, total, sha, ext);
    } finally {
      _opening.remove(key);
      ready.complete();
    }
  }

  Future<CacheEntry> _openEntry(
    String key,
    int total,
    String? sha,
    String ext,
  ) async {
    final have = await find(key);
    if (have != null && have.total == total && have.sha == sha) return have;
    if (have != null) await have.wipe();
    await dir.create(recursive: true);
    final e = CacheEntry._(this, key, total: total, sha: sha, ext: ext);
    e.played = _now();
    _open[key] = e;
    try {
      await e._locked(e._save);
      return e;
    } catch (_) {
      if (identical(_open[key], e)) _open.remove(key);
      rethrow;
    }
  }

  /// The entry for [key], or null when there is none.
  Future<CacheEntry?> find(String key) async {
    final open = _open[key];
    if (open != null) return open;
    final f = File('${dir.path}/$key.json');
    final Uint8List bytes;
    try {
      bytes = await f.readAsBytes();
    } on PathNotFoundException {
      return null;
    }
    // Playback may have opened and written this entry while the scan read it.
    final current = _open[key];
    if (current != null) return current;
    // Discard a malformed index only after we have actually read it.
    try {
      final j = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      return _open[key] = CacheEntry._fromJson(this, key, j);
    } catch (_) {
      await _delete(key);
      return null;
    }
  }

  /// A finished, checked file for [key], or null.
  Future<File?> finished(String key) async {
    final e = await find(key);
    return e != null && e.done ? e.data : null;
  }

  Future<List<CacheEntry>> entries() async {
    if (!await dir.exists()) return [];
    final out = <CacheEntry>[];
    await for (final f in dir.list()) {
      final name = f.uri.pathSegments.last;
      if (!name.endsWith('.json')) continue;
      final e = await find(name.substring(0, name.length - 5));
      if (e != null) out.add(e);
    }
    return out;
  }

  Future<void>? _indexed;
  bool _indexReady = false;

  Future<void> _ensureIndex() => _indexed ??= _readIndex();

  Future<void> _readIndex() async {
    try {
      await entries();
      _indexReady = true;
    } catch (_) {
      _indexed = null;
      rethrow;
    }
  }

  int get _bytesHeld => _open.values.fold<int>(0, (n, e) => n + e.held);

  /// Bytes held, including partial files. Load existing entries once.
  Future<int> usage() async {
    await _ensureIndex();
    return _bytesHeld;
  }

  /// Bytes a heartbeat can report without waiting for disk. A cold cache
  /// starts indexing in the background. A failed scan can be retried.
  int? get knownUsage {
    if (_indexReady) return _bytesHeld;
    _ensureIndex().ignore();
    return null;
  }

  /// Removes the entries played longest ago until the cache holds at most
  /// [limit] bytes; entries in [busy] stay.
  Future<int> trim(int limit) async {
    final all = await entries()
      ..sort((a, b) => a.played.compareTo(b.played));
    var used = all.fold<int>(0, (n, e) => n + e.held);
    var freed = 0;
    for (final e in all) {
      if (used <= limit) break;
      if (busy.contains(e.key)) continue;
      used -= e.held;
      freed += e.held;
      await e.wipe();
    }
    return freed;
  }

  /// Empties the cache, except what is in use. Returns the bytes freed.
  Future<int> clear() async {
    var freed = 0;
    for (final e in await entries()) {
      if (busy.contains(e.key)) continue;
      freed += e.held;
      await e.wipe();
    }
    return freed;
  }

  /// Moves the finished file of [key] to [dest] (5.0 D2.8: Keep on this
  /// device from the cache) and forgets it; copies it instead while it is
  /// in use ([busy]), so it keeps playing. Null when it isn't finished.
  Future<File?> take(
    String key,
    String dest, {
    Future<File> Function(File)? publish,
  }) async {
    final f = await finished(key);
    if (f == null) return null;
    if (publish != null) {
      final copy = await publish(f);
      if (!busy.contains(key)) await _delete(key);
      return copy;
    }
    await File(dest).parent.create(recursive: true);
    void checkDestination() {
      if (FileSystemEntity.typeSync(dest, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw FileSystemException('A file already exists here', dest);
      }
    }

    if (!busy.contains(key)) {
      checkDestination();
      File? moved;
      try {
        moved = f.renameSync(dest);
      } on FileSystemException {
        // Another volume will need a copy.
      }
      if (moved != null) {
        await _delete(key);
        return moved;
      }
    }
    final scratch = await File(dest).parent.createTemp('.maian-keep-');
    try {
      final stage = await f.copy('${scratch.path}/audio');
      checkDestination();
      final copied = stage.renameSync(dest);
      if (!busy.contains(key)) await _delete(key);
      return copied;
    } finally {
      await scratch.delete(recursive: true);
    }
  }

  /// Forgets [key], unless it is in use.
  Future<void> drop(String key) async {
    if (!busy.contains(key)) await _delete(key);
  }

  Future<void> _delete(String key) async {
    _open.remove(key);
    for (final ext in const ['json', 'json.part', 'data']) {
      final f = File('${dir.path}/$key.$ext');
      if (await f.exists()) await f.delete();
    }
  }
}

/// One file in the [StreamCache].
class CacheEntry {
  CacheEntry._(
    this._cache,
    this.key, {
    required this.total,
    this.sha,
    this.ext = '',
  });

  factory CacheEntry._fromJson(
    StreamCache c,
    String key,
    Map<String, Object?> j,
  ) {
    final e = CacheEntry._(
      c,
      key,
      total: (j['total'] as num).toInt(),
      sha: j['sha'] as String?,
      ext: '${j['ext'] ?? ''}',
    );
    e.played = (j['played'] as num?)?.toInt() ?? 0;
    e.done = j['done'] == true;
    for (final p in (j['have'] as List?) ?? const []) {
      final l = p as List;
      e._have.add(((l[0] as num).toInt(), (l[1] as num).toInt()));
    }
    return e;
  }

  final StreamCache _cache;
  final String key;

  /// The file's size, in bytes.
  final int total;

  /// Its hash, when known: a finished file is checked against it.
  final String? sha;

  /// Its format ("flac"), for the player's content type.
  final String ext;

  /// When it last played (ms).
  int played = 0;

  /// Whole and checked.
  bool done = false;

  /// The parts there, `[start, end)`, sorted and apart.
  final List<(int, int)> _have = [];
  List<(int, int)> get have => List.unmodifiable(_have);

  Future<void> _lock = Future.value();

  File get data => File('${_cache.dir.path}/$key.data');
  File get _index => File('${_cache.dir.path}/$key.json');

  /// The next index while it is written. Not `.json`: a scan leaves it out.
  File get _nextIndex => File('${_cache.dir.path}/$key.json.part');

  /// Bytes held.
  int get held => _have.fold(0, (n, p) => n + p.$2 - p.$1);

  bool get whole =>
      _have.length == 1 && _have.first.$1 == 0 && _have.first.$2 >= total;

  /// Where the part holding byte [at] ends, or null when [at] isn't there.
  int? heldUntil(int at) {
    for (final (a, b) in _have) {
      if (a <= at && at < b) return b;
    }
    return null;
  }

  /// Where the next held part after [at] starts ([total] when none).
  int nextHeld(int at) {
    for (final (a, _) in _have) {
      if (a > at) return a;
    }
    return total;
  }

  Future<T> _locked<T>(Future<T> Function() body) {
    final run = _lock.then((_) => body());
    _lock = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// Puts [bytes] at [offset].
  Future<void> write(int offset, List<int> bytes) => _locked(() async {
    if (bytes.isEmpty || done) return;
    final end = math.min(offset + bytes.length, total);
    final raf = await data.open(mode: FileMode.append);
    try {
      await raf.setPosition(offset);
      await raf.writeFrom(bytes, 0, end - offset);
    } finally {
      await raf.close();
    }
    _add(offset, end);
    await _save();
  });

  /// The bytes `[start, end)`; they must be held.
  Future<Uint8List> read(int start, int end) async {
    final raf = await data.open();
    try {
      await raf.setPosition(start);
      return await raf.read(end - start);
    } finally {
      await raf.close();
    }
  }

  /// Marks it as played now (the trim order).
  Future<void> touch() => _locked(() async {
    // Cleared while this waited: saving would bring its index back.
    if (!identical(_cache._open[key], this)) return;
    played = _cache._now();
    await _save();
  });

  /// Once it is whole: checks it against its hash. True when it is good
  /// (or there is no hash to check it against); a bad file is thrown away.
  Future<bool> finish() => _locked(() async {
    if (done) return true;
    if (!whole) return false;
    final want = sha;
    if (want != null && want.isNotEmpty) {
      final got = (await sha256.bind(data.openRead(0, total)).first).toString();
      if (got != want) {
        await _wipe();
        return false;
      }
    }
    done = true;
    await _save();
    return true;
  });

  void _add(int a, int b) {
    _have.add((a, b));
    _have.sort((x, y) => x.$1.compareTo(y.$1));
    final merged = <(int, int)>[];
    for (final p in _have) {
      if (merged.isNotEmpty && p.$1 <= merged.last.$2) {
        final l = merged.removeLast();
        merged.add((l.$1, math.max(l.$2, p.$2)));
      } else {
        merged.add(p);
      }
    }
    _have
      ..clear()
      ..addAll(merged);
  }

  /// Written beside the index and then put in its place, so whoever reads it
  /// meanwhile, or after the app was stopped halfway, finds a whole one. An
  /// index that can't be read costs the song: [StreamCache.find] drops it.
  Future<void> _save() async {
    final next = _nextIndex;
    await next.writeAsString(
      jsonEncode({
        'total': total,
        'sha': ?sha,
        'ext': ext,
        'played': played,
        'done': done,
        'have': [
          for (final (a, b) in _have) [a, b],
        ],
      }),
    );
    await next.rename(_index.path);
  }

  /// Throws it away, once what is being written is.
  Future<void> wipe() => _locked(_wipe);

  Future<void> _wipe() async {
    _have.clear();
    done = false;
    await _cache._delete(key);
  }
}
