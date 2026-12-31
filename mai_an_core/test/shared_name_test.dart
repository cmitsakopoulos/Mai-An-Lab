import 'package:mai_an_core/search_groups.dart';
import 'package:mai_an_core/soulseek.dart';
import 'package:test/test.dart';

void main() {
  test('reads album, artist and year out of a shared folder', () {
    (String, String, String, int?) read(String p) {
      final a = readSharedFolder(p);
      return (a.album, a.artist, a.year, a.disc);
    }

    for (final (path, want) in [
      (
        r'Music\Pink Floyd\1975 - Wish You Were Here [FLAC 24-96]',
        ('Wish You Were Here', 'Pink Floyd', '1975', null),
      ),
      (
        r'@@abcde\FLAC\Pink Floyd - Animals (1977) [EAC-FLAC]',
        ('Animals', 'Pink Floyd', '1977', null),
      ),
      (
        r'Pink Floyd\Albums\Pink Floyd - 1979 - The Wall\CD2',
        ('The Wall', 'Pink Floyd', '1979', 2),
      ),
      (r'D:\Downloads\Pink_Floyd', ('Pink Floyd', '', '', null)),
      (r'Music/Portishead/Dummy - 1994', ('Dummy', 'Portishead', '1994', null)),
      (r'Music\Moby\Play 320kbps', ('Play', 'Moby', '', null)),
      (
        r'mp3\Pink_Floyd\Meddle_(1971)_[320]',
        ('Meddle', 'Pink Floyd', '1971', null),
      ),
      // As real people share them.
      (
        r'FLAC\Albums\Migos - Culture III (Deluxe) (2021) - WEB FLAC',
        ('Culture III (Deluxe)', 'Migos', '2021', null),
      ),
      (r"Music\Ann\Charlotte's Web", ("Charlotte's Web", 'Ann', '', null)),
      (
        r'_music\Miles Davis - Kind Of Blue {2022 Remaster} (1959) [CD FLAC]',
        ('Kind Of Blue (2022 Remaster)', 'Miles Davis', '1959', null),
      ),
      (
        r'lib\Miles Davis\Miles Davis • Kind Of Blue',
        ('Kind Of Blue', 'Miles Davis', '', null),
      ),
      (
        r'music\Pink Floyd\Delicate Sound Of Thunder (1988)\12 Vinyl 02',
        ('Delicate Sound Of Thunder', 'Pink Floyd', '1988', 2),
      ),
      (
        r'crap\+p+\pink floyd\[2007] oh by the way\cd 16 - [the division bell]',
        ('oh by the way', 'pink floyd', '2007', 16),
      ),
      (
        r'@@y\Lossless\Pink Floyd\STUDIO ALBUMS\Pink_Floyd_-_Games_for_May-4CD-BOOTLEG-FLAC-1999-OBSERVER',
        ('Games for May', 'Pink Floyd', '1999', null),
      ),
      (
        r'Music\P\Pink Floyd\[1971] Meddle [SMAS-832]',
        ('Meddle', 'Pink Floyd', '1971', null),
      ),
      (
        r'Music\Pink Floyd\Animals [2018 Remix]',
        ('Animals [2018 Remix]', 'Pink Floyd', '', null),
      ),
      (
        r'@@m\P\Pink Floyd\Pink Floyd - full discography\1995 - Pulse',
        ('Pulse', 'Pink Floyd', '1995', null),
      ),
      (
        r'@@m\zzz Listening zzz\Pink Floyd\zzz\pink floyd - the wall',
        ('the wall', 'pink floyd', '', null),
      ),
      // What belongs to the name stays.
      (r'Music\Van Halen\1984', ('1984', 'Van Halen', '', null)),
      (r'Music\Adele\25', ('25', 'Adele', '', null)),
      (
        r'Music\Air\Moon Safari (Deluxe Edition) [FLAC]',
        ('Moon Safari (Deluxe Edition)', 'Air', '', null),
      ),
      (
        r'Music\Moby\Play (Remastered 2014)',
        ('Play (Remastered 2014)', 'Moby', '', null),
      ),
      (r'Music\Death Cab\Live 8', ('Live 8', 'Death Cab', '', null)),
      (r'Music\X\[FLAC]', ('[FLAC]', 'X', '', null)),
      ('', ('', '', '', null)),
    ]) {
      expect(read(path), want, reason: path);
    }
  });

  test('a song without what stands before its name', () {
    final of = readSharedFolder(r'Music\Pink Floyd\1973 - Meddle');
    expect(tidySongTitle('Pink Floyd - Meddle - 06 - Echoes', of), 'Echoes');
    expect(tidySongTitle('Echoes - Live', of), 'Echoes - Live');
    expect(tidySongTitle('Meddle', of), 'Meddle');
    expect(tidySongTitle('06_One_of_These_Days', of), 'One of These Days');
    expect(tidySongTitle('99 Problems', of), '99 Problems');
    final loose = readSharedSong(
      'Migos - Culture III - 02 - Having Our Way',
      readSharedFolder(r'music\Migos'),
    );
    expect(loose.title, 'Having Our Way');
    expect((loose.of.artist, loose.of.album), ('Migos', 'Culture III'));
    expect(readSharedSong('Echoes', of).of, of);
  });

  test('the rows carry it, and what downloads use is untouched', () {
    const name =
        r'Music\Pink Floyd\1971 - Meddle [FLAC]\06 - Pink Floyd - Echoes.flac';
    final set = SoulseekResultSet()
      ..add(
        const SoulseekResponse(
          username: 'someone',
          hasFreeUploadSlot: true,
          queueLength: 0,
          uploadSpeed: 0,
          files: [SoulseekFile(filename: name, size: 100)],
        ),
      );
    final song = set.tracks.single, folder = set.albums.single;
    expect(song['about'], {
      'title': 'Echoes',
      'album': 'Meddle',
      'artist': 'Pink Floyd',
      'year': '1971',
    });
    expect((folder['about']! as Map)['album'], 'Meddle');
    expect(folder['name'], '1971 - Meddle [FLAC]');
    expect(song['filename'], name);
  });
}
