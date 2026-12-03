// A 4.0 phone's song catalogue, mirrored into the Mac's catalogue.db from
// the link's snapshots and deltas (Library 4.0 step 2.5).
import 'dart:io';

import '../src/home.dart';
import '../src/library_link.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late LibraryLink lib;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mirror');
    home = MaiAnHome('${tmp.path}/home');
    lib = LibraryLink(home);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, Object?> song(String u, String title, {int rev = 1}) => {
    'u': u,
    'rev': rev,
    'd': 200.0,
    'title': title,
    'artist': 'Björk feat. Thom Yorke',
    'album_artist': 'Björk',
    'album': 'Selmasongs',
    'composer': 'Björk',
  };

  Map<String, Object?> track(String p, String u) => {
    'p': p,
    't': 'T',
    'a': 'Björk',
    'al': 'Selmasongs',
    'd': 200,
    'f': 'FLAC',
    'br': 900,
    'ad': 1000,
    'u': u,
  };

  Map<String, Object?> snapshot({String loc = 'pixel', int seq = 3}) => {
    'rev': 'r1',
    'epoch': 'e1',
    'seq': seq,
    'loc': loc,
    'playlists': const [],
    'tracks': [track('/m/a.flac', 'sa'), track('/m/b.flac', 'sb')],
    'songs': [song('sa', 'Cvalda'), song('sb', 'Scatterheart')],
    'plays': [
      {
        'id': 1,
        'p': '/m/a.flac',
        'at': 100.0,
        'e': 'completed',
        's': 190.0,
        'u': 'sa',
        'src': 'jarvis',
      },
    ],
  };

  List<Map<String, Object?>> q(String sql) => [
    for (final r in home.catalogue.db.select(sql)) {...r},
  ];

  test('a snapshot mirrors the phone\'s songs, files and plays', () {
    lib.ingest(snapshot(), device: 'Pixel 9');
    expect(lib.loc, 'pixel');
    final loc = home.catalogue.locations().single;
    expect(loc['name'], 'Pixel 9');
    expect(loc['is_master'], 1);
    final songs = q('SELECT * FROM songs ORDER BY title');
    expect(songs.map((s) => s['title']), ['Cvalda', 'Scatterheart']);
    expect(songs.first['album_artist'], 'Björk');
    expect(songs.first['owner'], 'pixel');
    final f = q("SELECT * FROM files WHERE path = '/m/a.flac'").single;
    expect(f['codec'], 'FLAC');
    expect(f['bitrate'], 900);
    expect(f['origin'], 'mirror');
    final p = q('SELECT * FROM plays').single;
    expect(p['source'], 'jarvis');
    expect(p['device'], 'pixel');
    // The old tables are as before.
    expect(lib.catalogue.keys, ['/m/a.flac', '/m/b.flac']);

    // A second snapshot replaces it: b and its song gone, plays not doubled.
    final again = snapshot()
      ..['tracks'] = [track('/m/a.flac', 'sa')]
      ..['songs'] = [song('sa', 'Cvalda')];
    lib.ingest(again, device: 'Pixel 9');
    expect(q('SELECT uid FROM songs').map((r) => r['uid']), ['sa']);
    expect(q('SELECT * FROM files'), hasLength(1));
    expect(q('SELECT * FROM plays'), hasLength(1));
  });

  test('a delta edits, moves and drops songs, and adds plays', () {
    lib.ingest(snapshot(), device: 'Pixel 9');
    final r = lib.applyDelta({
      'epoch': 'e1',
      'loc': 'pixel',
      'from': 3,
      'to': 6,
      'upserts': {
        'tracks': [track('/m/c.flac', 'sc')],
        'songs': [song('sa', 'Cvalda (Live)', rev: 2), song('sc', 'New World')],
        'plays': [
          {
            'id': 2,
            'p': '/m/c.flac',
            'at': 200.0,
            'e': 'skipped_early',
            'u': 'sc',
            'src': 'autoplay',
          },
        ],
        'playlists': const [],
      },
      'deletes': {
        'tracks': ['/m/b.flac'],
        'songs': ['sb'],
        'playlists': const [],
      },
    }, device: 'Pixel 9');
    expect(r, {'seq': 6});
    final a = q("SELECT * FROM songs WHERE uid = 'sa'").single;
    expect(a['title'], 'Cvalda (Live)');
    expect(a['meta_rev'], 2);
    expect(q("SELECT * FROM songs WHERE uid = 'sb'"), isEmpty);
    expect(q('SELECT path FROM files ORDER BY path').map((r) => r['path']), [
      '/m/a.flac',
      '/m/c.flac',
    ]);
    expect(q('SELECT source FROM plays ORDER BY at').map((r) => r['source']), [
      'jarvis',
      'autoplay',
    ]);
  });

  test('a delta from a phone the mirror lacks asks for a snapshot', () {
    // The Mac synced with the phone before either had songs.
    lib.ingest(snapshot()..remove('loc'), device: 'Pixel 9');
    expect(lib.loc, '');
    final delta = {
      'epoch': 'e1',
      'loc': 'pixel',
      'from': 3,
      'to': 4,
      'upserts': const {},
      'deletes': const {},
    };
    expect(lib.applyDelta(delta, device: 'Pixel 9')['resync'], true);
    lib.ingest(snapshot(seq: 4), device: 'Pixel 9');
    expect(lib.applyDelta(delta, device: 'Pixel 9'), {'seq': 4});
    // A 3.x phone (no loc) never asks.
    expect(
      lib.applyDelta(
        {...delta, 'from': 4, 'to': 5}..remove('loc'),
        device: 'P',
      ),
      {'seq': 5},
    );
  });

  test('a broken mirror never fails the link', () {
    // The catalogue's plays table is gone: every mirror write fails.
    home.catalogue.db.execute('DROP TABLE plays');
    lib.ingest(snapshot(), device: 'Pixel 9');
    expect(lib.catalogue, hasLength(2));
    expect(lib.loc, '');
    // Nor does it ask for a resync per change after that.
    final r = lib.applyDelta({
      'epoch': 'e1',
      'loc': 'pixel',
      'from': 3,
      'to': 4,
      'upserts': const {},
      'deletes': const {},
    }, device: 'Pixel 9');
    expect(r, {'seq': 4});
    // Nothing half-written.
    expect(q('SELECT * FROM songs'), isEmpty);
  });

  test('the mirror survives a restart', () {
    lib.ingest(snapshot(), device: 'Pixel 9');
    final again = LibraryLink(MaiAnHome('${tmp.path}/home'));
    expect(again.loc, 'pixel');
  });
}
