import 'package:mai_an_core/catalogue.dart';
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
}
