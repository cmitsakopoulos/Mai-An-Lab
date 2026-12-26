import 'package:sqlite3/sqlite3.dart';

import 'credits.dart';
import 'py_text.dart';

/// Artists and albums (4.5): the grouping built from the song's own text
/// fields (`artist`, `album_artist`, `album`), which stay the truth: they are
/// what the tags say, what an edit changes and what sync merges field by
/// field. These rows hold what is *about* the artist or the album (a
/// MusicBrainz id, a country, genres, artwork) and give every song its
/// `album_id` and `song_artists`: everyone it is by, and its guests
/// (credits.dart reads the names).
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
    final r = db.select('SELECT id, name FROM artists WHERE fold = ?', [key]);
    if (r.isNotEmpty) {
      final id = r.first['id'] as int;
      // Made by sync, which only knows the key.
      if (r.first['name'] == key && shown != key) {
        db.execute('UPDATE artists SET name = ? WHERE id = ?', [shown, id]);
      }
      return id;
    }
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

  /// Points song [songId] at its album and at everyone it is by, from its text
  /// fields, and refreshes what an album takes from its songs. The album's
  /// artist is the album artist as it is written, else the song's. Rows this
  /// leaves without a song are removed.
  void link(int songId) {
    final came = <String>{};
    var left = _relink(songId, came);
    // Joint names that could not be told apart may be now that one of the
    // acts in them is here.
    for (final act in came) {
      for (final r in db.select(
        'SELECT fold FROM artists WHERE parts IS NULL AND fold != ? '
        'AND instr(fold, ?) > 0',
        [act, act],
      )) {
        final name = r['fold'] as String;
        if (isJoint(name)) left = _relinkNamed(name) || left;
      }
    }
    if (left) prune();
  }

  /// [link] without the clearing up. Whether something may be left over.
  /// [came] gets the names (folded) this is the first song by.
  bool _relink(int songId, [Set<String>? came]) {
    final r = db.select(
      'SELECT title, artist, album_artist, album, album_id, alone FROM songs '
      'WHERE id = ?',
      [songId],
    );
    if (r.isEmpty) return false;
    final s = r.first;
    final artistText = _clean(s['artist']),
        albumArtistText = _clean(s['album_artist']);
    final albumArtist = artist(albumArtistText ?? artistText);
    final album = this.album(albumArtist, _clean(s['album']));
    final by = _creditsOf(
      creditNames(
        artistText ?? albumArtistText,
        _clean(s['title']),
        s['alone'] == null ? albumArtistText : null,
      ),
    );

    final oldAlbum = s['album_id'] as int?;
    if (oldAlbum != album) {
      db.execute('UPDATE songs SET album_id = ? WHERE id = ?', [album, songId]);
    }
    final was = {
      for (final x in db.select(
        'SELECT artist_id, role, position FROM song_artists '
        "WHERE song_id = ? AND role IN ('main', 'featured')",
        [songId],
      ))
        (x['role'], x['position']): x['artist_id'],
    };
    var left = false;
    for (final MapEntry(key: (role, position), value: id) in was.entries) {
      if (by[(role, position)] == id) continue;
      left = true;
      db.execute(
        'DELETE FROM song_artists WHERE song_id = ? AND role = ? '
        'AND position = ?',
        [songId, role, position],
      );
    }
    for (final MapEntry(key: (role, position), value: id) in by.entries) {
      if (was[(role, position)] == id) continue;
      if (came != null && role == 'main') {
        final first = db.select(
          'SELECT fold FROM artists WHERE id = ? AND NOT EXISTS (SELECT 1 '
          "FROM song_artists WHERE artist_id = ? AND role = 'main')",
          [id, id],
        );
        if (first.isNotEmpty) came.add(first.first['fold'] as String);
      }
      db.execute(
        'INSERT INTO song_artists (song_id, artist_id, role, position) '
        'VALUES (?, ?, ?, ?)',
        [songId, id, role, position],
      );
    }
    refreshAlbum(album);
    if (oldAlbum != null && oldAlbum != album) {
      refreshAlbum(oldAlbum);
      left = true;
    }
    return left;
  }

  /// Whom a song is by and its guests, as its texts say. Files often name
  /// only the first act and leave the rest to the [album]'s artist ("Ann", on
  /// an album by "Ann, Bo"): then those are on it too, unless somebody said
  /// the song is not theirs (`alone`).
  ({List<String> by, List<String> guests}) creditNames(
    String? by,
    String? title, [
    String? album,
  ]) {
    final c = readCredit(by ?? unknownArtist, title ?? '');
    final main = namesIn(c.by);
    final guests = [for (final g in c.guests) ...namesIn(g)];
    if (main.length == 1 && album != null) {
      final own = keyOf(main.single);
      bool same(String n) => keyOf(canonicalOf(n)) == own;
      final all = namesIn(readCredit(album, '').by, also: same);
      if (all.length > 1 && all.any(same)) {
        final named = {
          for (final g in guests) nfkdCasefoldStrip(canonicalOf(g)),
        };
        main.addAll(
          all.where((n) => !named.contains(nfkdCasefoldStrip(canonicalOf(n)))),
        );
      }
    }
    return (by: main, guests: guests);
  }

  /// Those of [c] by role and place: each once.
  Map<(Object?, Object?), int> _creditsOf(
    ({List<String> by, List<String> guests}) c,
  ) {
    final seen = <int>{}, out = <(Object?, Object?), int>{};
    for (final (role, names) in [('main', c.by), ('featured', c.guests)]) {
      var at = 0;
      for (final n in names) {
        final id = artist(n);
        if (seen.add(id)) out[(role, at++)] = id;
      }
    }
    return out;
  }

  /// Whom every song is by, and its guests, by the song's id; of one [song]
  /// if given.
  Map<int, ({List<String> by, List<String> guests})> credits({int? song}) {
    final out = <int, ({List<String> by, List<String> guests})>{};
    for (final r in db.select(
      'SELECT x.song_id, x.role, a.name FROM song_artists x '
      "JOIN artists a ON a.id = x.artist_id WHERE x.role IN ('main', 'featured') "
      '${song == null ? '' : 'AND x.song_id = ? '}'
      'ORDER BY x.song_id, x.position',
      [?song],
    )) {
      final c = out[r['song_id'] as int] ??= (by: [], guests: []);
      (r['role'] == 'main' ? c.by : c.guests).add(r['name'] as String);
    }
    return out;
  }

  // ── Joint names ──

  /// The acts [name] stands for: itself, unless it comes apart
  /// ([NameParts]; until that is known, [guessParts]). [also] says of further
  /// names that they are one act.
  List<String> namesIn(String name, {bool Function(String act)? also}) {
    final n = canonicalOf(name);
    if (!isJoint(n)) return [n];
    return [
      ...partsOfName(n)?.names ??
          guessParts(n, (a) => (also?.call(a) ?? false) || _isKnown(a)) ??
          [n],
    ];
  }

  /// What the artist called [name] is really called, where that is an alias of
  /// theirs ("Ann/Bo" may be one of the joint "Ann & Bo"); else [name].
  String canonicalOf(String name) =>
      db.select(
            'SELECT a.name FROM artist_aliases l '
            'JOIN artists a ON a.id = l.artist_id WHERE l.alias_key = ?',
            [keyOf(name)],
          ).firstOrNull?['name']
          as String? ??
      name;

  /// Whether the library has [act] on its own: songs of theirs. A joint name
  /// with songs is only an act once that is known.
  bool _isKnown(String act) {
    if (isJoint(act)) return partsOfName(act)?.names.length == 1;
    final key = keyOf(act);
    return db.select(
      'SELECT 1 FROM artists a JOIN song_artists x ON x.artist_id = a.id '
      "AND x.role = 'main' WHERE a.fold = ? OR a.id = (SELECT artist_id "
      'FROM artist_aliases WHERE alias_key = ?) LIMIT 1',
      [key, key],
    ).isNotEmpty;
  }

  /// What is known of joint [name], or null while it is only guessed.
  NameParts? partsOfName(String name) => NameParts.read(
    db.select('SELECT parts FROM artists WHERE fold = ?', [
      keyOf(name),
    ]).firstOrNull?['parts'],
  );

  /// Joint [name] is [parts] from now on: one act when that is itself alone.
  /// What was [found] never replaces a person's word. False when nothing
  /// changed.
  bool setParts(String name, List<String> parts, {bool found = false}) {
    final names = [for (final p in parts) ?_clean(p)];
    final was = partsOfName(name);
    if (names.isEmpty || found && was != null && !was.found) return false;
    final json = NameParts(names, found: found).write();
    if (was?.write() == json) return false;
    final key = keyOf(name);
    if (artistByName(name) == null) {
      db.execute('INSERT INTO artists (uid, name, fold) VALUES (?, ?, ?)', [
        artistUid(key),
        name.trim(),
        key,
      ]);
      onCreated?.call('artist', artistUid(key));
    }
    db.execute('UPDATE artists SET parts = ? WHERE fold = ?', [json, key]);
    relinkNamed(key);
    return true;
  }

  /// Links the songs again whose artist or guests are written as [key]
  /// (folded): what is known of that name changed.
  void relinkNamed(String key) {
    if (_relinkNamed(key)) prune();
  }

  bool _relinkNamed(String key) {
    var left = false;
    for (final r
        in db
            .select('SELECT id, title, artist, album_artist FROM songs')
            .toList()) {
      final c = readCredit('${r['artist'] ?? ''}', '${r['title'] ?? ''}');
      if (![
        c.by,
        ...c.guests,
        if (r['album_artist'] case final String a) readCredit(a, '').by,
      ].any((n) => isJoint(n) && keyOf(canonicalOf(n)) == key)) {
        continue;
      }
      left = _relink(r['id'] as int) || left;
    }
    return left;
  }

  /// The artists of song [songId] are called as it writes them ("ann" →
  /// "Ann"), where no song writes the name as it was shown until now.
  void showAsWritten(int songId) {
    final s = db.select(
      'SELECT title, artist, album_artist FROM songs WHERE id = ?',
      [songId],
    ).firstOrNull;
    if (s == null) return;
    final names = creditNames(_clean(s['artist']), _clean(s['title']));
    for (final n in {
      ...names.by,
      ...names.guests,
      ?_clean(s['album_artist']),
    }) {
      final a = db.select(
        'SELECT id, name FROM artists WHERE fold = ? AND name != ? '
        'COLLATE BINARY',
        [keyOf(n), n],
      ).firstOrNull;
      if (a == null ||
          db.select(
            'SELECT 1 FROM songs WHERE instr(artist, ?1) > 0 '
            'OR instr(album_artist, ?1) > 0 OR instr(title, ?1) > 0 LIMIT 1',
            [a['name']],
          ).isNotEmpty) {
        continue;
      }
      db.execute('UPDATE artists SET name = ? WHERE id = ?', [n, a['id']]);
    }
  }

  /// An album's year, genre and the way its title is written are what most of
  /// its songs say (the earliest on a tie), so they are the same on every
  /// device without being synced.
  void refreshAlbum(int albumId) {
    String pick(String col) =>
        '(SELECT $col FROM songs WHERE album_id = albums.id AND $col IS NOT NULL '
        'GROUP BY $col ORDER BY COUNT(*) DESC, $col LIMIT 1)';
    final title = pick('album');
    db.execute(
      'UPDATE albums SET title = trim($title) WHERE id = ? '
      'AND title != trim($title) COLLATE BINARY',
      [albumId],
    );
    db.execute(
      'UPDATE albums SET year = ${pick('year')}, genre = ${pick('genre')} '
      'WHERE id = ?',
      [albumId],
    );
  }

  /// Links every song again: after aliases change, or an upgrade.
  void linkAll() {
    final ids = [
      for (final r in db.select('SELECT id FROM songs ORDER BY id'))
        r['id'] as int,
    ];
    ids.forEach(_relink);
    // Joint names are guessed by who else is there, which is known only now.
    ids.forEach(_relink);
    prune();
  }

  /// Removes albums no song is in, and artists nothing refers to: no song,
  /// no album, no alias, and no facts worth keeping (MusicBrainz id,
  /// country, genres, how a joint name comes apart).
  void prune() {
    db.execute(
      'DELETE FROM albums WHERE NOT EXISTS '
      '(SELECT 1 FROM songs s WHERE s.album_id = albums.id)',
    );
    db.execute(
      'DELETE FROM artists WHERE '
      'mbid IS NULL AND country IS NULL AND area IS NULL AND genres IS NULL '
      'AND parts IS NULL '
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
    db.execute('DELETE FROM song_artists WHERE artist_id = ?', [from]);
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
