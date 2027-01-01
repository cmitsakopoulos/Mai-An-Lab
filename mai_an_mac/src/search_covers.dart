import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';

/// [AlbumCovers] for the page's Soulseek results (5.3).
class SearchCovers {
  SearchCovers(
    Catalogue cat, {
    required bool Function() mayAsk,
    required String version,
    PictureSource Function()? source,
  }) : _covers = AlbumCovers(
         own: () => coveredAlbums(cat.db),
         mayAsk: mayAsk,
         source:
             source ??
             (() => DeezerSource(userAgent: 'MaiAnCompanion/$version')),
       );

  final AlbumCovers _covers;

  /// Addresses on the page for [ids], each `artist\nalbum`.
  Future<Map<String, String?>> find(List<String> ids) async {
    final asked = {for (final id in ids) id: _find(id)};
    return {
      for (final MapEntry(key: id, value: found) in asked.entries)
        id: await found,
    };
  }

  Future<String?> _find(String id) async {
    final i = id.indexOf('\n');
    if (i <= 0) return null;
    return switch (await _covers.find(
      id.substring(0, i),
      id.substring(i + 1),
    )) {
      (art: final art?, url: _) => '/api/now/art?key=$art',
      (art: _, url: final url?) =>
        '/api/ext/cover?u=${Uri.encodeQueryComponent(url)}',
      _ => null,
    };
  }

  void close() => _covers.close();
}
