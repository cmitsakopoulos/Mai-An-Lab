// Track numbers written into titles (5.3): off for lookups, where the album
// says that they are track numbers.
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test('only where others of the album have one too', () {
    final cat = Catalogue(sqlite3.openInMemory());
    addTearDown(cat.db.close);
    final loc = cat.ensureLocation(uid: 'l', kind: 'folder', name: 'Music');
    for (final (i, (title, artist, album)) in const [
      ('02 Πάντα επιστρέφεις (Always)', 'Μητροπάνος', 'Παρέα'),
      ('10 Παρέα μ_ έναν ήλιο (Sun)', 'Μητροπάνος', 'Παρέα'),
      ('03 Bonnie & Clyde', 'Jay-Z', 'The Blueprint 2'),
      ("93 'til Infinity", 'Souls Of Mischief', "93 'til Infinity"),
      ('15 Step', 'Radiohead', 'In Rainbows'),
      ('20 Min', 'Lil Uzi Vert', 'Luv'),
      ('10 Years', 'Lil Uzi Vert', 'Luv'),
      ('365', 'Zedd', 'Hits'),
    ].indexed) {
      cat.addFile(
        loc,
        '$i.flac',
        tags: {'title': title, 'artist': artist, 'album': album},
        facts: FileFacts(codec: 'flac', duration: 200.0 + i * 10),
      );
    }
    final asked = {for (final q in songsToMatch(cat.db, all: true)) q.title};
    expect(asked, {
      'Πάντα επιστρέφεις (Always)',
      'Παρέα μ_ έναν ήλιο (Sun)',
      '03 Bonnie & Clyde',
      "93 'til Infinity",
      '15 Step',
      '20 Min',
      '10 Years',
      '365',
    });
    // Lyrics are asked for by the same name; the library keeps its own.
    final r = cat.db
        .select("SELECT id, title FROM songs WHERE title LIKE '02 %'")
        .single;
    expect(lyricsQueryOf(cat.db, r['id'] as int)!.title, startsWith('Πάντα'));
  });
}
