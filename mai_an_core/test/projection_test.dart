// Tag projection (Library 4.0 step 2.7): a file's tags are written from its
// song, keeping what the song doesn't own (artwork, ReplayGain, comments);
// stale files are rewritten by the device that holds them.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:mai_an_core/tinytag.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// Whether [hay] holds [needle] somewhere.
bool holds(Uint8List hay, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= hay.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

List<int> utf16le(String s) => [
  for (final u in s.codeUnits) ...[u & 0xff, u >> 8],
];

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('projection'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final cover = File('test/fixtures/cover.png').readAsBytesSync();
  const song = <String, Object?>{
    'title': 'Hyperballad',
    'artist': 'Björk',
    'album': 'Post',
    'track_no': 4,
    'year': '1995',
    'genre': 'Trip hop',
  };

  String copy(String fixture) {
    final p = '${tmp.path}/$fixture';
    File('test/fixtures/$fixture').copySync(p);
    return p;
  }

  for (final name in [
    'covered.flac',
    'covered.m4a',
    'covered23.mp3',
    'covered24.mp3',
  ]) {
    test('$name: the song\'s tags in, its art and other tags kept', () {
      final p = copy(name);
      final d0 = TinyTag.get(p).duration!;
      final w = projectFile(p, song);
      final bytes = File(p).readAsBytesSync();
      expect(w.size, bytes.length);
      final t = TinyTag.get(p);
      expect(t.title, 'Hyperballad');
      expect(t.artist, 'Björk');
      expect(t.album, 'Post');
      expect(t.track, 4);
      expect(t.trackTotal, 11, reason: 'the file\'s own total is kept');
      expect(t.year, '1995');
      expect(t.genre, 'Trip hop');
      expect(t.duration, closeTo(d0, 0.05));
      expect(holds(bytes, cover), isTrue, reason: 'the cover is kept');
      expect(
        holds(bytes, 'keepme'.codeUnits) || holds(bytes, utf16le('keepme')),
        isTrue,
        reason: 'a comment the song doesn\'t own is kept',
      );
      if (!name.endsWith('.m4a')) {
        expect(
          holds(bytes, 'REPLAYGAIN_TRACK_GAIN'.codeUnits) ||
              holds(bytes, utf16le('REPLAYGAIN_TRACK_GAIN')),
          isTrue,
        );
      }
      if (name.endsWith('.mp3')) {
        expect(bytes[3], name.contains('24') ? 4 : 3, reason: 'ID3 version');
      }
      // The old title is gone, not left beside the new one.
      expect(holds(bytes, 'Isobel'.codeUnits), isFalse);
      expect(holds(bytes, utf16le('Isobel')), isFalse);
      expect(Directory(tmp.path).listSync(), hasLength(1), reason: 'no temp');
    });
  }

  test('ffmpeg still reads every rewritten file, cover included', () {
    final probe = [
      '/opt/homebrew/bin/ffprobe',
      '/usr/local/bin/ffprobe',
    ].where((p) => File(p).existsSync()).firstOrNull;
    if (probe == null) {
      markTestSkipped('ffprobe not installed');
      return;
    }
    for (final name in [
      'covered.flac',
      'covered.m4a',
      'covered23.mp3',
      'covered24.mp3',
    ]) {
      final p = copy(name);
      projectFile(p, song);
      final r = Process.runSync(probe, [
        '-v',
        'error',
        '-show_entries',
        'format_tags=title:stream_disposition=attached_pic',
        '-of',
        'compact',
        p,
      ]);
      expect(r.stderr, '', reason: name);
      expect('${r.stdout}', contains('attached_pic=1'), reason: name);
      expect(
        '${r.stdout}'.toLowerCase(),
        contains('title=hyperballad'),
        reason: name,
      );
    }
  });

  test('a field the song lacks leaves the file; no track 0 is written', () {
    final p = copy('covered.flac');
    projectFile(p, {'title': 'Untitled'});
    final t = TinyTag.get(p);
    expect(t.title, 'Untitled');
    expect(t.artist, isNull);
    expect(t.album, isNull);
    expect(t.track, isNull);
    final m = copy('covered.m4a');
    projectFile(m, {'title': 'Untitled'});
    expect(TinyTag.get(m).track, isNull);
    final mp3 = copy('covered23.mp3');
    projectFile(mp3, {'title': 'Untitled'});
    expect(TinyTag.get(mp3).track, isNull);
  });

  test('a file that can\'t be rewritten intact is left as it was', () {
    // ID3v2.2: three-letter frames this writer can't carry over.
    final p = '${tmp.path}/old.mp3';
    final mp3 = File('test/fixtures/covered23.mp3').readAsBytesSync();
    final v22 = Uint8List.fromList(mp3)..[3] = 2;
    File(p).writeAsBytesSync(v22);
    expect(() => projectFile(p, song), throwsFormatException);
    expect(File(p).readAsBytesSync(), v22);
    final ogg = '${tmp.path}/a.ogg';
    File(ogg).writeAsStringSync('x');
    expect(() => projectFile(ogg, song), throwsUnsupportedError);
  });

  test('the downloader\'s tagFile is unchanged without owns', () async {
    final p = copy('covered23.mp3');
    await tagFile(p, trackFromSong(song));
    final bytes = File(p).readAsBytesSync();
    expect(holds(bytes, cover), isFalse); // it always replaced the tag
    expect(TinyTag.get(p).title, 'Hyperballad');
  });

  group('stale files', () {
    late Database db;
    late Catalogue cat;
    late int loc;
    late String root;

    setUp(() {
      root = '${tmp.path}/Music';
      Directory(root).createSync();
      db = sqlite3.openInMemory();
      cat = Catalogue(db, random: Random(5));
      loc = cat.ensureLocation(
        uid: 'mac',
        kind: 'folder',
        name: 'Music',
        root: root,
      );
    });
    tearDown(() => db.close());

    String put(String fixture, String rel) {
      final p = '$root/$rel';
      File('test/fixtures/$fixture').copySync(p);
      return p;
    }

    List<Map<String, Object?>> q(String sql) => [
      for (final r in db.select(sql)) {...r},
    ];

    test('an edit is written into every copy; the rescan reads nothing', () {
      final flac = put('covered.flac', 'a.flac');
      put('covered.m4a', 'a.m4a');
      scanLocation(cat, loc);
      final s = q('SELECT id FROM songs').single['id'] as int;
      expect(q('SELECT * FROM files'), hasLength(2));
      // The copies agree with the song: nothing to rewrite.
      expect(cat.staleCount(locationId: loc), 0);
      cat.editSong(s, {'title': 'Isobel (edit)'}, author: 'mac');
      expect(cat.staleCount(locationId: loc), 2);

      final r = projectStale(cat, loc, fullPath: (p) => pathAt(root, p));
      expect(r.written, 2);
      expect(r.failed, isEmpty);
      expect(cat.staleCount(locationId: loc), 0);
      expect(TinyTag.get(flac).title, 'Isobel (edit)');
      expect(TinyTag.get('$root/a.m4a').title, 'Isobel (edit)');

      // Its own rewrite isn't an outside edit.
      final again = scanLocation(cat, loc);
      expect(again.read, 0);
      expect(again.unchanged, 2);
      expect(cat.openProposals(), isEmpty);
    });

    test('a turned-down proposal rewrites the file that made it', () async {
      final p = put('covered.flac', 'a.flac');
      scanLocation(cat, loc);
      // Another program retags it.
      await tagFile(p, trackFromSong({'title': 'Isobel (live)'}), null, {
        'title',
      });
      File(p).setLastModifiedSync(DateTime(2031));
      scanLocation(cat, loc);
      final prop = cat.openProposals().single;
      expect(prop['value'], 'Isobel (live)');
      cat.rejectProposal(prop['id'] as int);
      final r = projectStale(cat, loc, fullPath: (x) => pathAt(root, x));
      expect(r.written, 1);
      expect(TinyTag.get(p).title, 'Isobel');
      expect(scanLocation(cat, loc).read, 0);
    });

    test('a location that doesn\'t take tags is never written', () {
      put('covered.flac', 'a.flac');
      put('covered.m4a', 'a.m4a');
      final before = File('$root/a.m4a').readAsBytesSync();
      cat.setWriteTags(loc, false);
      scanLocation(cat, loc);
      final s = q('SELECT id FROM songs').single['id'] as int;
      cat.editSong(s, {'genre': 'Pop'}, author: 'mac');
      final r = projectStale(cat, loc, fullPath: (p) => pathAt(root, p));
      expect(r.disabled, isTrue);
      expect(File('$root/a.m4a').readAsBytesSync(), before);
      expect(cat.staleCount(locationId: loc), 2);
    });

    test('a missing file fails and stays stale; WAV can\'t be tagged', () {
      put('covered.flac', 'a.flac');
      scanLocation(cat, loc);
      final s = q('SELECT id FROM songs').single['id'] as int;
      cat.editSong(s, {'genre': 'Pop'}, author: 'mac');
      File('$root/a.flac').deleteSync();
      var r = projectStale(cat, loc, fullPath: (p) => pathAt(root, p));
      expect(r.failed.keys, ['a.flac']);
      expect(cat.staleCount(locationId: loc), 1);

      cat.addFile(loc, 'b.wav', tags: {'title': 'x'});
      cat.editSong(
        q("SELECT song_id FROM files WHERE path = 'b.wav'").single['song_id']
            as int,
        {'genre': 'Pop'},
        author: 'mac',
      );
      r = projectStale(cat, loc, fullPath: (p) => pathAt(root, p));
      expect(r.unsupported, 1);
    });

    test('another device\'s song is edited here; only this device\'s files '
        'are rewritten', () {
      final phone = cat.ensureLocation(
        uid: 'pixel',
        kind: 'phone',
        name: 'Pixel',
      );
      final s = cat.insertSyncedSong('u1', {
        'title': 'Isobel',
        'artist': 'Björk',
        'album': 'Post',
      }, duration: 1);
      cat.mirrorFile(phone, '/sdcard/Isobel.m4a', s);
      cat.editSong(s, {'genre': 'Pop'}, author: 'mac');
      expect(cat.song(s)!['genre'], 'Pop');
      final mine = cat.addFile(loc, 'x.flac', tags: {'title': 'Isobel?'});
      cat.mergeSongs(s, mine.songId, author: 'mac');
      // The moved file is this device's to rewrite; the phone's isn't.
      expect(cat.staleFiles().map((f) => f['path']), ['x.flac']);
    });

    test(
      'projectSongsArtwork injects and removes covers on writable files',
      () {
        put('covered.flac', 'art.flac');
        put('covered24.mp3', 'art.mp3');
        scanLocation(cat, loc);
        final songIds = [
          for (final r in q('SELECT id FROM songs ORDER BY id')) r['id'] as int,
        ];
        final altCoverPath = '${tmp.path}/new_cover.png';
        // Valid PNG header + distinct marker bytes
        final altCover = [...cover.take(cover.length - 4), 1, 2, 3, 4];
        File(altCoverPath).writeAsBytesSync(altCover);

        final inj = projectSongsArtwork(cat, songIds, coverPath: altCoverPath);
        expect(inj.written, 2);
        expect(
          holds(File('$root/art.flac').readAsBytesSync(), altCover),
          isTrue,
        );
        expect(
          holds(File('$root/art.mp3').readAsBytesSync(), altCover),
          isTrue,
        );

        final rem = projectSongsArtwork(cat, songIds, removeCover: true);
        expect(rem.written, 2);
        expect(
          holds(File('$root/art.flac').readAsBytesSync(), altCover),
          isFalse,
        );
        expect(
          holds(File('$root/art.mp3').readAsBytesSync(), altCover),
          isFalse,
        );
      },
    );
  });
}
