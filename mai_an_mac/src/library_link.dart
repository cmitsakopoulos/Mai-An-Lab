import 'dart:convert';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';

import 'home.dart';
import 'library_where.dart';
import 'store.dart';

/// What a row of the catalogue says of whom its song is by: `a` as it is
/// written, `by` the acts and `ft` the guests where that says more, and `aa`
/// the album's artist where that is another.
Map<String, Object?> creditFields(
  ({List<String> by, List<String> guests})? c,
  String written, [
  Object? album,
]) {
  final by = c?.by ?? const [], a = by.length == 1 ? by.single : written;
  return {
    'a': a,
    if (by.length > 1) 'by': by,
    if (c != null && c.guests.isNotEmpty) 'ft': c.guests,
    if (album is String && album.isNotEmpty && album != a) 'aa': album,
  };
}

/// The acts row [t]'s song is by, its guests, and its album's artist.
List<String> byOf(Map<String, Object?> t) =>
    t['by'] as List<String>? ?? ['${t['a'] ?? ''}'.trim()];
List<String> guestsOf(Map<String, Object?> t) =>
    t['ft'] as List<String>? ?? const [];
String albumArtist(Map<String, Object?> t) => '${t['aa'] ?? t['a'] ?? ''}';

/// Whether [artist] is on row [t]'s song, or their album has it.
bool isOn(Map<String, Object?> t, String artist) =>
    t['a'] == artist ||
    t['aa'] == artist ||
    byOf(t).contains(artist) ||
    guestsOf(t).contains(artist);

/// What a search finds row [t] by.
String rowText(Map<String, Object?> t) => [
  t['t'],
  t['a'],
  ...byOf(t),
  ...guestsOf(t),
  t['aa'],
  t['al'],
].nonNulls.join(' ');

/// The Mac's view of the one library (4.5): what the Library, Playlists,
/// Listening and search pages read, and the edits made on them.
///
/// There is no copy any more. `catalogue.db` holds every device's songs,
/// plays and playlists (the phone sends its own by sync, see
/// `POST /api/v1/sync/*`), and this class reads it:
///
/// - a **row** is a song, as the pages show it: `{p, t, a, al, d, f, g, y,
///   ad, br}`. `p` is the song's file at the phone (the path the phone is
///   asked to play), else `song:<id>` for a song only this Mac holds
///   ([LibraryWhere] describes those). It is rebuilt whenever the catalogue
///   changed, whoever changed it (this connection, a scan, a sync);
/// - a **playlist** is the catalogue's, its songs as those `p`s;
/// - a **play** is any device's.
///
/// **Playlist edits are made here, in the catalogue**, and reach the phone
/// by sync like any other change, so they work with the phone away. Only the
/// three that need the phone's song graph or rules are asked of it
/// ([asks]): a new smart playlist, a refresh, an extended walk. Those wait in
/// `library_ops` (`companion.db`) until the phone pulls them
/// (`GET /api/v1/library/ops`) and says how it went (`.../ops/ack`); the
/// playlist it makes comes back by sync.
class LibraryLink {
  LibraryLink(
    MaiAnHome home, {
    DateTime Function()? now,
    LibraryWhere? Function()? where,
  }) : _home = home,
       _now = now ?? DateTime.now,
       _where = where {
    final kept = [
      for (final o in _store.list('library_ops'))
        if (asks.contains(o['op']) &&
            (o['op'] == 'smart' || o['uid'] is String))
          o,
    ];
    pending.addAll(kept);
    _seq =
        (_store.value('meta', 'library_op_seq') as num?)?.toInt() ??
        pending.length;
    if (kept.length != _store.list('library_ops').length) _saveOps();
    _syncedAt = (_store.value('meta', 'library_at') as num?)?.toInt() ?? 0;
  }

  static const maxPlaylists = 5000;
  static const maxPathsPerOp = 5000;

  /// The edits only the phone can do: they need its song graph and rules.
  static const asks = {'smart', 'refresh', 'extend'};

  final MaiAnHome _home;
  final DateTime Function() _now;
  final LibraryWhere? Function()? _where;
  Store get _store => _home.store;
  Catalogue get _cat => _home.catalogue;

  /// The event of a real listen (≥30 s of audible time, or half a short
  /// track). 'skipped_early' is a shorter play and 'played' is the assistant
  /// choosing a track; neither is a listen.
  static const kListen = 'completed';

  /// Edits waiting for the phone: `{id, op, at, uid?, ...}`.
  final pending = <Map<String, Object?>>[];

  /// A change was made here (the live link pokes the phone).
  void Function()? onQueued;

  /// The last few edits the phone refused (`{op, error, at}`).
  final failures = <Map<String, Object?>>[];

  int _seq = 0;
  int _syncedAt = 0;

  // ── the model, read from catalogue.db ───────────────────────────────────

  String _key = '';
  var _rows = <String, Map<String, Object?>>{};
  final _hay = <String, String>{};
  final _songOf = <String, int>{};
  final _keyOf = <int, String>{};
  final _hasFile = <int>{};
  var _playlists = <Map<String, Object?>>[];
  var _known = false;
  var _phone = '';
  var _listens = 0;
  var _songCount = 0;
  var _here = 0;

  /// Forget what was read: the next question reads again.
  void _stale() => _key = '';

  void _refresh() {
    final db = _cat.db;
    final key =
        '${db.select('SELECT total_changes() AS n').first['n']}-'
        '${db.select('PRAGMA data_version').first.values.first}';
    if (key == _key) return;
    _key = key;
    _rows = {};
    _hay.clear();
    _songOf.clear();
    _keyOf.clear();
    _hasFile.clear();
    for (final r in db.select('SELECT DISTINCT song_id FROM files')) {
      _hasFile.add(r['song_id'] as int);
    }
    final credits = _cat.entities.credits();
    // One row per song: its first file at a phone. Another file of it at
    // the phone resolves to the same song.
    for (final r in db.select(
      'SELECT s.id, s.title, s.artist, s.album, s.genre, s.year, '
      's.duration, ar.name AS ar, al.title AS alt, al.genre AS alg, '
      'al.year AS aly, f.path, f.codec, f.bitrate, f.added, '
      'f.duration AS fd FROM files f '
      "JOIN locations l ON l.id = f.location_id AND l.kind = 'phone' "
      'JOIN songs s ON s.id = f.song_id '
      'LEFT JOIN albums al ON al.id = s.album_id '
      'LEFT JOIN artists ar ON ar.id = al.artist_id ORDER BY f.id',
    )) {
      final path = r['path'] as String;
      final id = r['id'] as int;
      if (_songOf.containsKey(path)) continue;
      _songOf[path] = id;
      if (_keyOf.containsKey(id)) continue;
      _keyOf[id] = path;
      String text(Object? a, Object? b) {
        for (final v in [a, b]) {
          if (v != null && '$v'.isNotEmpty) return _str(v);
        }
        return '';
      }

      final row = <String, Object?>{
        'p': path,
        't': text(r['title'], null),
        'al': text(r['alt'], r['album']),
        'd': ((r['fd'] ?? r['duration']) as num?)?.round() ?? 0,
        'f': text(r['codec'], null),
        'g': text(r['genre'], r['alg']),
        'y': text(r['year'], r['aly']),
        'ad': (r['added'] as num?)?.round() ?? 0,
        'br': (r['bitrate'] as num?)?.round() ?? 0,
        ...creditFields(credits[id], text(r['artist'], r['ar']), r['ar']),
      };
      _rows[path] = row;
      _hay[path] = '${rowText(row)} $path'.toLowerCase();
    }
    _playlists = _readPlaylists(db);
    _listens =
        db.select('SELECT COUNT(*) AS n FROM plays WHERE event = ?', [
              kListen,
            ]).first['n']
            as int;
    _known = db.select('SELECT 1 FROM songs LIMIT 1').isNotEmpty;
    _songCount = db.select('SELECT COUNT(*) AS n FROM songs').first['n'] as int;
    // Songs with a file in this computer's own folders and drives (another
    // computer's are mirrored here with no root).
    _here =
        db
                .select(
                  'SELECT COUNT(DISTINCT f.song_id) AS n FROM files f '
                  'JOIN locations l ON l.id = f.location_id '
                  "WHERE l.kind != 'phone' AND l.root IS NOT NULL",
                )
                .first['n']
            as int;
    final phone = db.select(
      "SELECT ${Catalogue.locationName} AS name FROM locations l "
      "WHERE l.kind = 'phone' ORDER BY l.id LIMIT 1",
    );
    _phone = phone.isEmpty ? '' : '${phone.first['name'] ?? ''}';
  }

  String _pathOf(int song) => _keyOf[song] ?? 'song:$song';

  List<Map<String, Object?>> _readPlaylists(Database db) {
    final out = <Map<String, Object?>>[];
    final byId = <int, Map<String, Object?>>{};
    for (final r in db.select(
      'SELECT p.id, p.uid, p.name, p.color, p.created, p.smart, '
      'aw.hash AS cover FROM playlists p LEFT JOIN artwork aw '
      'ON aw.hash = p.artwork AND aw.thumb IS NOT NULL '
      'ORDER BY p.name COLLATE NOCASE, p.id',
    )) {
      final p = <String, Object?>{
        'id': r['id'],
        'uid': r['uid'],
        'name': r['name'],
        'color': _color(r['color']),
        'created': r['created'],
        'smart': _smart(r['smart']),
        'cover': ?r['cover'], // chosen by hand
        'missing': 0,
        'paths': <String>[],
      };
      byId[r['id'] as int] = p;
      out.add(p);
    }
    for (final r in db.select(
      'SELECT playlist_id, song_id FROM playlist_entries '
      'ORDER BY playlist_id, position, id',
    )) {
      final p = byId[r['playlist_id']];
      if (p == null) continue;
      final song = r['song_id'] as int;
      (p['paths'] as List<String>).add(_pathOf(song));
      if (!_hasFile.contains(song)) p['missing'] = (p['missing'] as int) + 1;
    }
    return out;
  }

  /// The row for [p]: a song at the phone, or one only this Mac holds.
  Map<String, Object?>? _rowOf(String p) {
    _refresh();
    return _rows[p] ?? _where?.call()?.rowFor(p);
  }

  /// The song [p] names (a phone path or `song:<id>`), if it is one the
  /// library holds with a file somewhere.
  int? _songOfKey(String p) {
    _refresh();
    final at = _songOf[p];
    if (at != null) return at;
    if (!p.startsWith('song:')) return null;
    final id = int.tryParse(p.substring(5));
    return id != null && _hasFile.contains(id) ? id : null;
  }

  /// path → `{p, t, a, al, d, f, g, y, ad, br}` for the songs at the phone.
  Map<String, Map<String, Object?>> get catalogue {
    _refresh();
    return _rows;
  }

  /// `{id, uid, name, color, created, smart, missing, paths}`, by name.
  List<Map<String, Object?>> get playlists {
    _refresh();
    return _playlists;
  }

  /// Whether the library holds anything to show.
  bool get known {
    _refresh();
    return _known;
  }

  /// A phone synced: when (ms). The pages show it as "updated …".
  void synced() {
    _syncedAt = _now().millisecondsSinceEpoch;
    _store.setValue('meta', 'library_at', _syncedAt);
  }

  // ── what the page sees ──────────────────────────────────────────────────

  Map<String, Object?> toJson() {
    _refresh();
    return {
      'known': _known,
      'at': _syncedAt,
      'device': _phone,
      'rev': _key,
      'plays': _listens,
      'tracks': _rows.length,
      // Every song in the catalogue, and those with a file on this computer.
      'songs': _songCount,
      'here': _here,
      'pending': pending.length,
      'failures': failures,
      'playlists': [
        for (final p in _view())
          {
            'id': p['id'],
            'name': p['name'],
            'color': p['color'],
            'created': p['created'],
            'count': (p['paths'] as List).length,
            'seconds': _seconds(p['paths'] as List),
            'cover': ?p['cover'],
            'art': _artTracks(p['paths'] as List),
            'new': p['new'] == true,
            'deleting': p['deleting'] == true,
            'waiting': (p['waiting'] as List?)?.length ?? 0,
            'smart': p['smart'],
            'missing': p['missing'] ?? 0,
          },
      ],
    };
  }

  /// The playlists, with the edits the phone has yet to make marked.
  List<Map<String, Object?>> _view() {
    _refresh();
    final out = [
      for (final p in _playlists)
        {...p, 'paths': List<String>.of(p['paths'] as List<String>)},
    ];
    for (final o in pending) {
      final id = o['id'] as String;
      if (o['op'] == 'smart') {
        out.add({
          'id': id,
          'name': o['name'],
          'color': o['color'],
          'created': (o['at'] as int) ~/ 1000,
          'smart': o['rule'],
          'paths': <String>[],
          'new': true,
          'waiting': [id],
        });
        continue;
      }
      for (final p in out) {
        if (p['id'] == o['playlist']) {
          p['waiting'] = [...(p['waiting'] as List? ?? const []), id];
        }
      }
    }
    return out;
  }

  int _seconds(List paths) {
    var s = 0;
    for (final p in paths) {
      s += (_rowOf(p as String)?['d'] as int?) ?? 0;
    }
    return s;
  }

  /// One track per album, the first [max] albums, for a playlist's cover
  /// mosaic: `{p, a, al}`, as the page's catalogue rows.
  List<Map<String, Object?>> _artTracks(List paths, [int max = 12]) {
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final p in paths) {
      final t = _rowOf(p as String);
      if (t == null) continue;
      final al = '${t['al'] ?? ''}';
      final k = al.isEmpty || al == 'Unknown'
          ? p
          : '${albumArtist(t)}\u0000$al';
      if (!seen.add(k)) continue;
      out.add({'p': p, 'a': t['a'], 'aa': ?t['aa'], 'al': t['al']});
      if (out.length >= max) break;
    }
    return out;
  }

  /// One playlist with its tracks, as the page shows it.
  Map<String, Object?>? playlist(Object? id) {
    for (final p in _view()) {
      if ('${p['id']}' != '$id') continue;
      return {
        ...p,
        'paths': null,
        'tracks': [
          for (final path in p['paths'] as List<String>)
            {
              ...?_rowOf(path),
              'p': path,
              if (_rowOf(path) == null) 'missing': true,
            },
        ],
        'seconds': _seconds(p['paths'] as List),
      };
    }
    return null;
  }

  /// Tracks matching every word of [query] (title, artist, album, file
  /// name), the phone's songs first.
  List<Map<String, Object?>> search(String query, {int limit = 60}) {
    _refresh();
    final words = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return const [];
    final out = <Map<String, Object?>>[];
    for (final e in _rows.entries) {
      final hay = _hay[e.key]!;
      if (words.every(hay.contains)) {
        out.add(e.value);
        if (out.length >= limit) break;
      }
    }
    return out;
  }

  // ── browsing (the Library page) ─────────────────────────────────────────

  static const browseSorts = {
    'title',
    'artist',
    'album',
    'genre',
    'year',
    'added',
    'time',
    'format',
    'quality',
    'played',
  };

  /// A page of the catalogue for the Library table: tracks matching
  /// [query] (as [search]), only [artist] / [album] / [genre] when named,
  /// sorted by [sort]. `{total, rows}`.
  Map<String, Object?> browse({
    String query = '',
    String sort = 'artist',
    bool desc = false,
    String? artist,
    String? album,
    String? genre,
    int offset = 0,
    int limit = 200,
    LibraryWhere? where,
    String? filter,
  }) {
    _refresh();
    Iterable<Map<String, Object?>> rows = query.trim().isEmpty
        ? _rows.values
        : search(query, limit: 1 << 30);
    // Songs only this Mac holds join the phone's.
    if (where != null && filter != 'phone_only') {
      final words = query.toLowerCase().split(RegExp(r'\s+'))
        ..removeWhere((w) => w.isEmpty);
      rows = rows.followedBy(
        where.macOnlyRows().where((t) {
          final hay = rowText(t).toLowerCase();
          return words.every(hay.contains);
        }),
      );
    }
    if (where != null && filter != null) {
      rows = rows.where((t) => where.passes(t['p']! as String, filter));
    }
    if (artist != null) rows = rows.where((t) => isOn(t, artist));
    if (album != null) rows = rows.where((t) => t['al'] == album);
    if (genre != null) {
      final want = genre.toLowerCase();
      rows = rows.where(
        (t) => '${t['g'] ?? ''}'
            .toLowerCase()
            .split(RegExp(r'[,;/]'))
            .any((part) => part.trim() == want),
      );
    }
    final list = rows.toList();
    // When each song was last played (ms), on any device: the Library's
    // Played column and sort.
    final last = _lastPlayed();
    String low(Object? v) => '${v ?? ''}'.toLowerCase();
    int byText(String k, Map a, Map b) {
      // Untagged rows sink to the end either way.
      final x = low(a[k]), y = low(b[k]);
      if (x.isEmpty != y.isEmpty) return x.isEmpty ? 1 : -1;
      return x.compareTo(y);
    }

    int cmp(Map<String, Object?> a, Map<String, Object?> b) {
      // Never played sinks to the end, whichever way it sorts.
      if (sort == 'played') {
        final x = last[a['p']], y = last[b['p']];
        if ((x == null) != (y == null)) return x == null ? 1 : -1;
      }
      final c = switch (sort) {
        'played' => (last[a['p']] ?? 0).compareTo(last[b['p']] ?? 0),
        'title' => byText('t', a, b),
        'album' => byText('al', a, b),
        'genre' => byText('g', a, b),
        'year' => byText('y', a, b),
        'added' => ((a['ad'] as int?) ?? 0).compareTo((b['ad'] as int?) ?? 0),
        'time' => ((a['d'] as int?) ?? 0).compareTo((b['d'] as int?) ?? 0),
        'format' => byText('f', a, b),
        'quality' when where != null =>
          where
              .rank(a['p']! as String)
              .compareTo(where.rank(b['p']! as String)),
        _ => byText('a', a, b),
      };
      if (c != 0) return desc ? -c : c;
      // Then as an album plays: album, then the file (track numbers lead).
      final al = byText('al', a, b);
      if (al != 0) return al;
      return low(a['p']).compareTo(low(b['p']));
    }

    list.sort(cmp);
    final from = offset.clamp(0, list.length);
    return {
      'total': list.length,
      'seconds': list.fold<int>(0, (s, t) => s + ((t['d'] as int?) ?? 0)),
      'rows': [
        for (final t in list.sublist(
          from,
          (from + limit).clamp(from, list.length),
        ))
          {
            ...t,
            if (last[t['p']] case final at?) 'lp': at,
            if (where != null) 'w': where.column(t['p']! as String),
            if (where != null && where.isKept(t['p']! as String)) 'kp': true,
          },
      ],
    };
  }

  /// Row path → when its song was last played (ms since epoch), over every
  /// device's plays in the catalogue.
  Map<Object?, int> _lastPlayed() => {
    for (final r in _cat.db.select(
      'SELECT song_id, MAX(at) AS last FROM plays GROUP BY song_id',
    ))
      _pathOf(r['song_id'] as int): ((r['last'] as num) * 1000).round(),
  };

  Map<Object?, int> _playCounts() => {
    for (final r in _cat.db.select(
      'SELECT song_id, COUNT(*) AS n FROM plays WHERE event = ? GROUP BY song_id',
      [kListen],
    ))
      _pathOf(r['song_id'] as int): r['n'] as int,
  };

  static bool _isLosslessRow(Map<String, Object?> t) {
    final f = '${t['f'] ?? ''}'.toUpperCase();
    return f == 'FLAC' || f == 'ALAC' || f == 'WAV' || f == 'AIFF';
  }

  /// Artists, albums, or genres (`by`) with their track counts and short stats,
  /// for both filter pickers and Library collection tiles:
  /// `{name, count, seconds, plays, covers, artist?, year?, albums?, artists?}`.
  List<Map<String, Object?>> groups(String by, {LibraryWhere? where}) {
    final rows = _catalogueWith(where).values;
    final playsByPath = _playCounts();

    if (by == 'genre') {
      final out = <String, _GroupAcc>{};
      for (final t in rows) {
        final raw = '${t['g'] ?? ''}';
        if (raw.isEmpty) continue;
        final seen = <String>{};
        final p = '${t['p'] ?? ''}';
        final sec = (t['d'] as num?)?.round() ?? 0;
        final pl = playsByPath[p] ?? 0;
        final by = byOf(t);
        final al = '${t['al'] ?? ''}'.trim();
        for (final part in raw.split(RegExp(r'[,;/]'))) {
          final n = part.trim();
          if (n.isEmpty || !seen.add(n.toLowerCase())) continue;
          final g = out.putIfAbsent(n.toLowerCase(), () => _GroupAcc(n));
          g.add(p: p, seconds: sec, plays: pl, artists: by, album: al);
        }
      }
      return [for (final g in out.values) g.toJson(withCounts: true)]..sort(
        (a, b) => '${a['name']}'.toLowerCase().compareTo(
          '${b['name']}'.toLowerCase(),
        ),
      );
    }

    final isAlbum = by == 'album';
    final out = <String, _GroupAcc>{};
    void add(Map<String, Object?> t, String n, {bool guest = false}) {
      if (n.isEmpty) return;
      final g = guest ? out[n] : out.putIfAbsent(n, () => _GroupAcc(n));
      if (g == null) return;
      final p = '${t['p'] ?? ''}';
      g.add(
        p: p,
        seconds: (t['d'] as num?)?.round() ?? 0,
        plays: playsByPath[p] ?? 0,
        artists: [(isAlbum ? albumArtist(t) : n).trim()],
        album: '${t['al'] ?? ''}'.trim(),
        year: '${t['y'] ?? ''}'.trim(),
      );
    }

    for (final t in rows) {
      for (final n in isAlbum ? ['${t['al'] ?? ''}'] : byOf(t)) {
        add(t, n);
      }
    }
    // Songs someone is a guest on are theirs too, but only guests have no
    // tile.
    if (!isAlbum) {
      for (final t in rows) {
        for (final n in guestsOf(t)) {
          add(t, n, guest: true);
        }
      }
    }
    return [for (final g in out.values) g.toJson(isAlbum: isAlbum)]..sort(
      (a, b) =>
          '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()),
    );
  }

  /// High-level stats & sample covers for Library's 5 hero collection tiles:
  /// Tracks, Genres, Albums, Artists, and Playlists.
  Map<String, Object?> overview({LibraryWhere? where}) {
    final rows = _catalogueWith(where).values;
    final playsByPath = _playCounts();
    var trackCount = 0, trackSecs = 0, trackPlays = 0, lossless = 0;
    final trackCovers = <String>[];
    final albums = <String, String>{};
    final albumCovers = <String>[];
    final artists = <String>{};
    final artistCovers = <String>[];
    final genreCounts = <String, int>{};
    final genreCovers = <String>[];

    void addCover(List<String> list, String p) {
      if (p.isNotEmpty && !list.contains(p) && list.length < 4) list.add(p);
    }

    for (final t in rows) {
      trackCount++;
      trackSecs += (t['d'] as num?)?.round() ?? 0;
      final p = '${t['p'] ?? ''}';
      trackPlays += playsByPath[p] ?? 0;
      if (_isLosslessRow(t)) lossless++;
      addCover(trackCovers, p);

      final al = '${t['al'] ?? ''}'.trim();
      if (al.isNotEmpty && albums.putIfAbsent(al, () => p) == p) {
        addCover(albumCovers, p);
      }
      for (final ar in byOf(t)) {
        if (ar.isNotEmpty && artists.add(ar)) addCover(artistCovers, p);
      }
      final rawG = '${t['g'] ?? ''}';
      if (rawG.isNotEmpty) {
        for (final part in rawG.split(RegExp(r'[,;/]'))) {
          final gn = part.trim();
          if (gn.isEmpty) continue;
          final k = gn.toLowerCase();
          genreCounts[k] = (genreCounts[k] ?? 0) + 1;
          addCover(genreCovers, p);
        }
      }
    }
    final topGenres = genreCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    var smartPls = 0, plTracks = 0;
    final plCovers = <String>[];
    for (final pl in _playlists) {
      if (pl['deleting'] == true) continue;
      if (pl['smart'] != null) smartPls++;
      plTracks += (pl['count'] as num?)?.toInt() ?? 0;
      for (final a in (pl['art'] as List? ?? const [])) {
        if (a is String) addCover(plCovers, a);
      }
    }

    return {
      'tracks': {
        'count': trackCount,
        'seconds': trackSecs,
        'plays': trackPlays,
        'lossless_pct': trackCount > 0
            ? (lossless * 100 / trackCount).round()
            : 0,
        'covers': trackCovers,
      },
      'genres': {
        'count': genreCounts.length,
        'top': [for (final e in topGenres.take(3)) e.key],
        'covers': genreCovers,
      },
      'albums': {
        'count': albums.length,
        'seconds': trackSecs,
        'covers': albumCovers,
      },
      'artists': {
        'count': artists.length,
        'plays': trackPlays,
        'covers': artistCovers,
      },
      'playlists': {
        'count': _playlists.where((p) => p['deleting'] != true).length,
        'smart': smartPls,
        'tracks': plTracks,
        'covers': plCovers,
      },
    };
  }

  /// Every device's plays from [since] up to [until] (epoch s), oldest
  /// first: `{path, at, event, seconds}`, the path as the pages name the
  /// song (see [LibraryLink]).
  List<Map<String, Object?>> _plays({
    double since = 0,
    double? until,
    bool newestFirst = false,
    int? limit,
  }) {
    _refresh();
    return [
      for (final r in _cat.db.select(
        'SELECT song_id, at, event, seconds FROM plays WHERE at >= ? '
        'AND at < ? ORDER BY at ${newestFirst ? 'DESC, id DESC' : ', id'} '
        'LIMIT ?',
        [since, until ?? double.maxFinite, limit ?? -1],
      ))
        {
          'path': _pathOf(r['song_id'] as int),
          'at': r['at'],
          'event': r['event'],
          'seconds': r['seconds'],
        },
    ];
  }

  /// Listening over the last [days] (0 = all time), for Home's teaser and
  /// the Listening page.
  ///
  /// Time listened is each play's `seconds`, or the track's length for a
  /// completed play that has none. A listen is a `completed` play; a skip is
  /// any `skip…` event. Days and hours are local time. Tops are by listens,
  /// then time. `library` is the catalogue's make-up: formats, lossless
  /// share, bitrate bands and tracks added per month (the last 24).
  ///
  /// Plays heard on any device count; a song only this Mac holds is
  /// described by its Library row ([where]).
  Map<String, Object?> stats({
    int days = 30,
    int top = 10,
    LibraryWhere? where,
  }) {
    final now = _now();
    final since = days <= 0
        ? 0.0
        : now.subtract(Duration(days: days)).millisecondsSinceEpoch / 1000;
    final rows = _plays(since: since);
    final catalogue = _catalogueWith(where);
    var seconds = 0, listens = 0, skips = 0;
    final perDay = <String, List<int>>{};
    final hours = List.filled(24, 0);
    final weekdays = List.filled(7, 0);
    final artists = <String, List<int>>{};
    final albums = <String, List<Object?>>{};
    final tracks = <String, List<int>>{};
    final genres = <String, List<int>>{};
    String two(int n) => n.toString().padLeft(2, '0');
    void bump(Map<String, List<int>> m, String k, int secs, bool listen) {
      final v = m.putIfAbsent(k, () => [0, 0]);
      if (listen) v[0]++;
      v[1] += secs;
    }

    for (final r in rows) {
      final path = r['path'] as String;
      final t = catalogue[path];
      final e = '${r['event']}';
      final listen = e == kListen;
      if (e.startsWith('skip')) skips++;
      if (listen) listens++;
      final raw = r['seconds'];
      final secs = raw is num
          ? raw.round()
          : listen
          ? ((t?['d'] as int?) ?? 0)
          : 0;
      seconds += secs;
      final at = DateTime.fromMillisecondsSinceEpoch(
        ((r['at'] as num) * 1000).round(),
      );
      final day = '${at.year}-${two(at.month)}-${two(at.day)}';
      final d = perDay.putIfAbsent(day, () => [0, 0, 0]);
      d[0] += secs;
      if (listen) d[1]++;
      if (e.startsWith('skip')) d[2]++;
      if (listen) {
        hours[at.hour]++;
        weekdays[at.weekday - 1]++;
      }
      if (!listen && secs == 0) continue;
      bump(tracks, path, secs, listen);
      if (t == null) continue;
      for (final a in byOf(t)) {
        if (a.isNotEmpty) bump(artists, a, secs, listen);
      }
      final a = albumArtist(t);
      final al = '${t['al'] ?? ''}';
      if (al.isNotEmpty && al != 'Unknown') {
        final v = albums.putIfAbsent('$a\u0000$al', () => [al, a, path, 0, 0]);
        if (listen) v[3] = (v[3] as int) + 1;
        v[4] = (v[4] as int) + secs;
      }
      final seen = <String>{};
      for (final g in '${t['g'] ?? ''}'.split(RegExp(r'[,;/]'))) {
        final n = g.trim();
        if (n.isNotEmpty && seen.add(n.toLowerCase())) {
          bump(genres, n, secs, listen);
        }
      }
    }

    int byUse(List a, List b) {
      final c = (b[0] as int).compareTo(a[0] as int);
      return c != 0 ? c : (b[1] as int).compareTo(a[1] as int);
    }

    List<Map<String, Object?>> ranked(
      Map<String, List<int>> m,
      Map<String, Object?> Function(String k, List<int> v) row,
    ) {
      final list = m.entries.toList()..sort((x, y) => byUse(x.value, y.value));
      return [for (final e in list.take(top)) row(e.key, e.value)];
    }

    final albumList = albums.values.toList()
      ..sort((x, y) => byUse([x[3], x[4]], [y[3], y[4]]));

    // The library's make-up.
    final formats = <String, int>{};
    final bands = <String, int>{};
    final added = <String, int>{};
    var lossless = 0;
    const losslessFormats = {'flac', 'alac', 'wav', 'aiff', 'aif', 'ape', 'wv'};
    for (final t in catalogue.values) {
      final f = '${t['f'] ?? ''}'.toLowerCase();
      formats[f.isEmpty ? 'other' : f] =
          (formats[f.isEmpty ? 'other' : f] ?? 0) + 1;
      if (losslessFormats.contains(f)) lossless++;
      final br = t['br'];
      if (br is num && br > 0) {
        final kbps = br > 10000 ? br / 1000 : br;
        final band = kbps >= 1400
            ? 'hi-res'
            : kbps >= 700
            ? 'lossless'
            : kbps >= 256
            ? '256+'
            : kbps >= 192
            ? '192–255'
            : '<192';
        bands[band] = (bands[band] ?? 0) + 1;
      }
      final ad = t['ad'];
      if (ad is num && ad > 0) {
        final at = DateTime.fromMillisecondsSinceEpoch((ad * 1000).round());
        final m = '${at.year}-${two(at.month)}';
        added[m] = (added[m] ?? 0) + 1;
      }
    }
    final months = added.keys.toList()..sort();

    // The window before this one, for "vs the 30 days before".
    Map<String, int>? prev;
    if (days > 0) {
      final from =
          now.subtract(Duration(days: days * 2)).millisecondsSinceEpoch / 1000;
      var ps = 0, pl = 0;
      for (final r in _plays(since: from, until: since)) {
        final listen = '${r['event']}' == kListen;
        if (listen) pl++;
        final raw = r['seconds'];
        ps += raw is num
            ? raw.round()
            : listen
            ? ((catalogue[r['path']]?['d'] as int?) ?? 0)
            : 0;
      }
      prev = {'seconds': ps, 'listens': pl};
    }

    return {
      'days': days,
      'seconds': seconds,
      'listens': listens,
      'skips': skips,
      'plays': rows.length,
      'tracksPlayed': tracks.length,
      'artistsPlayed': artists.length,
      'first': rows.isEmpty ? null : rows.first['at'],
      'prev': prev,
      'perDay': [
        for (final e
            in (perDay.entries.toList()
              ..sort((a, b) => a.key.compareTo(b.key))))
          {'day': e.key, 's': e.value[0], 'n': e.value[1], 'k': e.value[2]},
      ],
      'hours': hours,
      'weekdays': weekdays,
      'topArtists': ranked(
        artists,
        (k, v) => {'name': k, 'n': v[0], 's': v[1]},
      ),
      'topAlbums': [
        for (final v in albumList.take(top))
          {'name': v[0], 'artist': v[1], 'p': v[2], 'n': v[3], 's': v[4]},
      ],
      'topTracks': ranked(
        tracks,
        (k, v) => {...?catalogue[k], 'p': k, 'n': v[0], 's': v[1]},
      ),
      'topGenres': ranked(genres, (k, v) => {'name': k, 'n': v[0], 's': v[1]}),
      'library': {
        'tracks': catalogue.length,
        'lossless': lossless,
        'formats': formats,
        'bitrates': bands,
        'added': [
          for (final m in months.skip(
            months.length > 24 ? months.length - 24 : 0,
          ))
            {'month': m, 'n': added[m]},
        ],
      },
    };
  }

  /// The play history, newest first, with each track's catalogue row:
  /// `{p, t, a, al, d, f, at (ms), e, s?}`. [top] instead lists the most
  /// played tracks of the last [days]: `{..., n, last}`.
  Map<String, Object?> history({
    bool top = false,
    int days = 30,
    int limit = 200,
    LibraryWhere? where,
  }) {
    final catalogue = _catalogueWith(where);
    Map<String, Object?> row(String path) => {
      ...?catalogue[path],
      'p': path,
      if (!catalogue.containsKey(path)) 'missing': true,
    };
    if (top) {
      final since = days <= 0
          ? 0.0
          : _now().subtract(Duration(days: days)).millisecondsSinceEpoch / 1000;
      final byPath = <String, List<num>>{};
      for (final r in _plays(since: since)) {
        if (r['event'] != kListen) continue;
        final v = byPath.putIfAbsent(r['path'] as String, () => [0, 0]);
        v[0] += 1;
        if ((r['at'] as num) > v[1]) v[1] = r['at'] as num;
      }
      final ranked = byPath.entries.toList()
        ..sort((a, b) {
          final c = b.value[0].compareTo(a.value[0]);
          return c != 0 ? c : b.value[1].compareTo(a.value[1]);
        });
      return {
        'rows': [
          for (final e in ranked.take(limit))
            {
              ...row(e.key),
              'n': e.value[0],
              'last': (e.value[1] * 1000).round(),
            },
        ],
      };
    }
    return {
      'rows': [
        for (final r in _plays(newestFirst: true, limit: limit))
          {
            ...row(r['path'] as String),
            'at': ((r['at'] as num) * 1000).round(),
            'e': r['event'],
            if (r['seconds'] case final num s) 's': s.round(),
          },
      ],
    };
  }

  /// The phone's catalogue, plus songs only this Mac holds.
  Map<String, Map<String, Object?>> _catalogueWith(LibraryWhere? where) {
    _refresh();
    if (where == null) return _rows;
    final mac = where.macOnlyRows();
    if (mac.isEmpty) return _rows;
    return {..._rows, for (final r in mac) r['p'] as String: r};
  }

  // ── edits ──────────────────────────────────────────────────────────────

  /// A rule whose order is the rule's: hand edits are refused.
  static bool _live(Map<String, Object?> p) {
    final s = p['smart'];
    return s is Map && s['kind'] != null && s['kind'] != 'walk';
  }

  static const smartKinds = {
    'walk',
    'mostPlayed',
    'recentlyAdded',
    'recentlyPlayed',
    'neverPlayed',
    'genre',
  };
  static const sortKeys = {
    'title',
    'artist',
    'album',
    'added',
    'duration',
    'reverse',
  };

  static final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');
  static String? _color(Object? v) =>
      v is String && _hex.hasMatch(v) ? v.toUpperCase() : null;

  static String _str(Object? v) {
    final s = v == null ? '' : '$v';
    return s.length > 500 ? s.substring(0, 500) : s;
  }

  /// A smart playlist's rule (a JSON string) as a map the page reads; null
  /// for a plain playlist or junk.
  static Map<String, Object?>? _smart(Object? v) {
    if (v is Map) return v.cast<String, Object?>();
    if (v is! String || v.isEmpty) return null;
    try {
      final m = jsonDecode(v);
      return m is Map ? m.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  /// Make an edit asked on the page. Throws [FormatException] when it
  /// doesn't make sense against what is here. Returns `{id, op, ...}`: an
  /// edit made here has `applied: true` and `id` is the playlist's (the page
  /// selects it); one asked of the phone ([asks]) has an `id` the page can
  /// take back with [cancel] until the phone has done it.
  Map<String, Object?> enqueue(Map<String, Object?> body) {
    _refresh();
    final kind = '${body['op'] ?? ''}';
    if (asks.contains(kind)) return _ask(kind, body);
    final r = _edit(kind, body);
    _stale();
    onQueued?.call();
    return r;
  }

  Map<String, Object?> _playlistOf(Object? id, {bool editable = false}) {
    if (id is! num) throw const FormatException('Which playlist?');
    final i = id.toInt();
    for (final p in _playlists) {
      if (p['id'] != i) continue;
      if (editable && _live(p)) {
        throw const FormatException(
          'It is a smart playlist that updates itself. Make it a plain '
          'playlist first',
        );
      }
      return p;
    }
    throw const FormatException('That playlist is no longer here');
  }

  String _name(Map<String, Object?> body, String key) {
    final n = '${body[key] ?? ''}'.trim();
    if (n.isEmpty) throw const FormatException('The name is empty');
    if (n.length > 200) throw const FormatException('The name is too long');
    return n;
  }

  void _checkTaken(String n, {Object? except}) {
    final taken = _playlists.any(
      (p) =>
          p['id'] != except && '${p['name']}'.toLowerCase() == n.toLowerCase(),
    );
    if (taken) throw FormatException('There is already a playlist called $n');
  }

  /// The songs [paths] name, without repeats; refuses a flood.
  List<int> _songs(Object? paths) {
    final ps = <int>[];
    final seen = <int>{};
    for (final p in (paths as List? ?? const [])) {
      if (p is! String) continue;
      final s = _songOfKey(p);
      if (s != null && seen.add(s)) ps.add(s);
    }
    if (ps.length > maxPathsPerOp) {
      throw const FormatException('Too many tracks in one edit');
    }
    return ps;
  }

  Map<String, Object?> _edit(String kind, Map<String, Object?> body) {
    final db = _cat.db;
    var id = 0;
    db.execute('BEGIN IMMEDIATE');
    try {
      switch (kind) {
        case 'create':
          final n = _name(body, 'name');
          _checkTaken(n);
          if (_playlists.length >= maxPlaylists) {
            throw const FormatException('There are too many playlists');
          }
          id = _newPlaylist(n, _color(body['color']));
          _append(id, _songs(body['paths']));
        case 'rename':
          final p = _playlistOf(body['playlist']);
          final n = _name(body, 'name');
          _checkTaken(n, except: p['id']);
          id = p['id'] as int;
          db.execute('UPDATE playlists SET name = ? WHERE id = ?', [n, id]);
        case 'color':
          final p = _playlistOf(body['playlist']);
          final c = _color(body['color']);
          if (c == null) throw const FormatException('Not a colour');
          id = p['id'] as int;
          db.execute('UPDATE playlists SET color = ? WHERE id = ?', [c, id]);
        case 'delete':
          id = _playlistOf(body['playlist'])['id'] as int;
          db.execute('DELETE FROM playlist_entries WHERE playlist_id = ?', [
            id,
          ]);
          db.execute('DELETE FROM playlists WHERE id = ?', [id]);
        case 'add':
          id = _playlistOf(body['playlist'], editable: true)['id'] as int;
          final songs = _songs(body['paths']);
          if (songs.isEmpty) throw const FormatException('No tracks to add');
          _append(id, songs);
        case 'remove':
          id = _playlistOf(body['playlist'], editable: true)['id'] as int;
          final p = body['path'];
          if (p is! String || p.isEmpty) {
            throw const FormatException('Which track?');
          }
          final s = _songOfKey(p);
          if (s != null) {
            db.execute(
              'DELETE FROM playlist_entries WHERE playlist_id = ? '
              'AND song_id = ?',
              [id, s],
            );
          }
        case 'order':
          id = _playlistOf(body['playlist'], editable: true)['id'] as int;
          _order(id, _songs(body['paths']));
        case 'sort':
          final p = _playlistOf(body['playlist'], editable: true);
          id = p['id'] as int;
          final by = '${body['by'] ?? ''}';
          if (!sortKeys.contains(by)) {
            throw const FormatException('Sort by what?');
          }
          _order(id, _songs(_sorted(p['paths'] as List<String>, by)));
        case 'plain':
          final p = _playlistOf(body['playlist']);
          if (p['smart'] is! Map) {
            throw const FormatException('It is not a smart playlist');
          }
          id = p['id'] as int;
          db.execute('UPDATE playlists SET smart = NULL WHERE id = ?', [id]);
        case 'duplicate':
          final p = _playlistOf(body['playlist']);
          final want =
              body['name'] is String && '${body['name']}'.trim().isNotEmpty
              ? '${body['name']}'.trim()
              : '${p['name']} copy';
          id = _newPlaylist(_free(want), p['color'] as String?);
          final songs = db.select(
            'SELECT song_id FROM playlist_entries WHERE playlist_id = ? '
            'ORDER BY position, id',
            [p['id']],
          );
          _append(id, [for (final r in songs) r['song_id'] as int]);
        case 'remove_missing':
          id = _playlistOf(body['playlist'])['id'] as int;
          db.execute(
            'DELETE FROM playlist_entries WHERE playlist_id = ? AND song_id '
            'NOT IN (SELECT song_id FROM files)',
            [id],
          );
        default:
          throw FormatException('Unknown edit: $kind');
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return {
      'id': id,
      'op': kind,
      'playlist': id,
      'applied': true,
      'at': _now().millisecondsSinceEpoch,
    };
  }

  int _newPlaylist(String name, String? color) {
    final db = _cat.db;
    db.execute(
      'INSERT INTO playlists (uid, name, color, smart, created) '
      "VALUES (?, ?, ?, NULL, CAST(strftime('%s','now') AS INTEGER))",
      [_cat.newUid(), name, color],
    );
    return db.lastInsertRowId;
  }

  /// [songs] after the last entry of playlist [id], none that is there.
  void _append(int id, List<int> songs) {
    final db = _cat.db;
    final have = {
      for (final r in db.select(
        'SELECT song_id FROM playlist_entries WHERE playlist_id = ?',
        [id],
      ))
        r['song_id'] as int,
    };
    final last = db.select(
      'SELECT MAX(position) AS p FROM playlist_entries WHERE playlist_id = ?',
      [id],
    ).first['p'];
    var at = last == null ? 0.0 : (last as num) + 1.0;
    for (final s in songs) {
      if (!have.add(s)) continue;
      db.execute(
        'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
        'VALUES (?, ?, ?, ?)',
        [_cat.newUid(), id, s, at],
      );
      at += 1;
    }
  }

  /// [want] first (those in the playlist), then the rest in their order.
  /// Only an entry whose place changed is written.
  void _order(int id, List<int> want) {
    final db = _cat.db;
    final have = [
      for (final r in db.select(
        'SELECT id, song_id, position FROM playlist_entries '
        'WHERE playlist_id = ? ORDER BY position, id',
        [id],
      ))
        (
          id: r['id'] as int,
          song: r['song_id'] as int,
          position: (r['position'] as num).toDouble(),
        ),
    ];
    final bySong = {for (final e in have) e.song: e};
    final seen = <int>{};
    final order = [
      for (final s in want)
        if (bySong.containsKey(s) && seen.add(s)) bySong[s]!,
      for (final e in have)
        if (!seen.contains(e.song)) e,
    ];
    for (var i = 0; i < order.length; i++) {
      if (order[i].position == i.toDouble()) continue;
      db.execute('UPDATE playlist_entries SET position = ? WHERE id = ?', [
        i.toDouble(),
        order[i].id,
      ]);
    }
  }

  /// A name not taken yet: [base], else "[base] 2", "[base] 3", …
  String _free(String base) {
    final taken = {for (final p in _playlists) '${p['name']}'.toLowerCase()};
    var b = base.trim().isEmpty ? 'Playlist' : base.trim();
    if (b.length > 190) b = b.substring(0, 190);
    if (!taken.contains(b.toLowerCase())) return b;
    for (var n = 2; ; n++) {
      if (!taken.contains('$b $n'.toLowerCase())) return '$b $n';
    }
  }

  /// One-shot sorts of a playlist's [paths].
  List<String> _sorted(List<String> paths, String by) {
    if (by == 'reverse') return paths.reversed.toList();
    String f(String p, String k) => '${_rowOf(p)?[k] ?? ''}'.toLowerCase();
    final out = [...paths];
    switch (by) {
      case 'title':
        out.sort((a, b) => f(a, 't').compareTo(f(b, 't')));
      case 'artist':
        out.sort((a, b) {
          final c = f(a, 'a').compareTo(f(b, 'a'));
          return c != 0 ? c : f(a, 'al').compareTo(f(b, 'al'));
        });
      case 'album':
        out.sort((a, b) => f(a, 'al').compareTo(f(b, 'al')));
      case 'duration':
        out.sort(
          (a, b) => ((_rowOf(a)?['d'] as int?) ?? 0).compareTo(
            (_rowOf(b)?['d'] as int?) ?? 0,
          ),
        );
      case 'added':
        out.sort(
          (a, b) => ((_rowOf(b)?['ad'] as int?) ?? 0).compareTo(
            (_rowOf(a)?['ad'] as int?) ?? 0,
          ),
        );
    }
    return out;
  }

  /// An edit only the phone can make: kept until it pulls it.
  Map<String, Object?> _ask(String kind, Map<String, Object?> body) {
    final op = <String, Object?>{'op': kind};
    Map<String, Object?> target() {
      final p = _playlistOf(body['playlist']);
      op['playlist'] = p['id'];
      op['uid'] = p['uid'];
      return p;
    }

    Map<String, Object?> smartOf(Map<String, Object?> p) {
      final s = p['smart'];
      if (s is! Map) throw const FormatException('It is not a smart playlist');
      return s.cast<String, Object?>();
    }

    switch (kind) {
      case 'smart':
        final n = _name(body, 'name');
        _checkTaken(n);
        final r = body['rule'];
        if (r is! Map || !smartKinds.contains(r['kind'])) {
          throw const FormatException('Fill it with what?');
        }
        final size = (r['size'] as num?)?.toInt() ?? 25;
        final rule = <String, Object?>{
          'kind': r['kind'],
          'size': size.clamp(1, 500),
        };
        if (r['kind'] == 'walk') {
          final seed = r['seed'];
          final t = seed is String ? _rows[seed] : null;
          if (t == null) {
            throw const FormatException(
              'Choose a song that is on the phone to start the walk from',
            );
          }
          rule['seed'] = seed;
          rule['seed_label'] = '${t['t']} · ${t['a']}';
          if (r['focused'] == true) rule['focused'] = true;
        }
        if (r['kind'] == 'genre') {
          final g = '${r['genre'] ?? ''}'.trim();
          if (g.isEmpty) throw const FormatException('Which genre?');
          rule['genre'] = g;
        }
        op['name'] = n;
        op['rule'] = rule;
        if (_color(body['color']) case final c?) op['color'] = c;
      case 'refresh':
        smartOf(target());
        if (body['size'] case final num n) op['size'] = n.toInt().clamp(1, 500);
      case 'extend':
        // On from the walk's end, or (with `from`) a fresh walk from one of
        // the playlist's songs: then any playlist the user edits will do.
        final p = target();
        final from = body['from'];
        if (from is String && from.isNotEmpty) {
          final s = p['smart'];
          if (s is Map && s['kind'] != 'walk') {
            throw const FormatException(
              'This playlist updates itself, so songs can\'t be added to it',
            );
          }
          if (_rows[from] == null) {
            throw const FormatException(
              'Choose a song that is on the phone to walk from',
            );
          }
          op['from'] = from;
        } else if (smartOf(p)['kind'] != 'walk') {
          throw const FormatException('Only a seed walk can be extended');
        }
        op['count'] = ((body['count'] as num?)?.toInt() ?? 10).clamp(1, 100);
    }
    op['id'] = 'e${++_seq}';
    op['at'] = _now().millisecondsSinceEpoch;
    pending.add(op);
    _saveOps();
    onQueued?.call();
    return op;
  }

  /// A new playlist from an M3U file's [text]: each entry matched to a
  /// song by path, then file name, then artist and title. Returns the
  /// edit made and how many entries matched and didn't.
  Map<String, Object?> importM3u(String fileName, String text) {
    _refresh();
    var name = fileName.replaceFirst(
      RegExp(r'\.m3u8?$', caseSensitive: false),
      '',
    );
    final all = <String, Map<String, Object?>>{
      ..._rows,
      for (final r in _where?.call()?.macOnlyRows() ?? const [])
        r['p'] as String: r,
    };
    final byName = <String, String?>{};
    final byMeta = <String, String?>{};
    String low(Object? v) => '${v ?? ''}'.trim().toLowerCase();
    for (final t in all.values) {
      final p = t['p'] as String;
      final n = p.split('/').last.toLowerCase();
      byName[n] = byName.containsKey(n) ? null : p;
      final m = '${low(t['a'])}\u0000${low(t['t'])}';
      byMeta[m] = byMeta.containsKey(m) ? null : p;
    }
    final seen = <String>{};
    final paths = <String>[];
    var missed = 0, entries = 0;
    String? artist, title;
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.replaceAll('﻿', '').trim();
      if (line.isEmpty) continue;
      final up = line.toUpperCase();
      if (up.startsWith('#PLAYLIST:')) {
        if (line.substring(10).trim() case final n when n.isNotEmpty) name = n;
        continue;
      }
      if (up.startsWith('#EXTINF:')) {
        final comma = line.indexOf(',');
        final info = comma < 0 ? '' : line.substring(comma + 1).trim();
        final dash = info.indexOf(' - ');
        artist = dash > 0 ? info.substring(0, dash) : null;
        title = dash > 0
            ? info.substring(dash + 3)
            : (info.isEmpty ? null : info);
        continue;
      }
      if (line.startsWith('#')) continue;
      entries++;
      var loc = line.startsWith('file://')
          ? Uri.decodeFull(line.substring(7))
          : line;
      loc = loc.replaceAll('\\', '/');
      String? hit = all.containsKey(loc) ? loc : null;
      hit ??= byName[loc.split('/').last.toLowerCase()];
      if (hit == null && title != null) {
        hit = byMeta['${low(artist)}\u0000${low(title)}'];
      }
      artist = null;
      title = null;
      if (hit == null) {
        missed++;
      } else if (seen.add(hit)) {
        paths.add(hit);
      }
    }
    if (paths.isEmpty) {
      throw FormatException(
        entries == 0
            ? 'That file lists no songs'
            : 'None of its $entries songs are in the library',
      );
    }
    final op = enqueue({
      'op': 'create',
      'name': _free(name.trim().isEmpty ? 'Imported' : name),
      'color': '#FF9F0A',
      'paths': paths,
    });
    return {'op': op, 'matched': paths.length, 'missed': missed};
  }

  /// Take back an edit the phone hasn't made yet.
  bool cancel(String id) {
    final n = pending.length;
    pending.removeWhere((o) => o['id'] == id);
    if (pending.length == n) return false;
    _saveOps();
    return true;
  }

  /// The phone made (or refused) these edits.
  void ack(List results) {
    final done = <String, Map>{
      for (final r in results)
        if (r is Map && r['id'] is String) r['id'] as String: r,
    };
    final now = _now().millisecondsSinceEpoch;
    pending.removeWhere((o) {
      final r = done[o['id']];
      if (r == null) return false;
      if (r['ok'] != true) {
        failures.add({
          'op': o,
          'error': _str(r['error'] ?? 'The phone refused it'),
          'at': now,
        });
      }
      return true;
    });
    if (failures.length > 10) failures.removeRange(0, failures.length - 10);
    _saveOps();
  }

  void dismissFailures() => failures.clear();

  void _saveOps() => _store.tx(() {
    _store.saveList('library_ops', pending);
    _store.setValue('meta', 'library_op_seq', _seq);
  });

  /// What the phone pulls.
  List<Map<String, Object?>> get wire => [
    for (final o in pending)
      {
        for (final e in o.entries)
          if (e.key != 'at') e.key: e.value,
      },
  ];
}

class _GroupAcc {
  _GroupAcc(this.name);
  final String name;
  int count = 0;
  int seconds = 0;
  int plays = 0;
  String? artist;
  String year = '';
  final Set<String> _artists = {};
  final Set<String> _albums = {};
  final List<String> _covers = [];

  void add({
    required String p,
    required int seconds,
    required int plays,
    required List<String> artists,
    required String album,
    String year = '',
  }) {
    count++;
    this.seconds += seconds;
    this.plays += plays;
    for (final a in artists) {
      if (a.isEmpty) continue;
      _artists.add(a);
      artist = artist == null || artist == a ? a : 'Various artists';
    }
    if (album.isNotEmpty) _albums.add(album);
    if (this.year.isEmpty && year.isNotEmpty) this.year = year;
    if (p.isNotEmpty && !_covers.contains(p) && _covers.length < 4) {
      _covers.add(p);
    }
  }

  Map<String, Object?> toJson({
    bool isAlbum = false,
    bool withCounts = false,
  }) => {
    'name': name,
    'count': count,
    'seconds': seconds,
    'plays': plays,
    'covers': _covers,
    if (isAlbum && artist != null) 'artist': artist,
    if (isAlbum && year.isNotEmpty) 'year': year,
    if (!isAlbum && !withCounts) 'albums': _albums.length,
    if (withCounts) 'artists': _artists.length,
    if (withCounts) 'albums': _albums.length,
  };
}
