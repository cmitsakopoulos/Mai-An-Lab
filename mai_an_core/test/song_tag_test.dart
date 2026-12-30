// The song tag (4.5 step D1): a file carries the uid of its song
// (MAIAN_SONG), written by a projection or a download, so the device that
// finds the file knows the song without matching tags or audio.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/metadata_objects.dart';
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

void main() {
  final cover = File('test/fixtures/cover.png').readAsBytesSync();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('songtag'));
  tearDown(() => tmp.deleteSync(recursive: true));

  const song = <String, Object?>{
    'uid': 'aaaabbbbccccdddd0000111122223333',
    'title': 'Hyperballad',
    'artist': 'Björk',
    'album': 'Post',
    'track_no': 4,
  };

  String copy(String fixture) {
    final p = '${tmp.path}/$fixture';
    File('test/fixtures/$fixture').copySync(p);
    return p;
  }

  for (final name in [
    'covered.flac',
    'covered.m4a',
    'covered_opus.m4a',
    'covered23.mp3',
    'covered24.mp3',
  ]) {
    test('$name: a projection writes the song tag once, and keeps the art', () {
      final p = copy(name);
      projectFile(p, song);
      expect(songUidOf(TinyTag.get(p)), song['uid']);
      expect(TinyTag.get(p).other['maian_song'], hasLength(1));
      // Again, and under another uid: replaced, never doubled.
      projectFile(p, {...song, 'uid': 'ffff0000ffff0000ffff0000ffff0000'});
      final t = TinyTag.get(p);
      expect(t.other['maian_song'], ['ffff0000ffff0000ffff0000ffff0000']);
      expect(t.title, 'Hyperballad');
      expect(
        holds(File(p).readAsBytesSync(), cover),
        isTrue,
        reason: 'the artwork stays',
      );
    });
  }

  test('a song without a uid writes no tag', () {
    final p = copy('covered.flac');
    projectFile(p, {...song}..remove('uid'));
    expect(songUidOf(TinyTag.get(p)), isNull);
  });

  test('a file without the tag has no song uid', () {
    expect(songUidOf(TinyTag.get(copy('covered.m4a'))), isNull);
  });

  for (final ext in ['flac', 'm4a', 'mp3']) {
    test('a download tagged with a song uid carries it ($ext)', () async {
      final p = '${tmp.path}/d.$ext';
      File('test/fixtures/tagged.$ext').existsSync()
          ? File('test/fixtures/tagged.$ext').copySync(p)
          : File('test/fixtures/covered23.mp3').copySync(p);
      await tagFile(
        p,
        TrackMetadata(
          id: p,
          title: 'T',
          artist: 'A',
          album: AlbumMetadata(
            id: 'a',
            album: 'B',
            artist: 'A',
            year: '1995',
            tracktotal: 1,
            disctotal: 1,
          ),
          tracknumber: 1,
          discnumber: 1,
        ),
        null,
        null,
        false,
        'abc123',
      );
      expect(songUidOf(TinyTag.get(p)), 'abc123');
      expect(TinyTag.get(p).title, 'T');
    });
  }

  group('scan', () {
    late Database db;
    late Catalogue cat;
    late int loc;
    setUp(() {
      db = sqlite3.openInMemory();
      cat = Catalogue(db, random: Random(3));
      loc = cat.ensureLocation(
        uid: 'mac-music',
        kind: 'folder',
        name: 'Music',
        root: tmp.path,
      );
    });
    tearDown(() => db.close());

    test('a file that says its song joins it, whatever its tags say', () {
      final first = cat.addFile(
        loc,
        'a.flac',
        tags: {'title': 'Hyperballad', 'artist': 'Björk', 'album': 'Post'},
        facts: const FileFacts(duration: 321),
      );
      final uid =
          db.select('SELECT uid FROM songs WHERE id = ?', [
                first.songId,
              ]).first['uid']
              as String;
      final r = cat.addFile(
        loc,
        'b.m4a',
        tags: {'title': 'Track 04', 'artist': 'Unknown'},
        facts: const FileFacts(duration: 322),
        songUid: uid,
      );
      expect(r.songId, first.songId);
      expect(db.select('SELECT COUNT(*) c FROM songs').first['c'], 1);
    });

    test('a song uid this library doesn\'t hold is ignored', () {
      cat.addFile(
        loc,
        'a.flac',
        tags: {'title': 'Hyperballad', 'artist': 'Björk'},
        facts: const FileFacts(duration: 321),
      );
      final r = cat.addFile(
        loc,
        'b.flac',
        tags: {'title': 'Other', 'artist': 'Someone'},
        facts: const FileFacts(duration: 200),
        songUid: 'nonesuch',
      );
      expect(r.outcome, 'new-song');
      expect(db.select('SELECT COUNT(*) c FROM songs').first['c'], 2);
    });

    test('a scan joins a file to the song it was told it is, with no tag', () {
      final phone = cat.ensureLocation(
        uid: 'pixel',
        kind: 'phone',
        name: 'Pixel',
      );
      final first = cat.addFile(
        phone,
        '/storage/Music/a.flac',
        tags: {'title': 'Named on the phone', 'artist': 'Someone else'},
        facts: const FileFacts(duration: 0.4),
      );
      // The file's own tags say another song, and it carries no song tag.
      File('test/fixtures/tagged.flac').copySync('${tmp.path}/got.flac');
      final uid =
          db.select('SELECT uid FROM songs WHERE id = ?', [
                first.songId,
              ]).first['uid']
              as String;

      final r = scanLocation(cat, loc, songHints: {'got.flac': uid});
      // Joined with no matching; the file's differing tags wait as proposals.
      expect(r.outcomes['proposed'], 1);
      expect(r.outcomes['new-song'], isNull);
      expect(db.select('SELECT COUNT(*) c FROM songs').first['c'], 1);
      expect(
        db.select(
          'SELECT COUNT(*) c FROM files WHERE song_id = ? AND location_id = ?',
          [first.songId, loc],
        ).first['c'],
        1,
      );
    });

    test('a file scanned before its hint came moves to its song on the '
        'next scan, and the song that scan made goes', () {
      final phone = cat.ensureLocation(
        uid: 'pixel',
        kind: 'phone',
        name: 'Pixel',
      );
      final asked = cat.addFile(
        phone,
        '/storage/Music/a.flac',
        tags: {'title': 'Named on the phone', 'artist': 'Someone else'},
        facts: const FileFacts(duration: 0.4),
      );
      File('test/fixtures/tagged.flac').copySync('${tmp.path}/got.flac');
      // A scan that was already going reads it with no hint: its own song.
      expect(scanLocation(cat, loc).outcomes['new-song'], 1);
      final stray = cat.fileAt(loc, 'got.flac')!.songId;
      expect(stray, isNot(asked.songId));
      final uid =
          db.select('SELECT uid FROM songs WHERE id = ?', [
                asked.songId,
              ]).first['uid']
              as String;

      final r = scanLocation(cat, loc, songHints: {'got.flac': uid});
      expect(r.unchanged, 0);
      expect(cat.fileAt(loc, 'got.flac')!.songId, asked.songId);
      expect(cat.song(stray), isNull, reason: 'it was only that file');
      expect(db.select('SELECT COUNT(*) c FROM songs').first['c'], 1);
      // Settled: the next scan with the same hint changes nothing.
      expect(scanLocation(cat, loc, songHints: {'got.flac': uid}).unchanged, 1);
    });

    test('a tag copied onto a recording of another length is not trusted', () {
      final first = cat.addFile(
        loc,
        'a.flac',
        tags: {'title': 'Hyperballad', 'artist': 'Björk'},
        facts: const FileFacts(duration: 321),
      );
      final uid =
          db.select('SELECT uid FROM songs WHERE id = ?', [
                first.songId,
              ]).first['uid']
              as String;
      final r = cat.addFile(
        loc,
        'live.flac',
        tags: {'title': 'Other', 'artist': 'Someone'},
        facts: const FileFacts(duration: 500),
        songUid: uid,
      );
      expect(r.songId, isNot(first.songId));
    });
  });
}
