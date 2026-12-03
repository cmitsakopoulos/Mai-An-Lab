// The Library's Where column, filters and quality sort (Library 4.0 step
// 2.10): every copy of a song, songs only this Mac holds, offline places.
import 'dart:io';

import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/library_link.dart';
import '../src/library_where.dart';
import '../src/locations.dart';

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late LibraryLink link;
  late String music;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('where');
    home = MaiAnHome('${tmp.path}/home');
    music = '${tmp.path}/Music';
    Directory(music).createSync(recursive: true);
    link = LibraryLink(home);
    link.ingest({
      'rev': 'r',
      'epoch': 'e',
      'seq': 1,
      'loc': 'pixel',
      'playlists': const [],
      'tracks': [
        {
          'p': '/sdcard/Hyperballad.m4a',
          't': 'Hyperballad',
          'a': 'Björk',
          'al': 'Post',
          'd': 0,
          'u': 's1',
          'f': 'M4A',
        },
        {
          'p': '/sdcard/Isobel.m4a',
          't': 'Isobel',
          'a': 'Björk',
          'al': 'Post',
          'd': 0,
          'u': 's2',
          'f': 'M4A',
        },
      ],
      'songs': [
        {
          'u': 's1',
          'rev': 1,
          'd': 0.4,
          'title': 'Hyperballad',
          'artist': 'Björk',
          'album': 'Post',
        },
        {
          'u': 's2',
          'rev': 1,
          'd': 0.4,
          'title': 'Isobel',
          'artist': 'Björk',
          'album': 'Post',
        },
      ],
    }, device: 'Pixel');
    Future<void> put(
      String name,
      String ext,
      String title,
      String album,
    ) async {
      final p = '$music/$name.$ext';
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
          tracknumber: 1,
          discnumber: 1,
        ),
      );
    }

    await put('Hyperballad', 'flac', 'Hyperballad', 'Post');
    await put('Joga', 'm4a', 'Jóga', 'Homogenic');
    final locs = MacLocations(home, findFp: false);
    final id = locs.add(music);
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('copies, Mac-only songs, filters and the quality sort', () {
    var live = true;
    final w = LibraryWhere(home.catalogue, phoneLive: () => live);
    final all = link.browse(where: w, sort: 'title', limit: 50);
    final rows = (all['rows']! as List).cast<Map<String, Object?>>();
    expect(rows.map((r) => r['t']), ['Hyperballad', 'Isobel', 'Jóga']);
    final hyper = rows[0]['w']! as List;
    expect(hyper, hasLength(2));
    expect((hyper[0] as Map)['k'], 'phone', reason: 'the phone first');
    expect((hyper[1] as Map)['f'], 'FLAC');
    expect((hyper[1] as Map)['ll'], isTrue);
    expect((rows[1]['w']! as List), hasLength(1));
    final joga = rows[2];
    expect(joga['mac'], isTrue);
    expect(joga['p'], startsWith('song:'));
    expect(((joga['w']! as List).single as Map)['n'], 'Music');

    List<Object?> titles(
      String? filter, {
      String sort = 'title',
      bool desc = false,
      String q = '',
    }) => [
      for (final r
          in link.browse(
                where: w,
                filter: filter,
                sort: sort,
                desc: desc,
                query: q,
              )['rows']!
              as List)
        (r as Map)['t'],
    ];
    expect(titles('mac_only'), ['Jóga']);
    expect(titles('phone_only'), ['Isobel']);
    expect(titles('lossless'), ['Hyperballad']);
    expect(titles(null, sort: 'quality', desc: true).first, 'Hyperballad');
    expect(titles(null, q: 'jóga'), ['Jóga']);
    expect(titles(null, q: 'isobel'), ['Isobel']);

    // An edit leaves the Mac's file behind: waiting only where tags are
    // written.
    final jid = int.parse((joga['p']! as String).substring(5));
    home.catalogue.editSong(jid, {'year': '1997'}, author: 'mac');
    expect(titles('stale'), isEmpty);
    home.catalogue.db.execute('UPDATE locations SET write_tags = 1');
    expect(titles('stale'), ['Jóga']);

    // The phone away, the folder gone: their copies show greyed.
    live = false;
    Directory(music).renameSync('${tmp.path}/Elsewhere');
    final h =
        (link.browse(where: w, sort: 'title')['rows']! as List).first as Map;
    expect([for (final c in h['w'] as List) (c as Map)['on']], [false, false]);
  });
}
