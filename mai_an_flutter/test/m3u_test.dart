import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/m3u.dart';

Track _t(int id, String path, String title, String artist) => Track(
  id: id,
  path: path,
  title: title,
  artist: artist,
  album: 'A',
  duration: 200,
  format: 'flac',
);

void main() {
  final library = [
    _t(1, '/music/Björk/Post/01 Army of Me.flac', 'Army of Me', 'Björk'),
    _t(2, '/music/Radiohead/OKC/01 Airbag.flac', 'Airbag', 'Radiohead'),
    _t(3, '/music/Radiohead/KidA/08 Idioteque.flac', 'Idioteque', 'Radiohead'),
  ];

  test('parse: names, EXTINF and every way an entry points at a song', () {
    final f = parseM3u('/dl/Mine.m3u8', '''
\uFEFF#EXTM3U
#PLAYLIST:Night drive
#EXTINF:200,Radiohead - Airbag
/music/Radiohead/OKC/01 Airbag.flac
#EXTINF:200,Bjork - Army of Me
C:\\Users\\me\\Music\\Army of Me.mp3
../music/Radiohead/KidA/08 Idioteque.flac
file:///music/Radiohead/OKC/01%20Airbag.flac
#EXTINF:100,Nobody - Nothing
/elsewhere/nothing.mp3
''');
    expect(f.name, 'Night drive');
    expect(f.entries.length, 5);
    expect(f.entries.first.artist, 'Radiohead');
    final (paths, missed) = matchM3u(f, library);
    expect(paths, [
      '/music/Radiohead/OKC/01 Airbag.flac', // by path
      '/music/Björk/Post/01 Army of Me.flac', // by artist and title (folded)
      '/music/Radiohead/KidA/08 Idioteque.flac', // relative to the file
    ]); // the file:// Airbag repeats and is dropped
    expect(missed, 1);
  });

  test('write then read back', () async {
    final dir = Directory.systemTemp.createTempSync('m3u');
    addTearDown(() => dir.deleteSync(recursive: true));
    final a = await writeM3u(dir.path, 'Mix: one/two', library);
    final b = await writeM3u(dir.path, 'Mix: one/two', library);
    expect(a.endsWith('Mix_ one_two.m3u8'), isTrue);
    expect(b.endsWith('Mix_ one_two (2).m3u8'), isTrue);
    final back = await readM3u(a);
    expect(back.name, 'Mix: one/two');
    expect(matchM3u(back, library).$1, [for (final t in library) t.path]);
    expect(back.entries[1].title, 'Airbag');
  });
}
