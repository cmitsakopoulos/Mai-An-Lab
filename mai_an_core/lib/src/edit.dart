/// The Edit in every long-press and right-click menu (5.3): a song, an album,
/// an artist or a playlist put right by hand, the same on the phone and the
/// Companion. What a person says here wins over whatever a file or the shops
/// say, syncs to every device and, where it is text, goes into the music
/// files; a picture stays in the library.
library;

import 'package:sqlite3/sqlite3.dart';

import 'catalogue.dart';
import 'credits.dart';
import 'entities.dart';
import 'song_match/art.dart';
import 'song_match/artists.dart';

/// What can be edited.
enum EditKind { song, album, artist, playlist }

/// A picture to use from now on: [picture], or with null none (a file's own
/// cover shows again).
class PictureChange {
  const PictureChange(this.picture, {this.songOnly = false});
  final ArtPicture? picture;

  /// Only this song's, not that of its whole album.
  final bool songOnly;
}

/// Another playlist has this [name] already.
class NameTaken implements Exception {
  const NameTaken(this.name);
  final String name;
  @override
  String toString() => 'You already have a playlist called “$name”.';
}

/// The names the library knows, the most used first, to pick from in an Edit.
typedef EditWords = ({
  List<String> artists,
  List<String> genres,
  List<String> countries,
});

EditWords editWords(Database db) {
  final genres = <String, (String, int)>{};
  for (final r in db.select(
    "SELECT genres FROM artists WHERE genres IS NOT NULL AND genres != ''",
  )) {
    for (final g in artistGenres(r['genres'])) {
      final key = Entities.keyOf(g), was = genres[key];
      if (key.isNotEmpty) genres[key] = (was?.$1 ?? g, (was?.$2 ?? 0) + 1);
    }
  }
  return (
    artists: [
      for (final r in db.select(
        'SELECT ar.name FROM artists ar '
        'JOIN song_artists sa ON sa.artist_id = ar.id WHERE ar.fold != ? '
        'GROUP BY ar.id ORDER BY COUNT(*) DESC, ar.name',
        [Entities.keyOf(Entities.unknownArtist)],
      ))
        r['name'] as String,
    ],
    genres: [
      for (final (name, _)
          in genres.values.toList()..sort((a, b) {
            final c = b.$2.compareTo(a.$2);
            return c != 0 ? c : a.$1.compareTo(b.$1);
          }))
        name,
    ],
    countries: [
      for (final r in db.select(
        'SELECT UPPER(country) AS cc FROM artists '
        "WHERE country IS NOT NULL AND country != '' "
        'GROUP BY cc ORDER BY COUNT(*) DESC, cc',
      ))
        r['cc'] as String,
    ],
  );
}

/// The person's edits of one catalogue. Everything it takes and gives is
/// plain JSON, so it goes between isolates and to a web page as it is.
class Edits {
  Edits(this.cat, {this.author = 'you'});

  final Catalogue cat;
  final String author;

  Database get _db => cat.db;
  Entities get _e => cat.entities;

  static final _noAlbum = Entities.keyOf(Entities.unknownAlbum);
  static final _noArtist = Entities.keyOf(Entities.unknownArtist);

  /// What the Edit of [uid] shows; null when there is nothing to edit.
  Map<String, Object?>? read(EditKind kind, String uid) => switch (kind) {
    EditKind.song => _song(uid),
    EditKind.album => _album(uid),
    EditKind.artist => _artist(uid),
    EditKind.playlist => _playlist(uid),
  };

  /// Applies [changes], the fields of [read] that are different now, and
  /// [picture]. Returns the uid it goes by afterwards (an album or artist with
  /// another name has another one); null when it isn't there any more.
  String? apply(
    EditKind kind,
    String uid,
    Map<String, Object?> changes, {
    PictureChange? picture,
  }) => _tx(() {
    if (read(kind, uid) == null) return null;
    if (picture?.picture case final p? when !p.fits) {
      throw ArgumentError.value(p.bytes.length, 'picture', 'too large');
    }
    final now = switch (kind) {
      EditKind.song => _editSong(uid, changes),
      EditKind.album => _editAlbum(uid, changes),
      EditKind.artist => _editArtist(uid, changes),
      EditKind.playlist => _editPlaylist(uid, changes),
    };
    if (picture != null) {
      choosePicture(cat, switch (kind) {
        EditKind.playlist => playlistArt(now),
        EditKind.song when !picture.songOnly => _albumOf(now)?.uid ?? now,
        _ => now,
      }, picture.picture);
    }
    return now;
  });

  T _tx<T>(T Function() body) {
    _db.execute('SAVEPOINT edit');
    try {
      final r = body();
      _db.execute('RELEASE edit');
      return r;
    } catch (_) {
      _db.execute('ROLLBACK TO edit');
      _db.execute('RELEASE edit');
      rethrow;
    }
  }

  // ── What they say ──

  static String _text(Object? v) => '${v ?? ''}'.trim();

  /// Names as a person gave them: each once, none empty.
  static List<String>? _names(Object? v) {
    if (v is! List) return null;
    final seen = <String>{};
    return [
      for (final n in v)
        if (_text(n) case final s when s.isNotEmpty && seen.add(_key(s))) s,
    ];
  }

  static String _key(String s) => Entities.keyOf(s);

  /// The same names in the same order, as they are written.
  static bool _same(List<String> a, List<String> b) =>
      a.length == b.length &&
      a.indexed.every((e) => e.$2.trim() == b[e.$1].trim());

  Map<String, Object?>? _pictureJson(String of) => switch (pictureOf(_db, of)) {
    final p? => {'hash': p.hash, 'chosen': p.chosen, 'url': ?p.url},
    null => null,
  };

  // ── A song ──

  static const _plain = ['album', 'album_artist', 'year', 'genre', 'track_no'];

  ({int id, String uid, int songs, String title, String artist})? _albumOf(
    String song,
  ) {
    final r = _db.select(
      'SELECT al.id, al.uid, al.title, ar.name, (SELECT COUNT(*) FROM songs x '
      'WHERE x.album_id = al.id) AS n FROM songs s '
      'JOIN albums al ON al.id = s.album_id AND al.fold != ? '
      'JOIN artists ar ON ar.id = al.artist_id WHERE s.uid = ?',
      [_noAlbum, song],
    ).firstOrNull;
    return r == null
        ? null
        : (
            id: r['id'] as int,
            uid: r['uid'] as String,
            songs: r['n'] as int,
            title: r['title'] as String,
            artist: r['name'] as String,
          );
  }

  Map<String, Object?>? _song(String uid) {
    final id = cat.songIdByUid(uid);
    final s = id == null ? null : cat.song(id);
    if (s == null) return null;
    final by = _e.credits(song: id)[id] ?? (by: const [], guests: const []);
    final album = _albumOf(uid), cover = coverOfSong(_db, uid);
    return {
      'uid': uid,
      'title': bareTitle(_text(s['title'])),
      'by': [
        for (final n in by.by)
          if (_key(n) != _noArtist) n,
      ],
      'guests': [...by.guests],
      for (final f in _plain) f: _text(s[f]),
      // Whom the album is by when the song doesn't say.
      'album_by': _text(album?.artist),
      'found': [
        for (final f in Catalogue.foundFields)
          if (s['found_$f'] != null &&
              s[f] != null &&
              Catalogue.leavesTag(s, f))
            f,
      ],
      'album_uid': album?.uid,
      'album_songs': album?.songs ?? 0,
      'picture': cover == null
          ? null
          : {
              'hash': cover.hash,
              'chosen': cover.origin == kArtChosen,
              'url': ?cover.url,
            },
      'song_only': s['artwork'] != null,
    };
  }

  /// The words for [names], which are what they come apart into from now on.
  String _written(List<String> names) {
    final text = joinNames(names);
    if (isJoint(text)) _e.setParts(text, names);
    return text;
  }

  String _editSong(String uid, Map<String, Object?> changes) {
    final id = cat.songIdByUid(uid)!, s = cat.song(id)!;
    final now = _e.credits(song: id)[id] ?? (by: const [], guests: const []);
    final artist = _text(s['artist']), title = _text(s['title']);
    final credit = readCredit(artist, title);
    final by = switch (_names(changes['by'])) {
      final n? when n.isNotEmpty && !_same(n, now.by) => n,
      _ => null,
    };
    final guests = switch (_names(changes['guests'])) {
      final n? when !_same(n, now.guests) => n,
      _ => null,
    };
    final named = switch (_text(changes['title'])) {
      '' => null,
      final t when t == bareTitle(title) => null,
      final t => t,
    };
    final album = _albumOf(uid), out = <String, Object?>{};

    final byText = by == null ? credit.by : _written(by);
    var saysTitle = title, saysArtist = artist;
    if (by != null) {
      // What names its guests stays behind the names.
      saysArtist = byText + artist.substring(credit.by.length);
    }
    if (named != null) {
      saysTitle = title == bareTitle(title)
          ? named
          : titleWith(named, readCredit('', title).guests.join(', '));
    }
    if (guests != null) {
      saysArtist = byText;
      saysTitle = titleWith(saysTitle, _written(guests));
    }
    if (saysArtist != artist) out['artist'] = saysArtist;
    if (saysTitle != title) out['title'] = saysTitle;
    for (final f in _plain) {
      if (changes.containsKey(f)) out[f] = _text(changes[f]);
    }

    final albumArtist = _text(s['album_artist']);
    if (out.containsKey('artist') && !out.containsKey('album_artist')) {
      final others = (album?.songs ?? 0) > 1;
      if (others && albumArtist.isEmpty && artist.isNotEmpty) {
        // It stays on its album, with the others.
        out['album_artist'] = artist;
      } else if (!others &&
          albumArtist.isNotEmpty &&
          _key(albumArtist) == _key(credit.by)) {
        out['album_artist'] = byText;
      }
    }
    if (by != null) {
      // Taken off, the others on its album stay off.
      final partners = _e.creditNames(
        saysArtist,
        saysTitle,
        out.containsKey('album_artist')
            ? _text(out['album_artist'])
            : (albumArtist.isEmpty ? null : albumArtist),
      );
      out['alone'] = by.length == 1 && partners.by.length > 1 ? '1' : null;
    }
    final art = _albumFacts(album?.id);
    cat.editSong(id, out, author: author);
    _carry(art, _albumOf(uid)?.id);
    return uid;
  }

  // ── An album ──

  Row? _albumRow(String uid) => _db.select(
    'SELECT al.*, ar.name AS artist FROM albums al '
    'JOIN artists ar ON ar.id = al.artist_id WHERE al.uid = ? '
    'AND al.fold != ?',
    [uid, _noAlbum],
  ).firstOrNull;

  Map<String, Object?>? _album(String uid) {
    final a = _albumRow(uid);
    if (a == null) return null;
    return {
      'uid': uid,
      'title': a['title'],
      'artist': _key('${a['artist']}') == _noArtist ? '' : a['artist'],
      'year': _text(a['year']),
      'songs': _db.select(
        'SELECT COUNT(*) AS n FROM songs WHERE album_id = ?',
        [a['id']],
      ).first['n'],
      'picture': _pictureJson(uid),
    };
  }

  String _editAlbum(String uid, Map<String, Object?> changes) {
    final a = _albumRow(uid)!;
    final title = _text(changes['title']), artist = _text(changes['artist']);
    final says = <String, Object?>{
      if (title.isNotEmpty && title != a['title']) 'album': title,
      if (artist.isNotEmpty && artist != a['artist']) 'album_artist': artist,
      if (changes.containsKey('year') &&
          _text(changes['year']) != _text(a['year']))
        'year': _text(changes['year']),
    };
    if (says.isEmpty) return uid;
    final songs = _db.select(
      'SELECT id, uid, artist, title FROM songs WHERE album_id = ?',
      [a['id']],
    ).toList();
    final facts = _albumFacts(a['id'] as int);
    if (says.containsKey('album_artist') && isJoint(artist)) {
      // One name is one act here, until somebody says it is several.
      if (_e.namesIn(artist).length == 1) _e.setParts(artist, [artist]);
    }
    for (final s in songs) {
      final by = readCredit(_text(s['artist']), _text(s['title'])).by;
      cat.editSong(s['id'] as int, {
        ...says,
        // Songs by the album's artist are by whom the album is by.
        if (says.containsKey('album_artist') &&
            _key(_e.canonicalOf(by)) == _key('${a['artist']}'))
          'artist': artist + _text(s['artist']).substring(by.length),
      }, author: author);
    }
    final now = songs.isEmpty ? null : _albumOf(songs.first['uid'] as String);
    _carry(facts, now?.id);
    return now?.uid ?? uid;
  }

  /// What the library knows of an album besides its songs.
  static const _albumOwn = ['artwork', 'genre_bucket', 'mb_release'];

  Row? _albumFacts(int? id) => id == null
      ? null
      : _db.select(
          'SELECT al.*, aw.origin FROM albums al '
          'LEFT JOIN artwork aw ON aw.hash = al.artwork WHERE al.id = ?',
          [id],
        ).firstOrNull;

  /// An album that went by another name keeps its cover: [was] is gone, and
  /// its songs are on album [to].
  void _carry(Row? was, int? to) {
    if (was == null || to == null || was['id'] == to) return;
    if (_albumFacts(was['id'] as int) != null) return;
    final now = _albumFacts(to)!;
    final sets = {
      for (final f in _albumOwn)
        if (was[f] != null &&
            (now[f] == null ||
                f == 'artwork' &&
                    was['origin'] == kArtChosen &&
                    now['origin'] != kArtChosen))
          f: was[f],
    };
    if (sets.isEmpty) return;
    _db.execute(
      'UPDATE albums SET ${sets.keys.map((f) => '$f = ?').join(', ')} '
      'WHERE id = ?',
      [...sets.values, to],
    );
  }

  // ── An artist ──

  Row? _artistRow(String uid) => _db.select(
    'SELECT * FROM artists WHERE uid = ? AND fold != ?',
    [uid, _noArtist],
  ).firstOrNull;

  Map<String, Object?>? _artist(String uid) {
    final a = _artistRow(uid);
    if (a == null) return null;
    final found = _text(a['found']).split(',');
    return {
      'uid': uid,
      'name': a['name'],
      'genres': artistGenres(a['genres']),
      'country': _text(a['country']),
      'found': [
        for (final f in const ['genres', 'country'])
          if (found.contains(f) && !artistBlank(a[f])) f,
      ],
      'songs': _db.select(
        'SELECT COUNT(DISTINCT song_id) AS n FROM song_artists '
        "WHERE artist_id = ? AND role IN ('main', 'featured')",
        [a['id']],
      ).first['n'],
      'aliases': [
        for (final r in _db.select(
          'SELECT alias FROM artist_aliases WHERE artist_id = ? '
          'ORDER BY alias_key',
          [a['id']],
        ))
          r['alias'],
      ],
      'joint': [
        for (final j in _jointNames('${a['name']}').values)
          {'name': j.name, 'acts': j.acts, 'songs': j.songs},
      ],
      'picture': _pictureJson(uid),
    };
  }

  /// Every way songs write several names at once that has [name] in it, or is
  /// [name] itself, with whom it is read as.
  Map<String, ({String name, List<String> acts, int songs})> _jointNames(
    String name,
  ) {
    final me = _key(name);
    final read = <String, (String, List<String>)?>{};
    final songs = <String, int>{};
    for (final s in _db.select(
      'SELECT artist, album_artist, title FROM songs',
    )) {
      final c = readCredit(_text(s['artist']), _text(s['title']));
      final album = readCredit(_text(s['album_artist']), '').by;
      for (final k in {
        for (final n in [c.by, ...c.guests, album])
          if (n.isNotEmpty)
            if (_key(n) case final k
                when read.putIfAbsent(k, () {
                      if (!isJoint(n)) return null;
                      final acts = _e.namesIn(n);
                      final mine =
                          k == me ||
                          acts.any((x) => _key(_e.canonicalOf(x)) == me);
                      return mine ? (n, acts) : null;
                    }) !=
                    null)
              k,
      }) {
        songs[k] = (songs[k] ?? 0) + 1;
      }
    }
    return {
      for (final MapEntry(key: k, value: n) in songs.entries)
        k: (name: read[k]!.$1, acts: read[k]!.$2, songs: n),
    };
  }

  String _editArtist(String uid, Map<String, Object?> changes) {
    // How names come apart first: it says who there is.
    if (changes['joint'] case final List<Object?> joint) {
      for (final j in joint) {
        if (j is! Map) continue;
        final name = _text(j['name']), acts = _names(j['acts']) ?? const [];
        if (isJoint(name) && acts.isNotEmpty) _e.setParts(name, acts);
      }
    }
    if (changes['part'] case final List<Object?> aliases) {
      aliases.map(_text).forEach(_e.removeAlias);
    }
    var a = _artistRow(uid);
    if (a == null) return uid; // a joint name that came apart
    final name = _text(changes['name']);
    if (name.isNotEmpty && name != a['name']) {
      _rename(a, name);
      a = _artistRow(Entities.artistUid(_key(_e.canonicalOf(name))))!;
    }
    final genres = _names(changes['genres']);
    final country = changes['country'];
    if (genres != null || country != null) {
      setArtist(
        _db,
        '${a['name']}',
        genres: genres,
        country: country == null ? null : _text(country),
      );
    }
    return a['uid'] as String;
  }

  /// Artist [a] is called [to]. To a name the library has, the two become one
  /// artist, which can be undone; the songs keep their words. Any other name
  /// is written into its songs.
  void _rename(Row a, String to) {
    final from = '${a['name']}', key = _key(to);
    final other = _db.select(
      'SELECT 1 FROM artists ar WHERE (fold = ?1 AND $kHasSongs) '
      'OR (id != ?2 AND id = (SELECT artist_id FROM artist_aliases '
      'WHERE alias_key = ?1))',
      [key, a['id']],
    );
    final merge = key != a['fold'] && other.isNotEmpty;
    if (isJoint(to) && _e.partsOfName(to) == null) _e.setParts(to, [to]);
    final says = merge
        ? const <(int, Map<String, Object?>)>[]
        : _saying(from, to);
    if (key != a['fold']) {
      // Its old name again.
      _db.execute(
        'DELETE FROM artist_aliases WHERE alias_key = ? AND artist_id = ?',
        [key, a['id']],
      );
      _e.setAlias(from, to);
    }
    for (final (id, changes) in says) {
      cat.editSong(id, changes, author: author);
    }
    if (key == a['fold']) {
      _db.execute('UPDATE artists SET name = ? WHERE fold = ?', [to, key]);
      return;
    }
    // What was known of it goes along, where nothing is known of the other.
    final now = _artistRow(Entities.artistUid(_key(_e.canonicalOf(to))))!;
    final chosen =
        a['picture'] != null &&
        pictureOf(_db, now['uid'] as String)?.chosen != true &&
        _db.select('SELECT 1 FROM artwork WHERE hash = ? AND origin = ?', [
          a['picture'],
          kArtChosen,
        ]).isNotEmpty;
    final sets = {
      for (final f in const ['mbid', 'country', 'area', 'genres', 'picture'])
        if (a[f] != null && (artistBlank(now[f]) || f == 'picture' && chosen))
          f: a[f],
    };
    if (sets.isEmpty) return;
    final found = {
      for (final f in _text(now['found']).split(','))
        if (f.isNotEmpty && !sets.containsKey(f)) f,
      for (final f in _text(a['found']).split(','))
        if (sets.containsKey(f)) f,
    };
    _db.execute(
      'UPDATE artists SET ${sets.keys.map((f) => '$f = ?').join(', ')}, '
      'found = ? WHERE id = ?',
      [
        ...sets.values,
        found.isEmpty ? null : kArtistFacts.where(found.contains).join(','),
        now['id'],
      ],
    );
  }

  /// What the songs that name [from] say once it is called [to]; joint names
  /// keep coming apart as they did.
  List<(int, Map<String, Object?>)> _saying(String from, String to) {
    final me = _key(from), said = <String, String?>{};
    String? renamed(String text) => said.putIfAbsent(_key(text), () {
      if (_key(text) == me) return to;
      if (!isJoint(text)) return null;
      final acts = _e.namesIn(text);
      if (!acts.any((n) => _key(n) == me)) return null;
      final mapped = [for (final n in acts) _key(n) == me ? to : n];
      final pieces = [
        for (final p in namePieces(text)) (p, text.substring(p.from, p.to)),
      ];
      final at = pieces.where((p) => _key(p.$2) == me).firstOrNull?.$1;
      final now = at == null
          ? joinNames(mapped)
          : text.replaceRange(at.from, at.to, to);
      if (!_same(_e.namesIn(now), mapped) || _e.partsOfName(text) != null) {
        _e.setParts(now, mapped, found: _e.partsOfName(text)?.found ?? false);
      }
      return now;
    });

    final out = <(int, Map<String, Object?>)>[];
    for (final s
        in _db
            .select('SELECT id, title, artist, album_artist FROM songs')
            .toList()) {
      final artist = _text(s['artist']), title = _text(s['title']);
      final credit = readCredit(artist, title);
      final changes = <String, Object?>{};
      var saysArtist = artist, saysTitle = title;
      if (credit.by.isNotEmpty) {
        if (renamed(credit.by) case final n?) {
          saysArtist = n + artist.substring(credit.by.length);
        }
      }
      for (final g in credit.guests) {
        final n = renamed(g);
        if (n == null) continue;
        saysArtist = renameGuest(saysArtist, g, n);
        saysTitle = renameGuest(saysTitle, g, n);
      }
      if (saysArtist != artist) changes['artist'] = saysArtist;
      if (saysTitle != title) changes['title'] = saysTitle;
      final album = _text(s['album_artist']);
      if (album.isNotEmpty) {
        if (renamed(album) case final n? when n != album) {
          changes['album_artist'] = n;
        }
      }
      if (changes.isNotEmpty) out.add((s['id'] as int, changes));
    }
    return out;
  }

  // ── A playlist ──

  Map<String, Object?>? _playlist(String uid) {
    final p = _db.select('SELECT * FROM playlists WHERE uid = ?', [
      uid,
    ]).firstOrNull;
    return p == null
        ? null
        : {
            'uid': uid,
            'name': p['name'],
            'color': p['color'],
            'songs': _db.select(
              'SELECT COUNT(*) AS n FROM playlist_entries '
              'WHERE playlist_id = ?',
              [p['id']],
            ).first['n'],
            'picture': _pictureJson(playlistArt(uid)),
          };
  }

  String _editPlaylist(String uid, Map<String, Object?> changes) {
    final sets = {
      if (_text(changes['name']) case final n when n.isNotEmpty) 'name': n,
      if (changes.containsKey('color'))
        'color': switch (_text(changes['color'])) {
          '' => null,
          final c => c,
        },
    };
    if (sets['name'] case final name?
        when _db.select(
          'SELECT 1 FROM playlists WHERE name = ? COLLATE NOCASE AND uid != ?',
          [name, uid],
        ).isNotEmpty) {
      throw NameTaken(name);
    }
    if (sets.isNotEmpty) {
      _db.execute(
        'UPDATE playlists SET ${sets.keys.map((f) => '$f = ?').join(', ')} '
        'WHERE uid = ?',
        [...sets.values, uid],
      );
    }
    return uid;
  }
}
