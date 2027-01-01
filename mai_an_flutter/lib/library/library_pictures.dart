import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mai_an_core/song_match.dart' show ArtWeb, LibraryArt;
import 'package:path_provider/path_provider.dart';

import '../data/library_repository.dart';
import '../ui/tokens.dart';
import 'song_cover.dart';

/// The covers and artists' pictures the library itself keeps (5.3): small,
/// synced, and so there for songs whose files are elsewhere and without a
/// connection. The screens and the player show files, so they are written
/// next to the covers read from the songs, and cleared away with them.
abstract final class LibraryPictures {
  static LibraryRepository? Function() _repository = () => null;
  static Future<String> Function() _folder = _cache;
  static ArtWeb Function()? _web;
  static Future<bool> Function() _mayFetch = () async => false;

  /// The artists that have a picture (their id → its hash). Lists follow it.
  static final artists = ValueNotifier<Map<int, String>>(const {});

  /// The playlists with a cover the user chose, the same way.
  static final playlists = ValueNotifier<Map<int, String>>(const {});
  static String? _covers;

  static Future<String> _cache() async =>
      '${(await getTemporaryDirectory()).path}/np_art';

  /// [web] fetches whole covers for the player when [mayFetch] says so.
  static void setUp({
    required LibraryRepository? Function() repository,
    Future<String> Function()? folder,
    ArtWeb Function()? web,
    Future<bool> Function()? mayFetch,
  }) {
    _repository = repository;
    _folder = folder ?? _cache;
    _web = web;
    _mayFetch = mayFetch ?? () async => false;
  }

  @visibleForTesting
  static void reset() {
    _repository = () => null;
    _folder = _cache;
    _web = null;
    artists.value = const {};
    playlists.value = const {};
    SongCovers.alone = const {};
    _covers = null;
    _at.clear();
    _known.clear();
  }

  /// Reads which there are now; what shows them asks again when that
  /// changed. Never throws.
  static Future<void> refresh() async {
    final repo = _repository();
    if (repo == null || !repo.writable) return;
    try {
      final now = await repo.libraryArt();
      if (!mapEquals(now.artists, artists.value)) artists.value = now.artists;
      if (!mapEquals(now.playlists, playlists.value)) {
        playlists.value = now.playlists;
      }
      SongCovers.alone = now.alone;
      final before = _covers;
      _covers = now.covers;
      if (before != null && before != now.covers) SongCovers.forget();
    } catch (e) {
      debugPrint('Library pictures: $e');
    }
  }

  /// The library's cover of the row at [path] (a file, or a streamed song).
  static Future<LibraryArt?> coverOf(String path) async {
    final repo = _repository();
    if (repo == null || !repo.writable) return null;
    try {
      return await repo.libraryCover(path);
    } catch (e) {
      debugPrint('Library cover of $path: $e');
      return null;
    }
  }

  // Hashes come from other devices too, and name a file here.
  static final _hash = RegExp(r'^[0-9a-f]{16,64}$');
  static final Map<String, Future<String?>> _at = {};

  /// Where the small copies used since the start are, by hash.
  static final Map<String, String> _known = {};

  /// The file of a small copy that was used before; null when it has to be
  /// asked for with [file].
  static String? known(String? hash) {
    final f = _known[hash];
    // The cache may be cleared out at any time.
    return f != null && File(f).existsSync() ? f : null;
  }

  /// The small copy with this [hash] as a file; null when it isn't here.
  static Future<String?> file(String hash) {
    if (!_hash.hasMatch(hash)) return Future.value();
    if (known(hash) case final f?) return Future.value(f);
    return _at[hash] ??=
        _file('lib_$hash.jpg', () async {
              return await _repository()?.artThumb(hash);
            })
            .then((f) {
              if (f != null) _known[hash] = f;
              return f;
            })
            .whenComplete(() {
              _at.remove(hash); // not returned: whenComplete would wait on it
            });
  }

  /// The whole cover [art] is a small copy of, for the player: null when it
  /// isn't here, and with [fetch] when it can't be fetched now either.
  static Future<String?> whole(LibraryArt art, {required bool fetch}) async {
    final url = art.url, web = _web;
    if (url == null || !_hash.hasMatch(art.hash)) return null;
    return _file('lib_${art.hash}_l.jpg', () async {
      if (!fetch || web == null || !await _mayFetch()) return null;
      final w = web();
      try {
        return await w.large(url);
      } finally {
        w.close();
      }
    });
  }

  /// The small copy of a cover online, for a search result. Kept with the
  /// others, so the next search has it at once.
  static Future<String?> online(String url) {
    final web = _web;
    if (web == null) return Future.value();
    final name = 'web_${md5.convert(utf8.encode(url))}.jpg';
    return _at[name] ??=
        _file(name, () async {
          final w = web();
          try {
            return (await w.small(url))?.bytes;
          } finally {
            w.close();
          }
        }).whenComplete(() {
          _at.remove(name);
        });
  }

  static int _n = 0;

  static Future<String?> _file(
    String name,
    Future<Uint8List?> Function() bytes,
  ) async {
    try {
      final dir = await _folder();
      final f = File('$dir/$name');
      if (await f.exists()) {
        // The oldest go first when the cache is cleared out.
        await f.setLastModified(DateTime.now());
        return f.path;
      }
      final b = await bytes();
      if (b == null) return null;
      await Directory(dir).create(recursive: true);
      final part = File('${f.path}.${_n++}.tmp');
      await part.writeAsBytes(b);
      await part.rename(f.path);
      return f.path;
    } catch (e) {
      debugPrint('Library picture $name: $e');
      return null;
    }
  }
}

/// One of the library's pictures, by its hash: an album's square, an
/// artist's round. A quiet icon while (or when) there is none.
class LibraryPicture extends StatefulWidget {
  const LibraryPicture(
    this.hash, {
    super.key,
    required this.size,
    this.artist = false,
    this.fades = false,
  });

  /// Null for none.
  final String? hash;
  final double size;
  final bool artist;

  /// Fades in over the icon once it is read.
  final bool fades;

  @override
  State<LibraryPicture> createState() => _LibraryPictureState();
}

class _LibraryPictureState extends State<LibraryPicture> {
  // One seen before is there from the first frame.
  late String? _file = LibraryPictures.known(widget.hash);

  @override
  void initState() {
    super.initState();
    if (_file == null) unawaited(_look());
  }

  @override
  void didUpdateWidget(LibraryPicture old) {
    super.didUpdateWidget(old);
    if (old.hash != widget.hash) unawaited(_look());
  }

  Future<void> _look() async {
    final hash = widget.hash;
    final file = hash == null ? null : await LibraryPictures.file(hash);
    if (mounted && hash == widget.hash && file != _file) {
      setState(() => _file = file);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size, file = _file;
    final radius = BorderRadius.circular(
      widget.artist ? size / 2 : Tokens.tileRadius(size),
    );
    final empty = ColoredBox(
      color: context.tones.surfaceElevated,
      child: Icon(
        widget.artist ? CategoryIcons.artist : CategoryIcons.album,
        color: context.tones.dim,
        size: size * .5,
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: radius,
        child: file == null
            ? empty
            : Image.file(
                File(file),
                fit: BoxFit.cover,
                cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                    .round(),
                gaplessPlayback: true,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => empty,
                frameBuilder: !widget.fades
                    ? null
                    : (context, child, frame, atOnce) => atOnce
                          ? child
                          : Stack(
                              fit: StackFit.expand,
                              children: [
                                empty,
                                AnimatedOpacity(
                                  opacity: frame == null ? 0 : 1,
                                  duration:
                                      MediaQuery.disableAnimationsOf(context)
                                      ? Duration.zero
                                      : Tokens.motionSlow,
                                  curve: Tokens.curveIn,
                                  child: child,
                                ),
                              ],
                            ),
              ),
      ),
    );
  }
}
