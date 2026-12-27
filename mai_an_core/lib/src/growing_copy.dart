import 'dart:async';
import 'dart:io';

/// A converted copy of a song that may still be growing (5.3): [size] is
/// what it will be, and [upTo] waits for the part wanted. Whoever makes it
/// says how far it is ([reached]) and how it ended ([finish], [fail]).
class GrowingCopy {
  GrowingCopy(this.file, this.size);

  /// One that is all there.
  GrowingCopy.whole(this.file) : size = file.lengthSync() {
    finish();
  }

  final File file;
  final int size;

  int _here = 0;
  final _done = Completer<void>();
  final _waiting = <(int, Completer<void>)>[];

  /// How many bytes of it are in [file].
  int get here => _here;

  /// Someone waits for a part of it now.
  bool get wanted => _waiting.isNotEmpty;

  /// Ends when all of it is there, or with why it can't be.
  Future<void> get done => _done.future;

  /// Once the first [end] bytes are in [file]; throws when they won't be.
  Future<void> upTo(int end) {
    if (_done.isCompleted) return done;
    if (_here >= end) return Future.value();
    final c = Completer<void>();
    _waiting.add((end, c));
    return c.future;
  }

  void reached(int at) {
    _here = at;
    _waiting.removeWhere((w) {
      if (w.$1 > at) return false;
      w.$2.complete();
      return true;
    });
  }

  void finish() {
    reached(size);
    if (!_done.isCompleted) _done.complete();
  }

  void fail(Object e, [StackTrace? st]) {
    if (_done.isCompleted) return;
    _done.future.ignore();
    _done.completeError(e, st);
    for (final (_, c) in _waiting) {
      c.completeError(e, st);
    }
    _waiting.clear();
  }
}
