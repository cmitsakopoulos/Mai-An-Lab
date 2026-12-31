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
import '../src/playback.dart';
import '../src/song_page.dart';
import 'seed_library.dart';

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
    seedPhone(home, {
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
    });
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
    // The phone's Hyperballad learnt the FLAC's tags (5.2.1): its copy
    // there is behind until the phone rewrites it.
    expect(titles('stale'), ['Hyperballad']);
    home.catalogue.db.execute('UPDATE locations SET write_tags = 1');
    expect(titles('stale'), ['Hyperballad', 'Jóga']);

    // The phone away, the folder gone: their copies show greyed.
    live = false;
    Directory(music).renameSync('${tmp.path}/Elsewhere');
    final h =
        (link.browse(where: w, sort: 'title')['rows']! as List).first as Map;
    expect([for (final c in h['w'] as List) (c as Map)['on']], [false, false]);
  });

  test('a song\'s page: fields, files, plays, edits and undo here', () {
    final pb = MacPlayback(home);
    final page = SongPage(home.catalogue, pb, phoneLive: () => true);
    final phone = page.describe('/sdcard/Hyperballad.m4a')!;
    expect(phone['editable'], isTrue, reason: 'one library: edited anywhere');
    expect(phone['owner'], isNull);
    // The FLAC filled what the phone's song lacked (5.2.1).
    expect((phone['history']! as List).single['author'], 'file-tags');
    final files = (phone['files']! as List).cast<Map>();
    expect(files.map((f) => f['kind']), ['phone', 'folder']);
    expect(files[1]['codec'], 'FLAC');
    expect(files[1]['lossless'], isTrue);
    expect(files[1]['tagsOff'], isTrue);
    page.edit(phone['id']! as int, {'year': '1996'});
    expect(
      (page.describe('/sdcard/Hyperballad.m4a')!['fields']! as Map)['year'],
      '1996',
    );

    final joga = page.describe(
      (link.browse(
                    where: LibraryWhere(home.catalogue),
                    filter: 'mac_only',
                  )['rows']!
                  as List)
              .cast<Map>()
              .single['p']
          as String,
    )!;
    expect(joga['editable'], isTrue);
    final id = joga['id']! as int;
    pb.played('song:$id', seconds: 200, source: 'you');
    pb.played('song:$id', seconds: 3, source: 'autoplay');
    page.edit(id, {'year': '1997', 'track_no': '2', 'composer': ''});
    expect(() => page.edit(id, {'lyrics': 'x'}), throwsArgumentError);
    expect(() => page.edit(id, {'track_no': 'two'}), throwsArgumentError);
    var d = page.describe('song:$id')!;
    expect((d['fields']! as Map)['year'], '1997');
    expect((d['fields']! as Map)['track_no'], 2);
    final plays = d['plays']! as Map;
    expect(plays['listens'], 1);
    expect(plays['skips'], 1);
    expect(plays['byDevice'], {'mac': 1});
    final h = (d['history']! as List).cast<Map>();
    expect(h.first['author'], 'mac');
    final r = page.undo(id, h.first['rev'] as int);
    expect(r.skipped, isEmpty);
    d = page.describe('song:$id')!;
    expect((d['fields']! as Map)['year'], '1995');
    expect(page.describe('song:99999'), isNull);
  });

  test(
    'a song streamed by its uid is the same row, and devices have names',
    () {
      final where = LibraryWhere(home.catalogue);
      String uidOf(String title) =>
          home.catalogue.db.select('SELECT uid FROM songs WHERE title = ?', [
                title,
              ]).single['uid']
              as String;
      final here = where.macOnlyRows().single['p'] as String;
      final joga = home.catalogue.song(where.songIdOfRow(here)!)!['uid'];
      expect(where.rowPathOf('song:$joga'), here);
      expect(where.rowFor('song:$joga'), where.rowFor(here));
      expect(where.copiesOf('song:$joga'), where.copiesOf(here));
      expect(
        where.rowPathOf('song:${uidOf('Hyperballad')}'),
        '/sdcard/Hyperballad.m4a',
      );
      expect(where.rowPathOf('/no/such.flac'), '/no/such.flac');

      final db = home.catalogue.db;
      final id = where.songIdOfRow(here)!;
      db.execute(
        "INSERT INTO devices (uid, name, kind, created) "
        "VALUES ('abcdef0123456789', 'Pixel 8', 'phone', 1)",
      );
      for (final (at, who) in [
        (10, 'abcdef0123456789'),
        (20, 'feedfeedfeedfeed'),
        (30, 'mac'),
        (40, 'me00'),
      ]) {
        db.execute(
          'INSERT INTO plays (song_id, at, event, seconds, device) '
          "VALUES (?, ?, 'completed', 100, ?)",
          [id, at, who],
        );
      }
      home.catalogue.editSong(id, {'year': '1998'}, author: 'sync:abcdef01');
      final page = SongPage(
        home.catalogue,
        MacPlayback(home),
        me: 'me00',
      ).describe('song:$joga')!;
      expect((page['plays']! as Map)['byDevice'], {
        'mac': 2,
        'A device no longer linked': 1,
        'Pixel 8': 1,
      });
      expect(((page['history']! as List).first as Map)['device'], 'Pixel 8');
    },
  );

  test('plays heard on this Mac count on Listening and in history', () {
    final pb = MacPlayback(home);
    final w = LibraryWhere(home.catalogue);
    final joga = (w.macOnlyRows().single)['p']! as String;
    pb.played(joga, seconds: 200, source: 'you');
    pb.played('/sdcard/Hyperballad.m4a', seconds: 100, source: 'you');
    pb.played('/sdcard/Hyperballad.m4a', seconds: 2);

    final s = link.stats(days: 7, where: w);
    expect(s['listens'], 2);
    expect(s['skips'], 1);
    expect(s['seconds'], 302);
    final tops = (s['topTracks']! as List).cast<Map<String, Object?>>();
    expect(tops.map((t) => t['t']), containsAll(['Jóga', 'Hyperballad']));
    expect(tops.firstWhere((t) => t['t'] == 'Jóga')['p'], joga);
    expect(
      link.stats(days: 7)['listens'],
      2,
      reason: 'every device\'s plays count; [where] only describes the songs',
    );

    final recent = (link.history(where: w)['rows']! as List)
        .cast<Map<String, Object?>>();
    expect(recent, hasLength(3));
    expect(recent.every((r) => r['missing'] == null), isTrue);
    final top = (link.history(top: true, where: w)['rows']! as List)
        .cast<Map<String, Object?>>();
    expect(top.map((r) => r['p']).toSet(), {joga, '/sdcard/Hyperballad.m4a'});
    expect(top.every((r) => r['n'] == 1), isTrue);
  });
}
