import 'dart:io';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  late Dev a, b;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
  });
  tearDown(() {
    a.close();
    b.close();
  });

  test('attaching again leaves the schema and the log as they are', () {
    a.addSong('/m/one.flac', {'title': 'One', 'artist': 'Ann'});
    int cookie() =>
        a.db.select('PRAGMA schema_version').first['schema_version'] as int;
    final before = cookie();
    final logged = a.db.select('SELECT COUNT(*) n FROM sync_log').first['n'];
    // A second connection (a scan in its own isolate) attaches as well.
    SyncEngine.attach(Catalogue(a.db), deviceUid: a.uid);
    expect(cookie(), before, reason: 'no trigger was made again');
    expect(a.db.select('SELECT COUNT(*) n FROM sync_log').first['n'], logged);
  });

  test('plays stamped with a location uid are re-stamped as the own', () {
    final id = a.addSong('/m/one.flac', {'title': 'One', 'artist': 'Ann'});
    // What an earlier build wrote: not captured, since sync took it for a copy.
    a.db.execute(
      'INSERT INTO plays (song_id, at, event, seconds, device) '
      "VALUES (?, 100, 'completed', 190, 'loc-a')",
      [id],
    );
    a.db.execute(
      'INSERT INTO play_orphans (path, at, event, device) '
      "VALUES ('/gone.flac', 5, 'played', 'loc-a')",
    );
    pull(b, a);
    expect(dump(b)['plays'], isEmpty, reason: 'it was not logged');
    expect(a.cat.claimPlays('loc-a'), 1);
    expect(a.cat.claimPlays('loc-a'), 0, reason: 'nothing left to move');
    expect(
      a.db.select("SELECT count(*) n FROM plays WHERE device = ''").first['n'],
      1,
    );
    expect(a.db.select("SELECT device FROM play_orphans").single['device'], '');
    pull(b, a);
    expect((dump(b)['plays'] as Map).keys.single, contains('dev-a|'));
  });

  group('the same recording made on two devices', () {
    int songs(Dev d) =>
        d.db.select('SELECT COUNT(*) n FROM songs').first['n'] as int;
    int files(Dev d) =>
        d.db.select('SELECT COUNT(*) n FROM files').first['n'] as int;
    int open(Dev d) =>
        d.db
                .select(
                  "SELECT COUNT(*) n FROM match_review WHERE state = 'open'",
                )
                .first['n']
            as int;

    test('a sure match is merged, on both, with its plays and files', () {
      final p = a.addSong('/p/x.flac', {
        'title': 'X',
        'artist': 'Ann',
        'album': 'Al',
      }, seconds: 200);
      a.cat.recordPlay(p, at: 1700000000, event: 'completed');
      b.addSong('/m/x.flac', {
        'title': 'X',
        'artist': 'Ann',
        'album': 'Al',
      }, seconds: 201);
      settle([a, b]);
      expect(songs(b), 2, reason: 'two songs, one recording');
      expect(b.cat.matchAcrossDevices(), (merged: 1, reviews: 0));
      settle([a, b]);
      expect(songs(a), 1);
      expect(songs(b), 1);
      expect(files(a), 2);
      expect(dump(a), dump(b));
      expect(dump(b)['plays'] as Map, hasLength(1));
      // Nothing more to decide.
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
    });

    test('an unsure one waits in To review on both; kept apart, it stays', () {
      a.addSong('/p/y.flac', {
        'title': 'Y',
        'artist': 'Ann',
        'album': 'Al',
      }, seconds: 200);
      b.addSong('/m/y.flac', {
        'title': 'Y',
        'artist': 'Ann',
        'album': 'Other',
      }, seconds: 204);
      settle([a, b]);
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 1));
      settle([a, b]);
      expect(songs(a), 2);
      expect(open(a), 1);
      expect(open(b), 1);
      expect(dump(a), dump(b));
      // Decided on the phone: not the same.
      final r = a.db.select('SELECT id FROM match_review').single['id'] as int;
      a.cat.keepApart(r);
      settle([a, b]);
      expect(open(b), 0);
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
      expect(songs(b), 2);
    });

    // The same take on two albums, waiting in To review.
    (int, int) twins({double other = 200.1}) {
      final x = a.addSong('/p/w.flac', {
        'title': 'W',
        'artist': 'Ann',
        'album': 'Al',
      }, seconds: 200);
      final y = b.addSong('/m/w.flac', {
        'title': 'W',
        'artist': 'Ann',
        'album': 'Hits',
      }, seconds: other);
      settle([a, b]);
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 1));
      return (b.songId(a.uidOf(x))!, y);
    }

    void isrc(int id, String v) =>
        b.cat.editSong(id, {'isrc': v}, author: 'auto');

    test('an ISRC found later settles an open review', () {
      final (x, y) = twins();
      isrc(x, 'USRC12103089');
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
      isrc(y, 'USRC12103089');
      expect(b.cat.matchAcrossDevices(), (merged: 1, reviews: 0));
      settle([a, b]);
      expect((songs(a), songs(b)), (1, 1));
      expect((open(a), open(b)), (0, 0));
      expect(dump(a), dump(b));
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
    });

    test('an ISRC found later does not join what was told apart, or another '
        'length', () {
      final (x, y) = twins();
      b.cat.keepApart(
        b.db.select('SELECT id FROM match_review').single['id'] as int,
      );
      isrc(x, 'USRC12103089');
      isrc(y, 'USRC12103089');
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
      expect(songs(b), 2);
    });

    test('an ISRC found later leaves a review of two lengths open', () {
      final (x, y) = twins(other: 204);
      isrc(x, 'USRC12103089');
      isrc(y, 'USRC12103089');
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
      expect((songs(b), open(b)), (2, 1));
    });

    test('a table made before ISRCs were kept is looked at once more', () {
      final (x, y) = twins();
      isrc(x, 'USRC12103089');
      isrc(y, 'USRC12103089');
      b.db.execute('ALTER TABLE match_checked DROP COLUMN isrc');
      expect(b.cat.matchAcrossDevices(), (merged: 1, reviews: 0));
    });

    /// Song W of the phone and of the computer, by these tags; how many songs
    /// the matching leaves of them.
    int pair(
      Map<String, Object?> phone,
      Map<String, Object?> computer, {
      double other = 200.1,
      void Function()? then,
    }) {
      a.addSong('/p/w.m4a', {'title': 'W', ...phone}, seconds: 200);
      b.addSong('/m/w.flac', {'title': 'W', ...computer}, seconds: other);
      settle([a, b]);
      then?.call();
      b.cat.matchAcrossDevices();
      b.cat.matchAcrossDevices();
      settle([a, b]);
      expect(dump(a), dump(b));
      return songs(b);
    }

    const ann = {'artist': 'Ann', 'album': 'Al'};

    test('another edition of the album is the same song', () {
      expect(
        pair(ann, {...ann, 'album': 'Al (2021, Reissue with Bonus Track)'}),
        1,
      );
      expect((open(a), open(b)), (0, 0));
    });

    test('a longer list of artists is the same song', () {
      expect(pair(ann, {...ann, 'artist': 'Ann, Bob, Cy'}), 1);
    });

    test('a file without an artist goes by its album artist', () {
      expect(pair(ann, {'album': 'Al', 'album_artist': 'Ann'}), 1);
    });

    for (final (what, tags, other) in [
      ('a remaster', {...ann, 'album': 'Al (Remastered Edition)'}, 200.1),
      ('a live album', {...ann, 'album': 'Al (Live, Deluxe)'}, 200.1),
      ('another album', {...ann, 'album': 'Hits'}, 200.1),
      ('another artist', {...ann, 'artist': 'Annie'}, 200.1),
      ('no artist at all', {'album': 'Al'}, 200.1),
      ('another length', {...ann, 'album': 'Al (Deluxe)'}, 201.0),
    ]) {
      test('$what is not joined on its own', () {
        expect(pair(ann, tags, other: other), 2);
      });
    }

    test('two ISRCs that differ are not joined on their own', () {
      expect(
        pair(
          {...ann, 'isrc': 'USRC12103089'},
          {...ann, 'album': 'Al (Deluxe)', 'isrc': 'USRC12103090'},
        ),
        2,
      );
    });

    test('a pair told apart stays apart whatever its tags', () {
      final (x, y) = twins();
      b.cat.keepApart(
        b.db.select('SELECT id FROM match_review').single['id'] as int,
      );
      b.cat.editSong(y, {'album': 'Al (Deluxe)'}, author: 'mac');
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
      expect(b.cat.song(x), isNotNull);
      expect(songs(b), 2);
    });

    /// The computer also has the phone's file of the song, [size] large.
    /// It came [after] the phone's by so many seconds.
    int withCopy(int size, {int after = 60}) => pair(
      ann,
      {...ann, 'album': 'Al (Deluxe)'},
      then: () {
        for (final d in [a, b]) {
          d.db.execute(
            "UPDATE files SET size = 5000, codec = 'M4A', added = 1000 "
            "WHERE path = '/p/w.m4a'",
          );
        }
        final phones =
            b.db
                    .select("SELECT song_id FROM files WHERE path = '/p/w.m4a'")
                    .single['song_id']
                as int;
        final loc =
            b.db
                    .select(
                      "SELECT location_id FROM files WHERE path = '/m/w.flac'",
                    )
                    .single['location_id']
                as int;
        b.db.execute(
          'INSERT INTO files (location_id, path, song_id, size, codec, added) '
          "VALUES (?, '/m/got.m4a', ?, ?, 'M4A', ?)",
          [loc, phones, size, 1000 + after],
        );
      },
    );

    test('a copy brought from the phone does not keep the pair apart', () {
      expect(withCopy(5000), 1);
      expect(files(b), 3);
    });

    test('two songs of one device\'s own stay apart', () {
      expect(withCopy(6000), 2);
    });

    test('so do they when the phone got one of them from there', () {
      expect(withCopy(5000, after: -60), 2);
    });

    /// The computer of [twins] is replaced: its file, told to be the phone's
    /// song or not, is scanned by the new one.
    Dev replaced({required bool same}) {
      final (x, y) = twins(other: 205);
      b.cat.setFileHash(
        b.db
                .select("SELECT id FROM files WHERE path = '/m/w.flac'")
                .single['id']
            as int,
        'ab' * 32,
      );
      if (same) {
        b.cat.mergeSongs(x, y, author: 'mac');
      } else {
        b.cat.keepApart(
          b.db.select('SELECT id FROM match_review').single['id'] as int,
        );
      }
      settle([a, b]);
      final c = Dev('c', seed: 3);
      addTearDown(c.close);
      a.engine.setDeviceGone(b.uid, gone: true);
      settle([a, c]);
      c.addSong('/new/w.flac', {
        'title': 'W',
        'artist': 'Ann',
        'album': 'Hits',
      }, seconds: 205);
      c.cat.matchAcrossDevices();
      c.cat.setFileHash(
        c.db
                .select("SELECT id FROM files WHERE path = '/new/w.flac'")
                .single['id']
            as int,
        'ab' * 32,
      );
      return c;
    }

    test('a new computer with the very file: the answer given once holds', () {
      final c = replaced(same: true);
      expect(songs(c), 2, reason: 'scanned before its bytes were known');
      expect(c.cat.matchAcrossDevices(), (merged: 1, reviews: 0));
      expect((songs(c), open(c)), (1, 0));
      settle([a, c]);
      expect(songs(a), 1);
      expect(dump(a), dump(c));
      expect(c.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
    });

    test('and so does the answer that it is another song', () {
      final c = replaced(same: false);
      c.cat.matchAcrossDevices();
      expect(
        c.db.select(
          "SELECT 1 FROM files f JOIN files g ON g.song_id = f.song_id "
          "WHERE f.path = '/new/w.flac' AND g.path = '/p/w.flac'",
        ),
        isEmpty,
      );
    });

    test('another length, and the other way round, are left alone', () {
      a.addSong('/p/z.flac', {'title': 'Z', 'artist': 'Ann'}, seconds: 200);
      b.addSong('/m/z.flac', {'title': 'Z', 'artist': 'Ann'}, seconds: 340);
      settle([a, b]);
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
      expect(songs(b), 2, reason: 'a live take is not the studio one');
      // The phone looks too (it holds the same two): the same answer.
      expect(a.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
    });
  });

  test('a restored copy becomes a new device and catches up, not clashes', () {
    final dir = Directory.systemTemp.createTempSync('restore');
    addTearDown(() => dir.deleteSync(recursive: true));
    final one = a.addSong('/m/one.flac', {'title': 'One', 'artist': 'Ann'});
    a.cat.recordPlay(one, at: 1700000000, event: 'completed', seconds: 100);
    settle([a, b]);
    // A backup of the phone.
    final copy = '${dir.path}/backup.db';
    a.db.execute('VACUUM INTO ?', [copy]);
    // It carries on: more is written, and the Mac hears it.
    a.setNow(2000);
    final two = a.addSong('/m/two.flac', {'title': 'Two', 'artist': 'Ann'});
    a.cat.recordPlay(two, at: 1700000100, event: 'completed', seconds: 90);
    a.cat.editSong(one, {'genre': 'Folk'}, author: 'phone');
    settle([a, b]);
    final seen = b.engine.vector()[a.uid]!;
    a.close();

    // The backup is put back.
    final db = sqlite3.open(copy);
    addTearDown(db.close);
    final cat = Catalogue(db, random: Random(77));
    final uid = renewSyncDevice(db)!;
    expect(uid, isNot(a.uid));
    final r = Dev.wrap(db, cat, uid);
    r.setNow(5000);
    expect(r.engine.vector()[a.uid], lessThan(seen), reason: 'the copy is old');

    // What it writes now is not mistaken for what the others had seen.
    final back = db.select("SELECT id FROM songs WHERE title = 'One'");
    r.cat.editSong(back.single['id'] as int, {
      'title': 'One!',
    }, author: 'phone');
    r.cat.recordPlay(back.single['id'] as int, at: 1700000200, event: 'played');
    settle([r, b]);
    expect(
      b.db.select("SELECT title FROM songs WHERE uid = ?", [
        (dump(r)['songs'] as Map).entries
            .firstWhere((e) => (e.value as Map)['title'] == 'One!')
            .key,
      ]),
      hasLength(1),
      reason: 'the Mac took the restored device\'s edit',
    );
    // It got back what the old self said after the copy.
    final titles = [
      for (final x in (dump(r)['songs'] as Map).values) (x as Map)['title'],
    ];
    expect(titles, unorderedEquals(['One!', 'Two']));
    expect(
      (dump(r)['songs'] as Map).values.map((x) => (x as Map)['genre']),
      contains('Folk'),
    );
    // Both hold the same everything, and no play is there twice.
    expect(dump(r), dump(b));
    expect(dump(r)['plays'] as Map, hasLength(3));
    expect(
      r.db.select('SELECT count(*) n FROM plays').first['n'],
      3,
      reason: 'the plays the old self heard did not come back as new ones',
    );
    // Its files are its own still, and its new ones are logged as such.
    final loc = db.select(
      "SELECT id, device FROM locations WHERE uid = 'loc-a'",
    );
    expect(loc.single['device'], uid, reason: 'the new device holds it');
    r.cat.addFile(
      loc.single['id'] as int,
      '/m/three.flac',
      tags: {'title': 'Three', 'artist': 'Ann'},
      facts: FileFacts(codec: 'flac', bitrate: 900, duration: 200),
    );
    settle([r, b]);
    expect(dump(b)['files'] as Map, hasLength(3));
    expect(dump(r), dump(b));
  });

  test('a song, its file and a play on one device arrive on the other', () {
    final id = a.addSong('/m/one.flac', {'title': 'One', 'artist': 'Ann'});
    a.cat.recordPlay(id, at: 1700000000.5, event: 'completed', seconds: 190);
    pull(b, a);
    final d = dump(b);
    expect((d['songs'] as Map).length, 1);
    expect((d['files'] as Map).keys.single, 'loc-a|/m/one.flac');
    expect((d['plays'] as Map).keys.single, contains('dev-a|'));
    expect(dump(a)['songs'], d['songs']);
    expect(dump(a)['plays'], d['plays']);
    // The Mac side sees the other device's location and file as another's.
    final f = b.db.select('SELECT origin FROM files').first;
    expect(f['origin'], 'mirror');
  });

  test('the newest edit of a field wins, whichever device made it', () {
    final id = a.addSong('/m/x.flac', {'title': 'X', 'artist': 'Ann'});
    settle([a, b]);
    final uid = a.uidOf(id);
    a.setNow(5000);
    a.cat.editSong(id, {'title': 'From A'}, author: 'phone');
    b.setNow(9000);
    b.cat.editSong(b.songId(uid)!, {'title': 'From B'}, author: 'mac');
    settle([a, b]);
    expect(a.cat.song(a.songId(uid)!)!['title'], 'From B');
    expect(b.cat.song(b.songId(uid)!)!['title'], 'From B');
    expect(dump(a), dump(b));
  });

  test('different fields edited apart both survive', () {
    final id = a.addSong('/m/x.flac', {'title': 'X', 'artist': 'Ann'});
    settle([a, b]);
    final uid = a.uidOf(id);
    a.setNow(5000);
    a.cat.editSong(id, {'title': 'New title'}, author: 'phone');
    b.setNow(4000);
    b.cat.editSong(b.songId(uid)!, {'genre': 'Jazz'}, author: 'mac');
    settle([a, b]);
    final s = b.cat.song(b.songId(uid)!)!;
    expect(s['title'], 'New title');
    expect(s['genre'], 'Jazz');
    expect(dump(a), dump(b));
  });

  test('an edit that arrives is a revision by its device', () {
    final id = a.addSong('/m/x.flac', {'title': 'X'});
    settle([a, b]);
    a.setNow(5000);
    a.cat.editSong(id, {'title': 'Y'}, author: 'phone');
    pull(b, a);
    final h = b.cat.history(b.songId(a.uidOf(id))!);
    expect(h.first['author'], startsWith('sync:dev-a'));
    expect((h.first['changes'] as Map).keys, contains('title'));
  });

  test(
    'a deleted song stays deleted, and a late edit does not bring it back',
    () {
      final id = a.addSong('/m/x.flac', {'title': 'X'});
      settle([a, b]);
      final uid = a.uidOf(id);
      b.setNow(7000);
      b.cat.editSong(b.songId(uid)!, {'title': 'Late'}, author: 'mac');
      a.setNow(6000);
      a.cat.removeSong(id);
      settle([a, b]);
      expect(a.songId(uid), isNull);
      expect(b.songId(uid), isNull);
      expect(dump(a), dump(b));
    },
  );

  test('a file removed here goes from the other device', () {
    a.addSong('/m/x.flac', {'title': 'X'});
    final id2 = a.addSong('/m/y.flac', {'title': 'Y'});
    settle([a, b]);
    expect((dump(b)['files'] as Map).length, 2);
    a.setNow(3000);
    a.cat.removePath(a.loc, '/m/y.flac');
    settle([a, b]);
    expect((dump(b)['files'] as Map).keys.single, 'loc-a|/m/x.flac');
    // The song stays: a song is not its file.
    expect(b.songId(a.uidOf(id2)), isNotNull);
    expect(dump(a), dump(b));
  });

  test('a file added again after it went is back', () {
    a.addSong('/m/x.flac', {'title': 'X'});
    settle([a, b]);
    a.setNow(2000);
    a.cat.removePath(a.loc, '/m/x.flac');
    settle([a, b]);
    expect((dump(b)['files'] as Map), isEmpty);
    a.setNow(3000);
    a.addSong('/m/x.flac', {'title': 'X'});
    settle([a, b]);
    expect((dump(b)['files'] as Map).length, 1);
  });

  test('changes in any order, and twice, give the same catalogue', () {
    final c = Dev('c', seed: 3);
    addTearDown(c.close);
    for (var i = 0; i < 6; i++) {
      final id = a.addSong('/m/$i.flac', {'title': 'T$i', 'artist': 'Ann'});
      a.cat.recordPlay(id, at: 1700000000.0 + i, event: 'completed');
    }
    a.setNow(4000);
    a.cat.editSong(1, {'title': 'Renamed'}, author: 'phone');
    // Everything, newest first, in pages of three, and then again.
    final rows = a.engine.pull({}, limit: 1000).reversed.toList();
    for (var i = 0; i < rows.length; i += 3) {
      c.engine.apply(
        rows.sublist(i, i + 3 > rows.length ? rows.length : i + 3),
      );
    }
    c.engine.apply(rows);
    pull(b, a);
    expect(dump(c)['songs'], dump(b)['songs']);
    expect(dump(c)['files'], dump(b)['files']);
    expect(dump(c)['plays'], dump(b)['plays']);
  });

  test(
    'the vector says what has been seen, and a second pull moves nothing',
    () {
      a.addSong('/m/x.flac', {'title': 'X'});
      expect(pull(b, a), greaterThan(0));
      expect(pull(b, a), 0);
      expect(b.engine.vector()['dev-a'], a.engine.vector()['dev-a']);
    },
  );

  test(
    'what a device has already, as it was before sync, is logged at the start',
    () {
      final late = Dev('late', seed: 4);
      addTearDown(late.close);
      // A library with data first, sync attached after.
      final d = DevLate();
      addTearDown(d.close);
      expect(
        d.engine.pull({}, limit: 1000).where((r) => r.entity == 'song').length,
        2,
      );
      pull(late, d.dev);
      expect((dump(late)['songs'] as Map).length, 2);
    },
  );

  group('merging', () {
    test('two devices merging overlapping songs end with one song', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      final y = a.addSong('/a/y.flac', {'title': 'Y', 'artist': 'Ann'});
      final z = b.addSong('/b/z.flac', {'title': 'Z', 'artist': 'Ann'});
      settle([a, b]);
      final ux = a.uidOf(x), uy = a.uidOf(y), uz = b.uidOf(z);
      // Apart: A merges x and y, B merges y and z.
      a.setNow(5000);
      a.cat.mergeSongs(a.songId(ux)!, a.songId(uy)!, author: 'phone');
      b.setNow(5100);
      b.cat.mergeSongs(b.songId(uy)!, b.songId(uz)!, author: 'mac');
      settle([a, b]);
      final songs = dump(a)['songs'] as Map;
      expect(songs.length, 1);
      expect(
        songs.keys.single,
        [ux, uy, uz].reduce((p, q) => p.compareTo(q) < 0 ? p : q),
      );
      expect((dump(a)['files'] as Map).length, 3);
      expect(dump(a), dump(b));
    });

    test('a play of a song merged away, heard before the merge was known', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      final y = a.addSong('/a/y.flac', {'title': 'Y', 'artist': 'Ann'});
      settle([a, b]);
      final ux = a.uidOf(x), uy = a.uidOf(y);
      b.setNow(4000);
      b.cat.recordPlay(b.songId(ux)!, at: 1700000000, event: 'completed');
      b.cat.recordPlay(b.songId(uy)!, at: 1700000100, event: 'completed');
      a.setNow(5000);
      a.cat.mergeSongs(a.songId(ux)!, a.songId(uy)!, author: 'phone');
      settle([a, b]);
      expect((dump(a)['songs'] as Map).length, 1);
      expect((dump(a)['plays'] as Map).length, 2);
      expect(dump(a), dump(b));
    });

    test('playlist entries of a merged-away song follow it', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      final y = a.addSong('/a/y.flac', {'title': 'Y', 'artist': 'Ann'});
      settle([a, b]);
      final ux = a.uidOf(x), uy = a.uidOf(y);
      b.db.execute(
        "INSERT INTO playlists (uid, name, created) VALUES ('pl1', 'Mix', 1)",
      );
      b.db.execute(
        "INSERT INTO playlist_entries (uid, playlist_id, song_id, position) VALUES ('e1', 1, ?, 1)",
        [b.songId(uy)],
      );
      a.setNow(5000);
      a.cat.mergeSongs(a.songId(ux)!, a.songId(uy)!, author: 'phone');
      settle([a, b]);
      final e = (dump(a)['entries'] as Map)['e1'] as Map;
      expect(e['song'], (dump(a)['songs'] as Map).keys.single);
      expect(dump(a), dump(b));
    });

    test('a deletion anywhere in a merged set deletes the set', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      final y = a.addSong('/a/y.flac', {'title': 'Y', 'artist': 'Ann'});
      settle([a, b]);
      final ux = a.uidOf(x), uy = a.uidOf(y);
      b.setNow(4000);
      b.cat.removeSong(b.songId(uy)!);
      a.setNow(5000);
      a.cat.mergeSongs(a.songId(ux)!, a.songId(uy)!, author: 'phone');
      settle([a, b]);
      expect((dump(a)['songs'] as Map), isEmpty);
      expect(dump(a), dump(b));
    });

    test('the analysis of a merged song is the newest of the two', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      final y = a.addSong('/a/y.flac', {'title': 'Y', 'artist': 'Ann'});
      a.setNow(2000);
      a.db.execute(
        'INSERT INTO song_features (song_id, version, bpm) VALUES (?, 1, 100)',
        [x],
      );
      a.setNow(3000);
      a.db.execute(
        'INSERT INTO song_features (song_id, version, bpm) VALUES (?, 1, 140)',
        [y],
      );
      a.setNow(4000);
      a.cat.mergeSongs(x, y, author: 'phone');
      settle([a, b]);
      final f = (dump(b)['features'] as Map).values.single as Map;
      expect(f['bpm'], 140);
      expect(dump(a), dump(b));
    });
  });

  test('a play whose song has not arrived waits for it', () {
    final id = a.addSong('/m/x.flac', {'title': 'X'});
    a.cat.recordPlay(id, at: 1700000000, event: 'completed');
    final rows = a.engine.pull({}, limit: 1000);
    final plays = rows.where((r) => r.entity == 'play').toList();
    final rest = rows.where((r) => r.entity != 'play').toList();
    b.engine.apply(plays);
    expect((dump(b)['plays'] as Map), isEmpty);
    expect(b.db.select('SELECT * FROM sync_pending'), isNotEmpty);
    b.engine.apply(rest);
    expect((dump(b)['plays'] as Map).length, 1);
    expect(b.db.select('SELECT * FROM sync_pending'), isEmpty);
  });

  test('two playlist entries added apart both survive, in order', () {
    final x = a.addSong('/a/x.flac', {'title': 'X'});
    final y = a.addSong('/a/y.flac', {'title': 'Y'});
    a.db.execute(
      "INSERT INTO playlists (uid, name, created) VALUES ('pl', 'Mix', 1)",
    );
    settle([a, b]);
    a.db.execute(
      "INSERT INTO playlist_entries (uid, playlist_id, song_id, position) VALUES ('ea', 1, ?, 1)",
      [x],
    );
    b.db.execute(
      "INSERT INTO playlist_entries (uid, playlist_id, song_id, position) VALUES ('eb', 1, ?, 1.5)",
      [b.songId(a.uidOf(y))],
    );
    settle([a, b]);
    final order = [
      for (final r in a.db.select(
        'SELECT uid FROM playlist_entries ORDER BY position, uid',
      ))
        r['uid'],
    ];
    expect(order, ['ea', 'eb']);
    expect(dump(a), dump(b));
  });

  test('a row it cannot read is skipped, and the rest still applies', () {
    final id = a.addSong('/m/x.flac', {'title': 'X'});
    a.cat.recordPlay(id, at: 1700000000, event: 'completed');
    final rows = a.engine.pull({}, limit: 1000);
    final bad = SyncRow(
      origin: 'dev-z',
      seq: 1,
      entity: 'file',
      key: 'no-separator',
      field: '',
      value: '{}',
      clock: '0000000009999-0000-dev-z',
    );
    final unknown = SyncRow(
      origin: 'dev-z',
      seq: 2,
      entity: 'from-the-future',
      key: 'k',
      field: '',
      value: '1',
      clock: '0000000009999-0001-dev-z',
    );
    b.engine.apply([bad, unknown, ...rows]);
    expect((dump(b)['songs'] as Map).length, 1);
    expect(b.engine.vector()['dev-z'], 2);
  });

  test('a page that fails leaves nothing half applied', () {
    final id = a.addSong('/m/x.flac', {'title': 'X'});
    final before = dump(b);
    final rows = a.engine.pull({}, limit: 1000);
    b.db.execute('DROP TABLE playlist_entries'); // the next write will fail
    expect(
      () => b.engine.apply([
        ...rows,
        SyncRow(
          origin: 'dev-z',
          seq: 1,
          entity: 'entry',
          key: 'e',
          field: '',
          value: '{"playlist":"p","song":"s","position":1}',
          clock: '0000000009999-0000-dev-z',
        ),
      ]),
      throwsA(anything),
    );
    expect(b.db.select('SELECT 1 FROM songs'), isEmpty);
    expect(
      b.db.select('SELECT 1 FROM sync_log'),
      isNotEmpty,
    ); // b's own, from before
    expect(before['songs'], isEmpty);
    expect(id, isNotNull);
  });

  group('what is known about things', () {
    test('a device says what it is called, and only its own name travels', () {
      settle([a, b]);
      final d = dump(b)['devices'] as Map;
      expect(d.keys, unorderedEquals(['dev-a', 'dev-b']));
      expect((d['dev-a'] as Map)['name'], 'Device a');
      expect((d['dev-b'] as Map)['kind'], 'mac');
      a.db.execute(
        "UPDATE devices SET name = 'Chris phone' WHERE uid = 'dev-a'",
      );
      // Another device's name is not this one's to change.
      a.db.execute("UPDATE devices SET name = 'Hijack' WHERE uid = 'dev-b'");
      settle([a, b]);
      expect(
        ((dump(b)['devices'] as Map)['dev-a'] as Map)['name'],
        'Chris phone',
      );
      expect(((dump(b)['devices'] as Map)['dev-b'] as Map)['name'], 'Device b');
    });

    test('facts about an artist and an album arrive, change and clear', () {
      a.addSong('/m/1.flac', {'title': 'T', 'artist': 'Ann', 'album': 'One'});
      settle([a, b]);
      a.setNow(5000);
      a.db.execute(
        "UPDATE artists SET country = 'UK', mbid = 'm1' WHERE uid = 'a:ann'",
      );
      a.db.execute(
        "UPDATE albums SET mb_release = 'r1', genre_bucket = 'Rock' WHERE fold = 'one'",
      );
      settle([a, b]);
      expect(dump(b)['artistFacts'], dump(a)['artistFacts']);
      expect(
        (dump(b)['artistFacts'] as Map)['ann'],
        containsPair('country', 'UK'),
      );
      expect(
        (dump(b)['albums'] as Map)['ann|one'],
        containsPair('mb_release', 'r1'),
      );
      b.setNow(8000);
      b.db.execute("UPDATE artists SET country = NULL WHERE uid = 'a:ann'");
      settle([a, b]);
      expect(
        a.db.select("SELECT country FROM artists").single['country'],
        isNull,
      );
      expect(dump(a), dump(b));
    });

    test('facts that come before the artist is known are there when it is', () {
      a.addSong('/m/1.flac', {'title': 'T', 'artist': 'Ann', 'album': 'One'});
      a.db.execute("UPDATE artists SET country = 'UK' WHERE uid = 'a:ann'");
      // As another device would have sent them: the facts first, then the song.
      final all = a.engine.pull({}, limit: 1000);
      final first = [
        for (final r in all)
          if (r.entity == 'artist') r,
      ];
      final later = [
        for (final r in all)
          if (r.entity != 'artist') r,
      ];
      final sent = [
        for (final (i, r) in [...first, ...later].indexed)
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
      b.engine.apply(sent.take(first.length).toList());
      expect(b.db.select("SELECT 1 FROM artists WHERE uid = 'a:ann'"), isEmpty);
      b.engine.apply(sent.skip(first.length).toList());
      expect(
        b.db
            .select("SELECT country FROM artists WHERE uid = 'a:ann'")
            .single['country'],
        'UK',
      );
    });

    test('a cover: its thumbnail, the song that names it, in any order', () {
      a.db.execute(
        "INSERT INTO artwork (hash, type, size, width, height, thumb) "
        "VALUES ('h1', 'image/jpeg', 5000, 300, 300, x'0A0B')",
      );
      final id = a.addSong('/m/1.flac', {'title': 'T', 'artist': 'Ann'});
      a.cat.editSong(id, {'artwork': 'h1'}, author: 'phone');
      // The song reaches the other device before the cover's own record.
      final all = a.engine.pull({}, limit: 1000);
      final first = [
        for (final r in all)
          if (r.entity != 'artwork') r,
      ];
      final later = [
        for (final r in all)
          if (r.entity == 'artwork') r,
      ];
      final sent = [
        for (final (i, r) in [...first, ...later].indexed)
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
      b.engine.apply(sent.take(first.length).toList());
      expect(b.db.select('SELECT artwork FROM songs').single['artwork'], 'h1');
      expect(
        b.db
            .select("SELECT type FROM artwork WHERE hash = 'h1'")
            .single['type'],
        '',
      );
      b.engine.apply(sent.skip(first.length).toList());
      final art = (dump(b)['artwork'] as Map)['h1'] as Map;
      expect(art['type'], 'image/jpeg');
      expect(art['thumb'], '10,11');
      expect(b.db.select('PRAGMA foreign_key_check'), isEmpty);
    });
  });

  group('a cover’s small copy is kept once', () {
    void cover(Dev d, String hash, String hex) => d.db.execute(
      'INSERT INTO artwork (hash, type, size, width, height, thumb) '
      "VALUES ('$hash', 'image/jpeg', 5000, 300, 300, x'$hex')",
    );
    String log(Dev d) => [
      for (final r in d.db.select(
        "SELECT value FROM sync_log WHERE entity = 'artwork' ORDER BY key, field",
      ))
        '${r['value']}',
    ].join(' ');
    String? thumb(Dev d, [String hash = 'h1']) =>
        d.db.select('SELECT hex(thumb) h FROM artwork WHERE hash = ?', [
              hash,
            ]).single['h']
            as String?;
    List<Object?> sent(Dev d) => [
      for (final r in d.engine.pull({}, limit: 1000))
        if (r.entity == 'artwork') (r.field, r.value),
    ];

    test('the log says it is here, the other device gets it whole', () {
      cover(a, 'h1', 'AB12');
      expect(log(a), allOf(contains('"thumb":true'), isNot(contains('AB12'))));
      expect('${sent(a)}', contains('"thumb":"AB12"'));
      settle([a, b]);
      expect(thumb(b), 'AB12');
      expect(log(b), log(a));
      expect(sent(b), sent(a), reason: 'and it can pass it on');
      a.setNow(2000);
      a.db.execute("UPDATE artwork SET thumb = x'CD34'");
      expect(log(a), isNot(contains('CD34')));
      settle([a, b]);
      expect(thumb(b), 'CD34');
      expect(log(b), log(a));
      // Another field alone leaves it.
      a.setNow(3000);
      a.db.execute('UPDATE artwork SET width = 301');
      settle([a, b]);
      expect(thumb(b), 'CD34');
      b.setNow(4000);
      b.db.execute('UPDATE artwork SET thumb = NULL');
      settle([a, b]);
      expect(thumb(a), isEmpty);
      expect(dump(a), dump(b));
      expect(
        a.db.select('SELECT 1 FROM artwork WHERE thumb IS NULL').length,
        1,
      );
    });

    test('one that comes before its cover waits, and is passed on', () {
      cover(a, 'h1', 'AB12');
      a.setNow(2000);
      a.db.execute("UPDATE artwork SET thumb = x'CD34'");
      final (first, rest) = split(
        a,
        (r) => r.entity == 'artwork' && r.field == 'thumb',
      );
      expect(first, hasLength(1));
      b.engine.apply(first);
      expect(b.db.select('SELECT 1 FROM artwork'), isEmpty);
      expect(log(b), '"CD34"', reason: 'the only place it is in');
      final c = Dev('c', seed: 3);
      addTearDown(c.close);
      pull(c, b);
      for (final d in [b, c]) {
        d.engine.apply(rest);
        expect(thumb(d), 'CD34');
      }
    });

    test('a log from before is made small once, and nothing is resent', () {
      cover(a, 'h1', 'AB12');
      a.setNow(2000);
      a.db.execute("UPDATE artwork SET thumb = x'CD34'");
      cover(a, 'h2', 'EF56');
      settle([a, b]);
      // As 5.3's first builds kept it.
      a.db.execute(
        "UPDATE sync_log SET value = json_set(value, '\$.thumb', "
        "(SELECT hex(thumb) FROM artwork WHERE hash = key)) "
        "WHERE entity = 'artwork' AND field = ''",
      );
      a.db.execute(
        "UPDATE sync_log SET value = '\"CD34\"' "
        "WHERE entity = 'artwork' AND field = 'thumb'",
      );
      a.db.execute("DELETE FROM sync_state WHERE k = 'thumbs_once'");
      List<Object?> marks() => [
        for (final r in a.db.select(
          'SELECT origin, seq, entity, key, field, clock FROM sync_log '
          'ORDER BY origin, seq',
        ))
          r.values.join('|'),
      ];
      final before = marks(), out = sent(a), held = dump(a);
      SyncEngine.attach(Catalogue(a.db), deviceUid: a.uid);
      expect(marks(), before);
      expect(log(a), log(b));
      expect(log(a), isNot(contains('CD34')));
      expect(sent(a), out);
      expect(dump(a), held);
      expect(pull(b, a) + pull(a, b), 0);
    });
  });

  test('the disk gets back what the catalogue no longer uses', () {
    final dir = Directory.systemTemp.createTempSync('compact');
    addTearDown(() => dir.deleteSync(recursive: true));
    final db = sqlite3.open('${dir.path}/c.db')
      ..execute('PRAGMA journal_mode = WAL');
    addTearDown(db.close);
    final d = Dev.wrap(db, Catalogue(db, random: Random(4)), 'dev-w');
    expect(compactCatalogue(db), isFalse);
    db.execute(
      'INSERT INTO artwork (hash, type, size, thumb) '
      "VALUES ('h1', 'image/jpeg', 1, x'AB'), ('big', 'image/jpeg', 1, zeroblob(9000000))",
    );
    db.execute("DELETE FROM artwork WHERE hash = 'big'");
    final before = dump(d);
    db.execute('BEGIN');
    expect(compactCatalogue(db), isFalse, reason: 'in the middle of something');
    db.execute('COMMIT');
    // Another connection reads: not now, and nothing is lost.
    final other = sqlite3.open('${dir.path}/c.db')
      ..execute('BEGIN')
      ..select('SELECT * FROM artwork');
    compactCatalogue(db);
    expect(dump(d), before);
    other
      ..execute('COMMIT')
      ..close();
    compactCatalogue(db);
    db.select('PRAGMA wal_checkpoint(TRUNCATE)');
    expect(File('${dir.path}/c.db').lengthSync(), lessThan(4 << 20));
    expect(dump(d), before);
    expect(compactCatalogue(db), isFalse, reason: 'nothing more to give');
  });

  group('names for artists', () {
    void songs(Dev d) {
      d.addSong('/m/1.flac', {
        'title': 'T1',
        'artist': 'The Beatles',
        'album': 'Help',
      });
      d.addSong('/m/2.flac', {
        'title': 'T2',
        'artist': 'Beatles',
        'album': 'Help',
      });
    }

    test(
      'an alias regroups the songs on the other device, and undoing it splits them',
      () {
        songs(a);
        settle([a, b]);
        expect((dump(b)['artists'] as List), ['beatles', 'the beatles']);
        a.setNow(5000);
        a.cat.entities.setAlias('Beatles', 'The Beatles');
        settle([a, b]);
        expect((dump(b)['artists'] as List), ['the beatles']);
        expect(dump(a), dump(b));
        b.setNow(9000);
        b.cat.entities.removeAlias('Beatles');
        settle([a, b]);
        expect((dump(a)['artists'] as List), ['beatles', 'the beatles']);
        expect(dump(a), dump(b));
      },
    );

    test(
      'what is known about an album goes with it to the artist its name was folded into',
      () {
        songs(a);
        a.db.execute(
          "UPDATE albums SET mb_release = 'r9' WHERE uid LIKE 'b:beatles%'",
        );
        settle([a, b]);
        b.setNow(5000);
        b.cat.entities.setAlias('Beatles', 'The Beatles');
        settle([a, b]);
        expect(dump(a), dump(b));
      },
    );

    test(
      'two devices that each make the other\'s name an alias end with one',
      () {
        songs(a);
        settle([a, b]);
        a.setNow(5000);
        a.cat.entities.setAlias('Beatles', 'The Beatles');
        b.setNow(5100);
        b.cat.entities.setAlias('The Beatles', 'Beatles');
        settle([a, b]);
        expect(dump(a), dump(b));
        expect((dump(a)['aliases'] as Map).length, 1);
        expect((dump(a)['artists'] as List).length, 1);
      },
    );

    test('undoing an alias lets the one it hid take effect', () {
      songs(a);
      settle([a, b]);
      a.setNow(5000);
      a.cat.entities.setAlias('Beatles', 'The Beatles');
      b.setNow(5100);
      b.cat.entities.setAlias('The Beatles', 'Beatles');
      settle([a, b]);
      final kept = (dump(a)['aliases'] as Map).keys.single as String;
      a.setNow(9000);
      a.cat.entities.removeAlias(kept);
      settle([a, b]);
      expect(dump(a), dump(b));
      expect((dump(a)['aliases'] as Map).length, 1);
    });
  });

  group('to review', () {
    List<Map<String, Object?>> open(Dev d) => d.cat.openProposals();

    /// A song on [d] and a copy of it tagged otherwise: a proposal from the
    /// copy's file.
    int withProposal(Dev d, {String genre = 'Jazz'}) {
      final id = d.addSong('/m/1.flac', {
        'title': 'T',
        'artist': 'Ann',
        'genre': 'Rock',
      });
      d.addSong('/m/copy.flac', {
        'title': 'T',
        'artist': 'Ann',
        'genre': genre,
      });
      expect(open(d).single['field'], 'genre');
      return id;
    }

    test('a proposal arrives, and deciding it there decides it everywhere', () {
      final id = withProposal(a);
      settle([a, b]);
      expect(open(b).single['value'], 'Jazz');
      b.cat.acceptProposal(open(b).single['id'] as int);
      settle([a, b]);
      expect(open(a), isEmpty);
      expect(a.cat.song(id)!['genre'], 'Jazz');
      expect(dump(a), dump(b));
    });

    test('turned down elsewhere, the file that said it is written again', () {
      withProposal(a);
      settle([a, b]);
      a.db.execute(
        "UPDATE files SET written_rev = 5 WHERE path = '/m/copy.flac'",
      );
      b.cat.rejectProposal(open(b).single['id'] as int);
      settle([a, b]);
      expect(open(a), isEmpty);
      final w = a.db.select(
        "SELECT written_rev FROM files WHERE path = '/m/copy.flac'",
      );
      expect(w.single['written_rev'], 0);
    });

    test('a proposal waits for its song, then links the file it came from', () {
      withProposal(a);
      final (first, later) = split(a, (r) => r.entity == 'proposal');
      b.engine.apply(first);
      expect(b.db.select('SELECT 1 FROM proposals'), isEmpty);
      expect(b.db.select('SELECT 1 FROM sync_pending'), isNotEmpty);
      b.engine.apply(later);
      expect(open(b).single['value'], 'Jazz');
      expect(open(b).single['file_id'], isNotNull);
      expect(b.db.select('SELECT 1 FROM sync_pending'), isEmpty);
    });

    test('one closed before another device met it is not open there', () {
      final id = a.addSong('/m/1.flac', {'title': 'T', 'artist': 'Ann'});
      a.cat.suggest(id, {'genre': 'Jazz'}, source: 'mcp:x');
      a.cat.acceptProposal(open(a).single['id'] as int);
      settle([a, b]);
      expect(open(b), isEmpty);
      expect(b.cat.song(b.songId(a.uidOf(id))!)!['genre'], 'Jazz');
    });

    test(
      'an edit made without seeing a proposal leaves it; one made after closes it',
      () {
        final id = a.addSong('/m/1.flac', {'title': 'T', 'artist': 'Ann'});
        settle([a, b]);
        final uid = a.uidOf(id);
        b.cat.suggest(b.songId(uid)!, {'genre': 'Jazz'}, source: 'mcp:x');
        a.cat.editSong(id, {'genre': 'Folk'}, author: 'phone');
        settle([a, b]);
        expect(open(a).length, 1);
        expect(open(b).length, 1);
        expect(dump(a), dump(b));
        a.cat.editSong(id, {'genre': 'Rock'}, author: 'phone');
        settle([a, b]);
        expect(open(a), isEmpty);
        expect(open(b), isEmpty);
        expect(dump(a), dump(b));
      },
    );

    test(
      'merging closes the proposals of the song that goes, not one made apart',
      () {
        final x = a.addSong('/m/x.flac', {'title': 'X', 'artist': 'Ann'});
        final y = a.addSong('/m/y.flac', {'title': 'Y', 'artist': 'Ann'});
        a.cat.suggest(y, {'genre': 'Jazz'}, source: 'mcp:a');
        settle([a, b]);
        expect(open(b).length, 1);
        b.cat.suggest(b.songId(a.uidOf(y))!, {'year': '2001'}, source: 'mcp:b');
        a.cat.mergeSongs(x, y, author: 'phone');
        settle([a, b]);
        expect(dump(a), dump(b));
        expect((dump(b)['songs'] as Map).length, 1);
        expect([for (final p in open(a)) p['field']], ['year']);
        expect([for (final p in open(b)) p['field']], ['year']);
        expect(
          b.cat.song(open(b).single['song_id'] as int),
          isNotNull,
          reason: 'it hangs on the one song left',
        );
      },
    );

    group('matches', () {
      int fileOf(Dev d, String path) =>
          d.db.select('SELECT id FROM files WHERE path = ?', [path]).first['id']
              as int;

      void maybe(Dev d, int file, int song) => d.db.execute(
        'INSERT INTO match_review (uid, file_id, song_id, at, reason) '
        'VALUES (?, ?, ?, ?, ?)',
        [d.cat.newUid(), file, song, 1700000000, 'maybe'],
      );

      test('one arrives, and closing it anywhere closes it everywhere', () {
        final x = a.addSong('/m/x.flac', {'title': 'X', 'artist': 'Ann'});
        a.addSong('/m/y.flac', {'title': 'Y', 'artist': 'Bob'});
        maybe(a, fileOf(a, '/m/y.flac'), x);
        settle([a, b]);
        expect(b.cat.openReviews().length, 1);
        expect(dump(a), dump(b));
        b.cat.keepApart(b.cat.openReviews().single['id'] as int);
        settle([a, b]);
        expect(a.cat.openReviews(), isEmpty);
        expect(dump(a), dump(b));
      });

      test('the file it is about going closes it', () {
        final x = a.addSong('/m/x.flac', {'title': 'X', 'artist': 'Ann'});
        a.addSong('/m/y.flac', {'title': 'Y', 'artist': 'Bob'});
        maybe(a, fileOf(a, '/m/y.flac'), x);
        settle([a, b]);
        a.cat.removePath(a.loc, '/m/y.flac');
        settle([a, b]);
        expect(a.cat.openReviews(), isEmpty);
        expect(b.cat.openReviews(), isEmpty);
        expect(b.db.select('SELECT 1 FROM sync_pending'), isEmpty);
      });

      test('it waits for its file and for its song', () {
        final x = a.addSong('/m/x.flac', {'title': 'X', 'artist': 'Ann'});
        a.addSong('/m/y.flac', {'title': 'Y', 'artist': 'Bob'});
        maybe(a, fileOf(a, '/m/y.flac'), x);
        final (first, later) = split(a, (r) => r.entity == 'review');
        b.engine.apply(first);
        expect(b.cat.openReviews(), isEmpty);
        b.engine.apply(later);
        expect(b.cat.openReviews().length, 1);
        expect(b.db.select('SELECT 1 FROM sync_pending'), isEmpty);
      });
    });

    test('what was open before sync began is there for the others', () {
      final d = DevLate();
      addTearDown(d.close);
      final late = Dev('late', seed: 4);
      addTearDown(late.close);
      pull(late, d.dev);
      expect(open(late).single['value'], 'Pop');
      expect(late.cat.openReviews().length, 1);
      expect(dump(late)['proposals'], dump(d.dev)['proposals']);
      expect(dump(late)['reviews'], dump(d.dev)['reviews']);
    });
  });

  group('what the old link copied', () {
    // The phone has a song and has since edited it and heard it; the Mac
    // holds an old copy of both, as the old link made them.
    ({DevOldMac mac, String uid}) setUpOld() {
      final id = a.addSong('/phone/x.flac', {
        'title': 'Old title',
        'artist': 'Ann',
      });
      a.cat.recordPlay(id, at: 1700000000.5, event: 'completed', seconds: 100);
      a.setNow(5000);
      a.cat.editSong(id, {'title': 'New title'}, author: 'phone');
      final mac = DevOldMac(a.uidOf(id));
      addTearDown(mac.close);
      return (mac: mac, uid: a.uidOf(id));
    }

    test('a copy of the phone\'s song does not outvote the phone', () {
      final (:mac, :uid) = setUpOld();
      expect(
        mac.db.select(
          "SELECT 1 FROM sync_log WHERE entity = 'song' AND key = ?",
          [uid],
        ),
        isEmpty,
        reason: 'the Mac says nothing about a song it only copied',
      );
      mac.cat.dropCopiedPlays();
      settle([a, mac.dev]);
      expect(mac.cat.song(mac.copy)!['title'], 'New title');
      expect(dump(a)['songs'], dump(mac.dev)['songs']);
    });

    test('plays: its own travel once, the copies come back from the phone', () {
      final (:mac, uid: _) = setUpOld();
      expect(mac.cat.dropCopiedPlays(), 1);
      settle([a, mac.dev]);
      final plays = dump(a)['plays'] as Map;
      expect(plays.length, 2);
      expect(plays, dump(mac.dev)['plays']);
      // The Mac's own play (named `mac` in the old way) is the Mac's.
      final own = mac.cat.song(mac.ownSong)!['uid'];
      expect(plays.keys, contains('mac-dev|$own|1650000000000|completed'));
      expect(plays.keys.where((k) => '$k'.startsWith('dev-a|')).length, 1);
    });
  });
}
