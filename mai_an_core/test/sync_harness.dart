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
    engine = SyncEngine.attach(
      cat,
      deviceUid: uid,
      deviceName: 'Device $name',
      deviceKind: name == 'b' ? 'mac' : 'phone',
    );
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

/// What [from] has to say, as two batches that arrive one after the other
/// (as one device's, numbered again): the rows [first] picks, then the rest.
/// For a test that wants something to come before what it depends on.
(List<SyncRow>, List<SyncRow>) split(Dev from, bool Function(SyncRow r) first) {
  final all = from.engine.pull({}, limit: 10000);
  final sorted = [...all.where(first), ...all.where((r) => !first(r))];
  final sent = [
    for (final (i, r) in sorted.indexed)
      SyncRow(
        origin: 'dev-z',
        seq: i + 1,
        entity: r.entity,
        key: r.key,
        field: r.field,
        value: r.value,
        clock: r.clock,
      ),
  ];
  final n = all.where(first).length;
  return (sent.take(n).toList(), sent.skip(n).toList());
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
      '${const ['', 'mac'].contains(r['device']) ? d.uid : r['device']}|${songUid(r['song_id'])}|'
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
  // Derived, so they must agree too. An artist nothing refers to (kept for
  // what is known about it) is a local cache, not catalogue.
  const referenced =
      'EXISTS (SELECT 1 FROM song_artists x WHERE x.artist_id = artists.id) '
      'OR EXISTS (SELECT 1 FROM albums a WHERE a.artist_id = artists.id) '
      'OR EXISTS (SELECT 1 FROM artist_aliases l WHERE l.artist_id = artists.id)';
  final artists = [
    for (final r in db.select(
      'SELECT fold FROM artists WHERE $referenced ORDER BY fold',
    ))
      r['fold'],
  ];
  final artistFacts = {
    for (final r in db.select('SELECT * FROM artists WHERE $referenced'))
      r['fold'] as String: {for (final f in artistSyncFields) f: r[f]},
  };
  final albums = {
    for (final r in db.select(
      'SELECT al.*, ar.fold AS afold FROM albums al JOIN artists ar ON ar.id = al.artist_id',
    ))
      '${r['afold']}|${r['fold']}': {
        'title': r['title'],
        'year': r['year'],
        'genre': r['genre'],
        for (final f in albumSyncFields) f: r[f],
      },
  };
  final aliases = {
    for (final r in db.select(
      'SELECT a.*, ar.fold AS target FROM artist_aliases a JOIN artists ar ON ar.id = a.artist_id',
    ))
      r['alias_key'] as String: {
        'target': r['target'],
        for (final f in ['alias', 'enrichment', 'created']) f: r[f],
      },
  };
  final artwork = {
    for (final r in db.select('SELECT * FROM artwork'))
      r['hash'] as String: {
        for (final f in ['type', 'size', 'width', 'height', 'origin', 'url'])
          f: r[f],
        'thumb': r['thumb'] is List ? (r['thumb'] as List).join(',') : null,
      },
  };
  final devices = {
    for (final r in db.select('SELECT * FROM devices'))
      r['uid'] as String: {for (final f in deviceSyncFields) f: r[f]},
  };
  // To review: the open ones (a closed one is a local record). Which file a
  // proposal came from is a link only the device that has it can make.
  final proposals = {
    for (final r in db.select("SELECT * FROM proposals WHERE state = 'open'"))
      r['uid'] as String: {
        'song': songUid(r['song_id']),
        for (final f in ['at', 'source', 'field', 'value']) f: r[f],
      },
  };
  final reviews = {
    for (final r in db.select(
      "SELECT * FROM match_review WHERE state = 'open'",
    ))
      r['uid'] as String: {
        'song': songUid(r['song_id']),
        'file': db.select(
          'SELECT l.uid || \'|\' || f.path AS k FROM files f '
          'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
          [r['file_id']],
        ).first['k'],
        for (final f in ['at', 'reason']) f: r[f],
      },
  };
  final lyrics = {
    for (final r in db.select(
      'SELECT l.*, s.uid FROM song_lyrics l JOIN songs s ON s.id = l.song_id',
    ))
      r['uid'] as String: {
        for (final f in ['status', 'text', 'source', 'fetched']) f: r[f],
      },
  };
  return {
    'songs': songs,
    'files': files,
    'lyrics': lyrics,
    'plays': plays,
    'locations': locations,
    'playlists': playlists,
    'entries': entries,
    'features': features,
    'artists': artists,
    'artistFacts': artistFacts,
    'albums': albums,
    'aliases': aliases,
    'artwork': artwork,
    'devices': devices,
    'proposals': proposals,
    'reviews': reviews,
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
    cat.suggest(s1, {'genre': 'Pop'}, source: 'mcp:old');
    final f2 = db.select('SELECT id FROM files WHERE path = ?', [
      '/old/2.flac',
    ]);
    db.execute(
      'INSERT INTO match_review (uid, file_id, song_id, at, reason) '
      'VALUES (?, ?, ?, ?, ?)',
      [cat.newUid(), f2.first['id'], s1, 1600000001, 'maybe'],
    );
    dev = Dev.wrap(db, cat, 'late-dev');
  }
  late final Database db;
  late final Catalogue cat;
  late final Dev dev;
  SyncEngine get engine => dev.engine;
  void close() => db.close();
}

/// A Mac as the old link left it, then sync attached: its own song and play
/// (`mac`), and the phone's song, file and play as copied from the phone.
class DevOldMac {
  DevOldMac(String phoneSongUid) {
    db = sqlite3.openInMemory();
    cat = Catalogue(db, random: Random(5));
    final own = cat.ensureLocation(
      uid: 'loc-mac',
      kind: 'folder',
      name: 'Mac music',
    );
    ownSong = cat
        .addFile(
          own,
          '/mac/own.flac',
          tags: {'title': 'Mac only', 'artist': 'Zed'},
        )
        .songId;
    cat.recordPlay(ownSong, at: 1650000000, event: 'completed', device: 'mac');
    phoneLoc = cat.ensureLocation(
      uid: 'loc-phone-old',
      kind: 'phone',
      name: 'Phone',
    );
    // What 4.0's link copied from the phone: the song held by it (`owner`).
    copy = cat.insertSyncedSong(phoneSongUid, {
      'title': 'Old title',
      'artist': 'Ann',
    });
    db.execute("UPDATE songs SET owner = 'loc-phone-old' WHERE id = ?", [copy]);
    cat.mirrorFile(phoneLoc, '/phone/x.flac', copy);
    cat.recordPlay(
      copy,
      at: 1700000000.5,
      event: 'completed',
      device: 'loc-phone-old',
    );
    dev = Dev.wrap(db, cat, 'mac-dev');
  }
  late final Database db;
  late final Catalogue cat;
  late final Dev dev;
  late final int ownSong, copy, phoneLoc;
  void close() => db.close();
}

/// Random edits, plays, merges, deletions, playlist moves and exchanges
/// across devices, to see whether they all end up with the same catalogue.
class Chaos {
  /// [link], when given, is how two devices exchange (instead of calling the
  /// engine directly): the whole link of sync_link.dart, say.
  Chaos(this.devs, int seed, {this.link}) : r = Random(seed);
  final List<Dev> devs;
  final void Function(Dev a, Dev b, Random r)? link;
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
    final roll = r.nextInt(128);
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
    } else if (roll < 100) {
      _sync();
    } else if (roll < 114) {
      _extra(d, songs);
    } else {
      _review(d, songs);
    }
  }

  static const _fields = ['title', 'genre', 'year', 'composer'];
  static const _values = ['Alpha', 'Rock', '1999', 'Zed', 'Jazz'];

  /// To review: tools suggest, files disagree, someone decides.
  void _review(Dev d, List<Map<String, Object?>> songs) {
    final db = d.db;
    switch (r.nextInt(7)) {
      case 0: // a tool suggests something for any song
        d.cat.suggest(pick(songs)['id'] as int, {
          pick(_fields): pick(_values),
        }, source: 'mcp:chaos');
      case 1: // a copy of a song here, with other tags: proposals from a file
        final s = db.select(
          'SELECT s.title, s.artist FROM songs s WHERE s.title IS NOT NULL '
          'AND s.artist IS NOT NULL ORDER BY s.id',
        );
        if (s.isEmpty) return;
        final x = pick(s.toList());
        d.addSong('/${d.name}/copy-${_n++}.flac', {
          'title': x['title'],
          'artist': x['artist'],
          'genre': pick(_genres),
          'year': pick(['1999', '2001', null]),
        });
      case 2:
        final p = d.cat.openProposals();
        if (p.isNotEmpty) d.cat.acceptProposal(pick(p)['id'] as int);
      case 3:
        final p = d.cat.openProposals();
        if (p.isNotEmpty) d.cat.rejectProposal(pick(p)['id'] as int);
      case 4: // a file that may be another song
        final f = db.select('SELECT id, song_id FROM files').toList();
        if (f.isEmpty || songs.length < 2) return;
        final file = pick(f);
        final other = songs.where((x) => x['id'] != file['song_id']).toList();
        if (other.isEmpty) return;
        db.execute(
          'INSERT INTO match_review (uid, file_id, song_id, at, reason) '
          'VALUES (?, ?, ?, ?, ?)',
          [d.cat.newUid(), file['id'], pick(other)['id'], _t / 1000, 'maybe'],
        );
      case 5:
        final p = d.cat.openReviews();
        if (p.isNotEmpty) d.cat.keepApart(pick(p)['id'] as int);
      case 6: // the review says: one song
        final p = d.cat.openReviews();
        if (p.isEmpty) return;
        final x = pick(p);
        final fs = db.select('SELECT song_id FROM files WHERE id = ?', [
          x['file_id'],
        ]);
        if (fs.isEmpty || fs.first['song_id'] == x['song_id']) return;
        d.cat.mergeSongs(
          x['song_id'] as int,
          fs.first['song_id'] as int,
          author: 'chaos',
        );
    }
  }

  static const _countries = ['UK', 'US', 'FR', null];

  /// What is known about artists and albums, names for artists, covers and
  /// the device's own name.
  void _extra(Dev d, List<Map<String, Object?>> songs) {
    final db = d.db;
    switch (r.nextInt(7)) {
      case 0:
        final a = db.select('SELECT id FROM artists').toList();
        if (a.isEmpty) return;
        final id = pick(a)['id'];
        db.execute('UPDATE artists SET country = ?, mbid = ? WHERE id = ?', [
          pick(_countries),
          pick(['m1', 'm2', null]),
          id,
        ]);
      case 1:
        final a = db.select('SELECT id FROM albums').toList();
        if (a.isEmpty) return;
        db.execute(
          'UPDATE albums SET mb_release = ?, genre_bucket = ? WHERE id = ?',
          [
            pick(['r1', 'r2', null]),
            pick(['Rock', 'Jazz', null]),
            pick(a)['id'],
          ],
        );
      case 2:
        final x = pick(_artists), y = pick(_artists);
        if (x != y) d.cat.entities.setAlias(x, y);
      case 3:
        d.cat.entities.removeAlias(pick(_artists));
      case 4:
        final h = 'h${r.nextInt(6)}';
        db.execute(
          'INSERT OR IGNORE INTO artwork (hash, type, size, width, height, thumb) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [
            h,
            'image/jpeg',
            1000 + r.nextInt(9),
            300,
            300,
            [r.nextInt(256), 7],
          ],
        );
        if (songs.isNotEmpty && r.nextBool()) {
          d.cat.editSong(pick(songs)['id'] as int, {
            'artwork': h,
          }, author: 'chaos');
        } else {
          final a = db.select('SELECT id FROM albums').toList();
          if (a.isNotEmpty) {
            db.execute('UPDATE albums SET artwork = ? WHERE id = ?', [
              h,
              pick(a)['id'],
            ]);
          }
        }
      case 5:
        // A thumbnail made later.
        final a = db
            .select("SELECT hash FROM artwork WHERE type != ''")
            .toList();
        if (a.isNotEmpty) {
          db.execute('UPDATE artwork SET thumb = ? WHERE hash = ?', [
            [r.nextInt(256), r.nextInt(256)],
            pick(a)['hash'],
          ]);
        }
      case 6:
        db.execute('UPDATE devices SET name = ? WHERE uid = ?', [
          'Device ${d.name} ${r.nextInt(4)}',
          d.uid,
        ]);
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
    if (link != null) {
      link!(a, b, r);
      return;
    }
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
