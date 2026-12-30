import 'package:sqlite3/sqlite3.dart';

import '../catalogue.dart' show Catalogue;

/// Track numbers that rippers wrote into the titles ("01 Θάλασσες"): no
/// service knows a song by such a name. A number belongs to many real titles
/// too ("93 'til Infinity", "03 Bonnie & Clyde"), so it only counts as a track
/// number where another song of the same artist's album has another one in
/// front, and one of the album's is written with a zero.
final _front = RegExp(r'^\s*(\d{1,2})(?:[\s.)_–—-]+)(?=\p{L})', unicode: true);

/// The titles of the songs that have a track number in front, without it, by
/// song id.
Map<int, String> numberedTitles(Database db) {
  final albums = <String, List<(int, String, String)>>{};
  for (final r in db.select(
    "SELECT id, title, artist, album FROM songs WHERE title GLOB '[0-9]*' "
    "AND COALESCE(TRIM(album), '') != ''",
  )) {
    final title = r['title'] as String;
    final m = _front.firstMatch(title);
    if (m == null) continue;
    final key =
        '${Catalogue.fold(r['artist'] as String?)}\u0000'
        '${Catalogue.fold(r['album'] as String?)}';
    (albums[key] ??= []).add((
      r['id'] as int,
      m[1]!,
      title.substring(m.end).trim(),
    ));
  }
  return {
    for (final songs in albums.values)
      if ({for (final (_, n, _) in songs) int.parse(n)}.length > 1 &&
          songs.any((s) => s.$2.length == 2 && s.$2.startsWith('0')))
        for (final (id, _, title) in songs) id: title,
  };
}
