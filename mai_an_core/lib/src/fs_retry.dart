import 'dart:io';

/// Renames and deletes that try again when the file system says "not now".
///
/// A file on an external drive or a network share (a NAS holding the music,
/// the server of 5.0) can be busy for a moment: a scanner, a player or the
/// share's own lock holds it. Those errors pass, so the operation is tried
/// again after a short wait (50, 150, 400 ms); any other error is thrown at
/// once, as before.

/// errno values that mean "busy, try again", on macOS and Linux: EINTR (4),
/// EAGAIN (35 on macOS, 11 on Linux), EBUSY (16), ETXTBSY (26), ETIMEDOUT
/// (60 on macOS, 110 on Linux). A number one OS uses for something else is
/// harmless here: at worst a lasting error is tried three more times.
const _transient = {4, 11, 16, 26, 35, 60, 110};

const _waits = [50, 150, 400];

/// Whether [e] is an error worth trying again.
bool isTransientFsError(Object e) =>
    e is FileSystemException && _transient.contains(e.osError?.errorCode);

/// [op], tried again on a transient error (blocking while it waits; the
/// wait only happens after an error).
T retryFsSync<T>(T Function() op) {
  for (var i = 0; ; i++) {
    try {
      return op();
    } catch (e) {
      if (i >= _waits.length || !isTransientFsError(e)) rethrow;
      sleep(Duration(milliseconds: _waits[i]));
    }
  }
}

/// [op], tried again on a transient error.
Future<T> retryFs<T>(Future<T> Function() op) async {
  for (var i = 0; ; i++) {
    try {
      return await op();
    } catch (e) {
      if (i >= _waits.length || !isTransientFsError(e)) rethrow;
      await Future<void>.delayed(Duration(milliseconds: _waits[i]));
    }
  }
}

/// `renameSync`, tried again while the file system is busy.
File renameFileRetrying(File f, String to) =>
    retryFsSync(() => f.renameSync(to));

/// `renameSync` of a folder, tried again while the file system is busy.
Directory renameDirRetrying(Directory d, String to) =>
    retryFsSync(() => d.renameSync(to));

/// `deleteSync`, tried again while the file system is busy.
void deleteRetrying(FileSystemEntity e, {bool recursive = false}) =>
    retryFsSync(() => e.deleteSync(recursive: recursive));
