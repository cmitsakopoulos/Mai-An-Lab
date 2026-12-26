import 'dart:io';

import 'disposable_input.dart';

/// `1` asks for the manual check of a real library.
const kMigrationOptIn = 'MAIAN_REAL_MIGRATION';

/// The full path of the copy it may use: a state ZIP or a `.db`.
const kMigrationInput = 'MAIAN_REAL_MIGRATION_INPUT';

/// The library copy the manual migration check was given, or null when
/// nobody asked for it. It never looks for one: without the opt-in the disk
/// isn't touched, and a file outside [disposableRoot] (the system's temporary
/// folder), or a link to one, is refused.
File? manualMigrationInput(
  Map<String, String> env, {
  Directory? disposableRoot,
}) {
  if (env[kMigrationOptIn] != '1') return null;
  return File(
    disposableInput(
      env,
      kMigrationInput,
      disposable: disposableRoot == null
          ? null
          : [disposableRoot.resolveSymbolicLinksSync()],
    ),
  );
}

/// Copies the library out of [from], a `.db` or a state ZIP, to [to], which
/// must not exist. A ZIP must hold exactly one `library.db`, and that must be
/// a database: a link's entry holds only a path, so it is refused. Its bytes
/// are read and written here, and `unzip` never makes a file.
void copyLibrary(File from, String to) {
  if (from.path.endsWith('.db')) {
    from.copySync(to);
    return;
  }
  final names = Process.runSync('unzip', ['-Z1', from.path]);
  final entries = '${names.stdout}'.split('\n').where((n) => n == 'library.db');
  if (entries.length != 1) {
    throw ArgumentError('the ZIP must hold one library.db');
  }
  final entry = Process.runSync('unzip', [
    '-p',
    from.path,
    'library.db',
  ], stdoutEncoding: null);
  final bytes = entry.stdout as List<int>;
  const header = 'SQLite format 3\x00';
  if (entry.exitCode != 0 ||
      bytes.length < header.length ||
      String.fromCharCodes(bytes.take(header.length)) != header) {
    throw ArgumentError('library.db in the ZIP is not a database');
  }
  File(to)
    ..createSync(exclusive: true)
    ..writeAsBytesSync(bytes);
}
