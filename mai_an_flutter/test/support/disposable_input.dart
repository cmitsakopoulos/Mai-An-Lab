import 'dart:io';

/// What the environment variable [name] was given: a file or folder inside
/// one of the [disposable] folders (the system's temporary one). Its links
/// are followed, so a link to an original is refused. Those of [disposable]
/// are not: a link in the place of such a folder allows nothing.
String disposableInput(
  Map<String, String> env,
  String name, {
  List<String>? disposable,
}) {
  final given = env[name] ?? '';
  if (!given.startsWith('/')) {
    throw ArgumentError('$name needs the full path of a copy');
  }
  final found = File(given).resolveSymbolicLinksSync();
  final roots = disposable ?? [Directory.systemTemp.resolveSymbolicLinksSync()];
  if (!roots.any((r) => found == r || found.startsWith('$r/'))) {
    throw ArgumentError('$name must be a copy inside ${roots.join(' or ')}');
  }
  return found;
}

/// [path], from [folder] when it is relative, with its links followed.
/// Refused when it leads out of [folder], itself a path without links.
String insideFolder(String folder, String path) {
  final found = File(
    path.startsWith('/') ? path : '$folder/$path',
  ).resolveSymbolicLinksSync();
  if (!found.startsWith('$folder/')) {
    throw ArgumentError('"$path" is not inside $folder');
  }
  return found;
}

/// Refuses a [folder] with a link in it, for code that follows them.
void refuseLinks(String folder) {
  for (final e in Directory(
    folder,
  ).listSync(recursive: true, followLinks: false)) {
    if (e is Link) throw ArgumentError('$folder has a link in it: ${e.path}');
  }
}
