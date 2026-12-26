import 'dart:collection';

import '../data/library_repository.dart';

/// The library's songs by artist and by album, sorted out in one walk: the
/// Artists and Albums lists ask for them every time a row is drawn.
class LibrarySongs {
  /// [here] are the files at this phone, [grey] the songs it lacks. Each list
  /// that comes out keeps their order.
  factory LibrarySongs(Iterable<Track> here, Iterable<Track> grey) {
    final greyByArtist = _byArtist(grey);
    final hereByArtist = _byArtist(here);
    final greyByAlbum = <int, List<Track>>{};
    for (final t in grey) {
      if (t.albumId case final id?) (greyByAlbum[id] ??= []).add(t);
    }
    return LibrarySongs._(
      _fixed(hereByArtist),
      _fixed(greyByArtist),
      _fixed(greyByAlbum),
      {
        for (final MapEntry(key: id, value: songs) in greyByArtist.entries)
          id: _albums(songs).difference(_albums(hereByArtist[id])).length,
      },
    );
  }

  const LibrarySongs._(
    this._hereOfArtist,
    this._greyOfArtist,
    this._greyOfAlbum,
    this._greyOnlyAlbums,
  );

  final Map<int, List<Track>> _hereOfArtist, _greyOfArtist, _greyOfAlbum;
  final Map<int, int> _greyOnlyAlbums;

  List<Track> hereOfArtist(int id) => _hereOfArtist[id] ?? const [];
  List<Track> greyOfArtist(int id) => _greyOfArtist[id] ?? const [];
  List<Track> greyOfAlbum(int id) => _greyOfAlbum[id] ?? const [];

  /// How many of the artist's albums have songs, but none here.
  int greyOnlyAlbums(int id) => _greyOnlyAlbums[id] ?? 0;

  static Map<int, List<Track>> _byArtist(Iterable<Track> songs) {
    final out = <int, List<Track>>{};
    for (final t in songs) {
      // Someone named twice on a song has it once.
      for (final id in t.artistIds.toSet()) {
        (out[id] ??= []).add(t);
      }
    }
    return out;
  }

  static Set<int> _albums(List<Track>? songs) => {
    for (final t in songs ?? const <Track>[]) ?t.albumId,
  };

  /// Handed out to every asker, so nobody may change them.
  static Map<int, List<Track>> _fixed(Map<int, List<Track>> lists) =>
      lists.map((id, songs) => MapEntry(id, UnmodifiableListView(songs)));
}
