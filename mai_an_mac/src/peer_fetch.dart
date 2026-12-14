import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'peers.dart';
import 'ffmpeg.dart';

/// Songs this computer is getting from the other computers (5.0 D.2), one
/// at a time: each from a computer that holds a file of it and was
/// reached last round, into the folder [destFor] says; [landed] then has
/// the scan join it to its song.
class PeerFetch {
  PeerFetch({
    required this.cat,
    required this.peers,
    required this.destFor,
    required this.landed,
    this.onChange,
    this.log,
    this.onFailed,
    this.cached,
    this.fromCache,
    this.format,
    this.encoder,
    this.onNote,
    this.backoff = const [
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 15),
    ],
  });

  /// 5.1 N2: the pauses before asking again when every holder's link
  /// dropped (not when one said no); one more round after each.
  final List<Duration> backoff;

  final Catalogue cat;
  final Peers peers;
  final String Function(Map<String, Object?> song) destFor;
  final void Function(String path, String songUid) landed;
  final void Function()? onChange;
  final void Function(String)? log;
  final FormatProfile Function()? format;
  final Ffmpeg? encoder;
  final void Function(String)? onNote;

  /// A song that could not be got: its title and why.
  final void Function(String title, String error)? onFailed;

  /// Whether song [uid] is whole in this computer's stream cache (5.0
  /// D2.8): then it is kept from there, with no computer needed.
  final bool Function(String uid)? cached;

  /// Moves song [uid] out of the stream cache into [dir], joined to its
  /// song: its path, or null when it isn't there.
  final Future<String?> Function(String uid, String dir)? fromCache;

  bool isCached(String uid) => cached?.call(uid) ?? false;

  final _queue = <String>[];
  String? _current;
  int done = 0;

  /// The latest that could not be fetched: `{title, error}`.
  final failed = <Map<String, Object?>>[];
  bool _running = false;

  /// Songs got this session whose file may not be scanned in yet: not
  /// fetched again meanwhile.
  final _got = <String>{};

  /// The other computers that hold a file of song [songUid], those reached
  /// on their last round first.
  List<Peer> holders(String songUid) {
    final uids = {
      for (final r in cat.db.select(
        'SELECT DISTINCT COALESCE(l.device, l.uid) AS d FROM files f '
        'JOIN locations l ON l.id = f.location_id '
        'JOIN songs s ON s.id = f.song_id '
        "WHERE s.uid = ? AND l.kind != 'phone' AND l.root IS NULL",
        [songUid],
      ))
        r['d'] as String,
    };
    final out = [
      for (final p in peers.all)
        if (uids.contains(p.uid)) p,
    ];
    out.sort(
      (a, b) => (a.lastError == null ? 0 : 1) - (b.lastError == null ? 0 : 1),
    );
    return out;
  }

  /// Whether this computer has a file of song [songUid] in its own
  /// folders and drives.
  bool hasHere(String songUid) => cat.db.select(
    'SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
    'JOIN songs s ON s.id = f.song_id '
    "WHERE s.uid = ? AND l.kind != 'phone' AND l.root IS NOT NULL LIMIT 1",
    [songUid],
  ).isNotEmpty;

  /// Queues [songUids]; returns how many were added (those another
  /// computer holds, not here yet, not queued already).
  int add(Iterable<String> songUids) {
    var n = 0;
    for (final u in songUids) {
      if (u == _current || _queue.contains(u)) continue;
      if (_got.contains(u) || hasHere(u)) continue;
      if (holders(u).isEmpty && !isCached(u)) continue;
      _queue.add(u);
      n++;
    }
    if (n > 0) {
      onChange?.call();
      unawaited(_run());
    }
    return n;
  }

  void cancel() {
    _queue.clear();
    onChange?.call();
  }

  Map<String, Object?> toPage() => {
    'left': _queue.length + (_current == null ? 0 : 1),
    'current': _current == null ? null : _title(_current!),
    'done': done,
    'failed': failed,
  };

  String _title(String uid) {
    final r = cat.db.select('SELECT title, artist FROM songs WHERE uid = ?', [
      uid,
    ]);
    if (r.isEmpty) return 'A song';
    final t = r.first['title'] as String?, a = r.first['artist'] as String?;
    return [t ?? 'Untitled', if (a != null && a.isNotEmpty) a].join(' · ');
  }

  /// Runs the queue to its end; a finished one waits for [add].
  Future<void> _run() async {
    if (_running) return;
    _running = true;
    try {
      while (_queue.isNotEmpty) {
        final uid = _current = _queue.removeAt(0);
        onChange?.call();
        await _one(uid);
        _current = null;
      }
    } finally {
      _running = false;
      _current = null;
      onChange?.call();
    }
  }

  Future<void> _one(String uid) async {
    final id = cat.songIdByUid(uid);
    final song = id == null ? null : cat.song(id);
    if (song == null || hasHere(uid)) return;
    // Streamed already, whole: moved out of the cache, nothing fetched.
    try {
      final kept = await fromCache?.call(uid, destFor(song));
      if (kept != null) {
        _got.add(uid);
        landed(kept, uid);
        done++;
        log?.call('Kept ${_title(uid)} from what was streamed');
        return;
      }
    } catch (e) {
      log?.call('Keeping ${_title(uid)} from what was streamed: $e');
    }
    Object? last;
    for (var round = 0; ; round++) {
      // Each round on the holders as known now (an address may have moved).
      for (final p in holders(uid)) {
        try {
          final f = await peers.fetchSong(
            p,
            uid,
            destFor(song),
            format: format?.call() ?? FormatProfile.original,
            ffmpeg: encoder,
            onNote: onNote,
          );
          _got.add(uid);
          landed(f.path, uid);
          done++;
          log?.call('Got ${_title(uid)} from ${p.name}');
          return;
        } catch (e) {
          last = e;
        }
      }
      if (!_linkLost(last) || round >= backoff.length) break;
      log?.call(
        'The link dropped getting ${_title(uid)}; '
        'asking again in ${backoff[round].inSeconds} s',
      );
      await Future<void>.delayed(backoff[round]);
    }
    failed.insert(0, {
      'title': _title(uid),
      'error': last is PeerError
          ? last.message
          : last == null
          ? 'No computer holds it now'
          : '$last',
    });
    if (failed.length > 20) failed.removeRange(20, failed.length);
    onFailed?.call('${failed.first['title']}', '${failed.first['error']}');
  }

  static bool _linkLost(Object? e) =>
      (e is PeerError && e.linkLost) ||
      e is SocketException ||
      e is TimeoutException ||
      e is HttpException ||
      e is HandshakeException;
}
