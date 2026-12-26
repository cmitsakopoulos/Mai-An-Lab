import 'dart:io';

import 'package:flutter/material.dart';

import '../data/library_repository.dart';
import '../ui/tokens.dart';
import 'library_pictures.dart';
import 'song_cover.dart';

/// A playlist's cover: the one the user chose, else the art of up to four of its albums in a 2×2 grid
/// (one album fills it), or the playlist icon on its colour when none has
/// art. Art comes from the native resolver the player uses (embedded art,
/// then the folder's cover file), cached per album.
class PlaylistCover extends StatelessWidget {
  const PlaylistCover({
    super.key,
    required this.tracks,
    required this.accent,
    required this.size,
    this.icon = CategoryIcons.playlist,
    this.id,
  });

  /// The playlist, whose chosen cover comes before all of this.
  final int? id;

  final List<Track> tracks;
  final Color accent;
  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: LibraryPictures.playlists,
    builder: (context, chosen, _) => switch (chosen[id]) {
      final hash? => LibraryPicture(hash, size: size),
      null => _songs(context),
    },
  );

  Widget _songs(BuildContext context) {
    final radius = BorderRadius.circular(Tokens.tileRadius(size));
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: context.tones.edge),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: FutureBuilder<List<String>>(
          // Same list, same future: rebuilds don't refetch.
          future: _artFor(tracks),
          initialData: _cachedFor(tracks),
          builder: (context, snap) {
            final art = snap.data ?? const <String>[];
            if (art.isEmpty) return _placeholder();
            if (art.length < 4) return _image(art.first);
            return GridView.count(
              crossAxisCount: 2,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              children: [for (final a in art.take(4)) _image(a)],
            );
          },
        ),
      ),
    );
  }

  Widget _placeholder() => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          accent.withValues(alpha: 0.32),
          accent.withValues(alpha: 0.10),
        ],
      ),
    ),
    child: Center(
      child: Icon(icon, color: accent, size: size * 0.3),
    ),
  );

  Widget _image(String path) => Image.file(
    File(path),
    fit: BoxFit.cover,
    width: size,
    height: size,
    cacheWidth: (size * 2.5).round(),
    gaplessPlayback: true,
    errorBuilder: (_, _, _) => _placeholder(),
  );
}

// ── the art cache ─────────────────────────────────────────────────────────

/// Forgets every resolved cover, after artwork changed on disk (the Mac's
/// tag editor, 4.2.0); the next look resolves them again.
void forgetCoverArt() => SongCovers.forget();
final Expando<Future<List<String>>> _futures = Expando();

String _key(Track t) => SongCovers.keyOf(t.path, t.artist, t.album);

List<String>? _cachedFor(List<Track> tracks) {
  final out = <String>[];
  for (final t in tracks) {
    if (out.length >= 4) break;
    final k = _key(t);
    if (!SongCovers.knows(k)) return null;
    if (SongCovers.known(k) case final a?) out.add(a);
  }
  return out;
}

Future<List<String>> _artFor(List<Track> tracks) =>
    _futures[tracks] ??= () async {
      final out = <String>[];
      for (final t in tracks) {
        if (await coverFileFor(t) case final a?) out.add(a);
        if (out.length >= 4) break;
      }
      return out;
    }();

/// The cover file for [t] (embedded art, then the folder's cover file), as
/// the player and the playlist covers resolve it; cached per album. The Mac's
/// covers (`art.covers`) use it too.
Future<String?> coverFileFor(Track t) => SongCovers.find(_key(t), t.path);
