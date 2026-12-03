// The Mac's own folders and drives in the 4.0 catalogue (step 2.6):
// scanned in a background isolate, matched to the phone's songs, unsure
// matches reviewed.
import 'dart:io';

import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/tinytag.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/library_link.dart';
import '../src/locations.dart';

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

  /// The phone's songs, as the link brings them.
  void phoneHas(
    List<(String uid, String title, String album)> songs, {
    String rev = 'r',
    int songRev = 1,
    void Function()? onSongs,
  }) {
    (LibraryLink(home)..onSongs = onSongs).ingest({
      'rev': rev,
      'epoch': 'e',
      'seq': 1,
      'loc': 'pixel',
      'playlists': const [],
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
    }, device: 'Pixel');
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

  test('folders can\'t overlap, and must exist', () async {
    locs.add(music);
    Directory('$music/Post').createSync();
    expect(() => locs.add('$music/Post'), throwsArgumentError);
    expect(() => locs.add(tmp.path), throwsArgumentError);
    expect(() => locs.add('${tmp.path}/nowhere'), throwsArgumentError);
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
    final isobel = q("SELECT * FROM songs WHERE uid = 's2'").single;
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
    var told = 0;
    phoneHas(
      [('s1', 'Hyperballad (Live)', 'Post')],
      rev: 'r2',
      songRev: 2,
      onSongs: () {
        told++;
        locs.projectSoon(after: Duration.zero);
      },
    );
    expect(told, 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await settle(id);
    expect(TinyTag.get(p).title, 'Hyperballad (Live)');
    expect(locs.reviews(), isEmpty);
    expect(() => locs.setWriteTags(1, true), throwsArgumentError); // the phone
  });
}
