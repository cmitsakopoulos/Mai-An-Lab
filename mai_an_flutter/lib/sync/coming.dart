import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show StreamFailed;

/// Where a song on its way to this phone is.
enum ComingState {
  /// Asked for; its turn is still to come.
  waiting,

  /// Being fetched now.
  now,

  /// Here. The library lists it a moment later.
  came,

  /// It couldn't be fetched; it waits for Try again.
  failed,
}

/// What stopped a song on its way, when it isn't the song's own fault and the
/// next one would meet the same.
enum FillTrouble {
  /// No room left on this phone.
  full,

  /// The link dropped.
  link;

  /// Null: [e] is about the song.
  static FillTrouble? of(Object? e) => switch (e) {
    // ENOSPC and EDQUOT, on Android and iOS.
    FileSystemException(osError: OSError(errorCode: 28 || 69 || 122)) => full,
    SocketException() ||
    TimeoutException() ||
    HttpException() ||
    HandshakeException() => link,
    StreamFailed(:final cause?) => of(cause),
    _ => null,
  };
}

/// The songs on their way to this phone, for everything that shows them: a
/// grey song's own row, the download card and the Downloads page. The fill
/// ([CompanionSyncManager.fillKeep]) writes it.
class ComingSongs extends ChangeNotifier {
  ComingSongs({Duration Function()? clock}) : _clock = clock ?? _since();

  static Duration Function() _since() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final Duration Function() _clock;

  /// When this batch began.
  Duration _began = Duration.zero;
  Set<String> _marked = const {};
  bool _all = false;
  bool _paused = false;
  bool _full = false;
  String? _now;
  double? _part;
  int _done = 0, _total = 0;
  String? _last;
  int _batches = 0;
  final _failed = <String, String>{};
  final _came = <String>{};

  /// Every song of the library comes here (Mirror), marked or not.
  bool get all => _all;

  /// Under Mirror nobody can say "not this song": Cancel holds them all
  /// until it is told to go on.
  bool get paused => _paused;

  /// This phone has no room left: they wait until some is made.
  bool get full => _full;

  void noRoom({required bool on}) {
    if (_full == on) return;
    _full = on;
    notifyListeners();
  }

  /// The song being fetched, and how much of it is here (0 to 1).
  String? get now => _now;
  double? get part => _part;

  /// Songs fetched since the last pause for breath, of those there were.
  int get done => _done;
  int get total => _total;
  bool get running => _now != null;

  /// How many are still to come, the one under way included.
  int get left => running ? _total - _done : 0;

  /// The song that came last: it shows its tick until the next one is here.
  String? get last => _last;

  /// Goes up each time a batch is here whole.
  int get batches => _batches;

  /// Seconds left, going by the songs that came so far; null until one did.
  int? get eta {
    final through = _done + (_part ?? 0);
    if (!running || through < 1) return null;
    final spent = (_clock() - _began).inMilliseconds;
    return (spent / through * (_total - through) / 1000).round();
  }

  /// Why each song that couldn't be fetched couldn't.
  Map<String, String> get failed => Map.unmodifiable(_failed);

  bool wants(String uid) => _all || _marked.contains(uid);

  /// Where the song [uid], which this phone lacks, is; null when it isn't
  /// coming.
  ComingState? of(String? uid) => uid == null
      ? null
      : _came.contains(uid)
      ? ComingState.came
      : uid == _now
      ? ComingState.now
      : _failed.containsKey(uid)
      ? ComingState.failed
      : wants(uid) && !_paused
      ? ComingState.waiting
      : null;

  /// How far all of it is, with the song under way counted by its bytes.
  double? get fraction =>
      _total <= 0 ? null : ((_done + (_part ?? 0)) / _total).clamp(0, 1);

  void choose({required Set<String> marked, required bool all}) {
    if (_all == all && setEquals(_marked, marked)) return;
    _marked = marked;
    _all = all;
    if (!all) _paused = false;
    _failed.removeWhere((uid, _) => !wants(uid));
    notifyListeners();
  }

  void pause({required bool on}) {
    if (_paused == on) return;
    _paused = on;
    notifyListeners();
  }

  void begin(String uid, {required int done, required int total}) {
    if (_total == 0) _began = _clock();
    _now = uid;
    _part = null;
    _done = done;
    _total = total;
    _failed.remove(uid);
    notifyListeners();
  }

  /// [part] of [uid] is here. Said again only when it shows: every 2%.
  void got(String uid, double part) {
    if (uid != _now || (part - (_part ?? 0)).abs() < .02) return;
    _part = part.clamp(0, 1);
    notifyListeners();
  }

  void arrived(Iterable<String> uids) {
    if (uids.isEmpty) return;
    _came.addAll(uids);
    if (uids.contains(_now)) {
      _last = _now;
      _done++;
      _part = null;
    }
    notifyListeners();
  }

  void fail(String uid, String why) {
    _failed[uid] = why;
    notifyListeners();
  }

  /// Asked for again, or not wanted any more.
  void forgive(Iterable<String> uids) {
    var some = false;
    for (final uid in uids.toList()) {
      some = _failed.remove(uid) != null || some;
    }
    if (some) notifyListeners();
  }

  /// Nothing is being fetched.
  void rest() {
    if (_now == null && _total == 0) return;
    if (_total > 0 && _done >= _total) _batches++;
    _now = null;
    _part = null;
    _done = _total = 0;
    notifyListeners();
  }

  /// The library was read again: the songs that came are in it.
  void listed() {
    if (_came.isEmpty) return;
    _came.clear();
    notifyListeners();
  }
}
