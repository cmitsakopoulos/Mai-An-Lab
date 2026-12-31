import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' show md5;
import 'package:mai_an_core/acoustic_geometry.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_graph.dart';
import 'package:mai_an_core/song_match.dart' show coverOfSong;
import 'package:mai_an_core/text_fold.dart';
import 'package:sqlite3/sqlite3.dart';

/// A song this computer holds, as [SubsonicLibrary] gives it out.
class SubSong {
  SubSong(this.id, this.uid);
  final int id;
  final String uid;
  String title = '', artist = '', genre = '';
  int? year, track, disc, bpm;
  int seconds = 0, plays = 0;
  double added = 0, played = 0;
  String? cover;
  late SubAlbum album;

  /// Whose song it is, then its guests.
  final main = <SubArtist>[], guests = <SubArtist>[];

  /// The best file of it here: a `files` row with its location's uid.
  late Map<String, Object?> file;
  late String hay;
}

class SubAlbum {
  SubAlbum(this.uid, this.title, this.artist);
  final String uid, title;
  final SubArtist artist;
  int? year;
  String genre = '';
  String? cover;
  final songs = <SubSong>[];
  int get seconds => songs.fold<int>(0, (n, s) => n + s.seconds);
  int get plays => songs.fold<int>(0, (n, s) => n + s.plays);
  double get added => songs.fold<double>(0, (n, s) => max(n, s.added));
  double get played => songs.fold<double>(0, (n, s) => max(n, s.played));
  late String hay;
}

class SubArtist {
  SubArtist(this.uid, this.name);
  final String uid, name;
  String? picture;

  /// The albums of theirs, and those they have a song of their own on.
  final albums = <SubAlbum>{};
  final songs = <SubSong>[];
  late final String hay = fold(name);

  /// What it is filed under: without a leading article.
  late final String sort = () {
    for (final a in SubsonicLibrary.articles) {
      if (hay.length > a.length + 1 && hay.startsWith('$a ')) {
        return hay.substring(a.length + 1);
      }
    }
    return hay;
  }();
}

typedef SubPlaylist = ({
  String uid,
  String name,
  double created,
  List<SubSong> songs,
});

/// The library as Subsonic apps see it: the songs this computer has a file
/// of, read from the catalogue once and again only when it changes.
class SubsonicLibrary {
  SubsonicLibrary(this._catalogue, {Random? random})
    : _random = random ?? Random();

  final Catalogue Function() _catalogue;
  final Random _random;

  static const articles = ['the', 'el', 'la', 'los', 'las', 'le', 'les'];

  String _key = '';
  var songs = <String, SubSong>{};
  var albums = <String, SubAlbum>{};
  var artists = <String, SubArtist>{};
  var playlists = <String, SubPlaylist>{};

  Database get db => _catalogue().db;

  void refresh() {
    final d = db;
    final key =
        '${identityHashCode(d)}-'
        '${d.select('SELECT total_changes() AS n').first['n']}-'
        '${d.select('PRAGMA data_version').first.values.first}';
    if (key == _key) return;
    _read(d);
    _key = key;
  }

  static String _text(Object? a, [Object? b]) {
    for (final v in [a, b]) {
      if (v != null && '$v'.trim().isNotEmpty) return '$v'.trim();
    }
    return '';
  }

  static int? _year(Object? v) {
    final m = RegExp(r'\d{4}').firstMatch('${v ?? ''}');
    return m == null ? null : int.parse(m[0]!);
  }

  /// An id other apps can carry anywhere: ours for an album or an artist is
  /// made of its name, with a character in it that XML can't write.
  static String _id(Object? uid) => md5.convert(utf8.encode('$uid')).toString();

  void _read(Database d) {
    final arts = <int, SubArtist>{}, albs = <int, SubAlbum>{};
    final byId = <int, SubSong>{};
    // Only a picture that can be sent is named.
    final pics = {
      for (final r in d.select(
        'SELECT hash FROM artwork WHERE thumb IS NOT NULL',
      ))
        r['hash'],
    };
    String? pic(Object? h) => pics.contains(h) ? h as String : null;
    for (final r in d.select('SELECT id, uid, name, picture FROM artists')) {
      arts[r['id'] as int] = SubArtist(_id(r['uid']), '${r['name']}')
        ..picture = pic(r['picture']);
    }
    for (final r in d.select(
      'SELECT id, uid, artist_id, title, year, genre, artwork FROM albums',
    )) {
      final by = arts[r['artist_id']];
      if (by == null) continue;
      albs[r['id'] as int] = SubAlbum(_id(r['uid']), '${r['title']}', by)
        ..year = _year(r['year'])
        ..genre = _text(r['genre'])
        ..cover = pic(r['artwork']);
    }
    // Another computer's folders are in the catalogue without a root.
    for (final r in d.select(
      'SELECT s.id, s.uid, s.title, s.artist, s.album_id, s.track_no, '
      's.disc_no, s.year, s.genre, s.duration AS sd, s.artwork, f.path, '
      'f.codec, f.bitrate, f.sample_rate, f.bit_depth, f.channels, f.size, '
      'f.duration, f.added, l.uid AS loc, sf.bpm '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      "AND l.kind != 'phone' AND l.root IS NOT NULL "
      'JOIN songs s ON s.id = f.song_id '
      'LEFT JOIN song_features sf ON sf.song_id = s.id ORDER BY f.id',
    )) {
      final album = albs[r['album_id']];
      if (album == null) continue;
      final id = r['id'] as int, added = (r['added'] as num).toDouble();
      final have = byId[id];
      if (have != null) {
        have.added = min(have.added, added);
        if (qualityRank(r) > qualityRank(have.file)) have.file = Map.of(r);
        continue;
      }
      byId[id] = SubSong(id, '${r['uid']}')
        ..title = _text(r['title'], '${r['path']}'.split('/').last)
        ..artist = _text(r['artist'], album.artist.name)
        ..genre = _text(r['genre'], album.genre)
        ..year = _year(r['year']) ?? album.year
        ..track = r['track_no'] as int?
        ..disc = r['disc_no'] as int?
        ..bpm = switch ((r['bpm'] as num?)?.round()) {
          0 => null,
          final n => n,
        }
        ..seconds = ((r['duration'] ?? r['sd']) as num?)?.round() ?? 0
        ..added = added
        ..cover = pic(r['artwork']) ?? album.cover
        ..album = album
        ..file = Map.of(r);
    }
    for (final r in d.select(
      'SELECT song_id, artist_id, role FROM song_artists '
      "WHERE role IN ('main', 'featured') ORDER BY song_id, position",
    )) {
      final s = byId[r['song_id']], a = arts[r['artist_id']];
      if (s != null && a != null) {
        (r['role'] == 'main' ? s.main : s.guests).add(a);
      }
    }
    for (final r in d.select(
      'SELECT song_id, COUNT(*) AS n, MAX(at) AS at FROM plays '
      "WHERE event = 'completed' GROUP BY song_id",
    )) {
      byId[r['song_id']]
        ?..plays = r['n'] as int
        ..played = (r['at'] as num).toDouble();
    }
    for (final s in byId.values) {
      if (s.main.isEmpty) s.main.add(s.album.artist);
      s.album.songs.add(s);
      s.album.cover ??= s.cover;
      s.album.artist.albums.add(s.album);
      for (final a in s.main) {
        a.albums.add(s.album);
      }
      for (final a in {...s.main, ...s.guests}) {
        a.songs.add(s);
      }
      s.hay = fold('${s.title} ${s.artist} ${s.album.title}');
    }
    for (final a in albs.values) {
      a.songs.sort((x, y) {
        final c = (x.disc ?? 1).compareTo(y.disc ?? 1);
        if (c != 0) return c;
        final t = (x.track ?? 1 << 20).compareTo(y.track ?? 1 << 20);
        return t != 0 ? t : x.title.compareTo(y.title);
      });
      a.hay = fold('${a.title} ${a.artist.name}');
    }
    songs = {for (final s in byId.values) s.uid: s};
    albums = {
      for (final a in albs.values)
        if (a.songs.isNotEmpty) a.uid: a,
    };
    artists = {
      for (final a in arts.values)
        if (a.albums.isNotEmpty || a.songs.isNotEmpty) a.uid: a,
    };
    playlists = {};
    final entries = <Object?, List<SubSong>>{};
    for (final r in d.select(
      'SELECT playlist_id, song_id FROM playlist_entries '
      'ORDER BY playlist_id, position, id',
    )) {
      final s = byId[r['song_id']];
      if (s != null) (entries[r['playlist_id']] ??= []).add(s);
    }
    for (final r in d.select(
      'SELECT id, uid, name, created FROM playlists '
      'ORDER BY name COLLATE NOCASE, id',
    )) {
      playlists['${r['uid']}'] = (
        uid: '${r['uid']}',
        name: '${r['name']}',
        created: (r['created'] as num?)?.toDouble() ?? 0,
        songs: entries[r['id']] ?? const [],
      );
    }
  }

  /// The genres [text] names: "Rap, Pop" is two.
  static List<String> genresOf(String text) => [
    for (final g in text.split(RegExp('[,;/]')))
      if (g.trim().isNotEmpty) g.trim(),
  ];

  static bool hasGenre(String text, String genre) =>
      genresOf(text).any((g) => g.toLowerCase() == genre.toLowerCase());

  /// Those of [all] with every word of [query]; all of them without one.
  static List<T> matching<T>(
    Iterable<T> all,
    String query,
    String Function(T) hay,
  ) {
    final words = fold(
      query,
    ).replaceAll('"', ' ').split(RegExp(r'[\s*]+')).where((w) => w.isNotEmpty);
    return [
      for (final x in all)
        if (words.every(hay(x).contains)) x,
    ];
  }

  List<T> shuffled<T>(Iterable<T> all) => all.toList()..shuffle(_random);

  // ── how songs sound ──

  String _soundKey = '';
  AcousticGeometry? _sound;
  final _row = <int, int>{};

  AcousticGeometry? get _geometry {
    final key = '${identityHashCode(db)}|${songGraphStamp(db)}';
    if (key != _soundKey) {
      _soundKey = key;
      _sound = songGeometry(db);
      _row.clear();
      for (final (i, p) in (_sound?.paths ?? const <String>[]).indexed) {
        _row[int.parse(p)] = i;
      }
    }
    return _sound;
  }

  /// How far each song is from the point [from], nearest first.
  List<({SubSong song, double far})> _near(
    AcousticGeometry g,
    List<double> from,
  ) => [
    for (final s in songs.values)
      if (_row[s.id] case final i?) (song: s, far: _far(g.row(i), from)),
  ]..sort((a, b) => a.far.compareTo(b.far));

  static double _far(List<double> a, List<double> b) {
    var d = 0.0;
    for (var i = 0; i < a.length; i++) {
      d += (a[i] - b[i]) * (a[i] - b[i]);
    }
    return sqrt(d);
  }

  /// The [count] songs that sound most like [song], with how alike they are:
  /// 1 the same, 0.5 as far as the middle song of the library.
  List<({SubSong song, double alike})> similar(SubSong song, int count) {
    final g = _geometry, at = _row[song.id];
    if (g == null || at == null) return const [];
    final all = _near(g, g.row(at))..removeWhere((x) => x.song == song);
    if (all.isEmpty) return const [];
    final middle = max(all[all.length ~/ 2].far, 1e-6);
    return [
      for (final x in all.take(count))
        (song: x.song, alike: 1 / (1 + x.far / middle)),
    ];
  }

  /// At most [count] songs that go from [from] to [to] by sound, step by
  /// step, both of them included.
  List<({SubSong song, double alike})> path(
    SubSong from,
    SubSong to,
    int count,
  ) {
    final g = _geometry, a = _row[from.id], b = _row[to.id];
    if (g == null || a == null || b == null) return const [];
    final start = g.row(a), end = g.row(b);
    final all = _near(g, start);
    final middle = max(all[all.length ~/ 2].far, 1e-6);
    final used = {from, to};
    final out = [from];
    for (var i = 1; i < count - 1; i++) {
      final t = i / (count - 1);
      final want = [
        for (var c = 0; c < g.dims; c++) start[c] + (end[c] - start[c]) * t,
      ];
      SubSong? best;
      var far = double.infinity;
      for (final x in all) {
        if (used.contains(x.song)) continue;
        final d = _far(g.row(_row[x.song.id]!), want);
        if (d < far) (best, far) = (x.song, d);
      }
      if (best == null) break;
      used.add(best);
      out.add(best);
    }
    if (from != to && count > 1) out.add(to);
    return [
      for (final s in out)
        (song: s, alike: 1 / (1 + _far(g.row(_row[s.id]!), start) / middle)),
    ];
  }

  /// A song whose own file holds the picture [hash], for a larger copy of
  /// it; null when it came from elsewhere.
  SubSong? fileWith(String hash) {
    final r = db.select('SELECT origin FROM artwork WHERE hash = ?', [hash]);
    if (r.isEmpty || r.first['origin'] != 'file') return null;
    for (final s in songs.values) {
      if (s.cover == hash && coverOfSong(db, s.uid)?.hash == hash) return s;
    }
    return null;
  }
}
