import 'dart:convert';
import 'dart:io';

import 'disposable_input.dart';

export 'disposable_input.dart' show insideFolder, refuseLinks;

/// `1` asks for the comparisons with Flet on a real library.
const kRealFixtures = 'MAIAN_REAL_FIXTURES';

/// The full path of the folder tool/prepare_flet_reference.py filled.
const kFletReference = 'MAIAN_FLET_REFERENCE';

const kNoFletFixtures =
    'manual: needs $kRealFixtures=1 and $kFletReference (see README)';

/// What these comparisons were given, or null when nobody asked for them.
/// Nothing looks for data: without the opt-in the disk isn't touched, and
/// with it only the paths named in the environment are used.
FletFixtures? fletFixtures({
  Map<String, String>? env,
  List<String>? disposable,
}) {
  env ??= Platform.environment;
  if (env[kRealFixtures] != '1') return null;
  return FletFixtures._(env, disposable);
}

/// Starts Flet's server, or its stand-in, with nothing personal: a new home,
/// settings file and temporary folder inside [scratch], and of the caller's
/// environment only `PATH` and the language. This keeps Flet's own code away
/// from the caller's settings. It doesn't confine [executable].
Future<Process> startPrivately(
  String executable,
  List<String> arguments, {
  required String scratch,
  Map<String, String>? env,
}) {
  env ??= Platform.environment;
  final own = Directory(scratch).createTempSync('private_').path;
  final home = (Directory('$own/home')..createSync()).path;
  final temp = (Directory('$own/tmp')..createSync()).path;
  return Process.start(
    executable,
    arguments,
    includeParentEnvironment: false,
    environment: {
      for (final name in ['PATH', 'LANG', 'LC_ALL', 'LC_CTYPE'])
        name: ?env[name],
      'HOME': home,
      'TMPDIR': temp,
      'STREAMRIP_CONFIG_PATH': '$home/streamrip.toml',
    },
  );
}

final class FletFixtures {
  FletFixtures._(this._env, this._disposable);

  final Map<String, String> _env;
  final List<String>? _disposable;

  /// The prepared folder: in the system's temporary folder, or where the
  /// preparer puts its copies.
  late final String _folder = disposableInput(
    _env,
    kFletReference,
    disposable:
        _disposable ??
        [
          Directory.systemTemp.resolveSymbolicLinksSync(),
          '${Directory.current.resolveSymbolicLinksSync()}'
              '/.dart_tool/flet_reference',
        ],
  );

  late final _manifest =
      jsonDecode(File(inside('current.json')).readAsStringSync())
          as Map<String, dynamic>;

  /// A prepared file or folder: `goldens`, `source`, `scan`, `dsp`, `server`.
  String path(String key) => inside(_manifest[key] as String);

  /// A path an export names, refused when it leads out of the folder.
  String inside(String path) => insideFolder(_folder, path);

  /// The Python that made the exports, as the manifest names it: not checked,
  /// and the only path that may be outside the folder.
  String get python => _manifest['python'] as String;

  /// An export of Flet's, or the single file named by the environment
  /// variable [override]: a copy in the system's temporary folder.
  File golden(String name, {String? override}) =>
      override != null && _env.containsKey(override)
      ? File(disposableInput(_env, override, disposable: _disposable))
      : File(insideFolder(path('goldens'), name));
}
