import 'dart:async';

import 'package:sqlite3/sqlite3.dart';

import '../catalogue.dart' show Catalogue;
import 'art.dart';
import 'names.dart';
import 'sources.dart';

/// An album of the library that has a cover: [art] is its hash.
typedef CoveredAlbum = ({String title, String by, String art});

/// Those of [db]; with [small], only covers whose small copy is here.
List<CoveredAlbum> coveredAlbums(Database db, {bool small = false}) => [
  for (final r in db.select(
    'SELECT al.title, al.artwork, ar.name FROM albums al '
    'JOIN artists ar ON ar.id = al.artist_id '
    '${small ? 'JOIN artwork aw ON aw.hash = al.artwork AND aw.thumb IS NOT NULL' : 'WHERE al.artwork IS NOT NULL'}',
  ))
    (
      title: r['title'] as String,
      by: r['name'] as String,
      art: r['artwork'] as String,
    ),
];

/// Where a cover is: the library's picture with the hash [art], or one
/// online at [url].
typedef AlbumCover = ({String? art, String? url});

/// Covers beside Soulseek's results (5.3): the library's own where it has the
/// album, else the album's on Deezer, when missing details may be looked up
/// online. A picture is shown only for the same album by the same artist:
/// none is better than a wrong one. Nothing is kept beyond this run.
class AlbumCovers {
  AlbumCovers({required this.own, required this.mayAsk, required this.source});

  /// The library's albums that have a cover.
  final FutureOr<List<CoveredAlbum>> Function() own;

  /// Whether the user lets details be looked up online.
  final FutureOr<bool> Function() mayAsk;
  final PictureSource Function() source;
  PictureSource? _source;

  static const _keep = 500;
  final _found = <String, Future<AlbumCover?>>{};

  Future<AlbumCover?> find(String artist, String album) async {
    final by = artist.trim(), title = album.trim();
    if (by.isEmpty || title.isEmpty) return null;
    if (_ofLibrary(by, title, await _albums()) case final art?) {
      return (art: art, url: null);
    }
    return await mayAsk() ? _online(by, title) : null;
  }

  static String? _ofLibrary(String artist, String album, List<_Own> albums) {
    final fold = Catalogue.fold(album);
    if (fold.isEmpty) return null;
    String? other;
    for (final a in albums) {
      final same = a.fold == fold;
      // Another edition of it: one name begins with the other.
      if (!same &&
          (other != null ||
              !(a.fold.startsWith('$fold ') ||
                  fold.startsWith('${a.fold} ')))) {
        continue;
      }
      if (!albumAgrees(album, a.of.title) || !artistAgrees(artist, a.of.by)) {
        continue;
      }
      if (same) return a.of.art;
      other = a.of.art;
    }
    return other;
  }

  /// Read again after a minute.
  Future<List<_Own>> _albums() {
    final now = DateTime.now(), at = _readAt;
    if (at != null && now.difference(at).abs() < const Duration(minutes: 1)) {
      return _own;
    }
    _readAt = now;
    return _own = () async {
      try {
        return [
          // Not the row's own `fold`, which keeps the dots and brackets.
          for (final a in await own()) (fold: Catalogue.fold(a.title), of: a),
        ];
      } catch (_) {
        _readAt = null;
        return const <_Own>[];
      }
    }();
  }

  DateTime? _readAt;
  var _own = Future.value(const <_Own>[]);

  Future<AlbumCover?> _online(String artist, String album) {
    final id = '$artist\n$album';
    final had = _found.remove(id);
    if (had != null) return _found[id] = had;
    while (_found.length >= _keep) {
      _found.remove(_found.keys.first);
    }
    return _found[id] = () async {
      try {
        final offers = await (_source ??= source())
            .covers(album, artist)
            .timeout(const Duration(seconds: 12));
        for (final o in offers) {
          if (albumAgrees(album, o.title) && artistAgrees(artist, o.by)) {
            return (art: null, url: smallArtUrl(o.url));
          }
        }
      } catch (_) {
        // Out of reach: another search may ask again.
        _found.remove(id)?.ignore();
      }
      return null;
    }();
  }

  void close() {
    if (_source case final SongSource s) s.close();
  }
}

typedef _Own = ({String fold, CoveredAlbum of});
