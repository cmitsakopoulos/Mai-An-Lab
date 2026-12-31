import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';

/// Covers beside Soulseek's results (5.3): the library's own where it has the
/// album, else the album's on Deezer, when missing details may be looked up
/// online. A picture is shown only for the same album by the same artist:
/// none is better than a wrong one. Nothing is kept beyond this run.
class SearchCovers {
  SearchCovers(
    this._cat, {
    required this.mayAsk,
    required String version,
    PictureSource Function()? source,
  }) : _make =
           source ?? (() => DeezerSource(userAgent: 'MaiAnCompanion/$version'));

  final Catalogue _cat;

  /// Whether the user lets details be looked up online.
  final bool Function() mayAsk;
  final PictureSource Function() _make;
  PictureSource? _source;

  static const _keep = 500;
  final _found = <String, Future<String?>>{};

  /// Addresses on the page for [ids], each `artist\nalbum`.
  Future<Map<String, String?>> find(List<String> ids) async {
    final asked = {for (final id in ids) id: _library(id) ?? _online(id)};
    return {
      for (final MapEntry(key: id, value: found) in asked.entries)
        id: await found,
    };
  }

  static (String, String)? _names(String id) {
    final i = id.indexOf('\n');
    if (i <= 0) return null;
    final artist = id.substring(0, i).trim(),
        album = id.substring(i + 1).trim();
    return artist.isEmpty || album.isEmpty ? null : (artist, album);
  }

  Future<String?>? _library(String id) {
    final names = _names(id);
    if (names == null) return null;
    final (artist, album) = names;
    final fold = Catalogue.fold(album);
    if (fold.isEmpty) return null;
    ({String fold, String title, String by, String art})? other;
    for (final a in _albums()) {
      final same = a.fold == fold;
      // Another edition of it: one name begins with the other.
      if (!same &&
          (other != null ||
              !(a.fold.startsWith('$fold ') ||
                  fold.startsWith('${a.fold} ')))) {
        continue;
      }
      if (!albumAgrees(album, a.title) || !artistAgrees(artist, a.by)) continue;
      if (same) return Future.value(_kept(a.art));
      other = a;
    }
    return other == null ? null : Future.value(_kept(other.art));
  }

  static String _kept(String art) => '/api/now/art?key=$art';

  /// The library's albums that have a cover, read again after a minute.
  List<({String fold, String title, String by, String art})> _albums() {
    final now = DateTime.now(), at = _readAt;
    if (at != null && now.difference(at).abs() < const Duration(minutes: 1)) {
      return _own;
    }
    _readAt = now;
    return _own = [
      for (final r in _cat.db.select(
        'SELECT al.title, al.artwork, ar.name FROM albums al '
        'JOIN artists ar ON ar.id = al.artist_id WHERE al.artwork IS NOT NULL',
      ))
        (
          // Not the row's own `fold`, which keeps the dots and brackets.
          fold: Catalogue.fold(r['title'] as String),
          title: r['title'] as String,
          by: r['name'] as String,
          art: r['artwork'] as String,
        ),
    ];
  }

  DateTime? _readAt;
  var _own = const <({String fold, String title, String by, String art})>[];

  Future<String?> _online(String id) {
    final names = _names(id);
    if (names == null || !mayAsk()) return Future.value();
    final had = _found.remove(id);
    if (had != null) return _found[id] = had;
    while (_found.length >= _keep) {
      _found.remove(_found.keys.first);
    }
    final (artist, album) = names;
    return _found[id] = () async {
      try {
        final offers = await (_source ??= _make())
            .covers(album, artist)
            .timeout(const Duration(seconds: 12));
        for (final o in offers) {
          if (albumAgrees(album, o.title) && artistAgrees(artist, o.by)) {
            return '/api/ext/cover?u='
                '${Uri.encodeQueryComponent(smallArtUrl(o.url))}';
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
