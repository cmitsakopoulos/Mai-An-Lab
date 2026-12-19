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

  group('iPhone Playlists folder', () {
    late Directory docs;
    setUp(() => docs = Directory.systemTemp.createTempSync('m3u_docs'));
    tearDown(() => docs.deleteSync(recursive: true));

    test('export makes Files → Mai An → Playlists and writes there', () async {
      final dir = await m3uExportFolder(
        libraryFolder: '${docs.path}/Music',
        documentsDir: docs.path,
      );
      expect(dir, '${docs.path}/$kIosPlaylistsFolder');
      expect(Directory(dir!).existsSync(), isTrue);
      final path = await writeM3u(dir, 'Road: trip', const []);
      expect(path, '${docs.path}/Playlists/Road_ trip.m3u8');
    });

    test('import looks in Playlists, then the music folder', () async {
      final music = Directory('${docs.path}/Music')..createSync();
      final lists = Directory('${docs.path}/Playlists')..createSync();
      File('${music.path}/old.m3u').writeAsStringSync('#EXTM3U\n');
      File('${lists.path}/new.m3u8').writeAsStringSync('#EXTM3U\n');
      File('${docs.path}/root.m3u8').writeAsStringSync('#EXTM3U\n');
      expect(m3uFolders(libraryFolder: music.path, documentsDir: docs.path), [
        lists.path,
        music.path,
      ]);
      final found = await findM3uFiles(
        libraryFolder: music.path,
        documentsDir: docs.path,
      );
      expect(found.map((f) => f.path.split('/').last).toSet(), {
        'old.m3u',
        'new.m3u8',
      });
    });

    test('without Documents (Android, desktop) nothing changes', () {
      expect(m3uFolders(libraryFolder: '/x').last, '/x');
      expect(
        m3uFolders(libraryFolder: '/x').any((d) => d.contains('Playlists')),
        isFalse,
      );
    });
  });
}
