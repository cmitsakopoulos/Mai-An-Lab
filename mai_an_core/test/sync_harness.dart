import 'dart:convert';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';

/// A simulated device: its own in-memory database, catalogue, location and
/// sync engine. Time is its own, set by the test.
class Dev {
  Dev(this.name, {int seed = 1}) {
    db = sqlite3.openInMemory();
    cat = Catalogue(db, random: Random(seed));
    uid = 'dev-$name';
    loc = cat.ensureLocation(
      uid: 'loc-$name',
      kind: 'folder',
      name: 'Music of $name',
    );
    setNow(1000);
    engine = SyncEngine.attach(cat, deviceUid: uid);
  }

  Dev.wrap(this.db, this.cat, this.uid) : name = 'wrapped', loc = 0 {
    engine = SyncEngine.attach(cat, deviceUid: uid);
  }

  final String name;
  late final Database db;
  late final Catalogue cat;
  late final String uid;
  late final int loc;
  late final SyncEngine engine;

  void setNow(int ms) => db.execute(
    "INSERT OR REPLACE INTO sync_state (k, v) VALUES ('fake_now', ?)",
    [ms],
  );

  /// A song with one file here.
  int addSong(String path, Map<String, Object?> tags, {double seconds = 200}) {
    final id = cat
        .addFile(
          loc,
          path,
          tags: tags,
          facts: FileFacts(codec: 'flac', bitrate: 900, duration: seconds),
        )
        .songId;
    return id;
  }

  int? songId(String uid) => cat.songIdByUid(uid);

  String uidOf(int id) => cat.song(id)!['uid'] as String;

  void close() => db.close();
}

/// [to] learns what [from] has, in pages of [page], and then what [from] had
/// seen. Returns how many rows crossed.
int pull(Dev to, Dev from, {int page = 7, bool twice = false}) {
  var n = 0;
  while (true) {
    final rows = from.engine.pull(to.engine.vector(), limit: page);
    if (rows.isEmpty) break;
    to.engine.apply(rows);
    if (twice) to.engine.apply(rows); // delivered again
    n += rows.length;
    if (rows.length < page) break;
  }
  to.engine.mergeVector(from.engine.vector());
  return n;
}

/// Everyone learns everything, until nothing more moves.
void settle(List<Dev> devs, {int page = 7}) {
  for (var round = 0; round < 20; round++) {
    var moved = 0;
    for (final a in devs) {
      for (final b in devs) {
        if (a != b) moved += pull(a, b, page: page);
      }
    }
    if (moved == 0) return;
  }
  throw StateError('Did not settle');
}

/// What a catalogue holds, by the things' uids (never by local ids), for
/// comparing two devices.
Map<String, Object?> dump(Dev d) {
  final db = d.db;
  String songUid(Object? id) =>
      db.select('SELECT uid FROM songs WHERE id = ?', [id]).first['uid']
          as String;
  String locUid(Object? id) =>
      db.select('SELECT uid FROM locations WHERE id = ?', [id]).first['uid']
          as String;
  final songs = {
    for (final r in db.select('SELECT * FROM songs'))
      r['uid'] as String: {for (final f in songSyncFields) f: r[f]},
  };
  final files = {
    for (final r in db.select('SELECT * FROM files'))
      '${locUid(r['location_id'])}|${r['path']}': {
        'song': songUid(r['song_id']),
        for (final f in fileSyncFields) f: r[f],
      },
  };
  final plays = {
    for (final r in db.select('SELECT * FROM plays'))
      '${(r['device'] as String).isEmpty ? d.uid : r['device']}|${songUid(r['song_id'])}|'
          '${((r['at'] as num) * 1000).round()}|${r['event']}': {
        'seconds': r['seconds'],
        'source': r['source'],
      },
  };
  final locations = {
    for (final r in db.select('SELECT * FROM locations'))
      r['uid'] as String: {for (final f in locationSyncFields) f: r[f]},
  };
  final playlists = {
    for (final r in db.select('SELECT * FROM playlists'))
      r['uid'] as String: {for (final f in playlistSyncFields) f: r[f]},
  };
  final entries = {
    for (final r in db.select('SELECT * FROM playlist_entries'))
      r['uid'] as String: {
        'playlist': db.select('SELECT uid FROM playlists WHERE id = ?', [
          r['playlist_id'],
        ]).first['uid'],
        'song': songUid(r['song_id']),
        'position': r['position'],
      },
  };
  final features = {
    for (final r in db.select('SELECT * FROM song_features'))
      songUid(r['song_id']): {
        for (final f in featureSyncFields) f: r[f],
        'timbre': r['timbre'] is List ? (r['timbre'] as List).join(',') : null,
      },
  };
  // Derived, so they must agree too.
  final artists = [
    for (final r in db.select('SELECT fold FROM artists ORDER BY fold'))
      r['fold'],
  ];
  final albums = {
    for (final r in db.select(
      'SELECT al.*, ar.fold AS afold FROM albums al JOIN artists ar ON ar.id = al.artist_id',
    ))
      '${r['afold']}|${r['fold']}': {'year': r['year'], 'genre': r['genre']},
  };
  return {
    'songs': songs,
    'files': files,
    'plays': plays,
    'locations': locations,
    'playlists': playlists,
    'entries': entries,
    'features': features,
    'artists': artists,
    'albums': albums,
  };
}

String pretty(Object? o) => const JsonEncoder.withIndent(' ').convert(o);

/// A catalogue that had songs before sync was attached to it.
class DevLate {
  DevLate() {
    db = sqlite3.openInMemory();
    cat = Catalogue(db, random: Random(9));
    final loc = cat.ensureLocation(
      uid: 'loc-late',
      kind: 'folder',
      name: 'Old',
    );
    final s1 = cat
        .addFile(loc, '/old/1.flac', tags: {'title': 'Old one'})
        .songId;
    cat.addFile(loc, '/old/2.flac', tags: {'title': 'Old two'});
    cat.recordPlay(s1, at: 1600000000, event: 'completed');
    dev = Dev.wrap(db, cat, 'late-dev');
  }
  late final Database db;
  late final Catalogue cat;
  late final Dev dev;
  SyncEngine get engine => dev.engine;
  void close() => db.close();
}

/// Random edits, plays, merges, deletions, playlist moves and exchanges
/// across devices, to see whether they all end up with the same catalogue.
class Chaos {
  Chaos(this.devs, int seed) : r = Random(seed);
  final List<Dev> devs;
  final Random r;
  var _n = 0;
  var _t = 1000;

  static const _titles = ['Alpha', 'Beta', 'Gamma', 'Delta', 'Eps', 'Zeta'];
  static const _artists = ['Ann', 'Bob', 'Cy', 'Di'];
  static const _albums = ['One', 'Two', 'Three'];
  static const _genres = ['Rock', 'Jazz', 'Folk', null];

  T pick<T>(List<T> l) => l[r.nextInt(l.length)];

  List<Map<String, Object?>> _songs(Dev d) => [
    for (final s in d.db.select('SELECT id, uid FROM songs ORDER BY id'))
      {...s},
  ];

  /// One random thing on one device.
  void step() {
    final d = pick(devs);
    // Clocks differ between devices and wander forward.
    _t += r.nextInt(400);
    d.setNow(_t + (devs.indexOf(d) - 1) * 150);
    final songs = _songs(d);
    final roll = r.nextInt(100);
    if (roll < 14 || songs.isEmpty) {
      _addSong(d);
    } else if (roll < 30) {
      final s = pick(songs);
      final f = pick(['title', 'genre', 'year', 'album', 'artist']);
      final v = switch (f) {
        'title' => pick(_titles),
        'genre' => pick(_genres),
        'year' => pick(['1999', '2001', '2005', null]),
        'album' => pick(_albums),
        _ => pick(_artists),
      };
      d.cat.editSong(s['id'] as int, {f: v}, author: 'chaos');
    } else if (roll < 42) {
      final s = pick(songs);
      d.cat.recordPlay(
        s['id'] as int,
        at: 1700000000 + (_n++) + r.nextInt(3) / 10,
        event: pick(['completed', 'skipped_early']),
        seconds: 30,
      );
    } else if (roll < 46) {
      d.cat.removeSong(pick(songs)['id'] as int);
    } else if (roll < 52 && songs.length >= 2) {
      final a = pick(songs), b = pick(songs);
      if (a['id'] != b['id']) {
        d.cat.mergeSongs(a['id'] as int, b['id'] as int, author: 'chaos');
      }
    } else if (roll < 56) {
      final f = d.db.select('SELECT path FROM files WHERE location_id = ?', [
        d.loc,
      ]);
      if (f.isNotEmpty) d.cat.removePath(d.loc, pick(f)['path'] as String);
    } else if (roll < 62) {
      final s = pick(songs);
      d.db.execute(
        'INSERT OR REPLACE INTO song_features (song_id, version, bpm, energy, timbre) '
        'VALUES (?, 1, ?, ?, ?)',
        [
          s['id'],
          60 + r.nextInt(100),
          r.nextDouble(),
          [for (var i = 0; i < 4; i++) r.nextInt(256)],
        ],
      );
    } else if (roll < 72) {
      _playlist(d, songs);
    } else {
      _sync();
    }
  }

  void _addSong(Dev d) {
    final n = _n++;
    d.addSong('/${d.name}/$n.flac', {
      'title': pick(_titles),
      'artist': pick(_artists),
      'album': pick(_albums),
      'genre': pick(_genres),
    }, seconds: 200.0 + r.nextInt(3) * 30);
  }

  String _uid() =>
      List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join();

  void _playlist(Dev d, List<Map<String, Object?>> songs) {
    final db = d.db;
    final pls = db
        .select('SELECT id FROM playlists')
        .map((x) => x['id'])
        .toList();
    final roll = r.nextInt(10);
    if (pls.isEmpty || roll == 0) {
      db.execute(
        'INSERT INTO playlists (uid, name, created) VALUES (?, ?, ?)',
        ['pl-${d.name}-${_uid()}', 'List ${r.nextInt(5)}', _t / 1000],
      );
      return;
    }
    final pl = pick(pls);
    final entries = db.select(
      'SELECT id, position FROM playlist_entries WHERE playlist_id = ? ORDER BY position',
      [pl],
    ).toList();
    if (roll <= 4 && songs.isNotEmpty) {
      // At the end, or between two.
      double pos;
      if (entries.isEmpty || r.nextBool()) {
        pos = entries.isEmpty ? 1 : (entries.last['position'] as double) + 1;
      } else {
        final i = r.nextInt(entries.length);
        final lo = i == 0 ? 0.0 : entries[i - 1]['position'] as double;
        pos = (lo + (entries[i]['position'] as double)) / 2;
      }
      db.execute(
        'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) VALUES (?, ?, ?, ?)',
        ['en-${d.name}-${_uid()}', pl, pick(songs)['id'], pos],
      );
    } else if (roll == 5 && entries.length >= 2) {
      final e = pick(entries);
      db.execute('UPDATE playlist_entries SET position = ? WHERE id = ?', [
        (entries.first['position'] as double) - 1 - r.nextInt(3),
        e['id'],
      ]);
    } else if (roll == 6 && entries.isNotEmpty) {
      db.execute('DELETE FROM playlist_entries WHERE id = ?', [
        pick(entries)['id'],
      ]);
    } else if (roll == 7) {
      db.execute('UPDATE playlists SET name = ? WHERE id = ?', [
        'Renamed ${r.nextInt(5)}',
        pl,
      ]);
    } else if (roll == 8 && r.nextInt(3) == 0) {
      db.execute('DELETE FROM playlists WHERE id = ?', [pl]);
    }
  }

  void _sync() {
    final a = pick(devs), b = pick(devs);
    if (a == b) return;
    switch (r.nextInt(5)) {
      case 0:
        // Cut off: one page only, and its vector not trusted.
        final rows = b.engine.pull(a.engine.vector(), limit: 1 + r.nextInt(6));
        a.engine.apply(rows);
      case 1:
        pull(a, b, page: 1 + r.nextInt(9), twice: true);
      default:
        pull(a, b, page: 1 + r.nextInt(12));
    }
  }

  /// Everyone ends up with everything.
  void finish() => settle(devs, page: 1 + r.nextInt(10));
}
