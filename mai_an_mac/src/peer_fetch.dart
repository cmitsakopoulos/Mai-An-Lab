import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'peers.dart';
import 'ffmpeg.dart';

/// Songs this computer is getting from the other devices (5.0 D.2), one
/// at a time, into the folder [destFor] says; [landed] then has the scan
/// join it to its song.
///
/// Since 5.3 (H3) each comes on the stream path: streamed whole into the
/// stream cache ([streamIn]) from the best device that holds it, another
/// computer or the phone, then kept from there ([fromCache]), converted
/// when this computer keeps its songs smaller. One way for every song, logged as
/// a stream. A song kept here below the quality wanted comes again
/// ([add]'s `replaces`): the old kept file goes once the new one is in
/// ([drop]).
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
    this.streamIn,
    this.phoneHas,
    this.drop,
    this.blocked,
    this.onBlocked,
    this.recheck = const Duration(seconds: 30),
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

  /// 5.3 H3: streams song [uid] whole into the stream cache from a device
  /// holding it; true when it is whole. Throws [StreamFailed] with why
  /// not ([StreamRefused]: the phone said not now).
  final Future<bool> Function(String uid, {bool again})? streamIn;

  /// Whether the phone linked now holds a file of song [uid].
  final bool Function(String uid)? phoneHas;

  /// Lets go of this computer's kept files [fileIds] (a better copy of
  /// their song is in now).
  final void Function(String uid, List<int> fileIds)? drop;

  /// Why song [uid] can't be kept here now (the drive is away, the disk is
  /// nearly full), or null. The queue waits, and asks again every
  /// [recheck]; [onBlocked] hears why once.
  final Future<String?> Function(String uid)? blocked;
  final void Function(String why)? onBlocked;
  final Duration recheck;
  String? _blocked;

  /// Songs coming again at a better quality: the kept files they replace.
  final _replaces = <String, List<int>>{};

  /// When the phone last said not now (on mobile data): songs only it
  /// holds wait a minute before they are asked again.
  DateTime? _refusedAt;
  String? waiting;

  bool _phoneWaits() =>
      _refusedAt != null &&
      DateTime.now().difference(_refusedAt!) < const Duration(minutes: 1);

  /// Why songs wait, while they do: nothing can be kept here now, or the
  /// phone, the only one to hold them, said not now.
  String? get waitingNow => _blocked ?? (_phoneWaits() ? waiting : null);

  /// Whether song [uid] can come now: a computer holds it, the phone does,
  /// or it is whole in the cache.
  bool canGet(String uid) =>
      holders(uid).isNotEmpty ||
      isCached(uid) ||
      (!_phoneWaits() && (phoneHas?.call(uid) ?? false));

  final _queue = <String>[];
  String? _current;
  int done = 0;

  /// The latest that could not be fetched: `{title, error}`.
  final failed = <Map<String, Object?>>[];
  bool _running = false;

  /// Songs got this session, and their files: one may not be scanned in yet,
  /// and is not fetched again meanwhile.
  final _got = <String, String>{};

  /// Whether the file got of song [uid] is there. Lost since, it comes
  /// again; not when its folder is gone too: then the drive may be away.
  bool _gotHere(String uid) {
    final path = _got[uid];
    if (path == null) return false;
    if (File(path).existsSync() || !File(path).parent.existsSync()) return true;
    _got.remove(uid);
    return false;
  }

  /// The file got at [path] for song [uid] is damaged: it may come again.
  void forget(String uid, String path) {
    if (_got[uid] == path) _got.remove(uid);
  }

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

  /// Queues [songUids]; returns how many were added (those another device
  /// holds, not here yet, not queued already). [replaces]: songs here
  /// only as kept files below the quality wanted, by uid, and those files:
  /// they come again, and the old files go once the new ones are in.
  int add(
    Iterable<String> songUids, {
    Map<String, List<int>> replaces = const {},
  }) {
    var n = 0;
    for (final u in songUids) {
      if (u == _current || _queue.contains(u)) continue;
      final again = replaces[u];
      if (_gotHere(u) || (again == null && hasHere(u))) continue;
      if (!canGet(u)) continue;
      if (again != null) _replaces[u] = again;
      _queue.add(u);
      n++;
    }
    if (n > 0) {
      onChange?.call();
      unawaited(_run());
    }
    return n;
  }

  /// The song under way was cancelled: what came of it isn't kept.
  String? _letGo;

  /// Lets go of the songs [uids] (all of them, when null), the one under way
  /// too. A song still wanted comes again with the next round.
  void cancel([Set<String>? uids]) {
    bool goes(String uid) => uids == null || uids.contains(uid);
    if (_current case final now? when goes(now)) _letGo = now;
    _queue.removeWhere(goes);
    _replaces.removeWhere((uid, _) => goes(uid));
    onChange?.call();
  }

  Map<String, Object?> toPage() => {
    'left': _queue.length + (_current == null ? 0 : 1),
    'current': _current == null ? null : _title(_current!),
    'done': done,
    'failed': failed,
    'waiting': ?waitingNow,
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
        final why = await blocked?.call(_queue.first);
        if (why != _blocked) {
          final was = _blocked;
          _blocked = why;
          onChange?.call();
          if (why != null && was == null) onBlocked?.call(why);
        }
        if (why != null) await Future<void>.delayed(recheck);
        if (why != null || _queue.isEmpty) continue;
        final uid = _current = _queue.removeAt(0);
        _letGo = null;
        onChange?.call();
        await _one(uid);
        _current = null;
      }
    } finally {
      _running = false;
      _current = null;
      _blocked = null;
      onChange?.call();
    }
  }

  Future<void> _one(String uid) async {
    final id = cat.songIdByUid(uid);
    final song = id == null ? null : cat.song(id);
    final again = _replaces.remove(uid);
    if (song == null || (again == null && hasHere(uid))) return;
    Object? last;
    for (var round = 0; ; round++) {
      try {
        // Streamed whole already, else streamed whole now from a device
        // that holds it; then kept from the cache (5.3 H3).
        final from = isCached(uid) && again == null
            ? 'what was streamed'
            : null;
        if (from == null) {
          // Only the phone holds it and it said not now: it waits.
          if (_phoneWaits() && holders(uid).isEmpty) return;
          final whole =
              await streamIn?.call(uid, again: again != null) ?? false;
          if (_letGo == uid) return;
          if (!whole) throw const StreamFailed('It did not come whole');
        }
        final kept = await fromCache?.call(uid, destFor(song));
        if (kept == null) {
          throw const StreamFailed("Couldn't keep it from the stream cache");
        }
        _got[uid] = kept;
        landed(kept, uid);
        if (again != null && again.isNotEmpty) drop?.call(uid, again);
        done++;
        log?.call(
          from != null
              ? 'Downloaded ${_title(uid)} from $from'
              : again != null
              ? 'Downloaded ${_title(uid)} again, at a better quality'
              : 'Downloaded ${_title(uid)}',
        );
        return;
      } catch (e) {
        last = e;
      }
      if (_letGo == uid) return;
      if (StreamRefused.by(last)) {
        // The phone is on mobile data: not a failure, nothing to report.
        _refusedAt = DateTime.now();
        waiting = last is StreamFailed && last.cause is StreamRefused
            ? '${last.cause}'
            : '$last';
        onChange?.call();
        return;
      }
      // No device that holds it is reachable now: the next round (each
      // minute) asks again. Not a failure.
      if (StreamNotNow.by(last)) return;
      if (!_linkLost(last) || round >= backoff.length) break;
      log?.call(
        'The link dropped getting ${_title(uid)}; '
        'asking again in ${backoff[round].inSeconds} s',
      );
      await Future<void>.delayed(backoff[round]);
    }
    failed.insert(0, {
      'title': _title(uid),
      'error': last is PeerError ? last.message : '$last',
    });
    if (failed.length > 20) failed.removeRange(20, failed.length);
    onFailed?.call('${failed.first['title']}', '${failed.first['error']}');
  }

  static bool _linkLost(Object? e) =>
      (e is StreamFailed && e.cause != null && _linkLost(e.cause)) ||
      (e is PeerError && e.linkLost) ||
      e is SocketException ||
      e is TimeoutException ||
      e is HttpException ||
      e is HandshakeException;
}
