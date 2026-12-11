// The Mac's own folders and drives in the 4.0 catalogue (step 2.6):
// scanned in a background isolate, matched to the phone's songs, unsure
// matches reviewed.
import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show Catalogue;
import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/tinytag.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:test/test.dart';

import '../src/hasher.dart';
import '../src/home.dart';
import '../src/locations.dart';
import 'seed_library.dart';

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late MacLocations locs;
  late String music;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('locations');
    home = MaiAnHome('${tmp.path}/home');
    locs = MacLocations(home, findFp: false);
    music = '${tmp.path}/Music';
    Directory(music).createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> file(
    String rel, {
    String title = 'Hyperballad',
    String album = 'Post',
  }) async {
    final p = '$music/$rel';
    File(p).parent.createSync(recursive: true);
    final ext = rel.substring(rel.lastIndexOf('.') + 1);
    File('../mai_an_core/test/fixtures/tagged.$ext').copySync(p);
    await tagFile(
      p,
      TrackMetadata(
        id: p,
        title: title,
        artist: 'Björk',
        album: AlbumMetadata(
          id: 'a',
          album: album,
          artist: 'Björk',
          year: '1995',
          tracktotal: 11,
          disctotal: 1,
        ),
        tracknumber: 4,
        discnumber: 1,
      ),
    );
  }

  /// The phone's songs, as sync leaves them in the catalogue.
  void phoneHas(
    List<(String uid, String title, String album)> songs, {
    int songRev = 1,
  }) {
    seedPhone(home, {
      'tracks': [
        for (final (u, t, _) in songs)
          {'p': '/sdcard/$t.m4a', 't': t, 'a': 'Björk', 'd': 0, 'u': u},
      ],
      'songs': [
        for (final (u, t, al) in songs)
          {
            'u': u,
            'rev': songRev,
            'd': 0.4,
            'title': t,
            'artist': 'Björk',
            'album': al,
          },
      ],
    });
  }

  List<Map<String, Object?>> q(String sql) => [
    for (final r in home.catalogue.db.select(sql)) {...r},
  ];

  test('a folder is scanned in the background into songs', () async {
    await file('Post/04 Hyperballad.flac');
    await file('Post/05 Isobel.m4a', title: 'Isobel');
    final id = locs.add(music);
    expect(locs.scanning(id), isTrue);
    final r = await locs.scan(id); // already running: null
    expect(r, isNull);
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final l = (locs.list()['locations'] as List).single as Map;
    expect(l['kind'], 'folder');
    expect(l['name'], 'Music');
    expect(l['online'], isTrue);
    expect(l['files'], 2);
    expect(l['songs'], 2);
    expect((l['scan'] as Map)['state'], 'done');
    expect(((l['scan'] as Map)['result'] as Map)['read'], 2);

    // A rescan reads nothing new.
    final again = await locs.scan(id);
    expect(again!.unchanged, 2);
  });

  test('another computer\'s folder is not this one\'s to list, scan or take '
      'out', () async {
    expect(locs.ownCount, 0);
    locs.add(music, scanNow: false);
    // Mirrored by sync: another device's folder, with no root here.
    home.catalogue.db.execute(
      "INSERT INTO locations (uid, kind, name, device) "
      "VALUES ('away-1', 'folder', 'Music', 'other-device')",
    );
    final away =
        home.catalogue.db
                .select("SELECT id FROM locations WHERE uid = 'away-1'")
                .first['id']
            as int;
    expect(locs.ownCount, 1);
    final ids = [
      for (final l in (locs.list()['locations'] as List).cast<Map>()) l['id'],
    ];
    expect(ids, isNot(contains(away)));
    expect(await locs.scan(away), isNull);
    expect(() => locs.remove(away), throwsArgumentError);
    expect(
      home.catalogue.db.select('SELECT 1 FROM locations WHERE id = ?', [away]),
      isNotEmpty,
    );
  });

  test('folders can\'t overlap, and must exist', () async {
    locs.add(music);
    Directory('$music/Post').createSync();
    expect(() => locs.add('$music/Post'), throwsArgumentError);
    expect(() => locs.add(tmp.path), throwsArgumentError);
    expect(() => locs.add('${tmp.path}/nowhere'), throwsArgumentError);
    // The same folder spelt with dots or a trailing slash is the same folder.
    expect(() => locs.add('$music/Post/..'), throwsArgumentError);
    expect(() => locs.add('$music/./'), throwsArgumentError);
    // A sibling whose name starts the same is not inside.
    Directory('${music}2').createSync();
    expect(locs.add('${music}2/.'), isPositive);
    final roots = [
      for (final l in (locs.list()['locations'] as List).cast<Map>()) l['root'],
    ];
    expect(roots, contains('${music}2'));
    expect(locs.placeOf('${music}2/a/../b.flac')?.rel, 'b.flac');
    expect(locs.placeOf('$music/../outside.flac'), isNull);
  });

  test('a Mac copy of a phone song joins it; an unsure one waits', () async {
    phoneHas([('s1', 'Hyperballad', 'Post'), ('s2', 'Isobel', 'Post')]);
    await file('Post/04 Hyperballad.flac');
    // Same artist and title, another album: maybe the same, maybe not.
    await file(
      'Live/Isobel.flac',
      title: 'Isobel',
      album: 'Live at Shepherds Bush',
    );
    final id = locs.add(music);
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final hb = q("SELECT * FROM songs WHERE uid = 's1'").single;
    expect(
      q(
        'SELECT path FROM files WHERE song_id = ${hb['id']} ORDER BY path',
      ).map((r) => r['path']),
      ['/sdcard/Hyperballad.m4a', 'Post/04 Hyperballad.flac'],
    );
    final reviews = locs.reviews();
    expect(reviews, hasLength(1));
    expect(reviews.single['candidate'], containsPair('title', 'Isobel'));
    expect((reviews.single['file'] as Map)['path'], 'Live/Isobel.flac');
    expect(locs.list()['reviews'], 1);

    // The listener says it's the same song: the phone's song keeps it.
    locs.decide(reviews.single['id'] as int, same: true);
    // One song now (the smaller of the two uids names it), with both files.
    final isobel = q(
      'SELECT s.* FROM songs s JOIN files f ON f.song_id = s.id '
      "WHERE f.path = 'Live/Isobel.flac'",
    ).single;
    expect(isobel['album'], 'Post'); // the phone's truth, not filled in
    expect(
      q('SELECT * FROM files WHERE song_id = ${isobel['id']}'),
      hasLength(2),
    );
    expect(locs.reviews(), isEmpty);
  });

  test('removing a folder drops its files, never the phone\'s songs', () async {
    phoneHas([('s1', 'Hyperballad', 'Post')]);
    await file('a.flac');
    await file('b.m4a', title: 'Isobel');
    final id = locs.add(music);
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(q('SELECT * FROM songs'), hasLength(2));
    final phone = (locs.list()['locations'] as List).first as Map;
    expect(phone['kind'], 'phone');
    expect(() => locs.remove(phone['id'] as int), throwsArgumentError);
    expect(() => locs.scan(phone['id'] as int), throwsArgumentError);

    locs.remove(id);
    expect(q('SELECT uid FROM songs').map((r) => r['uid']), ['s1']);
    expect(q('SELECT * FROM files'), hasLength(1));
    expect(File('$music/a.flac').existsSync(), isTrue);
    expect(locs.list()['locations'], hasLength(1));
  });

  test('the Mac\'s copies take the phone\'s tags only when asked', () async {
    phoneHas([('s1', 'Hyperballad', 'Post')]);
    await file('Post/04 Hyperballad.flac');
    // Its own tags say a little more: a genre the phone's song lacks.
    final p = '$music/Post/04 Hyperballad.flac';
    await tagFile(
      p,
      TrackMetadata(
        id: p,
        title: 'Hyperballad',
        artist: 'Björk',
        album: const AlbumMetadata(
          id: 'a',
          album: 'Post',
          artist: 'Björk',
          year: '1995',
          tracktotal: 11,
          disctotal: 1,
          genres: ['Trip hop'],
        ),
        tracknumber: 4,
        discnumber: 1,
      ),
    );
    Future<void> settle(int id) async {
      while (locs.scanning(id)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    final id = locs.add(music);
    await settle(id);
    Map at() =>
        (locs.list()['locations'] as List).firstWhere((l) => l['id'] == id)
            as Map;
    expect(at()['write_tags'], isFalse);
    // The genre is a proposal for the phone's song; until it's settled the
    // copy isn't rewritten.
    final props = home.catalogue.openProposals();
    expect(props.map((p) => p['value']), contains('Trip hop'));
    expect(at()['stale'], 0);
    for (final p in props) {
      home.catalogue.rejectProposal(p['id'] as int);
    }
    expect(at()['stale'], 1);
    expect(TinyTag.get(p).genre, 'Trip hop'); // not without being asked

    // The listener says yes: the scan rewrites it from the phone's song.
    locs.setWriteTags(id, true);
    await settle(id);
    expect(TinyTag.get(p).genre, isNull);
    expect(at()['stale'], 0);
    expect(
      ((at()['scan'] as Map)['result'] as Map)['tags'],
      containsPair('written', 1),
    );

    // The phone renames the song: the copy follows on its own.
    home.catalogue.db.execute(
      "UPDATE songs SET title = 'Hyperballad (Live)', meta_rev = 2 "
      "WHERE uid = 's1'",
    );
    locs.projectSoon(after: Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await settle(id);
    expect(TinyTag.get(p).title, 'Hyperballad (Live)');
    expect(locs.reviews(), isEmpty);
    expect(() => locs.setWriteTags(1, true), throwsArgumentError); // the phone
  });

  test('tags that disagree wait; the phone\'s song is changed there', () async {
    phoneHas([('s1', 'Hyperballad', 'Post')]);
    await file('Post/04 Hyperballad.flac', title: 'Hyperballad');
    await file('Mine/Army of Me.flac', title: 'Army of Me');
    final id = locs.add(music);
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // The Mac's own song: another program sets a genre.
    final mine = '$music/Mine/Army of Me.flac';
    await tagFile(
      mine,
      TrackMetadata(
        id: mine,
        title: 'Army of Me',
        artist: 'Björk',
        album: const AlbumMetadata(
          id: 'a',
          album: 'Post',
          artist: 'Björk',
          year: '1995',
          tracktotal: 11,
          disctotal: 1,
          genres: ['Pop'],
        ),
        tracknumber: 4,
        discnumber: 1,
      ),
      null,
      {'genre'},
    );
    File(mine).setLastModifiedSync(DateTime(2031));
    await locs.scan(id);
    final ps = locs.proposals();
    final pop = ps.firstWhere((p) => p['value'] == 'Pop');
    expect(pop['field'], 'genre');
    expect(pop['current'], 'Ambient'); // the fixture's
    expect((pop['file'] as Map)['path'], 'Mine/Army of Me.flac');
    expect(pop.containsKey('phone_path'), isFalse);
    expect(locs.list()['proposals'], ps.length);

    final rev0 = locs.rev;
    expect(locs.settle([pop['id'] as int], accept: true), 1);
    expect(locs.rev, greaterThan(rev0));
    final army = q("SELECT * FROM songs WHERE title = 'Army of Me'").single;
    expect(army['genre'], 'Pop');

    // The phone's song is the same song here: the Mac's copy says year 1995,
    // the song has none. Accepting edits it (and the change travels).
    final yr = locs.proposals().firstWhere((p) => p['field'] == 'year');
    expect(yr.containsKey('phone_path'), isFalse);
    expect(locs.settle([yr['id'] as int], accept: true), 1);
    final hb = q("SELECT * FROM songs WHERE uid = 's1'").single;
    expect(hb['year'], '1995');
    expect(locs.proposals().map((p) => p['id']), isNot(contains(yr['id'])));

    // Turning one down is never an edit.
    final rest = [for (final p in locs.proposals()) p['id'] as int];
    expect(locs.settle(rest, accept: false), rest.length);
    expect(locs.proposals(), isEmpty);
    expect(
      q("SELECT * FROM songs WHERE uid = 's1'").single['meta_rev'],
      hb['meta_rev'],
      reason: 'turning them down changed nothing',
    );
  });

  Future<int> scanned() async {
    final id = locs.add(music);
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return id;
  }

  int songs() =>
      home.catalogue.db.select('SELECT COUNT(*) AS n FROM songs').first['n']!
          as int;

  test('Remove from this Mac deletes the file and keeps the song', () async {
    await file('Post/04 Hyperballad.flac');
    await file('Post/05 Isobel.m4a', title: 'Isobel');
    await scanned();
    final cat = home.catalogue;
    final hb =
        cat.db
                .select("SELECT id FROM songs WHERE title = 'Hyperballad'")
                .first['id']!
            as int;
    expect(locs.filesOf(hb).single.path, '$music/Post/04 Hyperballad.flac');

    final r = locs.removeFiles([hb]);
    expect(r.files, 1);
    expect(r.failed, isEmpty);
    expect(File('$music/Post/04 Hyperballad.flac').existsSync(), isFalse);
    expect(File('$music/Post/05 Isobel.m4a').existsSync(), isTrue);
    expect(songs(), 2, reason: 'the song stays in the library');
    expect(locs.filesOf(hb), isEmpty);
  });

  test('the last-copy rule: a file goes only when another device holds '
      'the same bytes', () async {
    await file('Post/04 Hyperballad.flac');
    await scanned();
    final cat = home.catalogue;
    final hb = cat.db.select('SELECT id FROM songs').first['id']! as int;
    final path = '$music/Post/04 Hyperballad.flac';
    final me = home.sync.deviceUid;

    var r = await locs.removeHere([hb], device: me);
    expect(r.files, 0);
    expect(r.kept[hb]!.only, isTrue);
    expect(File(path).existsSync(), isTrue);
    expect(
      cat.db.select('SELECT sha256 FROM files').single['sha256'],
      isNotNull,
      reason: 'the file was hashed to decide, and the hash kept',
    );

    final box = cat.ensureLocation(
      uid: 'box-loc',
      kind: 'folder',
      name: 'Music',
      device: 'dev-box',
    );
    cat.db.execute(
      'INSERT INTO files (song_id, location_id, path, added, sha256) '
      'VALUES (?, ?, ?, 0, NULL)',
      [hb, box, '/box/Hyperballad.flac'],
    );
    r = await locs.removeHere([hb], device: me);
    expect(r.kept[hb]!.unchecked, hasLength(1));

    final real = (await hashFile(File(path)))!;
    r = await locs.removeHere(
      [hb],
      device: me,
      dryRun: true,
      known: {
        hb: {
          'dev-box': {real},
        },
      },
    );
    expect(r.files, 1, reason: 'a hash learnt just now counts');
    expect(File(path).existsSync(), isTrue, reason: 'a dry run');

    cat.db.execute("UPDATE files SET sha256 = 'beef' WHERE path LIKE '/box/%'");
    r = await locs.removeHere([hb], device: me);
    expect(r.kept[hb]!.other, hasLength(1));
    expect(File(path).existsSync(), isTrue);

    cat.db.execute('UPDATE files SET sha256 = ? WHERE path LIKE ?', [
      real,
      '/box/%',
    ]);
    r = await locs.removeHere([hb], device: me);
    expect(r.files, 1);
    expect(r.kept, isEmpty);
    expect(File(path).existsSync(), isFalse);
    expect(songs(), 1, reason: 'the song stays in the library');
  });

  test('Free up space: longest unplayed first, only what is safe, down to '
      'the amount', () async {
    await file('Post/04 Hyperballad.flac');
    await file('Post/05 Isobel.m4a', title: 'Isobel');
    await file('Post/06 Possibly Maybe.flac', title: 'Possibly Maybe');
    await scanned();
    final cat = home.catalogue;
    final me = home.sync.deviceUid;
    int idOf(String t) =>
        cat.db.select('SELECT id FROM songs WHERE title = ?', [t]).first['id']!
            as int;
    final hb = idOf('Hyperballad'), isobel = idOf('Isobel');
    final maybe = idOf('Possibly Maybe');
    final box = cat.ensureLocation(
      uid: 'box-loc',
      kind: 'folder',
      name: 'Music',
      device: 'dev-box',
    );
    Future<void> boxHolds(int song, String path, {bool same = true}) async {
      final sha = same
          ? await hashFile(File(locs.filesOf(song).single.path))
          : 'beef';
      cat.db.execute(
        'INSERT INTO files (song_id, location_id, path, added, sha256) '
        'VALUES (?, ?, ?, 0, ?)',
        [song, box, path, sha],
      );
    }

    await boxHolds(hb, '/box/hb.flac');
    await boxHolds(isobel, '/box/isobel.m4a', same: false);
    await boxHolds(maybe, '/box/maybe.flac');
    // Hyperballad was played just now: it goes last.
    cat.recordPlay(hb, at: Catalogue.now() + 60, event: 'completed');

    final r = await locs.freeUp(1, device: me);
    expect(r.files, 1, reason: 'one file is enough for one byte');
    expect(r.kept, 1, reason: 'Isobel is other bytes on the box');
    expect(r.bytes, greaterThan(0));
    expect(locs.filesOf(maybe), isEmpty);
    expect(locs.filesOf(isobel), hasLength(1));
    expect(locs.filesOf(hb), hasLength(1));

    // Marked to keep here: passed over; nothing else may go.
    final r2 = await locs.freeUp(
      1 << 40,
      device: me,
      keep: {cat.song(hb)!['uid'] as String},
    );
    expect(r2.files, 0);
    expect(locs.filesOf(hb), hasLength(1));

    final r3 = await locs.freeUp(1 << 40, device: me);
    expect(r3.files, 1);
    expect(locs.filesOf(hb), isEmpty);
    expect(songs(), 3, reason: 'the songs stay in the library');
  });

  test('Delete from library takes the song, its file, and tells every '
      'device', () async {
    await file('Post/04 Hyperballad.flac');
    await file('Post/05 Isobel.m4a', title: 'Isobel');
    await scanned();
    final cat = home.catalogue;
    final hb =
        cat.db
                .select("SELECT id FROM songs WHERE title = 'Hyperballad'")
                .first['id']!
            as int;

    final r = locs.deleteSongs([hb]);
    expect(r.songs, 1);
    expect(r.files, 1);
    expect(File('$music/Post/04 Hyperballad.flac').existsSync(), isFalse);
    expect(songs(), 1);
    expect(
      cat.db
          .select(
            "SELECT value FROM sync_log WHERE entity = 'song' "
            "AND field = '!'",
          )
          .single['value'],
      '{"forget":1}',
      reason: 'the other devices pass over their files of it',
    );
  });

  test('a file that can\'t be deleted keeps its song', () async {
    await file('Post/04 Hyperballad.flac');
    await scanned();
    final cat = home.catalogue;
    final hb = cat.db.select('SELECT id FROM songs').first['id']! as int;
    // Where the folder isn't there (a drive that isn't plugged in), the
    // file can't be said to be gone.
    Directory(music).renameSync('${tmp.path}/Music-away');
    final r = locs.deleteSongs([hb]);
    expect(r.songs, 0);
    expect(r.failed.single, contains('Hyperballad'));
    expect(songs(), 1);
    expect(locs.filesOf(hb), hasLength(1), reason: 'its row stays');
  });
}
