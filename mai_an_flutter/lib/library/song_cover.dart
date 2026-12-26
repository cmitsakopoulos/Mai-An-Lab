import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/song_match.dart' show kArtChosen;
import 'package:maian_native/maian_native.dart';

import '../player/queue_entry.dart';
import '../ui/tokens.dart';
import 'library_pictures.dart';
import 'track_menu.dart' show sidecarCover;

/// Finds the cover files of songs, whether or not they are playing: one the
/// user chose, then embedded art and the folder's cover file, as the player
/// does, then the small one the library keeps (a streamed song has only
/// that). Kept per album.
abstract final class SongCovers {
  static final Map<String, String?> _found = {};
  static final Map<String, Future<String?>> _pending = {};

  /// Goes up when covers changed on disk and must be looked up again.
  static final changed = ValueNotifier(0);

  /// Looks a cover up in place of the phone's own resolver.
  @visibleForTesting
  static Future<String?> Function(String path)? resolver;

  /// The songs (their paths) with a cover that isn't their album's.
  static Set<String> alone = const {};

  static String keyOf(String path, String artist, String album) =>
      alone.contains(path) ||
          const {'', 'Unknown', 'Unknown Album', 'Flet Music'}.contains(album)
      ? path
      : '$artist\u0000$album';

  static bool knows(String key) => _found.containsKey(key);
  static String? known(String key) => _found[key];

  static void forget() {
    _found.clear();
    changed.value++;
  }

  static Future<String?> find(String key, String path) {
    if (_found.containsKey(key)) return Future.value(_found[key]);
    return _pending[key] ??= () async {
      final out = await _resolve(key, path);
      if (_found.length > 2000) _found.clear();
      _found[key] = out;
      _pending.remove(key);
      return out;
    }();
  }

  static Future<String?> _resolve(String key, String path) async {
    if (resolver case final find?) return find(path);
    final kept = await LibraryPictures.coverOf(path);
    final own = kept?.origin == kArtChosen ? null : await _ownCover(key, path);
    if (own != null || kept == null) return own;
    return LibraryPictures.file(kept.hash);
  }

  /// The file's own cover, or its folder's.
  static Future<String?> _ownCover(String key, String path) async {
    // A stream has no file to look in.
    if (!path.startsWith('/')) return null;
    try {
      final sidecar = await sidecarCover(path);
      final out = await MaianNative.resolveArtwork(
        path: path,
        sidecar: sidecar,
        key: key,
      ).timeout(const Duration(seconds: 8));
      return out ?? sidecar;
    } catch (_) {
      // No native side (tests, desktop): the folder's cover file, if any.
      try {
        return await sidecarCover(path);
      } catch (_) {
        return null;
      }
    }
  }

  // ── rows on screen ───────────────────────────────────────────────────────

  /// Reading a file's tags takes a while, and the playing song's own cover
  /// waits in the same line. So rows ask two at a time.
  static const _atOnce = 2;
  static int _running = 0;
  static final List<_Ask> _waiting = [];

  @visibleForTesting
  static void reset() {
    _found.clear();
    _pending.clear();
    _waiting.clear();
    _running = 0;
  }

  static void _ask(_Ask ask) {
    _waiting.add(ask);
    _pump();
  }

  static void _pump() {
    while (_running < _atOnce && _waiting.isNotEmpty) {
      // The latest first: after a fast scroll that is what is on screen.
      final ask = _waiting.removeLast();
      _running++;
      find(ask.key, ask.path).then(ask.done).whenComplete(() {
        _running--;
        _pump();
      });
    }
  }
}

class _Ask {
  _Ask(this.key, this.path, this.done);
  final String key, path;
  final void Function(String? file) done;
}

/// A song's cover in a list. It asks for it only while it is on screen, is
/// decoded at the size shown, and shows a quiet note until (or unless) there
/// is one.
class SongCover extends StatefulWidget {
  const SongCover({
    super.key,
    required this.path,
    required this.artist,
    required this.album,
    required this.size,
    this.radius,
  });

  SongCover.of(QueueEntry row, {super.key, required this.size, this.radius})
    : path = row.path,
      artist = row.artist,
      album = row.album;

  final String path, artist, album;
  final double size;
  final double? radius;

  /// Rows and the stops of the road decode their covers once, at one size: a
  /// cover going from one to the other is there at once.
  static const _shared = 52.0;

  @override
  State<SongCover> createState() => _SongCoverState();
}

class _SongCoverState extends State<SongCover> {
  String? _file;
  int _answers = 0;
  _Ask? _asked;

  @override
  void initState() {
    super.initState();
    SongCovers.changed.addListener(_again);
    _look();
  }

  @override
  void didUpdateWidget(SongCover old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path ||
        old.artist != widget.artist ||
        old.album != widget.album) {
      _look();
    }
  }

  @override
  void dispose() {
    SongCovers.changed.removeListener(_again);
    SongCovers._waiting.remove(_asked);
    super.dispose();
  }

  void _again() => setState(() {
    // What is shown stays until the answer is there.
    final shown = _file;
    _look();
    if (_asked != null) _file = shown;
  });

  void _look() {
    SongCovers._waiting.remove(_asked);
    _asked = null;
    final key = SongCovers.keyOf(widget.path, widget.artist, widget.album);
    _file = SongCovers.known(key);
    if (SongCovers.knows(key)) return;
    late final _Ask ask;
    ask = _Ask(key, widget.path, (file) {
      if (!mounted || _asked != ask || (file == null && _file == null)) return;
      setState(() {
        // Also when the name is the same: the picture in it may not be.
        _file = file;
        _answers++;
      });
    });
    _asked = ask;
    SongCovers._ask(ask);
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size, file = _file;
    final radius = BorderRadius.circular(
      widget.radius ?? Tokens.tileRadius(size),
    );
    final empty = DecoratedBox(
      decoration: BoxDecoration(
        color: context.tones.surfaceElevated,
        borderRadius: radius,
      ),
      child: Center(
        child: Icon(
          Icons.music_note_rounded,
          color: context.tones.dim,
          size: size * .46,
        ),
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: file == null
          ? empty
          : ClipRRect(
              borderRadius: radius,
              child: Image.file(
                key: ValueKey(_answers),
                File(file),
                fit: BoxFit.cover,
                cacheWidth:
                    ((size > 40 && size < SongCover._shared
                                ? SongCover._shared
                                : size) *
                            MediaQuery.devicePixelRatioOf(context))
                        .round(),
                gaplessPlayback: true,
                excludeFromSemantics: true,
                frameBuilder: (_, child, frame, now) =>
                    now || frame != null ? child : empty,
                errorBuilder: (_, _, _) => empty,
              ),
            ),
    );
  }
}
