// `maian` for tests that start it as a program: the real cli/maian.dart, with
// its logins and household key in files under --home (what a developer build
// does) and never in the Mac's login Keychain. Kept beside cli/, so what the
// Companion finds next to its script stays the same.
import 'dart:io';

import 'package:mai_an_core/provider_credentials.dart';

import '../cli/maian.dart' as maian;
import '../src/download_credentials.dart';

/// Answers that this is a developer build, and that each name was already
/// looked for in the Keychain ([KeychainToFiles] then never does). Both marks
/// are /dev/null: always there, and nothing is lost if one is ever written to
/// or deleted.
final class NoKeychain extends IOOverrides {
  @override
  File createFile(String path) => super.createFile(
    path.endsWith('/dev-build') || path.endsWith('.from-keychain')
        ? '/dev/null'
        : path,
  );

  /// Whether production still asks for those two marks by these names. That
  /// it then picks the files is checked in without_keychain_test.dart.
  static bool get works {
    final files = OwnerCredentialFiles(Directory('/nonexistent'));
    return isDevBuild() &&
        [householdKeyName, ...providerCredentialKeys.keys].every(files.copied);
  }
}

Future<void> main(List<String> args) async {
  IOOverrides.global = NoKeychain();
  if (!NoKeychain.works) {
    stderr.writeln('Not started: it would use the login Keychain.');
    exit(70);
  }
  await maian.main(args);
}
