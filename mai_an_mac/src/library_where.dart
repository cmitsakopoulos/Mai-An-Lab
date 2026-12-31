import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'library_link.dart' show creditFields;

/// Where each song is (Library 4.0 step 2.10): every copy of it, on the
/// phone and in this Mac's folders and drives, for the Library's Where
/// column, its filters and its quality sort. Rebuilt from `catalogue.db`
/// whenever it changed (this connection's writes or a scan's).
class LibraryWhere {
  LibraryWhere(this._cat, {this.phoneLive, this.peers, this.kept, this.away});
  final Catalogue _cat;

  /// The other computers in the household by catalogue id: the name they
  /// go by here, and whether they answered their last round (5.0 D.2).
  final Map<String, ({String name, bool on})> Function()? peers;

  /// The songs marked "Keep on this computer", by uid (5.0 D.3).
  final Set<String> Function()? kept;

  /// Whether the drive with location `id`'s folder is away.
  final bool Function(int id)? away;
  final _uidOf = <int, String>{};

  /// Whether the phone is connected now (its copies show greyed when not).
  final bool Function()? phoneLive;

  String _key = '';
  final _songOfPath = <String, int>{};
  final _phonePathOf = <int, String>{};
  final _macRow = <String, Map<String, Object?>>{};
  final _copies = <int, List<Map<String, Object?>>>{};
  final _macOnly = <Map<String, Object?>>[];

  /// Filters the Library offers.
  static const filters = {'mac_only', 'phone_only', 'lossless', 'stale'};

  void _refresh() {
    final db = _cat.db;
    // A drive unplugged or the phone gone changes nothing in the
    // database, so whether each location is there now is part of the key.
    final live = phoneLive?.call() ?? false;
    final online = <int, bool>{
      for (final l in db.select('SELECT id, kind, root FROM locations'))
        l['id'] as int: l['kind'] == 'phone'
            ? live
            : l['root'] != null &&
                  Directory(l['root'] as String).existsSync() &&
                  !(away?.call(l['id'] as int) ?? false),
    };
    final peers = this.peers?.call() ?? const {};
    final key =
        '${[for (final e in peers.entries) '${e.key}=${e.value.name}:${e.value.on}'].join(',')}-'
        '${db.select('SELECT total_changes() AS n').first['n']}-'
        '${db.select('PRAGMA data_version').first.values.first}-'
        '${online.entries.where((e) => e.value).map((e) => e.key).join(',')}';
    if (key == _key) return;
    _key = key;
    _songOfPath.clear();
    _phonePathOf.clear();
    _uidOf.clear();
    _macRow.clear();
    _copies.clear();
    _macOnly.clear();
    for (final r in db.select(
      'SELECT f.song_id, f.path, f.codec, f.bit_depth, f.bitrate, '
      'f.sample_rate, f.added, f.duration, l.device, l.id AS lid, l.kind, ${Catalogue.locationName} AS name, l.root, '
      'd.name AS dname, s.uid AS suid, '
      // Only where tags are written: elsewhere nothing is waiting.
      '(l.write_tags = 1 AND ${Catalogue.staleWhere}) AS stale '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'JOIN songs s ON s.id = f.song_id '
      'LEFT JOIN devices d ON d.uid = l.device',
    )) {
      // Another computer's folder (5.0 D.2): mirrored here with no root.
      final away = r['kind'] != 'phone' && r['root'] == null;
      final kind = away ? 'computer' : r['kind'] as String;
      final sid = r['song_id'] as int;
      _uidOf[sid] = r['suid'] as String;
      if (kind == 'phone') {
        _songOfPath[r['path'] as String] = sid;
        _phonePathOf[sid] ??= r['path'] as String;
      }
      final on = away
          ? peers[r['device']]?.on ?? false
          : online[r['lid']] ?? false;
      (_copies[sid] ??= []).add({
        'k': kind,
        'n': away
            ? peers[r['device']]?.name ?? r['dname'] ?? 'Another computer'
            : r['name'],
        'f': r['codec'],
        'codec': r['codec'],
        'bit_depth': r['bit_depth'],
        'bitrate': r['bitrate'],
        'sample_rate': r['sample_rate'],
        'added': r['added'],
        'duration': r['duration'],
        'on': on,
        'stale': r['stale'] == 1,
      });
    }
    for (final list in _copies.values) {
      // The phone's first (it's the master), then the best.
      list.sort((a, b) {
        final p = (a['k'] == 'phone' ? 0 : 1) - (b['k'] == 'phone' ? 0 : 1);
        if (p != 0) return p;
        return qualityRank(b).compareTo(qualityRank(a));
      });
    }
    final macOnlyIds = [
      for (final e in _copies.entries)
        if (!e.value.any((c) => c['k'] == 'phone')) e.key,
    ];
    final credits = macOnlyIds.isEmpty ? null : _cat.entities.credits();
    for (var i = 0; i < macOnlyIds.length; i += 500) {
      final ids = macOnlyIds.sublist(i, (i + 500).clamp(0, macOnlyIds.length));
      for (final s in db.select(
        'SELECT id, title, artist, album, genre, year, duration FROM songs '
        'WHERE id IN (${List.filled(ids.length, '?').join(',')})',
        ids,
      )) {
        final copies = _copies[s['id']]!;
        final best = _best(copies)!;
        _macOnly.add({
          'p': 'song:${s['id']}',
          't': s['title'],
          ...creditFields(credits![s['id']], '${s['artist'] ?? ''}'),
          'al': s['album'],
          'g': s['genre'],
          'y': s['year'],
          'd': ((s['duration'] ?? best['duration']) as num?)?.round() ?? 0,
          'f': best['codec'],
          'br': best['bitrate'],
          'ad': copies
              .map((c) => (c['added'] as num?) ?? 0)
              .reduce((a, b) => a < b ? a : b)
              .round(),
          'mac': true,
        });
        _macRow[_macOnly.last['p'] as String] = _macOnly.last;
      }
    }
  }

  static Map<String, Object?>? _best(List<Map<String, Object?>> copies) {
    Map<String, Object?>? best;
    for (final c in copies) {
      if (best == null || qualityRank(c) > qualityRank(best)) {
        best = c;
      }
    }
    return best;
  }

  /// Songs with a copy here and none on the phone, as Library rows
  /// (`p: song:<id>`, `mac: true`).
  List<Map<String, Object?>> macOnlyRows() {
    _refresh();
    return _macOnly;
  }

  /// The song a Library row stands for: `song:<id>` (a song only this Mac
  /// holds), or the phone's path of it; null when none. The phone names a
  /// song it streams `song:<uid>`.
  int? songIdOfRow(String p) {
    if (p.startsWith('song:')) {
      final key = p.substring(5);
      return int.tryParse(key) ?? _cat.songIdByUid(key);
    }
    _refresh();
    return _songOfPath[p];
  }

  /// The path of the Library row of the song [ref] names, however the phone
  /// or this computer names it; [ref] itself when it is no song of the
  /// library.
  String rowPathOf(String ref) {
    _refresh();
    if (_songOfPath.containsKey(ref)) return ref;
    final id = songIdOfRow(ref);
    return id == null ? ref : _phonePathOf[id] ?? 'song:$id';
  }

  /// The Library row for `song:<id>` path [p] (a song only this Mac
  /// holds), or null.
  Map<String, Object?>? rowFor(String p) {
    _refresh();
    return _macRow[p] ?? _macRow[rowPathOf(p)];
  }

  /// Plays heard on this Mac (2.9) from [since] up to [until] (epoch s),
  /// oldest first, as the Library's plays: `{path, at, event, seconds}`,
  /// the path being the phone's copy when it has one, else `song:<id>`.
  List<Map<String, Object?>> macPlays({double since = 0, double? until}) {
    _refresh();
    return [
      for (final r in _cat.db.select(
        "SELECT song_id, at, event, seconds FROM plays WHERE device = 'mac' "
        'AND at >= ? AND at < ? ORDER BY at',
        [since, until ?? double.maxFinite],
      ))
        {
          'path': _phonePathOf[r['song_id']] ?? 'song:${r['song_id']}',
          'at': r['at'],
          'event': r['event'],
          'seconds': r['seconds'],
        },
    ];
  }

  /// Every copy of the song behind Library row path [p].
  List<Map<String, Object?>> copiesOf(String p) {
    _refresh();
    final sid = songIdOfRow(p);
    return sid == null ? const [] : (_copies[sid] ?? const []);
  }

  /// Whether the song of row path [p] is marked to keep here (5.0 D.3).
  bool isKept(String p) {
    final k = kept?.call();
    if (k == null || k.isEmpty) return false;
    final sid = songIdOfRow(p);
    return sid != null && k.contains(_uidOf[sid]);
  }

  /// The phone's file of [ref] (one of its paths, or `song:<id or uid>`).
  String? phoneFileOf(String ref) {
    _refresh();
    if (_songOfPath.containsKey(ref)) return ref;
    if (!ref.startsWith('song:')) return null;
    final key = ref.substring(5);
    final id = int.tryParse(key) ?? _cat.songIdByUid(key);
    return id == null ? null : _phonePathOf[id];
  }

  /// The phone's path of each of these songs (uids) that it holds.
  Map<String, String> phonePathsOf(Iterable<String> uids) {
    _refresh();
    final want = uids.toSet();
    return {
      for (final e in _phonePathOf.entries)
        if (_uidOf[e.key] case final u? when want.contains(u)) u: e.value,
    };
  }

  /// Whether row path [p] passes [filter] (one of [filters]).
  bool passes(String p, String filter) {
    final cs = copiesOf(p);
    return switch (filter) {
      'mac_only' => p.startsWith('song:'),
      'phone_only' =>
        !p.startsWith('song:') && cs.every((c) => c['k'] == 'phone'),
      'lossless' => cs.any(isLosslessFile),
      'stale' => cs.any((c) => c['stale'] == true),
      _ => true,
    };
  }

  /// The best copy's rank, for sorting by quality.
  int rank(String p) {
    final b = _best(copiesOf(p));
    return b == null ? -1 : qualityRank(b);
  }

  /// What the Where column shows for row path [p]: `{k, n, f, ll, on,
  /// stale}` per copy, the phone's first.
  List<Map<String, Object?>> column(String p) => [
    for (final c in copiesOf(p))
      {
        'k': c['k'],
        'n': c['n'],
        'f': '${c['f'] ?? ''}'.toUpperCase(),
        'll': isLosslessFile(c),
        'on': c['on'],
        if (c['stale'] == true) 'stale': true,
      },
  ];
}
