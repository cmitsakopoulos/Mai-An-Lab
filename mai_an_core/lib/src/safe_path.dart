import 'package:path/path.dart' as p;

/// Paths that came from somewhere else (another device, the page, a
/// backup) and are about to meet this computer's disk.
///
/// Locations keep POSIX paths (macOS, Linux, the phone), so the checks are
/// POSIX whatever runs them. A received path must never reach outside the
/// folder it names: no `..` part, no NUL, and for a path relative to a
/// folder, not absolute.

final _posix = p.Context(style: p.Style.posix);

/// Whether [path] has a `..` part or a NUL (never valid in a received path).
bool hasUnsafeParts(String path) =>
    path.contains('\u0000') || path.split('/').contains('..');

/// Whether [rel] is a path relative to a folder that stays inside it.
bool isSafeRelPath(String rel) =>
    rel.isNotEmpty && !rel.startsWith('/') && !hasUnsafeParts(rel);

/// The full path of [rel] inside [root], or null when [rel] would reach
/// outside it (`..`, absolute, NUL).
String? safePathAt(String root, String rel) {
  if (!isSafeRelPath(rel) || root.isEmpty) return null;
  final full = root.endsWith('/') ? '$root$rel' : '$root/$rel';
  return isInside(root, full) ? full : null;
}

/// Whether [path] is [folder] itself or inside it, after `.` and `..` are
/// resolved (lexically: a symlink inside [folder] is the user's own).
bool isInside(String folder, String path, {bool orSame = false}) {
  final f = _posix.normalize(folder), x = _posix.normalize(path);
  if (!_posix.isAbsolute(f) || !_posix.isAbsolute(x)) return false;
  return _posix.isWithin(f, x) || (orSame && f == x);
}

/// Whether [name] is one plain file or folder name: not empty, not `.` or
/// `..`, no `/`, no NUL.
bool isPlainName(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.contains('/') &&
    !name.contains('\u0000');
