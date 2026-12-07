import 'dart:io';

import 'package:path/path.dart' as p;

import 'os/os.dart';

/// The page's own folder and file chooser (5.0 A5), in place of the Mac's
/// Finder dialogs: it works the same on Linux, and from another device once
/// the page is opened from one (stage B2).
///
/// It lists names and sizes only, never contents, and leaves out hidden
/// files. The page reaches it with the same guard as every other request.

/// What the page may send to the phone from this computer's disk.
const sendableAudio = [
  'flac',
  'mp3',
  'm4a',
  'aac',
  'wav',
  'aif',
  'aiff',
  'ogg',
  'opus',
  'wv',
  'ape',
];

/// At most this many entries are sent; a folder with more says so.
const browseLimit = 2000;

/// [path]'s folders, and its files ending in one of [ext] (lowercase, no
/// dot) when [files] is set, with the places to start from.
///
/// An empty [path] starts at home. A file opens its folder; a path that is
/// not there (an unplugged drive) opens the nearest folder above it that is.
Map<String, Object?> browse(
  String? path, {
  bool files = false,
  List<String> ext = const [],
  HostOs? os,
}) {
  final host = os ?? HostOs.current;
  final home = Platform.environment['HOME'] ?? '/';
  var dir = p.normalize(
    p.absolute(path == null || path.trim().isEmpty ? home : path.trim()),
  );
  if (FileSystemEntity.isFileSync(dir)) dir = p.dirname(dir);
  while (!Directory(dir).existsSync() && p.dirname(dir) != dir) {
    dir = p.dirname(dir);
  }
  final wanted = {for (final e in ext) e.toLowerCase().replaceFirst('.', '')};
  final dirs = <String>[];
  final found = <Map<String, Object?>>[];
  String? error;
  var more = 0;
  try {
    for (final e in Directory(dir).listSync(followLinks: true)) {
      final name = p.basename(e.path);
      if (name.startsWith('.')) continue;
      if (dirs.length + found.length >= browseLimit) {
        more++;
        continue;
      }
      if (e is Directory) {
        dirs.add(name);
      } else if (files && e is File) {
        final x = p.extension(name).toLowerCase().replaceFirst('.', '');
        if (wanted.isNotEmpty && !wanted.contains(x)) continue;
        int? size;
        try {
          size = e.lengthSync();
        } catch (_) {}
        found.add({'name': name, 'size': size});
      }
    }
  } on FileSystemException catch (e) {
    error = e.osError?.errorCode == 1 || e.osError?.errorCode == 13
        ? 'Mai An isn\'t allowed to open this folder.'
        : 'This folder can\'t be read (${e.osError?.message ?? e.message}).';
  }
  int byName(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
  dirs.sort(byName);
  found.sort((a, b) => byName('${a['name']}', '${b['name']}'));
  return {
    'path': dir,
    'parent': p.dirname(dir) == dir ? null : p.dirname(dir),
    'dirs': dirs,
    'files': found,
    'more': more,
    'error': ?error,
    'places': [
      for (final pl in host.places(home)) {'name': pl.name, 'path': pl.path},
    ],
  };
}

/// [path] when it is an absolute path to a folder that is there, else null.
String? existingFolder(Object? path) {
  if (path is! String || path.isEmpty || !p.isAbsolute(path)) return null;
  final d = p.normalize(path);
  return Directory(d).existsSync() ? d : null;
}

/// [path] when it is an absolute path to a file that is there, else null.
String? existingFile(Object? path) {
  if (path is! String || path.isEmpty || !p.isAbsolute(path)) return null;
  final f = p.normalize(path);
  return File(f).existsSync() ? f : null;
}
