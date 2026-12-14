import 'dart:convert';
import 'dart:io';

import '../core/text_fold.dart';
import '../data/library_repository.dart';

/// M3U playlists in and out: export writes an extended `.m3u8` (UTF-8,
/// absolute paths, `#EXTINF` with length and "Artist - Title"); import
/// reads `.m3u` / `.m3u8` from other players and matches each entry to a
/// library track by path, then by path relative to the file, then by file
/// name, then by artist and title.

/// iPhone: the folder in the app's Documents, shown in Files as On My
/// iPhone → Mai An → Playlists. iOS has no shared Downloads folder.
const kIosPlaylistsFolder = 'Playlists';

/// Where exports go and imports are looked for: Downloads on the phone.
/// On iPhone, [documentsDir] is the app's Documents and the playlists live
/// in its [kIosPlaylistsFolder].
List<String> m3uFolders({String? libraryFolder, String? documentsDir}) => [
  if (Platform.isAndroid) ...[
    '/storage/emulated/0/Download',
    '/sdcard/Download',
  ] else if (documentsDir != null)
    '$documentsDir${Platform.pathSeparator}$kIosPlaylistsFolder'
  else if (Platform.environment['HOME'] case final home?)
    '$home${Platform.pathSeparator}Downloads',
  ?libraryFolder,
];

/// The first of [m3uFolders] that exists. On iPhone the Playlists folder
/// is made on the first export.
Future<String?> m3uExportFolder({
  String? libraryFolder,
  String? documentsDir,
}) async {
  if (!Platform.isAndroid && documentsDir != null) {
    final d = Directory(
      '$documentsDir${Platform.pathSeparator}$kIosPlaylistsFolder',
    );
    try {
      await d.create(recursive: true);
      return d.path;
    } on FileSystemException {
      // fall through to the others
    }
  }
  for (final d in m3uFolders(
    libraryFolder: libraryFolder,
    documentsDir: documentsDir,
  )) {
    if (await Directory(d).exists()) return d;
  }
  return null;
}

/// The `.m3u` / `.m3u8` files in [m3uFolders] (not recursive), newest first.
Future<List<File>> findM3uFiles({
  String? libraryFolder,
  String? documentsDir,
}) async {
  final seen = <String>{};
  final out = <(File, DateTime)>[];
  for (final d in m3uFolders(
    libraryFolder: libraryFolder,
    documentsDir: documentsDir,
  )) {
    final dir = Directory(d);
    if (!await dir.exists()) continue;
    try {
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        final lower = e.path.toLowerCase();
        if (!lower.endsWith('.m3u') && !lower.endsWith('.m3u8')) continue;
        final real = await e.resolveSymbolicLinks().catchError((_) => e.path);
        if (!seen.add(real)) continue;
        out.add((e, await e.lastModified()));
      }
    } on FileSystemException {
      // unreadable folder: skip it
    }
  }
  out.sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final (f, _) in out) f];
}

class M3uEntry {
  const M3uEntry(this.location, {this.artist, this.title});
  final String location;
  final String? artist;
  final String? title;
}

class M3uFile {
  const M3uFile(this.path, this.name, this.entries);
  final String path;

  /// `#PLAYLIST:` when given, else the file name without its extension.
  final String name;
  final List<M3uEntry> entries;
}

Future<M3uFile> readM3u(String path) async {
  final bytes = await File(path).readAsBytes();
  // .m3u8 is UTF-8; old .m3u files are often Latin-1.
  String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    text = latin1.decode(bytes);
  }
  if (text.startsWith('﻿')) text = text.substring(1);
  return parseM3u(path, text);
}

M3uFile parseM3u(String path, String text) {
  final base = path.split(RegExp(r'[\\/]')).last;
  var name = base.replaceFirst(RegExp(r'\.m3u8?$', caseSensitive: false), '');
  final entries = <M3uEntry>[];
  String? artist;
  String? title;
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#')) {
      if (line.toUpperCase().startsWith('#PLAYLIST:')) {
        final n = line.substring(10).trim();
        if (n.isNotEmpty) name = n;
      } else if (line.toUpperCase().startsWith('#EXTINF:')) {
        final comma = line.indexOf(',');
        final info = comma < 0 ? '' : line.substring(comma + 1).trim();
        final dash = info.indexOf(' - ');
        if (dash > 0) {
          artist = info.substring(0, dash).trim();
          title = info.substring(dash + 3).trim();
        } else {
          artist = null;
          title = info.isEmpty ? null : info;
        }
      }
      continue;
    }
    entries.add(M3uEntry(line, artist: artist, title: title));
    artist = null;
    title = null;
  }
  return M3uFile(path, name, entries);
}

/// The library paths the entries point at, in order and without repeats,
/// and how many entries matched nothing.
(List<String>, int) matchM3u(M3uFile file, List<Track> library) {
  final byPath = {for (final t in library) t.path: t};
  final byName = <String, String?>{};
  final byMeta = <String, String?>{};
  for (final t in library) {
    final n = _fileName(t.path).toLowerCase();
    // A name two tracks share matches neither.
    byName[n] = byName.containsKey(n) ? null : t.path;
    final m = '${fold(t.artist)}\u0000${fold(t.title)}';
    byMeta[m] = byMeta.containsKey(m) ? null : t.path;
  }
  final dir = File(file.path).parent.path;
  final seen = <String>{};
  final out = <String>[];
  var missed = 0;
  for (final e in file.entries) {
    var loc = e.location;
    if (loc.startsWith('file://')) {
      loc = Uri.decodeFull(loc.substring(7));
    }
    loc = loc.replaceAll('\\', '/');
    String? hit;
    if (byPath.containsKey(loc)) hit = loc;
    if (hit == null && !loc.startsWith('/')) {
      final rel = _normalise('$dir/$loc');
      if (byPath.containsKey(rel)) hit = rel;
    }
    hit ??= byName[_fileName(loc).toLowerCase()];
    if (hit == null && e.title != null) {
      hit = byMeta['${fold(e.artist ?? '')}\u0000${fold(e.title!)}'];
    }
    if (hit == null) {
      missed++;
    } else if (seen.add(hit)) {
      out.add(hit);
    }
  }
  return (out, missed);
}

/// Write [tracks] as `<name>.m3u8` in [dir] (a free name: "Mix (2).m3u8"
/// when "Mix.m3u8" exists). Returns the file's path.
Future<String> writeM3u(String dir, String name, List<Track> tracks) async {
  final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_').trim();
  final stem = safe.isEmpty ? 'Playlist' : safe;
  var file = File('$dir${Platform.pathSeparator}$stem.m3u8');
  for (var n = 2; await file.exists(); n++) {
    file = File('$dir${Platform.pathSeparator}$stem ($n).m3u8');
  }
  final b = StringBuffer('#EXTM3U\n#PLAYLIST:$name\n');
  for (final t in tracks) {
    final artist = t.artist == 'Unknown' ? '' : t.artist;
    b.write('#EXTINF:${t.duration.round()},');
    b.write(artist.isEmpty ? t.title : '$artist - ${t.title}');
    b.write('\n${t.path}\n');
  }
  await file.writeAsString(b.toString(), flush: true);
  return file.path;
}

String _fileName(String path) => path.split('/').last;

/// `a/b/../c` → `a/c`, dropping `.` segments.
String _normalise(String path) {
  final out = <String>[];
  for (final part in path.split('/')) {
    if (part == '..') {
      if (out.isNotEmpty) out.removeLast();
    } else if (part != '.' && (part.isNotEmpty || out.isEmpty)) {
      out.add(part);
    }
  }
  return out.join('/');
}
