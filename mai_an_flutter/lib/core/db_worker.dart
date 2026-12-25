import 'dart:async';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

/// A unit of database work. It runs on the worker isolate, so it must be a
/// top-level/static function or a closure that captures only sendable values
/// (strings, numbers, lists, typed data) — never `this` of a widget or a
/// controller.
typedef DbJob<T> = T Function(Database db);

class DbWorkerException implements Exception {
  DbWorkerException(this.message, [this.remoteStack]);
  final String message;

  /// Stack trace from the worker isolate, for logs; not for display.
  final String? remoteStack;
  @override
  String toString() => 'DbWorkerException: $message';
}

/// Owns one SQLite connection on a long-lived background isolate.
///
/// This replaces `aiosqlite` + the asyncio loop: SQLite calls are synchronous
/// FFI, so they never run on the UI isolate. Jobs execute one at a time, in
/// submission order, which gives the same serialisation the Python
/// `_write_lock` provided — for reads and writes alike.
class DbWorker {
  DbWorker._(this._commands, this._responses) {
    _responses.listen(_onMessage);
  }

  final SendPort _commands;
  final ReceivePort _responses;
  final Map<int, Completer<Object?>> _pending = {};
  final Completer<void> _exited = Completer();
  final _changed = StreamController<void>.broadcast(sync: false);

  /// A job wrote to a table whose name starts with [open]'s `watch` (one
  /// prefix, or several split by commas; once per job, and once for what a
  /// job that waits, or something it started, writes later).
  Stream<void> get changed => _changed.stream;
  int _nextId = 0;
  bool _closed = false;

  static Future<DbWorker> open(
    String path, {
    bool readOnly = true,
    String? watch,
  }) async {
    final init = ReceivePort();
    final responses = ReceivePort();
    final isolate = await Isolate.spawn(
      _workerMain,
      (init.sendPort, responses.sendPort, path, readOnly, watch),
      debugName: 'db-worker',
      // A null on `responses` means the isolate died; pending jobs fail.
      onExit: responses.sendPort,
    );
    final first = await init.first;
    if (first is SendPort) return DbWorker._(first, responses);
    responses.close();
    isolate.kill();
    throw DbWorkerException('Could not open $path: $first');
  }

  /// With [quiet], [changed] doesn't say what this job wrote until [tell], or
  /// until another job writes.
  Future<T> run<T>(DbJob<T> job, {bool quiet = false}) {
    if (_closed) return Future.error(DbWorkerException('worker is closed'));
    final id = _nextId++;
    final done = Completer<Object?>();
    _pending[id] = done;
    _commands.send((id, job, quiet));
    return done.future.then((value) => value as T);
  }

  /// Runs [job], which may wait (a network call between its own reads and
  /// writes): the answer goes back when its future completes. Other jobs
  /// run while it waits, so each of its database steps must stand alone.
  Future<T> runAsync<T>(Future<T> Function(Database db) job) =>
      run<Object?>(job).then((value) => value as T);

  /// Has [changed] say what quiet jobs wrote, if any did.
  void tell() {
    if (!_closed) _commands.send(true);
  }

  /// Stops accepting jobs, lets the ones already queued finish (a write
  /// submitted before close() still commits and still reports its result),
  /// then closes the connection. Completes when the isolate has exited.
  Future<void> close() {
    if (!_closed) {
      _closed = true;
      _commands.send(null);
    }
    return _exited.future;
  }

  void _onMessage(Object? message) {
    if (message == null) {
      // The isolate exited: after close(), or because it crashed.
      _closed = true;
      _failAll('worker isolate exited');
      _responses.close();
      if (!_exited.isCompleted) _exited.complete();
      unawaited(_changed.close());
      return;
    }
    if (message == _changedMessage) {
      _changed.add(null);
      return;
    }
    final (id, ok, payload) = message as (int, bool, Object?);
    final done = _pending.remove(id);
    if (done == null) return;
    ok ? done.complete(payload) : done.completeError(_remoteError(payload));
  }

  void _failAll(String reason) {
    for (final done in _pending.values) {
      done.completeError(DbWorkerException(reason));
    }
    _pending.clear();
  }

  static const _changedMessage = 'changed';

  static void _workerMain((SendPort, SendPort, String, bool, String?) args) {
    final (init, out, path, readOnly, watch) = args;
    final Database db;
    try {
      db = sqlite3.open(
        path,
        mode: readOnly ? OpenMode.readOnly : OpenMode.readWriteCreate,
      );
    } catch (e) {
      init.send('$e');
      return;
    }
    final commands = ReceivePort();
    var dirty = false, owed = false;
    void tell() {
      if (!dirty) return;
      dirty = owed = false;
      out.send(_changedMessage);
    }

    if (watch != null) {
      final prefixes = watch.split(',');
      db.updatesSync.listen((u) {
        if (dirty || !prefixes.any(u.tableName.startsWith)) return;
        dirty = true;
        // A plain job says so itself below, after its answer. A write made
        // while no job is being answered (a friend's message came in) would
        // otherwise be told only with the next job.
        Timer.run(tell);
      });
    }
    init.send(commands.sendPort);
    commands.listen((message) {
      if (message == null) {
        db.close();
        commands.close();
        return;
      }
      if (message == true) {
        dirty = dirty || owed;
        tell();
        return;
      }
      final (id, job, quiet) =
          message as (int, Object? Function(Database), bool);
      final before = dirty;
      void fail(Object e, StackTrace st) {
        final text = e is SqliteException ? e.message : '$e';
        out.send((id, false, (text, '$st')));
      }

      try {
        final r = job(db);
        if (r is Future) {
          r.then((v) {
            try {
              out.send((id, true, v));
            } catch (e, st) {
              fail(e, st);
            }
          }, onError: fail);
        } else {
          out.send((id, true, r));
        }
      } catch (e, st) {
        // Covers both a failing query and a result that can't cross isolates.
        // SQLite's own message alone ("UNIQUE constraint failed: …"), as
        // str() of Python's sqlite3 errors gives it: the screens show it.
        final text = e is SqliteException ? e.message : '$e';
        out.send((id, false, (text, '$st')));
      }
      if (quiet && dirty && !before) {
        dirty = false;
        owed = true;
      }
      tell();
    });
  }
}

DbWorkerException _remoteError(Object? payload) {
  final (message, stack) = payload as (String, String);
  return DbWorkerException(message, stack);
}
