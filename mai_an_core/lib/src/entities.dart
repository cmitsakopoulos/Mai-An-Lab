import 'package:sqlite3/sqlite3.dart';

import 'py_text.dart';

/// Artists and albums (4.5): the grouping built from the song's own text
/// fields (`artist`, `album_artist`, `album`), which stay the truth: they are
/// what the tags say, what an edit changes and what sync merges field by
/// field. These rows hold what is *about* the artist or the album (a
/// MusicBrainz id, a country, genres, artwork) and give every song its
/// `album_id` and `song_artists`.
///
/// **Ids are derived from folded names**, so two devices that each add
/// "Radiohead" while apart make the same row, not two to merge. An artist
/// name an alias points at never gets a row of its own: it resolves to the
/// artist it stands for.
///
/// A song with no artist or album is linked to the placeholders
/// ([unknownArtist], [unknownAlbum]) the 3.x tables always used, so every
/// song has an album and a main artist.
class Entities {
  Entities(this.db);

  final Database db;

  /// Told when a row is made ('artist' or 'album', with its uid): sync
  /// brings what is known about it from other devices.
  void Function(String kind, String uid)? onCreated;

  /// Told when an alias was made or undone: sync settles which names stand
  /// for which artists (an undone alias may let another one take effect).
  void Function()? onAliasesChanged;

  static const unknownArtist = 'Unknown Artist';
  static const unknownAlbum = 'Unknown Album';

  /// What two names must share to be one artist, or one album title: case
  /// and the amount of white space don't count. Accents and punctuation do
  /// ("Beyoncé" is not "Beyonce", "AC/DC" is not "AC DC"): the names the
  /// 3.x tables told apart stay apart, and folding two artists into one is
  /// the listener's decision (an alias, which can be undone), never a guess.
  static String keyOf(String s) =>
      pyCasefold(s).trim().replaceAll(RegExp(r'\s+'), ' ');

  static String artistUid(String key) => 'a:$key';

  static String albumUid(String artistKey, String titleKey) =>
      'b:$artistKey\u001f$titleKey';

  static String? _clean(Object? v) {
    if (v == null) return null;
    final s = '$v'.trim();
    return s.isEmpty ? null : s;
  }

  // ── Artists ──

  /// The artist [name] stands for: through an alias, else the row of its key,
  /// made if there is none. An empty name is [unknownArtist].
  int artist(String? name) {
    final shown = _clean(name) ?? unknownArtist;
    final key = keyOf(shown);
    final a = db.select(
      'SELECT artist_id FROM artist_aliases WHERE alias_key = ?',
      [key],
    );
    if (a.isNotEmpty) return a.first['artist_id'] as int;
    final r = db.select('SELECT id FROM artists WHERE fold = ?', [key]);
    if (r.isNotEmpty) return r.first['id'] as int;
    db.execute('INSERT INTO artists (uid, name, fold) VALUES (?, ?, ?)', [
      artistUid(key),
      shown,
      key,
    ]);
    final id = db.lastInsertRowId;
    onCreated?.call('artist', artistUid(key));
    return id;
  }

  /// The id of the artist with exactly this name's key (aliases not
  /// followed), or null.
  int? artistByName(String name) {
    final r = db.select('SELECT id FROM artists WHERE fold = ?', [keyOf(name)]);
    return r.isEmpty ? null : r.first['id'] as int;
  }

  // ── Albums ──

  /// The album [title] by artist [artistId], made if there is none. An empty
  /// title is [unknownAlbum]. The first title seen is the one shown.
  int album(int artistId, String? title) {
    final shown = _clean(title) ?? unknownAlbum;
    final key = keyOf(shown);
    final r = db.select(
      'SELECT id FROM albums WHERE artist_id = ? AND fold = ?',
      [artistId, key],
    );
    if (r.isNotEmpty) return r.first['id'] as int;
    final ak =
        db.select('SELECT fold FROM artists WHERE id = ?', [
              artistId,
            ]).first['fold']
            as String;
    db.execute(
      'INSERT INTO albums (uid, artist_id, title, fold) VALUES (?, ?, ?, ?)',
      [albumUid(ak, key), artistId, shown, key],
    );
    final id = db.lastInsertRowId;
    onCreated?.call('album', albumUid(ak, key));
    return id;
  }

  // ── Songs ──

  /// Points song [songId] at its album and main artist, from its text
  /// fields, and refreshes what an album takes from its songs. The album's
  /// artist is the album artist, else the song's artist. Rows this leaves
  /// without a song are removed.
  void link(int songId) {
    final r = db.select(
      'SELECT artist, album_artist, album, album_id FROM songs WHERE id = ?',
      [songId],
    );
    if (r.isEmpty) return;
    final s = r.first;
    final artistText = _clean(s['artist']),
        albumArtistText = _clean(s['album_artist']);
    final albumArtist = artist(albumArtistText ?? artistText);
    final album = this.album(albumArtist, _clean(s['album']));
    final main = artist(artistText ?? albumArtistText);

    final oldAlbum = s['album_id'] as int?;
    final oldMain = db.select(
      "SELECT artist_id FROM song_artists WHERE song_id = ? AND role = 'main' "
      'AND position = 0',
      [songId],
    );
    if (oldAlbum != album) {
      db.execute('UPDATE songs SET album_id = ? WHERE id = ?', [album, songId]);
    }
    if (oldMain.isEmpty) {
      db.execute(
        'INSERT INTO song_artists (song_id, artist_id, role, position) '
        "VALUES (?, ?, 'main', 0)",
        [songId, main],
      );
    } else if (oldMain.first['artist_id'] != main) {
      db.execute(
        'UPDATE song_artists SET artist_id = ? WHERE song_id = ? '
        "AND role = 'main' AND position = 0",
        [main, songId],
      );
    }
    refreshAlbum(album);
    if (oldAlbum != null && oldAlbum != album) {
      refreshAlbum(oldAlbum);
      prune();
    } else if (oldMain.isNotEmpty && oldMain.first['artist_id'] != main) {
      prune();
    }
  }

  /// An album's year and genre are what most of its songs say (the earliest
  /// on a tie), so they are the same on every device without being synced.
  void refreshAlbum(int albumId) {
    String pick(String col) =>
        '(SELECT $col FROM songs WHERE album_id = albums.id AND $col IS NOT NULL '
        'GROUP BY $col ORDER BY COUNT(*) DESC, $col LIMIT 1)';
    db.execute(
      'UPDATE albums SET year = ${pick('year')}, genre = ${pick('genre')} '
      'WHERE id = ?',
      [albumId],
    );
  }

  /// Links every song again: after aliases change, or an upgrade.
  void linkAll() {
    for (final r in db.select('SELECT id FROM songs ORDER BY id')) {
      link(r['id'] as int);
    }
    prune();
  }

  /// Removes albums no song is in, and artists nothing refers to: no song,
  /// no album, no alias, and no facts worth keeping (MusicBrainz id,
  /// country, genres).
  void prune() {
    db.execute(
      'DELETE FROM albums WHERE NOT EXISTS '
      '(SELECT 1 FROM songs s WHERE s.album_id = albums.id)',
    );
    db.execute(
      'DELETE FROM artists WHERE '
      'mbid IS NULL AND country IS NULL AND area IS NULL AND genres IS NULL '
      'AND NOT EXISTS (SELECT 1 FROM song_artists x WHERE x.artist_id = artists.id) '
      'AND NOT EXISTS (SELECT 1 FROM albums a WHERE a.artist_id = artists.id) '
      'AND NOT EXISTS (SELECT 1 FROM artist_aliases l WHERE l.artist_id = artists.id)',
    );
  }

  // ── Aliases ──

  /// [alias] is another name for [canonical]: its songs and albums move to
  /// that artist, and an artist row the alias had stops existing. Returns
  /// the artist it points at.
  int setAlias(String alias, String canonical) {
    final key = keyOf(alias);
    final target = artist(canonical);
    final tk = db.select('SELECT fold FROM artists WHERE id = ?', [target]);
    if (tk.first['fold'] == key) return target; // a name is its own alias
    db.execute(
      'INSERT INTO artist_aliases (alias_key, alias, artist_id, created) '
      'VALUES (?, ?, ?, ?) ON CONFLICT (alias_key) DO UPDATE SET '
      'alias = excluded.alias, artist_id = excluded.artist_id',
      [key, alias.trim(), target, DateTime.now().millisecondsSinceEpoch / 1000],
    );
    _moveArtist(from: artistByName(alias), to: target);
    onAliasesChanged?.call();
    return target;
  }

  /// [alias] is its own artist again: its songs are linked afresh.
  void removeAlias(String alias) {
    db.execute('DELETE FROM artist_aliases WHERE alias_key = ?', [
      keyOf(alias),
    ]);
    linkAll();
    onAliasesChanged?.call();
  }

  /// Everything of artist [from] becomes [to]'s (an alias was made).
  void _moveArtist({required int? from, required int to}) {
    if (from == null || from == to) {
      linkAll();
      return;
    }
    // Albums that would collide with one [to] already has fold into it.
    for (final a in db.select(
      'SELECT id, fold FROM albums WHERE artist_id = ?',
      [from],
    ).toList()) {
      final same = db.select(
        'SELECT id FROM albums WHERE artist_id = ? AND fold = ?',
        [to, a['fold']],
      );
      if (same.isEmpty) {
        // The album takes the id its new artist would give it.
        final toKey =
            db.select('SELECT fold FROM artists WHERE id = ?', [
                  to,
                ]).first['fold']
                as String;
        db.execute('UPDATE albums SET artist_id = ?, uid = ? WHERE id = ?', [
          to,
          albumUid(toKey, a['fold'] as String),
          a['id'],
        ]);
      } else {
        db.execute('UPDATE songs SET album_id = ? WHERE album_id = ?', [
          same.first['id'],
          a['id'],
        ]);
        db.execute('DELETE FROM albums WHERE id = ?', [a['id']]);
      }
    }
    db.execute('UPDATE song_artists SET artist_id = ? WHERE artist_id = ?', [
      to,
      from,
    ]);
    // What was known about the alias's artist stays with its name (and comes
    // back if the alias is undone): facts belong to the artist they were
    // learned about, so every device keeps the same ones.
    // Names that stood for [from] now stand for [to].
    db.execute('UPDATE artist_aliases SET artist_id = ? WHERE artist_id = ?', [
      to,
      from,
    ]);
    db.execute('DELETE FROM artists WHERE id = ?', [from]);
    linkAll();
  }
}
