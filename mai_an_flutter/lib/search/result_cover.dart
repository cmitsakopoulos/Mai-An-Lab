import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/song_match.dart' show AlbumCovers;

import '../library/library_pictures.dart';
import '../ui/tokens.dart';

/// Covers beside Soulseek's results (5.3), as files: the library's own, else
/// one online while missing details may be looked up ([AlbumCovers]).
abstract final class ResultCovers {
  static AlbumCovers? _covers;
  static final _files = <String, String>{};

  static void setUp(AlbumCovers covers) => _covers = covers;

  @visibleForTesting
  static void reset() {
    _covers = null;
    _files.clear();
    _waiting.clear();
    _running = 0;
  }

  /// One that was shown before. The cache may be cleared out at any time.
  static String? known(String artist, String album) {
    final f = _files['$artist\n$album'];
    return f != null && File(f).existsSync() ? f : null;
  }

  // Only rows on screen ask, three at a time and the latest first: after a
  // fast scroll that is what is on screen.
  static const _atOnce = 3;
  static int _running = 0;
  static final _waiting = <_Ask>[];

  static void _ask(_Ask ask) {
    if (_covers == null) return;
    _waiting.add(ask);
    _pump();
  }

  static void _pump() {
    while (_running < _atOnce && _waiting.isNotEmpty) {
      final ask = _waiting.removeLast();
      _running++;
      _find(ask).then(ask.done).whenComplete(() {
        if (_running > 0) _running--;
        _pump();
      });
    }
  }

  static Future<String?> _find(_Ask ask) async {
    final id = '${ask.artist}\n${ask.album}';
    try {
      final file = switch (await _covers?.find(ask.artist, ask.album)) {
        (art: final art?, url: _) => await LibraryPictures.file(art),
        (art: _, url: final url?) => await LibraryPictures.online(url),
        _ => null,
      };
      if (file == null) return null;
      if (_files.length >= 500) _files.remove(_files.keys.first);
      return _files[id] = file;
    } catch (e) {
      debugPrint('Cover of a result: $e');
      return null;
    }
  }
}

class _Ask {
  _Ask(this.artist, this.album, this.done);
  final String artist, album;
  final void Function(String? file) done;
}

/// The cover of the album a result is from, or a quiet icon. [owned] puts the
/// library's tick on its corner.
class ResultCover extends StatefulWidget {
  const ResultCover({
    super.key,
    required this.artist,
    required this.album,
    required this.icon,
    this.owned = false,
  });

  final String artist, album;
  final IconData icon;
  final bool owned;

  static const size = 48.0;

  @override
  State<ResultCover> createState() => _ResultCoverState();
}

class _ResultCoverState extends State<ResultCover> {
  String? _file;
  _Ask? _asked;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void didUpdateWidget(ResultCover old) {
    super.didUpdateWidget(old);
    if (old.artist != widget.artist || old.album != widget.album) _look();
  }

  @override
  void dispose() {
    ResultCovers._waiting.remove(_asked);
    super.dispose();
  }

  void _look() {
    ResultCovers._waiting.remove(_asked);
    _asked = null;
    final artist = widget.artist, album = widget.album;
    _file = ResultCovers.known(artist, album);
    if (_file != null || artist.isEmpty || album.isEmpty) return;
    late final _Ask ask;
    ask = _Ask(artist, album, (file) {
      if (!mounted || _asked != ask || file == null) return;
      setState(() => _file = file);
    });
    _asked = ask;
    ResultCovers._ask(ask);
  }

  @override
  Widget build(BuildContext context) {
    const size = ResultCover.size;
    final file = _file;
    final still = MediaQuery.disableAnimationsOf(context);
    final cover = ClipRRect(
      borderRadius: BorderRadius.circular(Tokens.tileRadius(size)),
      child: ColoredBox(
        color: context.tones.surfaceElevated,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Icon(widget.icon, color: context.tones.dim, size: size * .44),
            if (file != null)
              Image.file(
                File(file),
                key: ValueKey(file),
                fit: BoxFit.cover,
                cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                    .round(),
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
                frameBuilder: (_, child, frame, atOnce) => atOnce || still
                    ? child
                    : AnimatedOpacity(
                        opacity: frame == null ? 0 : 1,
                        duration: Tokens.motionBase,
                        curve: Curves.easeOut,
                        child: child,
                      ),
              ),
          ],
        ),
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: !widget.owned
          ? cover
          : Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                cover,
                Positioned(
                  right: -4,
                  bottom: -4,
                  child: Tooltip(
                    message: 'In your library',
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: context.success,
                        shape: BoxShape.circle,
                        border: Border.all(color: context.tones.bg, width: 2),
                      ),
                      child: Icon(
                        Icons.check_rounded,
                        size: 11,
                        color: context.tones.bg,
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
