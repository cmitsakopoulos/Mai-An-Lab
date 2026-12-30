import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Songs that came while the drive with the music folder was away (5.3):
/// kept on this computer's own disk, and moved to where they belong once
/// the drive is back.
class WaitingSongs {
  WaitingSongs(
    this.dir, {
    required this.away,
    required this.to,
    required this.landed,
    required this.load,
    required this.save,
    this.log,
  });

  final Directory dir;

  /// Whether the music folder's drive is away now.
  final bool Function() away;

  /// The music folder.
  final String Function() to;

  /// A song is in the music folder at [path]; [uid] says which it is.
  final void Function(String path, String? uid) landed;

  /// The songs waiting (`{path, uid}`, inside [dir]), kept over restarts.
  final List<Object?> Function() load;
  final void Function(List<Object?> all) save;
  final void Function(String line)? log;

  /// Where a song that comes now is saved.
  String get root => away() ? dir.path : to();

  int get length => load().length;

  /// The song saved at [path] is whole. True when it waits here.
  bool add(String path, {String? uid}) {
    if (!p.isWithin(dir.path, path)) return false;
    save([
      ...load(),
      {'path': p.relative(path, from: dir.path), 'uid': ?uid},
    ]);
    return true;
  }

  bool _moving = false;

  /// Moves what waits, once the drive is back; how many songs.
  Future<int> settle() async {
    if (_moving || length == 0 || away()) return 0;
    _moving = true;
    var n = 0;
    try {
      for (final w in load()) {
        final m = w as Map, rel = '${m['path']}';
        final from = File(p.join(dir.path, rel));
        if (from.existsSync()) {
          if (away()) return n;
          final dest = await _move(from, p.join(to(), rel));
          landed(dest, m['uid'] as String?);
          n++;
        }
        // More may have come meanwhile.
        save([
          for (final x in load())
            if ((x as Map)['path'] != rel) x,
        ]);
      }
      if (n > 0) {
        log?.call(
          'The music drive is back: ${n == 1 ? 'one song' : '$n songs'} that '
          'waited here moved to it',
        );
      }
      if (length == 0 && dir.existsSync()) dir.deleteSync(recursive: true);
    } finally {
      _moving = false;
    }
    return n;
  }

  /// Copies [from] to [path] (or a free name beside it), then removes it.
  Future<String> _move(File from, String path) async {
    final ext = p.extension(path), stem = p.withoutExtension(path);
    var dest = File(path);
    for (var i = 2; dest.existsSync(); i++) {
      if (dest.lengthSync() == from.lengthSync() &&
          await _sha(dest) == await _sha(from)) {
        from.deleteSync();
        return dest.path;
      }
      dest = File('$stem ($i)$ext');
    }
    dest.parent.createSync(recursive: true);
    final part = File('${dest.path}.part');
    await from.copy(part.path);
    if (part.lengthSync() != from.lengthSync()) {
      part.deleteSync();
      throw FileSystemException('Copied only in part', dest.path);
    }
    await part.rename(dest.path);
    from.deleteSync();
    return dest.path;
  }

  static Future<Digest> _sha(File f) => sha256.bind(f.openRead()).first;
}
