// Who a song is by: the names in its artist and title, and how a name that may
// be several people's comes apart (credits.dart, entities.dart).
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/src/credits.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  group('reading', () {
    List<String> pieces(String n) => [
      for (final p in namePieces(n)) n.substring(p.from, p.to),
    ];

    test('where a name may come apart', () {
      expect(pieces('Ann, Bo & Cy'), ['Ann', 'Bo', 'Cy']);
      expect(pieces('Ann x Bo; Cy'), ['Ann', 'Bo', 'Cy']);
      expect(pieces('Migos/Lil Uzi Vert'), ['Migos', 'Lil Uzi Vert']);
      expect(pieces('AC/DC'), ['AC/DC']);
      expect(isJoint('Max Mix'), isFalse);
    });

    test('guests in the artist and in the title', () {
      void reads(String a, String t, String by, List<String> guests) {
        final c = readCredit(a, t);
        expect([c.by, ...c.guests], [by, ...guests], reason: '$a | $t');
      }

      reads('Ann Ft Bo & Cy', 'X', 'Ann', ['Bo & Cy']);
      reads('Ann', 'X (feat. Bo) (Live)', 'Ann', ['Bo']);
      reads('Ann', 'X ft. Bo - Remix', 'Ann', ['Bo']);
      reads('Ann', 'Left', 'Ann', []);
    });

    test('coming apart around the acts that are known', () {
      List<String>? parts(String n, Set<String> known) =>
          partsOf(n, known.contains);
      expect(parts('Ann & Bo', {'Ann'}), ['Ann', 'Bo']);
      expect(parts('Ann & Bo', {'Ann', 'Ann & Bo'}), ['Ann & Bo']);
      expect(parts('Ann & The Bobs, Cy', {'Ann', 'Ann & The Bobs'}), [
        'Ann & The Bobs',
        'Cy',
      ]);
      expect(parts('Ann & Bo', {}), isNull);
      // "Bo & Cy" may be a duo.
      expect(parts('Ann, Bo & Cy', {'Ann'}), isNull);
    });
  });

  group('in the library', () {
    late Catalogue cat;
    late int loc;
    var n = 0;
    setUp(() {
      cat = Catalogue(sqlite3.openInMemory());
      loc = cat.ensureLocation(uid: 'here', kind: 'phone', name: 'Here');
    });
    tearDown(() => cat.db.close());

    int add(String title, String artist, {String? albumArtist}) => cat
        .addFile(
          loc,
          '${n++}.flac',
          tags: {
            'title': title,
            'artist': artist,
            'album': 'Days',
            'album_artist': ?albumArtist,
          },
          facts: FileFacts(codec: 'flac', duration: 100.0 + n * 20),
        )
        .songId;
    List<String> by(int song) => [
      for (final r in cat.db.select(
        'SELECT a.name, x.role FROM song_artists x '
        'JOIN artists a ON a.id = x.artist_id WHERE x.song_id = ? '
        'ORDER BY x.role DESC, x.position',
        [song],
      ))
        r['role'] == 'main' ? '${r['name']}' : '+${r['name']}',
    ];

    test('a song is by all its artists, and its guests are guests', () {
      add('One', 'Ann');
      final s = add('Two (feat. Cy & Ann)', 'Ann & Bo', albumArtist: 'Various');
      expect(by(s), ['Ann', 'Bo', '+Cy']);
      cat.editSong(s, {'title': 'Two'}, author: 'me');
      expect(by(s), ['Ann', 'Bo']);
    });

    test('a name comes apart once one of its acts is here on their own', () {
      final s = add('Two', 'Ann & Bo');
      expect(by(s), ['Ann & Bo']);
      add('One', 'Ann');
      expect(by(s), ['Ann', 'Bo']);
      // Unless it is a band.
      final t = add('Three', 'Ann & The Bobs');
      expect(by(t), ['Ann & The Bobs']);
    });

    test('a person’s word holds, and can be changed', () {
      add('One', 'Ann');
      final s = add('Two', 'Ann & Bo');
      cat.entities.setParts('Ann & Bo', ['Ann & Bo']);
      expect(by(s), ['Ann & Bo']);
      cat.entities.setParts('ann & bo', ['Ann', 'Bob']);
      expect(by(s), ['Ann', 'Bob']);
      // It is remembered while no song has the name.
      cat.editSong(s, {'artist': 'Ann'}, author: 'me');
      cat.editSong(s, {'artist': 'Ann & Bo'}, author: 'me');
      expect(by(s), ['Ann', 'Bob']);
    });

    test('the album names the acts its songs leave out', () {
      final s = add('One', 'Ann', albumArtist: 'Ann, Bo, Cy');
      expect(by(s), ['Ann', 'Bo', 'Cy']);
      // A name with a slash in it is one of them, not two.
      final t = add('Two', 'Jokers/Two', albumArtist: 'Jokers/Two, Styl');
      expect(by(t), ['Jokers/Two', 'Styl']);
      // A guest stays one, and somebody else's album says nothing.
      final g = add('Three (feat. Bo)', 'Ann', albumArtist: 'Ann, Bo');
      expect(by(g), ['Ann', '+Bo']);
      expect(by(add('Four', 'Di', albumArtist: 'Ann, Bo')), ['Di']);
      expect(by(add('Five', 'Ann', albumArtist: 'Various')), ['Ann']);
      // Songs that name several name all.
      expect(by(add('Six', 'Ann, Bo', albumArtist: 'Ann, Bo, Cy')), [
        'Ann',
        'Bo',
      ]);
      cat.entities.setParts('Ann, Bo, Cy', ['Ann', 'Bo, Cy']);
      expect(by(s), ['Ann', 'Bo, Cy']);
    });

    test('an alias counts, also of one joint name for another', () {
      add('One', 'Ann');
      final s = add('Two', 'Annie, Bo'), t = add('Three', 'Bo/Annie');
      cat.entities.setAlias('Bo/Annie', 'Annie, Bo');
      cat.entities.setAlias('Annie', 'Ann');
      expect(by(s), ['Ann', 'Bo']);
      expect(by(t), ['Ann', 'Bo']);
    });
  });
}
