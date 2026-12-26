import 'dart:convert';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';

/// What an Edit can't do, in words for the page.
class EditRefused implements Exception {
  const EditRefused(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The Edit of the control page: a song, an album, an artist or a playlist
/// put right by hand (core [Edits], the same as on the phone), from a
/// right-click anywhere or from Metadata.
class LibraryEdit {
  LibraryEdit(
    this._cat, {
    required this.songOf,
    required String version,
    this.onSaved,
    this.onPictureOff,
    List<PictureSource> Function()? sources,
    ArtWeb Function()? web,
  }) : _makeSources = sources,
       _makeWeb = web,
       _agent = 'MaiAnCompanion/$version'; // the app, never whose it is

  final Catalogue _cat;

  /// The song a row of the page stands for (a phone's path, `song:<id>`).
  final int? Function(String ref) songOf;

  /// Songs whose files or covers follow were changed.
  final void Function(List<String> refs)? onSaved;

  /// A picture was taken off.
  final void Function()? onPictureOff;

  final String _agent;
  final List<PictureSource> Function()? _makeSources;
  final ArtWeb Function()? _makeWeb;

  Database get _db => _cat.db;
  Edits get _edits => Edits(_cat, author: 'mac');

  /// Kept: each asks at its own pace.
  List<PictureSource>? _kept;
  List<PictureSource> get _sources => _kept ??=
      _makeSources?.call() ??
      [DeezerSource(userAgent: _agent), MusicBrainzSource(userAgent: _agent)];
  ArtWeb? _art;
  ArtWeb get _web => _art ??= _makeWeb?.call() ?? ArtWeb(userAgent: _agent);

  static EditKind _kind(Object? v) =>
      EditKind.values.asNameMap()['$v'] ??
      (throw const EditRefused('What should be edited?'));

  static String _text(Object? v) => '${v ?? ''}'.trim();

  /// The Edit of what [q] says: a `kind`, and its `uid`, or a song by its row
  /// (`ref`), an album by a song on it (`ref`) or its `name`, an artist by
  /// `name`, a playlist by its `id`. Answers the `item` ([Edits.read]) and the
  /// `words` to pick from; or `choices`, when several albums go by that name.
  /// The kind `songs` is several at once, by their `refs` ([_several]).
  Map<String, Object?> read(Map<String, Object?> q) {
    if (q['kind'] == 'songs') {
      return {'kind': 'songs', 'item': _several(q['refs'])};
    }
    final kind = _kind(q['kind']);
    var uid = _text(q['uid']);
    if (uid.isEmpty) {
      final found = _find(kind, q);
      if (found.length > 1) return {'kind': kind.name, 'choices': found};
      uid = found.isEmpty ? '' : '${found.single['uid']}';
    }
    final item = uid.isEmpty ? null : _edits.read(kind, uid);
    if (item == null) {
      throw const EditRefused('It is no longer in your library');
    }
    final w = editWords(_db);
    return {
      'kind': kind.name,
      'item': {
        ...item,
        // What a name would come apart into, to start from.
        if (item['joint'] case final List<Object?> joint)
          'joint': [
            for (final j in joint.cast<Map<String, Object?>>())
              {...j, 'parts': namesWritten('${j['name']}')},
          ],
      },
      'refs': _refs(kind, uid, limit: 1),
      'words': {
        if (kind == EditKind.song || kind == EditKind.artist)
          'artists': w.artists,
        if (kind == EditKind.artist) 'genres': w.genres,
        if (kind == EditKind.artist) 'countries': _countries(w.countries),
      },
      'sources': [for (final s in _sources) s.name],
    };
  }

  /// Every country to pick from: those the library has first.
  static List<Map<String, Object?>> _countries(List<String> here) {
    final top = here.take(8).toSet();
    final rest = {...kCountryNames.keys, ...here}.difference(top).toList()
      ..sort((a, b) => countryLabel(a).compareTo(countryLabel(b)));
    return [
      for (final c in [...top, ...rest])
        {'code': c, 'name': countryLabel(c), 'here': top.contains(c)},
    ];
  }

  /// The most songs changed at once.
  static const maxSongs = 5000;

  static const _severalFields = [
    'artist',
    'album_artist',
    'album',
    'genre',
    'year',
    'disc_no',
    'composer',
  ];

  /// The songs of [refs], in that order: what they all say, and in `mixed`
  /// the fields where they differ.
  Map<String, Object?> _several(Object? refs) {
    final ids = <int>{
      if (refs is List)
        for (final r in refs) ?songOf('$r'),
    }.toList();
    if (ids.length > maxSongs) {
      throw const EditRefused('That is too many songs at once');
    }
    final said = {for (final f in _severalFields) f: <String>{}};
    final there = <int>{};
    for (var i = 0; i < ids.length; i += 500) {
      final some = ids.sublist(i, min(i + 500, ids.length));
      for (final s in _db.select(
        'SELECT id, ${_severalFields.join(', ')} FROM songs '
        'WHERE id IN (${List.filled(some.length, '?').join(',')})',
        some,
      )) {
        there.add(s['id'] as int);
        said.forEach((f, all) => all.add(_text(s[f])));
      }
    }
    if (there.isEmpty) {
      throw const EditRefused('They are no longer in your library');
    }
    return {
      'ids': ids.where(there.contains).toList(),
      'mixed': [
        for (final MapEntry(key: f, value: all) in said.entries)
          if (all.length > 1) f,
      ],
      for (final MapEntry(key: f, value: all) in said.entries)
        if (all.length == 1) f: all.single,
    };
  }

  List<Map<String, Object?>> _find(EditKind kind, Map<String, Object?> q) {
    final ref = _text(q['ref']), name = _text(q['name']);
    final song = ref.isEmpty ? null : songOf(ref);
    List<Map<String, Object?>> rows(String sql, List<Object?> args) => [
      for (final r in _db.select(sql, args)) {...r},
    ];
    const albums =
        'SELECT al.uid, al.title AS name, ar.name AS artist, '
        '(SELECT COUNT(*) FROM songs x WHERE x.album_id = al.id) AS songs '
        'FROM albums al JOIN artists ar ON ar.id = al.artist_id ';
    return switch (kind) {
      EditKind.song => rows('SELECT uid FROM songs WHERE id = ?', [song]),
      EditKind.album when song != null => rows(
        '$albums JOIN songs s ON s.album_id = al.id WHERE s.id = ?',
        [song],
      ),
      EditKind.album => rows(
        '$albums WHERE al.title = ? ORDER BY songs DESC, ar.name',
        [name],
      ).where((a) => a['songs'] != 0).toList(),
      EditKind.artist => rows('SELECT uid FROM artists WHERE uid = ?', [
        Entities.artistUid(Entities.keyOf(_cat.entities.canonicalOf(name))),
      ]),
      EditKind.playlist => rows('SELECT uid FROM playlists WHERE id = ?', [
        int.tryParse(_text(q['id'])),
      ]),
    };
  }

  /// The rows the pages show of what [uid] is about: each song by its number,
  /// and by its files at phones.
  List<String> _refs(EditKind kind, String uid, {int limit = 2000}) {
    final (where, args) = switch (kind) {
      EditKind.song => ('s.uid = ?', [uid]),
      EditKind.album => (
        's.album_id = (SELECT id FROM albums WHERE uid = ?)',
        [uid],
      ),
      _ => (null, const <Object?>[]),
    };
    if (where == null) return const [];
    return [
      for (final r in _db.select(
        'SELECT s.id, (SELECT group_concat(f.path, char(10)) FROM files f '
        "JOIN locations l ON l.id = f.location_id AND l.kind = 'phone' "
        'WHERE f.song_id = s.id) AS paths FROM songs s WHERE $where LIMIT ?',
        [...args, limit],
      )) ...[
        ...'${r['paths'] ?? ''}'.split('\n').where((p) => p.isNotEmpty),
        'song:${r['id']}',
      ],
    ];
  }

  /// Saves what the page changed: `{kind, uid, changes, picture}`, where the
  /// picture is `{jpeg: base64}`, `{url}` (one of [pictures]) or `{off: true}`,
  /// with `song_only` when it is not the whole album's. Answers the `uid` it
  /// goes by now, and the `refs` whose covers may be others.
  Future<Map<String, Object?>> save(Map<String, Object?> b) async {
    final kind = _kind(b['kind']);
    final uid = _text(b['uid']), changes = b['changes'];
    final picture = await _picture(b['picture']);
    final before = {..._refs(kind, uid), ..._albumRefs(kind, uid, picture)};
    final String? now;
    try {
      now = _edits.apply(
        kind,
        uid,
        changes is Map ? changes.cast<String, Object?>() : const {},
        picture: picture,
      );
    } on NameTaken catch (e) {
      throw EditRefused('$e');
    } on ArgumentError catch (e) {
      throw EditRefused('${e.message}: ${e.invalidValue}');
    }
    if (now == null) {
      throw const EditRefused('It is no longer in your library');
    }
    final refs = {
      ...before,
      ..._refs(kind, now),
      ..._albumRefs(kind, now, picture),
    }.toList();
    onSaved?.call(refs);
    if (picture != null && picture.picture == null) onPictureOff?.call();
    return {'uid': now, 'refs': refs, 'item': _edits.read(kind, now)};
  }

  /// A song's cover is its whole album's, unless it is only the song's.
  List<String> _albumRefs(EditKind kind, String uid, PictureChange? p) {
    if (kind != EditKind.song || p == null || p.songOnly) return const [];
    final album = _edits.read(kind, uid)?['album_uid'];
    return album is String ? _refs(EditKind.album, album) : const [];
  }

  Future<PictureChange?> _picture(Object? v) async {
    if (v is! Map) return null;
    final only = v['song_only'] == true;
    if (v['off'] == true) return PictureChange(null, songOnly: only);
    ArtPicture? p;
    if (v['url'] case final String url) {
      try {
        p = await _web.small(url);
      } on SourceUnavailable {
        throw const EditRefused(
          'That picture can’t be fetched right now. Try again later',
        );
      }
    } else if (v['jpeg'] case final String jpeg) {
      try {
        p = ArtPicture(base64Decode(jpeg));
      } on FormatException {
        p = null;
      }
    }
    if (p == null || !p.fits) {
      throw const EditRefused('That picture can’t be used');
    }
    return PictureChange(p, songOnly: only);
  }

  /// Pictures online to choose from: of the artist `artist`, or with `album`
  /// covers of that. The page asks each of the `sources` it was told of on
  /// its own (`from`), so that a quick one doesn't wait for a slow one.
  Future<List<Map<String, Object?>>> pictures(Map<String, Object?> b) async {
    final album = _text(b['album']), artist = _text(b['artist']);
    final from = _text(b['from']);
    if (album.isEmpty && artist.isEmpty) return const [];
    try {
      return [
        for (final o in await findPictures(
          _sources.where((s) => from.isEmpty || s.name == from),
          artist: artist,
          album: album.isEmpty ? null : album,
        ).fold(const <PictureOffer>[], (_, more) => more))
          {...o.toJson(), 'thumb': smallArtUrl(o.url)},
      ];
    } on SourceUnavailable {
      throw const EditRefused(
        'Couldn’t reach Deezer or MusicBrainz. Try again later',
      );
    }
  }

  void close() {
    _art?.close();
    for (final s in _kept ?? const <PictureSource>[]) {
      if (s case final SongSource s) s.close();
    }
  }
}
